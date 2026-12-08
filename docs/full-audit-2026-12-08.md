# tvbox-harmony 全面审查报告（2026-12-08）

> **修复状态（2026-12-08 19:11 更新）**：P0 × 2 全修、P1 × 12 已修（P1-12/P1-14 核实为非缺陷/影响有限）、P2 × 4 已修（P2-2 核实为非缺陷、P2-5/P2-6 未做）。5 个 commit：24fc597 → 253c44a → 6c3a222 → 60a2193 → 1e57264。HAP `com.wyf.tvbox-0.1.0-20261208-191113.hap`。每次均 hvigor BUILD SUCCESSFUL。

审查范围：81 个 .ets / 25,649 行。三条链路：配置加载、规则接入、可用性检测。
方法：3 个并行 subagent + 主 agent 逐条回读 file:line 验证。所有发现均已回读确认。

## P0（立即修）

### P0-1 死站过滤形同虚设 — HTTP 错误永远不被识别为死站
- **文件**：`ParseDiagnostic.ets:31-35`（classifyError）+ `SourceViewModel.ets:29,33,66,125` 等（recordFail 调用）
- **问题**：所有 recordFail 都传 `status=0`；HttpUtil 抛的是 `'HTTP 404: url'` 文本，`classifyError` 的 `status>0` 分支永远进不去，文本里又无 timeout/json 关键词 → 一律归为 `unknown`。SettingsPage:1523 只把 `kind==='http'||'format'` 收进 definiteDeadKeys → 全源失败时一个死站都不隐藏。这正是之前反复修的「用户加源看到空源」功能，实际从未真正生效。
- **修复**：`classifyError` 增加文本匹配 `/^http \d{3}/` → `'http'`，`enotfound/econnrefused/name or service not known` → `'http'`。不改调用方（status 传参保持）。

### P0-2 批量检测无单源硬超时，卡死源拖垮整批
- **文件**：`SettingsPage.ets:1506`（`await SourceViewModel.getHomeContent(key)` 无 race）
- **问题**：HttpUtil 单次 20s×2 重试 + SourceViewModel 串行 homeVideoContent，单源最坏约 120s。12 并发 worker 被卡死源占满后 `Promise.all` 永不返回，`statusBusy` 永真，结果不落盘。
- **修复**：每源加 `Promise.race([getHomeContent(key), timeout(12s)])`（Guard 规则源可放宽到 20s），超时走 recordFail + clearSpider。

## P1（下轮修）

### P1-1 规则重复 key 遮蔽 — SixV 两条规则 byKey 冲突
- **文件**：`GuardRulesData.ets:14`（两个 `key='SixV'`）+ `GuardRuleSpider.ets:131-134`（findGuardRule 先按 key）
- **问题**：`byKey` 只有 17 项（18 条规则），`bean.key='SixV'` 时无论 api 是 `csp_SixVGuard` 还是 `csp_SixV` 都取到同一条（P2 的），P1 规则被遮蔽。
- **修复**：`findGuardRule` 命中 byKey 后校验 `rule.api === bean.api`，不符则退回 byApi。

### P1-2 用户规则按 api 覆盖失效（文档与实现不符）
- **文件**：`GuardRuleSpider.ets:82-99`（fillIndex 按 key 去重）+ `docs/guard-rule-file-format.md:31-32`
- **问题**：文档承诺按 api 覆盖，实现按 key 去重。用户用不同 key + 相同 api 导入覆盖规则时，byApi 更新但 byKey 旧规则仍在，先按 key 取到旧规则 → 覆盖无效。
- **修复**：fillIndex 改为按 api 归并，或统一走 P1-1 的 api 校验。

### P1-3 手动「重新生成规则」未传 filesDir → 规则重启即丢
- **文件**：`SettingsPage.ets:1392`（`regenerateAllGuardRules(sources, dir)` 只传2参）+ `GuardAutoRule.ets:582,618-620`
- **问题**：第3参 filesDir 默认 `''`，持久化分支被跳过，新生成的规则冷启动读回丢失。对比 `ApiConfig.ets:809` 正确传了 filesDir。
- **修复**：补第三参 `ctx.filesDir`。

### P1-4 Guard 模块级缓存跨配置未清
- **文件**：`GuardRuleSpider.ets:401-404`（clearGuardSpiders 全项目零调用）+ `ApiConfig.ets:648-655`（resetConfigData 只清 spiders）
- **问题**：`resolvedBase`/`homeCache` 按 api 缓存旧域名与首页，换配置后残留旧站点，规则解析指向错误域名。
- **修复**：resetConfigData 中调用 clearGuardSpiders()。

### P1-5 配置加载无互斥 + 共享 loadDepth 竞态
- **文件**：`ApiConfig.ets:80,181,218-226,482`
- **问题**：启动后台刷新与设置页 loadConfig 可并发，resetConfigData destroy 全部 spider 时正在探测/播放的引用被回收；loadDepth 被并发交叉增减，可能提前触发深度保护或死循环。
- **修复**：单例加串行 loadPromise + 代际号，后台刷新在用户加载期间跳过。

