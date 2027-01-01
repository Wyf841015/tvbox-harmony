/**
 * JvmBoot - 在 App 启动时懒启动内嵌 JVM（独立模块，无循环依赖）。
 *
 * 【为什么独立】之前 EntryAbility 直接 import JvmSpider 造成循环依赖
 * (EntryAbility→JvmSpider→Spider→ApiConfig→JvmSpider) → 启动闪退。
 * 本模块只 import libjvm_napi.so，不碰 Spider/ApiConfig，安全。
 *
 * 【启动时机】不在 onCreate 同步启动（启动期 JRE 环境未就绪 + jadx 的 VmAbort→_exit 会闪退），
 * 用 setTimeout 延后到首帧之后，且只启动一次（native 层 g_jvm 全局单例）。
 *
 * 【运行模式】首次运行由首页弹窗让用户选择 JIT / 解释模式；成功启动后才落盘
 * jvm_run_mode，之后启动按已记录模式自动初始化、不再弹窗。
 * 原自动探测代码保留在 bootJvmAutoDetect 中，默认不执行（AUTO_DETECT_ENABLED=false），
 * 以便后续调试启用。
 */
import jvm from 'libjvm_napi.so';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { syncPanCredentialsToJvm } from '../utils/PanCredentialBridge';
import { MpvPlayerHolder } from '../utils/MpvPlayerHolder';
import { getLocalProxyServer } from '../util/LocalProxyServer';
import { PreferencesUtil } from '../utils/PreferencesUtil';
import { waitMemoryGate, checkMemoryPressure, MemoryPressureInfo } from '../utils/MemoryGuard';

/** 自动检测开关：保留自动探测代码供后续调试，默认不执行（改为用户弹窗选择模式） */
const AUTO_DETECT_ENABLED: boolean = false;

// 【P0-1】外部注册的配置切换 drain 钩子；避免 JvmBoot import ApiConfig 造成循环依赖。
let stopDrainHook: (() => Promise<void>) | null = null;

/** 由 ApiConfig 初始化时注册：销毁 JVM 前先等在途 spider 操作结束。 */
export function setJvmStopDrainHook(hook: (() => Promise<void>) | null): void {
  stopDrainHook = hook;
}

let started: boolean = false;
let savedCtx: common.UIAbilityContext | null = null;
let bootDone: boolean = false;
let bootOk: boolean = false;
let lastStartError: string = '';
/** native 捕获到 JVM fatal 后同进程禁止再次 JNI_CreateJavaVM（半初始化状态不可重试） */
let jvmFatalNoRetry: boolean = false;
const bootWaiters: Array<(ok: boolean) => void> = [];
let bootNoMode: boolean = false;
/** 启动 single-flight：EntryAbility(延迟 1.5s) 与 HomePage(0ms) 可能同时触发，共享同一次启动 */
let bootInFlight: Promise<boolean> | null = null;
let bootTimer: number = -1;
let bootPending: boolean = false;

/** 已记录的运行模式：'jit' / 'interp' / ''（未记录=安装后首次运行，需要用户选择） */
export async function getRecordedJvmMode(): Promise<string> {
  try {
    return await PreferencesUtil.get('jvm_run_mode', '');
  } catch (_e) {
    return '';
  }
}

/** 上次 JIT 启动是否中途进程死亡（标记残留）→ 启动弹窗提示用户选解释模式 */
export async function isLastJitPending(): Promise<boolean> {
  try {
    return (await PreferencesUtil.get('jvm_jit_pending', '')) === '1';
  } catch (_e) {
    return false;
  }
}

/** 最后一次启动失败的错误信息（弹窗显示用） */
export function getLastJvmError(): string {
  return lastStartError;
}

/** JVM 启动流程是否已结束（供启动门判断是否还需等待） */
export function isJvmStarted(): boolean {
  return started;
}

export function isJvmBootDone(): boolean {
  return bootDone;
}

/** 等待 JVM 启动完成（冷启动首屏数据加载要用）。已启动则立即返回。 */
export function waitJvmBoot(): Promise<boolean> {
  if (bootDone) return Promise.resolve(bootOk);
  if (bootNoMode) return Promise.resolve(false);
  return new Promise<boolean>((resolve: (ok: boolean) => void): void => {
    bootWaiters.push(resolve);
  });
}

/** 带超时的等待：超时返回 false，不会让首页加载无限挂起 */
export function waitJvmBootWithTimeout(ms: number): Promise<boolean> {
  if (bootDone) return Promise.resolve(bootOk);
  if (bootNoMode) return Promise.resolve(false);
  return new Promise<boolean>((resolve: (ok: boolean) => void): void => {
    let settled: boolean = false;
    const cb: (ok: boolean) => void = (ok: boolean): void => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(ok);
    };
    const timer: number = setTimeout((): void => {
      if (!settled) {
        settled = true;
        const idx: number = bootWaiters.indexOf(cb);
        if (idx >= 0) bootWaiters.splice(idx, 1);
        resolve(false);
      }
    }, ms);
    bootWaiters.push(cb);
  });
}

