# dexvm 主机可行性验证（第 1 步）

## 结论：通过

无需 ART / JVM，dexvm 直接解释执行真实 DEX 字节码。

## 实测证据

- `dexvm 0.2.1` 源码编译通过（Apache-2.0，crates.io 可下载，GitHub 仓库当前 404 不影响）
- 加载 dexvm 自带 `classes.dex` / multidex APK / 真实 Tachiyomi APK 均成功
- `cargo test --no-default-features --features java`：96/96 通过，含 `runs_hello_dex`（字节码真实执行）
- `host_native` 示例：per-context / global native 表注册调用成功

**自建 DEX 端到端**（本目录 fixtures/spider.dex）：

```
javac Spider.java → R8 d8 → classes.dex (1032 B) → dexvm::Context::call
add(2,3) = Int(5)
name() = 自建TVBox风格源
concat(hello,world) = hello-world
```

证明：整数运算、中文字符串常量、String 拼接字节码均可执行。

## 复现

```bash
source ~/.cargo/env
cd scripts/dexvm-poc
cargo run -q -- fixtures/spider.dex
```

## 第 2 步：OHOS 交叉编译（已通过）

```bash
rustup target add aarch64-unknown-linux-ohos
TARGET_CC=<repo>/.cargo/aarch64-ohos-clang.sh \
  cargo build --release --target aarch64-unknown-linux-ohos --lib
```

产物 `target/aarch64-unknown-linux-ohos/release/libdexvm_bridge.so`：

- ELF64 / AArch64 / DYN（shared object），**6.8 MB**（精简 feature：仅 `java`）
- 导出 C ABI：`dexvm_version` / `dexvm_load` / `dexvm_loaded`
- 动态依赖只有 `libc.so`（比现有 `libqjs_napi.so` 还少，后者还需 `libace_napi.z.so` + `libc++_shared.so`）

关键点：`zstd-sys` 内含 C 代码，必须用 `TARGET_CC` 指向 OHOS clang wrapper，
否则会被编成 x86_64 导致 `ld.lld: incompatible with aarch64linux`。

## 第 3 步：NAPI 接入 ArkTS（已通过）

三层链路全部打通并编进 HAP：

```
ArkTS  DexVmEngine.ets
   ↓ import dexvm from 'libdexvm_napi.so'
C++    dexvm_napi.cpp  (loadDex / call / destroy / version / registerNative)
   ↓ extern "C" C ABI
Rust   libdexvm_bridge.so  (dexvm_load / dexvm_call / dexvm_destroy / ...)
```

- Rust 侧完整 C ABI：参数用 JSON 数组传，结果返回 JSON 字符串（含 ok/error）
- `TARGET_CC` wrapper + 项目级 `.cargo/config.toml`，不改全局配置
- NAPI 模块导出 `napi_module_register_harmony`，与 qjs_napi 同构
- CMake 新增 `dexvm_napi` target，链接 `libdexvm_bridge.so`
- 编译产物已确认进 HAP：`libdexvm_napi.so` 238KB + `libdexvm_bridge.so` 6.8MB
- ArkTS 封装 `entry/src/main/ets/api/DexVmEngine.ets`

`hvigor assembleHap` BUILD SUCCESSFUL，UI 审计 P0/P1/P2 全 0。

## 下一步（未做）

- 第 4 步：注册 `com.github.tvbox.osc.*` host shim 表（需真实 csp_ 源样本确认接口）
- 第 5 步：真实 csp_ 源验证 home/category/detail/play

注意：6.8 MB 对 HAP 包体是明显增量（当前整个 HAP 约 6 MB）；
全 feature（jsoup/okhttp/tachiyomi）会更大，且需要 `fontconfig` 等系统库。

注：`keiyoushi` feature 的完整 pipeline 测试在本机缺 `fontconfig` 系统库未能跑通，
与 dexvm 核心无关；`--no-default-features --features java` 的精简模式全部通过。
