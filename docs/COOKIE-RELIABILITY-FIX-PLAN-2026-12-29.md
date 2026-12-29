# 鸿视 Cookie 持久化与夸克失效修复方案

> 交接对象：编码 Agent  
> 基线：`/vol3/1000/hermes/tvbox-harmony`，分支 `main`，HEAD `c3d1dc1`（2026-12-29）  
> 本文只是修复方案，**尚未改任何业务代码**。先读 `AGENTS.md`、`HANDOFF.md`、`docs/DEV-EXPERIENCE.md`。  
> 目标：修复夸克 Cookie 刷新后丢失、旧 Cookie 反向覆盖、手动保存不规范化，以及相关的凭证一致性/可靠性问题。

## 0. 硬约束

1. **只改本方案涉及的文件**，不要顺手改播放器、首页、直播、UI 样式或无关重构。
2. 保持现有 `PanConfig` 的偏好键 `pan_cred_v2_<kind>` 和 JSON 字段兼容，不能让已登录用户升级后丢 Cookie。
3. 禁止把 Cookie、token、签名密码、密钥写进日志、文档、仓库。日志只允许长度、哈希前缀或“changed”。
4. `PanConfig` 仍是 App 侧凭证的持久化来源；`Wex_quark_cookie` 等 JVM 键的命名必须保持，Guard spider 依赖这些键。
5. 构建必须后台执行 + `--no-daemon`；当前 Linux 机器命令见 §6。
6. 用户未明确要求前不要 `git push`；提交信息按 `HANDOFF.md` §5 格式。
7. 真机未连接时不要伪造“真机已验证”；按 §6.3 标注未验证项。

## 1. 已确认的根因（按严重度）

### P0-1 JVM 刷新后的夸克 Cookie 没有回写 App

Guard spider 会在请求夸克 `auth/pc/flush` 后读取 `Set-Cookie`，把新 Cookie 写回 `Wex_quark_cookie`：

- `.decompiled/guard/com/github/catvod/spider/merge/s0/a.java:613-641`
- `.decompiled/guard/com/github/catvod/spider/merge/i0/i.java:343-358`
- `.decompiled/guard/com/github/catvod/spider/MyPan$QuarkMineProvider.java:188`

但内嵌 JVM 的 `SharedPreferences` 是纯内存桩：

- `tools/jvm-host/src/android/content/Context.java:35-38`
- `tools/jvm-host/src/android/content/SharedPreferences.java`：`Impl` 用内存 `HashMap`

App 侧 `PanCredentialBridge` 只有 App → JVM 单向同步：

- `entry/src/main/ets/utils/PanCredentialBridge.ets:134-172`
- `PanCredentialBridge.ets:141-152`：从 `PanConfig.getSync()` 构造 `Wex_*`，并无条件写 `quark_cookie.txt`
- `PanCredentialBridge.ets:160-166`：比较 `lastSynced` 后调用 `jvm.setPanCredentialsAsync()`
- `tools/jvm-host/src/SpiderRunner.java:249-262`：用传入 JSON 覆盖 `NewWexFnw_preferences` 中的键

后果：JVM 内存里的刷新 Cookie 从未进入 `PanConfig`；App/JVM 重启、`resetPanCredentialSync()` 或任意凭证变更后，旧 Cookie 会重新覆盖新 Cookie；`quark_cookie.txt` 也一直写的是 App 侧旧值。

### P0-2 App 侧 `QuarkClient` 丢弃 `Set-Cookie`

- `entry/src/main/ets/api/pan/PanHttp.ets:120-126` 已把响应头解析成 `setCookies: string[]`；
- 但全仓库没有消费 `setCookies` 的代码；
- `entry/src/main/ets/api/pan/QuarkClient.ets:49-91` 所有请求都使用静态的 `cred.cookie`，不合并响应 `Set-Cookie`。

因此走 App 直链解析路径的夸克 Cookie 永远不会自动刷新。

### P0-3 手动保存/登录捕获缺少规范化与失败处理

- `entry/src/main/ets/pages/PanConfigPage.ets:282-300` 的 `saveCookieKind` 只做 `.trim()`，不会去掉 `Cookie:` 前缀、换行、引号等从浏览器复制出来的常见噪声。Guard 侧解析是能去掉 `Cookie:` 前缀的。
- `entry/src/main/ets/pages/PanLoginPage.ets:300-305` 调用 `PanConfig.set(cred)` 不检查 boolean 返回值，写入失败仍提示“凭证已保存”，并且没有调用 `resetPanCredentialSync()`。
- `PanConfigPage.ets:310-313` 的 `isLogged()` 只判断字符串非空；`updatedAt` 是保存时间，不是服务端有效期，过期 Cookie 仍显示“已登录”。

