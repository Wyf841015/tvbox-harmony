# tvbox-harmony 审查报告：bug 与稳定性（2027-01-02）

- 审查基线：`792ab9d`（已 `git pull --ff-only origin main`，最新提交 `792ab9d v0.16.0`）
- 对比范围：`41ce631..792ab9d` 近 30 个提交，兼看当前关键链路
- 方式：只读代码审查（`git diff` + 分模块静态核对）；未改业务代码，未做真机验证
- 说明：以下行号均已按当前 HEAD 核对；标「待验证」的项依赖真机/旧备份样本

## 结论

本轮未发现必现编译错误或确定性数据损坏，但存在 5 个高优先级问题（备份数据丢失、
JVM dex2jar 超时竞态、JIT 降级失效、运行态切换未停止旧运行时、猫源 A→B 切换不生效），
以及若干会造成卡死/资源泄漏/播放失败的稳定性问题。建议优先处理 P0，再处理 P1。

---

## P0

### P0-1 备份导入会把 `history` / `collect` 无条件替换为空，可能清空现有历史与收藏

- 位置：`entry/src/main/ets/utils/BackupService.ets:471-472, 567-570`
- 问题：`history/collect` 缺失或旧版被混淆改名时，`Array.isArray(...) ? ... : []` 得到空数组，
  随后无条件执行 `HistoryRepository.replaceAll(history)` / `CollectRepository.replaceAll(collect)`。
- 触发：旧 Release（旧混淆规则未保留 `history`/`collect`）导出的备份、字段缺失/改名的备份；
  导入流程正常返回成功，但历史/收藏被清空。
- 建议：仅在对应字段是数组时才调用 `replaceAll`；缺失时保留现有库，并在恢复结果中提示「备份未包含历史/收藏」。

### P0-2 dex2jar 超时后提前释放信号量并删除临时文件，native 可能仍在写

- 位置：`entry/src/main/ets/api/JvmSpider.ets:97-148, 442-449, 550-557`
- 问题：
  - `convertWithWatchdog` 在 180s 超时后 `Promise.race` 返回失败，`finally` 立刻
    `convertSemaphore.release()`，但 `nativeConv` 仍在后台执行；
  - 调用方 `convertJar` / `convertGuardJar` 收到失败后立即 `fileIo.unlinkSync(tmpJar)`，
    与 native 写文件竞争；
  - 运行时 `jarTasks` 删除 key，下一次不同/相同 jar 可马上进入新的 dex2jar，违背「全局串行」，
    同时写临时文件，峰值内存可能再次打满 384MB 堆；半成品/损坏 jar 有被误判为已转换的风险。
- 触发：大 jar / 慢设备 dex2jar 超过 180s，或超时后立刻重试/并发扫描其他源。
- 建议：超时只标记 `timedOut`，在 native promise settle 前不释放 semaphore、不删除 tmp；
  清理和释放由 settle 回调统一完成；调用方超时路径不要同步删 tmp，也不要把失败 key 立即放回。

### P0-3 JIT 降级后会被「一次性迁移」改回 JIT，自动降级失效/重复崩溃

- 位置：`entry/src/main/ets/api/JvmBoot.ets:538-575, 581-596`
- 问题：
  - `jitTrial === '1'`、`jitPending === '1'` 降级为 `interp` 时，没有写 `jvm_jit_retry_v2 = '1'`；
  - 同一函数随后执行 `if (recorded === 'interp' && retryFlag !== '1')`，
    立刻把 `recorded` 改回 `jit` 并 `saveMode('jit')`；
  - JIT 启动失败走 `recorded === 'jit'` 降级到 `interp` 时同样未写 retry 标记，
    下次启动同样会被迁移逻辑改回 JIT。
- 触发：用户选 JIT 后 30 秒内崩溃，或 JIT 启动失败。表现是降级提示出现但本次/下次仍继续启动 JIT，
  可能反复崩溃（若崩溃发生在启动成功后且没有留下 `jvm_jit_pending`，可能出现循环）。
- 建议：所有降级分支统一写 `jvm_jit_retry_v2 = '1'`；把一次性迁移逻辑移到降级判断之前，
  或增加「本次已降级，禁止迁移回 JIT」的局部标志。

### P0-4 `stopJvmForNode` / `stopCatVodNodeRuntime` 全库无调用点，Node 与 JVM 实际不互斥

