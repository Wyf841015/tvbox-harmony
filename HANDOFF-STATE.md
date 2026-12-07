# 鸿视（tvbox-harmony）交接状态文档

> **第一件事：读 [HANDOFF-VERIFY.md](HANDOFF-VERIFY.md)，按那里的顺序做真机验收。**
> 本文档只回答「项目到哪一步了」，验收操作、预期、边界全部在那一份里。

**适用边界 / 快照时间：2026-12-07 08:35 CST。** 本文件是此刻本机实测的快照，
不是永久事实。任何路径、SHA、端口、设备状态，接手人都要先按 §2 的命令复核一次再信。

---

## 1. 速览（诚实口径）

| 项 | 状态 |
|---|---|
| 项目 | 鸿视 `com.wyf.tvbox` v0.1.0，ArkTS / HarmonyOS NEXT (API 26) |
| 工程根 | `/vol3/1000/hermes/tvbox-harmony` |
| 本轮工作 | 全面代码审查 P0→P1→P2，共 **4 个 commit**，全部编译通过 |
| 测试基线 | **4 文件 / 17 断言，全通过**（2026-12-07 08:33 实测，见 §4） |
| 构建 | `BUILD SUCCESSFUL`，未签名 HAP 14,368,243 字节 @ 08:26 |
| **设备证据** | **零。本轮所有改动一次都没上过真机** —— 编译通过只证明语法，不证明行为 |
| 设备状态 | `hdc list targets` = `[Empty]`；`192.168.1.62:41389` 与 `:5555` 均 `Connect failed` |
| 远端 | `main = cfa874e`（旧快照），本地领先 **4 commit**，**未推送** |

**必须区分两种证据**：本轮交付的是「代码证据 + 编译证据 + 单测证据」，
**没有实测证据**。下表的修复项请按 §验收清单逐条在真机确认，不要因为「测试过了」就跳过。

---

## 2. 环境事实（全部在本机实跑过，命令照抄即可）

```bash
# 工程身份
cd /vol3/1000/hermes/tvbox-harmony
grep -n "bundleName\|versionName\|versionCode" AppScope/app.json5
#   "bundleName": "com.wyf.tvbox"
#   "versionName": "0.1.0"    "versionCode": 1000

# HEAD 与源码最后改动
git log --oneline -1                          # 92c8985
git log -1 --format=%ad --date=iso -- entry/src/main/ets   # 2026-12-07 08:29:38 +0800
git status --short                            # 见 §7「工作树里的无关改动」

# 远端（注意：origin/main tracking 已 gone，但 remote URL 还在）
git remote -v                                 # https://gh-proxy.com/https://github.com/Wyf841015/tvbox-harmony.git
GIT_TERMINAL_PROMPT=0 timeout 30 git ls-remote \
  https://gh-proxy.com/https://github.com/Wyf841015/tvbox-harmony.git refs/heads/main
#   cfa874e926d85e76627744062a710b4d80c49b9e  refs/heads/main
```

### 构建命令（**唯一正确的一条**）

```bash
CLT=/vol2/1000/DevEco/toolchains/v26/command-line-tools
cd /vol3/1000/hermes/tvbox-harmony
"$CLT/bin/hvigorw" assembleHap --no-daemon
```

产物落点：`entry/build/default/outputs/default/entry-default-unsigned.hap`

**严禁**用 `/vol2/1000/DevEco/scripts/build.sh` 编本工程——该文件第 6 行硬编码
`PROJ=/vol3/1000/hermes/legado-harmony`，会编出 21MB 的 legado 包然后告诉你「编译成功」。
历史上已踩过一次。

### 签名材料（在仓库外，仓库内 grep 永远找不到）

| 材料 | 路径 | 说明 |
|---|---|---|
| profile | `/vol2/1000/DevEco/sign/com.wyf.tvbox.p7b` | bundle-name = `com.wyf.tvbox` ✅，**华为 AppGallery 签发**的 debug profile |
| profile 源 JSON | `/vol2/1000/DevEco/sign/profile-tvbox.json` | type=debug，有效期 2026-11-27 → 2027-11-27（当前有效） |
| 配套 keystore | `/vol2/1000/DevEco/sign/app.p12` | **密码不在仓库**，需向用户索取，通过 `WYF_KEYSTORE_PWD` 环境变量传入 |
| 不配套的 keystore | `xiaobai.p12` / `xiaobai-debug.cer` | OpenHarmony 自签名链。拿它签华为 profile 会报 `9568322 signature verification failed due to not trusted app source` |

**证书配对关系（实测）**：`com.wyf.tvbox.p7b` 内嵌的 development-certificate 主体是
华为开发者账号证书；`xiaobai-debug.cer` 是 Huawei CBG Root CA G2 自签链，**两者不是一对**。
必须走 `app.p12` + `com.wyf.tvbox.p7b`，密码问用户要，**不要猜、不要写进任何文件**。

