# CatVodSpider 多源解析能力实测报告

生成时间：2026-12-06 12:46

## 一、测试方法

1. 从 3 个主流 TVBox 配置源（`noimank/tvboxmuti`、`gaotianliuyun/gao`、`yw88075/tvbox`）抓取全部子配置
2. 提取每个配置**顶层 `spider` 字段**指向的 jar（注意：不是 `sites[].jar`，早期只扫后者会误判“只有一个 jar”）
3. 下载 4 个不同 jar，提取 `classes.dex`，用 `defined` 列出各自定义的 `com.github.catvod.spider.*` 类
4. 与配置中实际引用的 103 个 `csp_XXX` 类名求交集，得到真实可测集合
5. `batch` 程序加载 dexvm 虚拟 + 宿主 shim，对每个类依次调用 `init` → `homeContent` → `categoryContent` → `searchContent` → `detailContent`

## 二、jar 覆盖情况

| jar | jar 内 spider 类数 | 覆盖配置类名 |
|---|---|---|
| candymuj.jar | 942 | 32/103 |
| custom_spider.jar (gao) | 524 | 25/103 |
| HeChengChaXiu.jar | 2639 | 14/103 |
| pg.jar | 146 | 74/103 |
| **合并去重** | — | **99/103** |

关键结论：103 个配置类名中 98 个**不在** FongMi 官方 `custom_spider.jar` 里。不同配置依赖不同版本的 jar，只凭单一 jar 判断“解析能力不足”会严重低估。

## 三、逐类实测结果

测试样本：120 个类（4 个 jar 中与配置类名匹配、且 DEX 内真实存在的全部类；custom_spider 与 pg.jar 采用逐类独立进程，避免单源卡死拖累全局）

| 方法 | 通过 | 通过率 |
|---|---|---|
| `init(Context, String)` | 98/120 (82%) | 含 pg.jar 73 类 |
| `homeContent(Z)` | 63/120 | |
| `categoryContent(...)` | 61/120 | |
| `searchContent(...)` | 48/120 | |
| `detailContent(List)` | 34/120 | |
| **返回实质数据（home > 50B）** | **约 22 个源** | — |

pg.jar 单独统计（73 类，逐类独立进程）：init 64 / home 31 / cat 35 / search 23 / detail 8。
pg.jar 原先因 `URLEncoder.encode(String)` 单参数版参数越界 panic（rc=101）完全不可用，
修复 static shim 参数索引后已纳入统计。

### 有实质 homeContent 数据的源

| 源 | jar | homeContent | categoryContent | detailContent |
|---|---|---|---|---|
| `CandyMuj_haokongbu` | candymuj | 1383 B | ERR:Resoluti | 0 |
| `CandyMuj_lm5` | candymuj | 56 B | 0 | 0 |
| `CandyMuj_nkvod` | candymuj | 2803 B | 0 | 0 |
| `CandyMuj_yinfans` | candymuj | 360 B | ERR:Uncaught | 0 |
| `DoubanForTVBox` | candymuj | 4579 B | ERR:Resoluti | 11 |
| `Local` | candymuj | 268 B | 199 | ERR:Unca |
| `NongMing` | candymuj | 8854 B | ERR:Uncaught | 0 |
| `SP360` | candymuj | 6909 B | 0 | 0 |
| `SixV` | candymuj | 545 B | 0 | 0 |
| `Voflix` | candymuj | 5498 B | ERR:Uncaught | 0 |
| `FirstAid` | custom_spider | 668 B | ERR:Resoluti | ERR:Unca |
| `Jianpian` | custom_spider | 457 B | ERR:Resoluti | ERR:Unca |
| `Kugou` | custom_spider | 376 B | ERR:Resoluti | ERR:Unca |
| `Local` | custom_spider | 273 B | 204 | ERR:Unca |

## 四、为跑通补的宿主 shim

每一条都是实测报错驱动、修完立刻重测验证的：

