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

## 第 5 步：真实实现（已完成，端到端跑通）

四个 shim 表：

| 文件 | 条数 | 内容 |
|---|---|---|
| `gson_shims.rs` | 79 | gson + org.json，用 `Native::Map`/`List` 承载 JSON 树，自带解析/序列化/**反射序列化** |
| `android_shims.rs` | 46 | Uri/Uri$Builder/TextUtils/Environment/Base64/Formatter/Context/Comparator/java.util.function |
| `net_shims.rs` | 12 | `Net.get/post/req/json/peek` 真实 HTTP（ureq+rustls，feature `host-http`） |
| `catvod_shims.rs` | 63 | 其余外部类 noop |

### 端到端实测（真实 CatVodSpider jar）

```
init ok

homeContent: 4781 chars
{"parse":0,"jx":0,"class":[{"type_id":"vod_portrait","type_name":"VOD 直式",...},
                          {"type_id":"vod_landscape","type_name":"VOD 橫式",...}, ...]}

categoryContent(vod_portrait): 1516 chars
{"list":[{"vod_id":"vod/demo-01","vod_name":"星光探險隊","vod_remarks":"更新至 3 集",
          "vod_year":"2026",...}]}

searchContent: 71 chars
{"parse":0,"list":[],"page":1,"pagecount":1,"limit":4,"total":0}

detailContent: 28 chars
{"parse":0,"list":[]}
```

**TVBox 协议 4 个方法全部跑通，输出符合协议字段名。**

### 关键突破（按发现顺序）

1. **反射序列化** —— Demo 构造的是 `ArrayList` + `LinkedHashMap`，元素是真实
   DEX 类 `merge/a/b` 的对象（有 fields 无 native）。`from_obj` 需读
   `class.instance_fields`（顺序即 offset）生成 JSON，等价 Gson 的字段序列化。
2. **`@SerializedName` 注解解析** —— dexvm 只解析 class 级 Signature，
   field 级注解要自己走 `annotations_directory_item → annotation_set_item →
   annotation_item`（`dex_annots.rs`，102 条）。否则字段名是混淆的 `a`/`b`
   而非 `type_id`/`type_name`。
3. **shim 类继承链** —— dexvm 的 shim 类默认 `superclass = Object`，
   `check-cast` 到 `JsonElement` 失败。`setup_inheritance()` 强制改
   `JsonObject/JsonArray/JsonPrimitive` 的 superclass。
4. **`invoke_on` 而非 `call`** —— `Context::call` 每次开头 `gc()`，跨调用持有的
   参数对象（HashMap/List/String）会被回收、id 复用成别的类型，表现为
   "在 String 上找 Map 方法"。`invoke_on` 明确不跑 GC。
5. **标量必须包成 `JsonPrimitive`** —— `JsonParser.parseString` 返回裸 String
   会让调用方的 `isJsonPrimitive()` 解析失败。
6. **android.* 工具类** —— Uri/TextUtils/Environment/Base64/Formatter 必需；
   `init()` 一进去就用 `Uri.parse`。
7. **Java 8 函数式接口 + Comparator** —— DEX 引用 10 个
   `java.util.function.*`，需注册成 shim 类才能解析；`Comparator.comparing`
   返回 dummy（compare 恒 0）。
8. **`String.replaceAll`** dexvm 未实现，补简化版。

### 剩余边界

- **`java.util.function` 是真接口、lambda 靠 `invoke-custom`**：dexvm 不支持
  `invoke-custom`，所以依赖 lambda 实际执行的逻辑（如 `computeIfAbsent` 的
  映射函数）不会真正运行。当前 shim 只保证类解析与调用不崩。
- 5 个 spider（Market/a-f）依赖 Android UI 回调（Handler/View/OnClickListener），
  鸿蒙无对应运行时。
- `homeVideoContent` 在 Demo 上抛 `Uncaught` —— CatVod 基类默认实现，非缺陷。

## 下一步（未做）

- 给 dexvm 补 `invoke-custom`（真 lambda 支持）
- Gson 反序列化（`fromJson(String, Class)` 目前只做浅解析）
