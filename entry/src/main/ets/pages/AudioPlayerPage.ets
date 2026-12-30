/**
 * 听书播放页（独立使用 AVPlayer，不依赖 XComponent / mpv）。
 *
 * 参考 legado-harmony AudioPlayPage：
 * - 骨架：封面 → 章节名/书名 → 倍速音量 → 进度 → 5 键传输条（上一章/退15秒/播放暂停/进15秒/下一章）→ 辅助栏（定时/目录/停止）；
 * - 播放器本体在全局 AudioSession 中，页面只是观察者：进来 attach、离开 detach 不 release，
 *   因此返回详情页/退到后台声音继续，顶部控制窗与系统媒体卡片接管播控；
 * - 播放/暂停按钮等依赖状态的控件内联书写，避免 @Builder 参数按值冻结。
 */
import { router, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AudioSession, AudioSessionHolder, AudioSessionObserver, AudioLoadedInfo, AudioEpisode } from '../playback/AudioSession';
import { AudioFloatOverlay } from '../components/AudioFloatOverlay';
import { SourceViewModel } from '../viewmodel/SourceViewModel';
import { VodInfo } from '../model/Movie';
import { Palette } from '../utils/ThemeManager';

const DOMAIN: number = 0x0001;
const TAG: string = 'AudioPlayerPage';
const SLEEP_OPTIONS: number[] = [0, 15, 30, 45, 60];
const SPEEDS: number[] = [0.75, 1, 1.25, 1.5, 2, 3];
const SKIP_SECONDS: number = 15;
/** 选集弹层每页集数：4 列 × 6 行，一屏内看全不用内层再滚动 */
const EP_PAGE_SIZE: number = 24;

interface AudioEpisodeParam {
  name: string;
  url: string;
}

interface AudioPlayerParams {
  vodId: string;
  sourceKey: string;
  name: string;
  flag: string;
  epIndex: number;
  epName: string;
  epUrl: string;
  pic?: string;
  resumeMs?: number;
  episodes?: AudioEpisodeParam[];
}

@Entry
@Component
struct AudioPlayerPage {
  @State private vodId: string = '';
  @State private sourceKey: string = '';
  @State private flag: string = '';
  @State private epIndex: number = 0;
  @State private epName: string = '';
  @State private epUrl: string = '';
  @State private bookName: string = '';
  @State private coverUrl: string = '';
  @State private episodes: AudioEpisode[] = [];
  @State private loading: boolean = true;
  @State private errorText: string = '';
  @State private playing: boolean = false;
  @State private prepared: boolean = false;
  @State private seconds: number = 0;
  @State private duration: number = 0;
  @State private speed: number = 1;
  @State private volume: number = 1;
  @State private dragging: boolean = false;
  @State private seeking: number = 0;
  @State private sleepPanelVisible: boolean = false;
  @State private sleepMinutes: number = 0;
  @State private sleepRemain: number = 0;
  @State private sleepAfterEpisode: boolean = false;
  @State private showEpisodes: boolean = false;
  @State private epPage: number = 0;
  @State private topInset: number = AppStorage.get<number>('SAFE_TOP') ?? 38;
  @State private bottomInset: number = AppStorage.get<number>('SAFE_BOTTOM') ?? 0;

  private session: AudioSession | null = null;
  private observerToken: number = 0;
  private sleepTimer: number = -1;
  private sleepTargetIndex: number = -1;
  private resumeMsParam: number = 0;
  private hasExplicitEpParam: boolean = true;