**keytab 别名不确定**：参考脚本 `rebuild-install-wyf.sh` 默认是 `xiaobai`（那是给自签链用的），
`app.p12` 的真实别名请用 `keytool -list -keystore /vol2/1000/DevEco/sign/app.p12 -storetype pkcs12`
查看后再填。别照抄脚本默认值。

**设备 UDID 风险**：debug profile 常绑设备 UDID。换一台真机若装不上并报 profile 相关错误，
需要在 DevEco 里为**新设备 UDID**重新生成 profile，不是 HAP 的问题。

签名命令模板（别名与密码确认后）：

```bash
D=/vol2/1000/DevEco/sign
JAR=/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar
WYF_KEYSTORE_PWD=<向用户索取> java -jar "$JAR" sign-app -mode localSign \
  -keyAlias <用 keytool 查到的别名> -keyPwd "$WYF_KEYSTORE_PWD" \
  -keystoreFile "$D/app.p12" -keystorePwd "$WYF_KEYSTORE_PWD" \
  -profileFile "$D/com.wyf.tvbox.p7b" \
  -inFile <unsigned.hap> -outFile <signed.hap> \
  -signAlg SHA256withECDSA -compatibleVersion 26
```

---

## 3. 产物状态（判断是否含本轮改动）

```
entry/build/default/outputs/default/entry-default-unsigned.hap
  14,368,243 字节   mtime 2026-12-07 08:26
  SHA256 ca21c30edde12ae3a17b538b620a97807b6a1f2d0d6be0748b6c336963eda131
```

**产物是否过期：否。** 实测链条：产物 08:26 构建 → 源码最后提交 08:29:38 →
中间未再改源码目录 → 此后仅新增文档。判据是「产物之后源码还有没有改动」，
不是「产物比提交新」——正常的「先构建后提交」流程下产物天然早于提交时间。

**但它是未签名的**，装不进真机。接手人必须按 §2 重签，不要用 `/vol2/1000/DevEco/hap/`
里那个 `com.wyf.tvbox-0.1.0-20261206-221009.hap`（14,329,448 字节，12-06 的旧包，
**不含本轮 4 个 commit 的任何修复**）。

确认装对了（装完执行）：

```bash
HDC=/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc
$HDC list targets                                  # 必须非空
$HDC -t <target> shell "bm dump -n com.wyf.tvbox | grep -E 'versionName|updateTime'"
```

---

## 4. 测试基线（实测，接手人照这个数比对）

```bash
cd /vol3/1000/hermes/tvbox-harmony
node /home/admin/.hermes/skills/project-handoff-documentation/scripts/fail-closed-test-baseline.js \
  --dir=scripts/parse-tests --pattern=.test.js
```

输出（2026-12-07 08:33 实测）：

```
文件数: 4  断言: 17 通过 / 0 失败
结论: 全部通过（每个文件都明确报告了 0 失败）
```

四个文件：`diagnostic.test.js`(3) / `parsers.test.js`(5) / `preprocess.test.js`(4) / `shim.test.js`(5)。

**注意**：这些是 `node --test` 的 TAP 摘要格式（`ℹ pass N` / `ℹ fail N`），
我已把该格式补进 fail-closed 脚本的 `parseCounts()`。如果你那里脚本报 `UNPARSED`，
说明用的是旧脚本——按「解析不出一律算失败」的口径，**不要手动把它当通过**，
先更新脚本再取基线。

**基线只覆盖解析器层**，不覆盖 `entry/src/main/ets/` 下的 UI / 引擎代码。
本轮 4 个 commit 改的全是后者，所以这 17 个断言**不能证明本轮改动正确**——
真机验收是唯一剩下的验证手段。

---

## 5. 本轮已完成的 4 个 commit（代码证据）

| commit | 内容要点 |
|---|---|
| `c575452` | **P0 4 条**：HtmlDom 标签截断死循环；jar 缓存串号（URL 指纹）；dexvm 实例 `destroy()` 释放；10 个页面窗口 `avoidAreaChange` 匿名监听累积泄漏 |
| `72d94a5` | **P1 12 条**：4xx 误重试；PixelMap 不 release；history upsert 竞态；jar 下载 fd/http 泄漏；loadConfig 递归限深；engineCache / homeCache 上限；QuickJS 双桥表覆盖；亮度退出不复位；退页定时器泄漏 等 |
| `97c6107` | **P2 9 条**：正则缓存；UTF-8 解码乱码；滚动一帧双查；EPG 东八区错 8 小时；`arkts-limited-throw`；配置 save 路径注册 等 |
| `92c8985` | **P2-batch2 4 条**：PreferencesUtil 全类 try-catch；网盘 Cookie 改 AssetStoreKit 加密存储并迁移旧明文；URL 私网校验（三处入口）；HomePage/SearchPage 列表渲染缓存 |

