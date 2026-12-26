# 海阔规则引擎 · 官方规格对照审计（2026-12-26）

> 参考基准：`hjdhnx/hiker-miniapp-spec`（从官方 `海阔视界_V8.83_C5598_db53-64位.apk` 逆向下来的规格，含 `docs/05-JS运行时与API规范.md`、`docs/08-复刻实施指南.md` §11「常见误判清单」49 条、`data/col-types.json`、`data/injected-globals.json`）。
> 对照对象：本工程 `tools/jvm-host/src/hiker/*.java`、`tools/jvm-host/src/com/github/catvod/spider/HikerRule.java`、`entry/src/main/resources/resfile/jvm-host/hiker/Hikerurl.js`。
> 说明：本文件为审计时快照（未改动实现代码时的基线）；仓库仍有云享4K 多线路未提交改动及 `91cfa1c`（未推送）。**P0 落地结果见文末 §7 回填。**

## 1. 量化对照总览

| 维度 | 官方 APK 8.83 | 本工程当前 | 结论 |
|---|---:|---:|---|
| `@JSAnnotation` API（Java 名） | 159 | 已注册 155 `case` + 部分仅 JS 侧实现 | 差 29 个 JS 可见名（见 §2） |
| JS 可见名（含 alias） | 175（159 + 16 净新增 alias） | 146 / 175 精确对齐 | 缺 29，另 1 个语义错 |
| `alias` 覆盖 | 17 处声明 / 16 净新增 | 14 个正确 / 2 个缺失 / 1 个语义错 | `ewr`、`fcbw` 缺；`refresh` 错 |
| 注入全局变量 | 27 | 26 | 缺 `MY_INDEX` |
| 隐形注入键 | 7 类 / 68 处 | 7 类齐备 | 对齐 |
| `$` 工具 | 8 静态 + 10 实例 | 8 静态 + 10 实例（含 `param` 扩展） | 主体对齐，模块系统简化 |
| `plugin.js` 导出 | 28 | 24 | 缺 `console`、`config0`、`cacheCode`、`isFromHistoryPage` |
| `getColTypes()` | 55（57 减 `header`/`footer`） | 53 | 缺 3、多 1 |
| `col_type` 枚举 | 57 + `custom` | 53 | 见 §3.4 |
| URL scheme / 路由步骤 | 30+ / 13 步 | 30 / 13 步 | 主体对齐 |
| `MY_TICKET` UUID 反查表 | 是 | 是（`HikerRuntime.TICKET_TITLE`） | 对齐 |

## 2. 缺失的 API（29 个 JS 可见名）

### 2.1 P0 — 影响真实规则解析，建议优先补

| 名称 | 官方语义 | 影响 |
|---|---|---|
| `_pdfh` / `_pdfa` / `_pdfl` / `_pd` | 第二套选择器实现（`HtmlParser`），语法与 `pdfh/pdfa/pdfl/pd`（`CommonParser`）不同；规格 §6 §9 明确「两套实现，语法不同」「空命中 `'[]'`」 | 使用新版 `_pdfh` 系写法的规则直接 `ReferenceError`；本工程 `HikerSelector` 只实现了 `CommonParser` |
| `toCorrectJSONString` | 容错解析对象文本后规范化输出；只接受对象（数组失败），失败返回 `'null'` | 修复坏 JSON 的规则会中断 |
| `ewr`（`executeWebRule` alias）、`fcbw`（`fetchCodeByWebView` alias） | 官方 alias 追加，Java 名与 alias 同时可见 | 规则简写 `ewr(...)`/`fcbw(...)` 报未定义（本体 `executeWebRule`/`fetchCodeByWebView` 已实现） |
| `getUaObject` | 返回 `JSON.stringify({mobileUa, pcUa})` | `var MY_UA = JSON.parse(getUaObject())` 类前导会失败（本工程直接注入 `MY_UA` 对象，绕过了该调用） |
| `cacheCode0` | 非空时广播缓存 JS 代码事件；`plugin.js` 的 `cacheCode` 包装它 | 规则调用 `cacheCode(fn)` 失败（本工程两者都没有） |

