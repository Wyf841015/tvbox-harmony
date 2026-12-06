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
#include "quickjs/quickjs.h"

namespace {

struct Ctx {
    JSRuntime *rt;
    JSContext *ctx;
};

std::map<int, Ctx> g_contexts;
std::mutex g_mutex;
int g_next = 1;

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

napi_value Create(napi_env env, napi_callback_info info) {
    size_t argc = 0;
    napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr);
    JSRuntime *rt = JS_NewRuntime();
    if (!rt) return nullptr;
    JSContext *ctx = JS_NewContext(rt);
    if (!ctx) { JS_FreeRuntime(rt); return nullptr; }
    std::lock_guard<std::mutex> lk(g_mutex);
    int h = g_next++;
    g_contexts[h] = Ctx{rt, ctx};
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

napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"create", nullptr, Create, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"eval", nullptr, Eval, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"call", nullptr, Call, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"destroy", nullptr, Destroy, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"version", nullptr, Version, nullptr, nullptr, nullptr, napi_default, nullptr},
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