function notifyBootDone(ok: boolean): void {
  bootDone = true;
  bootOk = ok;
  for (const cb of bootWaiters) {
    try { cb(ok); } catch (_e) {}
  }
  bootWaiters.length = 0;
}

function readProbeSync(): string {
  let probeRaw: string = '';
  try { probeRaw = PreferencesUtil.getSync('jvm_probe', ''); } catch (_ePr) { probeRaw = ''; }
  return probeRaw;
}

/** native 判定 JVM fatal / 进程内禁止重建：同进程不要继续重试。 */
function isJvmFatalError(r: string): boolean {
  return r.indexOf('fatal=') >= 0 || r.indexOf(' sig=') >= 0 ||
    r.indexOf('jvm_restart_required') >= 0;
}

async function saveMode(mode: string, probeRaw: string): Promise<boolean> {
  AppStorage.setOrCreate<string>('jvmProbe', probeRaw);
  try {
    const okMode: boolean = await PreferencesUtil.put('jvm_run_mode', mode);
    const okProbe: boolean = await PreferencesUtil.put('jvm_probe', probeRaw);
    if (!okMode || !okProbe) {
      console.error('[JvmBoot] 运行模式落盘失败 mode=' + mode + ' okMode=' + okMode + ' okProbe=' + okProbe);
      return false;
    }
    return true;
  } catch (e) {
    console.error('[JvmBoot] 运行模式落盘异常: ' + String(e));
    return false;
  }
}

async function setJitPending(val: string): Promise<void> {
  try { await PreferencesUtil.put('jvm_jit_pending', val); } catch (_e) {}
}

/** 运行期 JVM fatal 标记：native 在 VmExit/VmAbort 里写入，读后删除。 */
function readAndClearRuntimeFatalMarker(ctx: common.UIAbilityContext): string {
  const path: string = ctx.filesDir + '/jvm_runtime_fatal.marker';
  let raw: string = '';
  try {
    if (fileIo.accessSync(path)) raw = fileIo.readTextSync(path).trim();
  } catch (_eRead) {
    raw = '';
  }
  try {
    if (fileIo.accessSync(path)) fileIo.unlinkSync(path);
  } catch (_eClear) {}
  if (raw.length > 240) raw = raw.substring(0, 240);
  return raw;
}

async function checkSave(saved: boolean): Promise<void> {
  if (!saved) {
    AppStorage.setOrCreate<string>('jvmStartError', '运行模式保存失败，下次启动可能仍会弹出选择框');
  }
}

let lastJvmCacheTrimAt: number = 0;
let jvmPressureTimer: number = -1;

/** 运行期内存压力巡检：高压力时释放部分 Java 缓存，降低同进程 OOM/系统杀进程概率。 */
function startJvmPressureWatch(): void {
  if (jvmPressureTimer !== -1) return;
  jvmPressureTimer = setInterval((): void => {
    if (!started) return;
    checkMemoryPressure().then((info: MemoryPressureInfo): void => {
      if (!started || info.level !== 'high') return;
      const now: number = Date.now();
      if (now - lastJvmCacheTrimAt < 300000) return;
      lastJvmCacheTrimAt = now;
      try {
        const r: string = String(jvm.trimJvmCaches());
        console.info('[JvmBoot] high memory pressure trim: ' + r);
      } catch (e) {
        console.warn('[JvmBoot] trimJvmCaches failed: ' + String(e));
      }
    }).catch((): void => {});
  }, 60000);
}

function stopJvmPressureWatch(): void {
  if (jvmPressureTimer !== -1) {
    clearInterval(jvmPressureTimer);
    jvmPressureTimer = -1;
  }
}

/** JVM 起来后的收尾：同步网盘凭证 + 启动本地代理服务 */
function afterJvmStarted(): void {
  syncPanCredentialsToJvm().catch((_e: Error): void => {});
  getLocalProxyServer().start().then((ok: boolean): void => {
  }).catch((_e: Error): void => {});
  startJvmPressureWatch();
  // JIT 试用标记：本次 JVM 稳定运行 30 秒后清除；若期间进程退出，下次启动自动回落解释模式
  setTimeout((): void => {
    PreferencesUtil.put('jvm_jit_trial', '').catch((_e: Error): void => {});
  }, 30000);
}

/** 构建 JVM 启动用的路径/启动函数（mpv native 必须在 JVM native 前创建） */
interface JvmEnv {
  resfile: string;
  classPath: string;
  tryStart: (variant: string) => string;
  clearJvmLogs: () => void;
}

