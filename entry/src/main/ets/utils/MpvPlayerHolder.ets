import { MpvLogLevel, Player, PlayerConfig } from '@mpv-ohos/mpv-arkts';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { PreferencesUtil, getInjectedContext } from './PreferencesUtil';

const CONF_VERSION: string = 'tvbox-mpv-conf: 2';

/** 硬解按「编码 + 分辨率档位」黑名单，避免单个片源异常导致全局永久关闭硬解 */
const HWDEC_BLACKLIST_KEY: string = 'mpv_hwdec_blacklist_v1';
const HWDEC_BLACKLIST_MAX: number = 32;
const HWDEC_BLACKLIST_TTL_MS: number = 30 * 24 * 3600 * 1000;

/** 按分辨率/码率划分的缓存档位（低档不预分配，按需增长） */
interface MpvBufferTier {
  key: string;
  maxBytes: string;
  backBytes: string;
  readaheadSecs: string;
  hysteresisSecs: string;
}

const BUFFER_TIER_4K: MpvBufferTier = {
  key: '4k', maxBytes: '268435456', backBytes: '67108864', readaheadSecs: '20', hysteresisSecs: '20'
};
const BUFFER_TIER_1080P: MpvBufferTier = {
  key: '1080p', maxBytes: '134217728', backBytes: '33554432', readaheadSecs: '12', hysteresisSecs: '12'
};
const BUFFER_TIER_SD: MpvBufferTier = {
  key: 'sd', maxBytes: '67108864', backBytes: '16777216', readaheadSecs: '6', hysteresisSecs: '6'
};

/**
 * 起播/缓存调优参数（v2：兼顾首帧与持续播放流畅度）。
 *
 * v1 为了首帧快与降低内存，把 demuxer-max-bytes 压到 64MiB（其中 back-bytes 占 32MiB，
 * 前向仅剩 32MiB）、readahead 压到 6s、lavf 探测压到 256KB/0.4s + nostreams。
 * 实测在 4K 原画（20~50Mbps）下前向缓存只够 5~13 秒，网络稍有抖动就触发
 * cache-pause 暂停，体感明显不如系统 AVPlayer（系统缓冲窗口通常 20~30 秒以上）。
 *
 * v2 调整：
 * - demuxer-max-bytes 64MiB -> 256MiB、max-back-bytes 32MiB -> 64MiB，前向可用 192MiB，
 *   4K 50Mbps 约 30 秒缓冲；低码率按需增长，不会预分配 256MiB。
 * - demuxer-readahead-secs 6 -> 20，并设 hysteresis=20 减少缓存满后反复断连重连。
 * - cache-pause-wait=2，容忍 2 秒内短暂带宽抖动而不立刻暂停播放。
 * - lavf 探测 256KB/0.4s -> 2MiB/1s、probe-info 恢复 auto，保证大码率容器/索引可靠识别，
 *   仍显著快于 mpv 默认 5MB/1.5s，首帧开销可控。
 *
 * 注意：hwdec 与画面比例（keepaspect-window）由 PlayerConfig / 页面控制，不写进 conf。
 */
const CONF_TEXT: string = [
  `# ${CONF_VERSION}`,
  '# 由 MpvPlayerHolder 自动生成，请勿手改',
  'cache=yes',
  'stream-buffer-size=4MiB',
  'demuxer-max-bytes=256MiB',
  'demuxer-max-back-bytes=64MiB',
  'demuxer-readahead-secs=20',
  'demuxer-hysteresis-secs=20',
  'demuxer-lavf-probesize=2097152',
  'demuxer-lavf-analyzeduration=1',
  'demuxer-lavf-probe-info=auto',
  'cache-pause-initial=no',
  'cache-pause=yes',
  'cache-pause-wait=2',
  'demuxer-seekable-cache=yes',
  'hr-seek=no'
].join('\n');

/** 编解码参数探测失败后的一次性兜底探测窗口（仅重试生效，不影响常规首帧速度） */
const DEEP_PROBE_PROBESIZE: string = '8388608';
const DEEP_PROBE_ANALYZEDURATION: string = '5';
const DEFAULT_PROBE_PROBESIZE: string = '2097152';
const DEFAULT_PROBE_ANALYZEDURATION: string = '1';

