/**
 * IJKPlayerPage —— 基于 @ohos/ijkplayer 2.0.13 的独立第三播放内核页面。
 *
 * 功能与交互对标 MpvPlayerPage：顶部信息栏、弹幕、封面转场、缓冲遮罩、进度条、
 * 选集/侧栏、倍速、声道与响度、音轨、字幕（内嵌轨道 + 外挂 SRT/ASS/VTT）、
 * 片头片尾跳过、音画/字幕延迟、播放信息与截图预览、A-B 循环、循环/随机、
 * 锁屏、手势亮度/音量/快进快退/长按 2x、投屏、听视频、历史续播、横竖屏切换。
 *
 * 与 mpv 内核的能力差异（受 @ohos/ijkplayer NAPI 约束，界面保持同构并给出明确提示）：
 *  - 音效：ijk 无音频滤镜链，改为左右声道平衡 + 增益预设（setVolume 实时生效）；
 *  - 音频延迟：ijk 未提供独立音频偏移属性，延迟面板仅字幕延迟可调；
 *  - 字幕：外挂字幕由页面解析 SRT/ASS/VTT 并按播放位置渲染，内嵌轨道走 selectTrack/deselectTrack；
 *  - 截图：ijk.screenshot() 在 BUFFER 解码模式下可用，含字幕截图附带当前字幕文本提示。
 */
import { router, promptAction, PiPWindow, display, window } from '@kit.ArkUI';
import { pasteboard } from '@kit.BasicServicesKit';
import { AVCastPicker } from '@kit.AVSessionKit';
import { AVCastPickerState } from '@ohos.multimedia.avCastPickerParam';
import { audio } from '@kit.AudioKit';
import { statistics } from '@kit.NetworkKit';
import { common, bundleManager } from '@kit.AbilityKit';
import { IjkMediaPlayer, MessageType, InterruptHintType, InterruptEvent,
  OnPreparedListener, OnCompletionListener, OnVideoSizeChangedListener,
  OnBufferingUpdateListener, OnErrorListener, OnInfoListener, OnSeekCompleteListener } from '@ohos/ijkplayer';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';
import fs from '@ohos.file.fs';

import { OrientationManager } from '../utils/OrientationManager';
import { Palette } from '../utils/ThemeManager';
import { PreferencesUtil } from '../utils/PreferencesUtil';
import { MpvPlayerHolder } from '../utils/MpvPlayerHolder';
import { showPlayerGestureHintOnce } from '../utils/PlayerGestureHint';
import { VideoSkipConfig, loadVideoSkipConfig as loadSkipCfg, saveVideoSkipConfig as saveSkipCfg } from '../utils/VideoSkipConfig';
import { SourceViewModel } from '../viewmodel/SourceViewModel';
import { HistoryRepository } from '../data/Database';
import { SubtitleService, SubtitleCandidate } from '../utils/SubtitleService';
import { DanmakuService, DanmakuItem, DEFAULT_DANMAKU_API } from '../utils/DanmakuService';
import { DanmakuView } from '../components/DanmakuView';
import { VerticalBreakpoint, Breakpoint, BP_SM, getBreakpoint, isLandscape, isWide } from '../utils/ScreenAdapter';
import { EpisodeSidePanel } from '../components/EpisodeSidePanel';
import { PlayerTopBar } from '../components/PlayerTopBar';
import { PlayerErrorState } from '../components/PlayerErrorState';
import { ArrayDataSource } from '../components/ListDataSource';
import { ResponsiveWindowObserver } from '../utils/ResponsiveWindowObserver';
import { SafeAreaBinding } from '../utils/SafeAreaHelper';
import { PlayerSystemBars } from '../utils/PlayerSystemBars';
import { PlaybackTimerBag } from '../utils/PlaybackTimerBag';
import { PageNav } from '../components/PageNav';
import { BottomSheet } from '../components/BottomSheet';
import { PlayerTrackOption } from '../model/PlayerTrack';
import { MpvProgressControl, PlaybackProgressV2 } from '../components/PlayerProgressV2';
import { PlaybackClock } from '../utils/PlaybackClock';
import { loadDanmakuPrefs, DanmakuPrefs } from '../utils/PlayerPreferenceLoader';
import { PlayerHistorySaver } from '../utils/PlayerHistorySaver';
import { decideSkipSeek, SkipSeekDecision } from '../utils/VideoSkipDecision';
import { SubtitleSession } from '../utils/SubtitleSession';
import { CastSessionHelper } from '../utils/CastSessionHelper';
import { resolvePlaybackUrl } from '../utils/PlaybackUrlResolver';
import { switchPlaybackEngine, SwitchEpisode } from '../playback/EngineSwitchLauncher';
import { ENGINE_IJK } from '../playback/PlayerEngineRouter';
import { AudioMediaSessionBridge, AudioMediaSessionHooks, AudioMediaPlaybackState } from '../playback/AudioMediaSessionBridge';
import { AudioSessionHolder } from '../playback/AudioSession';
import { isListenVideoEnabled } from '../utils/ListenVideoMode';
import { PiPStopWatcher } from '../utils/PiPStopWatcher';

const DOMAIN: number = 0x0001;
const TAG: string = 'IJKPlayerPage';
const SURFACE_ID: string = 'ijk_surface';
const IJK_CAT_FORMAT: string = IjkMediaPlayer.OPT_CATEGORY_FORMAT;
const IJK_CAT_PLAYER: string = IjkMediaPlayer.OPT_CATEGORY_PLAYER;
const NV12_OVERLAY_FORMAT: string = '842094158';

/** ijkplayer OnInfoListener 消息码（见 @ohos/ijkplayer README.md「OnInfoListener Callback Values」） */
const INFO_VIDEO_RENDERING_START: number = 3;
const INFO_BUFFERING_START: number = 701;
const INFO_BUFFERING_END: number = 702;

/** 音效预设：ijk 通过 setVolume(left, right) 实现声道与响度调节 */
const IJK_SOUND_PRESETS: string[] = ['原声', '人声居中', '左声道', '右声道', '轻声', '响度增强'];

const LOCK_BUTTON_AUTO_HIDE_MS: number = 5000;

interface IjkEpisode {
  name: string;
  url: string;
}

interface IjkPlayerParams {
  url: string;
  title?: string;
  headers?: Record<string, string>;
  resolved?: boolean;
  forceSourceParse?: boolean;
  resumeMs?: number;
  episodes?: IjkEpisode[];
  epIndex?: number;
  sourceKey?: string;
  flag?: string;
  vodId?: string;
  name?: string;
  pic?: string;
  speed?: number;
}

/** 外挂字幕时间轴条目 */
interface SubtitleCue {
  startMs: number;
  endMs: number;
  text: string;
}

/** 失败页一键回退系统内核时回传主进程 PlayerPage 的参数 */
interface IjkMagnetForwardParams {
  url: string;
  title: string;
  headers: Record<string, string>;
  epIndex: number;
  sourceKey: string;
  flag: string;
  vodId: string;
  name: string;
  pic: string;
  speed: number;
}

interface IjkSystemFallbackParams {
  forceSystemEngine: boolean;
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
  speed: number;
}

/** 与 MpvPlayerPage 同款封面缓存文件名哈希 */
function coverCacheKey(raw: string): string {
  let h1: number = 0x811c9dc5;
  let h2: number = 0x01000193;
  for (let i: number = 0; i < raw.length; i++) {
    const c: number = raw.charCodeAt(i);
    h1 = ((h1 ^ c) * 0x01000193) >>> 0;
    h2 = ((h2 + c) * 0x85ebca6b) >>> 0;
  }
  return ('00000000' + h1.toString(16)).slice(-8) + ('00000000' + h2.toString(16)).slice(-8);
}

function parseSubTimestamp(raw: string): number {
  const m: RegExpMatchArray | null = raw.match(/(\d+):(\d+):(\d+)[,.](\d+)/);
  if (m === null) { return -1; }
  return Number(m[1]) * 3600000 + Number(m[2]) * 60000 + Number(m[3]) * 1000 + Number(m[4]);
}

/** 解析 SRT / VTT / ASS 文案为时间轴；失败返回空数组，不阻断播放 */
function parseSubtitleText(text: string): SubtitleCue[] {
  const out: SubtitleCue[] = [];
  const lines: string[] = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n');
  const isAss: boolean = text.indexOf('[Script Info]') >= 0 || text.indexOf('Dialogue:') >= 0;
  if (isAss) {
    for (const line of lines) {
      if (!line.startsWith('Dialogue:')) { continue; }
      const parts: string[] = line.split(',');
      if (parts.length < 10) { continue; }
      const startMs: number = parseSubTimestamp(parts[1].trim());
      const endMs: number = parseSubTimestamp(parts[2].trim());
      if (startMs < 0 || endMs <= startMs) { continue; }
      let body: string = parts.slice(9).join(',').trim();
      body = body.replace(/\\N/g, '\n').replace(/\{[^}]*\}/g, '').trim();
      if (body.length > 0) { out.push({ startMs: startMs, endMs: endMs, text: body }); }
    }
    return out;
  }
  let i: number = 0;
  while (i < lines.length) {
    const line: string = lines[i].trim();
    if (line.indexOf('-->') >= 0) {
      const span: string[] = line.split('-->');
      const startMs: number = parseSubTimestamp(span[0].trim());
      const endMs: number = parseSubTimestamp(span[1].trim().split(' ')[0]);
      i++;
      const body: string[] = [];
      while (i < lines.length && lines[i].trim().length > 0) {
        body.push(lines[i].trim());
        i++;
      }
      if (startMs >= 0 && endMs > startMs && body.length > 0) {
        out.push({ startMs: startMs, endMs: endMs, text: body.join('\n') });
      }
      continue;
    }
    i++;
  }
  return out;
}

interface IjkResolvedSource {
  url: string;
  headers: Map<string, string>;
  /** 磁力/规则复制载荷：ijk 无法直接播放，转交剪贴板 */
  copyPayload: boolean;
}

@Entry
@ComponentV2
struct IJKPlayerPage {
  @Local title: string = 'ijk 播放';
  @Local isDark: boolean = false;
  @Local url: string = '';
  @Local playing: boolean = true;
  @Local progress: PlaybackProgressV2 = new PlaybackProgressV2();
  @Local danmakuItems: DanmakuItem[] = [];
  private danmakuLoading: boolean = false;

  @Local danmakuPlaying: boolean = true;
  @Local danmakuEnabled: boolean = false;
  @Local danmakuOpacity: number = 1;
  @Local danmakuFontSize: number = 25;
  @Local danmakuSpeed: number = 1;
  @Local danmakuArea: number = 0.75;
  @Local danmakuRandomColor: boolean = false;
  private displayListener: (id: number) => void = (_id: number): void => { this.isLand = isLandscape(); };

  @Local durationMs: number = 0;
  @Local positionMs: number = 0;
  @Local speed: number = 1.0;
  @Local error: string = '';
  @Local hasStarted: boolean = false;
  @Local coverPixel: image.PixelMap | null = null;
  @Local transCoverOpacity: number = 1;
  @Local transCoverVisible: boolean = false;
  private transTimer: number = -1;
  @Local inputUrl: string = '';
  @Local showControls: boolean = true;
  @Local topInset: number = 0;
  @Local bottomInset: number = 0;
  @Local leftInset: number = 0;
  @Local rightInset: number = 0;
  private safeArea: SafeAreaBinding = new SafeAreaBinding();
  @Local screenLocked: boolean = false;
  @Local lockButtonVisible: boolean = true;
  private lockHideTimerId: number = -1;
  private longPressActive: boolean = false;
  private speedBeforeLongPress: number = 1.0;
  private lastLongPressEndTime: number = 0;
  @Local bp: Breakpoint = BP_SM;
  @Local castPickerOpen: boolean = false;
  private castHelper: CastSessionHelper = new CastSessionHelper();

  @Local screenBrightness: number = 0.5;
  @Local sysVolume: number = 0;
  @Local sysMaxVolume: number = 15;
  @Local showGestureHud: boolean = false;
  @Local gestureHudText: string = '';
  private gestureIsLeft: boolean = false;
  private panAxis: string = '';
  private lastPanEndTime: number = 0;
  private gestureStartBrightness: number = 0.5;
  private gestureStartVolume: number = 0;
  private gestureHudTimer: number = -1;
  private horizSeeking: boolean = false;
  private gestureStartSeekMs: number = 0;
  private gestureSeekTargetMs: number = 0;
  private brightWin: window.Window | null = null;
  private brightTouched: boolean = false;
  private lastBrightVal: number = -1;
  private lastBrightAt: number = 0;
  private brightPendingTimer: number = -1;
  private brightPendingVal: number = -1;
  private volumeCb: ((e: audio.VolumeEvent) => void) | null = null;
  private responsiveObserver = new ResponsiveWindowObserver((bp: Breakpoint, isLand: boolean, _vbp: VerticalBreakpoint): void => {
    this.bp = bp;
    this.isLand = isLand;
  });

  @Local isLand: boolean = false;
  @Local orientationMode: 'system' | 'landscape' | 'portrait' = 'system';
  @Local showSpeedMenu: boolean = false;
  @Local buffering: boolean = false;
  @Local showBufferOverlay: boolean = false;
  /** 正在页内解析播放地址（resolved=false 进入时）：浮层文案显示解析中而非缓存中 */
  @Local parsingSource: boolean = false;
  private bufferingSince: number = -1;
  private bufferOverlayTimerId: number = -1;
  @Local bufferingPercent: number = 0;
  private openStartedAt: number = 0;
  private firstFrameLogged: boolean = false;
  private lastSeekAt: number = 0;
  @Local seekBuffering: boolean = false;
  @Local netSpeed: string = '0KB/s';
  @Local showNetSpeed: boolean = true;
  @Local sysTime: string = '';
  @Local videoWidth: number = 0;
  @Local videoHeight: number = 0;
  @Local containerW: number = 0;
  @Local containerH: number = 0;
  @Local episodes: IjkEpisode[] = [];
  private episodeDS: ArrayDataSource<IjkEpisode> = new ArrayDataSource<IjkEpisode>((): IjkEpisode => ({ name: '', url: '' }));
  @Local epIndex: number = 0;
  @Local showEpisodes: boolean = false;
  @Local showSkipSettings: boolean = false;
  @Local showSubtitleMenu: boolean = false;
  @Local showAudioMenu: boolean = false;
  @Local showAudioEffectMenu: boolean = false;
  @Local showDelayMenu: boolean = false;
  @Local showInfoPanel: boolean = false;
  @Local playbackInfoText: string = '';
  @Local showAbLoopMenu: boolean = false;
  @Local showLoopMenu: boolean = false;
  @Local abLoopA: number = -1;
  @Local abLoopB: number = -1;
  @Local abLoopCount: number = 0;
  @Local loopMode: string = '不循环';
  @Local shuffleEnabled: boolean = false;
  @Local screenshotPaths: string[] = [];
  @Local screenshotPreviewPixel: image.PixelMap | null = null;
  private screenshotPreviewIndex: number = 0;
  private infoRefreshSeq: number = 0;
  private infoTimerId: number = -1;

  @Local audioEffectPreset: string = '原声';
  @Local channelBalance: number = 0;
  @Local volumeGain: number = 1.0;
  @Local audioDelaySec: number = 0;
  @Local subDelaySec: number = 0;
  @Local subStylePreset: number = 0;
  @Local subtitleLabel: string = '字幕';
  @Local subtitleBusy: boolean = false;
  @Local subtitleCandidates: SubtitleCandidate[] = [];
  @Local subtitleUserDisabled: boolean = false;
  @Local subtitleCueText: string = '';
  @Local audioLabel: string = '音轨';
  @Local audioTracks: PlayerTrackOption[] = [];
  @Local embeddedSubtitleTracks: PlayerTrackOption[] = [];
  private selectedAudioStreamIndex: number = -1;
  private selectedSubtitleStreamIndex: number = -1;
  private subtitlePath: string = '';
  private subtitleCues: SubtitleCue[] = [];
  private subtitleService: SubtitleService = new SubtitleService();

  @Local videoSkipEnabled: boolean = false;
  @Local videoSkipIntroSec: number = 0;
  @Local videoSkipOutroSec: number = 0;
  @Local videoSkipIntroMin: number = 0;
  @Local videoSkipIntroSecPart: number = 0;
  @Local videoSkipOutroMin: number = 0;
  @Local videoSkipOutroSecPart: number = 0;
  private skipSaveSeq: number = 0;
  @Local hasResume: boolean = false;
  @Local scaleMode: number = 0;
  @Local softDecodeFallback: boolean = false;

  private player: IjkMediaPlayer = new IjkMediaPlayer();
  private contextObj: Object | null = null;
  private nativeSetupDone: boolean = false;
  private playRequestSeq: number = 0;
  private sourceReady: boolean = false;
  private headers: Map<string, string> = new Map<string, string>();
  private sourceKey: string = '';
  private flag: string = '';
  private baseTitle: string = 'ijk 播放';
  private vodId: string = '';
  private videoName: string = '';
  @Local pic: string = '';
  private resumeSec: number = 0;
  private resumeApplied: boolean = false;
  private historyTimer: number = -1;
  private historySaver: PlayerHistorySaver = new PlayerHistorySaver();
  private episodesJsonCache: string = '';
  private episodesJsonKey: string = '';
  private isSeeking: boolean = false;
  private seekDebounceTimerId: number = -1;
  private seekBufferingTimerId: number = -1;
  private seekBufferingShownAt: number = 0;
  private seekBufferTargetMs: number = -1;
  private currentPositionSec: number = 0;
  private currentDurationSec: number = 0;
  private lastUiTickAt: number = 0;
  private lastEofHandledAt: number = 0;
  private hwdecTried: boolean = false;
  private hwdecUserEnabled: boolean = true;
  private streamOpened: boolean = false;
  private disposed: boolean = false;
  private timerBag: PlaybackTimerBag = new PlaybackTimerBag();
  private uiTimerId: number = -1;
  private netTimerId: number = -1;
  private lastRxBytes: number = -1;
  private sysTimeTimerId: number = -1;
  private winPromise: Promise<window.Window> | null = null;
  private abLoopRemaining: number = -1;

  private pipXcController: XComponentController = new XComponentController();
  private pipController: PiPWindow.PiPController | null = null;
  private pipInited: boolean = false;
  private pipActive: boolean = false;
  private pipStopRequestedByApp: boolean = false;
  private pipStopWatcher: PiPStopWatcher = new PiPStopWatcher();

  private listenBgActive: boolean = false;
  private listenPrevVid: string = 'auto';
  private listenLastSyncAt: number = 0;
  private listenCoverUrl: string = '';
  private listenQueueKey: string = '';
  private mpvAppBgCb: (() => void) | null = null;
  private mpvAppFgCb: (() => void) | null = null;
  private mediaSessionHooks: AudioMediaSessionHooks | null = null;

