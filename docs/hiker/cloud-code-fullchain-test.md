# 海阔云口令本地全链路解析测试表（2026-12-26）

## 测试范围与方法

- **口令来源**：仓库历史验证记录中的真实口令 + 公开社区分享的影视类口令，共拉取 16 条候选，成功解码 11 条单规则（5 条因口令过期或来源失效返回空 `data`；另有 2 条在初筛阶段即返回空 `data`）。
- **解码链**：`GET https://pasteme.tyrantg.com/api/getContent/<id>`（`Referer: https://pasteme.tyrantg.com/`）→ `data` 字段 `小程序￥home_rule_v2￥base64://@名称@payload` → UTF-8 Base64 解码为规则 JSON，与 `HikerRuleStore.ets` 的应用侧逻辑一致。
- **执行链**：`SpiderRunner.call("com.github.catvod.spider.HikerRule", ...)`，ext = `hiker:v1;dir=D:/debug_archive/hiker-fullchain;key=hiker:<id>`，JDK 17（与鸿蒙内嵌 JVM 一致）、`-Dfile.encoding=UTF-8 -Xverify:none`，单步超时 45s；与真机同宿主类。
  1. **主页**：`homeContent(true)` → `class` 与 `list`；
  2. **分类**：取 `class[0].type_id` 调 `categoryContent(tid, "1", true, {cateId:tid})`；
  3. **详情**：取首页首条 `vod_id`（首页空则取分类首条）调 `detailContent` → `vod_play_from` / `vod_play_url`；
  4. **播放**：依次尝试各线路首集调 `playerContent`（最多 8 条线路），直到拿到可播放直链。
- **原始产物**（均在 D 盘）：`D:/debug_archive/hiker-fullchain/`（`manifest.json`、`hiker/rules/*.json`、`result.json`、`result.tsv`、`run.log`、`HikerFullChainTest.java`、`DiagItems.java`）。

## 按口令测试表

