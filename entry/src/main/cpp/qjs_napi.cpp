/*
 * QuickJS NAPI bridge for HarmonyOS NEXT (API 26).
 *
 * 暴露给 ArkTS 的最小接口：
 *   create(id: string): number          —— 建一个独立 JS 上下文，返回句柄
 *   eval(h: number, code: string): string —— 在指定上下文执行 JS，返回 JSON 字符串结果
 *   call(h: number, name: string, argsJson: string): string —— 调用上下文里挂好的函数
 *   destroy(h: number): void
 *   version(): string
 *
 * 与 ArkWeb V8 方案的区别：同步执行、无隐藏 Web 组件、无轮询 —— 多源并发搜索不受限。
 * HTTP/HTTPS 由 C++ socket + mbedtls 同步实现。
 * 仍不支持 .class Java spider（那需要 JVM，QuickJS 只是 JS 引擎）。
 */
#include <napi/native_api.h>
#include <string>
#include <map>
#include <mutex>
#include <arpa/inet.h>
#include <netdb.h>
#include <sys/socket.h>
#include <unistd.h>
#include <cstring>
#include <cstdlib>
#include <sys/time.h>
#include <mbedtls/ssl.h>
#include <mbedtls/entropy.h>
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/x509_crt.h>
#include "quickjs/quickjs.h"

namespace {

struct Ctx {
    JSRuntime *rt;
    JSContext *ctx;
};

std::map<int, Ctx> g_contexts;
std::mutex g_mutex;
int g_next = 1;
napi_ref g_bridgeRef = nullptr;

std::string jsToJsonString(JSContext *ctx, JSValueConst value) {
    JSValue str = JS_JSONStringify(ctx, value, JS_UNDEFINED, JS_UNDEFINED);
    if (JS_IsException(str)) {
        JSValue ex = JS_GetException(ctx);
        const char *msg = JS_ToCString(ctx, ex);
        std::string out = msg ? msg : "unknown error";
        if (msg) JS_FreeCString(ctx, msg);
        JS_FreeValue(ctx, ex);
        return out;
    }
    const char *s = JS_ToCString(ctx, str);
    std::string out = s ? s : "";
    if (s) JS_FreeCString(ctx, s);
    JS_FreeValue(ctx, str);
    return out;
}

std::string getException(JSContext *ctx) {
    JSValue ex = JS_GetException(ctx);
    const char *msg = JS_ToCString(ctx, ex);
    std::string out = msg ? msg : "unknown error";
    if (msg) JS_FreeCString(ctx, msg);
    JS_FreeValue(ctx, ex);
    return out;
}

napi_value napiString(napi_env env, const std::string &s) {
    napi_value out;
    napi_create_string_utf8(env, s.c_str(), s.length(), &out);
    return out;
}

// 前向声明：QuickJS C 回调与 NAPI 导出共用的辅助函数
static std::string doBridgeCall(napi_env env, const std::string &name, const std::string &argsJson);
static std::string doHttpSync(napi_env env, const std::string &url, const std::string &optionsJson);

/** QuickJS 全局函数：__napiBridge(name, argsJson) */
static JSValue JsNativeBridge(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    if (argc < 2) return JS_NewString(ctx, "");
    const char *n = JS_ToCString(ctx, argv[0]);
    const char *a = JS_ToCString(ctx, argv[1]);
    napi_env env = static_cast<napi_env>(JS_GetRuntimeOpaque(JS_GetRuntime(ctx)));
    std::string out;
    if (n && a && env) out = doBridgeCall(env, n, a);
    if (n) JS_FreeCString(ctx, n);
    if (a) JS_FreeCString(ctx, a);
    return JS_NewString(ctx, out.c_str());
}

/** QuickJS 全局函数：__napiHttp(url, optionsJson) */
static JSValue JsNativeHttp(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
    if (argc < 1) return JS_NewString(ctx, "");
    const char *u = JS_ToCString(ctx, argv[0]);
    const char *o = argc > 1 ? JS_ToCString(ctx, argv[1]) : nullptr;
    napi_env env = static_cast<napi_env>(JS_GetRuntimeOpaque(JS_GetRuntime(ctx)));
    std::string out;
    if (u && env) out = doHttpSync(env, u, o ? o : "{}");
    if (u) JS_FreeCString(ctx, u);
    if (o) JS_FreeCString(ctx, o);
    return JS_NewString(ctx, out.c_str());
}

/** 在新建的 QuickJS 上下文里注册 __napiBridge / __napiHttp */
static void registerQuickJsBridge(JSContext *ctx, napi_env env) {
    JS_SetRuntimeOpaque(JS_GetRuntime(ctx), env);
    JSValue b = JS_NewCFunction(ctx, JsNativeBridge, "__napiBridge", 2);
    JSValue h = JS_NewCFunction(ctx, JsNativeHttp, "__napiHttp", 2);
    JSValue g = JS_GetGlobalObject(ctx);
    JS_SetPropertyStr(ctx, g, "__napiBridge", b);
    JS_SetPropertyStr(ctx, g, "__napiHttp", h);
    JS_FreeValue(ctx, g);
}

/** ArkTS 注册包含原生函数的对象（pdfh/pd/pdfa/aesX/md5/base64/http 等） */
napi_value RegisterBridge(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) return nullptr;
    if (g_bridgeRef) napi_delete_reference(env, g_bridgeRef);
    napi_create_reference(env, args[0], 1, &g_bridgeRef);
    return nullptr;
}

