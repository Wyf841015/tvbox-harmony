#ifndef DEXVM_BRIDGE_H
#define DEXVM_BRIDGE_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
uint64_t dexvm_load(const uint8_t* ptr, size_t len);
char* dexvm_call(uint64_t handle, const char* cls, const char* method, const char* args_json);
int dexvm_destroy(uint64_t handle);
void dexvm_free_str(char* ptr);
int dexvm_register_native(void);
const char* dexvm_version(void);
#ifdef __cplusplus
}
#endif
#endif
