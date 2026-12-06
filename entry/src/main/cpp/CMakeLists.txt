cmake_minimum_required(VERSION 3.16)
project(qjs_napi LANGUAGES C CXX)

set(CMAKE_C_STANDARD 11)
set(CMAKE_CXX_STANDARD 17)

# QuickJS core (MIT, quickjs-ng)
add_library(qjs STATIC
    quickjs/dtoa.c
    quickjs/libregexp.c
    quickjs/libunicode.c
    quickjs/quickjs.c
)
target_include_directories(qjs PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/quickjs)
target_compile_definitions(qjs PRIVATE _GNU_SOURCE CONFIG_VERSION="quickjs-ng")

add_library(qjs_napi SHARED qjs_napi.cpp)
# mbedtls（Apache-2.0，来自本地 DevEco third_party，预编译 ARM64 静态库）
set(MBEDTLS_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/mbedtls)
target_include_directories(qjs_napi PRIVATE ${MBEDTLS_DIR}/include)
target_link_libraries(qjs_napi PUBLIC qjs libace_napi.z.so
    ${MBEDTLS_DIR}/lib/libmbedtls.a
    ${MBEDTLS_DIR}/lib/libmbedx509.a
    ${MBEDTLS_DIR}/lib/libmbedcrypto.a)
target_compile_options(qjs_napi PRIVATE -fexceptions -frtti -fvisibility=hidden)
set_target_properties(qjs_napi PROPERTIES PREFIX "lib" SUFFIX ".so")
