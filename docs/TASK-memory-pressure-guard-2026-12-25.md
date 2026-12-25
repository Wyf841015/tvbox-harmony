# 任务单：启动时检查系统内存压力并提示（Memory Guard）

- 日期：2026-12-25
- 项目：`D:\HarmonyOS\Workspace\tvbox-harmony`（com.wyf.tvbox，0.10.1）
- 交付对象：另一个实现 Agent
- 约束：只做本任务，不要顺手改 JVM 启动逻辑 / 运行模式判定 / 签名与权限

---

## 1. 一句话目标

应用冷启动时先读取系统可用内存，若低于阈值，在启动早期弹出提示：

> 应用可用内存过低，可能导致闪退，建议清理内存后再次打开。

用户关闭提示后仍可继续使用（不强制退出、不自动重启）。

---

## 2. 背景（为什么做）

2026-12-25 真机排查结论（设备 `4DT0224C18033421`）：

- 11:36:42 起设备处于高内存压力窗口（Swap 12.6GB 已换出约 6.5GB，MemFree≈480MB，
  11:41:44 系统批量杀后台 `killId=1008`，11:37:02 `memmgrservice: RecoverAvailBuffer cur=2095 <= buf=2100`）。
- 此时 `JNI_CreateJavaVM` 在 HotSpot 初始化阶段 `mprotect(PROT_EXEC)` 失败，stderr 输出：
  `Failed to mark memory page as executable - check if grsecurity/PaX is enabled`，
  JVM 内部直接 `exit(1)`，进程被 appspawn 记为 `exit with code:1`，**闪退且无任何提示**。
- 该失败不走 `vfprintf/exit` 钩子（当时 `jvm_vfprintf.log` 为 0 字节），也不产生信号，
  `jvm_napi.cpp` 里的 `sigsetjmp` 守卫接不住 → `JvmBoot.ets` 的失败回落/提示逻辑根本没机会执行。
- 用户划掉微信释放内存后（11:50:26~28），同样的包、同样的 `jvm_run_mode=interp` 在 11:50:37 正常启动成功。

因此：**在创建 JVM 之前先把“内存过低”告知用户**，是当前唯一能在闪退发生前给用户可行动提示的位置。
（根因修复另立任务，本任务不做。）

---

## 3. 需求细化

| 编号 | 需求 | 说明 |
|---|---|---|
| R1 | 冷启动检查 | 每次进程冷启动只检查一次，切后台回前台不重复检查、不重复弹 |
| R2 | 阈值判定 | 系统可用内存（或压力指标）低于阈值即判定为“压力高” |
| R3 | 提示弹窗 | 文案固定：`应用可用内存过低，可能导致闪退，建议清理内存后再次打开。` |
| R4 | 不阻断 | 弹窗只有一个确认动作「知道了」，关闭后继续正常启动（含 JVM 启动） |
| R5 | 检查早于 JVM | 必须在 `JNI_CreateJavaVM` 之前完成判定并展示提示（JVM 启动本身就可能闪退） |
| R6 | 读取失败不误报 | 拿不到内存数据时 fail-open：不弹窗，只打日志 |
| R7 | 可观测 | hilog 输出一条 `[MemoryGuard]` 诊断行，便于真机核对数值 |
| R8 | 不新增权限/依赖 | 不改 `module.json5` 权限、不改签名 profile、不引三方库 |

---

## 4. 现状代码定位（已核实）