function buildJvmEnv(ctx: common.UIAbilityContext): JvmEnv {
  try { MpvPlayerHolder.ensure(); } catch (e) { console.error('[JvmBoot] mpv init failed: ' + String(e)); }
  const resfile: string = ctx.resourceDir;
  const host: string = resfile + '/jvm-host';
  const jars: string = host + '/lib/lmw-classes.jar:' + host + '/lib/json.jar:' +
    host + '/lib/gson.jar:' + host + '/lib/okhttp.jar:' + host + '/lib/okio.jar:' +
    host + '/lib/kotlin-stdlib.jar:' +
    // Hiker 规则运行时（Rhino + jsoup），由 Java 侧 HikerRule 调用
    host + '/lib/rhino-1.7.13.jar:' + host + '/lib/jsoup-1.9.2.jar:' +
    // dex2jar 工具链（站点 jar 运行时动态转换：classes.dex → class jar）
    host + '/lib/dex-translator-v2.4.jar:' + host + '/lib/dex-reader-v2.4.jar:' +
    host + '/lib/dex-reader-api-v2.4.jar:' + host + '/lib/dex-ir-v2.4.jar:' +
    host + '/lib/asm-9.5.jar:' + host + '/lib/asm-commons-9.5.jar:' +
    host + '/lib/asm-tree-9.5.jar:' + host + '/lib/asm-util-9.5.jar:' +
    host + '/lib/asm-analysis-9.5.jar';
  const classPath: string = host + ':' + jars;
  const tryStart = (variant: string): string => {
    try {
      // variant: 'zero' = 纯解释（-Xint）；'hotspot' = HotSpot JIT（需可执行内存权限）
      return jvm.jreStart(resfile + '/jre', resfile + '/jre', classPath,
        ctx.bundleCodeDir, variant === 'zero' ? 1 : 0, ctx.filesDir, variant);
    } catch (e) {
      return 'exception: ' + String(e);
    }
  };
  const clearJvmLogs = (): void => {
    const dir: string = ctx.filesDir;
    for (const name of ['jvm_vfprintf.log', 'jvm_boot.log']) {
      try {
        const fp: string = dir + '/' + name;
        if (fileIo.accessSync(fp)) fileIo.unlinkSync(fp);
      } catch (_e) {}
    }
  };
  return { resfile: resfile, classPath: classPath, tryStart: tryStart, clearJvmLogs: clearJvmLogs };
}

/**
 * 按指定模式启动 JVM（核心实现）。
 * persist=true 时仅在启动成功后落盘 jvm_run_mode（失败不落盘，下次仍弹选择框）。
 */
async function startJvmCore(ctx: common.UIAbilityContext, mode: string, persist: boolean): Promise<boolean> {
  // 强制串行：内存检查完成且（告警时）用户确认前，绝不加载 mpv/JVM 原生库
  await waitMemoryGate();
  if (started) return true;
  if (jvmFatalNoRetry) {
    lastStartError = 'JVM 发生致命错误，请重新打开应用后选择解释模式';
    return false;
  }
  try {
    const env: JvmEnv = buildJvmEnv(ctx);
    const probeRaw: string = readProbeSync();
    AppStorage.setOrCreate<string>('jvmProbe', probeRaw);
    let ok: boolean = false;
    let r: string = '';
    if (mode === 'jit') {
      console.info('[JvmBoot] 启动 JIT 模式');
      await setJitPending('1');
      r = env.tryStart('hotspot');
      ok = r.indexOf('"ok":true') >= 0;
      if (ok) {
        AppStorage.setOrCreate<string>('jvmRunMode', 'JIT（HotSpot，-Xshare:off）');
        await setJitPending('');
        if (persist) await checkSave(await saveMode('jit', probeRaw));
        console.info('[JvmBoot] JIT 启动成功' + (persist ? '，已落盘运行模式' : ''));
      } else {
        console.error('[JvmBoot] JIT 启动失败: ' + r);
        await setJitPending('');
      }
    } else {
      console.info('[JvmBoot] 启动解释模式');
      r = env.tryStart('zero');
      ok = r.indexOf('"ok":true') >= 0;
      if (!ok && !isJvmFatalError(r)) {
        // 仅未进入 create 的失败（参数校验失败等）允许重试一次；
        // 已进入 JNI_CreateJavaVM 的失败 native 会带 jvm_restart_required 并被 isJvmFatalError 拦住，
        // 必须重启应用（AMCL RuntimeOnce：一进程只允许尝试创建一次 JVM）。
        console.error('[JvmBoot] 解释模式未进入 create 即失败，重试一次: ' + r);
        r = env.tryStart('zero');
        ok = r.indexOf('"ok":true') >= 0;
      }
      if (ok) {
        AppStorage.setOrCreate<string>('jvmRunMode', '解释模式（-Xint）');
        if (persist) await checkSave(await saveMode('interp', probeRaw));
        console.info('[JvmBoot] 解释模式启动成功' + (persist ? '，已落盘运行模式' : ''));
      } else {
        console.error('[JvmBoot] 解释模式启动失败: ' + r);
      }
    }
    // native fatal（钩子/signal 被守卫回收）后同进程不可重试：HotSpot 处于半初始化状态
    if (!ok && isJvmFatalError(r)) {
      jvmFatalNoRetry = true;
      AppStorage.setOrCreate<string>('jvmStartError', 'JVM 启动发生致命错误，请重新打开应用后选择解释模式');
      console.error('[JvmBoot] JVM fatal，已禁止本进程内再次启动 JVM');
    }
    started = ok;
    if (ok) { AppStorage.setOrCreate<number>('runtime_version', Date.now()); }
    if (!ok) {
      lastStartError = r.length > 200 ? r.substring(0, 200) : r;
      AppStorage.setOrCreate<string>('jvmRunMode', '未启动');
      console.error('[JvmBoot] JVM 启动失败: ' + r);
    } else {
      lastStartError = '';
    }
    return ok;
  } catch (e) {
    lastStartError = String(e);
    console.error('[JvmBoot] exception: ' + String(e) + ' stack=' + (e instanceof Error ? e.stack : ''));
    return false;
  }
}

