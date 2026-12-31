/**
 * MpvMetrics —— mpv 侧可观测性指标采集。
 *
 * 与 AVPlayer 的 getPlaybackStatisticMetrics() 对齐，覆盖：
 *  - 首帧耗时（起播 → 首次 playing=true）
 *  - 卡顿次数与累计卡顿时长（buffering true→false 视为一次卡顿）
 *  - 丢帧 / 输出延迟帧 / 音画 PTS 延迟
 *  - demuxer 缓存字节与缓存末端（demuxer-cache-state）
 *
 * 指标只服务于播放信息面板与诊断日志，不改变播放行为；所有属性读取均失败安全。
 */
import { MpvLib } from '@mpv-ohos/mpv-arkts';

export class MpvDemuxerCache {
  cacheBytes: number = 0;
  cacheEnd: number = 0;
  readaheadEnd: number = 0;
}

export class MpvMetrics {
  private loadStartMs: number = 0;
  private firstFrameMs: number = 0;
  private firstFrameReported: boolean = false;
  private stallCount: number = 0;
  private stallTotalMs: number = 0;
  private stallStartMs: number = 0;

  /** 每次 open 前调用，清零上一片的统计 */
  reset(): void {
    this.loadStartMs = Date.now();
    this.firstFrameMs = 0;
    this.firstFrameReported = false;
    this.stallCount = 0;
    this.stallTotalMs = 0;
    this.stallStartMs = 0;
  }

  /** 事件流 playing=true 时调用，记录首帧耗时 */
  onPlaying(value: boolean): void {
    if (!value || this.firstFrameReported || this.loadStartMs <= 0) { return; }
    this.firstFrameReported = true;
    this.firstFrameMs = Math.max(0, Date.now() - this.loadStartMs);
  }

  /** 事件流 buffering 变化时调用，统计卡顿次数和累计时长 */
  onBuffering(value: boolean): void {
    const now: number = Date.now();
    if (value) {
      if (this.stallStartMs <= 0) { this.stallStartMs = now; }
      return;
    }
    if (this.stallStartMs > 0) {
      this.stallTotalMs += Math.max(0, now - this.stallStartMs);
      this.stallStartMs = 0;
      this.stallCount++;
    }
  }

  /** 生成与系统播放器对齐的指标行，用于播放信息面板追加展示 */
  describe(native: MpvLib): string[] {
    const lines: string[] = [];
    if (this.firstFrameMs > 0) {
      lines.push(`首帧耗时：${this.firstFrameMs.toFixed(0)} ms`);
    }
    const liveStallMs: number = this.stallStartMs > 0
      ? Math.max(0, Date.now() - this.stallStartMs) : 0;
    lines.push(`卡顿：${this.stallCount} 次 · ${((this.stallTotalMs + liveStallMs) / 1000).toFixed(1)} 秒`);

    const dropped: number = MpvMetrics.readNumber(native, 'frame-drop-count');
    const delayed: number = MpvMetrics.readNumber(native, 'vo-delayed-frame-count');
    if (dropped > 0 || delayed > 0) {
      lines.push(`丢帧：${dropped} · 延迟帧：${delayed}`);
    }
    const ptsDelay: number = MpvMetrics.readNumber(native, 'audio-pts-delay');
    if (ptsDelay !== 0) {
      lines.push(`音画 PTS 延迟：${(ptsDelay * 1000).toFixed(0)} ms`);
    }

    const cache: MpvDemuxerCache = MpvMetrics.readDemuxerCache(native);
    if (cache.cacheBytes > 0 || cache.cacheEnd > 0) {
      lines.push(`demuxer 缓存：${(cache.cacheBytes / 1024 / 1024).toFixed(1)} MiB · 末端 ${cache.cacheEnd.toFixed(1)} s`);
    }
    return lines;
  }

  private static readNumber(native: MpvLib, name: string): number {
    try {
      const raw: string = native.getPropertyString(name);
      if (raw === undefined || raw === null || raw.length === 0) { return 0; }
      const n: number = Number(raw);
      return Number.isFinite(n) ? n : 0;
    } catch (_e) {
      return 0;
    }
  }

  private static readDemuxerCache(native: MpvLib): MpvDemuxerCache {
    const out: MpvDemuxerCache = new MpvDemuxerCache();
    try {
      const node: Object = native.commandWithReturn(['get_property', 'demuxer-cache-state']);
      if (!(node instanceof Map)) { return out; }
      const map: Map<string, Object> = node as Map<string, Object>;
      const bytes: Object | undefined = map.get('cache-bytes');
      const end: Object | undefined = map.get('cache-end');
      const readahead: Object | undefined = map.get('readahead-end');
      if (typeof bytes === 'number' && Number.isFinite(bytes)) { out.cacheBytes = bytes; }
      if (typeof end === 'number' && Number.isFinite(end)) { out.cacheEnd = end; }
      if (typeof readahead === 'number' && Number.isFinite(readahead)) { out.readaheadEnd = readahead; }
    } catch (_e) {
      // demuxer-cache-state 在首帧前或未启用缓存时可能不可用
    }
    return out;
  }
}