  private readonly speedOptions: number[] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0];
  private defaultSpeed: number = 1.0;
  private skipIntroOutro: boolean = false;
  private skipIntroSec: number = 0;
  private skipOutroSec: number = 0;
  private skipIntroDone: boolean = false;
  private skipOutroDone: boolean = false;
  private lastSkipSeekAt: number = 0;
  private readonly scaleNames: string[] = ['默认', '拉伸', '平铺'];

  private scheduleTimer(fn: () => void, delay: number): number {
    return this.timerBag.schedule(fn, delay);
  }

  private applyDanmakuPrefs(p: DanmakuPrefs): void {
    this.danmakuEnabled = p.enabled;
    this.danmakuOpacity = p.opacity;
    this.danmakuFontSize = p.fontSize;
    this.danmakuRandomColor = p.randomColor;
    this.danmakuSpeed = p.speed;
    this.danmakuArea = p.area;
  }

  aboutToAppear(): void {
    this.disposed = false;
    PlaybackClock.reset();
    const darkVal: boolean | undefined = AppStorage.get<boolean>('isDarkMode');
    this.isDark = darkVal === undefined ? false : darkVal;
    this.timerBag.reset();
    showPlayerGestureHintOnce();
    this.forceBlackSystemBars().catch((): void => {});
    try { this.responsiveObserver.attach(this.getUIContext().getHostContext() as common.UIAbilityContext); } catch (_eResp) {}
    this.safeArea.init(this.getUIContext().getHostContext() as common.UIAbilityContext, {
      setTop: (v: number): void => { if (v > 0) this.topInset = v; },
      setBottom: (v: number): void => { this.bottomInset = v; },
      setLeft: (v: number): void => { this.leftInset = v; },
      setRight: (v: number): void => { this.rightInset = v; }
    });
    loadDanmakuPrefs().then((p: DanmakuPrefs): void => { this.applyDanmakuPrefs(p); }).catch((): void => {});
    const mode: 'system' | 'landscape' | 'portrait' = OrientationManager.getSavedMode();
    this.isLand = isLandscape();
    try { display.on('change', this.displayListener); } catch (_e) {}
    this.orientationMode = mode;
    this.applyOrientation(mode).catch((): void => {});
    this.defaultSpeed = Number(PreferencesUtil.getSync('default_play_speed', '1')) || 1;
    this.showNetSpeed = PreferencesUtil.getBoolSync('show_net_speed', true);
    this.subStylePreset = MpvPlayerHolder.subStylePreset();
    this.hwdecUserEnabled = PreferencesUtil.getBoolSync('ijk_hwdec', true);
    this.softDecodeFallback = !this.hwdecUserEnabled;
    this.loadPlaybackModePrefs();
    this.loadAudioEffectPrefs();
    if (this.showNetSpeed) { this.startNetSpeedTimer(); }
    this.updateSysTime();
    this.sysTimeTimerId = setInterval((): void => { this.updateSysTime(); }, 30000);
    this.initSystemVolume();
    this.setupMediaSession();

    if (this.historyTimer === -1) {
      this.historyTimer = setInterval((): void => { this.saveHistory(); }, 10000);
    }
    this.uiTimerId = setInterval((): void => { this.onUiTick(); }, 250);

    const params: IjkPlayerParams | undefined = router.getParams() as IjkPlayerParams | undefined;
    this.applyParams(params).catch((e: Error): void => { this.showError(e.message); });

    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      this.mpvAppBgCb = (): void => { this.enterListenVideoBackground(); };
      this.mpvAppFgCb = (): void => { this.exitListenVideoBackground(); };
      ctx.eventHub.on('mpv-app-background', this.mpvAppBgCb);
      ctx.eventHub.on('mpv-app-foreground', this.mpvAppFgCb);
    } catch (_e) {}
  }

  onPageShow(): void {
    this.applyKeepScreenOn(this.playing);
    this.castHelper.ensure(this.getUIContext().getHostContext() as common.UIAbilityContext).catch((): void => {});
    this.updateCastMetadata();
    this.refreshIjkPiPForForeground();
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.pipStopWatcher.stop();
    this.stopIjkPiP();
    this.timerBag.dispose();
    this.safeArea.close();
    try { this.responsiveObserver.detach(); } catch (_e) {}
    try { display.off('change', this.displayListener); } catch (_e) {}
    if (this.historyTimer !== -1) { clearInterval(this.historyTimer); this.historyTimer = -1; }
    if (this.uiTimerId !== -1) { clearInterval(this.uiTimerId); this.uiTimerId = -1; }
    if (this.netTimerId !== -1) { clearInterval(this.netTimerId); this.netTimerId = -1; }
    if (this.sysTimeTimerId !== -1) { clearInterval(this.sysTimeTimerId); this.sysTimeTimerId = -1; }
    this.stopInfoAutoRefresh();
    this.clearSeekDebounce();
    this.clearSeekBuffering();
    this.clearBufferOverlayTimer();
    this.clearLockButtonTimer();
    this.clearGestureHudTimer();
    if (this.gestureHudTimer !== -1) { clearTimeout(this.gestureHudTimer); this.gestureHudTimer = -1; }
    if (this.brightPendingTimer !== -1) { clearTimeout(this.brightPendingTimer); this.brightPendingTimer = -1; }
    this.saveHistory(true);
    this.releaseCoverPixel(this.coverPixel);
    this.coverPixel = null;
    this.closeScreenshotPreview();
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      if (this.mpvAppBgCb !== null) { ctx.eventHub.off('mpv-app-background', this.mpvAppBgCb); }
      if (this.mpvAppFgCb !== null) { ctx.eventHub.off('mpv-app-foreground', this.mpvAppFgCb); }
    } catch (_e) {}
    this.applyKeepScreenOn(false);
    this.castHelper.release().catch((): void => {});
    if (this.listenBgActive) {
      this.listenBgActive = false;
      AudioMediaSessionBridge.shared().destroy(AudioMediaSessionBridge.TAG_VIDEO_LISTEN).catch((): void => {});
    }
    this.releaseNative();
  }

  /**
   * 同步释放 native 播放器。
   * @ohos/ijkplayer 的 native 层以 SURFACE_ID 作为全局 key 保存 IjkMediaPlayer 实例，
   * releaseAsync() 走 libuv 异步队列，退出后立即重进会与下一次 native_setup() 竞争，
   * 导致新页面绑定到已销毁的旧 surface（有声音无图像）。同步 release() 可立即摘除旧实例。
   */
  private releaseNative(): void {
    if (!this.nativeSetupDone) { return; }
    this.nativeSetupDone = false;
    try { this.player.stop(); } catch (_e) {}
    try { this.player.release(); } catch (_e) {}
    hilog.info(DOMAIN, TAG, 'ijk native released id=%{public}s', SURFACE_ID);
  }

  /** 确保 native 实例存在；页面首次打开或 release/reset 后需要重新 setup */
  private ensureNativeSetup(): void {
    if (this.nativeSetupDone || this.contextObj === null) { return; }
    this.player.setContext(this.contextObj, SURFACE_ID);
    this.player.native_setup();
    this.nativeSetupDone = true;
    hilog.info(DOMAIN, TAG, 'ijk native setup id=%{public}s', SURFACE_ID);
  }

  /**
   * 切换片源前重建 native 实例。
   * @ohos/ijkplayer 2.0.13 的 IjkMediaPlayer_reset() 会先解绑 surface、清空 weak_thiz，
   * 再调用 IjkMediaPlayer_release()（ijkmp_shutdown + 从 native 全局 map 删除该 id 的实例）。
   * 因此 reset() 后若不再 native_setup()，后续 setOption/setDataSource/prepareAsync 全部命中
   * native 层的 "mp NULL" 空转，既不抛错也不开始拉流，UI 会永久停在「缓存中」。
   */
  private restartNativeForNewSource(): void {
    if (!this.nativeSetupDone) { return; }
    this.nativeSetupDone = false;
    try { this.player.stop(); } catch (_e) {}
    try { this.player.reset(); } catch (_e) {}
    this.ensureNativeSetup();
    hilog.info(DOMAIN, TAG, 'ijk native re-setup id=%{public}s', SURFACE_ID);
  }

  private getIjkWindow(): Promise<window.Window> {
    if (this.winPromise === null) {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.winPromise = window.getLastWindow(ctx).catch((e: Object): Promise<window.Window> => {
        this.winPromise = null;
        throw e instanceof Error ? e : new Error(String(e));
      });
    }
    return this.winPromise;
  }

  private async forceBlackSystemBars(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      PlayerSystemBars.hideStatus(ctx);
    } catch (_e) {}
  }

  private applyKeepScreenOn(enable: boolean): void {
    this.getIjkWindow().then((win: window.Window): void => {
      if (this.disposed && enable) { return; }
      win.setWindowKeepScreenOn(enable).catch((_e: Object): void => {});
    }).catch((_e: Object): void => {});
  }

  private showError(message: string): void {
    this.error = message;
    this.playing = false;
    this.danmakuPlaying = false;
    this.buffering = false;
    this.showBufferOverlay = false;
    this.clearSeekBuffering();
    this.applyKeepScreenOn(false);
    this.castHelper.setPlaying(false).catch((): void => {});
  }

  private showCopyPayloadDialog(payload: string): void {
    const message: string = '该源返回的是磁力链接或分享口令，无法直接播放；请复制到下载工具打开。';
    this.showError(message);
    promptAction.showDialog({
      title: '无法直接播放',
      message: message,
      buttons: [
        { text: '取消', color: $r('app.color.font_secondary') },
        { text: '复制链接', color: $r('app.color.font_on_brand') }
      ]
    }).then((r): void => {
      if (r.index === 1) {
        try {
          const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, payload);
          pasteboard.getSystemPasteboard().setDataSync(data);
          promptAction.showToast({ message: '磁力链接已复制' });
        } catch (_e) {
          promptAction.showToast({ message: '复制失败' });
        }
      }
    }).catch((): void => {});
  }

  private async applyParams(params: IjkPlayerParams | undefined): Promise<void> {
    if (params === undefined) { return; }
    this.url = params.url;
    const fullTitle: string = params.title !== undefined ? params.title : 'ijk 播放';
    const parts: string[] = fullTitle.split(' · ');
    this.baseTitle = parts.length > 1 ? parts[0] : fullTitle;
    this.title = fullTitle;
    this.videoName = params.name !== undefined ? params.name : this.baseTitle;
    this.resumeSec = params.resumeMs !== undefined ? params.resumeMs / 1000 : 0;
    this.hasResume = this.resumeSec > 0;
    this.resumeApplied = false;
    this.episodes = params.episodes !== undefined ? params.episodes : [];
    this.episodeDS.setData(this.episodes);
    this.epIndex = params.epIndex !== undefined ? params.epIndex : 0;
    this.sourceKey = params.sourceKey !== undefined ? params.sourceKey : '';
    this.flag = params.flag !== undefined ? params.flag : '';
    this.vodId = params.vodId !== undefined ? params.vodId : '';
    this.pic = params.pic !== undefined ? params.pic : '';
    this.releaseCoverPixel(this.coverPixel);
    this.coverPixel = null;
    const coverRaw: string = this.pic;
    if (coverRaw.length > 0) {
      this.loadCachedCover(coverRaw).then((pm: image.PixelMap | null): void => {
        if (!this.disposed && this.pic === coverRaw) { this.coverPixel = pm; }
        else { this.releaseCoverPixel(pm); }
      }).catch((): void => {});
    }
    this.startCoverTransition();
    this.headers = new Map<string, string>();
    if (params.headers !== undefined) {
      const record: Record<string, string> = params.headers;
      Object.keys(record).forEach((k: string): void => { this.headers.set(k, record[k]); });
    }
    this.error = '';
    this.hasStarted = false;
    this.firstFrameLogged = false;
    this.streamOpened = false;
    this.buffering = false;
    this.showBufferOverlay = false;
    this.clearSeekBuffering();
    this.resetSkipFlags();
    this.progress.currentSec = 0;
    this.progress.sliderSec = 0;
    this.positionMs = 0;
    this.durationMs = 0;
    this.currentPositionSec = 0;
    this.currentDurationSec = 0;
    this.subtitleCueText = '';
    this.abLoopA = -1;
    this.abLoopB = -1;
    this.abLoopRemaining = -1;
    this.showEpisodes = false;
    const fallbackSpeed: number = Number(PreferencesUtil.getSync('default_play_speed', '1')) || 1;
    this.defaultSpeed = fallbackSpeed;
    this.speed = params.speed !== undefined ? params.speed : fallbackSpeed;
    this.playing = true;
    if (this.url.length === 0) { return; }
    this.prepareAndOpen(this.url, this.headers, params.resolved !== true, params.forceSourceParse === true)
      .catch((e: Error): void => { this.showError(e.message); });
  }

  /** 解析播放地址加硬超时：卡住的解析不能让页面永久停在加载/黑屏状态 */
  private async withParseTimeout<T>(task: Promise<T>): Promise<T> {
    let timerId: number = -1;
    try {
      return await Promise.race<T>([
        task,
        new Promise<T>((_resolve, reject): void => {
          timerId = setTimeout((): void => { reject(new Error('解析播放地址超时')); }, 25000);
        })
      ]);
    } finally {
      if (timerId >= 0) { clearTimeout(timerId); }
    }
  }

  /** 统一源地址解析门：所有播放入口（首播、历史续播、切集、手输 URL）均经此门后再交给 ijk */
  private async prepareAndOpen(
    rawUrl: string, rawHeaders: Map<string, string>, needSourceParse: boolean, forceSourceParse: boolean = false
  ): Promise<void> {
    const seq: number = ++this.playRequestSeq;
    this.sourceReady = false;
    this.error = '';
    this.buffering = true;
    this.showBufferOverlay = true;
    this.parsingSource = needSourceParse;
    const parseStartAt: number = Date.now();
    let resolved: IjkResolvedSource;
    try {
      resolved = await this.resolveIjkSourceUrl(rawUrl, rawHeaders, needSourceParse, forceSourceParse);
    } catch (e) {
      if (seq !== this.playRequestSeq || this.disposed) { return; }
      this.parsingSource = false;
      this.buffering = false;
      this.showBufferOverlay = false;
      this.showError((e as Error).message);
      return;
    }
    if (seq !== this.playRequestSeq || this.disposed) { return; }
    this.parsingSource = false;
    this.buffering = false;
    this.showBufferOverlay = false;
    if (resolved.copyPayload) {
      if (/^magnet:\?/i.test(resolved.url.trim())) {
        // IJK 无内置磁力引擎：转交 MpvPlayerPage（内部走 MagnetTaskManager 本地 Range 流播放）
        const mHeaders: Record<string, string> = {};
        resolved.headers.forEach((v: string, k: string): void => { mHeaders[k] = v; });
        const mTitle: string = this.videoName.length > 0 ? this.videoName : this.baseTitle;
        const mp: IjkMagnetForwardParams = {
          url: resolved.url,
          title: mTitle,
          headers: mHeaders,
          epIndex: this.epIndex,
          sourceKey: this.sourceKey,
          flag: this.flag,
          vodId: this.vodId,
          name: mTitle,
          pic: this.pic,
          speed: this.speed
        };
        router.replaceUrl({ url: 'pages/MpvPlayerPage', params: mp }).catch((): void => {
          this.showCopyPayloadDialog(resolved.url);
        });
        return;
      }
      this.showCopyPayloadDialog(resolved.url);
      return;
    }
    if (/^(@lazyRule=|@rule=|hiker:|\.js:|js:)/i.test(resolved.url.trim())) {
      this.showError('播放地址未解析成功，请重试或切换线路');
      return;
    }
    this.url = resolved.url;
    this.headers = resolved.headers;
    this.sourceReady = true;
    hilog.info(DOMAIN, TAG, 'ijk parse gate: %{public}dms urlLen=%{public}d ctx=%{public}s err=%{public}d',
      Date.now() - parseStartAt, this.url.length, String(this.contextObj !== null), this.error.length);
    this.loadVideoSkipConfig().catch((): void => {});
    this.loadDanmaku().catch((): void => {});
    this.autoLoadLocalSubtitle();
    this.updateCastMetadata();
    // 解析完成后再销毁并重建 native 播放器，避免异步解析期间旧实例回调与新请求交错
    this.restartNativeForNewSource();
    this.openSource();
  }

  /**
   * 非直链优先走 SourceViewModel（历史续播可能保存的是 1892410|||... 这类未解析采集 ID），
   * 再经统一 resolvePlaybackUrl 规范化网盘令牌与过长伪直链。
   */
  private async resolveIjkSourceUrl(
    rawUrl: string, rawHeaders: Map<string, string>, needSourceParse: boolean, forceSourceParse: boolean = false
  ): Promise<IjkResolvedSource> {
    let targetUrl: string = rawUrl;
    let targetHeaders: Map<string, string> = new Map<string, string>();
    rawHeaders.forEach((v: string, k: string): void => { targetHeaders.set(k, v); });
    const isDirect: boolean = /^https?:\/\//i.test(targetUrl.trim());
    if (needSourceParse && (forceSourceParse || !isDirect) && this.sourceKey.length > 0 && this.flag.length > 0) {
      if (this.vodId.length > 0) {
        const epName: string = (this.epIndex >= 0 && this.epIndex < this.episodes.length)
          ? this.episodes[this.epIndex].name : '';
        SourceViewModel.setTicketRefreshContext(
          this.sourceKey, this.vodId, this.flag, this.epIndex, epName);
      }
      try {
        const info = await this.withParseTimeout(
          SourceViewModel.getPlayContentWithPrefetch(this.sourceKey, this.flag, targetUrl));
        if (info !== null && info.url.length > 0) {
          targetUrl = info.url;
          targetHeaders = new Map<string, string>();
          info.header.forEach((v: string, k: string): void => { targetHeaders.set(k, v); });
          if (info.copy === true || /^(magnet:|thunder:|ed2k:)/i.test(targetUrl.trim())) {
            return { url: targetUrl, headers: targetHeaders, copyPayload: true };
          }
        }
      } catch (e) {
        throw new Error('解析播放地址失败：' + (e as Error).message);
      }
    }
    if (/^(magnet:|thunder:|ed2k:)/i.test(targetUrl.trim())) {
      return { url: targetUrl, headers: targetHeaders, copyPayload: true };
    }
    const normalized = await this.withParseTimeout(resolvePlaybackUrl(targetUrl, targetHeaders));
    return {
      url: normalized.url,
      headers: normalized.converted ? normalized.headers : targetHeaders,
      copyPayload: false
    };
  }

  /** XComponent 加载完成后初始化 ijk 内核 */
  private onSurfaceLoad(context: Object): void {
    this.contextObj = context;
    this.openSource();
  }

  private isLiveSource(): boolean {
    const lower: string = this.url.toLowerCase();
    return lower.startsWith('rtmp://') || lower.startsWith('rtmps://')
      || lower.startsWith('rtsp://') || lower.startsWith('rtsps://')
      || lower.indexOf('.m3u8') >= 0 || lower.indexOf('live') >= 0;
  }

  private openSource(): void {
    if (!this.sourceReady || this.contextObj === null || this.url.length === 0 || this.error.length > 0) {
      hilog.warn(DOMAIN, TAG, 'ijk openSource skipped: ready=%{public}d ctx=%{public}s urlLen=%{public}d err=%{public}d',
        this.sourceReady ? 1 : 0, String(this.contextObj !== null), this.url.length, this.error.length);
      return;
    }
    if (/^(magnet:|thunder:|ed2k:|@lazyRule=|@rule=|hiker:|\.js:|js:)/i.test(this.url.trim())) {
      this.showCopyPayloadDialog(this.url.trim());
      return;
    }
    this.openStartedAt = Date.now();
    this.error = '';
    this.buffering = true;
    this.showBufferOverlay = false;
    this.bufferingSince = -1;
    this.hwdecTried = false;
    this.streamOpened = false;
    try {
      this.ensureNativeSetup();
      this.player.setOption(IJK_CAT_FORMAT, 'timeout', '10000000');
      this.player.setOption(IJK_CAT_FORMAT, 'connect_timeout', '10000000');
      if (this.url.toLowerCase().startsWith('rtsp')) {
        this.player.setOption(IJK_CAT_FORMAT, 'rtsp_transport', 'tcp');
      }
      this.configureLocalProxyFormat();
      this.configureHeaders();
      this.configureDecodeAndBuffer();

      const onPrepared: OnPreparedListener = {
        onPrepared: (): void => {
          if (this.disposed) { return; }
          this.buffering = false;
          this.showBufferOverlay = false;
          try { this.player.setSpeed(String(this.speed)); } catch (_e) {}
          try { this.player.setVolume(String(this.volumeGain), String(this.volumeGain)); } catch (_e) {}
          this.refreshTracks();
          const resumeMs: number = Math.round(this.resumeSec * 1000);
          if (resumeMs > 0 && !this.resumeApplied) {
            this.resumeApplied = true;
            try { this.player.seekTo(String(resumeMs)); } catch (_e) {}
          }
          try { this.player.start(); } catch (_e) {}
          this.playing = true;
          this.danmakuPlaying = true;
          this.applyKeepScreenOn(true);
          this.castHelper.setPlaying(true).catch((): void => {});
          this.startInfoAutoRefresh();
          this.startIjkPipStopWatcher();
          this.ensureIjkPiP();
        }
      };
      const onCompletion: OnCompletionListener = {
        onCompletion: (): void => {
          if (this.disposed) { return; }
          this.playing = false;
          this.danmakuPlaying = false;
          this.applyKeepScreenOn(false);
          this.syncIjkPiPStatus();
          this.handleEof();
        }
      };
      const onSize: OnVideoSizeChangedListener = {
        onVideoSizeChanged: (width: number, height: number, sarNum: number, _sarDen: number): void => {
          if (this.disposed || width <= 0 || height <= 0) { return; }
          this.streamOpened = true;
          const sar: number = sarNum > 0 ? sarNum : 1;
          this.videoWidth = width;
          this.videoHeight = height;
          this.updateCastMetadata();
        }
      };
      const onBuffering: OnBufferingUpdateListener = {
        onBufferingUpdate: (percent: number): void => {
          if (this.disposed) { return; }
          this.bufferingPercent = Math.max(0, Math.min(100, percent));
        }
      };
      const onInfo: OnInfoListener = {
        onInfo: (what: number, extra: number): void => {
          if (this.disposed) { return; }
          if (what === INFO_VIDEO_RENDERING_START || what === INFO_BUFFERING_START
            || what === INFO_BUFFERING_END || what === 10005 || what === 10006 || what === 10007) {
            this.streamOpened = true;
          }
          if (what === INFO_VIDEO_RENDERING_START) {
            this.hasStarted = true;
            if (!this.firstFrameLogged && this.openStartedAt > 0) {
              this.firstFrameLogged = true;
              hilog.info(DOMAIN, TAG, 'ijk startup: first frame after open=%{public}dms',
                Date.now() - this.openStartedAt);
            }
            this.buffering = false;
            this.refreshBufferOverlay();
          } else if (what === INFO_BUFFERING_START) {
            this.buffering = true;
            this.refreshBufferOverlay();
          } else if (what === INFO_BUFFERING_END) {
            this.buffering = false;
            this.refreshBufferOverlay();
          }
          hilog.debug(DOMAIN, TAG, 'info what=%{public}d extra=%{public}d', what, extra);
        }
      };
      const onSeekComplete: OnSeekCompleteListener = {
        onSeekComplete: (): void => {
          if (this.disposed) { return; }
          this.lastSeekAt = Date.now();
          this.progress.sliderSec = this.progress.currentSec;
          this.clearSeekBuffering();
        }
      };
      const onError: OnErrorListener = {
        onError: (what: number, extra: number): void => {
          if (this.disposed) { return; }
          hilog.warn(DOMAIN, TAG, 'ijk error what=%{public}d extra=%{public}d hwdecTried=%{public}d streamOpened=%{public}d',
            what, extra, this.hwdecTried ? 1 : 0, this.streamOpened ? 1 : 0);
          this.playing = false;
          this.danmakuPlaying = false;
          this.buffering = false;
          this.showBufferOverlay = false;
          this.clearSeekBuffering();
          // 仅当码流已成功打开（拿到流信息/首帧缓冲）后才可能是硬解异常；
          // -10000 在打开输入失败（源站无效数据、地址未解析、网络不可达）时同样会上报，
          // 此时切软解无意义，直接展示失败原因，避免误导用户与无谓重试。
          if (this.streamOpened && !this.hwdecTried && !this.softDecodeFallback) {
            this.hwdecTried = true;
            this.softDecodeFallback = true;
            promptAction.showToast({ message: '硬解异常，已切换软解重试' });
            this.retryWithSoftDecode();
            return;
          }
          this.showError(`播放失败（${what}/${extra}）`);
        }
      };

      this.player.setOnPreparedListener(onPrepared);
      this.player.setOnCompletionListener(onCompletion);
      this.player.setOnVideoSizeChangedListener(onSize);
      this.player.setOnBufferingUpdateListener(onBuffering);
      this.player.setOnInfoListener(onInfo);
      this.player.setOnSeekCompleteListener(onSeekComplete);
      this.player.setOnErrorListener(onError);
      try { this.player.off('audioInterrupt'); } catch (_e) {}
      this.player.on('audioInterrupt', (event: InterruptEvent): void => {
        if (this.disposed) { return; }
        if (event.hintType === InterruptHintType.INTERRUPT_HINT_PAUSE
          || event.hintType === InterruptHintType.INTERRUPT_HINT_STOP) {
          try { this.player.pause(); } catch (_e) {}
          this.playing = false;
          this.danmakuPlaying = false;
          this.castHelper.setPlaying(false).catch((): void => {});
        } else if (event.hintType === InterruptHintType.INTERRUPT_HINT_RESUME) {
          try { this.player.start(); } catch (_e) {}
          this.playing = true;
          this.danmakuPlaying = true;
          this.castHelper.setPlaying(true).catch((): void => {});
        }
      });
      this.player.setMessageListener();
      this.player.setDataSource(this.url);
      this.player.prepareAsync();
    } catch (e) {
      this.showError('ijk 内核初始化失败：' + String(e));
      hilog.error(DOMAIN, TAG, 'openSource failed: %{public}s', String(e));
    }
  }

  /** 本机猫源 spider 代理的 m3u8 分片可能无扩展名，仅对本地代理放开 HLS 分片扩展名白名单 */
  private configureLocalProxyFormat(): void {
    if (this.url.startsWith('http://127.0.0.1:18988/') || this.url.startsWith('http://localhost:18988/')) {
      this.player.setOption(IJK_CAT_FORMAT, 'allowed_extensions', 'ALL');
      hilog.info(DOMAIN, TAG, 'ijk local proxy allowed_extensions=ALL');
    }
  }

  private configureHeaders(): void {
    if (this.headers.size > 0) {
      const map: Map<string, string> = new Map<string, string>();
      this.headers.forEach((v: string, k: string): void => { map.set(k, v); });
      this.player.setDataSourceHeader(map);
    } else {
      this.player.setOption(IJK_CAT_FORMAT, 'protocol_whitelist',
        'async,cache,crypto,file,http,https,ijkhttphook,ijkinject,ijklivehook,ijklongurl,ijksegment,' +
        'ijktcphook,pipe,rtp,tcp,tls,udp,ijkurlhook,data,rtsp,rtmp');
    }
  }

  private configureDecodeAndBuffer(): void {
    this.player.setOption(IJK_CAT_PLAYER, 'start-on-prepared', '0');
    this.player.setOption(IJK_CAT_PLAYER, 'framedrop', '5');
    this.player.setOption(IJK_CAT_PLAYER, 'soundtouch', '1');
    if (this.softDecodeFallback) {
      this.player.setOption(IJK_CAT_PLAYER, 'mediacodec-all-videos', '0');
      this.player.setOption(IJK_CAT_PLAYER, 'auto-mediacodec', '0');
    } else {
      this.player.setOption(IJK_CAT_PLAYER, 'mediacodec-all-videos', '1');
      this.player.setOption(IJK_CAT_PLAYER, 'auto-mediacodec', '1');
      this.player.setOption(IJK_CAT_PLAYER, 'overlay-format', NV12_OVERLAY_FORMAT);
    }
    if (this.isLiveSource()) {
      this.player.setOption(IJK_CAT_PLAYER, 'infbuf', '0');
      this.player.setOption(IJK_CAT_PLAYER, 'max_cached_duration', '3000');
      this.player.setOption(IJK_CAT_PLAYER, 'packet-buffering', '0');
    } else {
      this.player.setOption(IJK_CAT_PLAYER, 'infbuf', '1');
      this.player.setOption(IJK_CAT_PLAYER, 'max-buffer-size', '33554432');
    }
  }

  private retryWithSoftDecode(): void {
    this.restartNativeForNewSource();
    this.error = '';
    this.streamOpened = false;
    // reset() 会清空 format/player 选项，重试必须重新下发请求头、超时与协议白名单
    this.configureLocalProxyFormat();
    this.configureHeaders();
    this.configureDecodeAndBuffer();
    try {
      this.player.setMessageListener();
      this.player.setDataSource(this.url);
      this.player.prepareAsync();
    } catch (e) {
      this.showError('软解重试失败：' + String(e));
    }
  }

  /** 250ms 周期 UI 心跳：进度、弹幕时钟、字幕、A-B 循环、片头片尾 */
  private onUiTick(): void {
    if (this.disposed || this.error.length > 0) { return; }
    try {
      this.positionMs = this.player.getCurrentPosition();
      this.durationMs = this.player.getDuration();
    } catch (_e) {}
    if (this.positionMs > 0) {
      this.hasStarted = true;
    }
    const posSec: number = this.positionMs / 1000;
    const durSec: number = this.durationMs / 1000;
    this.currentPositionSec = posSec;
    this.currentDurationSec = durSec;
    PlaybackClock.setPosition(posSec);
    if (!this.isSeeking) {
      const now: number = Date.now();
      if (now - this.lastUiTickAt >= 250) {
        this.lastUiTickAt = now;
        this.progress.currentSec = posSec;
        this.progress.sliderSec = posSec;
      }
    }
    if (this.seekBuffering && !this.isSeeking && this.seekBufferTargetMs >= 0
      && Math.abs(this.positionMs - this.seekBufferTargetMs) <= 1500
      && Date.now() - this.seekBufferingShownAt >= 600) {
      this.clearSeekBuffering();
    }
    this.updateSubtitleCue();
    this.applyAbLoop(posSec);
    this.applySkipIntroOutro(posSec);
    if (this.listenBgActive) {
      this.syncListenVideoState(false);
    }
  }

  private refreshBufferOverlay(): void {
    const now: number = Date.now();
    if (!this.buffering) {
      this.bufferingSince = -1;
      this.showBufferOverlay = false;
      this.clearBufferOverlayTimer();
      return;
    }
    if (this.hasStarted && this.openStartedAt > 0 && now - this.openStartedAt < 5000) {
      this.bufferingSince = -1;
      this.showBufferOverlay = false;
      this.clearBufferOverlayTimer();
      return;
    }
    if (this.bufferingSince < 0) { this.bufferingSince = now; }
    const threshold: number = now - this.lastSeekAt < 1500 ? 1200 : 800;
    const elapsed: number = now - this.bufferingSince;
    if (elapsed >= threshold) {
      this.showBufferOverlay = true;
      this.clearBufferOverlayTimer();
      return;
    }
    if (this.bufferOverlayTimerId === -1) {
      this.bufferOverlayTimerId = setTimeout((): void => {
        this.bufferOverlayTimerId = -1;
        if (!this.disposed && this.buffering) { this.refreshBufferOverlay(); }
      }, threshold - elapsed + 20);
    }
  }

  private clearBufferOverlayTimer(): void {
    if (this.bufferOverlayTimerId !== -1) {
      clearTimeout(this.bufferOverlayTimerId);
      this.bufferOverlayTimerId = -1;
    }
  }

  private clearSeekBuffering(): void {
    this.seekBuffering = false;
    this.seekBufferTargetMs = -1;
    this.seekBufferingShownAt = 0;
    if (this.seekBufferingTimerId !== -1) {
      clearTimeout(this.seekBufferingTimerId);
      this.seekBufferingTimerId = -1;
    }
  }

  private beginSeekBuffering(targetMs: number): void {
    if (!this.seekBuffering) { this.seekBufferingShownAt = Date.now(); }
    this.seekBuffering = true;
    this.seekBufferTargetMs = targetMs;
    if (this.seekBufferingTimerId !== -1) { return; }
    this.seekBufferingTimerId = setTimeout((): void => {
      this.seekBufferingTimerId = -1;
      this.clearSeekBuffering();
    }, 15000);
  }

  private updateSeekBufferingTarget(targetMs: number): void {
    this.seekBufferTargetMs = targetMs;
  }

  private clearSeekDebounce(): void {
    if (this.seekDebounceTimerId !== -1) {
      clearTimeout(this.seekDebounceTimerId);
      this.seekDebounceTimerId = -1;
    }
  }

  private commitSeek(valueSec: number): void {
    if (this.disposed) { return; }
    const targetMs: number = Math.round(valueSec * 1000);
    this.lastSeekAt = Date.now();
    this.isSeeking = false;
    this.progress.currentSec = valueSec;
    this.progress.sliderSec = valueSec;
    PlaybackClock.setPosition(valueSec);
    if (this.url.length > 0) {
      try { this.player.seekTo(String(targetMs)); } catch (_e) {}
    }
    if (this.seekBuffering) { this.updateSeekBufferingTarget(targetMs); }
    else { this.beginSeekBuffering(targetMs); }
    this.scheduleTimer((): void => {
      if (!this.disposed && this.seekBuffering) { this.clearSeekBuffering(); }
    }, 1500);
  }

  private handleSeek(value: number, mode: SliderChangeMode): void {
    if (mode === SliderChangeMode.Begin) {
      this.clearSeekDebounce();
      this.lastSeekAt = Date.now();
      this.beginSeekBuffering(Math.round(this.currentPositionSec * 1000));
      this.isSeeking = true;
      this.progress.sliderSec = value;
      return;
    }
    if (mode === SliderChangeMode.Moving) {
      this.updateSeekBufferingTarget(Math.round(value * 1000));
      this.progress.currentSec = value;
      this.progress.sliderSec = value;
      PlaybackClock.setPosition(value);
      this.clearSeekDebounce();
      this.seekDebounceTimerId = setTimeout((): void => {
        this.seekDebounceTimerId = -1;
        if (!this.disposed) { this.commitSeek(value); }
      }, 220);
      return;
    }
    this.clearSeekDebounce();
    this.commitSeek(value);
  }

  private seekAbsolute(seconds: number): void {
    if (this.durationMs <= 0) { return; }
    const targetSec: number = Math.max(0, Math.min(this.durationMs / 1000, seconds));
    this.lastSeekAt = Date.now();
    try { this.player.seekTo(String(Math.round(targetSec * 1000))); } catch (_e) {}
    this.positionMs = Math.round(targetSec * 1000);
    this.progress.currentSec = targetSec;
    this.progress.sliderSec = targetSec;
  }

  private seekBy(deltaMs: number): void {
    if (this.durationMs <= 0) { return; }
    const target: number = Math.max(0, Math.min(this.durationMs, this.positionMs + deltaMs));
    this.seekAbsolute(target / 1000);
  }

  private togglePlay(): void {
    if (this.error.length > 0) { return; }
    try {
      if (this.playing) { this.player.pause(); } else { this.player.start(); }
      this.playing = !this.playing;
    } catch (e) {
      this.showError('播放控制失败：' + String(e));
      return;
    }
    this.danmakuPlaying = this.playing;
    this.applyKeepScreenOn(this.playing);
    this.castHelper.setPlaying(this.playing).catch((): void => {});
    if (this.listenBgActive) { this.syncListenVideoState(true); }
    if (this.playing) { this.scheduleHideControls(); }
    this.syncIjkPiPStatus();
    this.setIjkPiPAutoStart(this.playing);
  }

  private toggleResume(): void {
    if (this.error.length > 0) {
      this.retryWithSoftDecode();
      return;
    }
    this.seekAbsolute(0);
    if (!this.playing) { this.togglePlay(); }
    promptAction.showToast({ message: '已从头播放' });
  }

  private setSpeed(value: number): void {
    this.speed = value;
    try { this.player.setSpeed(String(value)); } catch (_e) {}
    if (this.listenBgActive) { this.syncListenVideoState(true); }
    this.showSpeedMenu = false;
  }

  private cycleSpeed(): void {
    let idx: number = this.speedOptions.indexOf(this.speed);
    idx = (idx + 1) % this.speedOptions.length;
    this.setSpeed(this.speedOptions[idx]);
  }

  /** 音效：ijk 无均衡器滤镜，用左右声道平衡 + 音量增益实现同构音效面板 */
  private loadAudioEffectPrefs(): void {
    this.audioEffectPreset = PreferencesUtil.getSync('ijk_sound_preset', '原声');
    this.channelBalance = Number(PreferencesUtil.getSync('ijk_channel_balance', '0')) || 0;
    this.volumeGain = Number(PreferencesUtil.getSync('ijk_volume_gain', '1')) || 1;
  }

  private openAudioEffectMenu(): void {
    const willOpen: boolean = !this.showAudioEffectMenu;
    this.closeAllToolSheets();
    this.showAudioEffectMenu = willOpen;
  }

  private selectAudioEffectPreset(preset: string): void {
    this.audioEffectPreset = preset;
    if (preset === '左声道') { this.channelBalance = -1; }
    else if (preset === '右声道') { this.channelBalance = 1; }
    else if (preset === '人声居中') { this.channelBalance = 0; this.volumeGain = 1.15; }
    else if (preset === '轻声') { this.channelBalance = 0; this.volumeGain = 0.6; }
    else if (preset === '响度增强') { this.channelBalance = 0; this.volumeGain = 1.4; }
    else { this.channelBalance = 0; this.volumeGain = 1.0; }
    this.applyAudioEffect();
    PreferencesUtil.put('ijk_sound_preset', preset).catch((): void => {});
  }

  private applyAudioEffect(): void {
    const left: number = Math.max(0, Math.min(2, this.volumeGain * (this.channelBalance < 0 ? 1 + this.channelBalance : 1)));
    const right: number = Math.max(0, Math.min(2, this.volumeGain * (this.channelBalance > 0 ? 1 - this.channelBalance : 1)));
    try { this.player.setVolume(left.toFixed(3), right.toFixed(3)); } catch (_e) {}
    PreferencesUtil.put('ijk_channel_balance', this.channelBalance.toFixed(2)).catch((): void => {});
    PreferencesUtil.put('ijk_volume_gain', this.volumeGain.toFixed(2)).catch((): void => {});
  }

  private setChannelBalance(v: number): void {
    this.channelBalance = Math.max(-1, Math.min(1, v));
    this.audioEffectPreset = '自定义';
    this.applyAudioEffect();
  }

  private setVolumeGain(v: number): void {
    this.volumeGain = Math.max(0.2, Math.min(2.0, v));
    this.audioEffectPreset = '自定义';
    this.applyAudioEffect();
  }

  /** ijk 的 getMediaInfo().meta 为 JSON 格式流信息，解析出音轨/字幕轨用于选轨菜单 */
  private refreshTracks(): void {
    let metaText: string = '';
    try {
      const rec: Record<string, string> = this.player.getMediaInfo() as Record<string, string>;
      if (rec['meta'] !== undefined) { metaText = rec['meta']; }
    } catch (_e) {}
    if (metaText.length === 0) {
      this.audioTracks = [];
      this.embeddedSubtitleTracks = [];
      return;
    }
    try {
      const obj: Record<string, Object> = JSON.parse(metaText) as Record<string, Object>;
      const streams: Object[] = obj['streams'] as Object[];
      if (streams === undefined || !(streams instanceof Array)) { return; }
      const audioOpts: PlayerTrackOption[] = [];
      const subOpts: PlayerTrackOption[] = [];
      let aIdx: number = 0;
      let sIdx: number = 0;
      for (const item of streams) {
        const st: Record<string, Object> = item as Record<string, Object>;
        const codecType: string = st['codec_type'] !== undefined ? String(st['codec_type']) : '';
        const streamIndex: number = st['index'] !== undefined ? Number(st['index']) : -1;
        if (streamIndex < 0) { continue; }
        const tags: Record<string, Object> = st['tags'] !== undefined ? (st['tags'] as Record<string, Object>) : {};
        const lang: string = tags['language'] !== undefined ? String(tags['language']) : '';
        const titleStr: string = tags['title'] !== undefined ? String(tags['title']) : '';
        const codecName: string = st['codec_name'] !== undefined ? String(st['codec_name']) : '';
        if (codecType === 'audio') {
          aIdx++;
          const label: string = titleStr.length > 0 ? titleStr : (`音轨 ${aIdx}${codecName.length > 0 ? ' · ' + codecName : ''}`);
          audioOpts.push({
            id: String(streamIndex), type: 'audio', label: label, lang: lang,
            selected: streamIndex === this.selectedAudioStreamIndex, external: false
          });
        } else if (codecType === 'subtitle') {
          sIdx++;
          const label: string = titleStr.length > 0 ? titleStr : (`内嵌字幕 ${sIdx}${codecName.length > 0 ? ' · ' + codecName : ''}`);
          subOpts.push({
            id: String(streamIndex), type: 'subtitle', label: label, lang: lang,
            selected: streamIndex === this.selectedSubtitleStreamIndex, external: false
          });
        }
      }
      if (audioOpts.length > 0 && this.selectedAudioStreamIndex < 0) {
        // 未显式选择时默认标记第一条为当前音轨
        this.selectedAudioStreamIndex = Number(audioOpts[0].id);
        audioOpts[0].selected = true;
      }
      this.audioTracks = audioOpts;
      this.embeddedSubtitleTracks = subOpts;
    } catch (_e) {}
  }

  private openAudioMenu(): void {
    const willOpen: boolean = !this.showAudioMenu;
    this.closeAllToolSheets();
    this.refreshTracks();
    this.showAudioMenu = willOpen;
  }

  private openSubtitleMenu(): void {
    const willOpen: boolean = !this.showSubtitleMenu;
    this.closeAllToolSheets();
    this.refreshTracks();
    this.showSubtitleMenu = willOpen;
  }

  private selectIjkAudioTrack(item: PlayerTrackOption): void {
    const idx: number = Number(item.id);
    try { this.player.selectTrack(item.id); } catch (_e) {}
    this.selectedAudioStreamIndex = idx;
    this.audioLabel = '音轨 · ' + item.label;
    this.refreshTracks();
    this.showAudioMenu = false;
    promptAction.showToast({ message: '已切换音轨：' + item.label });
  }

  private selectIjkSubtitleTrack(item: PlayerTrackOption): void {
    const idx: number = Number(item.id);
    try {
      if (this.selectedSubtitleStreamIndex >= 0) { this.player.deselectTrack(String(this.selectedSubtitleStreamIndex)); }
      this.player.selectTrack(item.id);
    } catch (_e) {}
    this.selectedSubtitleStreamIndex = idx;
    this.subtitlePath = '';
    this.subtitleCues = [];
    this.subtitleCueText = '';
    this.subtitleLabel = '字幕 · ' + item.label;
    this.refreshTracks();
    this.showSubtitleMenu = false;
    promptAction.showToast({ message: '已切换字幕：' + item.label });
  }

  private makeSubtitleSession(filesDir: string): SubtitleSession {
    const epName: string = (this.epIndex >= 0 && this.epIndex < this.episodes.length)
      ? this.episodes[this.epIndex].name : '';
    return new SubtitleSession(this.subtitleService, filesDir, this.baseTitle, epName);
  }

  private autoLoadLocalSubtitle(): void {
    if (this.subtitleUserDisabled || this.subtitlePath.length > 0) { return; }
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const path: string = this.makeSubtitleSession(ctx.filesDir).findLocal();
      if (path.length > 0) { this.applySubtitlePath(path); }
    } catch (_e) {}
  }

  private applySubtitlePath(path: string): void {
    this.subtitlePath = path;
    this.subtitleLabel = '字幕 · 已载入';
    try {
      const text: string = fs.readTextSync(path);
      this.subtitleCues = parseSubtitleText(text);
      this.updateSubtitleCue();
      hilog.info(DOMAIN, TAG, 'external subtitle loaded %{public}s cues=%{public}d', path, this.subtitleCues.length);
    } catch (e) {
      this.subtitleCues = [];
      this.subtitleCueText = '';
      hilog.warn(DOMAIN, TAG, 'external subtitle parse failed: %{public}s', String(e));
    }
  }

  private updateSubtitleCue(): void {
    if (this.subtitleUserDisabled || this.subtitleCues.length === 0) {
      if (this.subtitleCueText.length > 0) { this.subtitleCueText = ''; }
      return;
    }
    const targetMs: number = this.positionMs + Math.round(this.subDelaySec * 1000);
    let found: string = '';
    for (let i: number = 0; i < this.subtitleCues.length; i++) {
      const cue: SubtitleCue = this.subtitleCues[i];
      if (targetMs >= cue.startMs && targetMs <= cue.endMs) {
        found = cue.text;
        break;
      }
      if (cue.startMs > targetMs + 1000) { break; }
    }
    if (found !== this.subtitleCueText) { this.subtitleCueText = found; }
  }

  private async searchOnlineSubtitle(): Promise<void> {
    if (this.subtitleBusy) { return; }
    this.subtitleBusy = true;
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const candidates: SubtitleCandidate[] = await this.makeSubtitleSession(ctx.filesDir).searchOnline();
      this.subtitleCandidates = candidates;
      if (candidates.length === 0) { promptAction.showToast({ message: '未匹配到在线字幕' }); }
    } catch (_e) {
      promptAction.showToast({ message: '在线字幕搜索失败' });
    } finally {
      this.subtitleBusy = false;
    }
  }

  private async pickLocalSubtitle(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const path: string = await this.makeSubtitleSession(ctx.filesDir).pickLocal(ctx);
      if (path.length > 0) {
        this.subtitleUserDisabled = false;
        this.applySubtitlePath(path);
        promptAction.showToast({ message: '已加载本地字幕' });
      }
    } catch (_e) {
      promptAction.showToast({ message: '选择字幕文件失败' });
    }
  }

  private async downloadSubtitle(item: SubtitleCandidate): Promise<void> {
    if (this.subtitleBusy) { return; }
    this.subtitleBusy = true;
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const path: string = await this.makeSubtitleSession(ctx.filesDir).downloadAndRemember(item);
      if (path.length > 0) {
        this.subtitleUserDisabled = false;
        this.applySubtitlePath(path);
        promptAction.showToast({ message: '字幕已下载并加载' });
      }
    } catch (_e) {
      promptAction.showToast({ message: '字幕下载失败' });
    } finally {
      this.subtitleBusy = false;
    }
  }

  private setSubtitleEnabled(isOn: boolean): void {
    this.subtitleUserDisabled = !isOn;
    if (this.subtitleUserDisabled) {
      this.subtitleCueText = '';
      if (this.selectedSubtitleStreamIndex >= 0) {
        try { this.player.deselectTrack(String(this.selectedSubtitleStreamIndex)); } catch (_e) {}
      }
    } else {
      if (this.selectedSubtitleStreamIndex >= 0) {
        try { this.player.selectTrack(String(this.selectedSubtitleStreamIndex)); } catch (_e) {}
      }
      this.updateSubtitleCue();
    }
  }

  private cycleSubStyle(): void {
    this.subStylePreset = (this.subStylePreset + 1) % 3;
    MpvPlayerHolder.setSubStylePreset(this.subStylePreset);
  }

  private subStyleLabel(): string {
    return ['标准白字', '黑底白字', '大号黄字'][this.subStylePreset];
  }

  private openDelayMenu(): void {
    const willOpen: boolean = !this.showDelayMenu;
    this.closeAllToolSheets();
    this.showDelayMenu = willOpen;
  }

  private setAudioDelay(value: number): void {
    promptAction.showToast({ message: 'ijk 内核不支持独立音频延迟，可调字幕延迟' });
  }

  private setSubDelay(value: number): void {
    this.subDelaySec = Math.max(-5, Math.min(5, Math.round(value * 10) / 10));
    this.updateSubtitleCue();
  }

  private resetDelays(): void {
    this.subDelaySec = 0;
    this.updateSubtitleCue();
    promptAction.showToast({ message: '已重置字幕延迟' });
  }

  private openInfoPanel(): void {
    const willOpen: boolean = !this.showInfoPanel;
    this.closeAllToolSheets();
    this.showInfoPanel = willOpen;
    if (willOpen) {
      this.refreshPlaybackInfo();
      this.startInfoAutoRefresh();
    } else {
      this.stopInfoAutoRefresh();
    }
  }

  private startInfoAutoRefresh(): void {
    if (this.infoTimerId !== -1) { return; }
    this.infoTimerId = setInterval((): void => {
      if (!this.disposed && this.showInfoPanel) { this.refreshPlaybackInfo(); }
    }, 1000);
  }

  private stopInfoAutoRefresh(): void {
    if (this.infoTimerId !== -1) { clearInterval(this.infoTimerId); this.infoTimerId = -1; }
  }

  private refreshPlaybackInfo(): void {
    const lines: string[] = [];
    lines.push('内核：ijk (FFmpeg)');
    lines.push('解码：' + (this.softDecodeFallback ? '软解（FFmpeg）' : '硬解优先（mediacodec）'));
    lines.push(`分辨率：${this.videoWidth} × ${this.videoHeight}`);
    lines.push(`缓冲进度：${this.bufferingPercent}%`);
    try {
      const cachedMs: number = this.player.getVideoCachedDuration();
      const cachedBytes: number = this.player.getVideoCachedBytes();
      const bitrate: number = this.player.getBitRate();
      const tcpSpeed: number = this.player.getTcpSpeed();
      const dropRate: number = this.player.getDropFrameRate();
      const decodeFps: number = this.player.getVideoDecodeFramesPerSecond();
      const outputFps: number = this.player.getVideoOutputFramesPerSecond();
      const seekDuration: number = this.player.getSeekLoadDuration();
      if (cachedMs > 0) { lines.push(`视频缓存：${(cachedMs / 1000).toFixed(1)} 秒`); }
      if (cachedBytes > 0) { lines.push(`缓存大小：${(cachedBytes / 1024 / 1024).toFixed(1)} MiB`); }
      if (bitrate > 0) { lines.push(`码率：${(bitrate / 1000).toFixed(0)} kbps`); }
      if (tcpSpeed > 0) { lines.push(`下载速率：${(tcpSpeed / 1000).toFixed(0)} kbps`); }
      if (decodeFps > 0) { lines.push(`解码帧率：${decodeFps.toFixed(1)} fps`); }
      if (outputFps > 0) { lines.push(`输出帧率：${outputFps.toFixed(1)} fps`); }
      if (dropRate > 0) { lines.push(`丢帧率：${dropRate.toFixed(2)}%`); }
      if (seekDuration > 0) { lines.push(`最近 seek 耗时：${seekDuration} ms`); }
      const info: object = this.player.getMediaInfo();
      const rec: Record<string, string> = info as Record<string, string>;
      if (rec['videoDecoder'] !== undefined && rec['videoDecoder'].length > 0) {
        lines.push('视频解码器：' + rec['videoDecoder']);
      }
      if (rec['audioDecoder'] !== undefined && rec['audioDecoder'].length > 0) {
        lines.push('音频解码器：' + rec['audioDecoder']);
      }
    } catch (_e) {}
    this.playbackInfoText = lines.join('\n');
  }

  private pad2(n: number): string {
    return (n < 10 ? '0' : '') + String(n);
  }

  /** ijk 在 BUFFER 模式下支持 screenshot(saveFilePath)；与 mpv 同款写相册 + 应用内预览 */
  private takeScreenshot(withSub: boolean): void {
    if (this.disposed || !this.hasStarted) {
      promptAction.showToast({ message: '请先开始播放' });
      return;
    }
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const dir: string = `${ctx.filesDir}/screenshots`;
      if (!fs.accessSync(dir)) { fs.mkdirSync(dir, true); }
      const now: Date = new Date();
      const stamp: string = `${now.getFullYear()}${this.pad2(now.getMonth() + 1)}${this.pad2(now.getDate())}` +
        `_${this.pad2(now.getHours())}${this.pad2(now.getMinutes())}${this.pad2(now.getSeconds())}`;
      const path: string = `${dir}/ijk_${stamp}.png`;
      this.player.screenshot(path).then((ok: boolean): void => {
        if (this.disposed) { return; }
        if (!ok) {
          promptAction.showToast({ message: '当前硬解模式不支持截图，可切换软解后重试' });
          return;
        }
        this.saveScreenshotToGallery(path, '鸿视截图_' + stamp).then((saved: boolean): void => {
          if (this.disposed) { return; }
          if (saved) {
            try { fs.unlinkSync(path); } catch (_e) {}
            promptAction.showToast({ message: withSub && this.subtitleCueText.length > 0
              ? '画面截图已保存（当前字幕：' + this.subtitleCueText.substring(0, 24) + '）'
              : '画面截图已保存到相册' });
          } else {
            this.screenshotPaths.push(path);
            while (this.screenshotPaths.length > 5) {
              const old: string | undefined = this.screenshotPaths.shift();
              try { if (old !== undefined) { fs.unlinkSync(old); } } catch (_e) {}
            }
            promptAction.showToast({ message: '已保存截图（可在播放信息中查看）' });
          }
        });
      }).catch((): void => {
        promptAction.showToast({ message: '截图失败，请稍后重试' });
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'screenshot failed: %{public}s', String(e));
      promptAction.showToast({ message: '截图失败' });
    }
  }

  private async saveScreenshotToGallery(path: string, title: string): Promise<boolean> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const helper: photoAccessHelper.PhotoAccessHelper = photoAccessHelper.getPhotoAccessHelper(ctx);
      const srcUri: string = fileUri.getUriFromPath(path);
      const configs: photoAccessHelper.PhotoCreationConfig[] = [{
        title: title,
        fileNameExtension: 'png',
        photoType: photoAccessHelper.PhotoType.IMAGE,
        subtype: photoAccessHelper.PhotoSubtype.DEFAULT
      }];
      const destUris: string[] = await helper.showAssetsCreationDialog([srcUri], configs);
      if (destUris.length === 0) { return false; }
      const srcFile: fileIo.File = await fileIo.open(srcUri, fileIo.OpenMode.READ_ONLY);
      const destFile: fileIo.File = await fileIo.open(destUris[0], fileIo.OpenMode.WRITE_ONLY);
      try { await fileIo.copyFile(srcFile.fd, destFile.fd); }
      finally {
        await fileIo.close(srcFile);
        await fileIo.close(destFile);
      }
      return true;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'save screenshot to gallery failed: %{public}s', String(e));
      return false;
    }
  }

  private openScreenshotPreview(index: number): void {
    if (index < 0 || index >= this.screenshotPaths.length) {
      promptAction.showToast({ message: '暂无截图' });
      return;
    }
    this.showInfoPanel = false;
    this.stopInfoAutoRefresh();
    const path: string = this.screenshotPaths[index];
    image.createImageSource(path).createPixelMap().then((pm: image.PixelMap): void => {
      if (this.disposed) { try { pm.release(); } catch (_e) {} return; }
      const old: image.PixelMap | null = this.screenshotPreviewPixel;
      this.screenshotPreviewIndex = index;
      this.screenshotPreviewPixel = pm;
      if (old !== null) { try { old.release(); } catch (_e) {} }
    }).catch((): void => {
      promptAction.showToast({ message: '无法读取截图' });
    });
  }

  private closeScreenshotPreview(): void {
    const old: image.PixelMap | null = this.screenshotPreviewPixel;
    this.screenshotPreviewPixel = null;
    if (old !== null) { try { old.release(); } catch (_e) {} }
  }

  private loadPlaybackModePrefs(): void {
    this.loopMode = PreferencesUtil.getSync('ijk_loop_mode', '不循环');
    this.shuffleEnabled = PreferencesUtil.getBoolSync('ijk_shuffle', false);
    this.abLoopCount = Number(PreferencesUtil.getSync('ijk_ab_loop_count', '0')) || 0;
  }

  private applyLoopSettings(): void {
    const singleLoop: boolean = this.loopMode === '单集循环' && this.abLoopA < 0;
    try { this.player.setLoopCount(singleLoop); } catch (_e) {}
  }

  private openAbLoopMenu(): void {
    const willOpen: boolean = !this.showAbLoopMenu;
    this.closeAllToolSheets();
    this.showAbLoopMenu = willOpen;
  }

  private openLoopMenu(): void {
    const willOpen: boolean = !this.showLoopMenu;
    this.closeAllToolSheets();
    this.showLoopMenu = willOpen;
  }

  private resetAbLoopSilent(): void {
    this.abLoopA = -1;
    this.abLoopB = -1;
    this.abLoopRemaining = -1;
    this.applyLoopSettings();
  }

  private setAbLoopPoint(which: 'A' | 'B'): void {
    const t: number = this.currentPositionSec;
    if (which === 'A') {
      this.abLoopA = t;
      this.abLoopB = -1;
      this.abLoopRemaining = -1;
      promptAction.showToast({ message: '已设置 A 点 ' + this.formatTime(t) });
    } else {
      if (this.abLoopA < 0) { promptAction.showToast({ message: '请先设置 A 点' }); return; }
      if (t <= this.abLoopA + 0.5) { promptAction.showToast({ message: 'B 点需晚于 A 点' }); return; }
      this.abLoopB = t;
      this.abLoopRemaining = this.abLoopCount;
      promptAction.showToast({ message: 'A-B 循环已开启' });
    }
  }

  private clearAbLoop(): void {
    this.resetAbLoopSilent();
    promptAction.showToast({ message: '已清除 A-B 循环' });
  }

  private setAbLoopCount(count: number): void {
    this.abLoopCount = count;
    PreferencesUtil.put('ijk_ab_loop_count', String(count)).catch((): void => {});
  }

  private setLoopMode(mode: string): void {
    this.loopMode = mode;
    PreferencesUtil.put('ijk_loop_mode', mode).catch((): void => {});
    this.applyLoopSettings();
    promptAction.showToast({ message: '循环模式：' + mode });
  }

  private setShuffleEnabled(enabled: boolean): void {
    this.shuffleEnabled = enabled;
    PreferencesUtil.putBool('ijk_shuffle', enabled).catch((): void => {});
  }

  private applyAbLoop(seconds: number): void {
    if (this.abLoopA < 0 || this.abLoopB <= 0 || seconds < this.abLoopB) { return; }
    if (this.abLoopRemaining > 0) {
      this.abLoopRemaining--;
      if (this.abLoopRemaining <= 0) {
        this.resetAbLoopSilent();
        promptAction.showToast({ message: 'A-B 循环已结束' });
        return;
      }
    }
    this.seekAbsolute(this.abLoopA);
  }

  private handleEof(): void {
    const now: number = Date.now();
    if (now - this.lastEofHandledAt < 1000) { return; }
    this.lastEofHandledAt = now;
    if (this.loopMode === '单集循环') {
      this.seekAbsolute(0);
      try { this.player.start(); } catch (_e) {}
      this.playing = true;
      this.danmakuPlaying = true;
      return;
    }
    if (this.episodes.length > 1) {
      let next: number = this.epIndex + 1;
      if (this.shuffleEnabled) {
        next = Math.floor(Math.random() * this.episodes.length);
      } else if (this.loopMode === '列表循环') {
        next = (this.epIndex + 1) % this.episodes.length;
      }
      if (next >= 0 && next < this.episodes.length) {
        this.openEpisode(next, true);
        return;
      }
    }
    this.saveHistory(true);
    promptAction.showToast({ message: '播放结束' });
  }

  private loadVideoSkipConfig(): Promise<void> {
    return loadSkipCfg(this.sourceKey, this.vodId, this.url, this.baseTitle).then((cfg: VideoSkipConfig): void => {
      this.applyVideoSkipConfig(cfg);
    }).catch((): void => {});
  }

  private applyVideoSkipConfig(cfg: VideoSkipConfig): void {
    this.videoSkipEnabled = cfg.enabled;
    this.videoSkipIntroSec = cfg.introSec;
    this.videoSkipOutroSec = cfg.outroSec;
    this.videoSkipIntroMin = Math.floor(cfg.introSec / 60);
    this.videoSkipIntroSecPart = cfg.introSec % 60;
    this.videoSkipOutroMin = Math.floor(cfg.outroSec / 60);
    this.videoSkipOutroSecPart = cfg.outroSec % 60;
    this.skipIntroOutro = cfg.enabled;
    this.skipIntroSec = cfg.introSec;
    this.skipOutroSec = cfg.outroSec;
    this.resetSkipFlags();
  }

  private async saveVideoSkipConfig(): Promise<void> {
    const cfg: VideoSkipConfig = {
      enabled: this.videoSkipEnabled,
      introSec: this.videoSkipIntroSec,
      outroSec: this.videoSkipOutroSec
    };
    const seq: number = ++this.skipSaveSeq;
    const ok: boolean = await saveSkipCfg(this.sourceKey, this.vodId, this.url, this.baseTitle, cfg);
    if (seq !== this.skipSaveSeq) { return; }
    promptAction.showToast({ message: ok ? '片头片尾设置已保存（本剧所有集）' : '片头片尾设置保存失败',
      duration: ok ? 1600 : 2000 });
  }

  private setVideoIntroSec(sec: number): void {
    this.videoSkipIntroSec = sec;
    this.videoSkipIntroMin = Math.floor(sec / 60);
    this.videoSkipIntroSecPart = sec % 60;
    this.skipIntroSec = sec > 0 ? sec : 0;
    if (this.videoSkipEnabled) { this.resetSkipFlags(); }
    this.saveVideoSkipConfig().catch((): void => {});
  }

  private setVideoOutroSec(sec: number): void {
    this.videoSkipOutroSec = sec;
    this.videoSkipOutroMin = Math.floor(sec / 60);
    this.videoSkipOutroSecPart = sec % 60;
    this.skipOutroSec = sec > 0 ? sec : 0;
    if (this.videoSkipEnabled) { this.resetSkipFlags(); }
    this.saveVideoSkipConfig().catch((): void => {});
  }

  private adjustIntroMin(delta: number): void {
    this.videoSkipIntroMin = Math.max(0, Math.min(99, this.videoSkipIntroMin + delta));
    this.commitIntroTime();
  }

  private adjustIntroSec(delta: number): void {
    this.videoSkipIntroSecPart = Math.max(0, Math.min(59, this.videoSkipIntroSecPart + delta));
    this.commitIntroTime();
  }

  private adjustOutroMin(delta: number): void {
    this.videoSkipOutroMin = Math.max(0, Math.min(99, this.videoSkipOutroMin + delta));
    this.commitOutroTime();
  }

  private adjustOutroSec(delta: number): void {
    this.videoSkipOutroSecPart = Math.max(0, Math.min(59, this.videoSkipOutroSecPart + delta));
    this.commitOutroTime();
  }

  private commitIntroTime(): void {
    const total: number = this.videoSkipIntroMin * 60 + this.videoSkipIntroSecPart;
    this.videoSkipIntroSec = total;
    this.skipIntroSec = total > 0 ? total : 0;
    if (this.videoSkipEnabled) { this.resetSkipFlags(); }
    this.saveVideoSkipConfig().catch((): void => {});
  }

  private commitOutroTime(): void {
    const total: number = this.videoSkipOutroMin * 60 + this.videoSkipOutroSecPart;
    this.videoSkipOutroSec = total;
    this.skipOutroSec = total > 0 ? total : 0;
    if (this.videoSkipEnabled) { this.resetSkipFlags(); }
    this.saveVideoSkipConfig().catch((): void => {});
  }

  private toggleVideoSkip(): void {
    this.videoSkipEnabled = !this.videoSkipEnabled;
    this.saveVideoSkipConfig().catch((): void => {});
  }

  private resetSkipFlags(): void {
    this.skipIntroDone = false;
    this.skipOutroDone = false;
    this.lastSkipSeekAt = 0;
  }

  private applySkipIntroOutro(seconds: number): void {
    if (!this.skipIntroOutro || this.currentDurationSec <= 0) { return; }
    const decision: SkipSeekDecision = decideSkipSeek(
      seconds, this.currentDurationSec, this.skipIntroOutro,
      this.skipIntroSec, this.skipOutroSec,
      this.skipIntroDone, this.skipOutroDone, this.lastSkipSeekAt, Date.now());
    if (decision.markIntroDone) { this.skipIntroDone = true; }
    if (decision.targetSec < 0) { return; }
    this.seekAbsolute(decision.targetSec);
    if (decision.kind === 'intro') { this.skipIntroDone = true; }
    if (decision.kind === 'outro') { this.skipOutroDone = true; }
    this.lastSkipSeekAt = Date.now();
  }

  private saveHistory(force: boolean = false): void {
    if (this.vodId.length === 0 || this.sourceKey.length === 0) { return; }
    const ep: IjkEpisode | undefined = this.episodes[this.epIndex];
    const epKey: string = this.episodes.length + '|' +
      (this.episodes.length > 0 ? this.episodes[0].url : '') + '|' +
      (this.episodes.length > 0 ? this.episodes[this.episodes.length - 1].url : '');
    if (epKey !== this.episodesJsonKey) {
      this.episodesJsonKey = epKey;
      this.episodesJsonCache = JSON.stringify(this.episodes);
    }
    this.historySaver.save({
      vodId: this.vodId,
      sourceKey: this.sourceKey,
      name: this.videoName,
      pic: this.pic,
      epName: ep !== undefined ? ep.name : this.title,
      epIndex: this.epIndex,
      flag: this.flag,
      updateTime: Date.now(),
      duration: Math.round(this.currentDurationSec * 1000),
      position: Math.round(this.currentPositionSec * 1000),
      epUrl: ep !== undefined ? ep.url : this.url,
      episodes: this.episodesJsonCache,
      playerEngine: 'ijk 内核'
    }, force);
  }

  private async loadDanmaku(): Promise<void> {
    if (this.danmakuLoading) { return; }
    this.danmakuLoading = true;
    try {
      const enabled: boolean = await PreferencesUtil.getBool('danmaku_enabled', false);
      this.danmakuEnabled = enabled;
      if (!enabled) { return; }
      const prefResults: (string | boolean)[] = await Promise.all([
        PreferencesUtil.get('danmaku_local_path', ''),
        PreferencesUtil.getBool('danmaku_auto', false),
        PreferencesUtil.get('danmaku_api_url', DEFAULT_DANMAKU_API)
      ]);
      const local: string = prefResults[0] as string;
      const auto: boolean = prefResults[1] as boolean;
      const apiRaw: string = prefResults[2] as string;
      if (local.length > 0) {
        const localItems: DanmakuItem[] = DanmakuService.loadLocal(local);
        if (localItems.length > 0) {
          this.danmakuItems = localItems;
          return;
        }
      }
      if (!auto) { return; }
      let api: string = apiRaw;
      if (api.trim().length === 0) { api = DEFAULT_DANMAKU_API; }
      const title: string = DanmakuService.cleanTitle(this.videoName.length > 0 ? this.videoName : this.baseTitle);
      if (title.length === 0) { return; }
      const episode: string =
        this.episodes.length > this.epIndex && this.episodes[this.epIndex].name.length > 0
          ? this.episodes[this.epIndex].name
          : ('第' + (this.epIndex + 1) + '集');
      const candidates = await DanmakuService.searchCandidates(api, title, episode);
      if (candidates.length > 0) {
        const items: DanmakuItem[] = await DanmakuService.load(candidates[0].url);
        if (!this.disposed) {
          this.danmakuItems = items;
          hilog.info(DOMAIN, TAG, 'danmaku loaded %{public}d for %{public}s', items.length, title);
        }
      } else {
        hilog.warn(DOMAIN, TAG, 'danmaku no candidate for %{public}s %{public}s', title, episode);
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'danmaku load failed: %{public}s', String(e));
    } finally {
      this.danmakuLoading = false;
    }
  }

  private toggleDanmaku(): void {
    this.danmakuEnabled = !this.danmakuEnabled;
  }

  private updateCastMetadata(): void {
    this.castHelper.updateMetadata(this.title, this.pic,
      this.episodes.length > 0 && this.epIndex >= 0 ? this.episodes[this.epIndex].name : '', this.url)
      .catch((): void => {});
  }

  /** 听视频模式与锁屏播控：复用系统 AVSession 桥，与 AVPlayer / mpv 行为一致 */
  private setupMediaSession(): void {
    const hooks: AudioMediaSessionHooks = new AudioMediaSessionHooks();
    hooks.onPlay = (): void => { if (!this.playing) { this.togglePlay(); } };
    hooks.onPause = (): void => { if (this.playing) { this.togglePlay(); } };
    hooks.onStop = (): void => { this.closePage(); };
    hooks.onNext = (): void => { this.openEpisode(this.epIndex + 1); };
    hooks.onPrevious = (): void => { this.openEpisode(this.epIndex - 1); };
    hooks.onFastForward = (sec: number): void => { this.seekBy(sec * 1000); };
    hooks.onRewind = (sec: number): void => { this.seekBy(-sec * 1000); };
    this.mediaSessionHooks = hooks;
  }

  private startListenVideoSession(): void {
    if (!isListenVideoEnabled() || this.listenBgActive) { return; }
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      AudioMediaSessionBridge.shared().start(ctx, this.mediaSessionHooks as AudioMediaSessionHooks,
        AudioMediaSessionBridge.TAG_VIDEO_LISTEN).then((ok: boolean): void => {
        if (ok && !this.disposed && isListenVideoEnabled()) {
          this.listenBgActive = true;
          this.pushListenVideoMetadata();
          this.syncListenVideoState(true);
        }
      }).catch((): void => {});
    } catch (_e) {}
  }

  private pushListenVideoMetadata(): void {
    if (!this.listenBgActive) { return; }
    const bridge: AudioMediaSessionBridge = AudioMediaSessionBridge.shared();
    const epName: string = (this.epIndex >= 0 && this.epIndex < this.episodes.length)
      ? this.episodes[this.epIndex].name : '';
    bridge.setMetadata(this.vodId.length > 0 ? this.vodId : this.url,
      this.baseTitle, epName, this.coverPixel, this.durationMs).catch((): void => {});
    if (this.episodes.length > 1 && this.listenQueueKey !== this.vodId) {
      this.listenQueueKey = this.vodId;
      bridge.setQueue(this.baseTitle, this.episodes.map((e: IjkEpisode): string => e.name)).catch((): void => {});
    }
  }

  private syncListenVideoState(force: boolean = false): void {
    if (!this.listenBgActive) { return; }
    const now: number = Date.now();
    if (!force && now - this.listenLastSyncAt < 1000) { return; }
    this.listenLastSyncAt = now;
    AudioMediaSessionBridge.shared().setState(
      this.playing ? AudioMediaPlaybackState.PLAYING : AudioMediaPlaybackState.PAUSED,
      this.positionMs, this.speed, this.epIndex).catch((): void => {});
    AudioMediaSessionBridge.shared().updateDuration(this.durationMs);
  }

  private enterListenVideoBackground(): void {
    if (!isListenVideoEnabled()) { return; }
    if (!this.playing) { this.startListenVideoSession(); }
    else { this.startListenVideoSession(); }
  }

  private exitListenVideoBackground(): void {
    if (!this.listenBgActive) { return; }
    this.syncListenVideoState(true);
  }

  private async loadCachedCover(raw: string): Promise<image.PixelMap | null> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const path: string = `${ctx.cacheDir}/cover_${coverCacheKey(raw)}.img`;
      if (fs.accessSync(path)) {
        const src: image.ImageSource = image.createImageSource(path);
        const pm: image.PixelMap = await src.createPixelMap();
        src.release();
        return pm;
      }
      return null;
    } catch (_e) { return null; }
  }

  private releaseCoverPixel(pm: image.PixelMap | null): void {
    try { if (pm !== null) { pm.release(); } } catch (_e) {}
  }

  private startCoverTransition(): void {
    if (this.transTimer !== -1) { clearTimeout(this.transTimer); }
    this.transCoverOpacity = 1;
    this.transCoverVisible = this.pic.length > 0;
    if (!this.transCoverVisible) { return; }
    this.transTimer = setTimeout((): void => {
      this.transTimer = -1;
      this.transCoverOpacity = 0;
      this.scheduleTimer((): void => { this.transCoverVisible = false; }, 300);
    }, 260);
  }

  private async applyOrientation(mode: 'system' | 'landscape' | 'portrait'): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      await OrientationManager.applyWindowMode(ctx, mode);
    } catch (_e) {}
  }

  private toggleOrientation(): void {
    const modes: ('system' | 'portrait' | 'landscape')[] = ['portrait', 'landscape', 'system'];
    const next: 'system' | 'portrait' | 'landscape' = modes[(modes.indexOf(this.orientationMode) + 1) % modes.length];
    this.orientationMode = next;
    this.isLand = next === 'landscape';
    this.applyOrientation(next).catch((): void => {});
    this.scheduleHideControls();
  }

  /**
   * 退桌面自动进入系统画中画（与 LivePlayPage / MpvPlayerPage 一致）。
   * 只启用 setAutoStartEnabled(true)，不手动 startPiP()（手动拉起会夺走 XComponent surface 导致不播放）。
   */
  private async ensureIjkPiP(): Promise<void> {
    if (this.disposed || this.pipController !== null || this.pipInited) { return; }
    if (isListenVideoEnabled() || !PiPWindow.isPiPEnabled()) { return; }
    if (!PreferencesUtil.getBoolSync('float_play_enabled', true)) { return; }
    this.pipInited = true;
    try {
      const w: number = this.videoWidth > 0 ? this.videoWidth : 1920;
      const h: number = this.videoHeight > 0 ? this.videoHeight : 1080;
      const config: PiPWindow.PiPConfiguration = {
        context: this.getUIContext().getHostContext() as common.UIAbilityContext,
        componentController: this.pipXcController,
        templateType: PiPWindow.PiPTemplateType.VIDEO_PLAY,
        contentWidth: w,
        contentHeight: h
      };
      const c: PiPWindow.PiPController = await PiPWindow.create(config);
      if (this.disposed) {
        try { c.setAutoStartEnabled(false); } catch (_e) {}
        this.pipInited = false;
        return;
      }
      this.pipController = c;
      c.setAutoStartEnabled(true);
      c.on('controlEvent', (event: PiPWindow.ControlEventParam): void => {
        if (event.controlType === PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE) {
          this.togglePlay();
        }
      });
      c.on('stateChange', (state: PiPWindow.PiPState, reason: string): void => {
        hilog.info(DOMAIN, TAG, 'pip state=%{public}d reason=%{public}s', state, reason);
        if (state === PiPWindow.PiPState.STARTED) {
          this.pipActive = true;
          AppStorage.setOrCreate<boolean>('pipActiveGlobal', true);
          AppStorage.setOrCreate<boolean>('floatPipActive', false);
          AppStorage.setOrCreate<string>('pipRestorePage', 'pages/IJKPlayerPage');
          this.syncIjkPiPStatus();
        } else if (state === PiPWindow.PiPState.ABOUT_TO_RESTORE) {
          AppStorage.setOrCreate<boolean>('floatPipActive', false);
          try {
            PlayerSystemBars.hideStatusAfterRestore(getContext(this) as common.UIAbilityContext);
          } catch (_eBars) {}
          // 部分机型还原后不再回调 STOPPED：若 600ms 后仍是同一控制器，主动清理并重新武装 autoStart
          const restoringController: PiPWindow.PiPController | null = this.pipController;
          this.scheduleTimer((): void => {
            if (!this.disposed && this.playing && this.pipController === restoringController) {
              this.stopIjkPiP();
              this.ensureIjkPiP();
            }
          }, 600);
        } else if (state === PiPWindow.PiPState.STOPPED) {
          this.pipActive = false;
          AppStorage.setOrCreate<boolean>('pipActiveGlobal', false);
          AppStorage.setOrCreate<boolean>('floatPipActive', false);
          const oldController: PiPWindow.PiPController | null = this.pipController;
          this.pipController = null;
          this.pipInited = false;
          if (oldController !== null) {
            try { oldController.setAutoStartEnabled(false); } catch (_e) {}
            try { oldController.off('stateChange'); oldController.off('controlEvent'); } catch (_e) {}
          }
          // 用户点小窗关闭/拖入垃圾桶：暂停播放，避免后台继续出声
          const userClosed: boolean = reason === 'panelActionDelete' || reason === 'dragDelete'
            || ((reason === '0' || reason.length === 0) && !this.pipStopRequestedByApp);
          this.pipStopRequestedByApp = false;
          if (userClosed) {
            if (this.playing) { this.togglePlay(); }
            this.saveHistory(true);
            return;
          }
          // 从画中画还原全屏时系统会以 requestDelete 销毁旧控制器，需重建并重新武装 autoStart
          if (!this.disposed && this.playing) {
            this.scheduleTimer((): void => { this.ensureIjkPiP(); }, 300);
          }
        }
      });
      this.syncIjkPiPStatus();
    } catch (e) {
      this.pipInited = false;
      this.pipController = null;
      hilog.warn(DOMAIN, TAG, 'pip init failed: %{public}s', String(e));
    }
  }

  private startIjkPipStopWatcher(): void {
    this.pipStopWatcher.start((): void => {
      if (!this.pipActive) { return; }
      this.pipStopRequestedByApp = true;
      this.stopIjkPiP();
    });
  }

  private syncIjkPiPStatus(): void {
    const c: PiPWindow.PiPController | null = this.pipController;
    if (c === null) { return; }
    try {
      c.updatePiPControlStatus(PiPWindow.PiPControlType.VIDEO_PLAY_PAUSE,
        this.playing ? PiPWindow.PiPControlStatus.PLAY : PiPWindow.PiPControlStatus.PAUSE);
    } catch (_e) {}
  }

  private setIjkPiPAutoStart(enabled: boolean): void {
    const c: PiPWindow.PiPController | null = this.pipController;
    if (c === null) { return; }
    try { c.setAutoStartEnabled(enabled && !isListenVideoEnabled()); } catch (_e) {}
  }

  private stopIjkPiP(): void {
    const c: PiPWindow.PiPController | null = this.pipController;
    const wasActive: boolean = this.pipActive;
    this.pipActive = false;
    this.pipInited = false;
    this.pipController = null;
    if (c !== null) {
      try { c.setAutoStartEnabled(false); } catch (_e) {}
      try { c.off('stateChange'); c.off('controlEvent'); } catch (_e) {}
      if (wasActive || AppStorage.get<boolean>('pipActiveGlobal') === true) {
        this.pipStopRequestedByApp = true;
        try { c.stopPiP().catch((_e: Object): void => {}); } catch (_e) {}
      }
    }
    AppStorage.setOrCreate<boolean>('pipActiveGlobal', false);
    AppStorage.setOrCreate<boolean>('floatPipActive', false);
  }

  /** 回到播放页前台时重建 PiP 控制器：部分机型还原小窗后不回调 ABOUT_TO_RESTORE/STOPPED，
   *  旧控制器残留会让 setAutoStartEnabled 失效，表现为只能进入一次 PiP。 */
  private refreshIjkPiPForForeground(): void {
    if (this.disposed || !this.playing || isListenVideoEnabled()
      || !PiPWindow.isPiPEnabled()
      || !PreferencesUtil.getBoolSync('float_play_enabled', true)) {
      return;
    }
    this.stopIjkPiP();
    this.scheduleTimer((): void => { this.ensureIjkPiP(); }, 250);
  }

  private toggleScreenLock(): void {
    this.screenLocked = !this.screenLocked;
    if (this.screenLocked) { this.showControls = false; }
    this.showLockButtonAutoHide();
  }

  private showLockButtonAutoHide(): void {
    this.lockButtonVisible = true;
    this.clearLockButtonTimer();
    if (this.screenLocked) {
      this.lockHideTimerId = setTimeout((): void => {
        this.lockHideTimerId = -1;
        if (!this.disposed && this.screenLocked) { this.lockButtonVisible = false; }
      }, LOCK_BUTTON_AUTO_HIDE_MS);
    }
  }

  private clearLockButtonTimer(): void {
    if (this.lockHideTimerId !== -1) { clearTimeout(this.lockHideTimerId); this.lockHideTimerId = -1; }
  }

  private scheduleHideControls(): void {
    if (!this.playing || this.screenLocked || this.hasAnyPopup()) { return; }
    this.scheduleTimer((): void => {
      if (!this.disposed && this.playing && !this.hasAnyPopup() && !this.castPickerOpen) {
        this.showControls = false;
      }
    }, 5000);
  }

  private hasAnyPopup(): boolean {
    return this.showSpeedMenu || this.showSubtitleMenu || this.showAudioMenu
      || this.showAudioEffectMenu || this.showDelayMenu || this.showInfoPanel
      || this.showAbLoopMenu || this.showLoopMenu || this.showSkipSettings
      || (this.showEpisodes && this.episodes.length > 0);
  }

  private closeAllToolSheets(): void {
    this.showSpeedMenu = false;
    this.showSubtitleMenu = false;
    this.showAudioMenu = false;
    this.showAudioEffectMenu = false;
    this.showDelayMenu = false;
    this.showInfoPanel = false;
    this.showAbLoopMenu = false;
    this.showLoopMenu = false;
    this.showSkipSettings = false;
    this.stopInfoAutoRefresh();
  }

  private onLongPressStart(): void {
    this.longPressActive = true;
    this.speedBeforeLongPress = this.speed;
    try { this.player.setSpeed('2.0'); } catch (_e) {}
    promptAction.showToast({ message: '临时 2x 倍速', duration: 900 });
  }

  private onLongPressEnd(): void {
    if (!this.longPressActive) { return; }
    this.longPressActive = false;
    this.lastLongPressEndTime = Date.now();
    try { this.player.setSpeed(String(this.speedBeforeLongPress)); } catch (_e) {}
  }

  private initSystemVolume(): void {
    try {
      if (this.volumeCb !== null) {
        try { audio.getAudioManager().getVolumeManager().off('volumeChange', this.volumeCb); } catch (_e) {}
        this.volumeCb = null;
      }
      const am: audio.AudioManager = audio.getAudioManager();
      const vgm: audio.AudioVolumeGroupManager = am.getVolumeManager().getVolumeGroupManagerSync(audio.DEFAULT_VOLUME_GROUP_ID);
      this.sysMaxVolume = vgm.getMaxVolumeSync(audio.AudioVolumeType.MEDIA);
      this.sysVolume = vgm.getVolumeSync(audio.AudioVolumeType.MEDIA);
      const cb: (e: audio.VolumeEvent) => void = (e: audio.VolumeEvent): void => {
        if (!this.disposed && e.volumeType === audio.AudioVolumeType.MEDIA) { this.sysVolume = e.volume; }
      };
      this.volumeCb = cb;
      am.getVolumeManager().on('volumeChange', cb);
    } catch (_e) {}
  }

  private setSystemVolume(level: number): void {
    if (this.sysMaxVolume <= 0) { return; }
    const clamped: number = Math.max(0, Math.min(this.sysMaxVolume, level));
    this.sysVolume = clamped;
    try {
      audio.getAudioManager().setVolume(audio.AudioVolumeType.MEDIA, clamped).catch((_e: Object): void => {});
    } catch (_e) {}
  }

  private showGestureFeedback(text: string): void {
    this.gestureHudText = text;
    this.showGestureHud = true;
    this.clearGestureHudTimer();
    this.gestureHudTimer = setTimeout((): void => {
      this.gestureHudTimer = -1;
      this.showGestureHud = false;
    }, 900);
  }

  private clearGestureHudTimer(): void {
    if (this.gestureHudTimer !== -1) { clearTimeout(this.gestureHudTimer); this.gestureHudTimer = -1; }
  }

  private async applyBrightness(b: number, force: boolean = false): Promise<void> {
    const value: number = Math.max(0.05, Math.min(1, b));
    this.screenBrightness = value;
    this.showGestureFeedback('亮度 ' + Math.round(value * 100) + '%');
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      if (this.brightWin === null) { this.brightWin = await window.getLastWindow(ctx); }
      if (!this.disposed && (force || value !== this.lastBrightVal)) {
        this.lastBrightVal = value;
        await this.brightWin.setWindowBrightness(value);
      }
    } catch (_e) {}
  }

  private onIjkPanStart(fingerX: number, fingerY: number): void {
    this.panAxis = 'vertical';
    this.gestureIsLeft = fingerX < (this.containerW > 0 ? this.containerW : 360) / 2;
    this.gestureStartBrightness = this.screenBrightness;
    this.gestureStartVolume = this.sysVolume;
    this.brightTouched = this.gestureIsLeft;
    if (fingerY < 0) { this.panAxis = ''; }
  }

  private onIjkPanUpdate(dy: number): void {
    const delta: number = -dy / 220;
    if (this.gestureIsLeft) {
      this.applyBrightness(this.gestureStartBrightness + delta).catch((): void => {});
    } else {
      this.setSystemVolume(Math.round(this.gestureStartVolume + delta * this.sysMaxVolume));
      this.showGestureFeedback('音量 ' + Math.round(this.sysVolume / this.sysMaxVolume * 100) + '%');
    }
  }

  private onIjkPanEnd(): void {
    this.panAxis = '';
    this.lastPanEndTime = Date.now();
  }

  private onIjkHorizPanStart(): void {
    this.panAxis = 'horizontal';
    this.gestureStartSeekMs = this.positionMs;
    this.gestureSeekTargetMs = this.positionMs;
  }

  private onIjkHorizPanUpdate(dx: number): void {
    if (this.durationMs <= 0) { return; }
    const screenW: number = this.containerW > 0 ? this.containerW : 360;
    const target: number = Math.max(0, Math.min(this.durationMs,
      this.gestureStartSeekMs + (dx / screenW) * this.durationMs));
    this.gestureSeekTargetMs = target;
    const deltaSec: number = Math.round((target - this.gestureStartSeekMs) / 1000);
    this.showGestureFeedback((deltaSec >= 0 ? '快进 +' : '快退 ') + deltaSec + ' 秒');
  }

  private onIjkHorizPanEnd(): void {
    if (this.panAxis === 'horizontal' && this.durationMs > 0
      && Math.abs(this.gestureSeekTargetMs - this.gestureStartSeekMs) > 1000) {
      this.seekAbsolute(this.gestureSeekTargetMs / 1000);
    }
    this.panAxis = '';
    this.lastPanEndTime = Date.now();
  }

  private updateSysTime(): void {
    const d: Date = new Date();
    this.sysTime = this.pad2(d.getHours()) + ':' + this.pad2(d.getMinutes());
  }

  private startNetSpeedTimer(): void {
    if (this.netTimerId !== -1) { clearInterval(this.netTimerId); }
    this.lastRxBytes = -1;
    this.netTimerId = setInterval((): void => {
      if (this.disposed) { return; }
      statistics.getAllRxBytes().then((rx: number): void => {
        if (this.disposed) { return; }
        if (this.lastRxBytes >= 0 && rx >= this.lastRxBytes) {
          this.netSpeed = this.formatSpeed(rx - this.lastRxBytes);
        }
        this.lastRxBytes = rx;
      }).catch((): void => {});
    }, 1000);
  }

  private formatSpeed(bytesPerSec: number): string {
    if (bytesPerSec <= 0) { return '0KB/s'; }
    if (bytesPerSec >= 1024 * 1024) { return (bytesPerSec / 1024 / 1024).toFixed(2) + 'MB/s'; }
    return Math.round(bytesPerSec / 1024) + 'KB/s';
  }

  private cycleScale(): void {
    this.scaleMode = (this.scaleMode + 1) % this.scaleNames.length;
    hilog.info(DOMAIN, TAG, 'scale mode=%{public}s box=%{public}dx%{public}d scale=%{public}s x %{public}s',
      this.scaleNames[this.scaleMode], this.videoBoxW(), this.videoBoxH(),
      this.visualScaleX().toFixed(3), this.visualScaleY().toFixed(3));
    promptAction.showToast({ message: '画面比例：' + this.scaleNames[this.scaleMode] });
  }

  private landscapeLayout(): boolean {
    return this.isLand && isWide(this.bp);
  }

  private videoAspect(): number {
    if (this.videoWidth <= 0 || this.videoHeight <= 0) { return 16 / 9; }
    return this.videoWidth / this.videoHeight;
  }

  /** XComponent 基准尺寸恒为视频真实比例（等比适配），三档比例通过 ArkUI scale 变换实现：
   *  @ohos/ijkplayer 无拉伸/裁剪选项，渲染器固定按 native window 等比适配，仅改 XComponent 宽高无效。 */
  private videoBoxW(): number {
    const cw: number = this.containerW;
    const ch: number = this.containerH;
    if (cw <= 0 || ch <= 0) { return 0; }
    const ar: number = this.videoAspect();
    const cr: number = cw / ch;
    return ar > cr ? cw : ch * ar;
  }

  private videoBoxH(): number {
    const cw: number = this.containerW;
    const ch: number = this.containerH;
    if (cw <= 0 || ch <= 0) { return 0; }
    const ar: number = this.videoAspect();
    const cr: number = cw / ch;
    const h: number = ar > cr ? cw / ar : ch;
    return h > 0 ? h : ch;
  }

  private visualScaleX(): number {
    const bw: number = this.videoBoxW();
    const bh: number = this.videoBoxH();
    const cw: number = this.containerW;
    const ch: number = this.containerH;
    if (bw <= 0 || bh <= 0 || cw <= 0 || ch <= 0) { return 1; }
    if (this.scaleMode === 1) { return cw / bw; }
    if (this.scaleMode === 2) { return Math.max(cw / bw, ch / bh); }
    return 1;
  }

  private visualScaleY(): number {
    const bw: number = this.videoBoxW();
    const bh: number = this.videoBoxH();
    const cw: number = this.containerW;
    const ch: number = this.containerH;
    if (bw <= 0 || bh <= 0 || cw <= 0 || ch <= 0) { return 1; }
    if (this.scaleMode === 1) { return ch / bh; }
    if (this.scaleMode === 2) { return Math.max(cw / bw, ch / bh); }
    return 1;
  }

  private topBarTitle(): string {
    return this.title;
  }

  private topBarSubtitle(): string {
    if (this.episodes.length > 0 && this.epIndex >= 0 && this.epIndex < this.episodes.length) {
      return this.episodes[this.epIndex].name;
    }
    return '';
  }

  private useSidePanel(): boolean {
    return isWide(this.bp) && this.isLand;
  }

  private rightDockWidth(): number {
    return this.useSidePanel() ? 320 : 0;
  }

  private skipDockWidth(): number {
    return this.useSidePanel() ? 360 : 0;
  }

  private episodeNames(): string[] {
    return this.episodes.map((e: IjkEpisode): string => e.name);
  }

  private episodesSubtitle(): string {
    return `共 ${this.episodes.length} 集 · 当前第 ${this.epIndex + 1} 集`;
  }

  private formatTime(seconds: number): string {
    if (!Number.isFinite(seconds) || seconds < 0) { return '00:00'; }
    const total: number = Math.floor(seconds);
    const h: number = Math.floor(total / 3600);
    const m: number = Math.floor((total % 3600) / 60);
    const s: number = total % 60;
    const mm: string = (m < 10 ? '0' : '') + m;
    const ss: string = (s < 10 ? '0' : '') + s;
    return h > 0 ? `${h}:${mm}:${ss}` : `${mm}:${ss}`;
  }

  private async openEpisode(index: number, auto: boolean = false): Promise<void> {
    if (index < 0 || index >= this.episodes.length) {
      if (!auto) { promptAction.showToast({ message: '没有更多剧集' }); }
      return;
    }
    this.epIndex = index;
    this.resetAbLoopSilent();
    this.resetSkipFlags();
    this.hwdecTried = false;
    this.softDecodeFallback = !this.hwdecUserEnabled;
    this.streamOpened = false;
    this.resumeApplied = false;
    this.resumeSec = 0;
    this.hasResume = false;
    this.hasStarted = false;
    this.progress.currentSec = 0;
    this.progress.sliderSec = 0;
    this.positionMs = 0;
    this.durationMs = 0;
    this.subtitleCueText = '';
    this.subtitleCues = [];
    this.title = this.baseTitle + (this.episodes[index].name.length > 0 ? ' · ' + this.episodes[index].name : '');
    this.url = this.episodes[index].url;
    this.updateCastMetadata();
    this.saveHistory(true);
    // 切集同样经统一解析门：海阔规则选集 URL 可能是未解析的采集 ID 或网盘令牌
    this.prepareAndOpen(this.url, this.headers, true)
      .catch((e: Error): void => { this.showError(e.message); });
  }

  private openInputUrl(): void {
    const raw: string = this.inputUrl.trim();
    if (raw.length === 0) {
      promptAction.showToast({ message: '请输入播放地址' });
      return;
    }
    this.url = raw;
    this.headers = new Map<string, string>();
    this.episodes = [];
    this.episodeDS.setData([]);
    this.epIndex = 0;
    this.title = 'ijk 播放';
    this.baseTitle = 'ijk 播放';
    this.sourceKey = '';
    this.flag = '';
    this.vodId = '';
    this.error = '';
    this.playing = true;
    this.hwdecTried = false;
    this.softDecodeFallback = !this.hwdecUserEnabled;
    this.streamOpened = false;
    this.prepareAndOpen(raw, new Map<string, string>(), false)
      .catch((e: Error): void => { this.showError(e.message); });
  }

  private async browseLocalVideo(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      const dp = new picker.DocumentViewPicker(ctx);
      const opt = new picker.DocumentSelectOptions();
      opt.maxSelectNumber = 1;
      opt.fileSuffixFilters = ['.mp4', '.mkv', '.avi', '.mov', '.ts', '.m4v', '.webm', '.flv', '.wmv', '.rmvb', '.mpg', '.mpeg', '.3gp', '.vob', '.m3u8'];
      const uris: string[] = await dp.select(opt);
      if (uris === undefined || uris.length === 0) { return; }
      const uri: string = uris[0];
      let displayName: string = '本地视频';
      try {
        const m: RegExpMatchArray | null = decodeURIComponent(uri).match(/[^/\\]+(?=\.[^.]+$)/);
        if (m !== null) { displayName = m[0]; }
      } catch (_e) {}
      const extMatch: RegExpMatchArray | null = uri.toLowerCase().match(/\.[a-z0-9]{2,5}$/);
      const ext: string = extMatch === null ? '.mp4' : extMatch[0];
      const dir: string = ctx.filesDir + '/ijk_local';
      if (!fs.accessSync(dir)) { fs.mkdirSync(dir, true); }
      const dest: string = dir + '/local_' + Date.now() + ext;
      const srcFile: fileIo.File = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
      const destFile: fileIo.File = await fileIo.open(dest, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
      try {
        await fileIo.copyFile(srcFile.fd, destFile.fd);
      } finally {
        await fileIo.close(srcFile);
        await fileIo.close(destFile);
      }
      try {
        const names: string[] = fs.listFileSync(dir)
          .filter((n: string): boolean => n.startsWith('local_')).sort();
        while (names.length > 3) {
          const old: string = names.shift() as string;
          fs.unlinkSync(dir + '/' + old);
        }
      } catch (_e) {}
      this.url = dest;
      this.title = displayName;
      this.baseTitle = displayName;
      this.videoName = displayName;
      this.sourceKey = '';
      this.flag = '';
      this.vodId = '';
      this.episodes = [];
      this.episodeDS.setData(this.episodes);
      this.epIndex = 0;
      this.error = '';
      this.playing = true;
      this.prepareAndOpen(dest, new Map<string, string>(), false)
        .catch((e: Error): void => { this.showError(e.message); });
    } catch (_e) {
      promptAction.showToast({ message: '选择本地视频失败' });
    }
  }

  private searchCurrentMovie(): void {
    try {
      const params: Record<string, Object> = {};
      params['keyword'] = this.baseTitle;
      router.pushUrl({ url: 'pages/SearchPage', params: params as Object }).catch((): void => {
        promptAction.showToast({ message: '搜索页暂不可用' });
      });
    } catch (_e) {}
  }

  /** 顶部「播放内核切换」：保留当前直链/请求头/进度/倍速切到其他内核 */
  private onSwitchPlayEngine(engine: string): void {
    if (engine === ENGINE_IJK || this.url.length === 0 || !this.sourceReady) { return; }
    const headersRecord: Record<string, string> = {};
    this.headers.forEach((v: string, k: string): void => { headersRecord[k] = v; });
    const episodes: SwitchEpisode[] = this.episodes.map((e: IjkEpisode): SwitchEpisode => ({ name: e.name, url: e.url }));
    const posSec: number = this.currentPositionSec > 0 ? this.currentPositionSec : this.resumeSec;
    const displayName: string = this.videoName.length > 0 ? this.videoName : this.baseTitle;
    switchPlaybackEngine(this.getUIContext().getRouter(), getContext(this) as common.UIAbilityContext, engine, {
      url: this.url,
      resolved: true,
      title: displayName,
      headers: headersRecord,
      resumeMs: posSec > 0 ? Math.round(posSec * 1000) : 0,
      episodes: episodes,
      epIndex: this.epIndex,
      sourceKey: this.sourceKey,
      flag: this.flag,
      vodId: this.vodId,
      name: displayName,
      pic: this.pic,
      speed: this.speed,
      inAppRouter: true
    }).then((ok: boolean): void => {
      if (!ok) { promptAction.showToast({ message: '切换播放内核失败，已保留当前播放' }); }
    }).catch((): void => {
      promptAction.showToast({ message: '切换播放内核失败，已保留当前播放' });
    });
  }

  private fallbackToSystemPlayer(): void {
    if (this.disposed) { return; }
    const hasEp: boolean = this.episodes.length > 0 && this.epIndex >= 0 && this.epIndex < this.episodes.length;
    const epUrl: string = hasEp ? this.episodes[this.epIndex].url : '';
    const epName: string = hasEp ? this.episodes[this.epIndex].name : '';
    const canResolve: boolean = this.sourceKey.length > 0 && this.flag.length > 0 && epUrl.length > 0;
    const headersRecord: Record<string, string> = {};
    this.headers.forEach((v: string, k: string): void => { headersRecord[k] = v; });
    const posSec: number = this.currentPositionSec > 0 ? this.currentPositionSec : this.resumeSec;
    const resumeMs: number = posSec > 0 ? Math.round(posSec * 1000) : 0;
    const displayName: string = this.videoName.length > 0 ? this.videoName : this.baseTitle;
    const params: IjkSystemFallbackParams = {
      forceSystemEngine: true,
      vodId: this.vodId,
      sourceKey: canResolve ? this.sourceKey : '',
      name: displayName,
      flag: canResolve ? this.flag : '',
      epIndex: canResolve ? this.epIndex : 0,
      epName: canResolve ? epName : '',
      epUrl: canResolve ? epUrl : '',
      pic: this.pic,
      resumeMs: resumeMs,
      directUrl: canResolve ? '' : this.url,
      directTitle: canResolve ? '' : displayName,
      directHeaders: headersRecord,
      speed: this.speed
    };
    router.replaceUrl({ url: 'pages/PlayerPage', params: params as Object }).catch((): void => {
      promptAction.showToast({ message: '切回系统内核失败' });
    });
  }

  private closePage(): void {
    this.saveHistory(true);
    this.applyKeepScreenOn(false);
    this.releaseNative();
    try { router.back(); } catch (_e) {}
  }

  build() {
    Stack() {
      PageNav({ hideTitleBar: true, showBack: false }) {
        Stack({ alignContent: Alignment.Center }) {
          if (this.url.length > 0 && this.error.length === 0) {
            XComponent({
              id: SURFACE_ID,
              type: XComponentType.SURFACE,
              libraryname: 'ijkplayer_napi',
              controller: this.pipXcController
            })
              .onLoad((context: Object): void => { this.onSurfaceLoad(context); })
              .onDestroy((): void => { this.releaseNative(); this.contextObj = null; })
              .width(this.videoBoxW() > 0 ? this.videoBoxW() : '100%')
              .height(this.videoBoxH() > 0 ? this.videoBoxH() : '100%')
              .scale({ x: this.visualScaleX(), y: this.visualScaleY(), centerX: '50%', centerY: '50%' })
              .backgroundColor(Color.Black)

            if (this.danmakuEnabled && this.danmakuItems.length > 0) {
              DanmakuView({
                items: this.danmakuItems,
                mediaPosition: 0,
                usePlayerClock: true,
                playing: this.danmakuPlaying,
                visible: true,
                dmOpacity: this.danmakuOpacity,
                dmFontSize: this.danmakuFontSize,
                dmSpeed: this.danmakuSpeed,
                dmArea: this.danmakuArea,
                dmRandomColor: this.danmakuRandomColor,
                playbackSpeed: this.speed
              })
                .width('100%')
                .height('100%')
            }

            // 外挂字幕渲染层（按当前播放时间与字幕延迟匹配）
            if (this.subtitleCueText.length > 0 && !this.subtitleUserDisabled) {
              Column() {
                Text(this.subtitleCueText)
                  .fontSize(this.subStylePreset === 2 ? 24 : 18)
                  .fontColor(this.subStylePreset === 2 ? '#FFE066' : '#FFFFFF')
                  .textAlign(TextAlign.Center)
                  .maxLines(3)
                  .padding({ left: 14, right: 14, top: 6, bottom: 6 })
                  .borderRadius(8)
                  .backgroundColor(this.subStylePreset === 1 ? '#CC000000' : '#55000000')
              }
              .width('90%')
              .margin({ bottom: this.isLand ? 12 : 120 })
              .hitTestBehavior(HitTestMode.None)
              .zIndex(10)
            }
          } else if (this.url.length > 0) {
            PlayerErrorState({
              title: 'ijk 播放失败',
              message: this.error,
              primaryText: '重试',
              secondaryText: '用系统内核播放',
              tertiaryText: '搜索同名影片',
              onPrimary: (): void => {
                this.error = '';
                this.retryWithSoftDecode();
              },
              onSecondary: (): void => this.fallbackToSystemPlayer(),
              onTertiary: (): void => this.searchCurrentMovie()
            })
          } else {
            Column({ space: 12 }) {
              Text('ijk 播放器')
                .fontSize(18)
                .fontColor($r('app.color.media_text'))
              TextInput({ placeholder: '输入视频地址（http/https/rtmp/rtsp/file）', text: this.inputUrl })
                .width('88%')
                .height(44)
                .backgroundColor($r('app.color.media_border'))
                .fontColor($r('app.color.media_text'))
                .placeholderColor($r('app.color.media_text_secondary'))
                .onChange((value: string): void => { this.inputUrl = value; })
              Text('播放')
                .fontSize(16)
                .fontColor($r('app.color.media_text'))
                .padding({ left: 28, right: 28, top: 10, bottom: 10 })
                .borderRadius(8)
                .backgroundColor(Palette.accentFill())
                .onClick((): void => this.openInputUrl())
              Text('浏览本地文件')
                .fontSize(14)
                .fontColor($r('app.color.media_text'))
                .padding({ left: 20, right: 20, top: 10, bottom: 10 })
                .borderRadius(8)
                .backgroundColor($r('app.color.media_overlay'))
                .border({ width: 1, color: $r('app.color.media_text_tertiary') })
                .onClick((): void => { this.browseLocalVideo().catch((): void => {}); })
              Text('内核：ijk (FFmpeg) · 支持 RTMP / RTSP / FLV 等协议')
                .fontSize(12)
                .fontColor($r('app.color.media_text_secondary'))
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
          }

          if (!this.hasStarted && this.url.length > 0 && this.error.length === 0
            && (this.coverPixel !== null || this.pic.length > 0)) {
            if (this.coverPixel !== null) {
              Image(this.coverPixel)
                .width('100%').height('100%')
                .objectFit(ImageFit.Cover).opacity(0.45)
                .hitTestBehavior(HitTestMode.None)
            } else {
              Image(this.pic)
                .width('100%').height('100%')
                .objectFit(ImageFit.Cover).opacity(0.45)
                .syncLoad(true)
                .hitTestBehavior(HitTestMode.None)
            }
          }

          if ((this.showBufferOverlay || this.seekBuffering || (this.playing && !this.hasStarted))
            && this.url.length > 0 && this.error.length === 0) {
            Column({ space: 10 }) {
              LoadingProgress().width(44).height(44).color($r('app.color.media_text'))
              Text(this.parsingSource ? '正在解析播放地址…' : '缓存中…')
                .fontSize(14).fontColor($r('app.color.media_text')).fontWeight(FontWeight.Medium)
            }
            .padding({ left: 28, right: 28, top: 20, bottom: 20 })
            .borderRadius(16)
            .backgroundColor($r('app.color.media_gradient_start'))
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .hitTestBehavior(HitTestMode.None)
            .zIndex(5)
          }

          if (this.showControls && !this.screenLocked && !this.hasAnyPopup()
            && this.url.length > 0 && this.error.length === 0) {
            Column() {
              PlayerTopBar({
                title: this.topBarTitle(),
                subtitle: this.topBarSubtitle(),
                videoWidth: this.videoWidth,
                videoHeight: this.videoHeight,
                engineTag: 'ijk',
                wide: isWide(this.bp),
                showNetSpeed: this.showNetSpeed,
                netSpeed: this.netSpeed,
                sysTime: this.sysTime,
                danmakuOn: this.danmakuEnabled,
                orientationMode: this.orientationMode,
                isDark: this.isDark,
                leftInset: this.leftInset,
                rightInset: this.rightInset,
                topInset: this.topInset,
                onBack: (): void => { this.closePage(); },
                onToggleDanmaku: (): void => { this.toggleDanmaku(); },
                onSwitchEngine: (engine: string): void => { this.onSwitchPlayEngine(engine); },
                onToggleOrientation: (): void => { this.toggleOrientation(); },
                onCastAppear: (): void => {
                  this.castPickerOpen = true;
                  this.showControls = true;
                },
                onCastDisappear: (): void => { this.castPickerOpen = false; }
              })

              Blank()

              Column() {
                MpvProgressControl({
                  progress: this.progress,
                  durationSec: this.durationMs / 1000,
                  onSeek: (value: number, mode: SliderChangeMode): void => { this.handleSeek(value, mode); }
                })
                  .enabled(!this.hasAnyPopup())

                Row() {
                  Scroll() {
                    Row() {
                      Text('重播')
                        .fontSize(14).fontColor($r('app.color.media_text'))
                        .height(44).padding({ left: 12, right: 12 })
                        .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                        .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                        .border({ width: 1, color: $r('app.color.media_text_tertiary') })
                        .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                        .onClick((): void => this.toggleResume())

                      Text('选集')
                        .fontSize(14)
                        .fontColor(this.showEpisodes ? Palette.accent() : $r('app.color.media_text'))
                        .height(44).padding({ left: 12, right: 12 })
                        .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                        .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                        .border({ width: 1, color: this.showEpisodes ? Palette.accent() : $r('app.color.media_text_tertiary') })
                        .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                        .onClick((): void => { this.showEpisodes = !this.showEpisodes; })

                      Text('x' + this.speed.toFixed(1))
                        .fontSize(14).fontColor($r('app.color.media_text'))
                        .height(44).padding({ left: 12, right: 12 })
                        .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                        .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                        .border({ width: 1, color: $r('app.color.media_text_tertiary') })
                        .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                        .onClick((): void => { this.showSpeedMenu = true; })

                      Text('音效')
                        .fontSize(14).fontColor($r('app.color.media_text'))
                        .height(44).padding({ left: 12, right: 12 })
                        .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                        .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                        .border({ width: 1, color: $r('app.color.media_text_tertiary') })
                        .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                        .onClick((): void => this.openAudioEffectMenu())

                      Text('信息')
                        .fontSize(14).fontColor($r('app.color.media_text'))
                        .height(44).padding({ left: 12, right: 12 })
                        .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                        .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                        .border({ width: 1, color: $r('app.color.media_text_tertiary') })
                        .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                        .onClick((): void => this.openInfoPanel())

                      if (isWide(this.bp)) {
                        Text(this.scaleNames[this.scaleMode])
                          .fontSize(14).fontColor($r('app.color.media_text'))
                          .height(44).padding({ left: 12, right: 12 })
                          .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                          .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                          .border({ width: 1, color: $r('app.color.media_text_tertiary') })
                          .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                          .onClick((): void => this.cycleScale())

                        Text('音轨')
                          .fontSize(14)
                          .fontColor(this.showAudioMenu ? Palette.accent() : $r('app.color.media_text'))
                          .height(44).padding({ left: 12, right: 12 })
                          .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                          .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                          .border({ width: 1, color: this.showAudioMenu ? Palette.accent() : $r('app.color.media_text_tertiary') })
                          .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                          .onClick((): void => this.openAudioMenu())

                        Text('字幕')
                          .fontSize(14)
                          .fontColor(this.showSubtitleMenu || this.subtitlePath.length > 0
                            ? Palette.accent() : $r('app.color.media_text'))
                          .height(44).padding({ left: 12, right: 12 })
                          .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                          .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                          .border({ width: 1, color: this.showSubtitleMenu || this.subtitlePath.length > 0
                            ? Palette.accent() : $r('app.color.media_text_tertiary') })
                          .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                          .onClick((): void => this.openSubtitleMenu())

                        Text('片头/片尾')
                          .fontSize(14)
                          .fontColor(this.showSkipSettings || this.videoSkipEnabled
                            ? Palette.accent() : $r('app.color.media_text'))
                          .height(44).padding({ left: 12, right: 12 })
                          .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                          .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                          .border({ width: 1, color: this.showSkipSettings || this.videoSkipEnabled
                            ? Palette.accent() : $r('app.color.media_text_tertiary') })
                          .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                          .onClick((): void => { this.showSkipSettings = !this.showSkipSettings; })

                        Text(this.subDelaySec !== 0 ? '延迟·已调' : '延迟')
                          .fontSize(14)
                          .fontColor(this.subDelaySec !== 0 ? Palette.accent() : $r('app.color.media_text'))
                          .height(44).padding({ left: 12, right: 12 })
                          .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                          .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                          .border({ width: 1, color: this.subDelaySec !== 0
                            ? Palette.accent() : $r('app.color.media_text_tertiary') })
                          .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                          .onClick((): void => this.openDelayMenu())

                        Text('截图')
                          .fontSize(14).fontColor($r('app.color.media_text'))
                          .height(44).padding({ left: 12, right: 12 })
                          .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                          .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                          .border({ width: 1, color: $r('app.color.media_text_tertiary') })
                          .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                          .onClick((): void => this.takeScreenshot(false))

                        Text(this.abLoopB > 0 ? 'A-B·循环中' : (this.abLoopA > 0 ? 'A-B·待设B' : 'A-B'))
                          .fontSize(14)
                          .fontColor(this.abLoopA > 0 ? Palette.accent() : $r('app.color.media_text'))
                          .height(44).padding({ left: 12, right: 12 })
                          .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                          .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                          .border({ width: 1, color: this.abLoopA > 0
                            ? Palette.accent() : $r('app.color.media_text_tertiary') })
                          .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                          .onClick((): void => this.openAbLoopMenu())

                        Text((this.loopMode !== '不循环' || this.shuffleEnabled)
                          ? ('循环·' + (this.shuffleEnabled ? '随机' : this.loopMode)) : '循环')
                          .fontSize(14)
                          .fontColor((this.loopMode !== '不循环' || this.shuffleEnabled)
                            ? Palette.accent() : $r('app.color.media_text'))
                          .height(44).padding({ left: 12, right: 12 })
                          .responseRegion({ x: 0, y: -2, width: '100%', height: 48 })
                          .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                          .border({ width: 1, color: (this.loopMode !== '不循环' || this.shuffleEnabled)
                            ? Palette.accent() : $r('app.color.media_text_tertiary') })
                          .margin({ left: 8 }).stateStyles({ pressed: { opacity: 0.6 } })
                          .onClick((): void => this.openLoopMenu())
                      }
                    }
                  }
                  .scrollable(ScrollDirection.Horizontal)
                  .scrollBar(BarState.Off)
                  .align(Alignment.Center)
                  .layoutWeight(1)
                  if (isWide(this.bp)) {
                    Row()
                      .width(28).height(48)
                      .linearGradient({
                        angle: 90,
                        colors: [[$r('app.color.transparent'), 0], [$r('app.color.media_scrim'), 1]]
                      })
                      .hitTestBehavior(HitTestMode.None)
                  }
                }
                .width('100%')
                .justifyContent(FlexAlign.Center)
                .alignItems(VerticalAlign.Center)
                .margin({ bottom: this.isLand ? 0 : 6 })
              }
              .width('100%')
              .padding({ left: 16 + this.leftInset, right: 16 + this.rightInset, top: 16,
                bottom: this.isLand ? 4 + this.bottomInset : 18 + this.bottomInset })
              .linearGradient({
                direction: GradientDirection.Top,
                colors: [[$r('app.color.media_scrim'), 0.0], [$r('app.color.media_overlay'), 0.55], [$r('app.color.transparent'), 1.0]]
              })
            }
            .width('100%').height('100%')
            .justifyContent(FlexAlign.SpaceBetween)
          }

          if (this.showControls && !this.screenLocked && !this.hasAnyPopup()
            && this.url.length > 0 && this.error.length === 0) {
            Row({ space: 24 }) {
              Button() {
                SymbolGlyph($r('sys.symbol.backward_end_fill'))
                  .fontSize(24)
                  .fontColor([$r('app.color.media_text')])
                  .renderingStrategy(SymbolRenderingStrategy.SINGLE)
              }
              .width(52).height(52).padding(0).borderRadius(999)
              .backgroundColor($r('app.color.media_overlay'))
              .accessibilityDescription('上一集')
              .accessibilityRole(AccessibilityRoleType.BUTTON)
              .onClick((): void => { this.openEpisode(this.epIndex - 1).catch((): void => {}); })

              Button() {
                SymbolGlyph(this.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
                  .fontSize(30)
                  .fontColor([$r('app.color.media_text')])
                  .renderingStrategy(SymbolRenderingStrategy.SINGLE)
              }
              .width(64).height(64).padding(0).borderRadius(32)
              .backgroundColor($r('app.color.media_gradient_start'))
              .accessibilityDescription(this.playing ? '暂停' : '播放')
              .accessibilityRole(AccessibilityRoleType.BUTTON)
              .onClick((): void => this.togglePlay())

              Button() {
                SymbolGlyph($r('sys.symbol.forward_end_fill'))
                  .fontSize(24)
                  .fontColor([$r('app.color.media_text')])
                  .renderingStrategy(SymbolRenderingStrategy.SINGLE)
              }
              .width(52).height(52).padding(0).borderRadius(999)
              .backgroundColor($r('app.color.media_overlay'))
              .accessibilityDescription('下一集')
              .accessibilityRole(AccessibilityRoleType.BUTTON)
              .onClick((): void => { this.openEpisode(this.epIndex + 1).catch((): void => {}); })
            }
            .zIndex(20)
          }

          if ((!this.screenLocked && this.showControls) || (this.screenLocked && this.lockButtonVisible)) {
            Stack() {
              Button() {
                SymbolGlyph(this.screenLocked ? $r('sys.symbol.lock') : $r('sys.symbol.lock_open'))
                  .fontSize(20)
                  .fontColor([$r('app.color.media_text')])
                  .renderingStrategy(SymbolRenderingStrategy.SINGLE)
              }
              .width(48).height(48).padding(0).borderRadius(24)
              .responseRegion({ x: 0, y: 0, width: '100%', height: '100%' })
              .backgroundColor($r('app.color.media_overlay'))
              .accessibilityDescription(this.screenLocked ? '解锁屏幕' : '锁定屏幕')
              .accessibilityRole(AccessibilityRoleType.BUTTON)
              .onClick((): void => this.toggleScreenLock())
            }
            .width('100%').height('100%')
            .padding({ right: this.landscapeLayout() ? this.rightInset + 24 : 12 })
            .alignContent(Alignment.End)
            .hitTestBehavior(HitTestMode.Transparent)
            .zIndex(30)
          }

          BottomSheet({
            show: this.showEpisodes && !this.useSidePanel() && this.episodes.length > 0,
            sidePanel: this.useSidePanel(),
            panelWidth: this.rightDockWidth(),
            title: '选集',
            sheetHeight: 0,
            mediaStyle: true,
            onClose: (): void => { this.showEpisodes = false; }
          }) {
            Column() {
              Grid() {
                LazyForEach(this.episodeDS, (ep: IjkEpisode, index: number): void => {
                  GridItem() {
                    Text(ep.name)
                      .fontSize(12)
                      .fontColor(index === this.epIndex ? Palette.accent() : $r('app.color.media_text'))
                      .backgroundColor($r('app.color.media_overlay'))
                      .borderRadius(4)
                      .border({ width: 1, color: index === this.epIndex ? Palette.accent() : $r('app.color.media_overlay') })
                      .padding({ top: 6, bottom: 6, left: 4, right: 4 })
                      .width('100%')
                      .textAlign(TextAlign.Center)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .stateStyles({ pressed: { opacity: 0.6 } })
                      .onClick((): void => {
                        this.showEpisodes = false;
                        this.openEpisode(index).catch((): void => {});
                      })
                  }
                }, (ep: IjkEpisode, index: number): string => 'ep' + ep.name + index)
              }
              .columnsTemplate('1fr 1fr 1fr 1fr')
              .columnsGap(6)
              .rowsGap(6)
              .width('100%')
              .constraintSize({ maxHeight: 320 })
              .scrollBar(BarState.Off)
            }
            .width('100%')
          }

          BottomSheet({
            show: this.showSpeedMenu,
            sidePanel: this.useSidePanel(),
            panelWidth: this.rightDockWidth(),
            title: '播放速度',
            sheetHeight: 0,
            mediaStyle: true,
            onClose: (): void => { this.showSpeedMenu = false; }
          }) {
            Column({ space: 8 }) {
              ForEach(this.speedOptions, (sp: number): void => {
                Text('x' + sp.toFixed(1))
                  .fontSize(16)
                  .fontColor(Math.abs(sp - this.speed) < 0.01 ? Palette.accent() : $r('app.color.media_text'))
                  .width('100%').height(44)
                  .textAlign(TextAlign.Center).borderRadius(16)
                  .backgroundColor($r('app.color.media_overlay'))
                  .border({ width: 1, color: Math.abs(sp - this.speed) < 0.01 ? Palette.accent() : $r('app.color.media_border') })
                  .maxLines(1).stateStyles({ pressed: { opacity: 0.6 } })
                  .onClick((): void => this.setSpeed(sp))
              }, (sp: number): string => 'ijk-speed' + sp)
            }
            .width('100%')
          }

          BottomSheet({
            show: this.showAudioMenu,
            sidePanel: this.useSidePanel(),
            panelWidth: this.rightDockWidth(),
            title: '音轨',
            sheetHeight: 0,
            mediaStyle: true,
            onClose: (): void => { this.showAudioMenu = false; }
          }) {
            Column({ space: 8 }) {
              if (this.audioTracks.length > 0) {
                ForEach(this.audioTracks, (item: PlayerTrackOption): void => {
                  Text(item.label + (item.lang.length > 0 ? ' · ' + item.lang : ''))
                    .fontSize(16)
                    .fontColor(item.selected ? Palette.accent() : $r('app.color.media_text'))
                    .width('100%').height(44)
                    .textAlign(TextAlign.Center).borderRadius(16)
                    .backgroundColor($r('app.color.media_overlay'))
                    .border({ width: 1, color: item.selected ? Palette.accent() : $r('app.color.media_border') })
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .stateStyles({ pressed: { opacity: 0.6 } })
                    .onClick((): void => this.selectIjkAudioTrack(item))
                }, (item: PlayerTrackOption): string => 'ijkaudio-' + item.id + '-' + (item.selected ? '1' : '0'))
              } else {
                Text('当前片源未检测到多条音轨').fontSize(12).fontColor($r('app.color.media_text_secondary'))
              }
            }
            .width('100%')
          }

          BottomSheet({
            show: this.showSubtitleMenu,
            sidePanel: this.useSidePanel(),
            panelWidth: this.rightDockWidth(),
            title: '字幕',
            sheetHeight: 0,
            mediaStyle: true,
            onClose: (): void => { this.showSubtitleMenu = false; }
          }) {
            Column({ space: 8 }) {
              Text(this.subtitleUserDisabled ? '字幕：已关闭' : '字幕：开启')
                .fontSize(16)
                .fontColor(this.subtitleUserDisabled ? $r('app.color.media_text') : Palette.accent())
                .width('100%').height(44)
                .textAlign(TextAlign.Center).borderRadius(16)
                .backgroundColor($r('app.color.media_overlay'))
                .border({ width: 1, color: this.subtitleUserDisabled ? $r('app.color.media_border') : Palette.accent() })
                .maxLines(1).stateStyles({ pressed: { opacity: 0.6 } })
                .onClick((): void => this.setSubtitleEnabled(this.subtitleUserDisabled))

              if (this.embeddedSubtitleTracks.length > 0) {
                ForEach(this.embeddedSubtitleTracks, (item: PlayerTrackOption): void => {
                  Text(item.label + (item.lang.length > 0 ? ' · ' + item.lang : ''))
                    .fontSize(16)
                    .fontColor(item.selected ? Palette.accent() : $r('app.color.media_text'))
                    .width('100%').height(44)
                    .textAlign(TextAlign.Center).borderRadius(16)
                    .backgroundColor($r('app.color.media_overlay'))
                    .border({ width: 1, color: item.selected ? Palette.accent() : $r('app.color.media_border') })
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .stateStyles({ pressed: { opacity: 0.6 } })
                    .onClick((): void => this.selectIjkSubtitleTrack(item))
                }, (item: PlayerTrackOption): string => 'ijksub-' + item.id + '-' + (item.selected ? '1' : '0'))
              } else {
                Text('未检测到影片内嵌字幕').fontSize(12).fontColor($r('app.color.media_text_secondary'))
              }

              Text('在线自动匹配')
                .fontSize(16).fontColor($r('app.color.media_text'))
                .width('100%').height(44)
                .textAlign(TextAlign.Center).borderRadius(16)
                .backgroundColor($r('app.color.media_overlay'))
                .border({ width: 1, color: $r('app.color.media_border') })
                .maxLines(1).stateStyles({ pressed: { opacity: 0.6 } })
                .onClick((): void => { this.searchOnlineSubtitle().catch((): void => {}); })
              Text('本地文件')
                .fontSize(16).fontColor($r('app.color.media_text'))
                .width('100%').height(44)
                .textAlign(TextAlign.Center).borderRadius(16)
                .backgroundColor($r('app.color.media_overlay'))
                .border({ width: 1, color: $r('app.color.media_border') })
                .maxLines(1).stateStyles({ pressed: { opacity: 0.6 } })
                .onClick((): void => { this.pickLocalSubtitle().catch((): void => {}); })
              if (this.subtitleBusy) { LoadingProgress().width(28).height(28) }
              if (this.subtitleCandidates.length > 0) {
                ForEach(this.subtitleCandidates, (item: SubtitleCandidate): void => {
                  Text(item.label)
                    .fontSize(14).fontColor($r('app.color.media_text'))
                    .width('100%').height(44)
                    .textAlign(TextAlign.Center).borderRadius(16)
                    .backgroundColor($r('app.color.media_overlay'))
                    .border({ width: 1, color: $r('app.color.media_border') })
                    .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    .stateStyles({ pressed: { opacity: 0.6 } })
                    .onClick((): void => { this.downloadSubtitle(item).catch((): void => {}); })
                }, (item: SubtitleCandidate): string => 'ijksub' + item.id)
              }
              Text('在线源：TheSubtitleDB（无需登录）')
                .fontSize(12).fontColor($r('app.color.media_text_secondary'))
            }
            .width('100%')
          }

          BottomSheet({
            show: this.showSkipSettings,
            sidePanel: this.useSidePanel(),
            panelWidth: this.skipDockWidth(),
            title: '片头/片尾',
            sheetHeight: 0,
            mediaStyle: true,
            onClose: (): void => { this.showSkipSettings = false; }
          }) {
            Column() {
              Text(this.videoSkipEnabled ? '跳过：已开启（点击关闭）' : '跳过：已关闭（点击开启）')
                .fontSize(14)
                .fontColor(this.videoSkipEnabled ? Palette.accent() : $r('app.color.media_text_secondary'))
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .borderRadius(16).backgroundColor($r('app.color.media_overlay'))
                .onClick((): void => this.toggleVideoSkip())

              Text('片头时间（分 / 秒）').fontSize(14).fontColor($r('app.color.media_text_secondary')).margin({ top: 12, bottom: 6 })
              Text('预设').fontSize(12).fontColor($r('app.color.media_text_secondary')).margin({ bottom: 4 })
              Row({ space: 6 }) {
                ForEach([0, 10, 30, 60, 90, 120], (sec: number): void => {
                  Text(sec === 0 ? '关闭' : sec + '秒')
                    .fontSize(12)
                    .fontColor(sec === this.videoSkipIntroSec ? Palette.accent() : $r('app.color.media_text'))
                    .padding({ left: 8, right: 8, top: 5, bottom: 5 })
                    .borderRadius(16).backgroundColor($r('app.color.media_overlay'))
                    .border({ width: 1, color: sec === this.videoSkipIntroSec ? Palette.accent() : $r('app.color.media_text_tertiary') })
                    .onClick((): void => this.setVideoIntroSec(sec))
                }, (sec: number): string => 'ijk-intro' + sec)
              }
              .width('100%')
              .justifyContent(this.landscapeLayout() ? FlexAlign.Center : FlexAlign.Start)
              Row({ space: 6 }) {
                Text('−').fontSize(16).fontColor($r('app.color.media_text')).width(26).height(28)
                  .responseRegion({ x: 0, y: -8, width: '100%', height: 48 })
                  .textAlign(TextAlign.Center).borderRadius(8).backgroundColor($r('app.color.media_overlay'))
                  .onClick((): void => this.adjustIntroMin(-1))
                TextInput({ text: String(this.videoSkipIntroMin) })
                  .fontSize(12).fontColor($r('app.color.media_text'))
                  .placeholderColor($r('app.color.media_text_tertiary')).caretColor($r('app.color.media_text'))
                  .backgroundColor($r('app.color.media_overlay')).borderRadius(8)
                  .width(46).height(34).textAlign(TextAlign.Center)
                  .onChange((v: string): void => {
                    const n: number = Number.parseInt(v, 10);
                    if (!isFinite(n)) { return; }
                    this.videoSkipIntroMin = Math.max(0, Math.min(99, n));
                    this.commitIntroTime();
                  })
                Text('+').fontSize(16).fontColor($r('app.color.media_text')).width(26).height(28)
                  .responseRegion({ x: 0, y: -8, width: '100%', height: 48 })
                  .textAlign(TextAlign.Center).borderRadius(8).backgroundColor($r('app.color.media_overlay'))
                  .onClick((): void => this.adjustIntroMin(1))
                Text('分').fontSize(12).fontColor($r('app.color.media_text_secondary'))
                Text('−').fontSize(16).fontColor($r('app.color.media_text')).width(26).height(28)
                  .responseRegion({ x: 0, y: -8, width: '100%', height: 48 })
                  .textAlign(TextAlign.Center).borderRadius(8).backgroundColor($r('app.color.media_overlay'))
                  .onClick((): void => this.adjustIntroSec(-1))
                TextInput({ text: String(this.videoSkipIntroSecPart) })
                  .fontSize(12).fontColor($r('app.color.media_text'))
                  .placeholderColor($r('app.color.media_text_tertiary')).caretColor($r('app.color.media_text'))
                  .backgroundColor($r('app.color.media_overlay')).borderRadius(8)
                  .width(46).height(34).textAlign(TextAlign.Center)
                  .onChange((v: string): void => {
                    const n: number = Number.parseInt(v, 10);
                    if (!isFinite(n)) { return; }
                    this.videoSkipIntroSecPart = Math.max(0, Math.min(59, n));
                    this.commitIntroTime();
                  })
                Text('+').fontSize(16).fontColor($r('app.color.media_text')).width(26).height(28)
                  .responseRegion({ x: 0, y: -8, width: '100%', height: 48 })
                  .textAlign(TextAlign.Center).borderRadius(8).backgroundColor($r('app.color.media_overlay'))
                  .onClick((): void => this.adjustIntroSec(1))
                Text('秒').fontSize(12).fontColor($r('app.color.media_text_secondary'))
              }
              .width('100%')
              .justifyContent(this.landscapeLayout() ? FlexAlign.Center : FlexAlign.Start)
              .margin({ top: 8 })

              Text('片尾时间（分 / 秒）').fontSize(14).fontColor($r('app.color.media_text_secondary')).margin({ top: 12, bottom: 6 })
              Text('预设').fontSize(12).fontColor($r('app.color.media_text_secondary')).margin({ bottom: 4 })
              Row({ space: 6 }) {
                ForEach([0, 10, 30, 60, 90, 120], (sec: number): void => {
                  Text(sec === 0 ? '关闭' : sec + '秒')
                    .fontSize(12)
                    .fontColor(sec === this.videoSkipOutroSec ? Palette.accent() : $r('app.color.media_text'))
                    .padding({ left: 8, right: 8, top: 5, bottom: 5 })
                    .borderRadius(16).backgroundColor($r('app.color.media_overlay'))
                    .border({ width: 1, color: sec === this.videoSkipOutroSec ? Palette.accent() : $r('app.color.media_text_tertiary') })
                    .onClick((): void => this.setVideoOutroSec(sec))
                }, (sec: number): string => 'ijk-outro' + sec)
              }
              .width('100%')
              .justifyContent(this.landscapeLayout() ? FlexAlign.Center : FlexAlign.Start)
              Row({ space: 6 }) {
                Text('−').fontSize(16).fontColor($r('app.color.media_text')).width(26).height(28)
                  .responseRegion({ x: 0, y: -8, width: '100%', height: 48 })
                  .textAlign(TextAlign.Center).borderRadius(8).backgroundColor($r('app.color.media_overlay'))
                  .onClick((): void => this.adjustOutroMin(-1))
                TextInput({ text: String(this.videoSkipOutroMin) })
                  .fontSize(12).fontColor($r('app.color.media_text'))
                  .placeholderColor($r('app.color.media_text_tertiary')).caretColor($r('app.color.media_text'))
                  .backgroundColor($r('app.color.media_overlay')).borderRadius(8)
                  .width(46).height(34).textAlign(TextAlign.Center)
                  .onChange((v: string): void => {
                    const n: number = Number.parseInt(v, 10);
                    if (!isFinite(n)) { return; }
                    this.videoSkipOutroMin = Math.max(0, Math.min(99, n));
                    this.commitOutroTime();
                  })
                Text('+').fontSize(16).fontColor($r('app.color.media_text')).width(26).height(28)
                  .responseRegion({ x: 0, y: -8, width: '100%', height: 48 })
                  .textAlign(TextAlign.Center).borderRadius(8).backgroundColor($r('app.color.media_overlay'))
                  .onClick((): void => this.adjustOutroMin(1))
                Text('分').fontSize(12).fontColor($r('app.color.media_text_secondary'))
                Text('−').fontSize(16).fontColor($r('app.color.media_text')).width(26).height(28)
                  .responseRegion({ x: 0, y: -8, width: '100%', height: 48 })
                  .textAlign(TextAlign.Center).borderRadius(8).backgroundColor($r('app.color.media_overlay'))
                  .onClick((): void => this.adjustOutroSec(-1))
                TextInput({ text: String(this.videoSkipOutroSecPart) })
                  .fontSize(12).fontColor($r('app.color.media_text'))
                  .placeholderColor($r('app.color.media_text_tertiary')).caretColor($r('app.color.media_text'))
                  .backgroundColor($r('app.color.media_overlay')).borderRadius(8)
                  .width(46).height(34).textAlign(TextAlign.Center)
                  .onChange((v: string): void => {
                    const n: number = Number.parseInt(v, 10);
                    if (!isFinite(n)) { return; }
                    this.videoSkipOutroSecPart = Math.max(0, Math.min(59, n));
                    this.commitOutroTime();
                  })
                Text('+').fontSize(16).fontColor($r('app.color.media_text')).width(26).height(28)
                  .responseRegion({ x: 0, y: -8, width: '100%', height: 48 })
                  .textAlign(TextAlign.Center).borderRadius(8).backgroundColor($r('app.color.media_overlay'))
                  .onClick((): void => this.adjustOutroSec(1))
                Text('秒').fontSize(12).fontColor($r('app.color.media_text_secondary'))
              }
              .width('100%')
              .justifyContent(this.landscapeLayout() ? FlexAlign.Center : FlexAlign.Start)
              .margin({ top: 8 })

              Text('本剧所有集共用此设置，已落盘')
                .fontSize(12).fontColor($r('app.color.media_text_secondary')).margin({ top: 14 })
            }
            .width('100%')
          }

          BottomSheet({
            show: this.showAudioEffectMenu,
            sidePanel: this.useSidePanel(),
            panelWidth: this.rightDockWidth(),
            title: 'ijk 声道与响度',
            sheetHeight: 0,
            mediaStyle: true,
            onClose: (): void => { this.showAudioEffectMenu = false; }
          }) {
            Column({ space: 8 }) {
              Scroll() {
                Row({ space: 6 }) {
                  ForEach(IJK_SOUND_PRESETS, (preset: string): void => {
                    Text(preset)
                      .fontSize(13)
                      .fontColor(preset === this.audioEffectPreset ? Palette.accent() : $r('app.color.media_text'))
                      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                      .borderRadius(999).backgroundColor($r('app.color.media_overlay'))
                      .border({ width: 1, color: preset === this.audioEffectPreset ? Palette.accent() : $r('app.color.media_border') })
                      .onClick((): void => this.selectAudioEffectPreset(preset))
                  }, (preset: string): string => 'ijk-sound-' + preset)
                }
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .width('100%')
              .margin({ top: 4, bottom: 8 })

              Row() {
                Text('声道平衡').fontSize(14).fontColor($r('app.color.media_text'))
                Text(this.channelBalance === 0 ? '居中'
                  : (this.channelBalance < 0 ? '左 ' + Math.round(-this.channelBalance * 100) + '%'
                    : '右 ' + Math.round(this.channelBalance * 100) + '%'))
                  .fontSize(14).fontColor(Palette.accent())
              }
              .width('100%').justifyContent(FlexAlign.SpaceBetween)
              Slider({ value: this.channelBalance, min: -1, max: 1, step: 0.1, style: SliderStyle.OutSet })
                .width('100%').selectedColor(Palette.accentFill()).trackColor($r('app.color.media_border'))
                .onChange((value: number, mode: SliderChangeMode): void => {
                  if (mode === SliderChangeMode.Moving || mode === SliderChangeMode.End) { this.setChannelBalance(value); }
                })

              Row() {
                Text('音量增益').fontSize(14).fontColor($r('app.color.media_text'))
                Text((this.volumeGain * 100).toFixed(0) + '%').fontSize(14).fontColor(Palette.accent())
              }
              .width('100%').justifyContent(FlexAlign.SpaceBetween)
              Slider({ value: this.volumeGain, min: 0.2, max: 2.0, step: 0.1, style: SliderStyle.OutSet })
                .width('100%').selectedColor(Palette.accentFill()).trackColor($r('app.color.media_border'))
                .onChange((value: number, mode: SliderChangeMode): void => {
                  if (mode === SliderChangeMode.Moving || mode === SliderChangeMode.End) { this.setVolumeGain(value); }
                })

              Text('ijk 内核以左右声道平衡与增益替代 mpv EQ 滤镜；系统音效仅对系统内核生效')
                .fontSize(12).fontColor($r('app.color.media_text_secondary')).margin({ top: 8 })
            }
            .width('100%')
          }

          BottomSheet({
            show: this.showDelayMenu,
            sidePanel: this.useSidePanel(),
            panelWidth: this.rightDockWidth(),
            title: '字幕延迟',
            sheetHeight: 0,
            mediaStyle: true,
            onClose: (): void => { this.showDelayMenu = false; }
          }) {
            Column({ space: 10 }) {
              Row() {
                Text('音频延迟').fontSize(14).fontColor($r('app.color.media_text_secondary'))
                Text('ijk 内核不支持').fontSize(13).fontColor($r('app.color.media_text_muted'))
              }
              .width('100%').justifyContent(FlexAlign.SpaceBetween)

              Row() {
                Text('字幕延迟').fontSize(14).fontColor($r('app.color.media_text'))
                Text((this.subDelaySec >= 0 ? '+' : '') + this.subDelaySec.toFixed(1) + 's')
                  .fontSize(14).fontColor(Palette.accent())
              }
              .width('100%').justifyContent(FlexAlign.SpaceBetween)
              Slider({ value: this.subDelaySec, min: -5, max: 5, step: 0.1, style: SliderStyle.OutSet })
                .width('100%').selectedColor(Palette.accentFill()).trackColor($r('app.color.media_border'))
                .onChange((value: number, mode: SliderChangeMode): void => {
                  if (mode === SliderChangeMode.Moving || mode === SliderChangeMode.End) { this.setSubDelay(value); }
                })
              Row({ space: 8 }) {
                Text('−0.1s').fontSize(12).fontColor($r('app.color.media_text'))
                  .padding({ left: 10, right: 10, top: 4, bottom: 4 }).borderRadius(999)
                  .backgroundColor($r('app.color.media_overlay'))
                  .onClick((): void => this.setSubDelay(this.subDelaySec - 0.1))
                Text('+0.1s').fontSize(12).fontColor($r('app.color.media_text'))
                  .padding({ left: 10, right: 10, top: 4, bottom: 4 }).borderRadius(999)
                  .backgroundColor($r('app.color.media_overlay'))
                  .onClick((): void => this.setSubDelay(this.subDelaySec + 0.1))
              }
              .width('100%')

              Row() {
                Text('字幕样式').fontSize(14).fontColor($r('app.color.media_text'))
                Text(this.subStyleLabel()).fontSize(14).fontColor(Palette.accent())
              }
              .width('100%').justifyContent(FlexAlign.SpaceBetween)
              .padding({ left: 12, right: 12, top: 10, bottom: 10 })
              .borderRadius(12)
              .backgroundColor($r('app.color.media_overlay'))
              .onClick((): void => this.cycleSubStyle())

              Text('重置为 0')
                .fontSize(14).fontColor($r('app.color.media_text'))
                .width('100%').height(44)
                .textAlign(TextAlign.Center).borderRadius(16)
                .backgroundColor($r('app.color.media_overlay'))
                .border({ width: 1, color: $r('app.color.media_border') })
                .onClick((): void => this.resetDelays())
            }
            .width('100%')
          }

          BottomSheet({
            show: this.showInfoPanel,
            sidePanel: this.useSidePanel(),
            panelWidth: this.rightDockWidth(),
            title: '播放信息',
            sheetHeight: 0,
            mediaStyle: true,
            onClose: (): void => { this.showInfoPanel = false; this.stopInfoAutoRefresh(); }
          }) {
            Column({ space: 10 }) {
              Text(this.playbackInfoText)
                .fontSize(13).fontColor($r('app.color.media_text'))
                .lineHeight(22).width('100%')
              Text('刷新')
                .fontSize(14).fontColor(Palette.accent())
                .width('100%').height(44)
                .textAlign(TextAlign.Center).borderRadius(16)
                .backgroundColor($r('app.color.media_overlay'))
                .onClick((): void => this.refreshPlaybackInfo())
              Row({ space: 8 }) {
                Text('画面截图')
                  .fontSize(14).fontColor($r('app.color.media_text'))
                  .height(44).layoutWeight(1)
                  .textAlign(TextAlign.Center).borderRadius(16)
                  .backgroundColor($r('app.color.media_overlay'))
                  .border({ width: 1, color: $r('app.color.media_border') })
                  .stateStyles({ pressed: { opacity: 0.6 } })
                  .onClick((): void => this.takeScreenshot(false))
                Text('含字幕截图')
                  .fontSize(14).fontColor($r('app.color.media_text'))
                  .height(44).layoutWeight(1)
                  .textAlign(TextAlign.Center).borderRadius(16)
                  .backgroundColor($r('app.color.media_overlay'))
                  .border({ width: 1, color: $r('app.color.media_border') })
                  .stateStyles({ pressed: { opacity: 0.6 } })
                  .onClick((): void => this.takeScreenshot(true))
              }
              .width('100%')
              if (this.screenshotPaths.length > 0) {
                Text('最近截图（' + this.screenshotPaths.length + '）· 点击查看')
                  .fontSize(14).fontColor(Palette.accent())
                  .width('100%').height(44)
                  .textAlign(TextAlign.Center).borderRadius(16)
                  .backgroundColor($r('app.color.media_overlay'))
                  .stateStyles({ pressed: { opacity: 0.6 } })
                  .onClick((): void => this.openScreenshotPreview(this.screenshotPaths.length - 1))
              }
            }
            .width('100%')
          }

          BottomSheet({
            show: this.showAbLoopMenu,
            sidePanel: this.useSidePanel(),
            panelWidth: this.rightDockWidth(),
            title: 'A-B 循环',
            sheetHeight: 0,
            mediaStyle: true,
            onClose: (): void => { this.showAbLoopMenu = false; }
          }) {
            Column({ space: 10 }) {
              Text(`当前 ${this.formatTime(this.currentPositionSec)} · A ${this.abLoopA > 0 ? this.formatTime(this.abLoopA) : '未设'} · B ${this.abLoopB > 0 ? this.formatTime(this.abLoopB) : '未设'}`)
                .fontSize(13).fontColor($r('app.color.media_text_secondary')).width('100%')
              Row({ space: 8 }) {
                Text('设为 A 点')
                  .fontSize(15).fontColor($r('app.color.media_text'))
                  .height(44).layoutWeight(1)
                  .textAlign(TextAlign.Center).borderRadius(16)
                  .backgroundColor($r('app.color.media_overlay'))
                  .border({ width: 1, color: $r('app.color.media_border') })
                  .stateStyles({ pressed: { opacity: 0.6 } })
                  .onClick((): void => this.setAbLoopPoint('A'))
                Text('设为 B 点')
                  .fontSize(15).fontColor($r('app.color.media_text'))
                  .height(44).layoutWeight(1)
                  .textAlign(TextAlign.Center).borderRadius(16)
                  .backgroundColor($r('app.color.media_overlay'))
                  .border({ width: 1, color: $r('app.color.media_border') })
                  .stateStyles({ pressed: { opacity: 0.6 } })
                  .onClick((): void => this.setAbLoopPoint('B'))
              }
              .width('100%')
              Text('清除 A-B 循环')
                .fontSize(14).fontColor($r('app.color.media_text'))
                .width('100%').height(44)
                .textAlign(TextAlign.Center).borderRadius(16)
                .backgroundColor($r('app.color.media_overlay'))
                .border({ width: 1, color: $r('app.color.media_border') })
                .stateStyles({ pressed: { opacity: 0.6 } })
                .onClick((): void => this.clearAbLoop())
              Text('循环次数（0 = 无限）')
                .fontSize(13).fontColor($r('app.color.media_text_secondary')).width('100%')
              Row({ space: 8 }) {
                ForEach([0, 1, 3, 5], (cnt: number): void => {
                  Text(cnt === 0 ? '无限' : String(cnt) + ' 次')
                    .fontSize(14)
                    .fontColor(cnt === this.abLoopCount ? Palette.accent() : $r('app.color.media_text'))
                    .height(40).layoutWeight(1)
                    .textAlign(TextAlign.Center).borderRadius(14)
                    .backgroundColor($r('app.color.media_overlay'))
                    .border({ width: 1, color: cnt === this.abLoopCount ? Palette.accent() : $r('app.color.media_border') })
                    .stateStyles({ pressed: { opacity: 0.6 } })
                    .onClick((): void => this.setAbLoopCount(cnt))
                }, (cnt: number): string => 'abcount' + cnt)
              }
              .width('100%')
              Text('切换剧集后自动清除 A-B 点位')
                .fontSize(12).fontColor($r('app.color.media_text_muted')).width('100%')
            }
            .width('100%')
          }

          BottomSheet({
            show: this.showLoopMenu,
            sidePanel: this.useSidePanel(),
            panelWidth: this.rightDockWidth(),
            title: '循环与随机',
            sheetHeight: 0,
            mediaStyle: true,
            onClose: (): void => { this.showLoopMenu = false; }
          }) {
            Column({ space: 8 }) {
              ForEach(['不循环', '单集循环', '列表循环'], (mode: string): void => {
                Text(mode)
                  .fontSize(16)
                  .fontColor(mode === this.loopMode ? Palette.accent() : $r('app.color.media_text'))
                  .width('100%').height(44)
                  .textAlign(TextAlign.Center).borderRadius(16)
                  .backgroundColor($r('app.color.media_overlay'))
                  .border({ width: 1, color: mode === this.loopMode ? Palette.accent() : $r('app.color.media_border') })
                  .stateStyles({ pressed: { opacity: 0.6 } })
                  .onClick((): void => this.setLoopMode(mode))
              }, (mode: string): string => 'loop-' + mode)
              Row({ space: 8 }) {
                Text('随机播放：关')
                  .fontSize(15)
                  .fontColor(!this.shuffleEnabled ? Palette.accent() : $r('app.color.media_text'))
                  .height(44).layoutWeight(1)
                  .textAlign(TextAlign.Center).borderRadius(16)
                  .backgroundColor($r('app.color.media_overlay'))
                  .border({ width: 1, color: !this.shuffleEnabled ? Palette.accent() : $r('app.color.media_border') })
                  .stateStyles({ pressed: { opacity: 0.6 } })
                  .onClick((): void => this.setShuffleEnabled(false))
                Text('随机播放：开')
                  .fontSize(15)
                  .fontColor(this.shuffleEnabled ? Palette.accent() : $r('app.color.media_text'))
                  .height(44).layoutWeight(1)
                  .textAlign(TextAlign.Center).borderRadius(16)
                  .backgroundColor($r('app.color.media_overlay'))
                  .border({ width: 1, color: this.shuffleEnabled ? Palette.accent() : $r('app.color.media_border') })
                  .stateStyles({ pressed: { opacity: 0.6 } })
                  .onClick((): void => this.setShuffleEnabled(true))
              }
              .width('100%')
              Text('随机播放在本集结束后生效，不影响手动选集')
                .fontSize(12).fontColor($r('app.color.media_text_muted')).width('100%')
            }
            .width('100%')
          }

          if (this.useSidePanel() && this.showEpisodes && this.episodes.length > 0) {
            Row() {
              Row().layoutWeight(1).height('100%').onClick((): void => { this.showEpisodes = false; })
              EpisodeSidePanel({
                title: this.title,
                subtitle: this.episodesSubtitle(),
                names: this.episodeNames(),
                selectedIndex: this.epIndex,
                onSelect: (index: number): void => {
                  this.showEpisodes = false;
                  this.openEpisode(index).catch((): void => {});
                },
                onClose: (): void => { this.showEpisodes = false; }
              })
            }
            .width('100%').height('100%')
            .justifyContent(FlexAlign.End)
            .hitTestBehavior(this.showEpisodes ? HitTestMode.Default : HitTestMode.None)
            .transition(TransitionEffect.translate({ x: 480 }).animation({ duration: 220, curve: Curve.EaseInOut }))
            .zIndex(60)
          }

          if (this.showGestureHud) {
            Column() {
              Text(this.gestureHudText)
                .fontSize(16).fontColor($r('app.color.media_text'))
            }
            .padding({ left: 22, right: 22, top: 12, bottom: 12 })
            .backgroundColor($r('app.color.media_overlay_strong'))
            .borderRadius(16)
            .zIndex(90)
          }

          if (this.screenshotPreviewPixel !== null) {
            Column() {
              Image(this.screenshotPreviewPixel as image.PixelMap)
                .objectFit(ImageFit.Contain)
                .width('100%')
                .layoutWeight(1)
                .onClick((): void => this.closeScreenshotPreview())
              Row({ space: 12 }) {
                if (this.screenshotPreviewIndex > 0) {
                  Text('上一张')
                    .fontSize(14).fontColor($r('app.color.media_text'))
                    .height(40).padding({ left: 16, right: 16 })
                    .borderRadius(20).backgroundColor($r('app.color.media_overlay'))
                    .onClick((): void => this.openScreenshotPreview(this.screenshotPreviewIndex - 1))
                }
                Text((this.screenshotPreviewIndex + 1) + ' / ' + this.screenshotPaths.length)
                  .fontSize(13).fontColor($r('app.color.media_text_secondary'))
                if (this.screenshotPreviewIndex < this.screenshotPaths.length - 1) {
                  Text('下一张')
                    .fontSize(14).fontColor($r('app.color.media_text'))
                    .height(40).padding({ left: 16, right: 16 })
                    .borderRadius(20).backgroundColor($r('app.color.media_overlay'))
                    .onClick((): void => this.openScreenshotPreview(this.screenshotPreviewIndex + 1))
                }
                Text('关闭')
                  .fontSize(14).fontColor($r('app.color.media_text'))
                  .height(40).padding({ left: 16, right: 16 })
                  .borderRadius(20).backgroundColor($r('app.color.media_overlay'))
                  .onClick((): void => this.closeScreenshotPreview())
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
              .padding({ left: 16, right: 16, bottom: 24 + this.bottomInset })
            }
            .width('100%').height('100%')
            .backgroundColor($r('app.color.media_background'))
            .zIndex(1200)
          }
        }
        .clip(true)
        .width('100%').height('100%')
        .backgroundColor($r('app.color.media_background'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
        .onAreaChange((_o: Area, n: Area): void => {
          const w: number = n.width as number;
          const h: number = n.height as number;
          if (w > 0 && h > 0) {
            this.containerW = w;
            this.containerH = h;
            this.isLand = w > h;
          }
        })
        .onClick((): void => {
          if (this.longPressActive || Date.now() - this.lastLongPressEndTime < 300) { return; }
          if (this.panAxis !== '' || Date.now() - this.lastPanEndTime < 300) { return; }
          if (this.castPickerOpen) { return; }
          if (this.showSpeedMenu || this.showSubtitleMenu || this.showAudioMenu
            || this.showAudioEffectMenu || this.showDelayMenu || this.showInfoPanel
            || this.showAbLoopMenu || this.showLoopMenu || this.showSkipSettings) {
            this.closeAllToolSheets();
            return;
          }
          if (this.screenLocked) { this.showLockButtonAutoHide(); return; }
          this.showControls = !this.showControls;
          if (this.showControls) { this.scheduleHideControls(); }
        })
        .gesture(
          GestureGroup(GestureMode.Parallel,
            LongPressGesture({ repeat: false, duration: 400 })
              .onAction((_e: GestureEvent): void => { this.onLongPressStart(); })
              .onActionEnd((_e: GestureEvent): void => { this.onLongPressEnd(); })
              .onActionCancel((): void => { this.onLongPressEnd(); }),
            PanGesture({ direction: PanDirection.Vertical, distance: 8 })
              .onActionStart((e: GestureEvent): void => {
                this.onIjkPanStart(e.fingerList[0]?.localX ?? 0, e.fingerList[0]?.localY ?? -1);
              })
              .onActionUpdate((e: GestureEvent): void => { this.onIjkPanUpdate(e.offsetY); })
              .onActionEnd((): void => { this.onIjkPanEnd(); })
              .onActionCancel((): void => { this.onIjkPanEnd(); }),
            PanGesture({ direction: PanDirection.Horizontal, distance: 12 })
              .onActionStart((): void => { this.onIjkHorizPanStart(); })
              .onActionUpdate((e: GestureEvent): void => { this.onIjkHorizPanUpdate(e.offsetX); })
              .onActionEnd((): void => { this.onIjkHorizPanEnd(); })
              .onActionCancel((): void => { this.onIjkHorizPanEnd(); })
          )
        )
      }

      if (this.transCoverVisible && this.pic.length > 0) {
        if (this.coverPixel !== null) {
          Image(this.coverPixel)
            .width('100%').height('100%')
            .objectFit(ImageFit.Cover)
            .opacity(this.transCoverOpacity)
            .hitTestBehavior(HitTestMode.None)
            .zIndex(1000)
        } else {
          Image(this.pic)
            .width('100%').height('100%')
            .objectFit(ImageFit.Cover)
            .opacity(this.transCoverOpacity)
            .syncLoad(true)
            .hitTestBehavior(HitTestMode.None)
            .zIndex(1000)
        }
      }
    }
    .width('100%')
    .height('100%')
  }

  // 统一页面转场：淡入淡出替代系统默认滑动，消除大屏切换跳切感
  pageTransition() {
    PageTransitionEnter({ type: RouteType.None, duration: 260, curve: Curve.FastOutSlowIn })
      .opacity(0)
    PageTransitionExit({ type: RouteType.None, duration: 200, curve: Curve.FastOutSlowIn })
      .opacity(0)
  }
}
