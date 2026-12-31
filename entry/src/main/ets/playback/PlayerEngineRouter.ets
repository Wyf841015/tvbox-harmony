/**
 * PlayerEngineRouter —— 统一播放内核路由。
 *
 * 引擎名与既有 player_engine 偏好字符串保持一致：
 *   '系统内核' (AVPlayer) / 'mpv 内核' (libmpv) / 'ijk 内核' (@ohos/ijkplayer)
 *
 * 策略：
 *  1. 用户未显式设置偏好时，按片源协议/容器自动推荐最合适的内核；
 *  2. 用户显式选择偏好时默认尊重，仅对协议不兼容组合（RTMP/RTSP → ijk）做兜底纠正；
 *  3. forceSystem=true（mpv 失败页一键回退）时强制系统内核，仍保留 RTMP/RTSP 兜底。
 */
import { PreferencesUtil } from '../utils/PreferencesUtil';

export const ENGINE_AV: string = '系统内核';
export const ENGINE_MPV: string = 'mpv 内核';
export const ENGINE_IJK: string = 'ijk 内核';

export const ENGINE_OPTIONS: string[] = [ENGINE_AV, ENGINE_MPV, ENGINE_IJK];

export interface EngineDecision {
  engine: string;
  reason: string;
  /** true 表示来自用户显式偏好，false 表示自动路由 */
  fromPreference: boolean;
}

/** 读取用户显式选择的引擎；未设置过返回空串 */
export function getPreferredEngine(): string {
  try {
    const v: string = PreferencesUtil.getSync('player_engine', '');
    return ENGINE_OPTIONS.indexOf(v) >= 0 ? v : '';
  } catch (_e) {
    return '';
  }
}

/** 协议特征识别（忽略大小写与 query 干扰） */
export function isRtmpUrl(url: string): boolean {
  return /^rtmps?:\/\//i.test(url);
}

export function isRtspUrl(url: string): boolean {
  return /^rtsps?:\/\//i.test(url);
}

export function isFlvUrl(url: string): boolean {
  const lower: string = url.toLowerCase();
  return lower.indexOf('.flv') >= 0 || lower.indexOf('format=flv') >= 0
    || lower.indexOf('type=flv') >= 0;
}

export function isHlsUrl(url: string): boolean {
  const lower: string = url.toLowerCase();
  return lower.indexOf('.m3u8') >= 0 || lower.indexOf('type=hls') >= 0;
}

export function isDashUrl(url: string): boolean {
  const lower: string = url.toLowerCase();
  return lower.indexOf('.mpd') >= 0 || lower.indexOf('type=mpd') >= 0;
}

/** 按片源特征自动推荐内核 */
export function recommendEngine(url: string): EngineDecision {
  if (isRtmpUrl(url) || isRtspUrl(url)) {
    return { engine: ENGINE_IJK, reason: 'RTMP/RTSP 协议需 FFmpeg 内核', fromPreference: false };
  }
  if (isFlvUrl(url)) {
    return { engine: ENGINE_IJK, reason: 'FLV 直播低延迟与兼容性优先', fromPreference: false };
  }
  if (isHlsUrl(url) || isDashUrl(url)) {
    return { engine: ENGINE_AV, reason: 'HLS/DASH 走系统成熟解复用栈与硬解', fromPreference: false };
  }
  return { engine: ENGINE_MPV, reason: '通用点播/本地多轨由 mpv 处理', fromPreference: false };
}

/**
 * 统一内核决策入口。
 * @param url 最终播放地址（已解析/代理规范化）
 * @param forceSystem 由 mpv 失败页回退等场景强制系统内核
 */
export function resolvePlayerEngine(url: string, forceSystem: boolean = false): EngineDecision {
  const preferred: string = getPreferredEngine();
  // 协议不兼容兜底：AVPlayer 与默认 mpv 配置都不处理 RTMP/RTSP，统一落到 ijk
  if (isRtmpUrl(url) || isRtspUrl(url)) {
    return { engine: ENGINE_IJK, reason: 'RTMP/RTSP 协议自动路由到 ijk 内核', fromPreference: false };
  }
  if (forceSystem) {
    return { engine: ENGINE_AV, reason: '强制系统内核回退', fromPreference: true };
  }
  if (preferred.length > 0) {
    return { engine: preferred, reason: '用户偏好', fromPreference: true };
  }
  return recommendEngine(url);
}