- 位置：`entry/src/main/ets/api/ApiConfig.ets:669-684`；`entry/src/main/ets/api/CatVodNodeRuntime.ets:361-363`；`entry/src/main/ets/api/JvmBoot.ets:445-494`
- 证据：全库 grep `stopJvmForNode` 只有定义/注释，`stopCatVodNodeRuntime` 也只有定义；
  `prepareRuntimeForConfig` 对猫源仅设置 `forcedCatVodMd5` 后直接 return，不调用任何 stop。
  这与 `README.md:133`「自动停 JVM 切 Node，反向自动启 JVM」不符。
- 影响：切到猫源后 JVM（JRE + JVM 堆）仍驻留；再切回 TVBox 时 Node（libnode）也会继续驻留。
  同进程同时持有两套运行时，内存压力/被系统回收/信号处理冲突风险显著增加。
- 建议：在 `prepareRuntimeForConfig` / 切换入口真正调用对应 stop；若暂时不能停 JVM，
  至少在 README 和运行环境标签中明确并给出内存回收策略。

### P0-5 猫源线路 A→B 切换复用旧 Node 配置，A 的站点继续生效

- 位置：`entry/src/main/ets/api/CatVodNodeRuntime.ets:65-74, 224-247`；`entry/src/main/ets/api/ApiConfig.ets:675-682`
- 问题：`ensure(md5Url)` 只要 `started` 为真就直接返回 base，不比对 `md5Url`；
  `loadConfigJson(md5Url)` 优先返回 `configCache`；`ensureBundleFresh` 只在 `!catvodNode.isNodeStarted()` 时执行。
- 触发：同进程从猫源订阅 A 切到 B：不会重新下载/校验 B，也不会重启 Node，页面仍显示 A 的配置/站点；
  只能杀进程重来。
- 建议：记录当前生效的 `md5Url`；发现不同则清 `configCache`、停止 Node 或用新 bundle 重启；
  `prepareRuntimeForConfig` 在地址变化时显式调用切换/重启流程。

---

## P1

### P1-1 `jreStopAsync` 实际同步执行 `DestroyJavaVM`，主线程会卡死且 JS 超时无效

- 位置：`entry/src/main/cpp/jvm_napi.cpp:2267-2323`（`2307-2308`）；`entry/src/main/ets/api/JvmBoot.ets:458-470`
- 问题：函数名/注释称异步、线程池执行，但实现直接在 NAPI 调用线程（JVM 创建线程/主 UI 线程）
  执行 `DetachCurrentThread()` + `DestroyJavaVM()`，Promise 返回时销毁已经完成。
  `stopJvmForNode` 的 `setTimeout(15000)` 在 JS 事件循环被阻塞时无法触发；若 `DestroyJavaVM` 等待
  non-daemon 线程或卡住，界面直接冻结。另 JNI 销毁失败时 `g_jvmGate` 保持 close 且状态 LOCKED，
  `started` 仍为 true，后续所有调用只能失败。
- 建议：把销毁放到专用线程/worker，经 `napi_threadsafe_function` 回传结果；保留创建线程约束时至少
  拆出 detached 线程并让 Promise 真正异步；失败时明确复位/上报状态。

### P1-2 LocalProxyServer 的 `/pan` 与失败分片路径未关闭 TCP 连接

- 位置：`entry/src/main/ets/util/LocalProxyServer.ets:461-469, 558, 562-608, 707-710, 747-753`
- 问题：`handleRequest` 的 `conn.close()` 在 `try` 块之后（558），但 `/pan` 分支 `return`（469）
  直接跳过；`handlePan` 成功/异常路径也不关闭 conn（只有 404 分支关闭）。`forwardSegment`
  非 2xx（707-710）和异常（747-749）路径同样未关闭，而 `handleRequest` 的 488-489 直接 return。
- 触发：播放网盘直链产生大量 Range 请求、分片超时/404/异常后；连接对象持续积累，
  可能导致 socket/fd 泄漏、后续请求失败。
- 建议：把 `conn.close()` 放在 `handleRequest` 的 `finally`（或每个子函数 finally），
  保证所有 return/throw 路径都释放连接。

### P1-3 播放页在令牌换链成功后仍用旧 flag 做网盘登录门禁，误拦截已可播放资源