/** 从 ArkTS 桥对象同步调用一个原生函数；argsJson 作为单个 JSON 字符串参数传入 */
static std::string doBridgeCall(napi_env env, const std::string &name, const std::string &aj) {
    if (!g_bridgeRef) return "";
    napi_value bridge;
    napi_get_reference_value(env, g_bridgeRef, &bridge);
    napi_value fn;
    if (napi_get_named_property(env, bridge, name.c_str(), &fn) != napi_ok) {
        return "";
    }
    napi_valuetype t;
    napi_typeof(env, fn, &t);
    if (t != napi_function) return "";
    napi_value arg, ret;
    napi_create_string_utf8(env, aj.c_str(), aj.length(), &arg);
    if (napi_call_function(env, bridge, fn, 1, &arg, &ret) != napi_ok) {
        napi_value ex;
        napi_get_and_clear_last_exception(env, &ex);
        return "";
    }
    size_t rlen = 0;
    napi_get_value_string_utf8(env, ret, nullptr, 0, &rlen);
    std::string result(rlen + 1, '\0');
    napi_get_value_string_utf8(env, ret, &result[0], rlen + 1, nullptr);
    result.resize(rlen);
    return result;
}

/** NAPI 导出：桥接调用（供 ArkTS 侧调试/直接调用） */
napi_value BridgeCall(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 2) return napiString(env, "");
    size_t nlen = 0, alen = 0;
    napi_get_value_string_utf8(env, args[0], nullptr, 0, &nlen);
    std::string name(nlen + 1, '\0');
    napi_get_value_string_utf8(env, args[0], &name[0], nlen + 1, nullptr);
    name.resize(nlen);
    napi_get_value_string_utf8(env, args[1], nullptr, 0, &alen);
    std::string aj(alen + 1, '\0');
    napi_get_value_string_utf8(env, args[1], &aj[0], alen + 1, nullptr);
    aj.resize(alen);
    return napiString(env, doBridgeCall(env, name, aj));
}

/** 同步 HTTP（仅 http:// 明文；https 需 TLS，由 ArkTS 侧异步桥处理） */
// ---- mbedtls 同步 TLS I/O ----
static int tlsSend(void *ctx, const unsigned char *buf, size_t len) {
    int fd = *static_cast<int *>(ctx);
    int n = static_cast<int>(send(fd, buf, len, 0));
    if (n < 0) return MBEDTLS_ERR_SSL_WANT_WRITE;
    return n;
}
static int tlsRecv(void *ctx, unsigned char *buf, size_t len) {
    int fd = *static_cast<int *>(ctx);
    int n = static_cast<int>(recv(fd, buf, len, 0));
    if (n < 0) return MBEDTLS_ERR_SSL_WANT_READ;
    return n;
}

