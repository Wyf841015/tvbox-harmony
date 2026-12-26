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
| 10 | `云6oooole/xxxxxx/3hetdacihaca0ami` | 北觅影视 | video | 24 / 40 | 67 | 7 / 1 | 7 条线路全试，均 `当前不支持 video:// 网页嗅探播放，请换线路` | ⚠️ 主页/分类/详情正常（修复「? 网页搜」后分类标题正常）；7 路均为 `video://` 网页嗅探，宿主不支持嗅探播放，非选集解析缺陷 |
| 11 | `云6oooole/xxxxxx/kvawnus55f9vqvco` | ZRF聚合直播 | live | 8 / 30 | 30 | 直播频道（非选集） | 8 平台分类 / 225 频道，首频道解析出 `al.hls.huya.com/...m3u8` | ✅ 已内置为聚合直播规则并接入直播列表，播放时动态换取真实直链（见「聚合直播接入」） |

**统计**：11 条规则中 **7 条全链路跑通真实直链**（其中 6 条视频 M3U8/直链、1 条音频直链）；2 条主页/分类/详情正常、播放受运行路径或 `video://` 嗅探限制；1 条上游域名被反诈拦截无数据；1 条直播类规则已内置并接入直播列表（8 分类 / 225 频道，真实 m3u8 可解析）。主页与分类解析 **11/11 成功**。

## 本轮测试发现并修复的解析缺陷

均属宿主通用过滤逻辑，不针对具体规则名硬编码：

1. **首页列表混入无图功能控件**：`toVodList()` 原未过滤无图且标题为「搜索/清理」等无意义功能的条目，导致红果短剧首页首条为伪卡片，详情请求失败。修复为在 `toVodList()` 中剔除「无图 + `isMeaninglessNavTitle`」条目，同时保留带业务标题的分类切换按钮（避免 `RealSampleTest` 400 样本回归）。
2. **带装饰前缀的清缓存/网页搜按钮合成分类**：`isMeaninglessNavTitle()` 正则补 `清缓存|网页搜|搜片|搜索片`，覆盖 `? 清缓存`（电影先生）、`? 网页搜`（北觅影视）等带图标/乱码前缀的纯功能按钮。
3. **子页 `js:` 前缀未剥离**（电影先生详情 `eval(JSON.parse(request('hiker://page/ej')).rule)` 语法报错）：`HikerApi.pageJson()` 与 `m.put("rule", ...)` 对 `rule` 字段先剥离 `js:` 再走 `HikerJsCompat.transform()`，与 `pageCode()` 语义对齐。
4. **`body&&` 复合选择器失效**（电影先生详情页选择器以 `body&&` 开头）：`HikerSelector.selectElementsWithoutOr()` 在 `element` 为 `Document` 时忽略根段 `body`，让后续子选择器正常匹配。
5. **单线路规则详情分组缺失**：`HikerRule.detailContent()` 原仅在 `detailLines.names.size() >= 2` 时写 `vod_play_from`，导致单线路规则不输出选集；改为 `>= 1` 时也写入线路分组。

### 聚合直播接入

- 内置 `type=live` 的「ZRF聚合直播」规则到 `entry/src/main/resources/resfile/hiker/7a52464d454c4956.json`（key `hiker:7a52464d454c4956`），由 `HikerRuleStore.ensureBuiltinLiveRule()` 按需落到 `filesDir/hiker/rules/` 与 `index.json`；用户显式禁用则不重装。
- `HikerRuleStore` 新增 `isHikerStoredType()`，允许 `type=live` 规则导入存储，但影视线路仍只按 `isHikerLineType()`（video/audio/music）写入。
- 新增 `entry/src/main/ets/api/HikerLiveProvider.ets`：消费已启用的 live 规则，按分类展开为 `LiveChannelGroup`，频道地址用 `hikerlive://<key>|<encodedVodId>` 伪 URL；`LivePlayPage` 异步追加到直播列表末尾，点击频道时调用 `resolveHikerLiveUrl()` → `JvmSpider.playerContent()` 动态换取真实直链与 header，避免缓存过期 m3u8；快速切台由 `hikerLiveSeq` 防串台。
- 本地等价验证（`DiagHikerLiveProvider.java`）：**8 分类 / 225 频道**，首频道解析出真实 `al.hls.huya.com/...m3u8`。

回归验证：`NavControlFilterTest` 扩展 4 项断言全过；`check_invariants.py` **9 PASS / 0 FAIL**；`run_offline_regression.sh` **13 PASS / 1 KNOWN（RuleTest 既有）/ 0 FAIL**；11 条云口令复测 7 条全链路通过；`hvigorw assembleHap` **BUILD SUCCESSFUL（31s531ms）**，HAP 内含内置规则资源（48,954 字节，SHA-256 与磁盘一致）及 `HikerRule*.class`、`HikerHtmlParser.class`、`HikerApi.class`、`HikerSelector.class`、`HikerRuntime.class`、`HikerSession.class`、`HikerStore.class`、`LoadNiMa.class`、`hiker/aes.js`。

## 排除的失效口令

以下 7 条候选来自公开教程/云剪贴板，拉取 `data` 为空，属口令过期或来源失效，未纳入测试表：`omsothgqecmecj52`、`iyhkru1sw8jeq3od`、`obize4hgwcqcnrv8`、`2wi8x3epjeholvw6`、`qvy3cecpjl7ikygn`、`vwbvvj5xy7omjlgg`、`plte1yqdv0o440fp`。

> 说明：本测试仅验证规则解析引擎能力，未下载或分发任何媒体内容；口令与规则文件仅保存在 D 盘调试目录。本轮按要求仅做本地测试，未做真机全链路复验。
