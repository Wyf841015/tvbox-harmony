# 海阔规则接入 · API 覆盖矩阵（C10）

> 清单来源：HikerView `service/parser/JSEngine.java` 的 **100 个 `@JSAnnotation` 方法** + `assets/help_js.json`。
> 对应计划 §C10：100 项均有状态记录；核心视频解析流程 API 100% 覆盖；UI-only 明确标注降级/未实现。
> 基线：0.10.1，不升版本、不 push；已随 C11/C12（真实样本验证）回填。

## 统计

| 状态 | 数量 | 含义 |
|---|---|---|
| 已实现 | 63 | 纯 JVM 实现，含离线测试断言 |
| 已降级 | 6 | 无 UI 宿主下安全空操作/记录会话状态，不崩溃、不静默破坏解析 |
| 未实现 | 30 | 未提供对应 JS 函数（调用会触发 JS ReferenceError，被顶层 catch 转为 setError） |
| 安全禁用 | 1 | 按 D3 安全要求明确禁止（`loadJavaClass`） |

核心视频解析流程（`setResult/setHomeResult/setSearchResult/setStrResult/setLastChapterResult/setError/getResCode/getUrl/getParam/getRule/fetch/request/post/postRequest/batchFetch/getMyVar/putMyVar/clearMyVar/getVar/putVar/getItem/setItem/clearItem/log/toast/getCryptoJS/aes/base64/md5/rsa/getPrivateJS/evalPrivateJS/require/hexToBytes/fileExist/readFile/writeFile/saveFile/deleteFile/getPath/getHome/updateItem/deleteItem/deleteItemByCls/addItemBefore/addItemAfter/findItem/findItemsByCls/pdfh/pdfa/pd`）**全部已实现**。

## 明细（100 项）

