/**
 * dexvm_napi - 把 Rust dexvm C ABI 暴露给 ArkTS
 * 与 qjs_napi.cpp 同构：NAPI_MODULE 注册，函数返回 JSON 字符串。
 */
#include <napi/native_api.h>
#include <string>
#include "dexvm_bridge.h"

namespace {

static std::string GetStr(napi_env env, napi_value v) {
  if (v == nullptr) return "";
  size_t len = 0;
  napi_get_value_string_utf8(env, v, nullptr, 0, &len);
  std::string s(len + 1, '\0');
  napi_get_value_string_utf8(env, v, &s[0], s.size(), &len);
  s.resize(len);
  return s;
}

static napi_value Err(napi_env env, const char* msg) {
  napi_value out;
  napi_create_string_utf8(env, msg, NAPI_AUTO_LENGTH, &out);
  return out;
}

/** loadDex(arrayBuffer): number —— 返回 handle，0 失败 */
static napi_value LoadDex(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  if (argc < 1 || argv[0] == nullptr) return Err(env, "{\"ok\":false,\"error\":\"no arg\"}");
  void* data = nullptr;
  size_t len = 0;
  if (napi_get_arraybuffer_info(env, argv[0], &data, &len) != napi_ok || data == nullptr) {
    return Err(env, "{\"ok\":false,\"error\":\"not arraybuffer\"}");
  }
  uint64_t h = dexvm_load(static_cast<const uint8_t*>(data), len);
  napi_value out;
  napi_create_int64(env, static_cast<int64_t>(h), &out);
  return out;
}

/** call(handle, class, method, argsJson): string(JSON) */
static napi_value Call(napi_env env, napi_callback_info info) {
  size_t argc = 4;
  napi_value argv[4] = {nullptr, nullptr, nullptr, nullptr};
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  if (argc < 3 || argv[0] == nullptr || argv[1] == nullptr || argv[2] == nullptr) {
    return Err(env, "{\"ok\":false,\"error\":\"need handle/class/method\"}");
  }
  int64_t h = 0;
  napi_get_value_int64(env, argv[0], &h);
  std::string cls = GetStr(env, argv[1]);
  std::string mth = GetStr(env, argv[2]);
  std::string args = argc >= 4 ? GetStr(env, argv[3]) : "[]";

  char* p = dexvm_call(static_cast<uint64_t>(h), cls.c_str(), mth.c_str(), args.c_str());
  napi_value out;
  if (p != nullptr) {
    napi_create_string_utf8(env, p, NAPI_AUTO_LENGTH, &out);
    dexvm_free_str(p);
  } else {
    napi_create_string_utf8(env, "{\"ok\":false}", NAPI_AUTO_LENGTH, &out);
  }
  return out;
}

/** destroy(handle): number */
static napi_value Destroy(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1] = {nullptr};
  napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
  int64_t h = 0;
  if (argc >= 1 && argv[0] != nullptr) napi_get_value_int64(env, argv[0], &h);
  napi_value out;
  napi_create_int32(env, dexvm_destroy(static_cast<uint64_t>(h)), &out);
  return out;
}

/** version(): string */
static napi_value Version(napi_env env, napi_callback_info /*info*/) {
  napi_value out;
  napi_create_string_utf8(env, dexvm_version(), NAPI_AUTO_LENGTH, &out);
  return out;
}

/** registerNative(): number —— 预留，第 4 步填 TVBox shim */
static napi_value RegisterNative(napi_env env, napi_callback_info /*info*/) {
  napi_value out;
  napi_create_int32(env, dexvm_register_native(), &out);
  return out;
}

static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
      {"loadDex", nullptr, LoadDex, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"call", nullptr, Call, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"destroy", nullptr, Destroy, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"version", nullptr, Version, nullptr, nullptr, nullptr, napi_default, nullptr},
      {"registerNative", nullptr, RegisterNative, nullptr, nullptr, nullptr, napi_default, nullptr},
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}

}  // namespace

extern "C" __attribute__((visibility("default"))) napi_value
napi_module_register_harmony(napi_env env, napi_value exports) {
  return Init(env, exports);
}