### P1-1 Preferences 被两个进程共用

- `entry/src/main/module.json5:60`：`MpvPlayerAbility` 的 `process` 是 `:mpv`；
- `entry/src/main/ets/utils/PreferencesUtil.ets:8`：主进程和 `:mpv` 进程都使用 `weiyingshi_prefs`；
- `MpvPlayerPage.ets` 会写入 `mpv_hwdec`、`danmaku_enabled`、`mpv_loop_mode` 等偏好；
- HarmonyOS Preferences 官方文档明确说明不是多进程安全的，可能出现文件损坏或旧快照覆盖新数据。播放器进程存在把 `pan_cred_v2_*` 覆盖回旧值的风险。

### P1-2 备份/清除会回滚或遗留凭证

- `entry/src/main/ets/utils/BackupService.ets:191-224`：备份导出全部 Preferences（含 `pan_cred_v2_*`），同时又单独导出 `pan` 凭证；
- `BackupService.ets:246-264`：恢复先写 Preferences，再写 `pan` 凭证；旧备份会回滚 Cookie；
- `entry/src/main/ets/utils/AppReset.ets:97-124`：删除“其他偏好设置”时会删 `pan_cred_v2_*`，但没有清理 `PanConfig.credCache`。

### P2-1 凭证明文保存

`PanConfig` 当前直接把 Cookie 写入 Preferences，备份 JSON 也包含网盘凭证。不是夸克失效的直接根因，但属于附带安全风险，修复时不要顺手扩大到加密重构；可放在后续任务。

## 2. 目标架构

必须把“App 保存”和“JVM 运行期刷新”两条路都打通，并规定冲突优先级：

```text
用户保存/登录/清除
  → PanConfig（Preferences 持久化）
  → PanCredentialBridge（force 推送）
  → JVM Wex_*（Guard spider 使用）

Guard spider flush/fetch
  → JVM Wex_* 内存更新
  → jvm.getPanCredentialsAsync()
  → pullPanCredentialsFromJvm()
  → PanConfig（持久化）+ quark_cookie.txt / Node / 后端按需同步

QuarkClient 请求
  → PanHttpResponse.setCookies
  → mergeCookieHeader()
  → PanConfig（持久化）
```

冲突规则：

1. **普通同步**：先 pull JVM 最新值，再决定是否 push；不得用 App 旧值覆盖 JVM 新值。
2. **用户主动保存/清除**：`resetPanCredentialSync()` 设置 `forcePushNext = true`；下一次同步跳过 pull，强制把用户值推给 JVM（清除时为所有 `Wex_*` 推空串）。
3. pull/push 必须串行化（模块级 Promise 链或单飞锁），避免同时读写 `lastSynced` / `PanConfig.credCache`。
4. 只有 Cookie 值实际变化时才更新 `updatedAt` 并写盘；轮询/读取不能刷新 `updatedAt`。
5. `quark_cookie.txt` 只在内容变化或 force 时重写；不得每次同步无条件写旧值。

## 3. 工作包 A：JVM → App 读取通道

### A1. `tools/jvm-host/src/SpiderRunner.java`

新增静态方法：

```java
public static String getPanCredentials()
```

要求：
- 通过 `android.app.Application.getInstance().getSharedPreferences("NewWexFnw_preferences", 0)` 读取；
- 遍历 `getAll()`，收集 key 以 `Wex_` 开头的项；
- 返回 JSON：`{"ok":true,"values":{"Wex_quark_cookie":"...","Wex_ucpan_cookie":"..."}}`；
- 异常返回 `{"ok":false,"error":"..."}`，不能向 JNI 抛异常；
- 只读取，不修改 SharedPreferences。

### A2. `entry/src/main/cpp/jvm_napi.cpp` + `entry/obfuscation-rules.txt`

- `jvmAsyncInvoke` 增加 `kind == 6` 分支，调用 `SpiderRunner.getPanCredentials`（无参数，返回字符串）；
- 增加 `GetPanCredentialsAsync`（参照 `SetPanCredentialsAsync` / `jvmAsyncStart(..., 6, 0)`），并导出 `getPanCredentialsAsync`；
- 必须把新方法名加入 `entry/obfuscation-rules.txt` 的两份 keep 列表（`-keep-property-name` 和另一处，当前 `setPanCredentialsAsync` 在 252/269 行附近）。漏掉会发布混淆后调用失败。