- 位置：`entry/src/main/ets/pages/PlayerPage.ets:1736-1750, 1808-1836`；`entry/src/main/ets/pages/DetailPage.ets:1692`
- 问题：详情页改为 `directUrl=''` 后，播放页先执行 `resolvePlaybackUrl` 换真实直链，
  但随后仍用原始 `flag` 调用 `detectPan(this.flag, this.playUrl)`。
  旧链路 `directUrl` 分支会提前 return 绕过门禁；当前只有 `pan139 + mcloud.139.com` 特判。
- 触发：flag 带「夸克/UC/百度/阿里/115/移动云盘」等字样、令牌已通过游客接口换链成功，
  但本机未配置对应 Cookie → 弹出「需要登录网盘」并中止播放。
- 建议：门禁基于「解析前原始 URL/分享页」或 `resolvePlaybackUrl` 的 `converted` 结果判断；
  已转换成非网盘 CDN 直链时跳过 Cookie 门禁，139 特判按「实际是否需要凭证」泛化。

### P1-4 HLS 播放列表 URL 不含 `.m3u8` 时仍转发 Range，可能返回被截断的播放列表

- 位置：`entry/src/main/ets/util/LocalProxyServer.ets:676-679, 721-733`
- 问题：仅按 `targetUrl` 是否包含 `.m3u8` 决定是否跳过 Range；内容类型/`#EXTM3U` 判定在拿到响应后才做。
  若 URL 为 `/play?token=...` 形式且播放器带 Range，上游返回 206 片段后，代码按完整 m3u8 改写并强制
  `status=200, cr=''`，留下不完整播放列表。
- 触发：隐藏扩展名/带鉴权 query 的 HLS 地址 + 播放器第一轮带 Range 请求。
- 建议：检测到 `isM3u8Body && r.responseCode===206` 时丢弃并重发一次不带 Range 的完整 GET；
  或对可能为播放列表的请求默认不带 Range。

### P1-5 LocalProxyServer 对 `url=` 参数二次 URL 解码，破坏百分号编码/签名地址

- 位置：`entry/src/main/ets/util/LocalProxyServer.ets:206-210, 447, 528`
- 问题：query 解析（447）已对参数值执行一次 `decodeURIComponent`，随后 `decodeUpstreamUrl`
  见到值中含 `%` 再次 `decodeURIComponent`。`%2F`、`%2B`、中文/签名参数会被二次展开，
  变成不同路径或不同签名，导致 CDN 403 或取错文件。
- 触发：JVM 返回 m3u8，带 URL 编码的 query/路径经本地代理；或任意 `/proxy?url=` 的二进制/编码地址。
- 建议：`decodeUpstreamUrl` 先判断已以 `http://`/`https://` 开头则直接返回；只在确认是未解码的
  URL/base64 原始值时解码一次。

### P1-6 m3u8 协议相对 URI（`//host/path`）解析成当前 origin 的重复路径

- 位置：`entry/src/main/ets/util/LocalProxyServer.ets:226-236, 267-273`
- 问题：`rewriteM3u8Ref` 只把带 `scheme:` 的地址视作绝对；`//cdn2/x.ts` 进入
  `resolveM3u8Uri` 后命中 `startsWith('/')`，变成 `origin + '//cdn2/x.ts'`，主机/路径全错。
- 触发：HLS 播放列表使用协议相对分片/变体/密钥 URI（规范允许且常见）。
- 建议：`t.startsWith('//')` 时用 baseUrl 的 `https:`/`http:` 协议补齐（`https:` + t）；
  同时按 RFC3986 处理 `../`、query-only 引用。

### P1-7 移动云盘 139 手动保存 Cookie 后旧 `extra.skey/authToken/account` 继续覆盖新 Cookie

- 位置：`entry/src/main/ets/api/pan/Pan139Client.ets:174-186`；`entry/src/main/ets/pages/PanConfigPage.ets:292-297`
- 问题：`parseAuth` 优先读 `cred.extra` 中的鉴权字段，仅空值才回落 Cookie；
  设置页保存只更新 `cookie/token/ua`，不清空/重建 `extra`。
- 触发：先用登录页抓取过 139 凭证（写入了 extra），之后在设置页手动粘贴新账号 Cookie →
  请求仍用旧 `skey/auth_token/account`，接口鉴权失败或命中旧账号。
- 建议：手动保存时根据新 Cookie 重建/清空 `extra`；或 `parseAuth` 优先用 Cookie 可解析出的字段。