源码标记自检（08:31 实测）：`isXbpqApi` 6 处 / `setWindowBrightness(-1)` 1 处 /
`isPublicHttpUrl` 1 处 / `asset.AssetMap` 4 处。**这些只证明代码在文件里，不证明运行时行为。**

---

## 6. 关键决策与「刻意不做」清单（不要热心补上）

| 决策 | 理由 |
|---|---|
| **不用 LazyForEach**，改用 `cachedRows` / `cachedFiltered` 缓存 | HomePage 是 `Scroll+Column+ForEach` 且内含 banner/标题；`LazyForEach` 只能用于 List/Grid/Swiper/WaterFlow，直接替换会破坏布局。缓存已消除「每次 state 变化重新 slice 全表」的核心开销 |
| **B 路线（dexvm / 换 VM）已终止**，不再深挖 | 528 个未定义外部类中 `java.util` 87 + `java.lang` 85 属 JDK 标准库；纯 Rust dexvm 无 boot classpath，换 VM 也不能让源自动全通 |
| **`bandori-hmos` 不可用** | AGPL-3.0，引入即须开源整个 App |
| **飞书推送不算 bug** | 安装/升级统计上报按设计存在，审计/报障一律排除在待修清单外 |
| **786 行死代码未删** | `EpgUtil`/`M3u8Util`/`ProxyUtil`/`SearchHelper`/`AVPlayerView`/`VodItemDataSource` 外部引用为 0，但删除文件需用户确认，本轮只修了其中真 bug |
| **XBPQ 绝不能继承配置级 jar** | `csp_XBPQ` 靠 `ext` 明文中文规则，`jar.length>0` 会污染 `isCsp`/`isGuard` 判定被 Guard 抢走分发。统一用 `isXbpqApi()`（大小写不敏感）|

---

## 7. 已知坑（都会浪费接手人时间）

1. **编译**：只用 §2 的 `hvigorw` 命令；`build.sh` 编的是 legado。
2. **签名**：profile 与 keystore 必须配对；`xiaobai` 那套签 tvbox 会报 9568322；密码不要写进文件。
3. **旧包假象**：`/vol2/1000/DevEco/hap/com.wyf.tvbox-0.1.0-20261206-221009.hap` 是 12-06 旧包，装了它报的 bug 全是假的。
4. **工作树里的无关改动**：`git status` 会显示 `M scripts/dexvm-poc/Cargo.lock` + `?? scripts/dexvm-poc/lib/` + `?? scripts/dexvm-poc/scripts/`。这是已终止的 B 路线遗留，与 P0/P1/P2 无关，**不要提交、不要删除、不要拿它做基线**。
5. **设备端口每次重连都变**：`41389` 已失效，`5555` 也实测失败。让用户去真机「设置→开发者选项→无线调试」读当前端口，再 `hdc tconn <IP:端口>`。
6. **CEF/WebView 限制**（真机验收时注意）：新窗口/独立窗口模式下 `<script defer>` 可能不执行；`getComputedStyle` 显示 flex 但像素层不渲染；`window.open()` 被拦。侧边栏导航走三层降级，别用常规浏览器行为推断。
7. **用户协作节奏**：单字「继续」= 把当前方向做到底，不要停下来问；同一 bug 类改 3 次不行就换方案，别叠加补丁。

---

## 8. 文档地图

| 文档 | 状态 |
|---|---|
| `HANDOFF-STATE.md`（本文） | ✅ 权威状态，2026-12-07 实测 |
| `HANDOFF-VERIFY.md` | ✅ 权威验收清单，**先读这份** |
| `README.md` | 产品说明（定位/功能/编译/限制），不是交接材料，不要往里塞任务清单 |
| 其他 `HANDOFF-*.md` | 当前不存在；若你在别处看到，按「历史存档」处理，不照它执行 |

---

## 9. 远端交付状态

```
远端 main = cfa874e926d85e76627744062a710b4d80c49b9e  (单 commit 快照，旧)
本地 HEAD = 92c8985666549fe42940888e644cf83bc8404839  (领先 4 commit)
origin/main tracking = gone（但 remote URL 有效，ls-remote 实测通）
```

**本轮未推送**（用户没要求）。要推时先和用户确认：推「源码完整历史」还是再来一次干净快照。
GitHub push 不稳定时优先 `GIT_HTTP_VERSION=HTTP/1.1` + gh-proxy（remote 已配）。
交接的核心是信息可达：**推不上去就把本文件绝对路径交给接手方，他拿到文件即可开工。**