  aboutToAppear(): void {
    AudioFloatOverlay.setSuppressed(true);
    try {
      const params = router.getParams() as AudioPlayerParams;
      if (params !== undefined && params !== null) {
        this.vodId = params.vodId !== undefined ? params.vodId : '';
        this.sourceKey = params.sourceKey !== undefined ? params.sourceKey : '';
        this.flag = params.flag !== undefined ? params.flag : '';
        this.bookName = params.name !== undefined ? params.name : '';
        this.epIndex = params.epIndex !== undefined ? params.epIndex : 0;
        this.epName = params.epName !== undefined ? params.epName : '';
        this.epUrl = params.epUrl !== undefined ? params.epUrl : '';
        this.coverUrl = params.pic !== undefined && params.pic !== null ? params.pic : '';
        this.resumeMsParam = params.resumeMs !== undefined ? params.resumeMs : 0;
        if (params.episodes !== undefined && params.episodes !== null && params.episodes.length > 0) {
          this.episodes = params.episodes.map((e: AudioEpisodeParam): AudioEpisode => ({ name: e.name, url: e.url }));
        }
        // 若没传 episodes（如浮层回跳）但属于首次明确选集，标记 explicit
        this.hasExplicitEpParam = this.epName.length > 0;
      }
    } catch (_e) {}
    // 浮层回跳等场景未带 episodes：若已有同书会话，直接复用会话里的选集，避免重拉详情和二次 setEpisodes
    const existing: AudioSession | null = AudioSessionHolder.get();
    if (existing !== null && this.episodes.length === 0
      && existing.getSourceKey() === this.sourceKey && existing.getVodId() === this.vodId) {
      this.episodes = existing.getEpisodes();
      this.bookName = existing.getVodName();
      this.coverUrl = existing.getCoverUrl();
    }
    this.attachSession();
    if (this.episodes.length === 0) {
      this.loadDetailEpisodes();
    }
  }

  aboutToDisappear(): void {
    this.cancelSleepTimer();
    this.sleepMinutes = 0;
    this.sleepAfterEpisode = false;
    if (this.session !== null) {
      this.session.detach(this.observerToken);
    }
    this.observerToken = 0;
    this.session = null;
    AudioFloatOverlay.setSuppressed(false);
  }

  onBackPress(): boolean {
    // 返回上一页但声音继续由 AudioSession 播放，顶部控制窗接管
    if (Number(router.getLength()) > 1) {
      router.back();
      return true;
    }
    return false;
  }

  private async loadDetailEpisodes(): Promise<void> {
    if (this.sourceKey.length === 0 || this.vodId.length === 0) return;
    try {
      const info: VodInfo | null = await SourceViewModel.getDetailContent(this.sourceKey, [this.vodId]);
      if (info === null || this.session === null) return;
      if (this.bookName.length === 0) this.bookName = info.name;
      if (this.coverUrl.length === 0) this.coverUrl = info.pic;
      let chosen: string = this.flag;
      if (chosen.length === 0 && info.seriesFlags.length > 0) {
        chosen = info.seriesFlags[0].name;
        this.flag = chosen;
      }
      const list = info.seriesMap.get(chosen) || [];
      if (list.length > 0) {
        const mapped: AudioEpisode[] = list.map((s): AudioEpisode => ({ name: s.name, url: s.url }));
        this.episodes = mapped;
        this.session.setEpisodes(mapped);
        this.epIndex = this.session.getEpisodeIndex();
        this.epName = this.session.getEpisodeName();
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'loadDetailEpisodes failed: %{public}s', `${e}`);
    }
  }

