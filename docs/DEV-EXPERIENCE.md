# 开发经验与踩坑记录（tvbox-harmony）

> 适用对象：接手本项目的开发者 / AI Agent。
> 阅读顺序：先读 `HANDOFF.md`（权威交接手册）→ 本文（经验与坑）→ 按需查 `docs/`。
> 本文只记录**已经踩过、验证过**的结论，不含猜测；时间跨度：0.9.0 发布后至 0.10.0 发布（2026-12-22）。

---

## 1. 工程纪律（最高优先级）

1. **编译必须后台执行 + `--no-daemon`**：避免命令行黑窗口反复弹出。
   ```bash
   export PATH="/d/HarmonyOS/DevEcoStudio/tools/hvigor/bin:$PATH"
   export DEVECO_SDK_HOME="/d/HarmonyOS/DevEcoStudio/sdk"
   hvigorw assembleHap --mode module -p product=default -p module=entry@default --no-daemon
   ```
2. **本地提交纪律**：用户未明确要求推送前，只做本地 commit，不 `git push`。
3. **提交格式强制**（见 `HANDOFF.md` §5）：`类型: 概述` + `【更新内容】/【影响范围】/【验证】`。
4. **改动闭环**：改代码 → commit → 编译 → 安装真机 → 验证；不要只改不验证。
5. **发布说明固定三分法**：以后所有版本发布，README 版本历史、应用内 `ReleaseNotes.ets`、GitHub Release 正文一律按 **【新增】/【优化】/【修复】** 三类区分（用户明确约定）；新能力归新增，性能与体验增强归优化，缺陷/安全/稳定性归修复。
6. **同一 bug 连续 3 次修补无效就换方案**，不要在同一思路上反复微调。
7. **排查结论要有证据**：日志、布局树、截图、数据库/偏好查询结果，不能只凭代码猜测。

---

## 2. 编译与构建

| 现象 | 原因 | 处理 |
|---|---|---|
| `Cannot find the corresponding SDK version under SDK path: .../command-line-tools/sdk` | `DEVECO_SDK_HOME` 指向错误 | 必须指向 `/d/HarmonyOS/DevEcoStudio/sdk` |
| 主题变黑、浅色无效、文字看不清 | 编译缓存导致颜色 token 未入包 | `rm -rf entry/build .hvigor/cache entry/.cxx` 后全量重编（确认 `0 up-to-date`） |
| `ProcessLibs` / `SignHap` 删除中间产物失败 | 文件占用/缓存残留 | 手动删 `entry/build` 后重编 |
| 构建产物 | 正常同时产出 signed / unsigned | `entry/build/default/outputs/default/entry-default-signed.hap` |

- 主题资源完整性基线：`base/element/color.json` 与 `dark/element/color.json` 各 74 个 `"value"`。
- 改 `BottomSheet.ets` / `HomePage.ets` 时注意：**`SheetType` 是 SDK 全局枚举（`component/common.d.ts` 的 `declare enum`），不能从 `@kit.ArkUI` import**，直接使用即可。

---

## 3. 真机调试方法（Windows + Git Bash）

### 3.1 设备与安装
```bash
hdc list targets                         # 确认设备（本机常为 4DT0224C18033421）
hdc app install entry/build/default/outputs/default/entry-default-signed.hap
hdc shell "aa start -a EntryAbility -b com.wyf.tvbox"
hdc shell "bm dump -n com.wyf.tvbox | grep -E 'versionName|versionCode'"
```
- `hdc app install` 用**相对路径**最稳。
- Git Bash 下路径会被转换，`hdc file recv` 等涉及本地绝对路径的操作改用 **PowerShell 工具**执行；或者 `hdc shell "cat /data/local/tmp/x.json" > 相对路径.json` 直接重定向。
- 截图：`hdc shell "snapshot_display -f /data/local/tmp/x.jpeg"`，扩展名必须 `.jpeg`。

### 3.2 UI 自动化与坐标定位（不要凭感觉点）
```bash
hdc shell "uitest dumpLayout -p /data/local/tmp/l.json -b com.wyf.tvbox"
hdc shell "uitest uiInput click <x> <y>"
hdc shell "uitest uiInput swipe <x1> <y1> <x2> <y2> <durationMs>"
hdc shell "uitest uiInput longClick <x> <y>"
hdc shell "uinput -T -c <x> <y>"         # 备用点击
```
- 先用 `dumpLayout` 拉布局树，用 node 解析 `attributes.text` 与 `bounds` 精确定位，再操作。
- 验证手势类需求必须用 `uitest uiInput swipe/longClick` 实测，并再次 `dumpLayout` 确认目标控件（如「删除」按钮）真的出现、页面没有误跳。

### 3.3 日志
```bash
timeout 15 hdc shell hilog | grep -E "YSC|EntryAbility|..." | tail -50
```
- 加 `timeout` 防止管道挂起；不要长时间 dump 到 `/data/local/tmp`（曾堆到 3G+ 导致真机空间不足）。

---

## 4. 运行时架构经验

### 4.1 JVM（TVBox 普通源）
- 同一进程 `DestroyJavaVM` 后无法再次 `JNI_CreateJavaVM`（`rc=-5`），因此 **JVM 常驻不销毁**。
- Node 猫源活跃时跳过 `guardWarmup`，避免 `guard-warmup` 线程 SIGSEGV。
- `SpiderRunner` 反射调用必须**保留参数透传**：曾因 `case "home"` 写死 `m.invoke(spider, false)` 且 `JvmSpider.homeContent(filter)` 丢 filter，导致豆瓣源筛选失效。修改 `SpiderRunner.java` 后需用 JDK17 重编并核对 HAP 内 `resfile/jvm-host/SpiderRunner.class` 哈希。

### 4.2 Node.js 猫源
- `@fellow99/node-runtime 24.2.0` + 自编译 NAPI `catvod_node_napi.c`，裸名 `dlopen("libnode.so")`。
- `libnode.so` 使用方案 A 裁剪版（构建后由 `scripts/fetch-node-runtime.js` 自动替换，见 §15）：85,453,440 B（原 126,809,264 B，-32.6%），仅导出 161 个符号（`node::Start`、`uv_default_loop/uv_async_init/uv_async_send/uv_stop`、156 个 `napi_*`）；`libcatvod_node_napi.so` 只 `dlopen/dlsym` 前 5 个宿主符号，无其他原生库 `NEEDED libnode.so`。
- **libc++ ABI 必须与 HAP 一致**：OHOS `libc++_shared.so` 导出 `std::__n1`（`__config_site` 定义 `_LIBCPP_ABI_NAMESPACE __n1`），而 LLVM tarball 自带 upstream libc++ 头默认生成 `std::__h`。交叉编译时必须在 `CC/CXX` 前置 `-isystem <libcxx-ndk>/.../include/libcxx-ohos/include/c++/v1`（该目录只有 `__config`/`__config_site` 覆盖头，不能用 `-nostdinc++`），否则产物 `dlopen` 必报未定义符号。
- 手机无法申请可写代码内存权限，历史方案 `--jitless` 已移除并真机验证可启用 V8 JIT（`jitless=0` 无 SIGSYS/SIGSEGV/WASM 崩溃），保留 fetch polyfill 兜底；`NODE_ENV=production` 关闭 pino 每条请求完整 JSON 日志；`waitHealth` 改 100→200→400→500ms 指数退避。
- 内部端口 `127.0.0.1:18988`；`CatVodNodeRuntime.ensure()` 拉 `.md5` 与 `index.js` 走 `httpGet/httpGetBytes`（已受 GitHub 代理开关覆盖），本地 `/full-config` 不走代理。
- spider 内部 GitHub 请求：在 `catvod_fetch_polyfill.js` 的 `preload` 拦截 `node:http/https`，GET/HEAD 优先镜像、失败/错误状态/劫持 HTML 回落；带 `Authorization`/`Cookie` 保持直连；镜像重定向仅跟随 GitHub 域名。修改 JS 后必须跑 `scripts/gen-catvod-polyfill.js` 重新生成 `catvod_fetch_polyfill.inc`。