### P1-8 备份恢复后设置页仍沿用恢复前 `inputConfigKind`，类型错误或导入海阔失败

- 位置：`entry/src/main/ets/pages/SettingsPage.ets:1909-1932, 2026-2065, 5138-5141`
- 问题：`afterBackupRestore()` 只传 `kind === CATVOD ? CATVOD : ''`；`_loadConfigInner` 使用
  `this.inputConfigKind` 计算 `effectiveKinds`，且海阔判定在 `pendingConfigKind` 生效前。
  `loadData()` 不重置 `inputConfigKind`。
- 触发：用户在配置地址弹窗选过「海阔」或「猫源」后关闭弹窗，再执行备份恢复：
  恢复 TVBox 线路时按海阔导入失败，或 restoration 猫源/海阔线路走错分支。
- 建议：`afterBackupRestore` 前重置 `inputConfigKind = LINE_KIND_AUTO` 或按恢复 `kind` 显式设置；
  `_loadConfigInner` 在 `pendingConfigKind` 非空时优先使用它。

### P1-9 备份恢复未限制 `BACKUP_FILE_ROOTS` 白名单，可写任意沙箱相对路径

- 位置：`entry/src/main/ets/utils/BackupService.ets:211-214, 238-246, 514-525`
- 问题：`isSafeBackupRelPath` 只检查相对路径安全字符，不校验必须落在 `hiker/`、`localpkg/files/`、
  `localpkg/pkgs/` 等白名单根下；恢复时直接 `fileBaseDir(ctx, entry.path) + '/' + entry.path`。
- 触发：损坏/构造的备份包含 `catvod/index.js`、`catvod/index.md5` 等路径 → 覆盖 Node bundle/
  其他运行数据甚至沙箱内其他文件。
- 建议：恢复时校验路径必须命中 `BACKUP_FILE_ROOTS` 白名单（`hiker/index.json` 精确匹配），
  拒绝其余根路径。

### P1-10 JNI 限流槽位被永久卡死时无恢复路径，缓存清理也会永久推迟

- 位置：`entry/src/main/cpp/jvm_napi.cpp:1886-1899`；`entry/src/main/ets/api/JvmSpider.ets:195-205, 635-645`
- 问题：`g_jniCallLimiter(4, 6000)` 的 4 个在途 native JNI 调用若一直不返回，
  JS 侧 `Promise.race` 超时不会取消 native 调用；`pendingNativeJvmCalls` 永远不归零，
  `clearJvmCaches` 的延迟清缓存分支永不执行；所有后续调用排队 6s 后失败，熔断到期后仍持续重试。
- 触发：4 个第三方 spider/网盘调用卡在 JNI（死循环、阻塞网络读取等）。
- 建议：记录在途任务开始时间并支持诊断/强制恢复（至少重启 JVM 或标记 `jvm_restart_required`）；
  对持续超时的 native controlling thread 给出可观测告警，避免整个 JVM 静默不可用。

### P1-11 RichMediaMeta 磁盘缓存只校验 3 个字段，旧缓存可能让详情页抛 TypeError

- 位置：`entry/src/main/ets/utils/RichMediaMeta.ets:254-273`；`entry/src/main/ets/pages/DetailPage.ets:764, 861-875`；`entry/src/main/ets/utils/DesignSystem.ets:108,117`
- 问题：`loadDiskCache` 只校验 `title/posters/genres`；`backdrop/logos/backdrops/companies/cast`
  等缺失时直接透传。`pickHeroImage` 读 `backdrop.length`、`galleryImages/galleryTotal` 读
  `logos/backdrops`、`companyNames` 调 `companies.map`、`CastSection` 读 `cast.length`。
- 触发：旧版本/损坏缓存包含基础字段但缺新增字段，详情页渲染抛 `TypeError`。
- 建议：反序列化时对所有字符串/数组字段归一化补默认值；或整体 schema 校验失败就丢弃缓存。

### P1-12 备份恢复 preferences 是「合并写」而非替换，旧键残留会覆盖恢复意图

- 位置：`entry/src/main/ets/utils/BackupService.ets:466-500`；相关 `entry/src/main/ets/utils/ConfigLineStore.ets:186-200`
- 问题：只遍历备份中 `prefKeys` 写入，不删除备份中不存在的键；本地文件也只写不删。
  旧备份缺 `config_lines_v1`/`active_line_kind_v1` 时，当前设备的线路列表/激活类型会残留，
  `afterBackupRestore` 可能按残留的 `hiker` 类型激活旧 key，跳过恢复的配置地址。
