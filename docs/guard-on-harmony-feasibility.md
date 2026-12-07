# csp_*Guard 能否在鸿蒙直接实现 — 结论与证据

## 结论

**能。不需要另开服务。**

Guard spider 的本质是**普通 HTTP 抓取 + HTML/JSON 解析**，没有加密通信、
没有私有协议、不依赖 ART 运行时。所谓"Guard"只是把同一批 Java spider
打包进加密 payload 分发，剥开后就是常规 MacCMS/API 抓取器。

## 证据链

1. 真机 `app_process` 复刻宿主 → payload 被等长解密成 ZIP（`PK\x03\x04`）
2. ZIP 内 `classes.dex` 2,181,088B，含 **1206 个类 / 109 个 Spider 子类**
3. 反编译每个 Spider，提取站点/URL 模板/CSS 选择器 → `guard-spiders-extracted.json`
   - **85 / 109 个能直接提取到站点域名**
4. 典型样本：

| 源 | 站点 | URL 模板 | 解析方式 |
|---|---|---|---|
| `AiNewHuaJuan` | `https://www.hjzhencai.top` | `/index.php/vod/show/id/{id}/page/{pg}.html`、`/index.php/ajax/suggest?mid=1&wd={kw}&limit=50`、`/index.php/vod/detail/id/{id}.html` | CSS 选择器 `.module-item` / `.module-poster-item` / `.module-info-item` |
| `AiNewWogg` | `https://www.wogg.net` | `/index.php/vodsearch/`、`/index.php/vodshow/` | `.module-item` / `.module-search-item` / `.module-item-pic img` |
| `AiNewWoNiu4K` | `https://wn4k.com` | `/vodsearch/`、`/vodtype/` | `.detail-panel` / `.meta-item` / `.premium-poster img` |
| `NewDouBan` | `frodo.douban.com` / `api.douban.com` | 豆瓣 API | JSON |

`AiNewHuaJuan` 的 `searchContent` 实际只有两步：先打
`/index.php/ajax/suggest?mid=1&wd={kw}&limit=50` 拿 JSON，失败再打
`/index.php/vod/search.html?wd={kw}&page={pg}` 解 HTML。没有任何加密。

## 在鸿蒙落地的方案

### 方案 A（推荐）——规则驱动的通用 spider
1. 用 `scripts/wexguard_reverse/extract_guard_spiders.py` 产出规则（站点 + 三套 URL 模板 + 选择器）
2. 鸿蒙侧写**一个通用 HTML spider**（ArkTS）：按规则发请求、按选择器抽字段、拼 TVBox 标准 JSON
3. 每个源只是一份规则数据，不再需要 Java

与项目已有的 `XbpqSpider` / `XbpqRule` 思路完全一致，可复用同一套解析骨架。

### 方案 B ——复用现有 XBPQ 引擎
把提取结果翻译成 XBPQ 规则格式（`分类$ID#` + `分类url` + `图片`/`链接`/`简介` 取值规则），
`csp_*Guard` 源直接改走 `csp_XBPQ`，**零新增引擎代码**。

### 不采用的方案
- 鸿蒙侧执行 DEX：无 ART，不可能
- 真机常驻 HTTP 服务：用户要求不另开服务，且需要真机常亮

## 工作量与取舍

- 109 个源里绝大多数是同类 MacCMS 模板，规则可自动生成
- 少数依赖特殊 API/签名的（如 `AiNewPanLian` 走百度 OCR、`AnimeAiApiBase` 走 nyafun API）
  需要单独适配，可先跳过
- 建议先覆盖用户常用源（5~10 个），验证后再批量扩

## 复现

```bash
# 真机 dump 解密后的 ZIP（写成流式文件，需轮询抓取）
python3 scripts/wexguard_reverse/extract_guard_spiders.py payload/classes.dex out.json
```