### 4.3 内嵌 CPython 3.12（py 源）
- 关键点：`Py_Initialize` + `PyEval_SaveThread` 释放 GIL；每次调用 `PyGILState_Ensure/Release`。
- 曾出现的问题与解法：
  - **GIL 卡死**：初始化后未释放 GIL → `PyEval_SaveThread`。
  - **requests 证书失败**：注入 certifi CA 环境变量。
  - **`site-packages.zip` 内字面 `/n`**：重建 zip 修复。
  - **并发 `Another Python call is already running`**：独立 globals + native 有界并发池（3 路）+ 源级 `KeyedMutex`（同源串行、跨源并发）。
  - **冷启动重复解压/加载**：py 脚本落盘缓存 + `.url` stamp 复用；升级时用 SHA256 stamp 校验，防止旧 zip 残留。
- 性能优化：launcher 一次性初始化瘦身、结果改走 Python 全局变量直读（省掉 out/err 文件 IO）。
- 检测超时：py 源默认检测超时由 15s 提到 75s，分类重试预算 30s，避免代理切换未完成就误判失败。
- 运行环境识别：切换 py 源时自动识别并切到 CPython；首页标签通过 `loadHomeWithRuntimeGate()` + `runtimeLabelSeq` 主动刷新，避免显示旧运行环境。
- 升级校验：`extractZip` 按 rawfile 内容 SHA256 写 `<dst>.sha256` stamp，App 升级后即使 zip 大小相同也能触发重新释放；否则旧 `site-packages.zip` 会让 py 源加载失败。
- 并发模型：`python_napi.cpp` 用 `MAX_PY_CONCURRENCY=3` + FIFO `DrainPending`，TS 层不再加全局串行链；每次 `ExecutePyRun` 复制 `__main__` 为独立 `taskDict` 隔离命名空间，全局注册表 `__py_spiders/__py_instances` 在 native boot 初始化以便被 taskDict 继承；结果写 `__main__.__py_result` 直读，省掉每次约 10 次 out/err 文件 IO。
- 源级锁：`PythonSpider.withKeyLock('py:'+safeKey)` 覆盖 `ensureLoaded→callMethod`，同源串行、跨源并发；`playerContent` 仅锁 Python 调用段，后续 sniff 保持并发。
- 冷启动：`PythonSpider` 远端脚本落盘并用 `.url` stamp 复用；下载独立 20s 超时，URL 未变且下载失败时 stale-while-error 回退旧脚本；py 检测硬超时 75s、分类重试预算 30s。

---

## 5. 网络与 GitHub 代理

- 策略：**代理开关打开时镜像优先，失败回落直连**；只覆盖 ArkTS 层与猫源 spider 内部 GitHub 请求，其他 spider 内部请求不动。
- 默认镜像：`https://gh-proxy.com/`、`https://gitproxy.click/`；设置项 `mirror_enabled`（默认开）、`mirror_sites`。
- 统一入口 `HttpUtil.downloadCandidates(url)`：`httpRequest`（GET/POST/PUT）、`httpGetBytes`、`httpRace`、`JvmSpider.downloadFile()` 均已接入。
- **配置地址加载已自动覆盖**：`ApiConfig.fetchConfigTextUncached()` → `httpGet()` → `httpRequest()` → `downloadCandidates()`，主配置、多仓线路、子配置全部生效，无需重复改代码。
- 设置页「网络代理」独立成栏（放在「界面材质」下方），支持 App 内自动获取节点并测速：`GhProxySpeedTest.ets` 用 `prefix + favicon.ico?_ghfast=随机串` 6 路并发探测 31 节点、4500ms 超时、排除错误页，裸 HTTP 避免镜像前缀二次嵌套，取延迟最短 5 个写入 `mirror_sites`。
- 源菜单耗时：`source_scan_cost_ms_v1` 持久化；无记录的源不显示耗时、排末尾；1 秒内绿（success）、超 1 秒红（danger），随主题适配。

---

## 6. 数据缓存与切源一致性

- `DataCache.ets` 两级缓存：内存 LRU（64 条 / 4 MiB）+ 磁盘 `cacheDir/datacache/v1`（300 条 / 16 MiB）；单条上限 256 KiB。
- TTL：首页 10min、分类第 1 页 5min、第 2 页起 2min；P0/P1/P2 分级淘汰，80% 低水位回收。
- key = `配置版本哈希 + sourceKey + op + 参数`；`KEY_CACHE_VERSION` 持久化，仅版本变化才清磁盘缓存（避免每次启动清缓存）。
- 全源检测绕过写入；detail/play/search 不缓存；过短占位内容（`<128` 且不含 `vod_id`/`<video>`/`"id"`）不缓存。
- 强制刷新：首页搜索后加强制刷新按钮；顶部长下滑（`scrollPos <= 0` 武装、0.65 阻尼、最大 130vp、阈值 90）触发 `clearPrefix` 重取。
- **切源串源防护三层**：
  1. 请求级 `sourceKey` / seq 校验；
  2. Swiper 状态机（`switchingSource` / `swiperSyncing` / `swiperSyncSeq` / `switchSourceSeq` / `loadedSortSourceKey` / `syncSwiperTo`）；
  3. UI key 重建 `homeSwiper_<sourceKey>`。
- 曾修过两次：第一轮只做请求校验不够，第二轮定位到 **Swiper 回弹**导致分类未复位，通过状态机锁住 `syncSwiperTo` 解决。

---

## 7. ArkUI / ArkTS 踩坑（高频）

### 7.1 `ForEach` 的 key 必须包含影响子组件渲染的状态
- 症状：长按后 `selectedKey` 已变化，但「删除」按钮不出现。
- 原因：`ForEach` key 不含选中位，ArkUI 复用旧组件，`if (selectedKey === ...)` 不重建。
- 解法：key 追加选中位：
  ```ts
  (rec, index) => index + '_' + rec.vodId + '_' + rec.sourceKey + '_' +
    (this.selectedKey === this.recordKey(rec) ? '1' : '0')
  ```

### 7.2 `Image` 默认 `draggable=true` 会吞掉父级手势
- 症状：长按标题能选中，长按海报无反应。
- 原因：API 10 起 `Image` 默认可拖拽，拖拽手势拦截父级 `LongPressGesture` / `SwipeGesture`。
- 解法：`NetworkImage.ets` 的 `Image` 分支统一加 `.draggable(false)`。

### 7.3 滑动识别：`PanGesture` 比 `SwipeGesture` 可靠
- `SwipeGesture({ speed: 600 })` 在自动化/慢速拖动下（约 287 vp/s）不触发。
- 解法：`GestureGroup(GestureMode.Exclusive, LongPressGesture, PanGesture({ direction: PanDirection.Left, distance: 24 }))`，在 `onActionEnd` 里判断 `event.offsetX <= -24`。
- `SwipeGestureEvent.angle` 语义：正水平方向为 0°，顺时针 0~180°、逆时针 0~-180°，左滑为 ±180°。
- 选中后卡片点击先取消选中（`if (selectedKey.length > 0) { selectedKey = ''; return; }`），删除按钮点击设 `suppressNavUntil` 防止事件穿透误进详情。

