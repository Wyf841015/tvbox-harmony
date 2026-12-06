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

## 真实样本测试（已做，结论：DEX 能加载，缺宿主 shim）

样本来源：`tvboxmuti.json` 第 15 路（健康家用）的 jar 字段
`FongMi/CatVodSpider/raw/main/jar/custom_spider.jar`（167KB，内含 classes.dex 382KB）。

`cargo run --bin probe -- fixtures/classes.dex` 实测：

- DEX 解析成功：**275 个类**
- spider 实现类列出：`Demo`(36 方法)、`AList`(16)、`WebDAV`(10)、`Samba`(9)、
  `Market`(7)、`Local`(7)、`MQiTV`(7)、`Push`(4) 等
- 实例化 `Demo` / `AList` **失败**：
  `Resolution("class not found: Lcom/github/catvod/crawler/Spider;")`

**根因**：TVBox/CatVod 的 spider jar 只含爬虫实现，依赖宿主 App 提供 API 类
（与 dexvm 内置 Tachiyomi shim 的情形同构）。需补 13 个宿主 shim 类：

```
Lcom/github/catvod/crawler/Spider;   Lcom/github/catvod/net/Net;
Lcom/github/catvod/net/NetOptions;   Lcom/github/catvod/net/Net$Result;
Lcom/github/catvod/net/Net$Mapper;   Lcom/github/catvod/net/Net$StreamResult;
Lcom/github/catvod/net/Download;     Lcom/github/catvod/net/Download$Callback;
Lcom/github/catvod/net/NetSocket;    ...$Event / ...$Listener
Lcom/github/catvod/js/Function;      Lcom/github/catvod/Runtime;
```

注意真实包名是 `com.github.catvod.*`，不是早前推测的 `com.github.tvbox.osc.*`。

## 第 4 步：宿主 shim 补全（已通过）

用 `src/bin/apilist.rs` 从 DEX method_ids 自动生成 **145 个 NativeEntry**
（`src/catvod_shims.rs`），覆盖 `com.github.catvod.*` + gson + org.json +
okhttp + smbj + sardine + fongmi/quickjs 等全部外部类引用，
方法主体按返回类型给默认值，先让类解析/实例化通过。

`cargo run --bin probe -- fixtures/classes.dex` 实测 15 个 spider：

```
OK   Demo / AList / WebDAV / Samba / Local / MQiTV / Push / Proxy  (10 个)
FAIL Market / a / b / c / d / e / f  (5 个)
```

失败原因均为 Android UI 回调接口（`Landroid/os/Handler;`、`Runnable`、
`DialogInterface$OnDismissListener`、`View$OnClickListener` 等），
这些 spider 本身依赖 TVBox 客户端 UI，鸿蒙侧无对应运行时。

shim 已注册进 C ABI 库（`lib.rs` 的 `dexvm_load` 自动 `register_natives`），
OHOS so 重编并进 HAP，`hvigor assembleHap` BUILD SUCCESSFUL。

## 第 5 步：真实实现（部分完成）

三个 shim 表分层，共 145 → 63(noop) + 61(gson/org.json) + 12(Net)：

- **gson_shims.rs**（61 条）：JsonObject/JsonArray/JsonElement/JsonPrimitive/
  Gson/GsonBuilder/JsonParser/TypeToken + org.json，用 dexvm 原生
  `Native::Map`/`Native::List` 承载 JSON 树，自带 JSON 解析与序列化
- **net_shims.rs**（12 条）：`Net.get/get(url,int)/post/req/json/peek` 走
  **真实 HTTP**（ureq + rustls，纯 Rust 可交叉编译），其余 noop
- **catvod_shims.rs**（63 条）：剩余外部类 noop

### 端到端实测

```
<init> ok
homeContent -> 296 bytes
{"parse":0,"jx":0,"class":[null x8],
 "filters":{"vod_portrait":[null x4],...}}
```

**字节码执行链路完全打通**：Demo spider 的 `homeContent` 真实跑完并返回
合法 JSON，gson 的 `JsonObject.<init>` 被调用 3 次、`Gson.toJson` 正常序列化。

### 边界（未完成）

`class` 数组元素为 null，调试确认 `addProperty` / `JsonArray.add` **调用 0 次**——
Demo 走的是 Gson **反射序列化 Java 集合**的路径，不是 API 构造。要补齐需要：

1. Gson 反射序列化（读 Java 对象字段生成 JSON）
2. `android.*` shim（Local 缺 `Environment`、Market 缺 `Handler` 等）
3. 其他 spider 的异常语义（AList 抛 Uncaught(3)）

这是比 shim 表更大的工程，未在本轮完成。

## 下一步（未做）

- Gson 反射序列化
- android.* 常用类 shim
- 真实 csp_ 源 home/category/detail/play 全链路

注意：6.8 MB 对 HAP 包体是明显增量（当前整个 HAP 约 6 MB）；
全 feature（jsoup/okhttp/tachiyomi）会更大，且需要 `fontconfig` 等系统库。

注：`keiyoushi` feature 的完整 pipeline 测试在本机缺 `fontconfig` 系统库未能跑通，
与 dexvm 核心无关；`--no-default-features --features java` 的精简模式全部通过。
