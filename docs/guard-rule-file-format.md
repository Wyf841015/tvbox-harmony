# Guard 规则系统 —— 外部规则文件格式与使用

把每个网站的解析规则从代码里挪到文件里。站点改版、换域名、新增源，
**改规则文件即生效，不用重新打包 HAP**。

---

## 1. 为什么要有这套东西

`csp_*Guard` 源在 jar 里只带 `.dex`，鸿蒙没有 ART/JVM 跑不了；
但它们反编译出来的逻辑其实很朴素：**HTTP 抓页面 + 按选择器取字段**。
所以鸿蒙侧不需要跑 Java，只需要一份「怎么抓、怎么取」的数据规则，
由 `GuardRule.ets` 里的解释器执行。

规则放在文件里而不是硬编码，带来三个好处：

- 站点换域名 → 改 `site` / `altDomains`
- 站点改版（选择器变了）→ 改对应字段选择器
- 新增网站 → 加一条规则，不重新发版

---

## 2. 规则三层（优先级从低到高）

| 层 | 位置 | 谁能改 | 说明 |
|---|---|---|---|
| ① 内置 | `entry/src/main/ets/api/GuardRulesData.ets` 的 `GUARD_RULES_JSON` | 开发者（编译期） | 手工用真实站点 HTML 核对过的兜底规则 |
| ② 运行时生成 | `<App filesDir>/guard_runtime_rules.json` | `GuardAutoRule` 自动写 | 下载 jar → 解密 → 抽 DEX → 探测站点后自动生成，只补内置没覆盖的源 |
| ③ 外部规则文件 | `<App filesDir>/guard_rules.json`<br>`<App filesDir>/guard_rules/*.json` | **用户 / 你** | 优先级最高，**可覆盖前两层** |

同一条规则按 `api` 归并：层级高的覆盖层级低的。
所以想修正一条已失效的内置规则，只要在外部文件里写同 `api` 的新规则即可。

---

## 3. 文件格式

推荐带信封（便于携带版本和说明）：

```json
{
  "version": 1,
  "name": "我的 Guard 规则",
  "updatedAt": "2026-12-08",
  "rules": [ { ... }, { ... } ]
}
```

也兼容裸数组（`[ {...}, {...} ]`），方便直接堆规则。

`version` 高于程序支持的版本时，加载会给出警告但仍尽量解析。

### 3.1 单条规则完整字段

```json
{
  "key": "花卷",
  "api": "csp_AiNewHuaJuanGuard",
  "site": "https://www.hjzhencai.top",
  "altDomains": ["https://backup1.top", "https://backup2.top"],
  "mode": "css",
  "ua": "",
  "referer": "",

  "home": {
    "url": "/",
    "catItem": ".navbar-item a[href*=/index.php/vod/type/id/]",
    "catId":   {"sel": "", "attr": "href", "pattern": "/id/(\\d+)", "group": 1},
    "catName": {"sel": "", "attr": "title", "pattern": "", "group": 1},
    "item": ".module-poster-item",
    "id":      {"sel": "", "attr": "href", "pattern": "/id/(\\d+)", "group": 1},
    "name":    {"sel": ".module-poster-item-title", "attr": "", "pattern": "", "group": 1},
    "pic":     {"sel": "img", "attr": "data-original|data-src|src", "pattern": "", "group": 1},
    "remarks": {"sel": ".module-item-note", "attr": "", "pattern": "", "group": 1}
  },

  "category": {
    "url": "/index.php/vod/show/id/{id}/page/{pg}.html",
    "item": ".module-poster-item",
    "id":      {"sel": "", "attr": "href", "pattern": "/id/(\\d+)", "group": 1},
    "name":    {"sel": ".module-poster-item-title", "attr": "", "pattern": "", "group": 1},
    "pic":     {"sel": "img", "attr": "data-original|data-src|src", "pattern": "", "group": 1},
    "remarks": {"sel": ".module-item-note", "attr": "", "pattern": "", "group": 1}
  },

  "search": {
    "url": "/index.php/vod/search.html?wd={wd}&page={pg}",
    "item": ".module-poster-item||.module-search-item",
    "id":      {"sel": "", "attr": "href", "pattern": "/id/(\\d+)", "group": 1},
    "name":    {"sel": ".module-poster-item-title", "attr": "", "pattern": "", "group": 1},
    "pic":     {"sel": "img", "attr": "data-original|data-src|src", "pattern": "", "group": 1},
    "remarks": {"sel": ".module-item-note", "attr": "", "pattern": "", "group": 1}
  },

  "detail": {
    "url": "/index.php/vod/detail/id/{id}.html",
    "name":    {"sel": "h1", "attr": "", "pattern": "", "group": 1},
    "pic":     {"sel": ".module-item-pic img||.module-info-poster img", "attr": "data-original|data-src|src"},
    "desc":    {"sel": ".module-info-introduction-content||.module-info-introduction"},
    "remarks": {"sel": ".module-info-item-content"},
    "year":    {"sel": ""}, "area": {"sel": ""},
    "director": {"sel": ""}, "actor": {"sel": ""}
  },

  "play": {
    "fromItem": ".down-src",
    "fromName": {"sel": "", "attr": ""},
    "urlItem": ".down-card",
    "urlName": {"sel": ".down-card-name"},
    "urlHref": {"sel": ".down-card-url", "attr": "href"}
  }
}
```