/** 需要在 onReady 回读并自愈的运行期参数 */
const TUNING_EXPECT: Map<string, string> = new Map<string, string>([
  ['cache', 'yes'],
  ['stream-buffer-size', '4194304'],
  ['demuxer-max-bytes', '268435456'],
  ['demuxer-max-back-bytes', '67108864'],
  ['demuxer-readahead-secs', '20'],
  ['demuxer-hysteresis-secs', '20'],
  ['demuxer-lavf-probesize', '2097152'],
  ['demuxer-lavf-analyzeduration', '1'],
  ['demuxer-lavf-probe-info', 'auto'],
  ['cache-pause-initial', 'no'],
  ['cache-pause', 'yes'],
  ['cache-pause-wait', '2'],
  ['hr-seek', 'no']
]);

/** 字幕样式预设：0 标准 / 1 大字 / 2 粗描边 / 3 半透明底 */
const SUB_STYLE_FONT: number[] = [50, 66, 50, 50];
const SUB_STYLE_OUTLINE: number[] = [3, 3, 5, 3];
const SUB_STYLE_BG: string[] = ['#00000000', '#00000000', '#00000000', '#8C000000'];

/**
 * mpv 播放器单例：必须在 JVM native 库加载前创建。
 * HarmonyOS 同进程内先加载 JVM 再调用 mpv_create() 会返回 null。
 *
 * 硬解必须使用鸿蒙原生 OHCodec（ohcodec）：mpv-arkts 的 PlayerConfig 默认即为
 * hwdec=ohcodec + hwdec-codecs=h264,hevc,...，与系统 AVPlayer 共用同一套解码器。
 * 若改成 auto-safe/auto，会落到 Android 遗留的 mediacodec 或纯软解，
 * MP4（H.264/HEVC）会出现首帧慢、卡顿、黑屏等稳定性问题。
 */
export class MpvPlayerHolder {
  private static instance: Player | null = null;
  private static readonly HWDEC_OHOS: string = 'ohcodec';
  private static tuningVerified: boolean = false;
  private static activeBufferTier: string = '';

  /** 读取用户硬解偏好：仅尊重用户在设置页手动关闭的选择，避免旧版自动回落永久禁用硬解 */
  static hwdecEnabled(): boolean {
    try {
      if (!PreferencesUtil.getBoolSync('mpv_hwdec_manual', false)) {
        return true;
      }
      return PreferencesUtil.getBoolSync('mpv_hwdec', true);
    } catch (_e) { return true; }
  }

  /** 当前生效的 hwdec 模式，供日志与诊断使用 */
  static hwdecMode(): string {
    return MpvPlayerHolder.hwdecEnabled() ? MpvPlayerHolder.HWDEC_OHOS : 'no';
  }

  /** 按「编码 + 分辨率档位」生成黑名单 key，例如 hevc|4k / h264|1080p */
  static hwdecProfileKey(codec: string, width: number, height: number): string {
    const raw: string = codec.toLowerCase().trim();
    const name: string = raw.length > 0 ? (raw.split(/[\s,/]+/)[0] || 'unknown') : 'unknown';
    const tier: string = (width >= 3840 || height >= 2160) ? '4k' : ((width >= 1920 || height >= 1080) ? '1080p' : 'sd');
    return `${name}|${tier}`;
  }

  /** 读取未过期的硬解黑名单 */
  private static readHwdecBlacklist(): Record<string, number> {
    try {
      const raw: string = PreferencesUtil.getSync(HWDEC_BLACKLIST_KEY, '{}');
      const obj: Object = JSON.parse(raw) as Object;
      const out: Record<string, number> = {};
      const now: number = Date.now();
      for (const k of Object.keys(obj)) {
        const ts: number = Number((obj as Record<string, number>)[k]);
        if (Number.isFinite(ts) && now - ts < HWDEC_BLACKLIST_TTL_MS) { out[k] = ts; }
      }
      return out;
    } catch (_e) {
      return {};
    }
  }

  /** 针对当前片源画像判断是否允许硬解；用户手动关闭硬解始终优先 */
  static hwdecEnabledFor(codec: string, width: number, height: number): boolean {
    if (!MpvPlayerHolder.hwdecEnabled()) { return false; }
    const key: string = MpvPlayerHolder.hwdecProfileKey(codec, width, height);
    return MpvPlayerHolder.readHwdecBlacklist()[key] === undefined;
  }

