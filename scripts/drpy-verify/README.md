# drpy 引擎接入验证（方案 D）

TVBox 生态的 JS 源分两类，本项目要支持第二类：

| 类型 | 脚本特征 | 走哪个引擎 |
|------|---------|-----------|
| 标准 spider | `var spider = {...}` | `QuickJsEngine`（已有） |
| drpy 规则 | `var rule = {...}` | `DrpyEngine`（本模块） |

## 配置里的形态

实测 gao 仓库 `js.json`，drpy 站点是这样：

```json
{
  "key": "drpy_js_豆瓣",
  "type": 3,
  "api": "./lib/drpy2.min.js",   // ← 引擎脚本，不是站点脚本！
  "ext": "./js/drpy.js"          // ← 站点规则脚本
}
```

`fixContentPath` 会把 `./` 展开成基于配置 URL 的绝对地址。
**`api` 指向引擎而不是站点脚本**，这是 drpy 源与标准 spider 的最大区别。

## 跑验证

```bash
node verify.js <drpy2.min.js 路径> <站点脚本路径>

# 例：豆瓣源
curl -sL -o /tmp/drpy2.min.js \
  https://gh-proxy.com/https://raw.githubusercontent.com/gaotianliuyun/gao/master/lib/drpy2.min.js
curl -sL -o /tmp/site-douban.js \
  https://gh-proxy.com/https://raw.githubusercontent.com/gaotianliuyun/gao/master/js/drpy.js
node verify.js /tmp/drpy2.min.js /tmp/site-douban.js
```

实测输出（2026-12-06）：

```
引擎加载: function
INIT title=drpy host=https://frodo.douban.com
HOME 2ms | class=8
  分类: [{"type_id":"interests","type_name":"我的豆瓣"},{"type_id":"hot_gaia","type_name":"热门电影"}, ...]
CAT tid=hot_gaia 571ms | list=30 page=1/999
  首条: {"vod_name":"可能的爱","vod_pic":"https://img3.doubanio.com/view/photo/...","vod_remarks":"8.6 ..."}
```

真实请求（`DRPY_DEBUG=1` 可见）：

```
[REQ] http://api.douban.com/api/v2/movie/hot_gaia?area=全部&sort=recommend&start=0&count=30&apikey=...
[RES] 62590B {"start": 0, "count": 30, "total": 330, "items": [...]}
```

## 四个必须踩对的坑

### 1. `req(url, obj)` 是宿主必须提供的 HTTP 原语

drpy2.min.js 内部**自己定义** `function request()`，它会覆盖你注入的同名变量。
引擎的 `request()` 最终调用 `req(url, obj)` —— 而这个 `req` 引擎里只有调用、没有定义：

```js
let res = req(url, obj);        // ← 引擎里 req 出现 1 次，是调用点
let html = res.content || "";
```

**少提供 `req`，所有 HTTP 都拿不到数据**，表现为 `category` 返回 drpy 的
"无数据,防无限请求" 占位记录（很容易误判成规则写错）。必须提供：

```js
var req = function(url, obj) {
  var body = __napiHttp(String(url), JSON.stringify(obj || {}));
  return { content: body, headers: {}, code: 200 };
};
```

### 2. 引擎必须包 IIFE，但站点脚本的加载必须用 `eval`

两个约束互相牵扯：

- 引擎顶层有大量 `var`，直接放全局会撞 shim → QuickJS 报
  `invalid redefinition of global identifier`
- `init()` 里加载站点脚本用的是 `eval("(function(){" + js + "})()")`，
  脚本的 `rule = {...}` 要**写回 init 的闭包变量** `rule`（init 开头先 `rule={}`）

所以：**shim + 引擎同处一个 IIFE**（避免污染全局），**保留原版 `eval`**（保住闭包）。

改成 `new Function(js)()` 会让 `rule = {...}` 落到全局，`init` 读不到 →
`title`/`host` 全空。这个坑试过一次，`init` 静默失败。

### 3. ESM → 全局脚本的三个改写

drpy2.min.js 是 ESM，QuickJS 里没有模块解析器，需要预处理：

1. 删掉所有 `import`（`import cheerio from "assets://js/lib/cheerio.min.js"` 等）
2. `export default {...}` → `var drpy = {...}`
3. `const defaultParser={pdfh:pdfh,pdfa:pdfa,pd:pd};` 移到文件末尾 ——
   它在 `pdfh` 定义之前引用，留在原位会 TDZ 报 `pdfh is not defined`

### 4. `cheerio.jp` 是 JSON 路径选择器，不是 HTML 选择器

名字有误导。drpy 里：

- HTML 解析 → `defaultParser.{pdfh, pdfa, pd}`（接原生 `parseDomSingle/Array`）
- JSON 解析 → `cheerio.jp("$.data.list", jsonObj)`（`$.a.b` / `$.a[0]` / `$.a[*]` / `$.a..b`）

写 `cheerio.jp` 时不要往 DOM 选择器方向做。

## shim 依赖清单

引擎需要的宿主全局：

| 名称 | 作用 | 本项目实现 |
|------|------|-----------|
| `req(url,obj)` | **HTTP 原语**（必需） | `__napiHttp` → C++ socket + mbedtls |
| `pdfh/pdfa/pd/pdfla` | HTML 规则解析 | `__napiBridge` → `parseDomSingle/Array` |
| `cheerio.jp` | JSON 路径选择 | `JP_SOURCE`（纯 JS） |
| `cheerio.jinja2` | URL 模板渲染 | 正则替换 `{var}` |
| `local.set/get/delete` | cookie 等本地存储 | `__napiBridge('localSet'...)` |
| `joinUrl` | URL 拼接 | `__napiBridge('joinUrl')` |
| `CryptoJS` | MD5/Base64/AES | `__napiBridge('md5'/'base64Decode')` |
| `模板` / `gbkTool` | 模板库 / GBK 解码 | 空壳（用到再补） |
| `NODERSA` / `OcrApi` | RSA / OCR demo 代码引用 | 空壳（引擎顶层 demo 会碰） |

## 已知未覆盖

- `req` 返回的 `headers` 是空对象，需要读响应头（cookie 回写）的站点会缺数据。
  要补需要 C++ 侧 `__napiHttp` 支持返回 headers。
- 部分站点脚本（如 `cilixiong.js`）在 QuickJS 上报
  `SyntaxError: redeclaration of 'd'` —— 站点脚本自身在同一作用域重复声明，
  后续需要按站点做预处理。