/** 同步请求：tls=true 走 mbedtls，否则明文 socket */
static std::string fetchUrl(const std::string &hostport, const std::string &host,
                            const std::string &port, const std::string &path, bool tls) {
    struct addrinfo hints{};
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    struct addrinfo *res = nullptr;
    if (getaddrinfo(host.c_str(), port.c_str(), &hints, &res) != 0) return "";
    int fd = -1;
    for (struct addrinfo *ai = res; ai; ai = ai->ai_next) {
        fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd < 0) continue;
        struct timeval tv{};
        tv.tv_sec = 15;
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        if (connect(fd, ai->ai_addr, ai->ai_addrlen) == 0) break;
        close(fd); fd = -1;
    }
    freeaddrinfo(res);
    if (fd < 0) return "";

    mbedtls_ssl_context ssl{};
    mbedtls_ssl_config conf{};
    mbedtls_entropy_context entropy{};
    mbedtls_ctr_drbg_context drbg{};
    mbedtls_x509_crt cacert{};
    bool tlsReady = false;
    if (tls) {
        mbedtls_ssl_init(&ssl);
        mbedtls_ssl_config_init(&conf);
        mbedtls_entropy_init(&entropy);
        mbedtls_ctr_drbg_init(&drbg);
        mbedtls_x509_crt_init(&cacert);
        const char *seed = "tvbox-qjs-http";
        if (mbedtls_ctr_drbg_seed(&drbg, mbedtls_entropy_func, &entropy,
                                  (const unsigned char *)seed, strlen(seed)) != 0) goto cleanup;
        if (mbedtls_ssl_config_defaults(&conf, MBEDTLS_SSL_IS_CLIENT,
                                        MBEDTLS_SSL_TRANSPORT_STREAM,
                                        MBEDTLS_SSL_PRESET_DEFAULT) != 0) goto cleanup;
        // 加载系统 CA，失败则跳过校验（兼容内网自签）
        if (mbedtls_x509_crt_parse_file(&cacert, "/etc/ssl/cert.pem") == 0 ||
            mbedtls_x509_crt_parse_file(&cacert, "/etc/ssl/certs/ca-certificates.crt") == 0) {
            mbedtls_ssl_conf_ca_chain(&conf, &cacert, nullptr);
            mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_REQUIRED);
        } else {
            mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_NONE);
        }
        mbedtls_ssl_conf_rng(&conf, mbedtls_ctr_drbg_random, &drbg);
        mbedtls_ssl_set_bio(&ssl, &fd, tlsSend, tlsRecv, nullptr);
        mbedtls_ssl_set_hostname(&ssl, host.c_str());
        if (mbedtls_ssl_setup(&ssl, &conf) != 0) goto cleanup;
        if (mbedtls_ssl_handshake(&ssl) != 0) goto cleanup;
        tlsReady = true;
    }

    {
        std::string req = "GET " + path + " HTTP/1.1\r\nHost: " + hostport +
                          "\r\nUser-Agent: Mozilla/5.0\r\nAccept: */*\r\nConnection: close\r\n\r\n";
        const unsigned char *p = (const unsigned char *)req.c_str();
        size_t left = req.length();
        while (left > 0) {
            int n = tls ? mbedtls_ssl_write(&ssl, p, left) : (int)send(fd, p, left, 0);
            if (n <= 0) break;
            p += n; left -= n;
        }
        std::string resp;
        char buf[8192];
        while (true) {
            int n = tls ? mbedtls_ssl_read(&ssl, (unsigned char *)buf, sizeof(buf))
                        : (int)recv(fd, buf, sizeof(buf), 0);
            if (n <= 0) break;
            resp.append(buf, n);
        }
        size_t pos = resp.find("\r\n\r\n");
        if (pos == std::string::npos) goto cleanup;
        std::string body = resp.substr(pos + 4);
        if (resp.find("Transfer-Encoding: chunked") != std::string::npos ||
            resp.find("transfer-encoding: chunked") != std::string::npos) {
            std::string out;
            size_t q = 0;
            while (q < body.length()) {
                size_t eol = body.find("\r\n", q);
                if (eol == std::string::npos) break;
                size_t cl = strtol(body.substr(q, eol - q).c_str(), nullptr, 16);
                if (cl == 0) break;
                q = eol + 2;
                if (q + cl > body.length()) break;
                out.append(body, q, cl);
                q += cl + 2;
            }
            body = out;
        }
        if (tlsReady) mbedtls_ssl_close_notify(&ssl);
        close(fd);
        return body;
    }