| # | 云口令（ID） | 规则名 | 规则 type | 主页 分类/列表 | 首分类 列表 | 详情 线路/首线集数 | 播放结果 | 结论 |
|---:|---|---|---|---:|---:|---|---|---|
| 1 | `云6oooole/xxxxxx/vp9sc0mtmc7vdazk` | 聚合影视 | video | 6 / 24 | 24 | 1 / 2 | `M3U8`，`apd-vlive...tc.qq.com`（481 字符） | ✅ 全链路通过 |
| 2 | `云6oooole/xxxxxx/v1p6h9srn5tg4w66` | 云享4K | video | 14 / 84 | 21 | 1 / 1 | `M3U8`，`111.170.58.66:2628/hls/...m3u8`（143 字符） | ✅ 全链路通过 |
| 3 | `云6oooole/xxxxxx/qh6zdtgo7nrmbvsi` | 红果短剧 | other（影视布局） | 6 / 24 | 24 | 1 / 84 | 真实视频直链 `https://v11-hgweb.qznovelvod.com/...`（488 字符） | ✅ 全链路通过；修复首页「搜索/清理」控件混入后由失败转通过 |
| 4 | `云6oooole/xxxxxx/p2chepkfkknevvdl` | 红果剧场 | video | 11 / 50 | 50 | 1 / 180 | `红果未取得可播放的本地媒体` | ⚠️ 主页/分类/详情正常；播放需本地 `file:///` 三斜杠路径，Windows 探针产出 `file://D:/...` 不满足规则自身 `^file:///` 校验，真机 POSIX 路径可通（见 §8.29 验证） |
| 5 | `云6oooole/xxxxxx/voyrkwgumugikufd` | 疯狂影视 | video | 12 / 125 | 36 | 1 / 1 | `M3U8`，`bfikuncdn.com/.../index.m3u8`（61 字符） | ✅ 全链路通过 |
| 6 | `云6oooole/xxxxxx/gqowij9a8csg2ifg` | 275听书 | video | 4 / 20 | 20 | 1 / 50 | 音频直链 `https://www.i275.com/api/audio/643755` | ✅ 全链路通过（有声书/音频） |
| 7 | `云6oooole/xxxxxx/psbc8xpsd8hotyck` | 独播库 | all | 4 / 48 | 48 | 1 / 1 | `M3U8`，`vid.dbokutv.com/.../chunklist...`（136 字符） | ✅ 全链路通过 |
| 8 | `云6oooole/xxxxxx/jmcowmoszlmqxroi` | 电影先生 | video | 5 / 20 | 20 | 1 / 12 | `M3U8`，`v.fengbao15.com/.../index.m3u8`（76 字符） | ✅ 全链路通过；修复子页 `js:` 前缀、`body&&` 选择器与单线路分组后产出 12 集（观察项：规则自身把整页文本写入 `vod_name` 导致标题过长） |
| 9 | `云6oooole/xxxxxx/gjbwhio4e9sak7ok` | 片帝4K | video | 5 / 0 | 0 | 0 / 0 | 无选集 | ❌ 上游接口当前无数据（规则 5 个分类正常，首页与分类均 0 条） |
| 10 | `云6oooole/xxxxxx/3hetdacihaca0ami` | 北觅影视 | video | 24 / 40 | 67 | 7 / 1 | `M3U8`，`play.dyttzyv.com/.../index.m3u8`（59 字符） | ✅ 全链路通过；修复「? 网页搜」后分类标题正常，7 条 `video://` 网页嗅探线路本地复验 7/7 解析出真实 m3u8 |
| 11 | `云6oooole/xxxxxx/kvawnus55f9vqvco` | ZRF聚合直播 | live | 8 / 30 | 30 | 直播频道（非选集） | 8 平台分类 / 225 频道，首频道解析出 `al.hls.huya.com/...m3u8` | ✅ 已内置为聚合直播规则并接入直播列表，播放时动态换取真实直链（见「聚合直播接入」） |
| 12 | `云6oooole/xxxxxx/ajjo4cdr1l9rpesr` | 91看电视 | all（直播特征 → live） | 15 / 76 | 0（分类展开无频道） | 直播频道（非选集） | 回退首页 76 频道，详情输出 18 条 m3u8 线路，首频道解析出 `cdnrrs.gx.chinamobile.com/PLTV/.../index.m3u8` | ✅ 三项通用扩展落地后 3/3 抽样频道通过（见「`type=live` 通用扩展」） |

**统计**：12 条规则中 **8 条全链路跑通真实直链**（其中 7 条视频 M3U8/直链、1 条音频直链）；1 条主页/分类/详情正常、播放受 Windows 本地路径格式限制；1 条上游域名被反诈拦截无数据；2 条直播类规则已接入直播列表（ZRF聚合直播 8 分类 / 225 频道、91看电视回退首页 76 频道，均解析出真实 m3u8）。主页与分类解析 **12/12 成功**。

## 本轮测试发现并修复的解析缺陷

均属宿主通用过滤逻辑，不针对具体规则名硬编码：

