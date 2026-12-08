# qist/tvbox 源 × tvbox-harmony 解析能力审计（2026-12-08）

## 数据来源

- 上游仓库：`https://github.com/qist/tvbox`（浅克隆到 scratch）
- 扫描范围：仓库内全部 257 个 JSON，其中 16 个含 `sites` 数组，**共 1470 个源**
- 审计口径：**代码层实际可分发**，非仅看 api 表面形态。三道真实约束：
  1. `csp_*Guard` — jar 实测全部只有 `.dex` 无 `.js`，`CspSpider` 解不出 JS；必须有内置 GuardRulesData 规则才能走 `GuardRuleSpider`
  2. JS/drpy 相对路径 — `JsSpider.ensureLoaded()` / `ensureDrpyLoaded()` 用 `httpGet(api)`，`./js/xxx.js` 不是合法 URL，必然失败
  3. Python 脚本 — 鸿蒙侧无 Python 运行环境

## 总览

| 分类 | 数量 | 占比 | 判定 |
|---|---:|---:|---|
| ✅ OK-CMS | 143 | 9.7% | 通用 CMS，Spider 直接分发 |
| ✅ OK-Drpy | 408 | 27.8% | api + ext 均为绝对 URL（`fixContentPath` 已修复相对路径） |
| ✅ OK-Js | 50 | 3.4% | 远程 JS spider |
| ✅ OK-XBPQ | 30 | 2.0% | 明文 ext 规则 |
| ❌ BLOCK-CspNoJs | 618 | 42.0% | csp_ 非 Guard，jar 只有 dex |
| ❌ BLOCK-GuardNoRule | 179 | 12.2% | csp_*Guard 无内置规则 |
| ❌ BLOCK-Python | 42 | 2.9% | Python spider |
| **合计可解析** | **631** | **43.0%** | |
| **合计阻塞** | **839** | **57.0%** | |

> **重要修正**：初版报告按仓库原始 JSON 审计，得出 13% 可解析；实际运行时 `loadConfig()`
> 会调用 `fixContentPath(resolvedUrl, jsonStr)`（DefaultConfig.ets:96），把 `"./xxx"`
> 替换成基于配置 URL 的绝对地址。模拟这一步后，439 个相对路径 JS/drpy 中 458 个
> 已自动修复——**之前列为 P0 的「相对路径解析」其实项目已支持**，无需改动。

> 43% 只是「代码层能分发」，不等于「站点还活着」。

## 各配置文件可解析率

| 配置 | 可解析/总数 | 比率 |
|---|---:|---:|
| 99188.json | 33/64 | 51% |
| 9918.json | 30/61 | 49% |
| tools/dianshi.json | 16/55 | 29% |
| 0825.json | 22/135 | 16% |
| 0821.json | 12/86 | 13% |
| 367.json | 13/106 | 12% |
| dianshi.json | 18/162 | 11% |
| jsm.json | 18/161 | 11% |
| 0826.json | 6/54 | 11% |
| xiaosa/api.json | 2/113 | 1% |
| js.json | 227/298 | 76% |（71 个 csp_ 阻塞）|

`js.json` 298 个源全部是相对路径 JS，当前 0% 可解析——但**源码就在仓库的 `js/` 目录里（274 个 .js 文件）**，这是最大的一块可回收能力。

## 任务规划（按 ROI 排序）

### ~~P0 — 相对路径资源解析~~（已取消：项目已支持）

**取消原因**：`loadConfig()` 已调用 `fixContentPath()`，相对路径 JS/drpy 在配置加载时
已被替换为绝对 URL。实测 `js.json` 从原始 0% → 加载后 76%。无需改动代码。

### P0 — 本地导入配置的相对路径兜底（真实缺口）

**根因**：`JsSpider.ensureLoaded()` 与 `ensureDrpyLoaded()` 对 `./js/xxx.js`、`./lib/drpy2.min.js` 直接调 `httpGet()`，相对路径不是 URL。

**方案**：在 ApiConfig 配置导入层做「相对路径 → 配置基准 URL 解析」：
- 配置若来自 `https://host/path/config.json`，则 `./js/foo.js` → `https://host/path/js/foo.js`
- drpy 引擎 `./lib/drpy2.min.js` → 优先命中项目已内置的 rawfile `js/lib/drpy2.min.js`（`bundledEngineName()` 已有此能力，但要让相对路径也走这条路）
- 站点脚本 `./js/foo.js` → 拼成绝对 URL 后 `httpGet`
- 若配置是本地导入（无基准 URL），相对路径按「配置来源目录」在 rawfile 中查找；qist 仓库的 274 个 js 需要作为 rawfile 资产打包或提供导入通道

**验收**：`js.json` 从 0% → ≥80%；`99188.json` 从 51% → ≥90%。

### P1 — Guard 规则批量生成（解锁 179 个源，12.2%）

**根因**：179 个 `csp_*Guard` 无内置规则，jar 里只有 dex。

**方案**：复用已验证的 `scripts/extract_guard_rules.py` + `probe_from_sites.py` 流水线：
- 从 `catvod/spider/*.java` 反编译源码提取域名/CSS/正则
- 联网验证真实站点可达后生成规则
- 注意之前教训：24 个死站、7 个 SPA、5 个反爬无法覆盖，实际可救回约 40–60 个

**验收**：Guard 规则从 11 条 → ≥30 条，BLOCK-GuardNoRule 降至 ≤120。

### P2 — csp_ 非 Guard 源（618 个，42%）

**根因**：csp_ 非 Guard 的 jar 里全是没有 JS 的 dex（真正的 Java 字节码 spider）。

**方案**：
- 短期：按 `csp_类名` 映射到 payload 类，复用 XBPQ 明文规则引擎（若 ext 里有规则）
- 长期：dexvm（B 路线）已终止，不重启；只能靠规则化提取
- 需要逐个分析 payload 类，工作量大且站点存活率不明

**验收**：至少完成分类盘点，标出「有 ext 规则可直接用」与「必须 Java 字节码」两堆。

### P3 — 可用性验证（避免「代码支持但站点已死」）

对 OK 的 192 个源做联网探测（复用 `scripts/verify_guard_rules.py` 的探测逻辑）：
- HTTP 200 + JSON/XML 含 `list`/`vod_name` → 真可用
- 超时/404/403 → 标记死站，不计入有效覆盖

### P4 — Python 源（42 个，2.9%）

鸿蒙侧无 Python 环境。除非做 Python→JS 转译（不现实），否则保持不支持，在 UI 里明确提示用户。

---

## 审计脚本

- `scripts/audit_qist_final.py` — 生产口径分类（本报告数据源）
- `scripts/audit_qist_sources.py` — 中间版本（仅 api 形态分类，过于乐观，已废弃）
- `scripts/scan_qist_sources.py` — 初版（把有 jar 的 csp_ 全算可解析，已废弃）