cleanup:
    if (tlsReady) mbedtls_ssl_free(&ssl);
    if (tls) {
        mbedtls_ssl_config_free(&conf);
        mbedtls_ctr_drbg_free(&drbg);
        mbedtls_entropy_free(&entropy);
        mbedtls_x509_crt_free(&cacert);
    }
    close(fd);
    return "";
}

static std::string doHttpSync(napi_env env, const std::string &url, const std::string &optionsJson) {
    bool tls = url.rfind("https://", 0) == 0;
    const std::string prefix = tls ? "https://" : "http://";
    if (url.rfind(prefix, 0) != 0) return "";
    std::string rest = url.substr(prefix.length());
    size_t slash = rest.find('/');
    std::string hostport = slash == std::string::npos ? rest : rest.substr(0, slash);
    std::string path = slash == std::string::npos ? "/" : rest.substr(slash);
    std::string host = hostport, port = tls ? "443" : "80";
    size_t colon = hostport.find(':');
    if (colon != std::string::npos) {
        host = hostport.substr(0, colon);
        port = hostport.substr(colon + 1);
    }
    return fetchUrl(hostport, host, port, path, tls);
}

napi_value Create(napi_env env, napi_callback_info info) {
    size_t argc = 0;
    napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr);
    JSRuntime *rt = JS_NewRuntime();
    if (!rt) return nullptr;
    JSContext *ctx = JS_NewContext(rt);
    if (!ctx) { JS_FreeRuntime(rt); return nullptr; }
    registerQuickJsBridge(ctx, env);
    std::lock_guard<std::mutex> lk(g_mutex);
    int h = g_next++;
    g_contexts[h] = Ctx{rt, ctx};
    // 注入全局函数：QuickJS 脚本通过这些函数回调 NAPI 桥与同步 HTTP
    const char *boot =
      "function __nativeBridge(n, a) { return __napiBridge(n, a); }\n"
      "function __httpSync(u, o) { return __napiHttp(u, o); }\n";
    JSValue bootRes = JS_Eval(ctx, boot, strlen(boot), "<bootstrap>", JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(bootRes)) JS_GetException(ctx);
    JS_FreeValue(ctx, bootRes);

    napi_value out;
    napi_create_int32(env, h, &out);
    return out;
}

Ctx *findCtx(int h) {
    auto it = g_contexts.find(h);
    return it == g_contexts.end() ? nullptr : &it->second;
}

napi_value Eval(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 2) return napiString(env, "{\"error\":\"eval needs (handle, code)\"}");
    int32_t h = 0;
    napi_get_value_int32(env, args[0], &h);
    size_t len = 0;
    napi_get_value_string_utf8(env, args[1], nullptr, 0, &len);
    std::string code(len + 1, '\0');
    napi_get_value_string_utf8(env, args[1], &code[0], len + 1, nullptr);
    code.resize(len);

    Ctx *c = findCtx(h);
    if (!c) return napiString(env, "{\"error\":\"invalid handle\"}");
    JSValue v = JS_Eval(c->ctx, code.c_str(), code.length(), "<spider>", JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(v)) {
        return napiString(env, "{\"error\":\"" + getException(c->ctx) + "\"}");
    }
    std::string out = jsToJsonString(c->ctx, v);
    JS_FreeValue(c->ctx, v);
    return napiString(env, out);
}