### 3.2 字段（GuardField）的取值逻辑

| 字段 | 含义 |
|---|---|
| `sel` | 相对条目节点的 CSS 选择器；**多候选用 `\|\|` 分隔**，从左到右取第一个命中的 |
| `attr` | 取该属性值，空串表示取文本；**多候选用 `\|` 分隔**（如 `data-original\|data-src\|src`）；`src` 类属性会自动过滤懒加载占位图 |
| `pattern` | 用于该值的正则，空串表示不提取 |
| `group` | 正则捕获组序号，默认 1 |
| `replace` | 替换表达式，形如 `a>>b#c>>d` |
| `prefix` | 结果前缀补全（站点根，用于 `//xx` 这类相对 URL） |

### 3.3 URL 模板占位符

| 占位符 | 含义 |
|---|---|
| `{id}` / `{cateId}` | 分类 id |
| `{pg}` / `{catePg}` | 页码 |
| `{wd}` | 搜索关键词 |

`mode`：

- `css` —— 抓 HTML，用 CSS 选择器取（覆盖约 41% 的 Guard 源）
- `json` —— 抓 JSON API，`sel` 写点号路径（覆盖约 38%）

---

## 4. 校验规则（不合格的条目会被跳过并报错，不影响其他条目）

一条规则要生效，至少满足：

1. `key`、`api`、`site` 非空
2. `mode` 只能是 `css` 或 `json`
3. `home` / `category` / `search` / `detail` **至少有一个**
4. `css` 模式下 `site` 必须 `http(s)://` 开头
5. `home` 存在时 `home.item` 非空
6. `category` 存在时 `category.url`、`category.item` 非空
7. `search` / `detail` 存在时其 `url` 非空

校验失败不会整份文件作废，只跳过坏条目，其余照常生效。

---

## 5. 怎么让 App 读到规则

外部规则文件放在 App 私有目录 `filesDir`：

```
<filesDir>/guard_rules.json          ← 单文件
<filesDir>/guard_rules/*.json        ← 目录，可放多个，按文件名排序后合并
```

`loadUserRules()` 在 `ApiConfig.ensureGuardRules()` 启动时调用，
两处都读、以 `api` 归并，后加载的覆盖先加载的。

**站点换域名时，最快的改法就是改这份文件，然后重启应用**。
内置规则和自动生成的规则都不用动。

---

## 6. 新增一个网站的操作步骤

### 方式 A：手写（有目标站 HTML 时最快，5 分钟）

1. 浏览器打开站点，F12 看列表页结构，找条目容器 class 和标题/封面/备注的 class
2. 打开任一详情页，找标题/封面/简介的选择器
3. 照 §3.1 写一条规则（`api` 必须与源的 `csp_XXXGuard` 一致）
4. 存成 `guard_rules.json` 导入
5. 应用里点该源验证；不对就调选择器再导入

### 方式 B：从反编译源码精确提取（站点结构复杂时最准）

Guard 的 payload 里带着全部 spider 实现，可以还原成可读 Java：