  /** 记录一次硬解异常（仅影响相同编码+档位，30 天后自动失效） */
  static markHwdecBlocked(codec: string, width: number, height: number): void {
    const key: string = MpvPlayerHolder.hwdecProfileKey(codec, width, height);
    const list: Record<string, number> = MpvPlayerHolder.readHwdecBlacklist();
    list[key] = Date.now();
    const keys: string[] = Object.keys(list);
    if (keys.length > HWDEC_BLACKLIST_MAX) {
      keys.sort((a: string, b: string): number => list[a] - list[b]);
      const keep: number = HWDEC_BLACKLIST_MAX;
      const trimmed: Record<string, number> = {};
      for (let i: number = keys.length - keep; i < keys.length; i++) {
        trimmed[keys[i]] = list[keys[i]];
      }
      PreferencesUtil.put(HWDEC_BLACKLIST_KEY, JSON.stringify(trimmed)).catch((): void => {});
      return;
    }
    PreferencesUtil.put(HWDEC_BLACKLIST_KEY, JSON.stringify(list)).catch((): void => {});
  }

  /** 起播前按片源画像同步运行期 hwdec 属性，避免上一条片源的软解降级污染后续播放 */
  static syncHwdecFor(codec: string, width: number, height: number): boolean {
    const enable: boolean = MpvPlayerHolder.hwdecEnabledFor(codec, width, height);
    MpvPlayerHolder.setHwdec(enable);
    return enable;
  }

  /** 按分辨率与码率选择缓存档位：4K 256MiB/20s、1080p 128MiB/12s、标清 64MiB/6s */
  static resolveBufferTier(width: number, height: number, bitrateKbps: number): MpvBufferTier {
    if (width >= 3840 || height >= 2160 || bitrateKbps >= 20000) { return BUFFER_TIER_4K; }
    if (width >= 1920 || height >= 1080 || bitrateKbps >= 6000) { return BUFFER_TIER_1080P; }
    return BUFFER_TIER_SD;
  }

  /**
   * 视频参数就绪后应用对应缓存档位，只调整缓存窗口四项；
   * stream-buffer-size=4MiB、cache-pause-wait=2 与深度探测窗口保持不变。
   * 档位未变化时直接返回，避免 videoParams 重复触发属性写入。
   */
  static applyBufferTierFor(width: number, height: number, bitrateKbps: number): void {
    const tier: MpvBufferTier = MpvPlayerHolder.resolveBufferTier(width, height, bitrateKbps);
    if (MpvPlayerHolder.activeBufferTier === tier.key) { return; }
    MpvPlayerHolder.activeBufferTier = tier.key;
    if (MpvPlayerHolder.instance === null) { return; }
    const pairs: string[][] = [
      ['demuxer-max-bytes', tier.maxBytes],
      ['demuxer-max-back-bytes', tier.backBytes],
      ['demuxer-readahead-secs', tier.readaheadSecs],
      ['demuxer-hysteresis-secs', tier.hysteresisSecs]
    ];
    for (const pair of pairs) {
      try {
        MpvPlayerHolder.instance.native.command(['set', pair[0], pair[1]]);
      } catch (_e) {}
    }
    hilog.info(0x0001, 'MpvPlayerHolder',
      'buffer tier=%{public}s %{public}x%{public} %{public}dkbps max=%{public}s back=%{public}s readahead=%{public}s',
      tier.key, width, height, Math.round(bitrateKbps), tier.maxBytes, tier.backBytes, tier.readaheadSecs);
  }

  /** 直播档位：控制前向缓冲与延迟（前向 64MiB / 8s），同时保留 cache-pause-wait=2 抖动容忍 */
  static applyLiveBufferTier(): void {
    MpvPlayerHolder.activeBufferTier = 'live';
    if (MpvPlayerHolder.instance === null) { return; }
    const pairs: string[][] = [
      ['demuxer-max-bytes', '67108864'],
      ['demuxer-max-back-bytes', '16777216'],
      ['demuxer-readahead-secs', '8'],
      ['demuxer-hysteresis-secs', '8']
    ];
    for (const pair of pairs) {
      try {
        MpvPlayerHolder.instance.native.command(['set', pair[0], pair[1]]);
      } catch (_e) {}
    }
    hilog.info(0x0001, 'MpvPlayerHolder', 'buffer tier=live max=67108864 back=16777216 readahead=8');
  }