### 2.2 P1 — 功能降级 / 兼容性偏差

| 名称 | 官方语义 | 现状 |
|---|---|---|
| `getJsPlugin`、`getJsLazyPlugin` | 返回 `Hikerurl.js` / `plugin.js` 全文 | 本工程在 `buildScript()` 中直接内联注入，未暴露两个取脚本函数；规则显式 `eval(getJsPlugin())` 会失败 |
| `getEpubContent0` | 返回章节 HTML（outerHtml），`plugin.js` 再包装成 `getEpubContent` | 本工程只提供 `getEpubContent`，且实现为纯文本/简化版，API 名与语义均不对齐 |
| `proxyClearM3u8` | 按规则表代理清洗 m3u8 | 本工程仅有 JS 侧 `clearM3u8Ad` 简化实现，无代理 API |
| `closeMe(obj)` | 关闭 `fetch({inputStream:true})` 流 | 本工程 `var closeMe = function(){}` 空操作；`fetch` 本身也不支持 `inputStream`，属一致降级 |
| `putVar2` | `(key, value)`，值非字符串自动 JSON 化，key 空串直接返回 | 本工程 `putVar` 覆盖其行为，未单独注册 `putVar2` |

### 2.3 P2 — Android 宿主 / UI 专有，可保持安全降级

`addWebProxyRule`、`removeWebProxyRule`、`refreshWebProxyRule`、`png2Ts`（Web 代理/PNG 伪 TS，依赖 WebView）；`checkPrivacyPassword`、`getPrivacyPasswordLen`、`isLogin`（恒 `true`）、`justTestSign`（宿主签名）、`findJavaClass`、`loadJavaClass`、`getCurrentActivity`（反射/Activity，沙箱安全禁用）；`copyFiles`、`refreshReadData`、`refreshVideoSource`（宿主 UI 事件）。

## 3. 已存在但语义不一致（错误项）

### 3.1 P0：`refresh` 别名绑定错误

- 位置：`tools/jvm-host/src/hiker/HikerApi.java:115`（`case "back": case "refresh": return null;`）、`HikerRuntime.java:128`（`function refresh(scrollTop) { __hiker('refresh', scrollTop); }`）。
- 官方事实（§0.2、§7.8）：`refreshPage` 与 `setPageReverse` 都声明 `alias = "refresh"`，后者覆盖前者；规格推荐兼容取向把 `refresh` 绑到 `setPageReverse`，且两个明确名 `refreshPage` / `setPageReverse` 必须保留。
- 影响：调用 `refresh()` 切换倒序的存量规则静默失效。本工程 `setPageReverse` 已实现（`HikerApi.java:417`），只需把 `refresh` 转发过去。

### 3.2 P0：`getAppVersion()` 返回类型与取值错误

- 位置：`HikerApi.java:183` 返回字符串 `"1900"`；`HikerRuntime.java:313` 直接返回该字符串。
- 官方事实（§0.3、§6、§7.12）：`getAppVersion` 返回类型是 `Num`，JS 侧做 `parseInt`，值为 `versionCode` 构建号（8.83 官方包口径，失败返回 `0`）。
- 影响：规则中 `getAppVersion() >= 883` 之类的版本判断会被 `"1900"` 误判为「高于官方版本」，且严格类型判断（`typeof === 'number'`）失败。应返回数值型兼容基线（如 `883`）。

### 3.3 P1：`readFile` / `saveFile` 缺失 `mode` 参数与 AES 语义