```bash
# 1) 从真机取回 guard payload（伪装 JAR 与解密后的 config.db 都是 APK 容器）
adb pull /data/local/tmp/guarddump/config.db
unzip -o config.db classes.dex        # 约 2.18MB，1206 个类

# 2) dex → JVM 字节码（18 秒）
d2j-dex2jar.sh -f -o guard.jar classes.dex

# 3) 反编译成 Java 源码（1206 个 .java）
java -jar cfr.jar guard.jar --outputdir decompiled

# 4) 看目标 spider 的实现
cat decompiled/com/github/catvod/spider/AiNewHuaJuan.java
```

源码里能直接读到要填进规则的每一项：

| 规则字段 | 在源码里找什么 |
|---|---|
| `site` | `public String d = "https://www.hjzhencai.top";` |
| `id` 的 `pattern` | `Pattern.compile("(?:/id/|/vodtype/|/type/id/)(\\d+)")` |
| `category.url` | `stringBuilder.append("/index.php/vod/show")` … `".html"` |
| `detail.url` | `"/index.php/vod/detail/id/"` |
| 选择器 | `h3.N("a[href*=/index.php/vod/type/id/]")` 这类调用里的字符串 |

这样提取的规则比「抓 DEX 里的字符串常量」准得多，因为能看到完整的
URL 拼接顺序和正则。

---

## 7. 现状与覆盖

| 项 | 数量 |
|---|---|
| 反编译可得 spider 类文件 | 318（其中主类 135、`merge/` 工具类 836） |
| 有站点域名的主类 | 78 |
| **最终内置可用规则** | **11**（手工核对 2 + 从反编译提取并联网验证 9） |
| 其中 css 模式 | 10 |
| 其中 json 模式 | 1（mdzyapi，实测返回 20 条真实片源） |

其余源交给运行时 `GuardAutoRule`：它会下载 jar、解密、抽 DEX、
按父类继承推断，再真实探测站点自动生成规则并落盘到 `guard_runtime_rules.json`。

未能产出的 126 个，原因分布（都是站点侧问题，不是规则写错）：

| 原因 | 数量 |
|---|---|
| 源码里没有站点域名（基类 / 内部类 / 依赖运行时配置） | 58 |
| 三条生成路径都失败（站点结构不支持通用 CSS 列表） | 47 |
| HTML 反推成功但验证不过（标题不像片名 / 缺封面） | 7 |
| 站点不可达（SSL / 连接失败 / 超时） | 14 |

### 8.1 提取与验证脚本链

```bash
# 1) dex → jar → Java 源码（一次性）
unzip -o config.db classes.dex
d2j-dex2jar.sh -f -o guard.jar classes.dex
java -jar cfr.jar guard.jar --outputdir .decompiled/guard

# 2) 源码提取 + HTML 反推 + 联网验证，产出规则文件
python3 scripts/probe_from_sites.py --out docs/guard-rules-extracted.json

# 3) 把验证过的规则并进内置（生成 GuardRulesData.ets）
python3 scripts/gen_guard_rules.py
```

| 脚本 | 职责 |
|---|---|
| `scripts/extract_guard_rules.py` | 从 Java 源码提 site / URL 模板 / 正则 / 选择器池 / json 字段 |
| `scripts/html_probe.py` | 从真实 HTML 反推列表容器与字段选择器 |
| `scripts/verify_guard_rules.py` | 联网验证：条目数 / 链接覆盖 / 封面 / 片名 / 详情链接是否达标 |
| `scripts/probe_from_sites.py` | 三条路径依次尝试，产出只含「真能抓到数据」的规则文件 |
| `scripts/gen_guard_rules.py` | 生成内置 `GuardRulesData.ets` |

---

## 8. 相关代码

| 文件 | 职责 |
|---|---|
| `api/GuardRule.ets` | 规则接口定义 + 解释执行（列表/分类/详情/播放解析） |
| `api/GuardRuleSpider.ets` | 三层规则索引 + 按 api 驱动抓取 |
| `api/GuardRuleStore.ets` | 外部规则文件的解析、校验、落盘、导出、装载 |
| `api/GuardRulesData.ets` | 内置规则（自动生成，改生成器 `scripts/gen_guard_rules.py`） |
| `api/GuardAutoRule.ets` | 运行时自动生成（下载 jar / 解 DEX / 探测站点 / 持久化） |
| `scripts/guard_tests/test_e2e.js` | 对真实站点跑端到端验证（首页/分类/详情/播放） |