| 文件 | 位置 | 作用 |
|---|---|---|
| `entry/src/main/ets/entryability/EntryAbility.ets` | L69-102 `onCreate` → `bootstrapNativeAfterConfig` → `bootJvmAsync(this.context, 1500)` | JVM 预启动入口（仅在已有本地配置时） |
| `entry/src/main/ets/pages/HomePage.ets` | L331-364 `aboutToAppear`；L366-469 启动门 `showBootGateChoice` / `showBootGateDetection`；L472-490 `afterBootGate`；多处 `bootJvmAsync(..., 0)` | 首次运行弹窗、JVM 启动门、进入首页 |
| `entry/src/main/ets/utils/LaunchNotice.ets` | L14-58 `showLaunchNotices`（`launchNoticeShowing` 串行锁） | 版权声明 / 版本更新弹窗，**已有并发弹窗闪退教训** |
| `entry/src/main/ets/utils/NoticeDialog.ets` | L174-192 `openNoticeDialog(uiContext, title, body, onDone)` | 通用说明弹窗（`ComponentContent` + `promptAction.openCustomDialogWithController`） |
| `entry/src/main/ets/utils/SearchCapacity.ets` | L1-25 注释 | 说明 HarmonyOS NEXT 沙箱拦 `/proc/cpuinfo`、`/sys/...`，`/proc` 读取不可假定可用 |
| `entry/src/main/ets/api/JvmBoot.ets` | 全文 | JVM 启动/模式判定（**本任务不改**） |
| `entry/src/main/cpp/CMakeLists.txt` | 各 `add_library(..._napi SHARED ...)` | 现有 NAPI：`qjs_napi`、`jvm_napi`、`dexvm_napi`、`catvod_node_napi`、`python_napi` |
| `entry/src/main/ets/utils/PreferencesUtil.ets` | `get / put / getSync / getBool / putBool` | 既有偏好读写（本任务一般不需要落盘） |

> 注意：现有 `jvm_napi.cpp` 的 JVM 相关代码一律不要动；如需 native 读数，新增独立 NAPI 或新增导出函数，并同步 `CMakeLists.txt` 与 ArkTS 侧 `import`。

---

## 5. 实现方案

### 5.1 数据来源（按优先级，必须真机验证）

1. **首选：读 `/proc/meminfo`**
   - 用 `@kit.CoreFileKit` 的 `fileIo` 读取文本，解析 `MemAvailable:`、`MemTotal:`、`MemFree:`、`SwapTotal:`、`SwapFree:`（单位 kB）。
   - **必须真机验证应用沙箱是否可读**：`SearchCapacity.ets` 注释显示 `/proc/cpuinfo` 已被拦；若 `/proc/meminfo` 同样 `EACCES/ENOENT`，立即走 2。
2. **备选：native `sysinfo(2)`**
   - 新增一个极小 NAPI（例如 `entry/src/main/cpp/mem_napi.cpp`，导出 `getSysMem()` 返回 JSON 字符串或对象：
     `{"ok":true,"totalram":bytes,"freeram":bytes,"bufferram":bytes,"totalswap":bytes,"freeswap":bytes}`），
     内部 `#include <sys/sysinfo.h>` 调 `sysinfo(&info)`，按 `mem_unit` 换算字节。
   - 在 `CMakeLists.txt` 仿照现有 `*_napi` 写法 `add_library(mem_napi SHARED mem_napi.cpp)`、链接 `libace_napi.z.so`、设置 `PREFIX "lib" SUFFIX ".so"`。
   - **口径差异**：`sysinfo.freeram` 不含可回收 page cache，数值远小于 `MemAvailable`，阈值需单独标定（见 5.2）。
3. **仅作诊断，不作判据**：`@kit.PerformanceAnalysisKit` 的 `hidebug.getAppMemoryLimit()` / `getAppVMMemoryInfo()`（SDK 已确认存在，但只反映本进程，不是系统可用内存）。
4. 结论：SDK 没有“系统可用内存”官方 ArkTS 接口（已检索 `@ohos.hidebug.d.ts` 确认），所以 1/2 是唯一路径，实现者需在真机上确认哪条可用并把结果写进代码注释。

### 5.2 阈值（写成具名常量，集中放 `MemoryGuard.ets` 顶部，便于调参）

- 主判据（有 `MemAvailable` 时）：
  - `MemAvailable < 1200 MB` → 压力高
  - 或 `MemAvailable < MemTotal * 0.12` → 压力高
  - 两条取「或」；阈值常量命名如 `MEM_AVAIL_WARN_MB = 1200`、`MEM_AVAIL_WARN_RATIO = 0.12`
- 辅判据：`SwapFree < SwapTotal * 0.10`（swap 接近耗尽）→ 压力高
- 仅有 `sysinfo` 时（无 MemAvailable）：
  - `freeram + bufferram < MemTotal * 0.08` → 压力高
  - 或 `freeswap < totalswap * 0.10` → 压力高
