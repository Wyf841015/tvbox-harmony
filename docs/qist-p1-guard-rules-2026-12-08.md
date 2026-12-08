# P1 Guard 规则批量生成报告（2026-12-08）

## 目标
为 qist/tvbox 配置里缺规则的 `csp_*Guard` 源生成可联网验证的抓取规则。

## 关键发现：qist 与 newwex 是两个不同的加密 payload

- 之前 11 条规则来自 newwex 的 `wexshinidie.guard` payload（已反编译 1206 类）
- qist 用 `fan.txt` 里的 `ftyshinidie.guard`（另一个 payload），两者类名交集仅 2 个（Bili/Push）

## 高保真取 payload（技能文档 §3b 路线，不自己实现解密）

qist 薄壳 DEX 与 newwex **同构**（`DexNative`/`Init`/`Init$Loader` 类名一致，
`Init$Loader` 混淆字段名 `oOoOoOoOoOoOoO0o` 完全相同），现有 guardloader 宿主直接复用：

1. 复制宿主 → qist 版（改 ROOT 为 `guardwork_qist`、dump 目录为 `guarddump_qist`，避免覆盖 newwex 产物）
2. Android 真机（192.168.1.24）推 `fan.txt`（伪装 JAR）+ `ftyguard_v8.so`（改名 `libDexNative.so`）+ 宿主 dex
3. `app_process` 跑 `DexNative.getLoader()`，dump 出解密产物 `config.jar`（1,255,597B，PK 魔数正确）
4. 解包得 `classes.dex`（2.6MB / 1243 类），d2j-dex2jar + CFR 反编译得 805 个 Java 文件

真机临时文件已在收尾时清理。

## 覆盖率分析（必须如实报）

| 阶段 | 数量 |
|---|---|
| qist 缺规则的 Guard api | 58 |
| payload 里有对应源码类 | 39 |
| 逐类字符串有站点 URL | 10 |
| 站点活着且能反推选择器 | 4 |
| **过验证闸门（真能抓到视频条目）** | **2** |

**天花板原因**：qist payload 是控制流平坦化 + 字符串混淆（AiDj 单文件 17000+ 行），
站点域名绝大多数在 `ext` 运行时读取（私有服务/EMBY/网盘），不在 payload 字符串池。
全 DEX 字符串池只有 41 个站点根、34 个 CSS 选择器候选（newwex 是 125 站点）。
按技能文档 §3d，这类源静态规则路线本质无解，不是调参问题。

## 最终结果：12 → 14 条规则

新增 2 条（均过 `verify_css` 验证闸门）：

| api | site | item | 验证结果 |
|---|---|---|---|
| `csp_HanquanGuard` | https://www.jennyhow.com | `.ovhidden` | 64 条目：链接64/图60/像片名64/详情62 |
| `csp_SixVGuard` | https://www.xb6v.com | `.post` | 18 条目：链接18/图18/像片名18/详情18 |

验证闸门拦住的假阳性：
- Dm84（dmbus.cc）：56 条目但缺封面图
- FirstAid（m.youlai.cn）：医疗站，标题不像片名

## 交付验证

- `GuardRulesData.ets` 14 条规则，新 api 各出现 1 次
- `hvigor BUILD SUCCESSFUL`
- HAP `com.wyf.tvbox-0.1.0-20261208-182410.hap` sha256 `90e2866...`
- 解包 `ets/modules.abc` grep `csp_HanquanGuard`/`csp_SixVGuard` 各命中 1 次（规则真进包）

## 未做（诚实标注）

- 56 个 Guard 中 49 个静态无解（域名在 ext/私有服务/混淆）
- 7 个有 URL 的候选里 5 个验证失败（死链/SPA/非视频站）
- P2（618 个 csp_ 非 Guard）未做
- 未真机验证 HAP 实际显示效果（无鸿蒙真机连接）
