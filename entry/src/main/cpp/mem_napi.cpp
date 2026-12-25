/*
 * mem_napi.cpp —— 系统内存读数（sysinfo(2) 兜底）。
 *
 * 用途：启动早期 MemoryGuard 读取系统可用内存。首选 ArkTS 侧用 fileIo 读
 * /proc/meminfo；HarmonyOS NEXT 沙箱可能拦截 /proc（参考 SearchCapacity.ets
 * 对 /proc/cpuinfo 的结论），读不到时退到本模块的 sysinfo(2)。
 *
 * 口径差异：sysinfo.freeram 不含可回收 page cache，数值远小于 /proc/meminfo
 * 的 MemAvailable，阈值在 MemoryGuard.ets 中按来源单独标定，不可混用。
 *
 * 本模块只读系统内存信息，不涉及 JVM / 运行模式逻辑。
 */
#include "napi/native_api.h"
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <sys/sysinfo.h>
#include <unistd.h>

static napi_value GetSysMem(napi_env env, napi_callback_info info) {
  (void)info;
  struct sysinfo si;
  std::memset(&si, 0, sizeof(si));
  char buf[256];
  if (sysinfo(&si) != 0) {
    std::snprintf(buf, sizeof(buf), "{\"ok\":false}");
  } else {
    unsigned long long unit = si.mem_unit > 0 ? static_cast<unsigned long long>(si.mem_unit) : 1ULL;
    unsigned long long totalram = static_cast<unsigned long long>(si.totalram) * unit;
    unsigned long long freeram = static_cast<unsigned long long>(si.freeram) * unit;
    unsigned long long bufferram = static_cast<unsigned long long>(si.bufferram) * unit;
    unsigned long long totalswap = static_cast<unsigned long long>(si.totalswap) * unit;
    unsigned long long freeswap = static_cast<unsigned long long>(si.freeswap) * unit;
    std::snprintf(buf, sizeof(buf),
      "{\"ok\":true,\"totalram\":%llu,\"freeram\":%llu,\"bufferram\":%llu,"
      "\"totalswap\":%llu,\"freeswap\":%llu}",
      totalram, freeram, bufferram, totalswap, freeswap);
  }
  napi_value out = nullptr;
  napi_create_string_utf8(env, buf, NAPI_AUTO_LENGTH, &out);
  return out;
}

/*
 * 直接读 /proc/meminfo 文本（最多 4KB）。
 * ArkTS fileIo 在 HarmonyOS NEXT 沙箱内读 /proc 会被拦截（真机实测），
 * 这里尝试用 native open/read 读取；读不到返回空串，由 ArkTS 侧继续退到 sysinfo。
 */
static napi_value ReadProcMeminfo(napi_env env, napi_callback_info info) {
  (void)info;
  char buf[4096];
  int n = -1;
  int fd = open("/proc/meminfo", O_RDONLY);
  if (fd >= 0) {
    n = static_cast<int>(read(fd, buf, sizeof(buf) - 1));
    close(fd);
  }
  if (n <= 0) {
    napi_value out = nullptr;
    napi_create_string_utf8(env, "", 0, &out);
    return out;
  }
  buf[n] = '\0';
  napi_value out = nullptr;
  napi_create_string_utf8(env, buf, static_cast<size_t>(n), &out);
  return out;
}

static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
    {"getSysMem", nullptr, GetSysMem, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"readProcMeminfo", nullptr, ReadProcMeminfo, nullptr, nullptr, nullptr, napi_default, nullptr},
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}

static napi_module memModule = {
  1, 0, "libmem_napi.so", Init, "libmem_napi.so", nullptr, {nullptr, nullptr, nullptr, nullptr}
};

__attribute__((constructor)) static void RegisterMemModule(void) {
  napi_module_register(&memModule);
}