- 参考基线（本机 2026-12-25 11:57 实测）：`MemTotal≈11.6GB`、`MemAvailable≈2.7GB`、`MemFree≈0.5GB`、
  `SwapTotal≈12.6GB`、`SwapFree≈6.1GB`（正常态）；故障窗口 `MemFree≈0.48GB` 且 memmgr 报可用贴底。
- 常量旁必须写注释说明“依据 2026-12-25 排查数据标定，可按真机表现调整”。

### 5.3 检测与展示时机（关键：串行化，避免并发弹窗闪退）

现状启动链路（冷启动）：

```
EntryAbility.onCreate
  └─ bootstrapNativeAfterConfig()   // 读 config_json 非空才继续
       └─ bootJvmAsync(context, 1500)   // 1.5s 后创建 JVM（可能闪退点）
HomePage.aboutToAppear
  ├─ getRecordedJvmMode() > 0 → bootJvmAsync(ctx, 0) + waitJvmBoot()
  └─ == '' → showBootGateChoice()   // 首次运行弹窗（全屏遮罩式）
afterBootGate()
  └─ initApp() + showLaunchNotices()  // 版权/版本弹窗（ComponentContent）
```

推荐接法（实现者可微调，但必须满足 R1/R5/R7 且不与其它弹窗并发）：

1. 新增 `utils/MemoryGuard.ets`：
   - `export class MemoryPressureInfo { ok: boolean; level: string; /* normal|high */ memTotalMb: number; memAvailableMb: number; swapTotalMb: number; swapFreeMb: number; source: string; raw: string; }`
   - `export async function checkMemoryPressure(): Promise<MemoryPressureInfo>`（纯查询 + 计算，不弹窗）
   - `export function shouldWarnMemory(info: MemoryPressureInfo): boolean`
   - `export function showMemoryPressureDialog(uiContext: UIContext, info: MemoryPressureInfo, onDone?: () => void): void`
     - 复用 `openNoticeDialog(uiContext, '内存不足提醒', 文案, onDone)` 或自建 `ComponentContent` 弹窗（风格对齐现有玻璃态卡片）；
     - 正文固定：`应用可用内存过低，可能导致闪退，建议清理内存后再次打开。`
     - 可附一行小字诊断：`当前可用 812 MB / 总计 11592 MB`（便于用户反馈）
     - `autoCancel: false`；单按钮「知道了」
2. 在 `EntryAbility.bootstrapNativeAfterConfig()` 里、调用 `bootJvmAsync` **之前**：
   - `const info = await checkMemoryPressure();`
   - `hilog.info(0x0001, 'MemoryGuard', '[MemoryGuard] avail=%{public}dMB total=%{public}dMB swapFree=%{public}dMB level=%{public}s source=%{public}s', ...)`
   - 若 `shouldWarnMemory(info)`：把信息写入 `AppStorage.setOrCreate('memPressureInfo', info)` 与 `AppStorage.setOrCreate('memPressureWarnPending', true)`，**先不 bootJvmAsync**；由 HomePage 在启动门/首帧后负责展示，展示完成后再 `bootJvmAsync(ctx, 0)`。
   - 若不告警：照旧 `bootJvmAsync(this.context, 1500)`。
3. `HomePage`：
   - 在 `aboutToAppear` 最前面（启动门判断之前）或 `afterBootGate()` 中读取 `memPressureWarnPending`：
     - 若为 true：清标志 → `showMemoryPressureDialog(uiContext, info, () => { bootJvmAsync(ctx, 0); })`；
     - 与 `bootGateVisible`（首次运行选择模式）冲突时，**优先让内存提示先弹**，关闭后再进启动门/启动 JVM；或把内存提示放在 `afterBootGate` 的 `showLaunchNotices` 之前，保证同一时刻只有一个弹窗。
   - 每次进程启动仅一次（AppStorage 内存标志，不落盘）。
4. 不要改 `JvmBoot.ets` 的模式判定、`jvm_jit_pending`/`jvm_run_mode` 等逻辑。

### 5.4 日志与可观测

- tag：`MemoryGuard`，domain `0x0001`
- 每次启动一条：`[MemoryGuard] avail=..MB total=..MB swapFree=..MB level=high|normal warn=true|false source=procfs|sysinfo`
- 异常路径：`[MemoryGuard] read failed: <err>`（fail-open，不弹窗）

---

## 6. 交付物清单

