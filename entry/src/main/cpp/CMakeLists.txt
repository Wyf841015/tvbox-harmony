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
target_link_libraries(qjs_napi PUBLIC qjs libace_napi.z.so)
target_compile_options(qjs_napi PRIVATE -fexceptions -frtti -fvisibility=hidden)
set_target_properties(qjs_napi PROPERTIES PREFIX "lib" SUFFIX ".so")