/**
 * 首次运行弹窗选择模式：按用户选择启动，成功才落盘 jvm_run_mode。
 * choice: 'jit' | 'interp'
 */
export async function startJvmWithChoice(ctx: common.UIAbilityContext, choice: string): Promise<boolean> {
  savedCtx = ctx;
  if (started) return true;
  readAndClearRuntimeFatalMarker(ctx);
  const mode: string = choice === 'jit' ? 'jit' : 'interp';
  console.info('[JvmBoot] 用户选择运行模式: ' + mode);
  if (mode === 'jit') {
    // 启动弹窗里手动选 JIT 也视为试用：30 秒内崩溃则下次启动自动回落解释模式
    try { await PreferencesUtil.put('jvm_jit_trial', '1'); } catch (_eTrial) {}
  }
  const ok: boolean = await startJvmCore(ctx, mode, true);
  notifyBootDone(ok);
  if (ok) afterJvmStarted();
  return ok;
}

/**
 * 设置页切换运行模式（下次启动生效，不热切换当前已启动的 JVM）。
 * choice: 'jit' | 'interp'
 * - 清除残留的 jvm_jit_pending：避免上次 JIT 闪退标记在下次启动时把用户手动选择的 JIT 强制改回解释模式；
 * - 置位 jvm_jit_retry_v2：阻止 bootJvmInnerCore 的“一次性迁移”把用户手动选择的解释模式改回 JIT。
 */
export async function setRecordedJvmMode(choice: string): Promise<boolean> {
  const mode: string = choice === 'jit' ? 'jit' : 'interp';
  try {
    const probeRaw: string = readProbeSync();
    const ok: boolean = await saveMode(mode, probeRaw);
    await setJitPending('');
    // JIT 试用标记：自动重启后 30 秒内崩溃则下次启动自动回落解释模式，避免反复进 JIT 卡死
    try { await PreferencesUtil.put('jvm_jit_trial', mode === 'jit' ? '1' : ''); } catch (_eTrial) {}
    try { await PreferencesUtil.put('jvm_restart_expected', ''); } catch (_eExpected) {}
    try { await PreferencesUtil.put('jvm_jit_retry_v2', '1'); } catch (_eRetry) {}
    if (ok) {
      console.info('[JvmBoot] 设置页切换运行模式: ' + mode + '（下次启动生效）');
    }
    return ok;
  } catch (e) {
    console.error('[JvmBoot] 设置页切换运行模式异常: ' + String(e));
    return false;
  }
}

/**
 * 设置页切换模式后主动重启应用前调用：标记“下次启动是预期重启”，
 * 避免把主动重启误判为 JIT 闪退而回落解释模式。
 */
export async function markJvmRestartExpected(): Promise<void> {
  try { await PreferencesUtil.put('jvm_restart_expected', '1'); } catch (_e) {}
}