- 位置：`HikerRuntime.java:198`（`function readFile(filePath, ruleTitleKey)`）、`:205`（`saveFile(filePath, content, ruleTitleKey)`）；`HikerApi.java:223-230`；`HikerStore.java:218,240`。
- 官方事实（§7.7、误判清单 #6）：可见参数是 `(filePath, mode=1)`，隐藏注入 `ruleTitleKey` 在第 3 位；`mode` **不是追加/覆盖**，而是「是否 AES 加解密」（`mode==1` 加密/解密），且只对纯文件名生效（含分隔符一律明文）；密钥存规则 storage 的 `'i--'` 键，首次自动生成。
- 影响：本工程把第 2 参当 `ruleTitleKey`（并被 `MY_TICKET` 无条件覆盖），`mode` 完全丢失；用 `saveFile('a.dat', txt)` / `readFile('a.dat')` 存取加密规则数据的规则会读写明文而失败。

### 3.4 P1：`getColTypes()` 数量与清单不符

- 位置：`HikerHandbook.java:49` `COL_TYPES`（53 项）。
- 官方事实（`data/col-types.json`）：57 个枚举，导出 55 个（剔除 `header`、`footer`）。
- 精确差异：缺 `pic_1_card`、`big_blank_block`、`big_big_blank_block`；多一个非官方枚举 `混用`。规则若用 `getColTypes().indexOf('big_blank_block') >= 0` 做能力探测会误判。

### 3.5 P1：`storage0` 与 `globalMap0` 混同，且方法集不符

- 位置：`HikerRuntime.java:601-617`：`var storage0 = {...}` 含 14 个方法（额外 `clearItem`/`clearPublicItem`/`clearVar`/`hasVar`/`clearMyVar`/`hasMyVar`），随后 `var globalMap0 = storage0;`。
- 官方事实（§11.1、误判清单 #37）：`storage0` **只有 8 个** get/put/set 方法；`has/clear` 4 个在 `globalMap0`；`globalMap0` 建在作用域对象 `_globalMap`（Java `HashMap`）之上，进程级共享，与 `storage0` 的后端不同。
- 影响：`globalMap0` 与 `storage0` 共享对象，跨规则/进程级隔离语义与官方不一致；`globalMap0` 依赖的 `_globalMap` 作用域对象也未注入。

### 3.6 P2：其余已确认偏差

| 项 | 位置 | 官方 | 本工程 |
|---|---|---|---|
| `batchFetch` 并发数 | `HikerHttp.java:338` | 忽略 `threadNum`，固定 `min(16, n)` | 尊重 `threadNum`，`min(threadNum, 16, n)` |
| `MY_INDEX` 注入 | `HikerRuntime.java:838-883` | `showSelectOptions` 回调注入 int | 未注入 |
| `MY_PRE_LINE` 换算 | `HikerRuntime.java:899`、`HikerApi.java:820` | 只统计开头连续前导行；`setError` 用 `N - MY_PRE_LINE - 1` 换算行号 | 统计全文所有匹配前缀行；`setError` 未做行号换算 |
| `console` / `config0` / `cacheCode` / `isFromHistoryPage` | `HikerRuntime.java` | `plugin.js` 28 导出之一 | 缺失（24/28） |
| `$.extend` / `uneval` | `Hikerurl.js` | `$.extend(obj)` 用 `putMyVar("$:extend", uneval($extend))` 持久化 | 未实现 |
| `hiker://assets/` 白名单 | `HikerProtocol.java` | 6 项白名单：`home.js` `beautify.js` `crypto-java.js` `wasm.js` `translate/` 前缀 `localmanager.txt` | 未实现资源读取；无白名单 |
| `plugin.js` 4 处 API 绑定改写 | `HikerRuntime.java` | 改写 `addListener` / `confirm` / `requirejs` / `require` | 未做函数参数序列化改写（`addListener(e, fn)` 直接传函数会失败） |

## 4. 官方「常见误判清单」49 条核对结果