### 7.4 页面返回/路由
- `FloatingTabBar` 回主页曾偶发无反应：`router.back({ url: 'pages/HomePage' })` 在返回栈无 HomePage 时静默失败。
- 解法：先用 `getStateByUrl('pages/HomePage')` 预检，无则 `replaceUrl` 兜底。

### 7.5 半模态与弹窗
- 长列表选择不要用 `Menu`（手机宽度固定 224vp，显示不全）；用 `bindSheet` 半模态 + 可滚动列表 + 搜索框。
- `BottomSheet` 的 `preferType`：窄屏 `SheetType.BOTTOM`、宽屏 `SheetType.CENTER`。
- `BottomSheet` 外层已有 `Scroll()`，内部菜单不要再嵌套滚动容器。
- 清空等破坏性操作加二次确认：`promptAction.showDialog`，按 `r.index` 判断按钮。

### 7.6 其他
- 监听注册/注销：`avoidAreaChange` 的匿名回调无法 `off`，必须保存回调引用与窗口实例，在 `aboutToDisappear` 中 `off`，否则页面实例泄漏。
- `loadContent` 回调里 router 尚未就绪，需要延迟（`setTimeout`）再路由。
- 自定义手势写在 `Column` 上时，注意子组件（`Image`、`Scroll`、按钮）的手势优先级。
- 设计系统/主题 token 要统一走 `Palette` / `DesignSystem`，避免硬编码颜色导致深浅主题失效。

---

## 8. 播放器经验

### 8.1 系统播放器（AVPlayer）
- 轨道读取：`getTrackDescription()` / `getSelectedTracks()` / `getCurrentTrack(MEDIA_TYPE_AUD / MEDIA_TYPE_SUBTITLE)`。
- 切换：`selectTrack(index)` / `deselectTrack(index)`。
- 选中态回显需显式记录 `selectedAudioTrackId` / `selectedSubtitleTrackId`。

### 8.2 mpv 播放器
- 运行在独立进程 `:mpv`（`MpvPlayerAbility`，`"process": ":mpv"`），规避 native 冲突。
- 轨道读取：`Player.state.tracks.audio/subs`；当前选中以 native `getProperty('aid'/'sid')` 为准。
- 切换：`setAudioTrack()` / `setSubtitleTrack()` / `disableSubtitleTrack()`。
- 统一字幕总开关：菜单首项 pill「字幕：开启 / 字幕：已关闭」。
- 轨道中文名统一在 `PlayerTrack.ets` 做语言映射与英文语言词归一化。
- 默认播放器偏好 `player_engine` 已改为 `'mpv 内核'`。
- 独立音效：`MpvAudioEffect.buildFilter` 直接构造 `equalizer=f=...:t=q:w=1:g=...` 与 `dynaudnorm` 链；原声用 `'anull'` 占位，避免空 `af` 触发 `"Command af"` 报错；不要依赖 `af list` 探测。
- 其他能力：`screenshot-to-file`（应用目录滚动保留最近 5 张）、`ab-loop-a/b/count`、`MpvEventHub.onEof`（`player.stream.eof`）统一调度循环与随机；硬解 `auto-safe` 并提供设置项与异常自动落软解一次。
- 失败页一键回退：跨进程 `startAbility` 拉起 `EntryAbility` 并带 `forceSystemEngine`，避免再次被默认 mpv 接管形成回退循环；透传 headers/speed/resumeMs/集列表。

### 8.3 双 Ability 与任务卡片
- 每个 UIAbility 实例会生成独立 mission 快照；`:mpv` 独立进程是架构原因。
- `MpvPlayerAbility` 设置 `"removeMissionAfterTerminate": true` 并在 `string.json` 中区分 label（`鸿视 · mpv`），避免后台出现两个同名「鸿视」。
- 跨 Ability 传参：`startAbility({ bundleName, abilityName, parameters })`；`onCreate(want)` 存冷启动参数，`onNewWant(want)` 处理热启动。
- mpv 失败页「搜索」按钮：`:mpv` 进程无 JVM/配置运行时，用 `startAbility` 带 `searchKeyword` 回主进程 `EntryAbility`，`SearchPage` 读取 `router.getParams().keyword` 自动搜索。

### 8.4 缓冲
- 切换音轨/字幕后的重新缓冲来自内核 `bufferingUpdate` / `onBuffering`，App 层未强制重载；内嵌轨道切换需重建解码器，无法完全归零。

### 8.5 AVPlayer 扩展能力边界
- `setPlaybackRange(startMs, endMs, mode?)`（API 18+）：**播放中调用会非法状态报错**，必须先 `pause()` 再设区间，最后恢复播放；切集时清除，A-B 循环优先级高于单集循环/随机。
- `setLoudnessGain(db)`（API 21+）：范围 `[-90.0, 24.0]`，面板提供预设 + `-24~+12dB` 滑杆，落盘偏好并在 `onPrepared` 后生效。
- `getPlaybackInfo()` / `getPlaybackStatisticMetrics()`：播放信息面板数据源；`MD_KEY_FRAME_RATE` 单位是**每 100 秒帧数**，显示必须 `/100`。

### 8.6 弹窗命中测试与焦点（踩过两次，务必记住）
- `HitTestMode.Transparent`：自身不参与命中，事件穿透到底层 → 打开菜单时滑动会拉动进度条。
- `HitTestMode.Block`：自身响应，**子组件全部不响应** → 横屏菜单按钮点不动、遮罩空白点不掉（曾误用导致返工）。
- `HitTestMode.Default`：自身与子组件都参与命中，既不穿透又能点菜单/遮罩，是 `BottomSheet` / `EpisodeSidePanel` 的正确选择；弹窗打开时 `.focusable(this.show)`，隐藏时用 `HitTestMode.None`，并给底层进度条 `.enabled(!this.hasAnyPopup())` 作双保险。
- 播放信息自动刷新：用 `infoRefreshSeq` 序号 + 递归 `scheduleTimer(tick, 1000)`，关闭/互斥切换/页面销毁时 `stopInfoAutoRefresh()`；只调度一次定时器不会自动刷新。

### 8.7 HarmonyOS Symbol 查证方法
- 系统符号字体在 SDK `default/hms/previewer/resources/fonts/HMSymbolVF.ttf`，解析 `post 2.0` 表取符号名（Pascal 字符串需按 `nameIndex` 顺序连续读取，不能随机寻址）、`cmap` 表取码位；符号名与资源 ID 对照见 `ets/build-tools/ets-loader/sysResource.js`。
- 方向三态正确映射：`system` → `screen_rotation_1`（`0xF1018`，横竖双矩形+旋转弧）、`portrait` → `rectangle_portrait`（`0xF104E`）、`landscape` → `rectangle_portrait` + `.rotate({ angle: 90 })`；库内**没有** `rectangle_landscape`；`auto_mode`（`0xF0D92`）是汽车 AUTO 挡，`rectangle_portrait_rotate`（`0xF0038`）表示旋转动作，都不是状态图标。两个播放页已抽取公共 `OrientationToggle.ets`。

---

## 9. 排查方法论（实战沉淀）

