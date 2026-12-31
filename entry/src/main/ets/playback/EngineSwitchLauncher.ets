/**
 * EngineSwitchLauncher —— 播放内核即时切换统一入口。
 *
 * 三个点播播放页（AVPlayer / mpv / ijk）在用户点击「播放内核切换」按钮后，
 * 复用同一套播放快照（直链、请求头、选集、进度、倍速）替换当前路由到目标内核页；
 * 若是 :mpv 独立进程（平板/2in1），通过 EntryAbility 转交主进程。
 */
import { common } from '@kit.AbilityKit';
import { Router } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ENGINE_AV, ENGINE_MPV, ENGINE_IJK } from './PlayerEngineRouter';
import { openMpvPlayer } from '../utils/MpvLaunchHelper';
import { openIjkPlayer } from './IjkLaunchHelper';
import { PreferencesUtil } from '../utils/PreferencesUtil';

/** 防止切换过程中反复点击触发多次路由替换 */
let switchInFlight: boolean = false;

export interface SwitchEpisode {
  name: string;
  url: string;
}

export interface EngineSwitchPlayback {
  /** 当前已解析直链；resolved=false 时为原始选集 URL */
  url: string;
  resolved: boolean;
  title: string;
  headers?: Record<string, string>;
  resumeMs?: number;
  episodes?: SwitchEpisode[];
  epIndex?: number;
  sourceKey?: string;
  flag?: string;
  vodId?: string;
  name?: string;
  pic?: string;
  speed?: number;
  /** false 表示当前处于 :mpv 独立进程，需要 startAbility 回主进程 */
  inAppRouter: boolean;
}

interface SystemSwitchParams {
  forceSystemEngine: boolean;
  targetEngine?: string;
  vodId: string;
  sourceKey: string;
  name: string;
  flag: string;
  epIndex: number;
  epName: string;
  epUrl: string;
  pic: string;
  resumeMs: number;
  directUrl: string;
  directTitle: string;
  directHeaders: Record<string, string>;
  episodes: SwitchEpisode[];
  speed: number;
}

function buildSystemParams(p: EngineSwitchPlayback, targetEngine: string): SystemSwitchParams {
  const headers: Record<string, string> = p.headers !== undefined ? p.headers : {};
  const ep: SwitchEpisode | null = (p.episodes !== undefined && p.epIndex !== undefined &&
    p.epIndex >= 0 && p.epIndex < p.episodes.length) ? p.episodes[p.epIndex] : null;
  const resolvedUrl: string = p.resolved ? p.url : '';
  const rawEpUrl: string = p.resolved ? (ep !== null ? ep.url : '') : p.url;
  const canResolve: boolean = rawEpUrl.length > 0 && (p.sourceKey ?? '').length > 0 && (p.flag ?? '').length > 0;
  return {
    forceSystemEngine: true,
    targetEngine: targetEngine,
    vodId: p.vodId ?? '',
    sourceKey: canResolve ? (p.sourceKey ?? '') : '',
    name: p.name ?? p.title,
    flag: canResolve ? (p.flag ?? '') : '',
    epIndex: canResolve ? (p.epIndex ?? 0) : 0,
    epName: canResolve && ep !== null ? ep.name : '',
    epUrl: canResolve ? rawEpUrl : '',
    pic: p.pic ?? '',
    resumeMs: p.resumeMs ?? 0,
    directUrl: resolvedUrl,
    directTitle: resolvedUrl.length > 0 ? p.title : '',
    directHeaders: resolvedUrl.length > 0 ? headers : {},
    episodes: p.episodes ?? [],
    speed: p.speed ?? 1
  };
}