已对齐的关键项（无误判）：
- `aesEncode` 用 AES/ECB/PKCS5，key 右补 `0` 到 32 字节，无默认 key（`HikerCrypto.java:177`）；`hk6666666109` 仅用于 `getPrivateJS/evalPrivateJS`。
- `decodeStr`/`encodeStr` 是 URL 编解码，`encodeStr` 默认恒等（`HikerCrypto.java:30`）。
- `putMyVar`/`getMyVar` 为进程内内存 `varMap` + `标题@` 前缀（`HikerSession`）。
- `MY_TICKET` 是 UUID ↔ 标题双向映射，不直接注入标题（`HikerRuntime.java:38,849`）。
- `fetch` 支持 `dns` / `rejectCoding` / `withHeaders`，返回 `{body, headers, url, statusCode, error}`；未臆造 `ua`/`proxy`/`binary`（`HikerHttp.java:406,698`）。
- `pdfa` 走 `JSON.parse(__hiker('pdfa',...))` 且无 try/catch，空值抛异常（`HikerRuntime.java:108`）。
- `_findItem` / `_findItemsByCls` 是当前已渲染列表项查找，且已作为别名注册（`HikerRuntime.java:303,305`）。
- `setError` 文案为 `<规则标题>解析失败！`（`HikerApi.java:820`），非「JS解析失败:」。
- `MY_NAME = '海阔视界'`（`HikerRuntime.java:853`），未改名。
- `pdfh` 与 `_pdfh` 未当作同一实现（本工程仅实现前者，后者列入 §2.1 缺口，不是误判）。
- 未引入腾讯 X5（TBS）、未引入改造包专有 `h5` / `/safeEval` / 10 个改造 API（误判 #43/#44/#38/#39）。
- 未知 `col_type` 回落 `movie_3`（`HikerHandbook` 默认），非 `text_1`。

存在偏差的项：#6（`readFile`/`saveFile` mode）、#10（`batchFetch` 并发）、#25（`getAppVersion`）、#27/#28（`$`/`plugin.js` 加载时机与导出）、#33（4 处绑定改写）、#36（`cacheCode`）、#37（`storage0` 方法集）。

## 5. 文档基线错误

`docs/hiker/api-coverage.md` 仍写「100 个 `@JSAnnotation` 方法 + assets/help_js.json；已实现 63 / 已降级 6 / 未实现 30 / 安全禁用 1」，并标注基线 `0.10.1`。实际实现已远超该基线：`HikerApi` 155 `case` + `HikerRuntime` 161 `function` + 20 别名，去重后 193 个注册名，对照官方 175 个可见名为 146 命中 / 29 缺失。该文档需要按本审计重算基线，否则发布与对接说明会严重低估能力并误报缺口。

## 6. 建议整改顺序

| 阶段 | 内容 | 风险 |
|---|---|---|
| P0（低风险、收益高） | 修 `refresh` 绑定 `setPageReverse`；`getAppVersion` 改数值 `883`；补 `ewr`/`fcbw`/`getUaObject`/`putVar2`/`toCorrectJSONString` 别名与小 API；补全 3 个 `col_type` 并去掉 `混用` | 仅增补/纠偏，不改现有播放与 UI 链路 |
| P1（真实规则兼容） | 实现 `_pdfh`/`_pdfa`/`_pdfl`/`_pd`（HtmlParser 第二套选择器）；`readFile`/`saveFile` 补 `mode` 与 AES；拆分 `storage0`/`globalMap0` 并注入 `_globalMap`；补 `console`/`config0`/`cacheCode`/`cacheCode0`/`isFromHistoryPage`/`MY_INDEX` 与 `plugin.js` 4 处绑定改写 | 选择器与存储语义变化，需跑离线回归 + 真机规则复验 |
| P2（可选） | `getJsPlugin`/`getJsLazyPlugin` 返回内置脚本全文；`hiker://assets/` 白名单读取；`proxyClearM3u8`、`getEpubContent0`；重写 `api-coverage.md` 基线 | 视宿主 WebView/阅读器规划而定，可保持安全降级 |

> 官方规格仓库许可为 CC BY-NC 4.0，本审计仅引用其公开文档结论与计数口径，未复制其源码、反编译产物或第三方规则内容。

## 7. P0 落地回填（2026-12-26）