napi_value Call(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 3) return napiString(env, "{\"error\":\"call needs (handle, name, argsJson)\"}");
    int32_t h = 0;
    napi_get_value_int32(env, args[0], &h);
    size_t nlen = 0, alen = 0;
    napi_get_value_string_utf8(env, args[1], nullptr, 0, &nlen);
    std::string name(nlen + 1, '\0');
    napi_get_value_string_utf8(env, args[1], &name[0], nlen + 1, nullptr);
    name.resize(nlen);
    napi_get_value_string_utf8(env, args[2], nullptr, 0, &alen);
    std::string aj(alen + 1, '\0');
    napi_get_value_string_utf8(env, args[2], &aj[0], alen + 1, nullptr);
    aj.resize(alen);

    Ctx *c = findCtx(h);
    if (!c) return napiString(env, "{\"error\":\"invalid handle\"}");
    JSValue global = JS_GetGlobalObject(c->ctx);
    JSValue fn = JS_GetPropertyStr(c->ctx, global, name.c_str());
    JS_FreeValue(c->ctx, global);
    if (!JS_IsFunction(c->ctx, fn)) {
        JS_FreeValue(c->ctx, fn);
        return napiString(env, "{\"error\":\"not a function: " + name + "\"}");
    }
    JSValue argv = JS_ParseJSON(c->ctx, aj.c_str(), aj.length(), nullptr);
    if (JS_IsException(argv)) {
        JS_FreeValue(c->ctx, fn);
        return napiString(env, "{\"error\":\"bad args json\"}");
    }
    JSValue ret = JS_Call(c->ctx, fn, JS_UNDEFINED, 1, &argv);
    JS_FreeValue(c->ctx, argv);
    JS_FreeValue(c->ctx, fn);
    if (JS_IsException(ret)) {
        return napiString(env, "{\"error\":\"" + getException(c->ctx) + "\"}");
    }
    std::string out = jsToJsonString(c->ctx, ret);
    JS_FreeValue(c->ctx, ret);
    return napiString(env, out);
}

napi_value Destroy(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t h = 0;
    napi_get_value_int32(env, args[0], &h);
    std::lock_guard<std::mutex> lk(g_mutex);
    auto it = g_contexts.find(h);
    if (it != g_contexts.end()) {
        JS_FreeContext(it->second.ctx);
        JS_FreeRuntime(it->second.rt);
        g_contexts.erase(it);
    }
    return nullptr;
}

napi_value Version(napi_env env, napi_callback_info info) {
    return napiString(env, JS_GetVersion());
}

/** NAPI 导出：同步 HTTP（供 ArkTS 直接调用） */
napi_value HttpSync(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    if (argc < 1) return napiString(env, "");
    size_t len = 0;
    napi_get_value_string_utf8(env, args[0], nullptr, 0, &len);
    std::string url(len + 1, '\0');
    napi_get_value_string_utf8(env, args[0], &url[0], len + 1, nullptr);
    url.resize(len);
    size_t olen = 0;
    napi_get_value_string_utf8(env, args[1], nullptr, 0, &olen);
    std::string opts(olen + 1, '\0');
    napi_get_value_string_utf8(env, args[1], &opts[0], olen + 1, nullptr);
    opts.resize(olen);
    return napiString(env, doHttpSync(env, url, opts));
}

napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"create", nullptr, Create, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"eval", nullptr, Eval, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"call", nullptr, Call, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"destroy", nullptr, Destroy, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"version", nullptr, Version, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"registerBridge", nullptr, RegisterBridge, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"bridgeCall", nullptr, BridgeCall, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"httpSync", nullptr, HttpSync, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

} // namespace

extern "C" __attribute__((visibility("default"))) napi_value
napi_module_register_harmony(napi_env env, napi_value exports) {
    return Init(env, exports);
}

static napi_module qjsModule = {
    1,                          // nm_version
    0,                          // nm_flags
    "libqjs_napi.so",           // nm_filename
    Init,                       // nm_register_func
    "libqjs_napi.so",           // nm_modname
    nullptr,                    // nm_priv
    {nullptr, nullptr, nullptr, nullptr} // reserved
};

extern "C" __attribute__((constructor)) void RegisterQjsModule() {
    napi_module_register(&qjsModule);
}
