# guardloader — csp_*Guard 源最小宿主

用 Android `app_process` 复刻 catvod 宿主加载流程，直接跑 wexguard 加密的 spider，
无需安装 TVBox APK。

## 构建

```bash
AJ=/home/admin/android-sdk/platforms/android-34/android.jar
D8=/home/admin/android-sdk/build-tools/34.0.0/d8
rm -rf out classes.dex && mkdir -p out
javac -nowarn -source 1.8 -target 1.8 -bootclasspath "$AJ" -cp "$AJ" -d out $(find src -name "*.java")
$D8 --min-api 29 --lib "$AJ" --output . $(find out -name "*.class") libs/okhttp.jar libs/okio.jar
```

依赖 jar（Apache-2.0）：
- `libs/okhttp.jar` = com.squareup.okhttp3:okhttp:3.14.9
- `libs/okio.jar`   = com.squareup.okio:okio:1.17.2

## 运行

```bash
adb push <伪装JAR>       /data/local/tmp/guard.jar
adb push <wexguard_v8.so> /data/local/tmp/libDexNative.so
adb push classes.dex     /data/local/tmp/guardloader.dex
adb shell chmod 755 /data/local/tmp/libDexNative.so
adb shell "cd /data/local/tmp && \
  CLASSPATH=/data/local/tmp/guard.jar:/data/local/tmp/guardloader.dex \
  LD_LIBRARY_PATH=/data/local/tmp \
  app_process /data/local/tmp guardloader.Main com.github.catvod.spider.AiNewHuaJuanGuard"
```

不带参数则跑内置的一组典型源。

## 要点

- `src/com/github/catvod/crawler/Spider.java` 是桩基类（Guard 类继承它）
- `FakeApp extends Application` 必须覆盖目录方法，否则 `getCacheDir()` 抛
  `No data directory found for package android`；且必须是 Application 子类，
  因为 `Init.init` 里有 `check-cast Landroid/app/Application;`
- 通过反射把 `Init$Loader` 持有的 Init 单例的三个字段（Application/ClassLoader/DexClassLoader）注入
- `libDexNative.so` 就是改名后的 `wexguard_v8.so`，供 `System.loadLibrary("DexNative")` 命中