1. **先复现再定位**：用 `dumpLayout` 确认控件位置/是否存在，用 `uitest` 复现，用 `hilog` 看真实跳转。
2. **区分「数据缺失」与「逻辑失效」**：如切源面板耗时不显示，先查偏好表里是否真有这些源的记录，避免误改逻辑（最终确认是当前 6 个源无耗时记录，用户选择保持现状）。
3. **缓存问题先清缓存验证**：主题/资源类异常先清 `entry/build`、`.hvigor/cache`、`entry/.cxx` 全量重编。
4. **状态不刷新先查 key/监听**：`ForEach` key、`@State` 引用是否变化、事件回调是否被覆盖。
5. **手势无效先查子组件拦截**：`Image.draggable`、`Scroll` 方向竞争、手势阈值（speed/distance）。
6. **跨进程问题看 Ability 边界**：`:mpv` 独立进程无法直接共享内存/运行时，用 `AppStorage` + `startAbility` 参数传递。
7. **验证要闭环**：改动后真机实测 + dump 确认 + 截图/日志留证，再提交。

---

## 10. 测试基线

- `node --test scripts/parse-tests/*.test.js` 当前 **26/26 通过**（早期 `diagnostic.test.js` 的 200/210 历史漂移已随实现修正；不要改松断言）。
- 编译以 `BUILD SUCCESSFUL`、0 ERROR 为准；真机安装后核对 `versionName`（`bm dump -n com.wyf.tvbox | grep versionName`）。
- ArkTS 严格检查高频编译坑（0.10.0 实测）：
  - `catch (e)` 中 `throw e` 报 `arkts-limited-throw`，须 `throw e instanceof Error ? e : new Error(String(e))`；
  - `fileIo.writeSync/readSync` 的 offset/length 是第 3 个 options 对象 `{ offset, length }`，不是第 3、4 个数字参数；返回值为实际读写字节数，必须循环校验短写/短读；
  - 回调属性声明 `onToggle: () => void` 时，若目标函数返回 `Promise<void>`，箭头函数须写块体 `(): void => { fn(); }`，不能用表达式体直接返回 Promise。

---

## 11. 常用命令速查

```bash
cd /d/HarmonyOS/Workspace/tvbox-harmony

# 编译（后台 + --no-daemon）
export PATH="/d/HarmonyOS/DevEcoStudio/tools/hvigor/bin:$PATH"
export DEVECO_SDK_HOME="/d/HarmonyOS/DevEcoStudio/sdk"
hvigorw assembleHap --mode module -p product=default -p module=entry@default --no-daemon

# 清缓存全量重编
rm -rf entry/build .hvigor/cache entry/.cxx

# 安装与启动
hdc app install entry/build/default/outputs/default/entry-default-signed.hap
hdc shell "aa start -a EntryAbility -b com.wyf.tvbox"

# 布局与交互
hdc shell "uitest dumpLayout -p /data/local/tmp/l.json -b com.wyf.tvbox"
hdc shell "uitest uiInput click <x> <y>"
hdc shell "uitest uiInput swipe <x1> <y1> <x2> <y2> 400"

# 提交
git add <files> && git commit -F - <<'EOF'
fix: 概述
【更新内容】
- ...
【影响范围】...
【验证】...
EOF
```

---

## 12. 安全与并发审查经验（0.10.0 沉淀）

- **在途计数与微任务窗口**：`ApiConfig.withSpider()` 必须在 `while (configSwitching)` 结束后**同步** `inFlightSpiderOps++`，再 `await KeyedMutex.acquire()`；若先取锁再计数，中间微任务窗口会让 `drainAllSpiderOps()` 误判为空闲，切源时可能销毁仍在使用中的 spider handle。
- **数据库 single-flight**：`relationalStore.getRdbStore()` 首次打开与建表/迁移要缓存 `Promise<RdbStore>`，失败时重置以便重试；并发直接调用会出现重复开库与重复迁移 SQL。迁移 `ALTER TABLE ADD COLUMN` 的重复列异常属幂等场景，但要留 `hilog.warn`。
- **本地代理凭据**：`LocalProxyServer` 的 `/pan?id=` 索引改用 `cryptoFramework.createRandom().generateRandomSync(16)` 生成 128-bit 随机 hex；浏览器跨域请求会带 `Origin` / `Sec-Fetch-Site`，原生播放器不带，据此拒绝 `cross-site`/`same-site` 与外部 Origin，并去掉 `/pan` 响应的 `Access-Control-Allow-Origin: *`。
- **明文令牌外发**：UC 网盘 `api.extscreen.com/ucdrive/token` 的 HEAD/GET 返回 404 不代表不支持 HTTPS，用 POST `{}` 探活确认业务响应与 HTTP 一致后切换为 HTTPS；授权码与 `refresh_token` 绝不能走明文 HTTP。
- **定时器与页面销毁**：`setInterval` 必须保存到成员变量并在 `aboutToDisappear()` 中 `clearInterval` 并置 -1（如 `FloatPlayerPage.pipWatchTimer`）；播放器页面监听器/亮度/窗口/PiP/定时器统一在销毁路径释放。
- **发布资产约定**：GitHub Release 仅上传**未签名 HAP**（`entry-default-unsigned.hap`，命名 `com.wyf.tvbox-X.Y.Z-YYYYMMDD-HHMM-unsigned.hap`）；`gh` 在本机不可用，用 `git credential fill` 取 token + GitHub REST API 创建 Release 与上传资产。

---

## 13. Release 混淆与预编译原生库打包（0.10.0 后修复沉淀）

- **NAPI 导出名绝不能跟随混淆**：`.so` 的 `napi_define_properties` 注册的是运行期字符串（`startNode` / `jreStart` / `pythonInit` / `loadDex` 等），而 `obfuscation-rules.txt` 开启 `-enable-export-obfuscation` / `-enable-property-obfuscation` 后，ArkTS 侧的具名 import 绑定与属性访问会被改名（真机报 `does not provide an export name 'g25'` 或 `jreStart is not a function`）。`-keep-dts` 只保护 `cpp/types/*.d.ts` 已声明的模块，保护不足。修复：在 `obfuscation-rules.txt` 同时用 `-keep-global-name` + `-keep-property-name` 保留全部自编译 NAPI 导出名；`CatVodNodeRuntime.ets` 改默认导入 `import catvodNode from 'libcatvod_node_napi.so'`。
- **Release `-remove-log` 会删除 `console.info`**：关键启动诊断必须用 `hilog.info`，否则 Release 包在真机上无法通过日志判断 JVM / Python / Node 是否启动；排查时先 `hilog -b INFO`，再用 `hilog -x -e '...'` 非阻塞读取（不带 `-x` 会一直阻塞）。
- **`DT_NEEDED` 预编译库必须放进 `entry/libs/<abi>/`**：hvigor 的 `collectAllLibs: true` 只收集 `entry/libs/<abi>/`，`target_link_directories` 仅提供链接路径、不会把被链接的 `.so` 打进 HAP。`libdexvm_napi.so` 依赖 `libdexvm_bridge.so`，漏打包时真机报 `MUSL-LDSO: load libdexvm_bridge.so failed, errno=2`，全部 `csp_*Guard` JVM 源检测失败。修复：`CMakeLists.txt` 在配置期 `file(COPY ...)` 把 bridge 同步到 `${CMAKE_CURRENT_SOURCE_DIR}/../../../libs/arm64-v8a`（注意 `cpp` 到 `entry` 是三级 `../../../`，少一级会误写到 `entry/src/libs/`）。
- **全运行态交叉验证基线**（同一签名 HAP 真机实测）：Node 猫源 96 源 74 成功 / 22 失败；JVM Guard 98 源 54 成功 / 44 失败；Python 193 源 116 成功 / 77 失败；失败项主要是源自身空源/超时，运行态不再出现 `MUSL-LDSO`、`export name`、`runtime not ready`。

---