/** 在首帧后异步启动 JVM（幂等）。ctx 由 EntryAbility 传入。 */
export function bootJvmAsync(ctx: common.UIAbilityContext, delayMs: number = 1500): void {
  savedCtx = ctx;
  if (started || bootInFlight !== null) return;
  if (bootPending) {
    // 已有更晚的定时调度时，允许用更早的延迟（如首页的 0ms）替换，避免冷启动白等 1.5s
    if (delayMs > 0 || bootTimer === -1) return;
    clearTimeout(bootTimer);
    bootTimer = -1;
  }
  bootPending = true;
  bootTimer = setTimeout((): void => {
    bootTimer = -1;
    bootPending = false;
    if (started) return;
    // 内存门关闭时（检查中或告警弹窗待确认）先等待，确保检查/提示严格早于 JVM 与 mpv 加载
    waitMemoryGate().then((): void => {
      if (started) return;
      bootJvmOnce(ctx).catch((e: Error): void => {
        console.error('[JvmBoot] exception: ' + String(e) + ' stack=' + (e instanceof Error ? e.stack : ''));
      });
    }).catch((): void => {});
  }, delayMs);
}

/** TVBox 源加载前按需拉起 JVM（不再等首页启动门）；single-flight，重复调用共享同一次启动 */
export async function ensureJvmForTvbox(ctx?: common.UIAbilityContext): Promise<boolean> {
  if (started) { return true; }
  if (ctx !== undefined && ctx !== null) { savedCtx = ctx; }
  if (savedCtx === null) { return false; }
  try {
    return await bootJvmOnce(savedCtx);
  } catch (_e) {
    return false;
  }
}

/** 重置 JVM 已停止后的本地启动状态（正常销毁或超时后延迟销毁成功后共用） */
function finalizeJvmStopped(): void {
  stopJvmPressureWatch();
  started = false;
  bootDone = false;
  bootOk = false;
  bootInFlight = null;
  if (bootTimer !== -1) { clearTimeout(bootTimer); bootTimer = -1; }
  bootPending = false;
  notifyBootDone(false);
}

/** 切到 Node 猫源时销毁 JVM；主线程已 Detach，DestroyJavaVM 在线程池执行 */
export async function stopJvmForNode(): Promise<boolean> {
  if (!started) { return true; }
  // 【P0-1】先等在途 spider native 调用结束，避免 DestroyJavaVM 与在途 JNI 帧竞态（SIGSEGV）。
  if (stopDrainHook !== null) {
    try {
      const drainP: Promise<void> = stopDrainHook();
      const timeoutP: Promise<void> = new Promise<void>((resolve): void => {
        setTimeout((): void => { resolve(); }, 8000);
      });
      await Promise.race<void>([drainP, timeoutP]);
    } catch (e) { console.warn('[JvmBoot] stopDrainHook failed: ' + String(e)); }
  }
  let ok: boolean = false;
  let stopPromise: Promise<boolean> = Promise.resolve(false);
  let timedOut: boolean = false;
  let stopTimer: number = -1;
  try {
    stopPromise = jvm.jreStopAsync();
    const timeoutP: Promise<boolean> = new Promise<boolean>((resolve): void => {
      stopTimer = setTimeout((): void => {
        timedOut = true;
        resolve(false);
      }, 15000);
    });
    ok = await Promise.race<boolean>([stopPromise, timeoutP]);
  } catch (e) {
    console.error('[JvmBoot] jreStopAsync exception: ' + String(e));
    return false;
  } finally {
    if (stopTimer !== -1) clearTimeout(stopTimer);
  }
  // 【P0-1】native 层可能因仍有在途 JNI 调用而拒绝销毁（返回 false），
  // 此时 JVM 仍存活，绝不能把本地状态置为已停止，否则后续调用会拿到失效环境。
  if (!ok) {
    if (timedOut) {
      console.warn('[JvmBoot] jreStopAsync timeout 15s, JVM kept running; wait for late result');
      // DestroyJavaVM 可能稍后才完成：晚到成功时同步本地状态，避免后续再用已停止的 JVM。
      stopPromise.then((lateOk: boolean): void => {
        if (lateOk && started) {
          console.warn('[JvmBoot] jreStopAsync late success, finalize stopped state');
          finalizeJvmStopped();
        }
      }).catch((e: Error): void => {
        console.warn('[JvmBoot] jreStopAsync late error: ' + String(e));
      });
    } else {
      console.warn('[JvmBoot] jreStopAsync refused (in-flight JNI ops), JVM kept running');
    }
    return false;
  }
  finalizeJvmStopped();
  console.info('[JvmBoot] JVM stopped for Node switch, ok=' + ok);
  return true;
}

/** single-flight 启动：并发调用共享同一个启动 Promise，避免重复 JNI_CreateJavaVM */
async function bootJvmOnce(ctx: common.UIAbilityContext): Promise<boolean> {
  bootNoMode = false;
  // 强制串行：内存门未打开前不进入 JVM/mpv 启动
  await waitMemoryGate();
  if (started) return true;
  if (bootInFlight !== null) return await bootInFlight;
  const task: Promise<boolean> = bootJvmInnerCore(ctx);
  bootInFlight = task;
  try {
    return await task;
  } finally {
    if (bootInFlight === task) { bootInFlight = null; }
  }
}

