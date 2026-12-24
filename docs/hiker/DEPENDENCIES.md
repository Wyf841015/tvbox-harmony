# 海阔规则接入 · 依赖矩阵（A7）

> 对应计划文档 §A.1，记录每项的最终处理方式，便于回退与后续接手。
> 基线：HEAD `71760c5`（0.10.1），JDK17 `/d/HarmonyOS/jdk-17.0.2`，未升版本、未 push。

## 已引入 jar

| 依赖 | 版本 | 位置 | SHA256 | 许可 | 处理说明 |
|---|---|---|---|---|---|
| Rhino | 1.7.13（HikerView 内置 Android 兼容版） | `tools/jvm-host/lib/rhino-1.7.13.jar`、`entry/src/main/resources/resfile/jvm-host/lib/rhino-1.7.13.jar` | `baa4f9015e3bc95e3c8f77a82598f0cc98415b727221e77e2557572a46fb177f` | MPL 2.0 | class major 52；与 Maven 官方 `org.mozilla:rhino:1.7.13`（`931dda33...`）不同，采用 HikerView 自带包以匹配规则与探针验收 |
| jsoup | 1.9.2 | `tools/jvm-host/lib/jsoup-1.9.2.jar`、`entry/src/main/resources/resfile/jvm-host/lib/jsoup-1.9.2.jar` | `9c1885f1b182256e06f1e30b8451caed0c0dee96299d6348f968d18b54d0a46a` | MIT | 与 HikerView 同版本；`lmw-classes.jar` 不含 `org.jsoup` 类，无冲突 |

## classpath 接入点

- `entry/src/main/ets/api/JvmBoot.ets` 两处 `jars` 拼接（末尾追加，不改既有顺序）。
- `entry/src/main/ets/pages/JvmTestPage.ets` 诊断 `jars` 同步追加。
- `tools/jvm-host/build-host.sh` 通过 `lib/*` 通配符自动包含新 jar；`build-host.sh` 已实测 0 error，`hiker.HikerProbe` 可同时加载 Rhino 与 jsoup。

## 不引入 / 替换清单（A.1 决策）

| 原始依赖 | 处理 | 原因 |
|---|---|---|
| fastjson 1.1.73.android | **不引入**，用现有 `gson.jar` / `json.jar` 写适配 | 已有可用 JSON 库；减少包体与 Apache 2.0 合规面 |
| okhttp / okio | 复用现有 `okhttp.jar` / `okio.jar` | 已在 classpath |
| okhttp-brotli / okgo | 不引入，统一 okhttp/HttpURLConnection | 避免 Android 依赖 |
| guava Cache | `ConcurrentHashMap + 时间戳` 重写 | 约 20 行，免依赖 |
| EventBus / LitePal / timber | 非 UI 下空回调/no-op、日志走 `android.util.Log` stub | 核心解析不依赖 |
| adblockplus Utils / commons-lang3 | 本地等价字符串实现 / 现有 `StringUtil` | 免引入 |
| `org.joor.Reflect`（`loadJavaClass`） | **禁用**（安全要求 D3） | 防止任意类加载 |
| X5 / WebView | 最小 stub + 明确降级 | 本轮不引入腾讯 X5 jar |
| bcprov-jdk16-139 | 优先 JDK `javax.crypto`（AES/RSA/MD5/RC4 自行实现） | 仅当确需 BouncyCastle 专属算法再评估引入纯 Java bcprov |
| androidx.annotation | 新增 `androidx/annotation/Nullable.java`、`NonNull.java` 纯 JVM stub | 不引入 AndroidX jar，已编译验证 |

## Android stub 现状

`tools/jvm-host/src/android/` 已有 `Activity`、`Context`、`SharedPreferences`、`TextUtils`、`Base64`、`Log`、`PackageManager`、`Looper`、`Handler`、`WebView` 等；`androidx.annotation.*` 于 A5 补齐。后续按 C 类编译错误逐个补最小 stub，不改成依赖真实 Android。

## 编译与探针验证

```bash
cd D:/HarmonyOS/Workspace/tvbox-harmony
export JH=/d/HarmonyOS/jdk-17.0.2
bash tools/jvm-host/build-host.sh
"$JH/bin/java" -cp "entry/src/main/resources/resfile/jvm-host;entry/src/main/resources/resfile/jvm-host/lib/*" hiker.HikerProbe
# 输出: {"rhino":{"v":[2,4,6],"es6":42},"jsoup":"海阔视界"}
```