验收：
- 编译通过；
- 真机日志中 `PanCredentialBridge -> JVM` 之后能看到 pull 返回 `ok:true` 且值长度非零（日志只打长度）；
- JVM 未启动时返回 `ok:false`，调用方静默跳过。

## 4. 工作包 B：App 凭证桥双向同步

### B1. `entry/src/main/ets/utils/PanCredentialBridge.ets`

1. 新增：
   ```ts
   export async function pullPanCredentialsFromJvm(): Promise<number>
   ```
   返回本轮成功持久化的凭证数量（0 表示无变化/未启动/失败）。

2. pull 实现：
   - 调用 `jvm.getPanCredentialsAsync()`；返回不是 `"ok":true` 时直接返回 0；
   - 解析 `values`；用 `JVM_PREF_KEYS` 的反向映射找到 kind；
   - 仅处理非空值且 `value !== cred.cookie`（`ali` 对应 `cred.token`）的项；
   - 只覆盖 `cookie`（`ali` 覆盖 `token`），调用 `PanConfig.set(cred)` 持久化；
   - 同步更新该 kind 对应的 `quark_cookie.txt` / `uc_cookie.txt` / 其他文件凭证（复用 `writePanFiles`，只写变化文件）；
   - 不写 Cookie 明文日志，只记录形如 `pull quark len=<n> changed=1`。

3. `syncPanCredentialsToJvm()` 改造：
   - 保留 5 秒节流，但 `forcePushNext` 时必须绕过节流；
   - 非 force 时先 `await pullPanCredentialsFromJvm()`（单飞锁内），再构造 `obj` 和 `panFiles`；
   - 增加 `lastFilesSig`（`JSON.stringify(panFiles)` 或摘要）；仅当 `forcePushNext` 或 `lastFilesSig` 变化时调用 `writePanFiles`；
   - `json === lastSynced` 且文件未变化且非 force 才 return；
   - `jvm.setPanCredentialsAsync(json)` 成功后才更新 `lastSynced` / `lastFilesSig`，并清除 `forcePushNext`；
   - JVM 未启动（返回 `ok:false`）时不要标记已同步、不要清除 force。

4. `resetPanCredentialSync()`：
   - 设置 `lastSynced = ''`、`lastChecked = 0`、`forcePushNext = true`；
   - 保持导出函数签名不变，现有调用方不用改。

5. 所有异步入口在一个模块级链上排队：
   ```ts
   let credChain: Promise<void> = Promise.resolve();
   ```
   防止 `JvmSpider` 的 pull 和 `SourceViewModel` 的 push 并发交错。

### B2. `entry/src/main/ets/api/JvmSpider.ets`

在 `jvmCall()` 成功返回后（`JvmSpider.ets:437-461`）触发一次 pull：

- 完成后调用 `pullPanCredentialsFromJvm().catch(() => {})`；
- 加 300ms 防抖/单飞，避免一次搜索并发 10 个 JVM 调用就发 10 次 getPanCredentials；
- 不要因为 pull 失败影响 spider 返回结果；
- 注意 `PanCredentialBridge` 不要反向 import `JvmSpider`，避免循环依赖。

验收：Guard spider 刷新一次 Cookie 后，无需重启 App，下一次普通同步/页面查看能看到新 Cookie。

## 5. 工作包 C：QuarkClient 与手动输入

### C1. 新增 Cookie 工具（建议 `entry/src/main/ets/util/CookieUtil.ets`）

导出两个纯函数，便于静态审查：

1. `normalizeManualCookie(raw: string): string`
   - 去首尾空白和 BOM；
   - 若以 `Cookie:`（大小写不敏感、允许前导空白）开头，去掉前缀；
   - 去掉 `\r`/`\n`，合并多余空白；
   - 去掉成对的外层引号（可选，但不要破坏值中合法引号）。

2. `mergeCookieHeader(current: string, setCookies: string[]): string`
   - 把 `current` 解析为有序 `name -> value` 表；
   - 对每条 `Set-Cookie` 取分号前第一段，解析 `name=value`；
   - 同名覆盖；`Max-Age=0` 或空值删除该 name；新 name 追加；
   - 输出 `name=value; name2=value2`，保持已有顺序。

验收用例（至少人工/脚本覆盖）：
- `Cookie: __puus=abc\nfoo=bar` → `__puus=abc foo=bar` 为合法 header 值；
- 旧 Cookie 有 `a=1; b=2`，Set-Cookie `a=9; Path=/` → `a=9; b=2`；
- Set-Cookie `b=; Max-Age=0` → 删除 `b`；
- 空 `setCookies` 返回原值。