async function bootJvmInnerCore(ctx: common.UIAbilityContext): Promise<boolean> {
  try {
    // 自动检测开关（默认关闭）：保留原自动探测实现，仅不执行
    if (AUTO_DETECT_ENABLED) {
      await bootJvmAutoDetect(ctx);
      return started;
    }
    let recorded: string = '';
    try { recorded = await PreferencesUtil.get('jvm_run_mode', ''); } catch (_eRec) { recorded = ''; }
    const probeRaw: string = readProbeSync();
    // 运行期 native fatal 标记：优先于 30s 试用逻辑，避免超过 30s 后运行期崩溃形成 JIT 闪退循环
    const runtimeFatal: string = readAndClearRuntimeFatalMarker(ctx);
    if (runtimeFatal.length > 0) {
      console.error('[JvmBoot] 上次 JVM 运行期 fatal: ' + runtimeFatal);
      if (recorded === 'jit') {
        recorded = 'interp';
        await saveMode('interp', probeRaw);
        await setJitPending('');
        try { await PreferencesUtil.put('jvm_jit_retry_v2', '1'); } catch (_eRetryFatal) {}
        AppStorage.setOrCreate<string>('jvmStartError', '上次 JVM 运行异常退出，已自动切换为解释模式');
      }
    }
    if (recorded !== 'jit' && recorded !== 'interp') {
      // 运行模式尚未落盘：不自动启动，由首页启动对话框让用户选择
      console.info('[JvmBoot] 无已记录运行模式，等待用户选择');
      bootNoMode = true;
      // 等 JVM 的调用方不能永久挂起：resolve false，但不设置 bootDone，首页仍会弹模式选择
      const pendingWaiters: Array<(ok: boolean) => void> = bootWaiters.splice(0);
      for (const cb of pendingWaiters) {
        try { cb(false); } catch (_eWait) {}
      }
      return false;
    }
    // 设置页/启动弹窗选择 JIT 后的试用标记仍在：说明上次 JIT 试用未稳定运行（进程中途退出），
    // 自动改记解释模式，避免每次重启都进 JIT 形成闪退死循环。
    let jitTrial: string = '';
    try { jitTrial = await PreferencesUtil.get('jvm_jit_trial', ''); } catch (_eTrial) { jitTrial = ''; }
    let restartExpected: string = '';
    try { restartExpected = await PreferencesUtil.get('jvm_restart_expected', ''); } catch (_eExpected) { restartExpected = ''; }
    if (restartExpected === '1') {
      // 设置页切换模式后主动重启：不是闪退，保留试用标记，等 JVM 稳定运行 30 秒后清除
      try { await PreferencesUtil.put('jvm_restart_expected', ''); } catch (_eClearExpected) {}
      console.info('[JvmBoot] 检测到预期重启，按已记录模式启动');
    } else if (jitTrial === '1') {
      try { await PreferencesUtil.put('jvm_jit_trial', ''); } catch (_eClearTrial) {}
      if (recorded === 'jit') {
        console.error('[JvmBoot] 上次 JIT 试用未稳定运行，自动回落解释模式');
        recorded = 'interp';
        await saveMode('interp', probeRaw);
        await setJitPending('');
        try { await PreferencesUtil.put('jvm_jit_retry_v2', '1'); } catch (_eRetryTrial) {}
        AppStorage.setOrCreate<string>('jvmStartError', '上次 JIT 试用异常退出，已自动切换为解释模式');
      }
    }
    // 上次 JIT 启动中途进程死亡（标记残留）→ 视为 JIT 不可用，改用解释模式并更新记录
    let jitPending: string = '';
    try { jitPending = await PreferencesUtil.get('jvm_jit_pending', ''); } catch (_ePend) { jitPending = ''; }
    if (jitPending === '1') {
      console.error('[JvmBoot] 上次 JIT 启动未正常完成(进程曾退出)，改用解释模式');
      recorded = 'interp';
      await saveMode('interp', probeRaw);
      await setJitPending('');
      try { await PreferencesUtil.put('jvm_jit_retry_v2', '1'); } catch (_eRetryPend) {}
      AppStorage.setOrCreate<string>('jvmStartError', '上次 JIT 启动异常退出，已自动切换为解释模式');
    }
    // 历史版本因切换冲突把模式降级为 interp 并落盘；新包首次启动重试一次 JIT
    let retryFlag: string = '';
    try { retryFlag = await PreferencesUtil.get('jvm_jit_retry_v2', ''); } catch (_eRetry) { retryFlag = ''; }
    if (recorded === 'interp' && retryFlag !== '1') {
      await PreferencesUtil.put('jvm_jit_retry_v2', '1');
      recorded = 'jit';
      await saveMode('jit', probeRaw);
      console.info('[JvmBoot] 重试 JIT 模式（一次性迁移）');
    }
    console.info('[JvmBoot] 使用已记录模式: ' + recorded);
    hilog.info(0x0001, 'JvmBoot', 'boot with recorded mode=%{public}s', recorded);
    const ok: boolean = await startJvmCore(ctx, recorded, false);
    hilog.info(0x0001, 'JvmBoot', 'boot result=%{public}s startError=%{public}s',
      String(ok), ok ? '' : lastStartError);
    if (!ok && recorded === 'jit') {
      // 已落盘 jit 但本次启动失败：改记 interp 并（非 fatal 时）同进程回落解释模式
      // fatal 后同进程状态不可信，只能改记录、提示用户重新打开应用（P1-1/P1-2）
      await saveMode('interp', probeRaw);
      try { await PreferencesUtil.put('jvm_jit_retry_v2', '1'); } catch (_eRetryFatal2) {}
      const errTxt: string = getLastJvmError();
      const fatal: boolean = isJvmFatalError(errTxt);
      if (!fatal) {
        console.error('[JvmBoot] 已记录 JIT 启动失败，回落解释模式');
        const okInterp: boolean = await startJvmCore(ctx, 'interp', false);
        notifyBootDone(okInterp);
        if (okInterp) afterJvmStarted();
        return okInterp;
      }
      AppStorage.setOrCreate<string>('jvmStartError', 'JIT 启动失败，已切换解释模式，请重新打开应用');
      console.error('[JvmBoot] 已记录 JIT fatal，改记 interp，请重新打开应用');
    }
    notifyBootDone(ok);
    if (ok) afterJvmStarted();
    return ok;
  } catch (e) {
    notifyBootDone(false);
    console.error('[JvmBoot] exception: ' + String(e) + ' stack=' + (e instanceof Error ? e.stack : ''));
    return false;
  }
}