| # | API | 别名 | Java 实现 | 测试 | 状态 | 说明 |
|---|---|---|---|---|---|---|
| 1 | `getResCode` | `getCode` | HikerApi.getResCode | RuntimeTest | 已实现 | 回调结果/输入文本，别名 getCode |
| 2 | `getUrl` | — | HikerApi.getUrl | RuntimeTest | 已实现 | 返回 MY_URL 或指定 urlKey |
| 3 | `getParam` | — | HikerApi.getParam | RuntimeTest/ParserTest | 已实现 | 解析 URL query，冲突字符解码 |
| 4 | `getJsPlugin` | — | — | — | 未实现 | 插件 Hikerurl.js 已由运行时自动注入，无需脚本显式 eval |
| 5 | `getJsLazyPlugin` | — | — | — | 未实现 | plugin.js（懒加载插件）未引入 |
| 6 | `getVar` | — | HikerApi.getVar | StoreTest | 已实现 | 单次执行会话隔离 |
| 7 | `getMyVar` | — | HikerApi.getMyVar | StoreTest/ModuleTest | 已实现 | 进程级、按规则标题隔离、跨执行保留 |
| 8 | `putMyVar` | — | HikerApi.putMyVar | StoreTest/ModuleTest | 已实现 | 非字符串 JSON 序列化 |
| 9 | `clearMyVar` | — | HikerApi.clearMyVar | StoreTest/ModuleTest | 已实现 |  |
| 10 | `putVar` | — | HikerApi.putVar | StoreTest | 已实现 | 支持 (k,v) 与 {key,value} |
| 11 | `clearVar` | — | HikerApi.clearVar | StoreTest | 已实现 |  |
| 12 | `showLoading` | — | HikerApi no-op | ModuleTest | 已降级 | 无 UI 宿主，记录为空操作 |
| 13 | `hideLoading` | — | HikerApi no-op | ModuleTest | 已降级 | 无 UI 宿主，空操作 |
| 14 | `putVar2` | — | HikerApi.doPutVar | StoreTest | 已实现 | 内部序列化入口，由 putVar 覆盖 |
| 15 | `decodeStr` | — | HikerCrypto.decodeStr | CryptoTest | 已实现 | URLDecoder + % 修正 + 保留 + |
| 16 | `encodeStr` | — | HikerCrypto.encodeStr | CryptoTest | 已实现 | UTF-8/*/空 原样，其余 URLEncoder |
| 17 | `base64Decode` | — | HikerCrypto.base64Decode | CryptoTest | 已实现 | 容错 MIME 解码 |
| 18 | `base64Encode` | — | HikerCrypto.base64Encode | CryptoTest | 已实现 |  |
| 19 | `aesDecode` | — | HikerCrypto.aesDecode | CryptoTest | 已实现 | AES/ECB/PKCS5Padding，密钥补 0 至 32 |
| 20 | `getCryptoJS` | — | HikerCrypto.getCryptoJS | CryptoTest | 已实现 | 内嵌 assets/aes.js（184KB） |
| 21 | `aesEncode` | — | HikerCrypto.aesEncode | CryptoTest | 已实现 |  |
| 22 | `rsaEncrypt` | — | HikerCrypto.rsaEncrypt | CryptoTest | 已实现 | X509/PKCS8，type/long/block 分段 |
| 23 | `rsaDecrypt` | — | HikerCrypto.rsaDecrypt | CryptoTest | 已实现 |  |
| 24 | `getRule` | — | HikerApi.getRule | RuntimeTest | 已实现 | 返回 my_rule 原文 |
| 25 | `refreshX5WebView` | — | — | — | 未实现 | X5 WebView 相关，本轮不引入 X5 |
| 26 | `refreshX5Desc` | — | — | — | 未实现 | X5 详情刷新，不引入 X5 |
| 27 | `refreshPage` | `refresh` | HikerApi.refreshPage | ModuleTest | 已降级 | 记录 session.refreshRequested，不驱动 UI |
| 28 | `toast` | — | HikerApi.toast | RuntimeTest | 已实现 | 记录 session.toasts |
| 29 | `back` | — | HikerApi.back | RuntimeTest | 已实现 | 空操作 |
| 30 | `setStrResult` | — | HikerApi.setStrResult | RuntimeTest/ParserTest | 已实现 | 仅接受字符串 |
| 31 | `log` | — | HikerApi.log | RuntimeTest | 已实现 | 按规则标题前缀记录日志 |
| 32 | `setLastChapterResult` | — | HikerApi.setStrResult | RuntimeTest/ParserTest | 已实现 | 与海阔一致复用字符串结果 |
| 33 | `setResult` | — | HikerApi.setResult | RuntimeTest/ParserTest | 已实现 | 按 MY_TYPE 分发 home/search/lastChapter |
| 34 | `addListener` | `listen` | HikerApi no-op | ModuleTest | 已降级 | 无 UI 生命周期，空操作 |
| 35 | `setHomeResult` | — | HikerApi.setHomeResult | RuntimeTest/ParserTest | 已实现 |  |
| 36 | `setSearchResult` | — | HikerApi.setSearchResult | RuntimeTest/ParserTest | 已实现 |  |
| 37 | `updateItem` | — | HikerApi/HikerSession.updateItem | ModuleTest/RuleTest | 已实现 | 可变结果列表，支持 `(id, patch)` 与 `(item)` |
| 38 | `addItemAfter` | — | HikerApi/HikerSession.addItemAfter | ModuleTest/RuleTest | 已实现 | 锚点不存在时追加末尾 |
| 39 | `addItemBefore` | — | HikerApi/HikerSession.addItemBefore | ModuleTest | 已实现 | 锚点不存在时追加末尾 |
| 40 | `deleteItem` | — | HikerApi/HikerSession.deleteItem | ModuleTest/RuleTest | 已实现 |  |
| 41 | `deleteItemByCls` | — | HikerApi/HikerSession.deleteItemByCls | ModuleTest | 已实现 | 按空格分隔 cls token 命中删除 |
| 42 | `_findItem` | `findItem` | HikerApi/HikerSession.findItem | ModuleTest | 已实现 | 返回 JS 原生对象或 null |
| 43 | `_findItemsByCls` | `findItemsByCls` | HikerApi/HikerSession.findItemsByCls | ModuleTest | 已实现 | 返回 JS 原生数组 |
| 44 | `setError` | `error` | HikerApi.setError | RuntimeTest | 已实现 | 带规则标题前缀 |
| 45 | `copy` | — | HikerApi no-op | ModuleTest | 已降级 | 剪贴板写入空操作 |
| 46 | `saveImage` | — | — | — | 未实现 | 图片下载保存，非视频解析核心 |
| 47 | `fileExist` | `exist` | HikerStore.fileExist | StoreTest | 已实现 | 公开/私有路径，受限后缀拦截 |
| 48 | `batchFetch` | `bf` | HikerHttp.batchFetch | HttpTest | 已实现 | 并发上限 16，返回 JSON 数组 |
| 49 | `batchExecute` | `be` | — | — | 未实现 | JS 回调任务编排，非解析核心 |
| 50 | `confirm` | — | HikerApi no-op | ModuleTest | 已降级 | 不自动执行确认回调，空操作 |
| 51 | `request` | — | HikerApi.doFetch/HikerHttp.request | HttpTest/ModuleTest | 已实现 | 支持 hiker://page/ 子页面解析；默认移动 UA |
| 52 | `cacheM3u8` | — | — | — | 未实现 | M3U8 本地缓存，待 C12 评估需求 |
| 53 | `fixM3u8` | — | — | — | 未实现 | M3U8 链接修正，待 C12 评估需求 |
| 54 | `batchCacheM3u8` | `bcm` | — | — | 未实现 | 批量 M3U8 缓存 |
| 55 | `post` | — | HikerHttp.post | HttpTest | 已实现 |  |
| 56 | `postRequest` | — | HikerHttp.post | HttpTest | 已实现 |  |
| 57 | `buildUrl` | — | — | — | 未实现 | URL 拼接辅助，非解析核心 |
| 58 | `fetch` | — | HikerApi.doFetch/HikerHttp.fetch | HttpTest/ModuleTest | 已实现 | 支持 hiker://files/、hiker://page/ |
| 59 | `fetchCookie` | — | HikerHttp.fetchCookie | HttpTest | 已实现 | 返回 set-cookie JSON |
| 60 | `fetchCodeByWebView` | `fcbw` | — | — | 未实现 | 依赖 WebView，无 UI 宿主不支持 |
| 61 | `writeFile` | — | HikerStore.writeFile | StoreTest | 已实现 | 仅公开根，路径穿越/受限后缀拦截 |
| 62 | `getPath` | — | HikerStore.getPath | StoreTest | 已实现 | 返回 file:// 且统一 / 分隔 |
| 63 | `saveFile` | — | HikerStore.saveFile | StoreTest | 已实现 | hiker://files/ 写公开，否则写规则私有 |
| 64 | `readFile` | — | HikerStore.readFile | StoreTest | 已实现 | 含分隔符读公开，否则读私有 |
| 65 | `deleteFile` | — | HikerStore.deleteFile | StoreTest | 已实现 | 同时清理公开与私有 |
| 66 | `setPageTitle` | — | HikerApi.setPageTitle | ModuleTest | 已实现 | 写入 session.pageTitle |
| 67 | `setPagePicUrl` | — | HikerApi.setPagePicUrl | ModuleTest | 已实现 | 写入 session.pagePicUrl |
| 68 | `setLastChapterRule` | — | — | — | 未实现 | 动态设置最新章节规则，非 juhe 必需 |
| 69 | `parseDomForHtml` | `pdfh` | HikerApi.doPdfh + HikerRuntime PRELUDE | RealSampleTest | 已实现 | 安全 DOM 辅助，仅暴露 JS 原生结果 |
| 70 | `parseDomForArray` | `pdfa` | HikerApi.doPdfa + HikerRuntime PRELUDE | RealSampleTest | 已实现 | 支持 `&&` 链式选择，返回 `__hikerDom` 整数句柄 |
| 71 | `parseDom` | `pd` | HikerApi.doPd + HikerRuntime PRELUDE | RealSampleTest | 已实现 | 属性/文本提取，配合 `pdfa`/`pdfla` |
| 72 | `getUaObject` | — | — | — | 未实现 | UA 对象辅助；MOBILE_UA/PC_UA/MY_UA 已注入 |
| 73 | `hasHomeSub` | — | — | — | 未实现 | 首页子标签判断，非解析核心 |
| 74 | `getHomeSub` | — | — | — | 未实现 | 首页子标签数据，非解析核心 |
| 75 | `getPastes` | — | — | — | 未实现 | 云剪贴板，依赖平台服务 |
| 76 | `parsePaste` | — | — | — | 未实现 | 云剪贴板解析，依赖平台服务 |
| 77 | `sharePaste` | — | — | — | 未实现 | 云剪贴板分享，依赖平台服务 |
| 78 | `getLastRules` | — | — | — | 未实现 | 最近使用规则列表，宿主能力 |
| 79 | `getRuleCount` | — | — | — | 未实现 | 规则数量，宿主能力 |
| 80 | `getItem` | — | HikerStore.getItem | StoreTest/ModuleTest | 已实现 | 按规则标题持久化 JSON |
| 81 | `clearItem` | — | HikerStore.clearItem | StoreTest | 已实现 |  |
| 82 | `setItem` | — | HikerStore.setItem | StoreTest | 已实现 | 仅接受字符串，否则报错 |
| 83 | `getAppVersion` | — | HikerApi.getAppVersion | ModuleTest | 已实现 | 固定返回 1900（版本比较用） |
| 84 | `getColTypes` | — | — | — | 未实现 | 列表布局类型清单，UI 辅助 |
| 85 | `isLogin` | — | — | — | 未实现 | 宿主登录态，不涉及 |
| 86 | `requireDownload` | — | — | — | 未实现 | 文件下载，UI/下载器能力 |
| 87 | `downloadFile` | — | — | — | 未实现 | 文件下载，UI/下载器能力 |
| 88 | `loadJavaClass` | — | — | — | 安全禁用 | 按 D3 安全要求禁止任意类加载/反射 |
| 89 | `evalPrivateJS` | — | HikerCrypto.evalPrivateJS | CryptoTest | 已实现 | AES 默认密钥解密后执行 |
| 90 | `hexToBytes` | — | HikerRuntime PRELUDE | CryptoTest | 已实现 | 返回 Uint8Array |
| 91 | `require` | — | PLUGIN_EXT $.require / require | ModuleTest | 已实现 | 支持 hiker://page/、页面名、文件、http(s) |
| 92 | `deleteCache` | — | — | — | 未实现 | 远程模块磁盘缓存管理 |
| 93 | `requireCache` | `rc` | — | — | 未实现 | 远程模块临时缓存 |
| 94 | `fetchCache` | `fc` | — | — | 未实现 | 远程代码获取不执行 |
| 95 | `getIP` | — | — | — | 未实现 | 本机 IP，宿主网络能力 |
| 96 | `md5` | — | HikerCrypto.md5 | CryptoTest | 已实现 | 支持字符串与 hiker://files/ 文件 |
| 97 | `getPrivateJS` | — | HikerCrypto.getPrivateJS | CryptoTest | 已实现 | AES 默认密钥加密 |
| 98 | `xpath` | — | — | — | 未实现 | XPath 选择辅助；选择器由 HikerSelector 完成 |
| 99 | `xpathArray` | `xpa` | — | — | 未实现 | 同上 |
| 100 | `getHome` | — | HikerApi.getHome | RuntimeTest | 已实现 | 返回协议://host/ |

## 额外能力（非 `@JSAnnotation` 清单，但规则实际依赖）

| 能力 | 实现位置 | 测试 | 说明 |
|---|---|---|---|
| `$()` / `$.toString` / `.rule` / `.lazyRule` / `.param` / `.x5Rule` | `entry/src/main/resources/resfile/jvm-host/hiker/Hikerurl.js` + `HikerRuntime` | ModuleTest | 与 HikerView 资产同源，运行时自动注入 |
| `$.exports` / `$.require(path, importParam)` | `HikerRuntime.PLUGIN_EXT` | ModuleTest | 支持 `hiker://page/<path>`、页面名、`hiker://files/`、`file://`、`http(s)`；占位缓存防自引用递归；`?rule=` 跨规则查找 |
| 全局 `require(url, options, version)` | `HikerRuntime.PLUGIN_EXT` | ModuleTest | 远程代码抓取后在全局作用域执行 |
| `storage0.*`（putVar/getVar/putMyVar/getMyVar/setItem/getItem/clearItem/setPublicItem/getPublicItem/clearPublicItem） | `HikerRuntime.PLUGIN_EXT` | ModuleTest | JSON 对象存取，底层复用 `HikerSession`/`HikerStore` |
| `setPublicItem/getPublicItem/clearPublicItem` | `HikerApi` + `HikerStore` | ModuleTest | 跨规则公开存储（`storage/public.json`） |
| `request("hiker://page/xxx")` | `HikerApi.doFetch` + `HikerRuleParser.parsePage` | ModuleTest | 返回页面规则 JSON（含 `path/name/rule` 原始字段） |
| `refreshPage/setPageTitle/setPagePicUrl/setTextColor/addListener/showLoading/hideLoading/confirm/showSelectOptions/getAppVersion/openWeb/copy` | `HikerApi`（降级）+ `HikerRuntime.PRELUDE` | ModuleTest | 无 UI 宿主下安全 no-op 或记录 session 状态；结果列表变更类 API 已实现真实内存列表操作 |
| 别名 `error`、`listen`、`exist`、`getCode`、`bf` | `HikerRuntime.PRELUDE` | RuntimeTest/StoreTest/ModuleTest | 与 JSEngine alias 对齐 |
| 安全 DOM 辅助 `pdfa/pdfh/pd/pdfla/joinUrl/defaultParser` | `HikerApi` + `HikerRuntime.PRELUDE` | RealSampleTest | JS 侧仅持有 `__hikerDom` 整数句柄，底层复用 `HikerSelector`，避免 Java DOM 对象泄漏到 Rhino |

## 已知缺口与影响（C12-4 快照）

1. **UI 组件型页面无法渲染**：聚合影视 `CommentAvatar`/`NativeCarousel`/`FloatingCategories`/`ExpandableIntro`/`BannerCarousel`/`MovieDetailHeader` 依赖 `Packages.androidx.*`、`java.lang.Runnable`、`Context.enter/exit`（沙箱禁止 Java 互操作）。运行时表现为该页面 `$.require` 抛错 → 被规则自身 `try/catch` 吞掉并 `log` → 列表/详情主体仍可生成，仅缺失这些装饰性组件；详情元数据由 `HikerRule.toDetailVod` 从 `nativeView.item` 兜底提取。
2. **数据层 Java 互操作缺口**：聚合影视 `Mino`/`dsx`/`dxdata`/`VQ41`/`dmhdata` 使用 `java.net.URL`、`java.io.*`、`javax.crypto.Cipher`、`MessageDigest`、`GZIPInputStream`、`BigInteger`、`java.lang.reflect.Array`。沙箱 ClassShutter 仅放行 `org.mozilla.javascript.*` 与 `hiker.*`，这些页面会失败并被上层降级（如 `jzdata` 中 `try/catch` 后走兜底频道）。后续 C12 逐样本记录实际影响；若确需，可在 C10 后续迭代提供等价的纯 JS/内置 API（如 `fetch`/`base64`/`aes`/`md5`/`gzip`）而非放开 Java 互操作。
3. **`pdfh/pdfa/pd/pdfla/joinUrl` 已通过安全整数句柄实现；`xpath/xpa` 仍未实现**：C12-4 已补齐 DOM 辅助 API（见 `RealSampleTest` 400.js 风格样本），`HikerApi.invoke` 统一经 `HikerJs.toJs` 转换返回，避免 Java 集合/DOM 对象泄漏到 Rhino；XPath 类辅助仍待真实样本需求评估。
4. **远程模块缓存（`requireCache/fetchCache/deleteCache`）未实现**：`require("http(s)://...")` 每次实时抓取，无磁盘缓存；不影响正确性，仅影响耗时。
5. **X5/WebView/云剪贴板/下载/登录态/宿主列表类 API** 未实现：属 UI 或平台能力，非 TVBox 解析链路必需。

## 离线测试映射

| 测试 | 覆盖 |
|---|---|
| `tools/jvm-host/test/RuntimeTest.java` | 结果回调、helper API、错误与 preResult、沙箱拦截、evalJs、超时 |
| `tools/jvm-host/test/SelectorTest.java` | `HikerSelector` 选择器语法与 js 后处理 |
| `tools/jvm-host/test/HttpTest.java` | fetch/request/post/batchFetch、URL 增强、gzip、响应上限 |
| `tools/jvm-host/test/ParserTest.java` | 列表/搜索/详情/子页面/lazyRule/preRule/最新章节 |
| `tools/jvm-host/test/StoreTest.java` | 变量/规则存储/虚拟文件/私有文件/路径穿越 |
| `tools/jvm-host/test/CryptoTest.java` | base64/URL/AES/RSA/RC4/md5/CryptoJS/私有 JS |
| `tools/jvm-host/test/ModuleTest.java` | $.require/$.exports/Hikerurl/storage0/页面请求/UI 降级/公共存储/协议分类/结果列表变更 |
| `tools/jvm-host/test/CompatTest.java` | C12-2 Rhino ES6 兼容预处理（对象简写/模板字符串/动态 eval） |
| `tools/jvm-host/test/RealSampleTest.java` | C12-4 真实 400.js 风格样本：pdfa/pdfh/pd/lazyRule/const/箭头/数组解构/home/category/search/detail/play |
| `tools/jvm-host/test/JuheProbe.java` | C12 样本 2 真实聚合影视规则离线诊断（不依赖外网） |
| `tools/jvm-host/test/RuleTest.java` | C11/D1 HikerRule → TVBox Spider 全链路与 UI 控件过滤 |