### C2. `entry/src/main/ets/api/pan/QuarkClient.ets`

- 在每次 `panRequest` / `panPostJson` 拿到 `PanHttpResponse` 后，处理 `resp.setCookies`；
- 合并进 `cred.cookie`，仅当值发生变化时 `await PanConfig.set(cred)`（Quark 和 UC 共用该规则）；
- 至少覆盖：`getStoken`、`getFirstFileInfo`、`getDownloadUrl`，以及 UC 分支实际发请求的方法（`getUcUt`、`createUcTempFolder`、`saveUcShareFile`、`pollUcTask`、`getUcTvStreamUrl` 等）；
- 不要求现在额外新增 `auth/pc/flush` 主动刷新；Guard spider 已处理刷新，先把已有响应的 Cookie 接住。若后续验证确认直连 API 也会在业务响应返回 `Set-Cookie`，自然生效。
- 合并后同时更新 `quark_cookie.txt`/`uc_cookie.txt`（可调用 B1 的导出写文件函数，或标记 dirty 让下一次同步写）。

### C3. 保存入口

`PanConfigPage.ets:282-300`：
- `saveCookieKind` 对 `src.cookie` 使用 `normalizeManualCookie()`；
- 保存成功后调用 `resetPanCredentialSync()`，再 `await syncPanCredentialsToJvm()`（JVM 未启动时函数内部静默跳过）；
- 仍保留现有 `PanConfig.set` 失败提示，不要把“写入失败”显示成成功。

`PanConfigPage.ets:303-308` `clearKind`：
- 已有 `PanConfig.clear` + `resetPanCredentialSync`；追加一次 `syncPanCredentialsToJvm()`，确保空值同步到 JVM（不是只等下一次请求）。

`PanLoginPage.ets:300-305`：
- 检查 `PanConfig.set` 返回；失败 toast “保存失败”，不要设置 `captured=true`；
- 成功后调用 `resetPanCredentialSync()` 和 `syncPanCredentialsToJvm()`（可与 `syncCatVodCredentials()` 并行或串行）；
- 日志不要打印 Cookie。

## 6. 工作包 D：验证与回归

### 6.1 基线

- 当前 HEAD：`c3d1dc1`。
- 测试基线命令：
  ```bash
  cd /vol3/1000/hermes/tvbox-harmony
  node --test scripts/parse-tests/*.test.js
  ```
  当前已知 `download-validate.test.js` 有历史失败断言，**不要改松**；它不属于 Cookie 回归。
- 工作区原状态：仅未跟踪 `Release/`；不要提交或打包它。

### 6.2 编译

当前 Linux 编译环境：

```bash
cd /vol3/1000/hermes/tvbox-harmony
source /vol2/1000/DevEco/scripts/env.sh
PATH=/usr/bin:$PATH /vol2/1000/DevEco/toolchains/v26/command-line-tools/bin/hvigorw assembleHap \
  --mode module -p product=default -p module=entry@default --no-daemon
```

要求：
- 后台执行，日志看到 `BUILD SUCCESSFUL`；
- 签名 HAP 输出：`entry/build/default/outputs/default/entry-default-signed.hap`；
- 按当前约定复制到 `/vol2/1000/DevEco/hap/com.wyf.tvbox-0.12.0-<时间戳>.hap` 并 `chmod 644`；
- 可用设备才安装：
  ```bash
  HDC=/vol2/1000/DevEco/toolchains/v26/command-line-tools/sdk/default/openharmony/toolchains/hdc
  $HDC list targets
  $HDC install -r entry/build/default/outputs/default/entry-default-signed.hap
  $HDC shell "aa start -a EntryAbility -b com.wyf.tvbox"
  ```
- 本文写作时设备 `192.168.1.62` 曾断开；接手时先 `list targets`，连不上要如实报告“真机未验”。

### 6.3 验收清单

按风险排序，逐条给结果：