  /** 确保沙箱内 mpv.conf 存在且为当前版本，返回 configDir（失败返回空串，不阻断播放） */
  private static ensureConfigDir(): string {
    try {
      const ctx: common.UIAbilityContext | null = getInjectedContext();
      if (ctx === null) { return ''; }
      const dir: string = ctx.filesDir + '/mpvconf';
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir);
      }
      const confPath: string = dir + '/mpv.conf';
      let text: string = '';
      if (fileIo.accessSync(confPath)) {
        const stat: fileIo.Stat = fileIo.statSync(confPath);
        const file: fileIo.File = fileIo.openSync(confPath, fileIo.OpenMode.READ_ONLY);
        try {
          const buf: ArrayBuffer = new ArrayBuffer(stat.size);
          const n: number = fileIo.readSync(file.fd, buf);
          text = new util.TextDecoder('utf-8').decodeToString(new Uint8Array(buf, 0, n));
        } finally {
          fileIo.closeSync(file);
        }
      }
      if (text.indexOf(CONF_VERSION) < 0) {
        const wfile: fileIo.File = fileIo.openSync(confPath,
          fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
        try {
          const encoded: Uint8Array = new util.TextEncoder().encodeInto(CONF_TEXT);
          const buf: ArrayBuffer = new ArrayBuffer(encoded.length);
          new Uint8Array(buf).set(encoded);
          let written: number = 0;
          while (written < encoded.length) {
            const n: number = fileIo.writeSync(wfile.fd, buf, { offset: written, length: encoded.length - written });
            if (n <= 0) { break; }
            written += n;
          }
        } finally {
          fileIo.closeSync(wfile);
        }
      }
      return dir;
    } catch (e) {
      hilog.warn(0x0001, 'MpvPlayerHolder', 'ensure config dir failed: %{public}s', String(e));
      return '';
    }
  }

  /** 内核就绪后回读调优参数，不一致则自愈并打一行诊断日志（每进程只执行一次） */
  static verifyTuning(player: Player): void {
    if (MpvPlayerHolder.tuningVerified) { return; }
    MpvPlayerHolder.tuningVerified = true;
    const line: string[] = [];
    TUNING_EXPECT.forEach((want: string, key: string): void => {
      let actual: string = '?';
      try {
        actual = player.native.getPropertyString(key);
      } catch (_e) {
        actual = '?';
      }
      // mpv 对浮点属性可能回读 "0.400000"，按数值比较避免误判为未生效
      let matched: boolean = actual === want;
      if (!matched) {
        const a: number = Number(actual);
        const w: number = Number(want);
        if (Number.isFinite(a) && Number.isFinite(w) && Math.abs(a - w) < 1e-6) {
          matched = true;
        }
      }
      if (!matched) {
        try {
          player.native.command(['set', key, want]);
          line.push(`${key}=${actual}->${want}`);
        } catch (_e2) {
          line.push(`${key}=${actual}!(readonly)`);
        }
      } else {
        line.push(`${key}=${actual}`);
      }
    });
    hilog.info(0x0001, 'MpvPlayerHolder', 'mpv tuned: %{public}s', line.join(' '));
    MpvPlayerHolder.applySubStyle(player);
  }

  static subStylePreset(): number {
    try {
      const n: number = Number(PreferencesUtil.getSync('mpv_sub_style', '0'));
      return Number.isFinite(n) ? Math.max(0, Math.min(3, Math.round(n))) : 0;
    } catch (_e) { return 0; }
  }

  static setSubStylePreset(preset: number): void {
    const next: number = Math.max(0, Math.min(3, Math.round(preset)));
    PreferencesUtil.put('mpv_sub_style', String(next)).catch((): void => {});
    if (MpvPlayerHolder.instance !== null) {
      MpvPlayerHolder.applySubStyle(MpvPlayerHolder.instance);
    }
  }

  /**
   * 应用 libass 字幕样式（运行时属性，不重开流）。
   * 用 command(['set', name, val]) 走字符串解析：sub-font-size / sub-pos / sub-border-size
   * 是 double 属性，直接 setProperty 传整型可能被内核静默拒绝。
   */
  static applySubStyle(player: Player): void {
    const idx: number = MpvPlayerHolder.subStylePreset();
    const outline: number = SUB_STYLE_OUTLINE[idx];
    const bg: string = SUB_STYLE_BG[idx];
    const names: string[] = ['sub-font-size', 'sub-pos', 'sub-margin-y', 'sub-border-size',
      'sub-shadow-offset', 'sub-border-style', 'sub-back-color'];
    const vals: string[] = [String(SUB_STYLE_FONT[idx]), '100', '10', String(outline),
      outline > 0 ? '2' : '0', bg === '#00000000' ? 'outline-and-shadow' : 'background-box', bg];
    const failed: string[] = [];
    for (let i: number = 0; i < names.length; i++) {
      try {
        player.native.command(['set', names[i], vals[i]]);
      } catch (_e) {
        failed.push(names[i]);
      }
    }
    hilog.info(0x0001, 'MpvPlayerHolder', 'mpv sub style preset=%{public}d font=%{public}s failed=%{public}s',
      idx, vals[0], failed.join(','));
  }

  static ensure(): Player {
    if (MpvPlayerHolder.instance === null) {
      const configDir: string = MpvPlayerHolder.ensureConfigDir();
      const config = new PlayerConfig({
        configDir: configDir.length > 0 ? configDir : undefined,
        hwdec: MpvPlayerHolder.hwdecEnabled(),
        osc: false,
        osd: false,
        logLevel: MpvLogLevel.Warn,
        onReady: (): void => {
          hilog.info(0x0001, 'MpvPlayerHolder', 'mpv onReady fired');
          // onReady 可能在构造函数返回前触发，延迟一拍避免拿到尚未赋值的单例
          setTimeout((): void => {
            if (MpvPlayerHolder.instance !== null) {
              MpvPlayerHolder.verifyTuning(MpvPlayerHolder.instance);
            }
          }, 0);
        }
      });
      MpvPlayerHolder.instance = new Player(config);
      hilog.info(0x0001, 'MpvPlayerHolder', 'mpv player created configDir=%{public}s',
        configDir.length > 0 ? configDir : '(none)');
      // 兜底：部分固件/版本 native onReady 回调不会触发，构造后延时补一次回读自愈
      setTimeout((): void => {
        if (!MpvPlayerHolder.tuningVerified && MpvPlayerHolder.instance !== null) {
          MpvPlayerHolder.verifyTuning(MpvPlayerHolder.instance);
        }
      }, 500);
      // 鸿蒙端没有 youtube-dl/yt-dlp：不禁用会让无扩展名的直链（如 /capp1）被 ytdl_hook 当成网页源解析失败
      try {
        MpvPlayerHolder.instance.native.setProperty('options/ytdl', 'no');
      } catch (_e) {}
      // 显式固定为鸿蒙 OHCodec 零拷贝硬解，异常时由 mpv 自动回落软解
      try {
        MpvPlayerHolder.instance.native.setProperty('hwdec', MpvPlayerHolder.hwdecMode());
      } catch (_e) {}
    }
    return MpvPlayerHolder.instance;
  }

  /** 运行期切换硬件解码（ohcodec / no），无需重建 Player */
  static setHwdec(enabled: boolean): void {
    if (MpvPlayerHolder.instance === null) { return; }
    try {
      MpvPlayerHolder.instance.native.setProperty('hwdec', enabled ? MpvPlayerHolder.HWDEC_OHOS : 'no');
    } catch (_e) {}
  }

  /** 下一次 open 单发启用放宽后的 lavf 探测窗口（默认仍为 2MiB/1s） */
  private static deepProbeArmed: boolean = false;

  static armDeepProbeForNextOpen(): void {
    MpvPlayerHolder.deepProbeArmed = true;
    hilog.info(0x0001, 'MpvPlayerHolder', 'deep lavf probe armed for next open');
  }

  /** openMedia 在 player.open 前调用：消费一次性深度探测标记，并恢复默认探测窗口 */
  static consumeDeepProbe(): boolean {
    const deep: boolean = MpvPlayerHolder.deepProbeArmed;
    MpvPlayerHolder.deepProbeArmed = false;
    MpvPlayerHolder.setLavfProbe(deep ? DEEP_PROBE_PROBESIZE : DEFAULT_PROBE_PROBESIZE,
      deep ? DEEP_PROBE_ANALYZEDURATION : DEFAULT_PROBE_ANALYZEDURATION);
    return deep;
  }

  private static setLavfProbe(probesize: string, analyzeduration: string): void {
    if (MpvPlayerHolder.instance === null) { return; }
    try {
      MpvPlayerHolder.instance.native.command(['set', 'demuxer-lavf-probesize', probesize]);
      MpvPlayerHolder.instance.native.command(['set', 'demuxer-lavf-analyzeduration', analyzeduration]);
      hilog.info(0x0001, 'MpvPlayerHolder',
        'lavf probe probesize=%{public}s analyzeduration=%{public}s', probesize, analyzeduration);
    } catch (e) {
      hilog.warn(0x0001, 'MpvPlayerHolder', 'set lavf probe failed: %{public}s', String(e));
    }
  }

  /**
   * 设置自定义 HTTP 请求头（绕开 mpv-arkts 1.0.0 Media.httpHeaders 的 %n% 编码缺陷）。
   *
   * 上游 Player.open() 把每个头拼成 "%<字节数>%<Name: Value>" 再用逗号连接，
   * 塞进 http-header-fields 字符串列表；但 mpv 0.41 的列表解析只处理反斜杠转义，
   * 不解码 %n%，导致 curl 实际发出 "%361%Authorization: Bearer ..." 这类畸形头，
   * 带鉴权的源（如次元城 cycstream）直接 Failed to open。
   * 这里按 mpv 原生 string-list 语法写入，逗号/反斜杠用反斜杠转义。
   */
  static setHttpHeaders(headers: Map<string, string>): void {
    const player: Player = MpvPlayerHolder.ensure();
    const items: string[] = [];
    headers.forEach((value: string, name: string): void => {
      if (name.length === 0) { return; }
      const safeName: string = name.replace(/\\/g, '\\\\').replace(/,/g, '\\,');
      const safeValue: string = value.replace(/\\/g, '\\\\').replace(/,/g, '\\,');
      items.push(safeName + ': ' + safeValue);
    });
    try {
      if (items.length === 0) {
        player.native.command(['change-list', 'http-header-fields', 'clr', '']);
      } else {
        player.native.command(['change-list', 'http-header-fields', 'set', items.join(',')]);
      }
    } catch (e) {
      hilog.warn(0x0001, 'MpvPlayerHolder', 'set http headers failed: %{public}s', String(e));
    }
  }

  static stopPlaying(): void {
    if (MpvPlayerHolder.instance === null) { return; }
    try { MpvPlayerHolder.instance.stop(); } catch (_e) {}
  }

  /** 后台兜底暂停标记：避免重复暂停、也避免把用户原本手动暂停的播放误恢复 */
  private static pausedByBackground: boolean = false;

  /** 后台兜底暂停（仅在用户关闭悬浮/小窗播放时调用，保证后台不残留声音） */
  static pauseForBackground(): void {
    if (MpvPlayerHolder.instance === null || MpvPlayerHolder.pausedByBackground) { return; }
    try {
      MpvPlayerHolder.instance.native.command(['set', 'pause', 'yes']);
      MpvPlayerHolder.pausedByBackground = true;
      hilog.info(0x0001, 'MpvPlayerHolder', 'pause for background');
    } catch (e) {
      hilog.warn(0x0001, 'MpvPlayerHolder', 'pause for background failed: %{public}s', String(e));
    }
  }

  /** 回前台恢复播放（仅恢复被后台兜底暂停的那一次） */
  static resumeFromBackground(): void {
    if (MpvPlayerHolder.instance === null || !MpvPlayerHolder.pausedByBackground) { return; }
    MpvPlayerHolder.pausedByBackground = false;
    try {
      MpvPlayerHolder.instance.native.command(['set', 'pause', 'no']);
      hilog.info(0x0001, 'MpvPlayerHolder', 'resume from background');
    } catch (e) {
      hilog.warn(0x0001, 'MpvPlayerHolder', 'resume from background failed: %{public}s', String(e));
    }
  }
}