1. **首页列表混入无图功能控件**：`toVodList()` 原未过滤无图且标题为「搜索/清理」等无意义功能的条目，导致红果短剧首页首条为伪卡片，详情请求失败。修复为在 `toVodList()` 中剔除「无图 + `isMeaninglessNavTitle`」条目，同时保留带业务标题的分类切换按钮（避免 `RealSampleTest` 400 样本回归）。
2. **带装饰前缀的清缓存/网页搜按钮合成分类**：`isMeaninglessNavTitle()` 正则补 `清缓存|网页搜|搜片|搜索片`，覆盖 `? 清缓存`（电影先生）、`? 网页搜`（北觅影视）等带图标/乱码前缀的纯功能按钮。
3. **子页 `js:` 前缀未剥离**（电影先生详情 `eval(JSON.parse(request('hiker://page/ej')).rule)` 语法报错）：`HikerApi.pageJson()` 与 `m.put("rule", ...)` 对 `rule` 字段先剥离 `js:` 再走 `HikerJsCompat.transform()`，与 `pageCode()` 语义对齐。
4. **`body&&` 复合选择器失效**（电影先生详情页选择器以 `body&&` 开头）：`HikerSelector.selectElementsWithoutOr()` 在 `element` 为 `Document` 时忽略根段 `body`，让后续子选择器正常匹配。
5. **单线路规则详情分组缺失**：`HikerRule.detailContent()` 原仅在 `detailLines.names.size() >= 2` 时写 `vod_play_from`，导致单线路规则不输出选集；改为 `>= 1` 时也写入线路分组。
6. **`video://` 网页嗅探不支持**（北觅影视 7 条线路）：`sniffVideoFromPage()` 原只抓未转义绝对 URL，无法处理 `\/` JSON 转义与详情页下钻。按手册 §43 增强为：先解码 JS/JSON/HTML 转义（`\/`、`\u002F`、`&amp;` 等），按「内联 JSON 字段 → 绝对媒体直链 → 相对媒体直链」优先级提取；未命中时跟进 `iframe`、`data-href`/`href`、`window.location` 最多 2 层下钻，带 `visited` 循环防护与最多 8 条候选链接，并继承请求头，最终输出 `parse=0 + url + header` 的播放结果。北觅影视 7 条线路本地复验 **7/7 解析出真实 m3u8**。
7. **沙箱看门狗超时熔断慢**：`HikerSandbox.observeInstructionCount()` 增加中断标记检查，使 `owner.interrupt()` 后 Rhino 解释循环可在下一次指令观察回调立即退出（此前需跑满 600M 指令上限，实测 2~12s）；`runInContext` 对看门狗已超时触发的 `RhinoException` 统一归为 `hiker script timeout`。
8. **「线路N」形式的真实播放项被误判为 UI 控件**（91看电视详情 `detail_find_rule` 以 `setHomeResult` 输出 `title:'线路1'`, `url:'http://...index.m3u8#isVideo=true'`）：`isUiControlItem()` 原仅按标题正则剔除含「线路」的项，导致详情 `vod_play_from`/`vod_play_url` 为空。现先判定 URL 是否为真实播放载荷（媒体后缀 / `isVideo=true` / `video://` / `kdsvod://` / `htmlplay://` / JSON `{"urls":[...]}`），是则直接放行；`selectDetailPlayItems()` 同步放行 JSON 播放对象。修复后 91看电视首频道详情输出 1 线路 / 18 条真实 m3u8，属所有直播与多线路规则的通用修复。

### `video://` 网页嗅探验证

- 离线单测 `tools/jvm-host/test/VideoSniffTest.java`（本地 `HttpServer`，无外网依赖）：覆盖 `\/` JSON 转义直链、详情页 → 播放页下钻、`iframe` + `//` 协议相对 + 相对媒体路径、循环链接与非媒体资源拒绝，4 组断言全部通过，已纳入 `run_offline_regression.sh`。
- 北觅影视真实规则 `DiagBeimiPlay.java` 复验：7/7 线路拿到真实 `play.dyttzyv.com` / `svip.dyttai.com` m3u8，无错误。

### 分类解析阶段隐藏非音视频类（小说/漫画/图片/文章等，保留听书/音频）