按「先落地 P0 的 29 个遗漏」执行完毕，实际覆盖官方 **175 个可见名 = 175，缺失 0**（精确脚本复核；`closeMe` 原已以空操作存在，故审计口径 29 项 = 实际新增 28 项）。

| 项 | 落地内容 |
|---|---|
| `HikerHtmlParser.java`（新增） | 实现官方第二套选择器 `HtmlParser`：`&&` 分段、段内空格子级、非末段自动 `:eq(0)`、`--` 排除选择器、列表求值末段不补 `:eq(0)`、URL 类属性按 base 补全；承载 `_pdfh` / `_pd` / `_pdfa` / `_pdfl`。修复 `escapeJson()` 补 JSON 双引号、`extractValue()` 允许 `/` 与 `//` 相对路径补全 |
| `HikerApi.java` | 新增 `_pdfh/_pd/_pdfa/_pdfl/toCorrectJSONString/getUaObject/putVar2/cacheCode0/getEpubContent0/proxyClearM3u8/getJsPlugin/getJsLazyPlugin` 与宿主/UI 降级分支；修正 `getAppVersion()` → 数值 `883`、`refresh` → 绑定 `setPageReverse`；移除 `loadJavaClass` Java case 保持安全禁用 |
| `HikerRuntime.java` | 新增 `_pdfh/_pd/_pdfa/_pdfl` 与 `OFFICIAL_API_EXT`（29 项 JS 可见名包装、别名 `ewr`/`fcbw`、`cacheCode`）；修正 `refresh`；`buildScript()` 加载 `OFFICIAL_API_EXT` |
| `HikerHandbook.java` | `COL_TYPES` 对齐 55 项（新增 `pic_1_card`/`big_blank_block`/`big_big_blank_block`，移除非官方 `混用`）；新增 `toCorrectJSONString()`（仅对象、数组返回字面量 `'null'`） |
| `ModuleTest.java` | `ui degrade str` 期望由 `"pv|1900"` 改为 `"pv|883"` |
| `SpecApi175Test.java`（新增） | 覆盖 `_pdfh/_pd/_pdfa/_pdfl`、`toCorrectJSONString`/`getUaObject`/`getColTypes`/`putVar2`/`cacheCode`/`getJsPlugin`、`ewr`/`fcbw`/`getAppVersion()===883`/`refresh` 语义、宿主/UI/安全降级函数 |
| `run_offline_regression.sh` | `TESTS` 新增 `SpecApi175Test` |

验证结果：
- `scripts/hiker-verify/run_offline_regression.sh`：**12 PASS, 1 KNOWN（RuleTest 既有）, 0 FAIL**。
- `scripts/hiker-verify/check_invariants.py`：**9 PASS, 0 FAIL**（已扩展纳入 `SpecApi175Test.java`）。
- 官方可见名精确比对：**159 Java 名 / 175 可见名 / 本地 230 注册名 / MISSING = 0**。

仍待后续阶段处理（本轮未动）：§3.3 `readFile`/`saveFile` `mode` AES 语义、§3.5 `storage0`/`globalMap0` 拆分、`MY_INDEX`、`plugin.js` 4 处绑定改写、`hiker://assets/` 白名单读取，以及 `api-coverage.md` 的 100 项旧基线表（已追加 175 可见名对齐附表，未破坏既有编号不变量）。

## 8. P1/P2 落地回填（2026-12-26）

按「继续推进 P1 和 P2，并本地测试」执行完毕，覆盖 §3.3、§3.5、§3.6 除 `batchFetch` 并发口径外的全部差异项。