## 14. dex2jar 接口静态方法调用兼容（`ClassFileCompat`）

- **现象**：Guard 源（如 `AnimeAiGongHeGuo`）播放解析报 `java.lang.IncompatibleClassChangeError: Method 'java.util.Comparator java.util.Comparator.comparing(java.util.function.Function)' must be InterfaceMethodref constant`；源码定位在 `godex_*.jar` 的混淆类 `com/github/catvod/spider/merge/c4/a.class` 的 `invokestatic #65`。
- **根因**：JVM 规范要求调用接口静态方法（Java 8+）必须使用 `CONSTANT_InterfaceMethodref` 且 class 版本 ≥ 52；Go 原生 javajive dex2jar 不区分 dex 的方法引用种类，一律写 `CONSTANT_Methodref`（tag 10）并把主版本写成 49。这与 JRE 裁剪无关（`java.base` 完整，jdeps 校验无缺失类/方法）。
- **不能直接改 tag 或升级版本**：49 + InterfaceMethodref → `VerifyError: Illegal type in constant pool`；52 + InterfaceMethodref 但类无 `StackMapTable` → `VerifyError: Expecting a stackmap frame at branch target`（升级必须全量重算栈图，需要完整 classpath，不可靠）。
- **落地**：`com.tvboxhost.ClassFileCompat` 在 jar 内生成 version 52 桥接类 `com/tvboxhost/gen/IfStaticBridge`（每目标一个 `bN` 静态方法，内部 InterfaceMethodref 调用），再用 ASM 把原 class 的 `invokestatic` 改指桥接方法（Methodref 指普通类，49 版本合法）；不改原版本、不重算栈图。接入两条转换链路（`FixJarUtf8.repair`，返回 JSON 增 `"compat":N`，含 `badCount==0` 早返回）与加载兜底（`ClassFilePatcher.patchLegacyBytecode` → `SpiderRunner.jarLoader`，覆盖已缓存 jar）；幂等且结果按 `path|length|mtime` 缓存，异常吞掉不影响加载。
- **验证**：本机最小用例（49+Methodref → 补丁后可加载可调用）+ 真机 `godex_34f18e14_78.jar` 6,186,926 B → 3,442,938 B（与本地补丁产物一致），播放第 01 集 `mpv parse gate: resolved=true`，无 ICCE。

---

## 15. Node.js 运行时裁剪（方案 A：`libnode.so` 126.8MB → 85.5MB）

- **背景**：`@fellow99/node-runtime` 自带 `libnode.so` 126,809,264 B、导出 114,601 个符号（V8/Node 内部 C++ 全量导出），是 HAP 体积最大单项。
- **方案 A 做法**（fork `Wyf841015/ohos-node-runtime`，分支 `trim-plan-a`，`scripts/build-node-ohos.sh` + `.github/workflows/build-libnode.yml`）：
  - 只构建 `libnode` 目标（`make -C out BUILDTYPE=Release libnode`），不再连带编译 `node_mksnapshot` 之外的其它目标；
  - `CONFIGURE_ARGS` 增加 `--without-npm --without-corepack`；
  - 编译加 `-ffunction-sections -fdata-sections`，链接加 version-script（`scripts/libnode-exports.map`）只导出 `node::Start`、`uv_default_loop/uv_async_init/uv_async_send/uv_stop`、全部 `napi_*`/`node_api_*`，并配合 `--gc-sections` 回收未引用代码；`-u` 显式保留 5 个宿主符号防止被 GC 掉。
- **ABI 坑（必记）**：首版在 CI 跑通后，产物未定义符号是 `std::__h`（`St3__h`），而 HAP 内现有 `libc++_shared.so`（node-runtime / mpv / jre / ijk 四份）全部只导出 `std::__n1`（`St4__n1`）→ `dlopen` 必失败。根因：编译器默认用 LLVM 包内 upstream libc++ 头，`_LIBCPP_ABI_NAMESPACE` 未定义；而 OHOS NDK 在 `libcxx-ndk/.../include/libcxx-ohos/include/c++/v1/__config_site` 定义 `_LIBCPP_ABI_NAMESPACE __n1`。修复：`build-node-ohos.sh` 定位该 overlay 目录并仅对交叉 `CC/CXX` 追加 `-isystem ${LIBCXX_OHOS_INC}`（不能用 `-nostdinc++`，overlay 只有 `__config`/`__config_site`，其余头仍来自工具链；host gcc 不受影响）。fork commit `187d1cf3db`。
- **产物校验**（`verify-libnode.py` + `llvm-nm/readelf`）：85,453,440 B，SHA256 `f42d05a3716605447dd7e26a8e00642551a2bac39e42850af3c39dcdf1d3f4ee`；ET_DYN / AArch64 / stripped / 无 PT_INTERP；`NEEDED` 仅 `libc++_shared.so`、`libc.so`；SONAME `libnode.so.137`；导出 161（5 宿主符号齐全、`napi_*` 156）；未定义符号 `__h=0`、`__n1=159`；对 HAP 现有 `libc++_shared.so` + OHOS `libc.so` 未解析 0（对 jre 版 libc++ 也为 0）。
- **静态依赖核查**：HAP 内唯一使用 `libnode.so` 的原生库是 `libcatvod_node_napi.so`（`dlopen("libnode.so")` + `dlsym`），其字符串引用的符号只有 `_ZN4node5StartEiPPc` 与 `uv_default_loop/uv_async_init/uv_async_send/uv_stop`，全部在新导出表内；无其它库 `NEEDED libnode.so`。
- **真机验证**：
  - 探针构建（`verify/nodetest_snippet.js` 追加进 `catvod_fetch_polyfill.js` 并 `gen-catvod-polyfill.js`）：`startNode mode=jit jitless=0`、`startNode err=` 空；输出 `node=24.2.0 v8=13.6.233.10-node.17 icu=77.1 unicode=16.0 modules=137`，T1–T15（Intl 日期/数字/货币/排序/NFKC/Emoji 正则/tr 大小写/ListFormat/RelativeTimeFormat/PluralRules/时区/Buffer 等）全正常，`WASM`、`crypto sha256+hmac`、`zlib gzip`、`worker_threads/https/fs/promises` 均 ok。
  - **注意**：探针脚本结尾 `process.exit(0)` 在鸿蒙 appspawn 下会触发 `APPSPAWN: Unexpected call: exit(0)` → SIGABRT 闪退（`reason=Cpp Crash`），是探针自身行为而非库问题；正式版已去除探针。
  - 正式版（非探针）切换猫源：`startNode err=` 空、`restoreJvmSignals: restored=5`、`full-config raw=20083 sites=97`、`loadHomeContent sourceKey=nodejs_douban sortList=7 videoList=18`，首页/搜索/详情请求经 127.0.0.1:18988 正常服务，进程稳定无崩溃。
- **入库与分发**：`oh_modules/` 不入库，`oh-package.json5` 的 `hooks.postInstall` 依次执行 `patch-node-device-types.js` 与 `scripts/fetch-node-runtime.js`；后者从 fork Release `v24.2.0-ohos-arm64` 下载 `libnode-arm64.so`（18.7s），校验大小 85,453,440 与 SHA256 后替换 HAR 内 `libs/arm64-v8a/libnode.so`；已是裁剪版则跳过；失败告警并保留原包（`--required` 可改为失败退出）；`NODE_RUNTIME_LIB` 支持离线替换；不触碰 `libc++_shared.so`。
- **本地复现（WSL2 Ubuntu-24.04，可选）**：LLVM-19 工具链 + API 26 sysroot + `libcxx-ndk`（`lib++.so` `patchelf --set-soname libc++_shared.so`）+ Node v24.2.0 源码解压到 `/root/ohos-build`，`./scripts/build-node-ohos.sh 24.2.0 arm64 /root/ohos-build/llvm-19/llvm /root/ohos-build/node-v24.2.0 /root/ohos-build/dist 5`（ccache）；同为 85,453,440 B 级别产物，用于离线重编/核对 CI。