- 问题：部分规则 `type=video`（或 `other` 带影视布局），但分类里仍混有小说、漫画、图片、文章等非音视频类；原实现只按规则 `type` 决定是否写入线路，未过滤分类。听书/评书/有声/音频/音乐属于可解析播放内容，应予以保留。
- 方案：宿主 `HikerRule.homeContent()` 在 `classList()` 前统一过 `filterVideoClasses()`，ArkTS 侧 `ContentCategoryFilter.ets` 在 `JsonParser.parseJsonHome()` / `XmlParser.parseXmlHome()` 做同口径过滤（覆盖 TVBox JSON/XML 与海阔全源）。
  - 按分类名与 `type_id` 语义识别非音视频类（小说/电子书/书城/漫画/图片/壁纸/写真/图库/文章/段子/`fq=novel|comic|pic|image` 等），`audio`/`music`/`fq=audio` 不属于过滤目标；
  - 明确视频/直播/听书/音频语义优先保留（「小说改编剧」「音乐MV」「听书」「评书」等）；
  - 规则/源标题自身即非音视频内容且无音视频语义（如「某小说书城」）时隐藏其全部分类；「275听书」「XX音乐」等标题保留；
  - 直播规则（`type=live` 或含 `liveSource`/`get_channel.php`/`央视+卫视` 特征）跳过过滤，保留央视/卫视/新闻/购物等频道分类；
  - 同步清理 `filters` 中已隐藏分类及其非音视频选项；
  - 默认开启，可在「设置 → 播放源 → 源过滤」中关闭（`hideNonVideo=0` 透传给宿主）。
- 真实分类复验（`DiagCatScan.java`）：
  - 红果短剧 `qh6zdtgo7nrmbvsi`（`type=other`，影视布局）：6 → 4，保留 `真人剧 / 漫剧 / AI剧 / 听书`，隐藏 `漫画 / 小说`；
  - 275听书 `gqowij9a8csg2ifg`（`type=video`）：4 → 4，保留 `分类 / 热门 / 评书 / 榜单`；
  - 北觅影视 24、聚合影视 6、91看电视 15、ZRF聚合直播 8 均保持不变。
- 离线单测 `tools/jvm-host/test/NonVideoCategoryFilterTest.java`：7 组断言（含听书/音频保留、正向词优先、标题判定、`type_id` 判定、live 跳过、开关关闭）全部通过。

### 小程序式子页目录选集与播放（红果短剧听书）

- 问题：红果短剧 `qh6zdtgo7nrmbvsi` 的「听书」分类条目指向 `hiker://page/audio`，该页面 `setResult` 输出的是 UI 目录（章节行 `col_type=text_1`，真实章节动作写在 `extra.url = hiker://page/aplay?book=...&item=...&i=...`），并非标准 `vod_play_url`，导致详情 0 选集、无法播放。
- 方案（通用语义，不针对规则名/页面名硬编码）：
  - `HikerRule.toDetailVod()` 在常规选集不足 2 条时调用 `pageNavEpisodeItems()`：按 `extra.url` 目标子页路径分组，排除封面头卡（`movie_*`/带图）、`flex_button` 与 UI 控件，取数量最多的一组（≥2）提升为标准 `vod_play_from` / `vod_play_url`；
  - `HikerRule.playerContent()` 对 `hiker://page/...` 播放 ID 调用 `playFromPage()`，执行对应子页脚本并从渲染结果（条目 `url` 或 `extra.url`）提取首个真实可播载荷后交 `playJson()` 归一化。
- 真实规则复验（`D:/debug_archive/hiker-fullchain/DiagHongguoAudioEpisodes.java`）：3 部听书分别解析出 867 / 537 / 1990 章，标题从「第1章」起且无封面头卡重复；每部抽样首集、第 2 集、中集、末集共 12/12 解析出 `v*-fq-tts.fqnovelvod.com/...` 真实音频直链。
- 离线单测 `tools/jvm-host/test/PageNavEpisodeTest.java`：本地 `HttpServer` + 合成 `pages` 规则，覆盖分类→详情选集去重→`playerContent` 子页取链全链路，已纳入 `run_offline_regression.sh`（16 PASS / 1 KNOWN / 0 FAIL）。

### 聚合直播接入

