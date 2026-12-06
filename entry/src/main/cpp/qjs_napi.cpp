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
static std::string doHttpSync(napi_env env, const std::string &url, const std::string &optionsJson) {
    if (url.rfind("https://", 0) == 0) {
        return "";
    }
    const std::string prefix = "http://";
    if (url.rfind(prefix, 0) != 0) return "";
    std::string rest = url.substr(prefix.length());
    size_t slash = rest.find('/');
    std::string hostport = slash == std::string::npos ? rest : rest.substr(0, slash);
    std::string path = slash == std::string::npos ? "/" : rest.substr(slash);
    std::string host = hostport, port = "80";
    size_t colon = hostport.find(':');
    if (colon != std::string::npos) {
        host = hostport.substr(0, colon);
        port = hostport.substr(colon + 1);
    }
    struct addrinfo hints{}, *res = nullptr;
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host.c_str(), port.c_str(), &hints, &res) != 0) return "";
    int fd = socket(res->ai_family, res->ai_socktype, res->ai_protocol);
    if (fd < 0) { freeaddrinfo(res); return ""; }
    if (connect(fd, res->ai_addr, res->ai_addrlen) != 0) {
        close(fd); freeaddrinfo(res); return "";
    }
    freeaddrinfo(res);
    std::string req = "GET " + path + " HTTP/1.1\r\nHost: " + hostport +
                      "\r\nUser-Agent: okhttp/3.15\r\nConnection: close\r\n\r\n";
    if (send(fd, req.c_str(), req.length(), 0) < 0) { close(fd); return ""; }
    std::string resp;
    char buf[8192];
    ssize_t n;
    while ((n = recv(fd, buf, sizeof(buf), 0)) > 0) resp.append(buf, n);
    close(fd);
    size_t bodyPos = resp.find("\r\n\r\n");
    if (bodyPos == std::string::npos) return "";
    std::string body = resp.substr(bodyPos + 4);
    // 简化处理 chunked：去掉行首长度，保留数据
    if (resp.find("Transfer-Encoding: chunked") != std::string::npos ||
        resp.find("transfer-encoding: chunked") != std::string::npos) {
        std::string out;
        size_t p = 0;
        while (p < body.length()) {
            size_t eol = body.find("\r\n", p);
            if (eol == std::string::npos) break;
            size_t chunkLen = strtol(body.substr(p, eol - p).c_str(), nullptr, 16);
            if (chunkLen == 0) break;
            p = eol + 2;
            if (p + chunkLen > body.length()) break;
            out.append(body, p, chunkLen);
            p += chunkLen + 2;
        }
        body = out;
    }
    return body;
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