---

## 16. HAP 体积优化：Release 压缩原生库 + 重压 python312.zip（282.9 MiB → 122.1 MiB）

- **现状（优化前 debug 包）**：signed 296,604,419 B（282.9 MiB），640 个条目全部 ZIP STORED 未压缩；含 `ets/sourceMaps.map` 4.46 MB；大项 `libnode.so` 85.45 MB、`jre/lib/modules` 39.10 MB、`libmpv.so` 33.85 MB、`libjvm.so` 17.86 MB、`libavcodec.so` 11.98 MB、`lmw-classes.jar` 11.40 MB、`python312.zip` 10.19 MB、`ets/modules.abc` 9.32 MB 等；无重复文件。
- **优化开关**：
  - `entry/src/main/module.json5`：`"compressNativeLibs": true`（与 `extractNativeLibs: true` 并存，安装时解压）；
  - `hvigor/hvigor-config.json5`：`"properties": { "ohos.pack.compressLevel": "ultimate" }`（fast=1 / standard=5 / ultimate=9，需 API≥12）；
  - 构建命令加 `-p buildMode=release`：去掉 sourceMaps、`ets/modules.abc` 9.32→5.39 MiB，并启用 `obfuscation-rules.txt` 混淆。
- **结果**：signed **135,767,684 B（129.5 MiB）**、unsigned 135,309,300 B（129.0 MiB），较优化前 -52.8%；66 个 `.so` 变 deflate（`libnode.so` 85.45 MB→30.63 MB，`jre/lib/modules` 39.10→17.4 MB，`libmpv.so` 33.85→15.5 MB，`libjvm.so` 17.86→5.5 MB）；`ets/modules.abc`、`lmw-classes.jar`、`python312.zip`、resources 下多数 jar 仍 STORED。安装 `hdc install -r` 约 9.5 s。
- **第二阶段：重压 `python312.zip`（129.5 → 122.1 MiB）**：
  - 根因：`entry/src/main/resources/rawfile/python/lib/python3.12/python312.zip` 内 1254 条目全部 `ZIP_STORED`（10,688,871 B 全是明文标准库），而 rawfile 在 HAP 中本身也是 STORED，等于 10 MB 原样进包。
  - 做法：用 Python `zipfile` 逐条读原条目（保留文件名顺序、`date_time`/`external_attr`/`create_system`/`extra`），目录项仍 STORED、文件改 `ZIP_DEFLATED` level=9 重写；**逐条内容与 CRC 完全一致**（1254/1254 无差异）。产物 **2,993,666 B**（-7,695,205 B ≈ 7.34 MiB），直接替换入库（无额外构建脚本，离线/CI 行为一致）。
  - 运行时兼容：`PythonRuntime.extractRawZip` 把 zip 整体释放到沙箱后作为 `PYTHONPATH` 交给 zipimport；CPython zipimport 原生支持 DEFLATE（需 `zlib` C 扩展，`libs/arm64-v8a/zlib.cpython-312-aarch64-linux-gnu.so` 已在 `PYTHONPATH` 尾部）。且释放带内容 SHA256 标记，升级安装后自动重写沙箱旧 zip。
  - **结果**：signed **128,070,942 B（122.1 MiB）**、unsigned 127,614,455 B（121.7 MiB），较优化前 debug 包 -56.8%，较第一阶段再省 7.34 MiB。
  - **仍可压空间（已实测，基本见底）**：`entry/src/main/resources/resfile/jvm-host/lib/*.jar`（`lmw-classes.jar`/`kotlin-stdlib.jar`/`rhino-1.7.13.jar`/`okhttp.jar` 等）外层虽 STORED，但内层条目**已全部 deflate**，重压收益≈0；`ets/modules.abc` 无法在打包前预压。结论：HAP 内层可优化空间已耗尽，无需再折腾。