- 内置 `type=live` 的「ZRF聚合直播」规则到 `entry/src/main/resources/resfile/hiker/7a52464d454c4956.json`（key `hiker:7a52464d454c4956`），由 `HikerRuleStore.ensureBuiltinLiveRule()` 按需落到 `filesDir/hiker/rules/` 与 `index.json`；用户显式禁用则不重装。
- `HikerRuleStore` 新增 `isHikerStoredType()`，允许 `type=live` 规则导入存储，但影视线路仍只按 `isHikerLineType()`（video/audio/music）写入。
- 新增 `entry/src/main/ets/api/HikerLiveProvider.ets`：消费已启用的 live 规则，按分类展开为 `LiveChannelGroup`，频道地址用 `hikerlive://<key>|<encodedVodId>` 伪 URL；`LivePlayPage` 异步追加到直播列表末尾，点击频道时调用 `resolveHikerLiveUrl()` → `JvmSpider.playerContent()` 动态换取真实直链与 header，避免缓存过期 m3u8；快速切台由 `hikerLiveSeq` 防串台。
- 本地等价验证（`DiagHikerLiveProvider.java`）：**8 分类 / 225 频道**，首频道解析出真实 `al.hls.huya.com/...m3u8`。

### `type=live` 通用扩展（91看电视复验）

针对「ZRF 能播、换个直播口令能否播」的问题，落地三项通用能力，不针对具体规则名硬编码：

1. **直播规则类别推断**（`HikerRuleStore.hikerRuleTypeOf()`）：`type=all/other` 且具备直播强特征（`liveSource`/`liveSourceName`、`kdsvod://`、`htmlplay://`、`get_channel.php`、`get_source.php`、央视+卫视分类与 IPTV 语义）时推断为 `live`；`type=other` 带影视布局仍归 `video`，避免误伤影视规则。91看电视（`type=all`）据此进入直播列表而非影视线路。
2. **分类空回退首页 list**（`HikerLiveProvider.loadHikerLiveGroups()`）：原仅 `class` 为空时用首页 `list`；现统计全部分类请求产出的有效频道数，为 0 时统一回退首页 `list`（部分直播规则把频道全放首页，分类接口无数据）。91看电视 15 个分类均 0 频道，回退后得到 76 个频道分组。
3. **非媒体返回二段解析**（`HikerLiveProvider.resolveHikerLiveUrl()`）：`playerContent()` 返回非媒体 JSON 接口地址（无媒体后缀且含 query 或 `.php/.json/.ashx/.aspx`，如 `get_source.php?ename=...`）时，先调 `detailContent()` 展开 `vod_play_url` 并清洗 `%23isVideo=true` / `kdsvod://` / `htmlplay://` / `{"urls":[...]}` 等海阔私有标记；仍无结果再请求该 JSON 接口，递归抽取 `liveSource`/`urls`/`url`/`play_url`/`m3u8`/`data`/`list` 中的可播地址。直达 m3u8 的规则（ZRF）不触发二段解析，零额外开销。

本地镜像验证（`D:/debug_archive/hiker-fullchain/Diag91LiveFullChain.java`，与 ArkTS 逻辑等价）：
- 91看电视：`classes=15 list=76` → 分类 0 频道 → 回退首页 list → 3/3 抽样频道经 `detailContent` 解析出 `cdnrrs.gx.chinamobile.com/PLTV/.../index.m3u8`；强制走 `liveSourceJson` 分支同样 3/3 通过。
- ZRF聚合直播：分类 225 频道，3/3 抽样频道直达 `al.hls.huya.com/...m3u8`，未触发二段解析。