/** 从 :mpv 独立进程回到主进程，并交由 EntryAbility 路由到目标内核 */
function routeFromMpvAbility(ctx: common.UIAbilityContext, p: EngineSwitchPlayback, target: string): Promise<boolean> {
  const params: SystemSwitchParams = buildSystemParams(p, target);
  return new Promise<boolean>((resolve: (ok: boolean) => void): void => {
    try {
      ctx.startAbility({
        bundleName: 'com.wyf.tvbox',
        abilityName: 'EntryAbility',
        parameters: { playerParams: params }
      }).then((): void => {
        try { ctx.terminateSelf().catch((): void => {}); } catch (_e) {}
        resolve(true);
      }).catch((): void => {
        resolve(false);
      });
    } catch (_e) {
      resolve(false);
    }
  });
}

async function doSwitchPlaybackEngine(
  uiRouter: Router,
  ctx: common.UIAbilityContext,
  target: string,
  p: EngineSwitchPlayback
): Promise<boolean> {
  if (p.url.length === 0) { return false; }
  hilog.info(0x0001, 'EngineSwitch', 'from=%{public}s target=%{public}s inApp=%{public}s urlLen=%{public}d',
    p.resolved ? 'direct' : 'episode', target, `${p.inAppRouter}`, p.url.length);
  if (target === ENGINE_MPV) {
    if (!p.inAppRouter) { return true; }
    const headers: Record<string, string> = p.headers !== undefined ? p.headers : {};
    const eps: SwitchEpisode[] = p.episodes !== undefined ? p.episodes : [];
    return await openMpvPlayer(uiRouter, ctx, {
      bundleName: 'com.wyf.tvbox',
      abilityName: 'MpvPlayerAbility',
      parameters: {
        returnToApp: true,
        url: p.url,
        title: p.title,
        headers: headers,
        resolved: p.resolved,
        resumeMs: p.resumeMs ?? 0,
        episodes: eps,
        epIndex: p.epIndex ?? -1,
        sourceKey: p.sourceKey ?? '',
        flag: p.flag ?? '',
        vodId: p.vodId ?? '',
        name: p.name ?? p.title,
        pic: p.pic ?? '',
        speed: p.speed ?? 1
      }
    }, true);
  }
  if (target === ENGINE_IJK) {
    if (!p.inAppRouter) {
      return await routeFromMpvAbility(ctx, p, ENGINE_IJK);
    }
    const headers: Record<string, string> = p.headers !== undefined ? p.headers : {};
    const eps: SwitchEpisode[] = p.episodes !== undefined ? p.episodes : [];
    return await openIjkPlayer(uiRouter, {
      url: p.url,
      title: p.title,
      headers: headers,
      resolved: p.resolved,
      resumeMs: p.resumeMs ?? 0,
      episodes: eps,
      epIndex: p.epIndex ?? -1,
      sourceKey: p.sourceKey ?? '',
      flag: p.flag ?? '',
      vodId: p.vodId ?? '',
      name: p.name ?? p.title,
      pic: p.pic ?? '',
      speed: p.speed ?? 1
    }, true);
  }
  if (target === ENGINE_AV) {
    const params: SystemSwitchParams = buildSystemParams(p, ENGINE_AV);
    if (!p.inAppRouter) {
      return await routeFromMpvAbility(ctx, p, ENGINE_AV);
    }
    try {
      await uiRouter.replaceUrl({ url: 'pages/PlayerPage', params: params as Object });
      return true;
    } catch (_e) {
      return false;
    }
  }
  return false;
}

export async function switchPlaybackEngine(
  uiRouter: Router,
  ctx: common.UIAbilityContext,
  target: string,
  p: EngineSwitchPlayback
): Promise<boolean> {
  if (switchInFlight) {
    hilog.info(0x0001, 'EngineSwitch', 'ignore duplicate switch target=%{public}s', target);
    return true;
  }
  switchInFlight = true;
  try {
    const ok: boolean = await doSwitchPlaybackEngine(uiRouter, ctx, target, p);
    if (ok) {
      // 仅在切换真正发起成功后写入偏好，避免失败时污染下一次打开播放页的内核选择
      PreferencesUtil.put('player_engine', target).catch((): void => {});
    } else {
      hilog.error(0x0001, 'EngineSwitch', 'switch failed target=%{public}s', target);
    }
    return ok;
  } finally {
    switchInFlight = false;
  }
}
