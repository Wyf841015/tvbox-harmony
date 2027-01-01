# JVM Spider 宿主（内嵌 JVM 跑 TVBox catvod spider）

## 结论：本机验证可行

在纯 JVM（无 Android 运行时）里加载 TVBox 的 catvod spider 并调用 `homeContent` 成功：
- `com.github.catvod.spider.HJZhenCai`（花卷）→ 返回 10391 字符真实数据（6分类+筛选）
- `com.github.catvod.spider.Bili` → 成功
- 宿主 shim 来自 emby-tvbox 项目的 spider-host（25 个 android stub + catvod Spider 基类）

## 目录结构

```
tools/jvm-host/
├── src/          Java 宿主源码（SpiderRunner + 25 个 android stub + catvod 基类）
├── lib/          spider jar + json/gson/okhttp/okio/kotlin-stdlib
└── README.md     本文件
```

## 运行时资产

> 当前仓库已提交 `entry/libs/arm64-v8a/jre/` 和 `entry/src/main/resources/resfile/jvm-host/`，
> 克隆后无需再手工拉取即可编译/运行。以下命令保留为将来调整体积策略时的重建参考。

### 1. ohos JDK17（aarch64/musl，API26 验证版）

```bash
cd /tmp
curl -L 'https://gh-proxy.com/https://github.com/LZZLHY/mc-ohos-resources/releases/download/ohos-runtimes/jdk17-ohos-20261027-code1.zip' -o jdk17-ohos.zip
# SHA256 期望: 6f8503d4d85c0bc8228b979a6a5827ad8a3960ad0a231384e76531ca0576f6cf
unzip -q jdk17-ohos.zip -d jdk17-full
# 拷到项目（libs/arm64-v8a/jre/ + cpp/third_party/ohos-jdk/include/）
```

### 2. 编译 Java 宿主（生成 SpiderRunner.class + stubs）

```bash
JH=/usr/lib/jvm/java-17-openjdk-amd64    # 必须用 JDK17（运行时是 AMCL JDK17，class major 必须=61，JDK21编译会major=65导致版本错配）
CP="lib/lmw-classes.jar:lib/*"
$JH/bin/javac -encoding UTF-8 -cp "$CP" -d <resfile>/jvm-host $(find src -name '*.java')
cp lib/*.jar <resfile>/jvm-host/lib/
```

## 签名要求（关键）

内嵌 JVM 的 JIT 需要 `ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY`（受限 ACL 权限）。
当前版本**未声明**该权限——真机 `jreStart` 可能失败（jadx 实测无权限起不来）。
若失败：在 module.json5 声明该权限，并且**先声明权限再生成签名**（顺序反了 profile 里 allowed-acls 为空，安装报 9568289）。

## 真机验证

1. 侧载 `com.wyf.tvbox-*jvmtest.hap`
2. 打开 App → 设置 → 关于 → 🧪 JVM Spider 诊断
3. 点「启动 JVM + 跑花卷 home」
4. 期望：显示 `jreStart: {"ok":true,...}` + 花卷 JSON（含"花卷电影"等分类）

## 已知边界

- 仓库内 JRE 已裁剪为 T2b（11 个模块，约 62MB；原完整 OHOS JDK17 约 106MB），详见下节「精简 JRE（T2b）」
- 花卷 category/detail 需要正确的网盘 ext 配置（继承 Pan 类），home 已验证
- 53% 的 spider 能在纯 JVM 跑（emby-tvbox 实测），其余依赖 Android UI 类

## 精简 JRE（T2b）

保留模块（11 个）：`java.base java.logging java.management java.transaction.xa java.xml java.sql jdk.charsets jdk.crypto.ec jdk.localedata jdk.management jdk.unsupported`。

- 删除：`bin/`（启动器）、`lib/ct.sym`、`lib/classlist`、`lib/jfr/`、`lib/jvm.lib`、`lib/tzmappings`、GUI/调试/工具/网络服务等原生库（awt/fontmanager/freetype/jdwp/attach/instrument/agent/rmi/jaas/prefs 等）、无关模块 `legal/`；
- 保留：`conf/`、`lib/security/cacerts`、`lib/tzdb.dat`、`lib/jspawnhelper`、`libjsig.so`、`libffi.so.8`、`libc++_shared.so`、`libjimage.so`、`libzip.so`；
- `lib/modules` 由 OHOS 17.0.19 原镜像解包类树重建（**不能用 jlink**：宿主 JDK 的 `jmods` 会把类替换成 17.0.2，且 `jimage` 只有 extract/list/verify 没有 create）：
  1. `jimage extract <ohos jre>/lib/modules` 解包，按 11 个模块复制平铺类树到 `t2b_src`；
  2. 用宿主 JDK 17 编译运行 `tools/jvm-host/jimage-tool/RecreateImage.java`（`ImageFileCreator.recreateJimage` + `DirArchive`，内部 API 需 `--add-exports`，编译/运行命令见文件头注释），压缩级别取 `"1"` = strings-only（`lib/modules` 40,995,733 字节；`"2"` = strings+zip 为 24.9MB 但真机 `JNI_CreateJavaVM` 崩在 `libjimage.so` 的 `ZipDecompressor::decompress_resource`，原因是 `libjimage.so` 内部 `dlopen("libzip.so")` 裸名在 `moduleNs_default` 找不到，故只能用 strings-only）；
  3. 替换 `jre/lib/modules`，`legal/` 只保留 11 个模块目录，`release` 写 `JAVA_VERSION="17.0.19"` 与 `MODULES="..."`；
  4. `jvm-options.txt` 必须加 `-Djdk.system.module.finder.disableFastPath=true`：镜像内未重建的 `SystemModules$all/SystemModulesMap` 仍描述裁剪前全部模块，会被当成「存在但缺类」的幽灵模块（如 `jdk.management.jfr`），导致 `ManagementFactory`/ServiceLoader 报 Provider not found；关掉快路径后按镜像内 `module-info.class` 重新解析。
- 真机验证（解释模式与 JIT 模式均通过）：诊断页 12 项全绿（含 ⑧ `jdk.management` 运行时状态、① 花卷 home 19220 字、⑩ 信号桥、⑪ UTF-8）；`[JvmBoot] JIT 启动成功`、`boot result=true`。


## dex2jar 补丁（必须）

运行时 jar 转换走内置 dex2jar 2.4，但 R8 产物里 `new-instance X` + `invoke-direct Super.<init>`
会让 dex2jar 把 new 的类型换成超类（abstract 类 → InstantiationError；TypeToken 匿名子类 →
IllegalStateException）。补丁源码与脚本在 `dex2jar-patch/`（改 InvokeExpr/NewTransformer/IR2JConverter
3 处），打包运行时资产后必须执行：

```bash
bash tools/jvm-host/dex2jar-patch/apply.sh   # 给 resfile/jvm-host/lib 的 dex-ir/dex-translator jar 打补丁
```

补丁后 85 个 guard 类 homeContent 从 1 OK → 63 OK。