回归验证：`NavControlFilterTest` 扩展 4 项断言全过；`check_invariants.py` **9 PASS / 0 FAIL**；`run_offline_regression.sh` **15 PASS / 1 KNOWN（RuleTest 既有）/ 0 FAIL**（含新增 `VideoSniffTest`、`NonVideoCategoryFilterTest`）；12 条云口令中 8 条全链路跑通真实直链、2 条直播规则接入直播列表；`hvigorw assembleHap` **BUILD SUCCESSFUL（43s143ms）**，HAP 内含内置规则资源（48,954 字节，SHA-256 与磁盘一致）及 `HikerRule*.class`（含 `HikerRule$SniffResult.class`）、`HikerHtmlParser.class`、`HikerApi.class`、`HikerSelector.class`、`HikerRuntime.class`、`HikerSession.class`、`HikerStore.class`、`HikerSandbox.class`、`LoadNiMa.class`、`hiker/aes.js`，SHA-256 与磁盘重编产物逐一核对一致。

## 排除的失效口令

以下 7 条候选来自公开教程/云剪贴板，拉取 `data` 为空，属口令过期或来源失效，未纳入测试表：`omsothgqecmecj52`、`iyhkru1sw8jeq3od`、`obize4hgwcqcnrv8`、`2wi8x3epjeholvw6`、`qvy3cecpjl7ikygn`、`vwbvvj5xy7omjlgg`、`plte1yqdv0o440fp`。

> 说明：本测试仅验证规则解析引擎能力，未下载或分发任何媒体内容；口令与规则文件仅保存在 D 盘调试目录。本轮按要求仅做本地测试，未做真机全链路复验。

### 云5口令（`云5oooole/<id>` / cmd.im）支持与 `x58f` 复验

- 映射依据（`hiker-miniapp-spec` §5.5.2 `CmdImporter`）：`canParse` 认 `https://cmd.im/` 与 `云5oooole`，取回为 `GET https://cmd.im/<id>`；响应为笔记页 HTML，正文位于 `<div class="test_box">…</div>`，内容是**口令纯文本**（非 JSON 信封），与云6 `BailanImporter` 不同。
- 新增实现（`entry/src/main/ets/utils/HikerRuleStore.ets`）：
  - `parseHikerCloudCode()` / `isHikerCloud5Code()` 支持二段 `云5oooole/<id>` 与 `https://cmd.im/<id>`；
  - `extractHikerCloudCodes()` / `extractHikerImportEntries()` 统一识别 `云6oooole/<bucket>/<id>`、`云5oooole/<id>`、`https://cmd.im/<id>`，按「版本 + ID」去重（`cloud5|x58f` 与 `cloud6|x58f` 不互相覆盖）；
  - `fetchHikerCloud5Payload()` 请求 `cmd.im/<id>`，`extractCmdImText()` 提取 `test_box` 正文并解码 HTML 实体（无口令标记的 HTML 书签类内容自动剥离标签）；
  - `ConfigLineStore.detectConfigLineKind()` 与设置页提示文案同步支持 `云5oooole/<id>` / `cmd.im/<id>`。
- `云5oooole/x58f` 实测：`GET https://cmd.im/x58f` 返回 319,640 字节 HTML（chunked），`test_box` 正文 317,444 字符，为
  `海阔视界规则分享，当前分享的是：小程序￥home_rule_v2￥base64://@云享4K@<base64>`；Base64 解码得到 238,047 字节规则 JSON（`title=云享4K`、`type=video`、`version=3`、`col_type=movie_3`、`url=hiker://empty##fypage`，含 `pages` 与 `$.require("hanshu")`）。
- **与云6口令同一规则**：解码结果与 `云6oooole/xxxxxx/v1p6h9srn5tg4w66`（`hiker/rules/v1p6h9srn5tg4w66.json`）逐字节一致，SHA-256 均为 `61f4dfe91ca62c46a92ec728fdbae436c18a8899d6ed062695e5405975ff4676`。因此该规则的全链路能力（主页 84 / 分类 21 / 详情多线路 / 播放 M3U8）沿用既有复验结果。
- 编译验证：`hvigorw assembleHap` **BUILD SUCCESSFUL**；未改宿主 Java，无需重跑 `run_offline_regression.sh`。
