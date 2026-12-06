# csp_*Guard 源 —— 突破：真机上已跑通（2026-12-06 第 3 阶段）

## 结论先行

`csp_*Guard` 源**可以解析**。不需要逆向 payload 加密算法，也不需要 TVBox APK ——
用 Android `app_process` 复刻宿主加载流程即可，已在真机 `192.168.1.24:5555`
（BLA-AL00 / Android 10 / arm64-v8a）上跑出真实数据。

## 实测结果

| 源 | 实现类 | homeContent | searchContent |
|---|---|---|---|
| `AiNewHuaJuanGuard` | `AiNewHuaJuan` | ✅ 3367ms / 15952 字符 | ✅ 860ms |
| `AiNewWoggGuard` | `AiNewWogg` | ✅ 1531ms / **43181 字符** | ✅ 470ms |
| `AiNewHuaJuanGuard`(2nd) | 同上 | ✅ 5243ms | ✅ 479ms |
| `NewDouBanGuard` | `NewDouBan` | ✅ 545ms / 6635 字符 | ✅ (空结果) |
| `AiQwMkvGuard` | `AiQwMkv` | ✅ 25579ms / **83784 字符** | ⚠️ 站点返回 HTML |
| `BiliGuard` | `Bili` | ❌ `Looper.mQueue null` | ❌ |

真实返回样例（AiNewHuaJuan）：

```json
{"class":[{"type_id":"22","type_name":"臻彩严选"},{"type_id":"1","type_name":"电影"}],
 "list":[{"vod_id":"12878","vod_name":"蜘蛛侠：崭新之日",
          "vod_pic":"https://pic3.yzzyimg.online/upload/vod/2026-07-30/...jpg",
          "vod_remarks":"HD中字|国语"}]}
```

## 为什么之前判断"不可执行"是错的

之前结论"so 不解密 payload"来自静态反汇编：`getLoader` 里只有 `blr` 到 JNIEnv 的调用。
实际情况是**解密发生在 Java 侧编排的 JNI 调用序列里**（读取 asset → 变换 → 写出），
静态看是一串 JNI 调用，看不出数据处理语义。

真机实测证明：`DexClassLoader` 指向的 `sharedb/config.db` 被 ART 成功 dex2oat
（生成了 `code_cache/sharedb/oat/arm64`），且能从其中加载出 classes.dex 里
**不存在**的类（classes.dex 只有 `AiNewHuaJuanGuard`，加载出来的是 `AiNewHuaJuan`）。

## 可复现的最小宿主（tools/guardloader）

用 Android `app_process` 直接跑，**无需安装任何 APK**：

### 关键步骤（全部实测有效）

1. **Toolchain**：`javac` + `/home/admin/android-sdk/build-tools/34.0.0/d8 --min-api 29`
   （d8 必须带 `--lib android.jar`，否则 okhttp 的缺失类会报错）

2. **classpath 必须包含伪装 JAR**：
   `CLASSPATH=/data/local/tmp/guard.jar:/data/local/tmp/guardloader.dex`
   这样 `PathClassLoader` 的 `nativeLibraryDirectories` 含 `/data/local/tmp`，
   `System.loadLibrary("DexNative")` 能找到改名的 `libDexNative.so`（= `wexguard_v8.so`）。

3. **必须自建 `com.github.catvod.crawler.Spider` 桩类**：classes.dex 里的
   `BaseSpiderGuard extends Spider`，没有这个基类会 `NoClassDefFoundError`。

4. **必须自建 Application 型伪 Context**：`app_process` 默认 context 没有 data dir，
   `getCacheDir()` 抛 `No data directory found for package android`。
   用 `class FakeApp extends Application` 覆盖 `getCacheDir/getCodeCacheDir/getFilesDir/
   getDir/getPackageName/getApplicationInfo/getClassLoader`。
   **必须是 Application 子类**，否则 `Init.init` 里的 `check-cast Landroid/app/Application;` 会炸。

5. **反射注入 `Init` 的三个静态字段**（`Init$Loader` 持有 Init 单例）：
   - `oOoOoOoOoOoOoO0o`（Application）= FakeApp
   - `oOo0oOo0Oo0oO0Oo`（ClassLoader）= 含 guard.jar 的 PathClassLoader
   - `oOoOoOo0oOo0o0oO`（DexClassLoader）= 由 native 填充

6. **`DexNative.<clinit>` 会自动**：删 cache 里 `.wexfnw*` → 按 `Build.CPU_ABI.contains("64")`
   选 v8/v7 → 从 `assets/wexguard_v8.so` 释放到 `cache/.wexfnw<随机10>` →
   `NativeFile.prepareForLoad`（`chmod 320`=`0500`，**不加密**）→ `System.load`。

7. **必须补 okhttp3 + okio**：spider 实现直接依赖 `okhttp3.Request$Builder`。
   `com.squareup.okhttp3:okhttp:3.14.9`（Apache-2.0）+ `com.squareup.okio:okio:1.17.2`（Apache-2.0）。

8. **调用顺序**：`DexNative.getLoader(app)` → `DexNative.getSpider(loader, "<Xxx>Guard")`
   → `spider.init(context, "")` → `homeContent/searchContent/...`

9. **`Looper.prepare()`** 先于一切（部分源需要），但 `BiliGuard` 仍需完整 Looper 循环。

### 运行命令

```bash
adb push guard.jar        /data/local/tmp/guard.jar        # 伪装 JAR
adb push wexguard_v8.so   /data/local/tmp/libDexNative.so  # 改名，供 loadLibrary("DexNative")
adb push classes.dex      /data/local/tmp/guardloader.dex  # 本项目 d8 产物
adb shell chmod 755 /data/local/tmp/libDexNative.so
adb shell "cd /data/local/tmp && \
  CLASSPATH=/data/local/tmp/guard.jar:/data/local/tmp/guardloader.dex \
  LD_LIBRARY_PATH=/data/local/tmp \
  app_process /data/local/tmp guardloader.Main com.github.catvod.spider.AiNewHuaJuanGuard"
```

## 仍需解决

1. `BiliGuard`：`Looper.mQueue on a null object reference`，需要 `Looper.loop()` 或专用消息线程
2. `AiQwMkv.searchContent`：站点返回 HTML（该源搜索路径本身有问题，非宿主问题）
3. 部分源 `homeContent` 较慢（`AiQwMkv` 25s），需要缓存与并发控制
4. 鸿蒙侧尚未接入 —— 下一步需要在真机跑常驻 HTTP 服务把上述能力暴露成 API