- **真机验证（重压 python312.zip）**：`hdc install -r` 升级安装 → `aa start ... --ps poc python` 进 `PythonTestPage` 自动跑 PoC，沙箱 `python312.zip` 已更新为 2,993,666 B；结果全绿：`Py_Initialize 成功`、`version=3.12.15`、stdlib `json`/`re`、`ssl=OpenSSL 3.0.15`、`https=200`、`requests=2.34.2`、并发隔离/异常隔离/3 路重叠 502→508ms/5 路受 3 并发约束 1020ms 全过，`PySpider 全方法自测`（home/category/detail/search/play）全部返回正常。
- **Release 混淆坑（务必同步维护 `entry/obfuscation-rules.txt`）**：本次首次在真机验证 release 构建，暴露以下问题（与压缩无关）：
  1. **NAPI 导出名漏 keep**：`obfuscation-rules.txt` 的 `-keep-global-name`/`-keep-property-name` 名单是手写的，新加的 native 导出未补 → release 下调用变成 `TypeError: n88/c415 is not callable`。本次补齐 `libmem_napi.so`（`getSysMem`/`readProcMeminfo`，MemoryGuard 曾整体失效）、`jvm_napi.cpp` 8 个新导出（`dumpThreadsAsync`/`fixJarUtf8`/`jvmStats`/`npeProbeAsync`/`resetSpiderCaches`/`signalBridgeStats`/`trimJvmCaches`/`utf8ProbeAsync`）、`torrent_napi.cpp` 全部 20 个导出（磁力功能曾全挂）。**新增 native 导出时必须同步两个 keep 列表**，可用「扫描 `entry/src/main/cpp/*.{c,cpp}` 中 descriptor 的 `{"name",` 与 rules 求差集」的方式自查。
  2. **持久化 JSON 字段被混淆**：`RichMediaMeta` 磁盘缓存（`rich_meta_cache_*`，`JSON.stringify(meta)` 落盘、`JSON.parse as RichMediaMeta` 读回）字段名被混淆后与旧版本（debug 或不同 release 映射）缓存键不一致，旧缓存读回全是 `undefined`，详情页 `metaHeroPoster` → `for (const p of meta.posters)` 抛 `TypeError: Cannot read property Symbol(Symbol.iterator) of undefined` 导致 `PROCESS_KILL JS_ERROR`。修复：把 `RichMediaMeta`/`RichCast`/`RichCompany`/`RichSimilar`/`RichParental` 的字段全部加入 `-keep-property-name`（同时保证跨版本缓存兼容），并在 `loadDiskCache` 校验 `title`/`posters`/`genres` 类型，异常缓存直接丢弃。
  3. **`verify_hap.py` 签名校验**：新版签名是中央目录前的 `<hap sign block>` 签名块而非 `META-INF/*.cer|p7b|sf` 条目，已改为检测签名块标记（官方 `hap-sign-tool.jar verify-app` 校验 success）。
  4. **Want 字符串属性名被混淆**：`EntryAbility` 用 `want.parameters?.['key']` 读取启动参数；`-enable-string-property-obfuscation` 会把 `'poc'`/`'searchKeyword'`/`'playerParams'` 等字面量键名改写成随机名，而 `aa start` / `wantAgent` 传入的 Want 仍是原键名，导致 **Release 下读取全为 `undefined`**：`--ps poc python` 进不了测试页、mpv 失败页「搜索」冷启动不跳搜索页、「用系统内核播放」冷启动不生效。修复：把这三个键加入 `-keep-property-name`。**新增 `want.parameters` 字符串键时必须同步 keep**（验证方式：`hdc shell aa start -a EntryAbility -b com.wyf.tvbox --ps searchKeyword 测试` 应直接进搜索页并填入关键词）。
  5. **备份/恢复 JSON 协议字段被混淆**：`BackupService.exportBackup()` 直接 `JSON.stringify(payload)`，`importBackup()` 按规范字段名读取。Release 混淆把未保留的协议字段改写成短名（旧备份实证：`createdAt→e69`、`netDrive→f359`、`base64→e359`，**且混淆名随构建变化**——同一份 rules 新构建又变成 `x358`/`w358`，不能只靠旧名兜底）：新版本恢复旧备份时 `base64` 读空 → 71 个本地文件全部跳过（海阔规则 `hiker/rules/*`、本地 py 源 `localpkg/files/*.py`、本地包 `localpkg/pkgs/...` 全未落盘）→ 海阔源、本地包 6 条 tvbox 线路、3 条 py 线路全丢；`netDrive` 也丢失。修复：①`obfuscation-rules.txt` 新增备份/恢复协议 keep 段（`app/createdAt/preferences/pan/biliCookie/netDrive/history/collect/files/path/base64/size/kind/credentials/alistBase/alistToken/alistPassword/webdav*/vodId/sourceKey/pic/epName/epIndex/flag/updateTime/position/watchedEps/epProgress/epUrl/playerEngine`）；②`importBackup` 增加结构化兜底 `pickBackupFileBase64`（取除 `path`/`size` 外最长字符串字段）、`pickBackupFileEntries`、`pickNetDriveConfig`（识别含 `alistBase`/`webdavBase` 的对象），兼容历史备份；③恢复结束日志带计数：`importBackup done total=385 files=71 restoredFiles=71 failedFiles=0`。
  6. **`isSafeBackupRelPath` 对整条路径跑字符集正则导致全部文件被跳过**：该函数已按 `/` 分段判空段/`.`/`..`，但末尾 `return /^[A-Za-z0-9._\u4e00-\u9fa5-]+$/.test(rel)` 却对含 `/` 的整条相对路径整体测试，`/` 不在字符集内 → **所有带目录的备份文件（=全部）永远非法**，与上面字段混淆叠加造成「恢复后本地源/海阔规则全消失」。修复：字符集正则移入分段循环逐段校验 `seg`。真机验证：`restoredFiles=71 failedFiles=0`，71 个文件大小与备份逐一一致。
  7. **恢复后设置页用旧内存线路列表覆写 `config_lines_v1`**：`SettingsPage.afterBackupRestore()` 原先只读 `config_url` 直接 `loadConfig(url)`；设置页内存 `configLines` 仍是恢复前旧值，`loadConfig` 成功分支 `saveHistory(successUrl)` 用旧列表重建并 `saveConfigLines(out)` → 刚恢复的 13 条线路被覆写成 3 条，`config_url` 退回旧值、`hiker_rules_enabled` 被改 `false`。修复：先 `await this.loadData()` 按恢复后的存储重载内存态；若 `getActiveLineKind()===LINE_KIND_HIKER` 且有 `active_hiker_key_v1` 则 `activateHikerLine(key)`，否则 `loadConfig(url, getActiveLineKind()===LINE_KIND_CATVOD ? LINE_KIND_CATVOD : '')`。真机验证：恢复后 `config_lines_v1` 13 条完整、`config_url` 猫源 `.js.md5`、`hiker_rules_enabled=true`、`config_json` 97 个 site。
  - 真机端到端验证方法：`hdc` 无写应用沙箱权限（`uid=2000` 写 `data/app/el2/100/base/...` 与 `hdc shell -b` 均 Permission denied），临时在 `EntryAbility.onWindowStageCreate` 用 `--ps poc copybackup` 钩子经本机 `python -m http.server` + `hdc rport tcp:18080 tcp:18080` 让应用自己下载 `/data/local/tmp/tvbox_backup_*.json` 到 `filesDir/backup/`（应用进程看不到 `/data/local/tmp`，直接 `copyFileSync` 报 `No such file or directory`），再从设置-备份-本地还原走真实 UI 流程；验证完该钩子已回退。
  - **结论（2027-01 全量排查后）：Release 关闭 ArkGuard 混淆，仅保留 `-compact` / `-remove-log`**。审计发现属性混淆 + 字符串属性混淆还会静默改写大量跨边界字段：`obj['key']` 形式的动态键 154 个（`tvDeviceId→d114`、`RSP_CODE→m123`、`quark_cookie.txt→m425`、`credits→a444`、`poster_path→y379`、`content-range`、本地代理 `do/hls/ct/siteKey/bodyBase64`、海阔 `class_name/col_type/sdetail_col_type/searchFind`、IJK `codec_type/codec_name` 等），以及 `JSON.parse(...) as T` 类型字段（`DoubanResp.subjects→w379`、`Magnet*Result.hasMeta→z95`、`SysMemJson.totalram→h413`、`OpenSubtitleItem.*`、`SubShareItem.chs→g457`、`DohResponse.Status→m308` 等），且清单外的字段会随每次构建改名，白名单无法穷尽。而体积收益几乎为零：实测 signed HAP / `ets/modules.abc`：全混淆 128,075,770 B / 5,658,196 B；仅关属性混淆 128,095,358 B / 5,679,952 B；完全不混淆 128,129,844 B / 5,710,996 B（全关仅 +54.1 KB / +52.8 KB，HAP +0.04%）。HAP 压缩（`compressNativeLibs`、`compressLevel=ultimate`、`python312.zip` 重压）独立于 ArkGuard，不受影响。若日后必须重开混淆：从 git 历史恢复 `obfuscation-rules.txt` 白名单并做完整回归（至少：备份恢复、网盘、豆瓣/TMDB、字幕、磁力、IJK/MPV、海阔规则、本地代理）。
- **真机验证（release + 压缩）**：安装启动正常；MemoryGuard 读到内存（`当前可用 2199 MB / 总计 11592 MB`）；猫源 Node 同进程启动（`node.log` pid 与应用一致、正常处理 `Route POST` 请求、首页「豆瓣|首页」推荐/热门电影加载成功）；详情页可进入不崩；JVM 线程转储正常。另注意：如遇 `JVM 调用排队超时(6s)` 伴随线程栈停在 okhttp 读响应头，属源站/网络慢并非 release 问题。

---

## 17. 详情页点击播放立即跳转、解析后置到播放页