- 建议：明确恢复语义为整体替换：按备份集合清理可恢复键（至少线路/激活类型/历史键），
  文件按白名单根做替换；或至少在恢复前弹窗告知是合并还是替换。

---

## P2

### P2-1 m3u8 中绝对 HTTP(S) URI 未走本地代理，丢失 UA/Referer/Cookie 注入

- 位置：`entry/src/main/ets/util/LocalProxyServer.ets:267-273`
- 问题：`rewriteM3u8Ref` 对已带 scheme 的 URI 直接返回；绝对地址分片/密钥由播放器直连 CDN，
  无法获得代理中注入的 hxq/B站 UA、Referer、Cookie。
- 建议：对需要鉴权的 m3u8 绝对 URI 也包装为 `/proxy?url=`（保留原 query），或按上游需求设置代理策略。

### P2-2 JVM m3u8 无 upstream origin 时原样返回相对 URI，播放器必然 404

- 位置：`entry/src/main/ets/util/LocalProxyServer.ets:528-539`
- 问题：请求无 `url=`、`url` 非 http 或为本地代理时 `origin=''`，仅告警，不改写也不登记 m3u8Origins，
  把含相对路径/`/m3u8/...` 的播放列表直接返回。
- 建议：从 JVM 返回信息/请求参数中取得真实 base；取不到时返回明确错误而不是坏播放列表。

### P2-3 `/m3u8/<token>/...` 回退路径 query 双问号 + 缺少 Referer/Cookie

- 位置：`entry/src/main/ets/util/LocalProxyServer.ets:611-626`
- 问题：`target = entry.origin + path + entry.query`，`path` 本身可能含 query，会拼出 `...?x=1?sign=...`；
  且请求头只有 UA，没有原请求的 Referer/Cookie。
- 建议：解析 `path` 为 path + query 合并；在 `M3u8OriginEntry` 保存并转发原始请求头。

### P2-4 Pan139 目录遍历固定 `bNum/eNum=1/60` 无分页，且无视频时返回首个非视频文件

- 位置：`entry/src/main/ets/api/pan/Pan139Client.ets:268-295`
- 问题：每层只取前 60 项，视频在第 61 项后失败；`fallback` 保存任意首个文件并在遍历结束时返回，
  分享内只有封面/字幕/TXT 时仍换取直链并交给播放器。
- 建议：按返回总数分页遍历（受 `MAX_WALK_ITEMS` 限制）；无视频时返回 `null`，无扩展名兜底需明确条件。

### P2-5 Pan139 `resolveByShare` 忽略 `passCode`，带提取码分享的回退通道可能失败

- 位置：`entry/src/main/ets/api/pan/Pan139Client.ets:299-307, 419-425`
- 问题：`passCode` 形参未使用，`dlFromOutLink` 请求体只有 account/linkID/coIDLst；若分享需要提取码，
  令牌只有 shareCode/path 走回退时无法通过。是否后端强制校验待真机/接口验证。
- 建议：按实际协议把 passwd 纳入换链请求，或先用 passwd 完成分享会话校验；删除无效形参。

### P2-6 139 令牌的紧凑格式只查 `b/playToken`，扁平顶层同名字段全部失效

- 位置：`entry/src/main/ets/utils/PlaybackUrlResolver.ets:425-456`
- 问题：139 分支仅从 `envelope`（`token.b`）和 `play` 读取 `ultraUrl/...` 及
  `shareCode/path/passCode`，不回退 `top`；`PAN139_URL_KEYS` 也不在 `DIRECT_URL_KEYS`。
- 触发：扁平 JSON 令牌 `{"a":"pan139","ultraUrl":"..."}` 或
  `{"providerId":"pan139","shareCode":"...","path":"..."}` → 误报「未携带可用直链」。
- 建议：所有 139 字段读取增加 `|| firstText(top, ...)` 回退。

### P2-7 `resolveOtherProvider('pan139')` 丢弃 fileId/path，多集分享固定播放首个视频

