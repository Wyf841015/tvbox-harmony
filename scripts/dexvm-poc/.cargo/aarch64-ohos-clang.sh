#!/bin/sh
# OHOS aarch64 C compiler wrapper for cc crate
exec /vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/native/llvm/bin/clang --target=aarch64-linux-ohos --sysroot=/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/native/sysroot -D__MUSL__ "$@"