| 项 | 落地内容 | 实现位置 |
|---|---|---|
| `readFile` / `saveFile` `mode` AES 语义（§3.3） | 可见签名改回官方 `(filePath, mode=1)` / `(filePath, content, mode=1)`，隐藏 `ruleTitleKey` 后置；`mode` 作为是否 AES 加解密（非追加/覆盖），仅纯文件名生效，含分隔符明文；规则密钥存规则 storage `'i--'` 键，首次自动生成 | `HikerRuntime.java`、`HikerApi.java:fileMode()`、`HikerStore.java:readFile(path,ruleTitle,decrypt)/saveFile(path,content,ruleTitle,encrypt)/getRuleFileKey()` |
| `storage0` / `globalMap0` 拆分与 `_globalMap`（§3.5） | `storage0` 收敛为官方 8 个 get/put/set 方法；新增 `_globalMap` 作用域对象与 `globalMap0`（8 方法，含 `has/clear`），后端为 `HikerSession` 进程级 LRU（上限 4000） | `HikerRuntime.java`、`HikerApi.java:case "globalMap"`、`HikerSession.java:GLOBAL_MAP` |
| `MY_INDEX` 注入（§3.6） | `showSelectOptions` 记录选项 JSON 到 session；`showSelectOptions` 回调执行前注入 int 下标 `MY_INDEX` 与 `input`，执行后按原存在性恢复 | `HikerApi.java:case "showSelectOptions"`、`HikerRuntime.java:__hikerRunSelectCallback()` |
| `MY_PRE_LINE` 与 `setError` 行号换算（§3.6） | `countPreludeLines()` 改为只统计开头连续前导行；`buildScript()` 拆分 `head`/`tailHead`，错误捕获带 `lineNumber` 并调用 `__hiker('setPreLine', errorOffset)`；`doSetError()` 用 `N - MY_PRE_LINE - 1` 换算真实规则行号，消息截断 2000 字符 | `HikerRuntime.java`、`HikerApi.java`、`HikerSession.java:preLine` |
| `plugin.js` 28 导出与 4 处绑定改写（§3.6） | 补齐 `console`、`config0`/`config` 访问器、`isFromHistoryPage`、`uneval`、`cacheCode` 包装、`getEpubContent` 包装、`$.extend`；`addListener`/`confirm`/`requirejs`/`require` 按官方做函数与字符串参数序列化改写 | `HikerRuntime.java` |
| `hiker://assets/` 白名单（§3.6） | 官方 6 项白名单：`home.js`、`beautify.js`、`crypto-java.js`（映射内置 `hiker/aes.js`）、`wasm.js`、`translate/` 前缀、`localmanager.txt`；其余返回空串 | `HikerStore.java:ASSET_WHITELIST/readResource()` |
| 本地验收测试 | 新增 `P1P2SpecTest.java`，覆盖 `fileModeTest`、`storageSplitTest`、`pluginExportsAndBindingsTest`、`myIndexTest`、`assetsWhitelistTest`、`preLineTest`；纳入离线回归与不变量脚本 | `tools/jvm-host/test/P1P2SpecTest.java`、`scripts/hiker-verify/run_offline_regression.sh`、`scripts/hiker-verify/check_invariants.py` |

验证结果：
- `scripts/hiker-verify/check_invariants.py`：**9 PASS, 0 FAIL**（已纳入 `P1P2SpecTest.java`）。
- `scripts/hiker-verify/run_offline_regression.sh`：**13 PASS, 1 KNOWN（RuleTest 既有）, 0 FAIL**。
- `P1P2SpecTest` 单独运行：**ALL PASS**。

仍保留的官方口径差异（有意为之，非缺陷）：
- §3.6 `batchFetch` 并发数：本工程尊重 `threadNum`（`min(threadNum, 16, n)`），官方忽略固定 `min(16, n)`；保留本工程行为以便调用方控制并发上限。
- `plugin.js` 阅读器/代理类重型能力（EPUB 完整渲染、Web 代理）在纯解析宿主中保持安全降级。

后续待办：真机恢复连接后安装新 HAP 做 P0/P1/P2 真机规则复验（重点 `_pdfh/_pdfa/_pdfl`、`readFile/saveFile mode`、`globalMap0`、`console/config0/cacheCode`、`hiker://assets/` 白名单及云享4K 多线路）。当前全部改动仅在工作区，**未提交、未推送、未替换 GitHub Release**。