- 位置：`entry/src/main/ets/utils/PlaybackUrlResolver.ets:392-401`
- 问题：只拼 `pan139://shareId`，不带 fileId/path；`Pan139Client.resolve` 走 `findVideoFile` 取第一个视频。
  另 `provider==='pan139'` 紧凑分支要求 `shareCode && path`，仅带 fileId 时失败。
- 建议：`resolveByShare` 支持按 fileId/path 定位；`resolveOtherProvider` 传递完整目标信息。

### P2-8 IJK 链路磁力链接退化为「复制链接」，不再走内置磁力引擎

- 位置：`entry/src/main/ets/pages/IJKPlayerPage.ets:770-779, 723-724, 599-607`
- 问题：详情页不再预解析磁力，IJK 的 `resolveIjkSourceUrl` 遇 `magnet:` 统一标记 `copyPayload=true`，
  只弹「复制链接」；mpv/PlayerPage 仍保留磁力引擎路径。
- 建议：IJK 在 `copyPayload` 前识别磁力并交给内置磁力引擎，或提供「磁力引擎播放」按钮。

### P2-9 Node 运行时裁剪失败静默成功，`verify_hap.py` 无瘦身/关键资产断言

- 位置：`scripts/fetch-node-runtime.js:101-112, 122-131`；`scripts/verify_hap.py:21-41, 78-101`；`entry/build-profile.json5:34-42`
- 问题：`fetch-node-runtime.js` 未传 `--required`/未设环境变量时，失败仍 `exit 0` 保留 126.8MB 未裁剪
  libnode；`verify_hap.py` 不检查 libnode 大小/哈希、JRE modules、python312.zip 完整性；
  `obfuscation.enable` 仍为 true（虽当前规则仅 compact/remove-log，未来恢复属性混淆有回归风险）。
- 建议：Release 构建前强制 `--check` / `--required` 作为门禁；verify_hap 增加 libnode 大小/哈希、
  JRE 模块、python312.zip 可解压断言；明确 `obfuscation.enable: false` 或锁定规则。

### P2-10 旧版 `config_lines_v1` 的 `kind` 字段缺失时按 URL 重新推断，用户显式类型丢失

- 位置：`entry/src/main/ets/utils/ConfigLineStore.ets:186-200`
- 问题：旧 Release 的 keep 列表未保留 `kind`，升级后 `item.kind` 缺失 → `createConfigLine` 用 URL 形态
  推断；手动标为 TVBox 但地址以 `.js`/`.js.md5` 结尾的线路会被判成猫源。
- 建议：升级迁移时优先保留旧 kind/备份 kind；无法确定时保留用户上次选择或默认 TVBox。

### P2-11 `checkConfigUpdate` 修改全局 `forcedKind` 不恢复，且合并配置丢弃未知顶层字段

- 位置：`entry/src/main/ets/api/ApiConfig.ets:1126-1138, 2446-2468`
- 问题：检测前 `applyForcedKind(forcedKind)`，finally 不还原；同会话后续部分读取会沿用检测类型。
  `mergeConfigObjs` 只保留固定顶层字段（`logo/doh/danmaku` 等丢失），远端这些字段变化指纹检测不到，
  应用更新也会丢字段。
- 建议：finally 恢复旧 `forcedKind/forcedCatVodMd5`；合并时透传未识别顶层字段或纳入稳定指纹。

### P2-12 JVM m3u8 分支改写后仍沿用原 `status/location`，206 语义未清理

- 位置：`entry/src/main/ets/util/LocalProxyServer.ets:518-543`
- 问题：`forwardSegment` 的 m3u8 改写会强制 `status=200, cr=''`，但 JVM 分支改写 body 后仍使用
  `obj['status']`/`location`；上游为 206 时返回的头与完整 body 不一致。
- 建议：进入 m3u8 改写分支后统一 `status=200`、清空 `location/contentRange`。

### P2-13 `guardWarmup` 结果未校验且 JS 侧 `guardWarmed` 从未读取

- 位置：`entry/src/main/ets/api/JvmSpider.ets:681-707`
- 问题：`waitWarm` 返回 `timeout`/`err`/`no-c0f` 等非 ready/cached 值时仍继续 `callJarAsync`，
  JIT 预热未完成可能触发问题；`guardWarmed` 只增不查（Java 侧虽有缓存，仍每次发一次 JNI）。
- 建议：检查 warm 结果，未 ready 时按策略重试或报错；JS 侧调用前先判断 `guardWarmed.has(jarPath)`。