  private attachSession(): void {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const wantIndex: number = this.epIndex;
    let s: AudioSession | null = AudioSessionHolder.get();
    if (s !== null && (s.getSourceKey() !== this.sourceKey || s.getVodId() !== this.vodId || s.getFlag() !== this.flag)) {
      AudioSessionHolder.release();
      s = null;
    }
    if (s === null) {
      s = new AudioSession(this.sourceKey, this.vodId, this.bookName, this.flag, this.coverUrl,
        this.episodes, wantIndex, this.epName, ctx, this.resumeMsParam);
      AudioSessionHolder.set(s);
    } else {
      if (wantIndex !== s.getEpisodeIndex()) {
        // 用户明确选了某一集（或从详情点入不同集）
        this.loading = true;
        this.errorText = '';
        s.switchToEpisode(wantIndex).catch((raw: ESObject): void => {
          this.errorText = `切集失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
          this.loading = false;
        });
      } else {
        // 复用同一集：以会话实时进度为准
        this.epIndex = s.getEpisodeIndex();
        this.epName = s.getEpisodeName();
        this.bookName = s.getVodName();
        this.coverUrl = s.getCoverUrl();
        if (s.getEpisodes().length > 0) {
          this.episodes = s.getEpisodes();
        }
      }
    }
    this.session = s;
    this.speed = s.getSpeed();

    class PageObserver implements AudioSessionObserver {
      private page: AudioPlayerPage;
      constructor(page: AudioPlayerPage) {
        this.page = page;
      }
      onStateChange(state: string): void {
        if (state === 'playing') {
          this.page.playing = true;
          this.page.loading = false;
          this.page.errorText = '';
        } else if (state === 'paused') {
          this.page.playing = false;
          if (this.page.prepared) this.page.loading = false;
        } else if (state === 'loading' || state === 'initialized') {
          if (!this.page.prepared) this.page.loading = true;
          this.page.errorText = '';
        } else if (state === 'completed') {
          this.page.playing = false;
          this.page.loading = false;
        }
        if (state === 'prepared') {
          this.page.prepared = true;
          this.page.loading = false;
        }
      }
      onTimeUpdate(seconds: number): void {
        this.page.seconds = seconds;
      }
      onDurationUpdate(seconds: number): void {
        this.page.duration = seconds;
        this.page.prepared = true;
      }
      onError(message: string): void {
        this.page.errorText = message;
        this.page.loading = false;
        this.page.playing = false;
      }
      onLoaded(info: AudioLoadedInfo): void {
        this.page.epName = info.episodeName;
        this.page.epIndex = info.episodeIndex;
        if (info.vodName.length > 0) this.page.bookName = info.vodName;
        if (info.coverUrl.length > 0) this.page.coverUrl = info.coverUrl;
        this.page.errorText = info.errorText;
        // 解析失败必须立刻收起 loading 让错误文案与重试按钮露出来；hasMedia=true 只代表拿到地址，
        // prepared 与 loading 收敛交给 AVPlayer 真实状态（prepared/playing）。
        if (!info.hasMedia) {
          this.page.loading = false;
          this.page.playing = false;
        }
        if (this.page.sleepAfterEpisode && this.page.sleepTargetIndex >= 0
          && info.episodeIndex !== this.page.sleepTargetIndex) {
          this.page.sleepAfterEpisode = false;
          this.page.sleepTargetIndex = -1;
          const cur: AudioSession | null = AudioSessionHolder.get();
          if (cur !== null && cur.isPlaying()) {
            cur.toggle().catch((): void => {});
          }
          promptAction.showToast({ message: '本集已播完，定时关闭已生效' });
        }
      }
      onEpisodesChanged(episodes: AudioEpisode[], index: number): void {
        this.page.episodes = episodes;
        this.page.epIndex = index;
        const pages: number = Math.max(1, Math.ceil(episodes.length / EP_PAGE_SIZE));
        if (this.page.epPage >= pages) {
          this.page.epPage = pages - 1;
        }
      }
    }
    const observer: AudioSessionObserver = new PageObserver(this);
    this.observerToken = s.attach(observer);
    s.start(observer).catch((raw: ESObject): void => {
      this.errorText = `加载失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      this.loading = false;
    });
  }

  private togglePlay(): void {
    const s: AudioSession | null = this.session;
    if (s === null) {
      this.attachSession();
      return;
    }
    // 失败态或加载已结束但引擎未 prepared：主按钮作为「重试」重新解析当前集
    if (this.errorText.length > 0 || (!this.loading && !s.isPrepared())) {
      this.retryCurrent();
      return;
    }
    if (this.loading && !s.isPrepared()) {
      promptAction.showToast({ message: '音频正在加载，请稍候' });
      return;
    }
    this.playing = !this.playing;
    s.toggle().catch((): void => {
      this.playing = s.isPlaying();
    });
  }

  private seekTo(seconds: number): void {
    if (this.session !== null) {
      this.session.seekTo(seconds);
      this.seconds = seconds;
    }
  }

  private skipBy(delta: number): void {
    if (this.session !== null && this.duration > 0) {
      this.session.skipBy(delta);
      this.seconds = Math.max(0, Math.min(this.duration, this.seconds + delta));
    }
  }

  private applySpeed(rate: number): void {
    this.speed = rate;
    this.session?.setSpeed(rate);
  }

  private applyVolume(value: number): void {
    this.volume = Math.max(0, Math.min(1, value));
    this.session?.setVolume(this.volume);
  }

  private switchEpisode(delta: number, target?: number): void {
    const s: AudioSession | null = this.session;
    if (s === null) return;
    const dest: number = target !== undefined ? target : this.epIndex + delta;
    if (dest < 0 || dest >= Math.max(this.episodes.length, s.getEpisodes().length)) return;
    this.loading = true;
    this.errorText = '';
    this.prepared = false;
    this.playing = false;
    this.epIndex = dest;
    s.switchToEpisode(dest).catch((raw: ESObject): void => {
      this.errorText = `切集失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      this.loading = false;
    });
    this.showEpisodes = false;
  }

  private stopAndClose(): void {
    AudioSessionHolder.release();
    AudioFloatOverlay.setSuppressed(true);
    this.session = null;
    this.playing = false;
    this.prepared = false;
    this.showEpisodes = false;
    router.back();
  }

  private retryCurrent(): void {
    const s: AudioSession | null = this.session;
    if (s === null) {
      this.attachSession();
      return;
    }
    this.errorText = '';
    this.loading = true;
    // 强制释放旧 player 并重新解析当前集
    s.reload().catch((): void => {});
  }

  private setSleepTimer(mins: number): void {
    this.cancelSleepTimer();
    this.sleepMinutes = mins;
    this.sleepAfterEpisode = mins === -1;
    this.sleepTargetIndex = this.sleepAfterEpisode ? this.epIndex : -1;
    this.sleepPanelVisible = false;
    if (mins === 0) {
      this.sleepRemain = 0;
      return;
    }
    if (this.sleepAfterEpisode) {
      this.sleepRemain = 0;
      promptAction.showToast({ message: '将在本集播放完毕后暂停' });
      return;
    }
    this.sleepRemain = mins * 60;
    this.sleepTimer = setInterval((): void => {
      this.sleepRemain -= 1;
      if (this.sleepRemain <= 0) {
        this.cancelSleepTimer();
        this.sleepMinutes = 0;
        const s: AudioSession | null = this.session;
        if (s !== null && s.isPlaying()) {
          s.toggle().catch((): void => {});
        }
        promptAction.showToast({ message: '定时关闭已到，播放已暂停' });
      }
    }, 1000);
  }

  private cancelSleepTimer(): void {
    if (this.sleepTimer >= 0) {
      clearInterval(this.sleepTimer);
      this.sleepTimer = -1;
    }
  }

  private sleepButtonText(): string {
    if (this.sleepAfterEpisode) return '本集完';
    if (this.sleepMinutes === 0 || this.sleepRemain <= 0) return '定时';
    const m: number = Math.floor(this.sleepRemain / 60);
    const s: number = this.sleepRemain % 60;
    return `${m}:${s < 10 ? '0' : ''}${s}`;
  }

  private formatTime(sec: number): string {
    const total: number = Math.max(0, Math.floor(sec));
    const hours: number = Math.floor(total / 3600);
    const m: number = Math.floor((total % 3600) / 60);
    const s: number = total % 60;
    const mm: string = m < 10 && hours > 0 ? `0${m}` : `${m}`;
    const ss: string = s < 10 ? `0${s}` : `${s}`;
    return hours > 0 ? `${hours}:${mm}:${ss}` : `${mm}:${ss}`;
  }

  private coverInitial(): string {
    const t: string = this.bookName.length > 0 ? this.bookName : '书';
    return t.substring(0, 1);
  }

  private secondaryText(): Resource {
    return Palette.textSecondary(false);
  }

  private controlsEnabled(): boolean {
    return this.session !== null && this.duration > 0 && this.errorText.length === 0;
  }

  private statusText(): string {
    if (this.playing) return '听书 · 播放中';
    if (this.errorText.length > 0) return '听书 · 播放失败';
    if (this.loading || !this.prepared) return '听书 · 加载中';
    return '听书 · 已暂停';
  }

  private progressPercent(): number {
    if (this.duration <= 0) return 0;
    return Math.floor(this.seconds / this.duration * 100);
  }

  @Builder
  topBar() {
    Row() {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(22)
          .fontColor([Palette.textPrimary(false)])
      }
      .width(40)
      .height(40)
      .backgroundColor(Color.Transparent)
      .accessibilityDescription('返回（继续后台播放）')
      .stateStyles({ pressed: { opacity: 0.6 } })
      .onClick((): void => {
        router.back();
      })
      Text(this.statusText())
        .fontSize(14)
        .fontColor(this.secondaryText())
        .maxLines(1)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph($r('sys.symbol.list_bullet'))
          .fontSize(20)
          .fontColor([Palette.textPrimary(false)])
      }
      .width(40)
      .height(40)
      .backgroundColor(Color.Transparent)
      .accessibilityDescription('选集目录')
      .stateStyles({ pressed: { opacity: 0.6 } })
      .onClick((): void => {
        if (this.showEpisodes) {
          this.showEpisodes = false;
        } else {
          this.openEpisodeSheet();
        }
      })
    }
    .width('100%')
    .height(48)
    .padding({ left: 8, right: 8 })
    .margin({ top: this.topInset })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  coverHero() {
    Column() {
      if (this.coverUrl.length > 0) {
        Image(this.coverUrl)
          .width(210)
          .height(210)
          .objectFit(ImageFit.Cover)
          .borderRadius(16)
          .shadow({ radius: 24, color: '#33000000', offsetX: 0, offsetY: 10 })
      } else {
        Column() {
          Text(this.coverInitial())
            .fontSize(56)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.brand'))
        }
        .width(210)
        .height(210)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.brand_container'))
        .borderRadius(16)
        .shadow({ radius: 24, color: '#33000000', offsetX: 0, offsetY: 10 })
      }
    }
    .width('100%')
    .padding({ top: 12, bottom: 16 })
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  chapterInfo() {
    Column() {
      Text(this.epName.length > 0 ? this.epName : this.bookName)
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .fontColor(Palette.textPrimary(false))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
      Text(this.episodes.length > 0
        ? `${this.bookName} · 第 ${this.epIndex + 1}/${this.episodes.length} 集`
        : this.bookName)
        .fontSize(13)
        .fontColor(this.secondaryText())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 6 })
      if (this.loading) {
        Text('正在解析音频地址…')
          .fontSize(13)
          .fontColor(Palette.accent())
          .margin({ top: 8 })
      } else if (this.errorText.length > 0) {
        Column({ space: 8 }) {
          Text(this.errorText)
            .fontSize(13)
            .fontColor('#FFD93026')
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .textAlign(TextAlign.Center)
          Row({ space: 12 }) {
            Button('重试本集')
              .fontSize(13)
              .height(34)
              .onClick((): void => {
                this.retryCurrent();
              })
            Button('下一集')
              .fontSize(13)
              .height(34)
              .backgroundColor($r('app.color.comp_background_chip'))
              .fontColor(Palette.textPrimary(false))
              .onClick((): void => {
                this.switchEpisode(1);
              })
          }
        }
        .margin({ top: 8 })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
  }

  @Builder
  speedVolumeSection() {
    Column({ space: 6 }) {
      Row() {
        Text('倍速')
          .fontSize(13)
          .fontColor(this.secondaryText())
        Blank()
        ForEach(SPEEDS, (rate: number): void => {
          Text(`${rate}x`)
            .fontSize(13)
            .fontColor(this.speed === rate ? $r('app.color.font_on_brand') : this.secondaryText())
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(8)
            .backgroundColor(this.speed === rate ? $r('app.color.brand_fill') : $r('app.color.comp_background_chip'))
            .margin({ left: 5 })
            .onClick((): void => {
              this.applySpeed(rate);
            })
        }, (rate: number): string => `rate-${rate}`)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.speaker_wave_2'))
          .fontSize(16)
          .fontColor([this.secondaryText()])
        Slider({ value: this.volume, min: 0, max: 1, step: 0.05, style: SliderStyle.OutSet })
          .layoutWeight(1)
          .blockColor($r('app.color.brand'))
          .selectedColor($r('app.color.brand'))
          .trackColor($r('app.color.comp_background_chip'))
          .onChange((value: number): void => {
            this.applyVolume(value);
          })
        Text(`${Math.round(this.volume * 100)}%`)
          .fontSize(12)
          .fontColor(this.secondaryText())
          .width(36)
          .textAlign(TextAlign.End)
      }
      .width('100%')
      .margin({ top: 6 })
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
  }

  @Builder
  progressSection() {
    Column() {
      Row() {
        Text(this.formatTime(this.dragging ? this.seeking : this.seconds))
          .fontSize(12)
          .fontColor(Palette.textPrimary(false))
        Blank()
        Text(this.formatTime(this.duration))
          .fontSize(12)
          .fontColor(this.secondaryText())
      }
      .width('100%')
      Slider({
        value: this.dragging ? this.seeking : this.seconds,
        min: 0,
        max: this.duration > 0 ? this.duration : 1,
        step: 1,
        style: SliderStyle.OutSet
      })
        .width('100%')
        .blockColor($r('app.color.brand'))
        .selectedColor($r('app.color.brand'))
        .trackColor($r('app.color.comp_background_chip'))
        .onChange((value: number, mode: SliderChangeMode): void => {
          if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
            this.dragging = true;
            this.seeking = value;
          } else if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
            this.dragging = false;
            this.seekTo(value);
          }
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
  }

  @Builder
  transportBar() {
    Row() {
      Column({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.backward_end_fill'))
          .fontSize(24)
          .fontColor([this.epIndex > 0 ? Palette.textPrimary(false) : $r('app.color.font_tertiary')])
        Text('上一集').fontSize(11).fontColor(this.secondaryText())
      }
      .width(56).height(56).justifyContent(FlexAlign.Center)
      .borderRadius(12)
      .stateStyles({ pressed: { opacity: 0.6 } })
      .accessibilityDescription('上一集')
      .onClick((): void => {
        if (this.epIndex > 0) this.switchEpisode(-1);
      })

      Column({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.gobackward_15'))
          .fontSize(24)
          .fontColor([this.controlsEnabled() ? Palette.textPrimary(false) : $r('app.color.font_tertiary')])
        Text('退15秒').fontSize(11).fontColor(this.secondaryText())
      }
      .width(56).height(56).justifyContent(FlexAlign.Center)
      .borderRadius(12)
      .stateStyles({ pressed: { opacity: 0.6 } })
      .accessibilityDescription('快退15秒')
      .onClick((): void => {
        this.skipBy(-SKIP_SECONDS);
      })

      Text(this.playing ? '暂停' : (this.errorText.length > 0 ? '重试' : '播放'))
        .fontSize(17)
        .fontColor($r('app.color.font_on_brand'))
        .width(72)
        .height(72)
        .textAlign(TextAlign.Center)
        .borderRadius(36)
        .backgroundColor($r('app.color.brand_fill'))
        .shadow({ radius: 14, color: '#330A59F7', offsetX: 0, offsetY: 4 })
        .stateStyles({ pressed: { opacity: 0.7 } })
        .accessibilityDescription(this.playing ? '暂停' : (this.errorText.length > 0 ? '重试本集' : '播放'))
        .onClick((): void => {
          this.togglePlay();
        })

      Column({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.goforward_15'))
          .fontSize(24)
          .fontColor([this.controlsEnabled() ? Palette.textPrimary(false) : $r('app.color.font_tertiary')])
        Text('进15秒').fontSize(11).fontColor(this.secondaryText())
      }
      .width(56).height(56).justifyContent(FlexAlign.Center)
      .borderRadius(12)
      .stateStyles({ pressed: { opacity: 0.6 } })
      .accessibilityDescription('快进15秒')
      .onClick((): void => {
        this.skipBy(SKIP_SECONDS);
      })

      Column({ space: 4 }) {
        SymbolGlyph($r('sys.symbol.forward_end_fill'))
          .fontSize(24)
          .fontColor([this.epIndex + 1 < this.episodes.length ? Palette.textPrimary(false) : $r('app.color.font_tertiary')])
        Text('下一集').fontSize(11).fontColor(this.secondaryText())
      }
      .width(56).height(56).justifyContent(FlexAlign.Center)
      .borderRadius(12)
      .stateStyles({ pressed: { opacity: 0.6 } })
      .accessibilityDescription('下一集')
      .onClick((): void => {
        if (this.epIndex + 1 < this.episodes.length) this.switchEpisode(1);
      })
    }
    .width('100%')
    .justifyContent(FlexAlign.SpaceBetween)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 8, right: 8 })
  }

  @Builder
  auxBar() {
    Row() {
      Row({ space: 5 }) {
        SymbolGlyph($r('sys.symbol.timer'))
          .fontSize(15)
          .fontColor([this.sleepMinutes > 0 || this.sleepAfterEpisode ? Palette.accent() : Palette.textSecondary(false)])
        Text(this.sleepButtonText())
          .fontSize(14)
          .fontColor(this.sleepMinutes > 0 || this.sleepAfterEpisode ? Palette.accent() : Palette.textSecondary(false))
      }
      .height(40)
      .padding({ left: 14, right: 14 })
      .borderRadius(20)
      .backgroundColor($r('app.color.comp_background_chip'))
      .stateStyles({ pressed: { opacity: 0.6 } })
      .accessibilityDescription('定时关闭')
      .onClick((): void => {
        this.sleepPanelVisible = !this.sleepPanelVisible;
      })
      Blank()

      Text('目录')
        .fontSize(14)
        .fontColor(Palette.textSecondary(false))
        .height(40)
        .padding({ left: 18, right: 18 })
        .textAlign(TextAlign.Center)
        .borderRadius(20)
        .backgroundColor($r('app.color.comp_background_chip'))
        .stateStyles({ pressed: { opacity: 0.6 } })
        .accessibilityDescription('选集列表')
        .onClick((): void => {
          this.openEpisodeSheet();
        })

      Text('停止')
        .fontSize(14)
        .fontColor('#FFD93026')
        .height(40)
        .padding({ left: 16, right: 16 })
        .textAlign(TextAlign.Center)
        .borderRadius(20)
        .backgroundColor($r('app.color.comp_background_chip'))
        .margin({ left: 10 })
        .stateStyles({ pressed: { opacity: 0.6 } })
        .accessibilityDescription('停止播放并关闭')
        .onClick((): void => {
          this.stopAndClose();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 8, right: 8 })
  }

  @Builder
  sleepPanel() {
    if (this.sleepPanelVisible) {
      Row() {
        ForEach(SLEEP_OPTIONS, (mins: number): void => {
          Text(mins === 0 ? '关闭' : `${mins}分`)
            .fontSize(12)
            .fontColor(this.sleepMinutes === mins && !this.sleepAfterEpisode
              ? $r('app.color.font_on_brand') : this.secondaryText())
            .padding({ left: 9, right: 9, top: 7, bottom: 7 })
            .borderRadius(8)
            .backgroundColor(this.sleepMinutes === mins && !this.sleepAfterEpisode
              ? $r('app.color.brand_fill') : $r('app.color.comp_background_chip'))
            .margin({ left: 4 })
            .onClick((): void => {
              this.setSleepTimer(mins);
            })
        }, (mins: number): string => `sleep-${mins}`)
        Text('本集完')
          .fontSize(12)
          .fontColor(this.sleepAfterEpisode ? $r('app.color.font_on_brand') : this.secondaryText())
          .padding({ left: 9, right: 9, top: 7, bottom: 7 })
          .borderRadius(8)
          .backgroundColor(this.sleepAfterEpisode ? $r('app.color.brand_fill') : $r('app.color.comp_background_chip'))
          .margin({ left: 4 })
          .onClick((): void => {
            this.setSleepTimer(-1);
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .margin({ top: 4 })
    }
  }

  private openEpisodeSheet(): void {
    this.epPage = Math.max(0, Math.floor(this.epIndex / EP_PAGE_SIZE));
    this.showEpisodes = true;
  }

  private epPageCount(): number {
    return Math.max(1, Math.ceil(this.episodes.length / EP_PAGE_SIZE));
  }

  private pagedEpisodeIndices(): number[] {
    const start: number = this.epPage * EP_PAGE_SIZE;
    const end: number = Math.min(this.episodes.length, start + EP_PAGE_SIZE);
    const out: number[] = [];
    for (let i = start; i < end; i++) {
      out.push(i);
    }
    return out;
  }

  private epLabel(index: number): string {
    const item: AudioEpisode | undefined = this.episodes[index];
    if (!item || item.name.length === 0) return `第 ${index + 1} 集`;
    return item.name;
  }

  @Builder
  episodeSheet() {
    if (this.showEpisodes) {
      Stack({ alignContent: Alignment.Bottom }) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#80000000')
          .onClick((): void => {
            this.showEpisodes = false;
          })
        Column() {
          Row() {
            Text('选集目录')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(Palette.textPrimary(false))
            Text(this.episodes.length > 0 ? `  共 ${this.episodes.length} 集` : '')
              .fontSize(12)
              .fontColor(Palette.textSecondary(false))
              .layoutWeight(1)
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize(20)
              .fontColor([Palette.textSecondary(false)])
              .width(36)
              .height(36)
              .onClick((): void => {
                this.showEpisodes = false;
              })
          }
          .width('100%')
          .height(50)
          .padding({ left: 16, right: 12 })

          if (this.epPageCount() > 1) {
            Row({ space: 8 }) {
              Button('上一页')
                .fontSize(13)
                .height(34)
                .backgroundColor($r('app.color.comp_background_chip'))
                .fontColor(this.epPage > 0 ? Palette.textPrimary(false) : Palette.textSecondary(false))
                .enabled(this.epPage > 0)
                .onClick((): void => {
                  if (this.epPage > 0) this.epPage = this.epPage - 1;
                })
              Column({ space: 2 }) {
                Text(`第 ${this.epPage + 1} / ${this.epPageCount()} 页`)
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Palette.textPrimary(false))
                Text('定位当前集')
                  .fontSize(11)
                  .fontColor(Palette.accent())
                  .onClick((): void => {
                    this.epPage = Math.max(0, Math.floor(this.epIndex / EP_PAGE_SIZE));
                  })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Center)
              Button('下一页')
                .fontSize(13)
                .height(34)
                .backgroundColor($r('app.color.comp_background_chip'))
                .fontColor(this.epPage + 1 < this.epPageCount() ? Palette.textPrimary(false) : Palette.textSecondary(false))
                .enabled(this.epPage + 1 < this.epPageCount())
                .onClick((): void => {
                  if (this.epPage + 1 < this.epPageCount()) this.epPage = this.epPage + 1;
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, bottom: 10 })
          }

          if (this.episodes.length === 0) {
            Text(this.loading ? '选集加载中…' : '暂无选集')
              .fontSize(14)
              .fontColor(Palette.textSecondary(false))
              .margin({ top: 40 })
          } else {
            Grid() {
              ForEach(this.pagedEpisodeIndices(), (index: number) => {
                GridItem() {
                  Text(this.epLabel(index))
                    .fontSize(12)
                    .fontWeight(index === this.epIndex ? FontWeight.Medium : FontWeight.Normal)
                    .fontColor(index === this.epIndex ? Palette.accent() : Palette.textPrimary(false))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                    .height('100%')
                    .textAlign(TextAlign.Center)
                    .borderRadius(10)
                    .backgroundColor(index === this.epIndex ? $r('app.color.brand_container') : $r('app.color.comp_background_chip'))
                }
                .onClick((): void => {
                  this.switchEpisode(0, index);
                })
              }, (index: number): string => `ep-idx-${index}-${this.epLabel(index)}`)
            }
            .columnsTemplate('1fr 1fr 1fr 1fr')
            .rowsTemplate('1fr 1fr 1fr 1fr 1fr 1fr')
            .columnsGap(8)
            .rowsGap(8)
            .padding({ left: 16, right: 16, bottom: 8 })
            .width('100%')
            .layoutWeight(1)
            .scrollBar(BarState.Off)
          }
        }
        .width('100%')
        .height('64%')
        .backgroundColor(Palette.bg(false))
        .borderRadius({ topLeft: 20, topRight: 20 })
        .padding({ bottom: this.bottomInset })
      }
      .width('100%')
      .height('100%')
    }
  }

  // HarmonyOS 7 全屏媒体页转场：只做淡入淡出，避免位移触发 Surface 重排
  pageTransition() {
    PageTransitionEnter({ type: RouteType.None, duration: 260, curve: Curve.FastOutSlowIn })
      .opacity(0)
    PageTransitionExit({ type: RouteType.None, duration: 200, curve: Curve.FastOutSlowIn })
      .opacity(0)
  }

  build() {
    Stack() {
      Column() {
        this.topBar()
        Scroll() {
          Column({ space: 8 }) {
            this.coverHero()
            this.chapterInfo()
            this.speedVolumeSection()
            this.progressSection()
            this.transportBar()
            this.auxBar()
            this.sleepPanel()
          }
          .width('100%')
          .padding({ left: 12, right: 12, bottom: 32 })
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Palette.bg(false))
      .constraintSize({ maxWidth: 640 })
      .alignItems(HorizontalAlign.Center)

      this.episodeSheet()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Palette.bg(false))
  }
}