- **问题**：部分源 `playerContent` 解析慢（JVM 调用排队/网盘令牌/解析接口，可达数秒~22s）。旧 `DetailPage.goPlayer` 在跳转前 `await resolvePlaybackEntry(...)`，期间详情页无任何变化，用户以为没点中而重复点击，造成重复 push / 重复拉起播放器。
- **方案**：详情页不再阻塞解析，点击后立即进入播放页，解析与加载状态由播放页承担；详情页仅同步处理「确定不需要网络解析」的分支。
  - `DetailPage.goPlayer` 删除 `resolvePlaybackEntry`（及 `ResolvedPlaybackEntry`）：原始 `ep.url` 本身是磁力（`magnet:?` / `copy://magnet:?`）仍走 `prepareForPlayback` 进度（元数据冷启动要 1~2 分钟，需可取消进度，保留在详情页等待）；其余直接按 `resolvePlayerEngine(ep.url)` 路由后立即跳转。
  - `MpvPlayerPage` / `IJKPlayerPage` / `PlayerPage` 原本就支持 `resolved=false` 时页内解析：跳转时统一传 `resolved: false` + 原始 `ep.url`。`PlayerPage` 传 `directUrl: ''` 由其 `loadPlayUrl` 解析；`MpvPlayerPage` 在 `resolved !== true` 时调用 `getPlayContentWithPrefetch` 并显示缓冲浮层。
  - **IJK 特别注意**：`IJKPlayerPage.resolveIjkSourceUrl` 原逻辑 `needSourceParse && !isDirect` 会跳过 http(s) 原始地址的源解析，但详情页的 `ep.url` 即使形如 http 也可能是仍需 `playerContent` 换直链的落地页。新增 `forceSourceParse` 启动参数（`IjkLaunchHelper.IjkLaunchParams` → `IjkPlayerParams`），详情页入口传 `true`，保证与旧版「详情页先解析」一致；其它入口（历史续播等）默认 `false` 不受影响。
  - **预取与去重**：跳转前调用 `SourceViewModel.prefetchPlayContent(sourceKey, flag, url)`，播放页 `getPlayContentWithPrefetch` 复用同一个 pending Promise，解析与页面跳转并行且只请求一次源。手机端 mpv 走应用内路由（同 JS 运行时）可复用预取；平板/2in1 的 `:mpv` 独立进程取不到本进程静态预取，因此 `DetailPage` 用 `useInAppMpvRoute()` 判断，仅手机端预取，避免独立进程场景双倍请求源站。
  - **防重复点击**：`DetailPage` 用 `playerLaunching`（原 `mpvLaunching`）统一覆盖 mpv / ijk / 系统 / 听书分支：点击即占位、1.5s 自动释放、跳转失败立即释放、返回详情页 `onPageShow` 复位。
  - **磁力兜底**：源解析返回的磁力不再在详情页预判；`MpvPlayerPage` 解析结果若是 `magnet:?` 改为交给 `openMedia` 的内置磁力引擎边下边播（原先是只弹复制框）。
  - **友好提示**：解析阶段 mpv/ijk 缓冲浮层文案显示「正在解析播放地址…」（新增 `@Local parsingSource`），解析完成/失败即恢复「缓存中…」；系统播放器 `PlayerPage` 加载浮层在 `loading` 且未进入 bufferingHint 时显示「正在加载…」。
- **真机验证（设备 4DT0224C18033421，release+压缩包 135,767,276 B）**：
  - 详情页（花卷|4K《无名之辈：意义非凡》）点「播放」：1s 内已进入 mpv 播放页并显示「正在解析播放地址…」+「正在启动 mpv…」，~8s 后正常起播（00:10 / 2:12:21）；返回详情页点「继续播放」再次点击同样立即跳转并续播（00:44），确认 `playerLaunching` 已复位；
  - 默认内核切 `ijk 内核` 重复上述操作：进入 ijk 页显示「缓存中…」，~9s 后正常播放（00:57 / 2:12:38），确认 `forceSourceParse` 下 http 落地页仍会调用源解析；
  - 默认内核切 `系统内核` 重复：1.2s 进入系统播放页并显示「正在加载…」，随后正常播放（00:11 / 01:46）；验证后已把默认播放器恢复为 `mpv 内核`；
  - 三个内核全程同一进程（pid 不变），无 JS 崩溃/无重复 push。
- **已知取舍**：源 `playerContent` 返回磁力但 `ep.url` 非磁力的极端场景，ijk/系统内核由播放页的复制/磁力提示兜底（mpv 已自动走内置磁力引擎）；如后续需要，可在播放页统一接入 `prepareForPlayback` 进度 UI。

---

## 18. 在线源更新每次启动误弹「在线源有更新」/ 感觉更新未持久化

- **现象**：用户反馈在线源更新后似乎没有持久化，每次重启仍弹出「在线源有更新」。实测并非 `loadConfigs` 写入失败，而是检测逻辑恒判有更新。
- **根因：`config_json` 存在两种历史写入格式，检测时与远端归一化结果直接比对**
  - `ApiConfig.loadConfig(url)`（切换线路、设置页加载、备份恢复后重载等单地址路径）：单配置源直接把远端解析结果 `JSON.stringify(checkRoot)` 原样写入 `config_json`（例如 aowu 原始 key 集 `spider/logo/danmaku/wallpaper/sites/lives/parses/doh/rules`，13798 B；aiwex 16653 B）。
  - `ApiConfig.loadConfigs(urls)`（在线源更新/多地址路径）：先 `mergeConfigObjs(objs)` 再序列化写入（统一补齐 `jarCache/homepage/lives/parses/flags/hosts/ads/rules`，并为缺失 `jar` 的 site 注入配置级 `spider`，重复 key 改 `key#2`，如 aiwex 合并后 28688 B）。
  - `checkConfigUpdate()` 拉远端后用 `mergeConfigObjs` 合并再算稳定指纹，而本地直接对 `config_json` 原始文本算指纹 → 只要最近一次是 `loadConfig` 写入，同一份配置两种格式的字段集合/结构不同，指纹必不相等，恒判 `hasUpdate=1`：`checkConfigUpdate: urls=1 hasUpdate=1 local=431488c11f remote=0c6356d10c`（aowu），重启即弹窗；点「更新后加载」后 `loadConfigs` 把本地改成合并格式，下次启动 `hasUpdate=0`（`local=remote=26ce5aaec2`）；一旦再切线路/重载走 `loadConfig`，旧格式写回，弹窗复现 → 用户体感「更新没保存、总弹框」。
- **修复**：
  1. `ApiConfig.checkConfigUpdate()` 在比对前把本地 `JSON.parse(localJson)` 按同一套 `mergeConfigObjs([localParsed])` 归一化（数组形式保持原样），再与远端 `remoteMerged` 比较 `stableConfigString` 指纹。对已经是合并格式的本地配置是幂等的，兼容旧数据和备份恢复的配置；两条写入路径与 `config_json` 落盘格式保持不变。
  2. `HomePage` 新增 `@StorageLink('onlineConfigUpdatedSeq') @Watch('onOnlineConfigUpdated')`：首页启动弹窗点「更新后加载」成功或设置页手动更新应用后，立即（不等 `onPageShow`）清空旧首页数据并按新配置 `loadHomeWithRuntimeGate()`，同步 `lastOnlineConfigSeq` 避免从设置页返回时重复重载。`OnlineSourceUpdate` 成功分支原已递增 `onlineConfigUpdatedSeq`，无需改动。
- **真机验证（设备 4DT0224C18033421）**：
  - 复现态设备 `config_url=https://9763.kstore.vip/aowu.json`、`config_json` 为 `loadConfig` 写入的原始格式 13798 B → 安装新包冷启动：`checkConfigUpdate: urls=1 hasUpdate=0 local=0c6356d10c remote=0c6356d10c`，界面无「在线源有更新」弹窗，首页正常加载「为你推荐」。
  - 设置页 → 播放源 → 检查在线源更新：日志 `hasUpdate=0`，无弹窗。
  - 通过线路面板切到 aiwex（`loadConfig` 写入原始格式 16653 B）后重启：`checkConfigUpdate: urls=1 hasUpdate=0 local=26ce5aaec2 remote=26ce5aaec2`，无弹窗。注意 `checkConfigUpdate` 在首页首次内容加载完成后才发起，若首页源较慢（aiwex 本次约 16 s）日志会相应延后出现。
  - 验证后已切回 aowu 线路恢复设备原状态；`verify_hap.py` 9 PASS。
