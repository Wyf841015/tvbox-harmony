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

## 下一步（未做）

- 第 2 步：交叉编译 `aarch64-unknown-linux-ohos`（Rust Tier 2，配 DevEco NDK clang）
- 第 3 步：NAPI 暴露 `loadDex / call / registerShim`
- 第 4 步：注册 `com.github.tvbox.osc.*` host shim 表
- 第 5 步：真实 csp_ 源验证 home/category/detail/play

注：`keiyoushi` feature 的完整 pipeline 测试在本机缺 `fontconfig` 系统库未能跑通，
与 dexvm 核心无关；`--no-default-features --features java` 的精简模式全部通过。
