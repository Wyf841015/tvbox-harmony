/**
 * AVPlayerAudit —— AVPlayer 实例生命周期审计与超限告警。
 *
 * 系统 AVPlayer 实例上限约 16（超出易触发 5400101 No memory）。
 * 本模块统一接管 7 处 createAVPlayer 与 release，提供：
 *  - 进程级活跃 / 累计创建 / 累计释放 / 峰值 / 释放失败计数；
 *  - 活跃数接近上限时的 hilog 告警；
 *  - WeakSet 幂等记账，避免重复释放造成计数漂移；
 *  - snapshot() 供播放信息面板或诊断日志输出。
 *
 * 不改变原有播放逻辑，仅做可观测性与泄漏兜底。
 */
import { media } from '@kit.MediaKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const AUDIT_TAG: string = 'AVPlayerAudit';
const SOFT_LIMIT: number = 12;
const HARD_LIMIT: number = 16;

export class AVPlayerAudit {
  private static active: number = 0;
  private static created: number = 0;
  private static released: number = 0;
  private static peak: number = 0;
  private static releaseFailures: number = 0;
  private static readonly tracked: WeakSet<media.AVPlayer> = new WeakSet<media.AVPlayer>();

  /** 创建 AVPlayer 并记账 */
  static async create(tag: string): Promise<media.AVPlayer> {
    if (AVPlayerAudit.active >= HARD_LIMIT) {
      hilog.error(0x0001, AUDIT_TAG,
        'active AVPlayer reached hard limit %{public}d before %{public}s create', HARD_LIMIT, tag);
    } else if (AVPlayerAudit.active >= SOFT_LIMIT) {
      hilog.warn(0x0001, AUDIT_TAG,
        'active AVPlayer=%{public}d near limit before %{public}s create', AVPlayerAudit.active, tag);
    }
    const player: media.AVPlayer = await media.createAVPlayer();
    AVPlayerAudit.tracked.add(player);
    AVPlayerAudit.active++;
    AVPlayerAudit.created++;
    if (AVPlayerAudit.active > AVPlayerAudit.peak) {
      AVPlayerAudit.peak = AVPlayerAudit.active;
    }
    hilog.debug(0x0001, AUDIT_TAG, 'create %{public}s active=%{public}d peak=%{public}d',
      tag, AVPlayerAudit.active, AVPlayerAudit.peak);
    return player;
  }

  /** 释放 AVPlayer 并记账；重复释放同一实例不会造成计数漂移 */
  static async release(tag: string, player: media.AVPlayer | null): Promise<void> {
    if (player === null) { return; }
    const known: boolean = AVPlayerAudit.tracked.has(player);
    if (known) { AVPlayerAudit.tracked.delete(player); }
    try {
      await player.release();
      if (known) {
        AVPlayerAudit.active = Math.max(0, AVPlayerAudit.active - 1);
        AVPlayerAudit.released++;
      }
    } catch (e) {
      AVPlayerAudit.releaseFailures++;
      hilog.warn(0x0001, AUDIT_TAG, 'release %{public}s failed: %{public}s', tag, String(e));
    }
  }

  /** 一行式审计快照，便于 hilog 检索与播放信息诊断 */
  static snapshot(): string {
    return `AVPlayer active=${AVPlayerAudit.active} peak=${AVPlayerAudit.peak} ` +
      `created=${AVPlayerAudit.created} released=${AVPlayerAudit.released} ` +
      `releaseFail=${AVPlayerAudit.releaseFailures}`;
  }

  /** 输出当前审计快照到 hilog（info 级） */
  static logSnapshot(): void {
    hilog.info(0x0001, AUDIT_TAG, '%{public}s', AVPlayerAudit.snapshot());
  }
}
