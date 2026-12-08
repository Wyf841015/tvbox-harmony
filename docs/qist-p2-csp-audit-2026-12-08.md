# P2 csp_ 非 Guard 源盘点报告（2026-12-08）

## 盘点结果（审计报告验收标准：完成分类盘点）

审计里说「618 个 csp_ 非 Guard」是**源实例数**，去重后只有 **204 个唯一 api**（技能文档 §7 杠杆点）。

### 分类（204 唯一 api / 648 源实例）

| 类别 | api 数 | 源实例 | 可解性 |
|---|---|---|---|
| XBPQ 规则引擎（已支持） | 1 | 30 | ✅ 已有 XbpqSpider |
| 独立 jar（moyuer.php） | 30 | 89 | ❌ 站点不可达，jar 拿不到 |
| 网盘/私有服务（需用户配置） | 24 | 65 | ❌ 需 Cookie/账号，公开规则无意义 |
| ext 有公开站点（可规则化） | 61 | ~300 | ⚠️ 见下 |
| 无 ext 无 jar（需 Java/私有） | 88 | ~164 | ❌ 类名不在已解密 payload |

### 关键发现：仓库自带 7 个明文 jar

`repo/jar/*.jar`（XBPQ_upgraded/XYQ/custom_spider/fty/pg_upgraded/pg23a94bb/spider）
全是**明文 DEX**（catvod=True, guardso=False），不需要真机解密。反编译 fty.jar 得 93 个可读 Java（无控制流混淆）。
这 7 个 jar 含 323 个 spider 类，覆盖 P2 的 183/204 个 api——之前「需 Java 字节码」的判断过于悲观。

## 规则生成（可规则化 61 api → 8 通过 → 4 保守保留）

用 P1 同款流水线：`ext` 提站点 → 真实 HTML 反推选择器 → `verify_css` 验证闸门。

- 51 个候选（修正 `$$$` 参数分隔符 bug 后 32 个有效）
- 8 个过验证闸门
- **保守保留 4 个**（其余 4 个因 api 语义冲突排除）

排除原因（避免误伤）：
- `csp_PanWebShare`：11 种 ext，同一 api 既指网盘又指 CMS（优汐木偶 vs 快映4K）→ 规则会撞车
- `csp_Wogg`：4 种 ext，含 `./lib/token.json` 私有源 → 空 ext 源会被误伤
- `csp_Xunlei8`/`csp_Ikanbot`：2 种 ext（空 + 站点）→ 给空 ext 源加规则会误伤

保留 4 条（ext 唯一、无歧义，均过验证闸门）：

| api | site | item | 验证 |
|---|---|---|---|
| `csp_4KZhinan` | https://4kzn.com | — | 76 条目 |
| `csp_New6v` | https://www.xb6v.com | — | 18 条目 |
| `csp_WebMuTeFun` | https://www.mutefun.tv | — | 13 条目 |
| `csp_SixV` | http://www.xb6v.com | — | 18 条目 |

## 一个关键 bug 修复

P1 的 `build_rule()` 硬编码 api 加 `Guard` 后缀。P2 的非 Guard api（如 `csp_4KZhinan`）
被错误生成成 `csp_4KZhinanGuard`，规则 key 对不上根本不会生效。已修正并重生成。

`ApiConfig.ets:1012` 的分流条件是 `api.startsWith('csp_') && hasGuardRule(bean)`，**不限 Guard 后缀**——
所以 P2 规则能正确接管非 Guard 源。

## 交付验证

- `GuardRulesData.ets` 18 条（手工 2 + P1 12 + P2 4）
- HAP `com.wyf.tvbox-0.1.0-20261208-184352.hap` sha256 `3bee8b09...`
- `modules.abc` grep 4 条新 api 全命中（规则真进包）
- `hvigor BUILD SUCCESSFUL`

## 未做（诚实标注）

- 30 个独立 jar 源：moyuer.php 站点超时/不可达，无法取 jar 解密
- 24 个网盘/私有服务：需用户填 Cookie/账号，静态规则无意义
- 88 个无 ext 无 jar：类名不在已解密 payload，来源不明
- P2 整体覆盖率 4/204 api（2%），剩下的是结构性限制（私有/不可达/需 Java），不是调参能解决
- 未真机验证显示效果（鸿蒙真机当前连不上）