| 文件 | 变更 |
|---|---|
| `entry/src/main/ets/utils/MemoryGuard.ets` | **新增**：读数（procfs/sysinfo）、阈值判定、弹窗 |
| `entry/src/main/ets/entryability/EntryAbility.ets` | 启动早期调用检查，按结果决定先提示还是直接启动 JVM |
| `entry/src/main/ets/pages/HomePage.ets` | 串行展示内存提示，关闭后继续启动门 / JVM / 启动提示 |
| `entry/src/main/cpp/mem_napi.cpp`（仅当 `/proc/meminfo` 不可读时需要） | **新增**：`sysinfo(2)` 封装 NAPI |
| `entry/src/main/cpp/CMakeLists.txt`（同上） | 注册 `mem_napi` |
| `entry/src/main/ets/utils/NoticeDialog.ets` | 如需新样式可扩展，但不要破坏 `openNoticeDialog` 既有行为 |

不新增权限、不改 `module.json5`、不改 `build-profile.json5`、不改 `jvm_napi.cpp` / `JvmBoot.ets`。

---

## 7. 验收标准

1. **正常态**（当前设备 MemAvailable≈2.7GB）：冷启动无内存弹窗，hilog 有 `[MemoryGuard] ... warn=false`，JVM 正常启动（`解释模式启动成功` 或 `JIT 启动成功`）。
2. **强制告警路径**：临时把阈值调高（例如 `MEM_AVAIL_WARN_MB = 999999`）重新编译安装：
   - 冷启动弹出「内存不足提醒」，正文与第 1 节文案完全一致；
   - 点「知道了」后正常进首页，JVM 启动成功；
   - 同一进程内切后台再回前台不再弹。
3. **首次安装场景**（清数据后首次启动）：内存提示与“选择运行模式”启动门、版权/版本弹窗**不叠加**、不并发，顺序合理、无闪退。
4. **fail-open**：模拟读不到内存（如临时让读数返回失败）：不弹窗、不崩，hilog 有 `read failed` 行。
5. **不回归**：JVM 两种模式启动、启动门、启动提示逻辑与改前一致；`hvigorw assembleHap` 通过；真机安装后冷启动 3 次无异常。
6. 阈值恢复为正常值后再复测第 1、3、5 条。

---

## 8. 风险与注意点

- `/proc/meminfo` 在 HarmonyOS NEXT 沙箱可能不可读（参考 `SearchCapacity.ets` 对 `/proc/cpuinfo` 的结论）→ 必须有 `sysinfo` 兜底，并在注释里记录真机实测结论。
- `sysinfo.freeram` 与 `MemAvailable` 口径不同，阈值不可混用（5.2 已分别给出）。
- 并发弹窗在部分机型会闪退（`LaunchNotice.ets` L17 注释）→ 内存提示必须与启动门、版权/版本弹窗串行。
- 低内存状态下弹窗本身要轻：不要加载图片、不要做大列表、不要在弹窗里做网络请求。
- ArkTS 严格模式：无 `any`、对象必须有类型、`@State` 字段显式初始化；遵循仓库现有代码风格（`hilog` + `0x0001` + `'Tag'`）。
- 本任务**不解决** JVM 初始化 `exit(1)` 导致闪退的根因（那是另一个任务：`JvmBoot` 回落逻辑、`variant` 未生效、守卫接不住 `exit(1)` 等）。

---

## 9. 附：本次排查关键日志（供理解背景）

```
12-25 11:36:42.601 53186 JSAPP   [JvmBoot] 启动 JIT 模式
12-25 11:36:42.683   584 APPSPAWN com.wyf.tvbox with pid 53186 exit with code:1
12-25 11:36:44.189 63999 JSAPP   [JvmBoot] 上次 JIT 启动未正常完成(进程曾退出)，改用解释模式
12-25 11:50:26~28  用户划掉微信（pid 34775，exit with code:0）
12-25 11:50:30.143   584 APPSPAWN com.wyf.tvbox with pid 6672 exit with code:1
12-25 11:50:37.273  6807 JSAPP   [JvmBoot] 解释模式启动成功
```

设备沙箱文件 `files/jvm_boot.log`（故障时）：

```
Error occurred during initialization of VM
Failed to mark memory page as executable - check if grsecurity/PaX is enabled
```