### P1-6 多配置聚合丢失每条配置自己的 spider
- **文件**：`ApiConfig.ets:362-369,431-442,512`
- **问题**：firstSet 只保留第一条配置的 spider，后续源被拍平后统一用 `resolveJar(s, this.spider)`，第二条起的 csp_ 源 jar 被置空 → ensureGuardRules 跳过、落 CMS Spider 必失败。
- **修复**：聚合阶段按配置把 spider 写进每个 site.jar 再拍平。

### P1-7 持久化读取失败被当成加载成功（fail-open）
- **文件**：`HomePage.ets:322-324` + `ApiConfig.ets:468-477`
- **问题**：restoreConfig 读缓存失败/JSON 损坏只返回 false，HomePage 无条件 `configLoaded=true` 且无提示；parseConfigJson 先 resetConfigData 再 JSON.parse，损坏缓存先清空内存。
- **修复**：`configLoaded = restored`，失败时提示重新导入。

### P1-8 可用判定口径不一致
- **文件**：`SourceViewModel.ets:32-36` vs `SettingsPage.ets:1508`
- **问题**：诊断按 `content.trim().length>0` 记 recordOk，检测按 `videoList.length>0` 算可用；`{"class":[],"list":[]}` 诊断"成功"但检测失败。
- **修复**：检测专用路径统一按 videoList 记 empty。

### P1-9 失败原因未在检测 UI 展示
- **文件**：`SettingsPage.ets:1528,1261-1264`
- **问题**：`refreshOneStatus(key, hasOk)` 传 forceOk 后 kind/message 写死「空源/未解析出视频」，超时/403/格式错误全丢失。
- **修复**：保留 last.kind/last.message。

### P1-10 换配置无任务取消，旧扫描写回覆盖
- **文件**：`SettingsPage.ets:1487-1552` + `HomePage.ets:334`
- **问题**：scanKeys 无 generation token；HomePage 后台 loadConfigs fire-and-forget 触发 resetConfigData 销毁 worker 正在用的 spider；旧扫描结束仍 setEmptySourceKeys/setHomeSource 覆盖新配置。
- **修复**：scanGeneration 每源校验，重载时取消旧任务。

### P1-11 重复重试放大到分钟级
- **文件**：`SettingsPage.ets:788-799,834-847` + `HttpUtil.ets:8-9`
- **问题**：tryLoadOnce 重试3次 × httpGet 内部3次×20s，单 URL 最坏约190s；saveHistory 无上限，历史队列串行可拖十几分钟。
- **修复**：合并重试层（总≤3），历史队列设上限并支持取消。

### P1-12 ensureGuardRules 漏掉无 jar 的 csp_ 规则源
- **文件**：`ApiConfig.ets:792-797`
- **问题**：`jar.length===0` 在 hasGuardRule 之前 continue。无 jar 的 csp_ 源即使有内置规则也不进补规则流程；无规则时 isCspSource 也要求 jar>0 → 落 generic Spider 把 csp_xxx 当 URL 请求必失败。
- **修复**：过滤改为 `!isXbpqApi && !hasGuardRule`。

### P1-13 spider 按 key 缓存无失效
- **文件**：`ApiConfig.ets:986-1019`
- **问题**：规则注册前已 getSpider 的 csp_ 源缓存的是 CspSpider/普通 Spider，注册规则后不升级为 GuardRuleSpider。
- **修复**：规则注册后清相关 spider 缓存。

### P1-14 GuardAutoRule 一律拼 Guard 后缀
- **文件**：`GuardAutoRule.ets:462,581-592`
- **问题**：自动生成 api 一律 `csp_<name>Guard`，P2 的非 Guard api（csp_4KZhinan 等）无法命中规则。
- **修复**：按源 api 原名生成。

## P2（建议）

- P2-1 `ApiConfig.ets:238-239,454-455` 忽略 PreferencesUtil.put 返回值，写失败仍提示成功。
- P2-2 `ApiConfig.ets:194-199,268-274` configUrl 与 urls 重定向链未接 SSRF 守卫、无响应体积上限。
- P2-3 `SettingsPage.ets:1266-1273` 每源 slice 整个 statusItems 触发 ForEach 重排；分母用 statusItems.length 在 onlyFail 时偏小。
- P2-4 `SettingsPage.ets:888-891` 延迟扫描 setTimeout 无句柄清理，连续加载排多个扫描。
- P2-5 `GuardRuleSpider.ets:240-244,324-357` play 字段仅 css 分支消费，json 模式不解析播放。
- P2-6 `scripts/verify_guard_rules.py:107` verify_css 只在 Python 构建期，App 运行时/外部规则导入无验证闸门。
- P2-7 `docs/guard-rule-file-format.md:224` 仍写「内置 11 条」，与 18 条不符。

## 已确认接通（非缺陷）

- 18 条规则 api 全部进入 GuardRulesData.ets，无缺失
- 外部规则文件导入链路：SettingsPage:1310-1345 → GuardRuleStore:373-398 → loadUserRules:363 → registerUserRules:72 → buildRuleIndex:108
- 三层叠加顺序：内置→运行时→用户，正确
- getSpider 分流顺序：GuardRule 在 CspSpider 之前，P2 非 Guard api 可被接管
- clearSpider/resetConfigData 都清了 spiders + jsSpiders
- 批量检测并发12 + videoList.length 判定 + clearSpider 释放，正确
- decideHiddenKeys「全失败保超时源」框架正确（但被 P0-1 架空）
- 项目无 EventSource/SSE，检测链路无定时器重复注册