/**
 * 原自动检测实现（保留不删除，默认不执行，供后续调试）：
 * 1) probeExecMem() 真申请 RWX 可执行内存；
 * 2) 通过则先尝试 JIT，失败由 native 返回错误后回落 -Xint；
 * 3) 探测不通过直接 -Xint 解释模式。
 */
async function bootJvmAutoDetect(ctx: common.UIAbilityContext): Promise<void> {
  try {
      // 强制串行：内存检查/告警确认完成前不加载 mpv/JVM
      await waitMemoryGate();
      // mpv native 必须在 JVM native 加载前创建，否则 mpv_create() 返回 null
      try { MpvPlayerHolder.ensure(); } catch (e) { console.error('[JvmBoot] mpv init failed: ' + String(e)); }
      const resfile: string = ctx.resourceDir;
      const host: string = resfile + '/jvm-host';
      const jars: string = host + '/lib/lmw-classes.jar:' + host + '/lib/json.jar:' +
        host + '/lib/gson.jar:' + host + '/lib/okhttp.jar:' + host + '/lib/okio.jar:' +
        host + '/lib/kotlin-stdlib.jar:' +
        // Hiker 规则运行时（Rhino + jsoup），由 Java 侧 HikerRule 调用
        host + '/lib/rhino-1.7.13.jar:' + host + '/lib/jsoup-1.9.2.jar:' +
        // dex2jar 工具链（站点 jar 运行时动态转换：classes.dex → class jar）
        host + '/lib/dex-translator-v2.4.jar:' + host + '/lib/dex-reader-v2.4.jar:' +
        host + '/lib/dex-reader-api-v2.4.jar:' + host + '/lib/dex-ir-v2.4.jar:' +
        host + '/lib/asm-9.5.jar:' + host + '/lib/asm-commons-9.5.jar:' +
        host + '/lib/asm-tree-9.5.jar:' + host + '/lib/asm-util-9.5.jar:' +
        host + '/lib/asm-analysis-9.5.jar';
      const classPath: string = host + ':' + jars;
      // 当前签名 profile 带 ALLOW_WRITABLE_CODE_MEMORY ACL，默认走 JIT（-Xshare:off）。
      // 若换回无 ACL 的 profile，把下面 useInterpreter 参数改为 1 使用 -Xint 纯解释模式。
      const tryStart = (variant: string): string => {
        try {
          // variant: 'zero' = Zero VM 纯解释；'hotspot' = HotSpot（需 JIT 权限）
          return jvm.jreStart(resfile + '/jre', resfile + '/jre', classPath,
            ctx.bundleCodeDir, variant === 'zero' ? 1 : 0, ctx.filesDir, variant);
        } catch (e) {
          return 'exception: ' + String(e);
        }
      };
      const clearJvmLogs = (): void => {
        const dir: string = ctx.filesDir;
        for (const name of ['jvm_vfprintf.log', 'jvm_boot.log']) {
          try {
            const fp: string = dir + '/' + name;
            if (fileIo.accessSync(fp)) fileIo.unlinkSync(fp);
          } catch (_e) {}
        }
      };
      // 安装后首次运行才做探测并记录结果；之后按记录的模式直接启动，不再每次检测。
      let recorded: string = '';
      try { recorded = await PreferencesUtil.get('jvm_run_mode', ''); } catch (_eRec) { recorded = ''; }
      let probeRaw: string = '';
      try { probeRaw = PreferencesUtil.getSync('jvm_probe', ''); } catch (_ePr) { probeRaw = ''; }
      let r: string = '';
      if (recorded === 'jit') {
        console.info('[JvmBoot] 使用已记录模式: JIT');
        AppStorage.setOrCreate<string>('jvmProbe', probeRaw);
        PreferencesUtil.put('jvm_jit_pending', '1').catch((_eP: Error): void => {});
        r = tryStart('hotspot');
        started = r.indexOf('"ok":true') >= 0;
        if (started) {
          AppStorage.setOrCreate<string>('jvmRunMode', 'JIT（HotSpot，-Xshare:off）');
          PreferencesUtil.put('jvm_jit_pending', '').catch((_eP: Error): void => {});
          console.info('[JvmBoot] JIT 启动成功（已记录模式）');
        }
        if (!started) {
          console.error('[JvmBoot] 记录模式 JIT 启动失败，回落解释模式: ' + r);
          saveMode('interp', probeRaw).catch((_e: Error): void => {});
          PreferencesUtil.put('jvm_jit_pending', '').catch((_eP: Error): void => {});
          clearJvmLogs();
        }
      } else if (recorded === 'interp') {
        console.info('[JvmBoot] 使用已记录模式: 解释模式');
        AppStorage.setOrCreate<string>('jvmProbe', probeRaw);
      } else {
        // 安装后首次运行：运行时探测可执行内存能力，能则 JIT，不能则解释
        let rwxOk: boolean = false;
        try {
          probeRaw = String(jvm.probeExecMem());
          console.info('[JvmBoot] execmem probe: ' + probeRaw);
          AppStorage.setOrCreate<string>('jvmProbe', probeRaw);
          rwxOk = probeRaw.indexOf('"ok":true') >= 0;
        } catch (_eRwx) {
          console.error('[JvmBoot] probe exception: ' + String(_eRwx));
        }
        if (rwxOk) {
          console.info('[JvmBoot] RWX 可用，先尝试 JIT');
          PreferencesUtil.put('jvm_jit_pending', '1').catch((_eP: Error): void => {});
          r = tryStart('hotspot');
          started = r.indexOf('"ok":true') >= 0;
          if (started) {
            AppStorage.setOrCreate<string>('jvmRunMode', 'JIT（HotSpot，-Xshare:off）');
            saveMode('jit', probeRaw).catch((_e: Error): void => {});
            PreferencesUtil.put('jvm_jit_pending', '').catch((_eP: Error): void => {});
            console.info('[JvmBoot] JIT 启动成功，已记录运行模式');
          }
          if (!started) {
            console.error('[JvmBoot] JIT 启动失败，回落解释模式: ' + r);
            saveMode('interp', probeRaw).catch((_e: Error): void => {});
            PreferencesUtil.put('jvm_jit_pending', '').catch((_eP: Error): void => {});
            clearJvmLogs();
          }
        } else {
          console.info('[JvmBoot] RWX 不可用，直接解释模式');
        }
      }
      if (!started) {
        r = tryStart('zero');
        started = r.indexOf('"ok":true') >= 0;
        if (started) {
          AppStorage.setOrCreate<string>('jvmRunMode', '解释模式（-Xint）');
          saveMode('interp', probeRaw).catch((_e: Error): void => {});
          console.info('[JvmBoot] 解释模式启动成功，已记录运行模式');
        }
        if (!started) {
          console.error('[JvmBoot] 解释模式首次失败，清缓存后重试: ' + r);
          clearJvmLogs();
          r = tryStart('zero');
          started = r.indexOf('"ok":true') >= 0;
          if (started) {
            AppStorage.setOrCreate<string>('jvmRunMode', '解释模式（-Xint，清缓存重试）');
            saveMode('interp', probeRaw).catch((_e: Error): void => {});
            console.info('[JvmBoot] 解释模式清缓存后重试启动成功');
          }
        }
      }
      if (!started) AppStorage.setOrCreate<string>('jvmRunMode', '未启动');
      if (!started) console.error('[JvmBoot] JVM 启动最终失败: ' + r);
      notifyBootDone(started);
      if (started) afterJvmStarted();
  } catch (e) {
    notifyBootDone(false);
    console.error('[JvmBoot] exception: ' + String(e) + ' stack=' + (e instanceof Error ? e.stack : ''));
  }
}
