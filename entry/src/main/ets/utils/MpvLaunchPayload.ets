/**
 * mpv 启动参数瘦身：海阔选集 URL 常为 1KB+ 的 @lazyRule JS，
 * 全量 episodes 塞进 Want 会超过 HarmonyOS parcel 容量（约 512KB），
 * 导致 startAbility 报 16000050 / want write fail（「启动 mpv 失败」）。
 *
 * 超过安全阈值时把 episodes 落盘到应用 filesDir，Want 只传文件路径，
 * 两个 Ability（主进程 / :mpv 进程）共享沙箱文件，选集列表能力不受影响。
 */
import { common, Want } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0001;
const TAG: string = 'MpvLaunch';
/** Want 内 episodes 允许的最大字节数，远低于系统 parcel 512KB 上限 */
const MAX_WANT_EPISODES_BYTES: number = 48 * 1024;
const PAYLOAD_PREFIX: string = 'mpv_episodes_';
let payloadSeq: number = 0;

export interface MpvEpisodeLite {
  name: string;
  url: string;
}

/** 对 Want 做瘦身；episodes 过大时自动落盘并改为传 episodesFile */
export function buildMpvWant(ctx: common.UIAbilityContext, want: Want): Want {
  const params: Record<string, Object> = want.parameters as Record<string, Object>;
  if (params === undefined || params === null) return want;
  const raw: Object | undefined = params['episodes'];
  if (raw !== undefined && Array.isArray(raw)) {
    let json: string = '';
    try { json = JSON.stringify(raw); } catch (_e) { json = ''; }
    if (json.length > MAX_WANT_EPISODES_BYTES) {
      const fileName: string = PAYLOAD_PREFIX + Date.now() + '_' + (++payloadSeq) + '.json';
      const path: string = ctx.filesDir + '/' + fileName;
      try {
        const f = fileIo.openSync(path,
          fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY);
        try { fileIo.writeSync(f.fd, json); } finally { fileIo.closeSync(f); }
        params['episodes'] = [];
        params['episodesFile'] = path;
        hilog.info(DOMAIN, TAG, 'episodes offloaded bytes=%{public}d file=%{public}s',
          json.length, fileName);
      } catch (e) {
        // 落盘失败时至少保住当前集，避免 Want 超限导致整个启动失败
        hilog.warn(DOMAIN, TAG, 'episodes offload failed, drop list: %{public}s', String(e));
        params['episodes'] = [];
      }
    }
  }
  return want;
}

/** 读取并删除落盘的 episodes；仅允许读取本模块生成的 payload 文件 */
export function readMpvEpisodesFile(path: string): MpvEpisodeLite[] | null {
  const base: string = path.substring(path.lastIndexOf('/') + 1);
  if (!path.startsWith('/') || !base.startsWith(PAYLOAD_PREFIX) || !base.endsWith('.json')) {
    return null;
  }
  try {
    const text: string = fileIo.readTextSync(path);
    const parsed: Object = JSON.parse(text);
    return Array.isArray(parsed) ? parsed as MpvEpisodeLite[] : null;
  } catch (_e) {
    return null;
  } finally {
    try {
      if (fileIo.accessSync(path)) { fileIo.unlinkSync(path); }
    } catch (_e) {}
  }
}