| # | 场景 | 操作 | 通过标准 |
|---|---|---|---|
| 1 | JVM 刷新持久化 | 用夸克源解析/播放一次会触发 Guard flush 的内容；查看日志和设置页“查看凭证” | `pull quark len=<n> changed=1`；`PanConfig` 中 Cookie 更新；`quark_cookie.txt` 同步更新；重启 App 后仍使用新值 |
| 2 | 重启不复活旧 Cookie | 完成 #1 后 `aa force-stop` 再启动；触发一次同步/播放 | 不出现旧 Cookie 覆盖新 Cookie；日志长度与 #1 一致；夸克播放成功 |
| 3 | 普通同步不覆盖 JVM | 不改设置，连续触发至少 2 次 5 秒间隔以上的源请求 | `PanCredentialBridge` 不写入旧 `Wex_quark_cookie`；无 `pull/push` 读改写回退 |
| 4 | 手动保存 force 推送 | 在设置页粘贴新 Cookie（带 `Cookie:` 前缀）并保存 | 保存值已去前缀/换行；保存后立即读取 JVM 为新值；重启后仍为新值 |
| 5 | 手动保存失败 | 模拟 Preferences 写入失败（仅在测试环境） | 提示失败，不显示成功，不更新 `captured`/页面登录态 |
| 6 | 清除登录 | 设置页清除夸克，重新进入播放页/重启 | App 偏好、`quark_cookie.txt`、JVM `Wex_quark_cookie` 均为空；不会自动复活旧 Cookie |
| 7 | QuarkClient 接收 Set-Cookie | 用 mock/真机触发返回 `Set-Cookie` 的 Quark 路径请求 | `cred.cookie` 同名键更新，旧键保留，随后请求带新值 |
| 8 | 其他网盘回归 | UC/Baidu/Ali/115 登录、保存、播放各一次 | 原功能不受影响；没有把 quark 的 key/逻辑误套到其他 kind |
| 9 | Node/后端同步回归 | 触发 Node 源和 T4 后端源解析 | 手动保存仍能同步；自动刷新后下一次对应路径能拿到新 Cookie（若本轮实现回调，则验证日志/结果） |
| 10 | 备份恢复 | 备份、改 Cookie、恢复旧备份 | 行为符合预期；至少不能因 Preferences 重复字段引入意外覆盖（若本轮未改，明确标未修） |

### 6.4 可观测日志（只打长度/变化）

建议在 `PanCredentialBridge` 使用固定 tag（如 `PanCredentialBridge` / `YSC`），输出：

```text
PanCredentialBridge -> JVM {"ok":true,"n":...} quarkCookieLen=...
PanCredentialBridge pull {"ok":true,"changed":1} quarkLen=...
```

**禁止**输出 Cookie 前缀以外的明文，禁止输出完整 `Set-Cookie`。

## 7. 建议提交拆分

按工作包独立提交，每步先编译（不要求每步都真机）：

1. `feat: 增加 JVM 凭证读取通道`  
   `SpiderRunner.java` + `jvm_napi.cpp` + `obfuscation-rules.txt`
2. `fix: 凭证桥双向同步并禁止旧 Cookie 覆盖新 Cookie`  
   `PanCredentialBridge.ets` + `JvmSpider.ets`
3. `fix: QuarkClient 接收 Set-Cookie 并规范手动 Cookie`  
   `CookieUtil.ets` + `QuarkClient.ets` + `PanConfigPage.ets` + `PanLoginPage.ets`
4. `docs: 记录 Cookie 修复验证结果`（若需要）

提交信息按 `HANDOFF.md` §5 的 `fix: ...` + `【更新内容】/【影响范围】/【验证】` 格式。不要改版本号，不要打包外发，除非用户另说。

## 8. 暂不做 / 后续项

以下问题已识别，但**不要混进本轮 P0 修复**，避免扩大范围：

- 将 `:mpv` 进程的偏好文件与主进程拆分（P1，涉及 `MpvPlayerPage` 多处调用，需单独评估）。
- `BackupService` 将网盘 Cookie 排除/加密，以及 `AppReset` 清理 `PanConfig.credCache`（P1/P2）。
- 对 `PanConfig` 做加密存储或系统密钥库改造（P2）。
- 为夸克/UC 增加主动刷新周期或定时校验（P2，需按服务端实际行为另定）。
- 不修改 `release` 产物、不修改版本号、不推送 GitHub。

## 9. 接手 Agent 第一步

1. 先读本文 §1 和对应源码，确认行号仍存在（代码可能已变动）；
2. 从工作包 A 开始实现，完成 A 后先编译验证 JVM 读取通道；
3. 完成 B/C 后再按 §6.3 做真机回归；
4. 报告时必须分开写：
   - **代码证据**：改了哪些文件、编译/单测结果；
   - **真机证据**：装了哪个 HAP、哪些场景实际点过、日志或截图；
   - **未验证项**：设备不可达或未覆盖的路径。