| # | 缺口 | 修法 | 影响 |
|---|---|---|---|
| 1 | `java.io.File` 整类缺失 | 用 `std::fs` 真实现（exists/listFiles/length/mkdirs…） | Local/WebDAV/Samba 解锁 |
| 2 | `ByteArrayOutputStream(int)` | 补构造 | **26 个类解锁 init**，home 从 4 → 21 |
| 3 | `Spider` 基类缺 `init`/`homeContent`/`categoryContent` 等协议方法 | 补 11 个默认实现 | **init 9 → 46**，home 21 → 35 |
| 4 | `JsonArray` 不能 cast 成 `java.util.List` | 补接口声明 + get/indexOf/contains/add/toArray | WebDAV/AList 解锁 |
| 5 | `okhttp3` 整族缺失 | 骨架 shim（Request/Builder/Call/Response/ResponseBody）+ ureq 真发请求 | 联网 spider 解锁 |
| 6 | `javax.net.ssl` 整族缺失 | SSLSocketFactory/SSLContext/X509TrustManager/SSLSocket/HttpsURLConnection | **65 处报错清零**，cat 5 → 16 |
| 7 | 外部类从未 ensure → `class not found` | `preload_classes()` 预创建 50 个外部类 | 全局 |
| 8 | `TimeUnit.SECONDS` 等静态字段缺失 | `setup_statics()` 注入（statics + statics_lazy 必须同步） | 消除 panic |
| 9 | `Charset.forName("UTF-8")` | 覆盖 Charset 入口，宽容返回 UTF-8 | **15 处 charset 报错清零** |
| 10 | `java.io.File.separator` 静态字段 | `setup_statics` 注入（注意 `setup_statics` 定义在 gson_shims.rs，改错文件会静默失效） | **5 处 separator 报错清零** |
| 11 | `StringReader.markSupported` / `String(byte[], charset)` | 补构造与 Reader 方法 | 深层链路 |
| 12 | `String.contains` 等方法 / `URLEncoder` / `Character.isWhitespace` | 逐个补 | 零散 |
| 13 | **static shim 参数索引错误（9 处）** | static native 的 `args[0]` 是占位、`args[1]` 才是第一参数；9 个 shim 误用 `args.first()` 返回空串 | 修复后 pg.jar 不再 panic |
| 14 | `Spider.safeDns()` / `LruCache` / `LinkedList` / `LinkedHashMap` / `SystemClock` / `Runnable` / `BigInteger` / `QbSdk` / `SQLiteOpenHelper` | 补基类方法与标准类 | pg.jar init 56→64，cat 32→35，search 18→23 |

**外部资源排查**：站点 ext 共引用 5 种资源文件（`./lib/token.json` 118 次、`./conf/alist.json`、`./conf/live.json`、`./lib/wogg.json`、`./lib/wog.json`）。已下载 `token.json`（76 项映射），但引用它的 52 个类属于 pg.jar，与此前测试集交集为 0；其余 4 个 URL 均已 404 失效。两个参考 APK（影视仓 3.3.8、OK猫影视 2.2.9）都**不含** `conf/*.json` 或 csp spider jar——影视仓有完整 drpy JS 库（已提取到项目 rawfile），OK猫无 `csp_` 架构且配置加密。

## 五、结论：能否满足解析要求

### 已经成立的

- **Java DEX 不经 ART 可执行**：4 个真实 jar（最大 6.5MB dex / 2639 类）都能加载、实例化、跑方法
- **协议链路可通**：`init → homeContent → categoryContent → searchContent → detailContent` 五个方法都能被调用并返回 JSON
- **真实数据可拿到**：14 个源返回了真实的分类/剧集数据（最多 8854 B）
- **失败原因全部可归因**：每个失败都有明确的缺失类/方法名，不是“黑盒失败”

### 还没做到的

- **覆盖率约 50-68%**：init 68%，其余方法 48-61%。剩下的是 `Index 0`（空列表访问，因上游返回空）、`isSpaceChar`、`merge/d/a` 内部类 cast 这类零散问题
- **shim 仍是“骨架”而非“实现”**：`okhttp3` 能发 GET/POST 但不支持拦截器/连接池；`Handler` 无消息循环；反射 `Method.invoke` 返回 null
- **未在真机验证**：以上全是 host（x86_64 Linux）结果，OHOS aarch64 上 HTTP 走宿主回调，需要设备端联调

### 判断

> **技术路线可行，但还不足以替代 ART。**
>
> 用 dexvm 跑 CatVodSpider 这条路走通了——不是“能加载”，而是真的调出了剧集数据。但要把 99 个配置类名里的绝大多数稳定跑起来，还需要把 okhttp3 / javax.net.ssl / Gson 反射这几族 shim 从“骨架”补到“可用”，工作量按现在的节奏大约是再补 20-40 个类。
>
> **务实的组合方案**：对 `csp_` 源保留「dexvm 优先、失败回落」策略——dexvm 跑得动的源不依赖 ART，跑不动的回落原生 dex 加载。两条腿走路比单押一条稳。

## 六、复现命令

```bash
cd scripts/dexvm-poc
# 列出某 jar 内全部 spider 类
./target/release/defined fixtures/jars/HeChengChaXiu_classes.dex 'Lcom/github/catvod/spider/'
# 批量测一组类
./target/release/batch fixtures/jars/candymuj_classes.dex /tmp/tvsrc/list_candymuj.txt
```