### P2-14 JVM 启动发布窗口：`gate.reopen` / `READY` 早于 runnerClass、代际和信号桥初始化

- 位置：`entry/src/main/cpp/jvm_napi.cpp:1467-1488`
- 问题：`g_jvm` 发布、`JVM_READY` 和 `g_jvmGate.reopen()`（1467-1472）发生在
  `g_runnerClass`（1475-1483）、`g_jvmGen++`（1484）、`InstallJvmSignalBridge()`（1488）之前。
  若此时有异步 JNI 调用进入，会遇到空 `g_runnerClass`/旧代际，信号桥尚未激活时执行 JIT。
  另 `FindClass("SpiderRunner")` 失败分支未 `ExceptionClear()` 也未将启动判失败（1475-1490），
  创建线程残留挂起 JNI 异常。
- 建议：先完成 runnerClass、gen、崩溃观察者、信号桥，再 `store(READY)` + `gate.reopen()`；
  `FindClass` 失败必须清异常并返回失败/锁定状态。

### P2-15 `FixJarUtf8` 替换 jar 时先删原文件，进程中断会丢缓存 jar

- 位置：`tools/jvm-host/src/FixJarUtf8.java:68-76`
- 问题：`if (!src.delete() || !tmp.renameTo(src))` 先删除原 jar；若此时进程被杀或 rename 失败，
  原 jar 已不存在、tmp 又被清掉，缓存 jar 永久丢失。`ClassFileCompat` 已用 `Files.move(REPLACE_EXISTING)`。
- 建议：改用 `Files.move(tmp, src, REPLACE_EXISTING, ATOMIC_MOVE)`（不支持时用备份+恢复），绝不先删原文件。

### P2-16 同一 spider 冷启动时并发 `newInstance/init`，败者实例被丢弃但副作用已发生

- 位置：`tools/jvm-host/src/SpiderRunner.java:648-671`
- 问题：`getSpider` 为空时两个线程都会构造并 `init.invoke`，之后 `putSpiderIfAbsent` 才决定胜者；
  败者实例没有 `destroy`，其 init 的静态副作用/网络请求/资源已执行；guard spider init 会解析远程配置。
- 建议：按 `spKey` 加锁完成 get/构造/init/put（或 computeIfAbsent，异常时移除占位），只允许一个实例初始化。

### P2-17 `waitJvmBoot()` 在无已记录模式时永不 resolve，超时等待还会残留 waiter

- 位置：`entry/src/main/ets/api/JvmBoot.ets:83-115, 533-537`
- 问题：`bootJvmInnerCore` 在 `recorded` 为空时提前 `return false`，跳过 `notifyBootDone`；
  `waitJvmBoot()` 及 `waitJvmBootWithTimeout` 的 Promise 不会完成；超时分支也未从 `bootWaiters` 移除回调。
- 建议：所有提前返回路径统一 `notifyBootDone(false)`；超时/完成时从数组移除对应 waiter。

### P2-18 `stopJvmForNode` 的 drain 无超时，单个卡死在途调用会让切换永不返回

- 位置：`entry/src/main/ets/api/JvmBoot.ets:446-452`；`entry/src/main/ets/api/ApiConfig.ets:1544-1555, 2499-2501`
- 问题：`await stopDrainHook()` 只等待 `inFlightSpiderOps` 归零，没有超时或取消；若某个 JS spider
  调用卡住/重试不收敛，切换流程停在 drain，永远到不了 `jreStopAsync`。
- 建议：drain 增加总超时；超时后跳过停止并继续切换（或明确提示 JVM 保持运行），避免无限等待。

---

## 验证与建议顺序

1. 先修 P0-1（数据保护）与 P0-2/P0-3（JVM 稳定性）。
2. 再修 P0-4/P0-5 与 P1-1（运行态切换/停止链路），并补真机切换回归：TVBox→猫源→TVBox、猫源 A→B。
3. P1-2~P1-7 做代理/播放/139 回归（网盘直链、HLS 隐藏扩展名、带百分号签名、139 手动换 Cookie）。
4. 最后处理 P1-8~P1-12 与 P2 清单；旧备份兼容项建议收集一份真实旧备份再做验证。

> 未在真机执行测试；涉及旧备份字段混淆名、139 接口是否强制 passwd、Node 裁剪产物哈希的结论需真机/样本复核。
