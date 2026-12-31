/**
 * 听书播放会话（全局持有，脱离页面存活）。
 *
 * 参考 legado-harmony AudioSession：
 * - AVPlayer 活在 AudioSessionHolder 单例里，页面只是观察者：进来 attach 绑回调、
 *   离开 detach 换成空回调（不 release），退出听书播放页声音继续，顶部胶囊接管；
 * - 播放控制对齐 legado：播放/暂停、上一章/下一章、快退/快进 15 秒、seek、倍速、音量、
 *   播完自动下一章；另保留 tvbox 的线路解析（SourceViewModel.getPlayContentWithPrefetch +
 *   resolvePlaybackUrl）与历史记录/续播进度落盘；
 * - 后台播放由 AudioMediaSessionBridge 负责（AVSession + 音频长时任务），与页面无关。
 */
import { media } from '@kit.MediaKit';
import { http } from '@kit.NetworkKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { SourceViewModel } from '../viewmodel/SourceViewModel';
import { resolvePlaybackUrl } from '../utils/PlaybackUrlResolver';
import { PreferencesUtil } from '../utils/PreferencesUtil';
import { HistoryRepository, HistoryRecord } from '../data/Database';
import {
  AudioMediaSessionBridge,
  AudioMediaSessionHooks,
  AudioMediaPlaybackState
} from './AudioMediaSessionBridge';
import { AVPlayerAudit } from './AVPlayerAudit';

const DOMAIN: number = 0x0001;
const TAG: string = 'AudioSession';
const TAG_NAME: string = AudioMediaSessionBridge.TAG_AUDIO;
const SKIP_SECONDS: number = 15;

/** 表示 HLS 的 Content-Type（AVMimeTypes 只有 APPLICATION_M3U8 一个值，需自行判断） */
const HLS_CONTENT_TYPES: string[] = [
  'application/vnd.apple.mpegurl',
  'application/x-mpegurl',
  'application/mpegurl',
  'audio/mpegurl',
  'audio/x-mpegurl',
  'application/hls',
  'x-mpegurl'
];

const AUDIO_EXT_RE: RegExp = /\.(mp3|m4a|m4b|aac|flac|wav|ogg|oga|opus|wma|amr)(\?|#|$)/i;

/** 一集（章）条目：url 为源返回的播放 ID，起播前由会话解析为直链 */
export interface AudioEpisode {
  name: string;
  url: string;
}

/** 页面挂上来的观察者回调（页面 @State 靠它更新） */
export interface AudioSessionObserver {
  onStateChange(state: string): void;
  onTimeUpdate(seconds: number): void;
  onDurationUpdate(seconds: number): void;
  onError(message: string): void;
  onLoaded(info: AudioLoadedInfo): void;
  onEpisodesChanged(episodes: AudioEpisode[], index: number): void;
}

/** boot 完成后交给页面的元数据 */
export interface AudioLoadedInfo {
  vodName: string;
  coverUrl: string;
  episodeName: string;
  episodeIndex: number;
  totalEpisodes: number;
  hasMedia: boolean;
  errorText: string;
}

interface ResolvedAudio {
  url: string;
  headers: Map<string, string>;
}

/** 全局单例持有者 */
export class AudioSessionHolder {
  private static current: AudioSession | null = null;

  static get(): AudioSession | null {
    const s: AudioSession | null = AudioSessionHolder.current;
    if (s === null) return null;
    if (s.isReleased()) {
      AudioSessionHolder.current = null;
      return null;
    }
    return s;
  }

  static set(session: AudioSession | null): void {
    AudioSessionHolder.current = session;
  }

  static has(): boolean {
    return AudioSessionHolder.get() !== null;
  }

  static release(): void {
    const s: AudioSession | null = AudioSessionHolder.current;
    AudioSessionHolder.current = null;
    if (s !== null) {
      s.release();
    }
  }
}

export class AudioSession {
  private player: media.AVPlayer | null = null;
  private generation: number = 0;
  private switchSeq: number = 0;
  /** boot 代际：切集/重试后旧的一次异步解析结果直接作废，不再抢占新集 */
  private bootGen: number = 0;
  private observer: AudioSessionObserver | null = null;
  private attachToken: number = 0;
  private released: boolean = false;
  private context: common.UIAbilityContext | null = null;
  private mediaSession: AudioMediaSessionBridge = AudioMediaSessionBridge.shared();
  private lastMediaEpisode: string = '';
  private lastMediaBook: string = '';
  private lastMediaCover: string = '';
  private lastMediaDurSec: number = -1;

  private sourceKey: string = '';
  private vodId: string = '';
  private flag: string = '';
  private vodName: string = '';
  private coverUrl: string = '';
  private episodes: AudioEpisode[] = [];
  private episodeIndex: number = 0;
  private episodeName: string = '';
  private mediaUrl: string = '';
  private requestHeaders: Map<string, string> = new Map<string, string>();
  private detectedContentType: string = '';
  private urlRefreshed: boolean = false;
  private restored: boolean = false;
  private lastSaveAt: number = 0;
  private lastSaveHistoryAt: number = 0;
  private lastSavedSecond: number = -1;
  private lastHistoryPushAt: number = 0;
  private initialResumeMs: number = 0;

  private _playing: boolean = false;
  /** 用户是否希望播放（意图），与引擎实际播放状态分开 */
  private wantPlay: boolean = true;
  prepared: boolean = false;
  seconds: number = 0;
  duration: number = 0;
  speed: number = 1;
  volume: number = 1;

  constructor(sourceKey: string, vodId: string, vodName: string, flag: string, coverUrl: string,
    episodes: AudioEpisode[], episodeIndex: number, episodeName: string,
    context: common.UIAbilityContext, initialResumeMs: number = 0) {
    this.sourceKey = sourceKey;
    this.vodId = vodId;
    this.vodName = vodName;
    this.flag = flag;
    this.coverUrl = coverUrl;
    this.episodes = episodes.slice();
    this.episodeIndex = Math.max(0, episodeIndex);
    this.episodeName = episodeName;
    this.context = context;
    this.initialResumeMs = initialResumeMs;
  }

  attach(observer: AudioSessionObserver): number {
    this.attachToken++;
    this.observer = observer;
    return this.attachToken;
  }

  detach(token: number = -1): void {
    if (token >= 0 && token !== this.attachToken) {
      return;
    }
    this.observer = null;
    this.attachToken = 0;
  }

  isReleased(): boolean {
    return this.released;
  }

  isPlaying(): boolean {
    return this._playing;
  }

  isPrepared(): boolean {
    return this.prepared;
  }

  getSourceKey(): string {
    return this.sourceKey;
  }

  getVodId(): string {
    return this.vodId;
  }

  getFlag(): string {
    return this.flag;
  }

  getVodName(): string {
    return this.vodName;
  }

  getCoverUrl(): string {
    return this.coverUrl;
  }

  getEpisodeIndex(): number {
    return this.episodeIndex;
  }

  getEpisodeName(): string {
    return this.episodeName;
  }

  getEpisodes(): AudioEpisode[] {
    return this.episodes.slice();
  }

  getEpUrl(): string {
    const cur: AudioEpisode | undefined = this.episodes[this.episodeIndex];
    return cur !== undefined ? cur.url : '';
  }

  getSpeed(): number {
    return this.speed;
  }

  /** 页面拉取详情后补齐/刷新选集列表（保留当前播放章） */
  setEpisodes(list: AudioEpisode[]): void {
    if (this.released || list.length === 0) return;
    const curUrl: string = this.getEpUrl();
    const curName: string = this.episodeName;
    let newIndex: number = this.episodeIndex;
    for (let i: number = 0; i < list.length; i++) {
      if (list[i].url === curUrl) { newIndex = i; break; }
    }
    // 找不到当前集时按原索引夹取，避免回第 0 集
    if (newIndex < 0 || newIndex >= list.length) {
      newIndex = Math.max(0, Math.min(list.length - 1, this.episodeIndex));
    }
    this.episodes = list.slice();
    if (this.episodeName.length === 0 && list[newIndex] !== undefined) {
      this.episodeName = list[newIndex].name;
    } else if (this.episodeName.length === 0) {
      this.episodeName = curName;
    }
    if (newIndex !== this.episodeIndex) {
      this.episodeIndex = newIndex;
    }
    this.pushLoadedInfo(true);
    this.observer?.onEpisodesChanged(this.getEpisodes(), this.episodeIndex);
    this.queueTitles().catch((): void => {});
  }

  /** 浮层/外部触发的播放暂停 */
  async toggle(): Promise<void> {
    if (this.released) return;
    const p: media.AVPlayer | null = this.player;
    if (this._playing) {
      this.wantPlay = false;
      if (p === null) {
        this.notifyState('paused');
        return;
      }
      await this.doPause(p);
      return;
    }
    this.wantPlay = true;
    if (p === null) {
      // 解析/建播放器失败导致 player 为空时，点播放应触发重新加载，而不是空按
      if (this.episodes.length > 0) {
        await this.reload();
      } else {
        this.notifyState('paused');
      }
      return;
    }
    const state: string = p.state;
    if (state === 'error' || state === 'stopped') {
      await this.reload();
      return;
    }
    if (state === 'prepared' || state === 'paused' || state === 'completed') {
      await this.doPlay(p);
      return;
    }
    // idle / initialized：prepare 仍在进行，play() 会被引擎拒绝；保持加载态交给 prepared 分支
    hilog.info(DOMAIN, TAG, 'toggle: player state=%{public}s, wantPlay recorded', state);
    this.notifyState('loading');
  }

  private async doPlay(p: media.AVPlayer): Promise<void> {
    try {
      await p.play();
      this._playing = true;
      this.wantPlay = true;
      this.notifyState('playing');
    } catch (e) {
      this._playing = false;
      hilog.warn(DOMAIN, TAG, 'play failed: %{public}s', `${e}`);
      this.notifyState('paused');
    }
  }

  private async doPause(p: media.AVPlayer): Promise<void> {
    try {
      await p.pause();
      this._playing = false;
      this.persistPosition(true);
      this.notifyState('paused');
    } catch (e) {
      this._playing = p.state === 'playing';
      hilog.warn(DOMAIN, TAG, 'pause failed: %{public}s', `${e}`);
      this.notifyState(this._playing ? 'playing' : 'paused');
    }
  }

  async switchEpisode(delta: number): Promise<void> {
    await this.switchToEpisode(this.episodeIndex + delta);
  }

  /** 跳到指定集下标（切章序号防并发连点逆序覆盖） */
  async switchToEpisode(target: number): Promise<void> {
    if (target < 0 || target >= this.episodes.length || this.released) {
      return;
    }
    if (target === this.episodeIndex && this.player !== null && this.prepared) {
      return;
    }
    const seq: number = ++this.switchSeq;
    const next: AudioEpisode = this.episodes[target];
    if (seq !== this.switchSeq || this.released) {
      return;
    }
    this.persistPosition(true);
    this.releasePlayer();
    this.episodeIndex = target;
    this.episodeName = next.name;
    this.mediaUrl = '';
    this.seconds = 0;
    this.duration = 0;
    this.prepared = false;
    this._playing = false;
    this.restored = false;
    this.urlRefreshed = false;
    this.observer?.onEpisodesChanged(this.getEpisodes(), this.episodeIndex);
    await this.boot();
  }

  /** 强制重载当前集（用于加载失败后点击「重试本集」） */
  async reload(): Promise<void> {
    if (this.released) {
      return;
    }
    this.switchSeq++;
    this.persistPosition(true);
    this.releasePlayer();
    this.mediaUrl = '';
    this.duration = 0;
    this.prepared = false;
    this._playing = false;
    this.restored = false;
    this.urlRefreshed = false;
    await this.boot();
  }

  skipBy(delta: number): void {
    const p: media.AVPlayer | null = this.player;
    if (p === null || this.duration <= 0) {
      return;
    }
    const target: number = Math.max(0, Math.min(this.duration, this.seconds + delta));
    const prev: number = this.seconds;
    this.seconds = target;
    this.notifyTime(target);
    try {
      p.seek(Math.floor(target * 1000));
    } catch (e) {
      this.seconds = prev;
      this.notifyTime(prev);
      hilog.warn(DOMAIN, TAG, 'skipBy seek failed: %{public}s', `${e}`);
    }
  }

  seekTo(seconds: number): void {
    const p: media.AVPlayer | null = this.player;
    if (p === null) {
      return;
    }
    const prev: number = this.seconds;
    const target: number = Math.max(0, Math.min(seconds, this.duration > 0 ? this.duration : seconds));
    this.seconds = target;
    try {
      p.seek(Math.floor(target * 1000));
    } catch (e) {
      this.seconds = prev;
      hilog.warn(DOMAIN, TAG, 'seekTo failed: %{public}s', `${e}`);
    }
  }

  setSpeed(speed: number): void {
    this.speed = speed;
    const p: media.AVPlayer | null = this.player;
    if (p !== null) {
      try {
        p.setPlaybackRate(speed);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'setPlaybackRate failed: %{public}s', `${e}`);
      }
    }
    this.syncMedia().catch((): void => {});
  }

  setVolume(volume: number): void {
    this.volume = Math.max(0, Math.min(1, volume));
    const p: media.AVPlayer | null = this.player;
    if (p !== null) {
      try {
        p.setVolume(this.volume);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'setVolume failed: %{public}s', `${e}`);
      }
    }
  }

  /** 页面进来：若已有会话在播，绑观察者并把当前状态推给页面；否则 boot */
  async start(observer: AudioSessionObserver): Promise<void> {
    this.attach(observer);
    if (this.player === null) {
      await this.boot();
    } else {
      this.notifyState(this._playing ? 'playing' : (this.prepared ? 'paused' : this.playerStateText()));
      this.notifyTime(this.seconds);
      this.notifyDuration(this.duration);
      this.pushLoadedInfo(true);
      observer.onEpisodesChanged(this.getEpisodes(), this.episodeIndex);
    }
  }

  private playerStateText(): string {
    const p: media.AVPlayer | null = this.player;
    return p !== null ? p.state : 'idle';
  }

  private posPrefKey(index: number): string {
    return `audio_pos_${this.sourceKey}_${this.vodId}_${index}`;
  }

  async boot(): Promise<void> {
    if (this.released) return;
    if (this.episodes.length === 0) {
      this.pushLoadedInfo(false, '没有可播放的章节');
      return;
    }
    const myBoot: number = ++this.bootGen;
    try {
      if (this.episodeIndex < 0 || this.episodeIndex >= this.episodes.length) {
        this.episodeIndex = 0;
      }
      const chapter: AudioEpisode = this.episodes[this.episodeIndex];
      this.episodeName = chapter.name;
      this._playing = false;
      this.prepared = false;
      this.notifyState('loading');
      const resolved: ResolvedAudio = await this.resolveEpisode(chapter);
      if (this.released || myBoot !== this.bootGen) {
        hilog.info(DOMAIN, TAG, 'boot superseded, ignore stale resolved url');
        return;
      }
      if (resolved.url.length === 0) {
        this._playing = false;
        this.mediaUrl = '';
        this.pushLoadedInfo(false, '解析出的音频地址为空');
        return;
      }
      this.mediaUrl = resolved.url;
      this.requestHeaders = resolved.headers;
      this.detectedContentType = '';
      this.urlRefreshed = false;
      this.pushLoadedInfo(true);
      this.startPlayback();
    } catch (raw) {
      if (this.released || myBoot !== this.bootGen) return;
      const msg: string = raw instanceof Error ? (raw as Error).message : `${raw}`;
      hilog.error(DOMAIN, TAG, 'boot failed: %{public}s', msg);
      this._playing = false;
      this.mediaUrl = '';
      this.pushLoadedInfo(false, msg);
    }
  }

  private pushLoadedInfo(hasMedia: boolean, errorText: string = ''): void {
    const info: AudioLoadedInfo = {
      vodName: this.vodName,
      coverUrl: this.coverUrl,
      episodeName: this.episodeName,
      episodeIndex: this.episodeIndex,
      totalEpisodes: this.episodes.length,
      hasMedia: hasMedia,
      errorText: errorText,
    };
    const obs: AudioSessionObserver | null = this.observer;
    if (obs !== null) {
      obs.onLoaded(info);
    }
  }

  private notifyState(state: string): void {
    this.observer?.onStateChange(state);
  }

  private notifyTime(seconds: number): void {
    this.observer?.onTimeUpdate(seconds);
  }

  private notifyDuration(seconds: number): void {
    this.observer?.onDurationUpdate(seconds);
  }

  /** 把源返回的播放 ID 解析为可播直链（含网盘令牌规范化） */
  private async resolveEpisode(chapter: AudioEpisode): Promise<ResolvedAudio> {
    let playUrl: string = chapter.url;
    let headers: Map<string, string> = new Map<string, string>();
    if (this.sourceKey.length > 0 && this.vodId.length > 0) {
      SourceViewModel.setTicketRefreshContext(
        this.sourceKey, this.vodId, this.flag, this.episodeIndex, chapter.name);
      const info = await SourceViewModel.getPlayContentWithPrefetch(this.sourceKey, this.flag, chapter.url);
      if (info !== null && info.url.length > 0) {
        playUrl = info.url;
        headers = info.header;
      }
    }
    const normalized = await resolvePlaybackUrl(playUrl, headers);
    return { url: normalized.url, headers: normalized.headers };
  }

  private async probeContentType(url: string): Promise<string> {
    const client: http.HttpRequest = http.createHttp();
    try {
      const header: Record<string, string> = {};
      this.requestHeaders.forEach((value: string, key: string): void => {
        header[key] = value;
      });
      if (header['User-Agent'] === undefined) {
        header['User-Agent'] = 'Mozilla/5.0';
      }
      const resp: http.HttpResponse = await client.request(url, {
        method: http.RequestMethod.HEAD,
        header: header,
        connectTimeout: 4000,
        readTimeout: 6000,
        expectDataType: http.HttpDataType.STRING
      });
      const contentType: string = AudioSession.headerValue(resp.header, 'content-type');
      hilog.info(DOMAIN, TAG, 'probe contentType=%{public}s', contentType);
      return contentType;
    } catch (e) {
      hilog.info(DOMAIN, TAG, 'probe failed (not blocking): %{public}s', `${e}`);
      return '';
    } finally {
      client.destroy();
    }
  }

  private static headerValue(h: Object, name: string): string {
    if (h === null || h === undefined) return '';
    const rec: Record<string, Object> = h as Record<string, Object>;
    const lower: string = name.toLowerCase();
    for (const k of Object.keys(rec)) {
      if (k.toLowerCase() === lower) {
        const v: Object = rec[k];
        return typeof v === 'string' ? v : String(v);
      }
    }
    return '';
  }

  private static isHlsContentType(contentType: string): boolean {
    const lower: string = contentType.toLowerCase();
    for (let i: number = 0; i < HLS_CONTENT_TYPES.length; i++) {
      if (lower.indexOf(HLS_CONTENT_TYPES[i]) >= 0) return true;
    }
    return false;
  }

  private static isExpiredLinkError(msg: string): boolean {
    const lower: string = msg.toLowerCase();
    return lower.indexOf('container_err') >= 0 || lower.indexOf('unsupported format') >= 0 ||
      lower.indexOf('403') >= 0 || lower.indexOf('source error') >= 0 || lower.indexOf('io error') >= 0;
  }

  private static looksLikeDirectMedia(url: string): boolean {
    return AUDIO_EXT_RE.test(url) || url.toLowerCase().indexOf('.m3u8') >= 0;
  }

  private startPlayback(): void {
    const gen: number = ++this.generation;
    hilog.info(DOMAIN, TAG, 'startPlayback gen=%{public}d url=%{public}s', gen,
      this.mediaUrl.length > 140 ? this.mediaUrl.substring(0, 140) : this.mediaUrl);
    if (AudioSession.looksLikeDirectMedia(this.mediaUrl)) {
      this.createPlayer(gen);
      return;
    }
    this.probeContentType(this.mediaUrl).then((contentType: string): void => {
      if (gen !== this.generation || this.released) return;
      if (contentType.toLowerCase().indexOf('text/html') >= 0) {
        this._playing = false;
        this.pushLoadedInfo(false, '该地址返回的是网页而不是音频，可能源已失效或需要登录');
        return;
      }
      this.detectedContentType = contentType;
      this.createPlayer(gen);
    }).catch((): void => {
      if (gen !== this.generation || this.released) return;
      this.createPlayer(gen);
    });
  }

  /** 直链疑似签名过期时重解析一次（清掉预取缓存再取） */
  private retryWithFreshUrl(gen: number): void {
    if (this.urlRefreshed || gen !== this.generation || this.released) {
      return;
    }
    this.urlRefreshed = true;
    const chapter: AudioEpisode | undefined = this.episodes[this.episodeIndex];
    if (chapter === undefined) return;
    const beforeUrl: string = this.mediaUrl;
    this.resolveEpisode(chapter).then((resolved: ResolvedAudio): void => {
      if (gen !== this.generation || this.released) return;
      if (resolved.url.length === 0 || resolved.url === beforeUrl) {
        const msg: string = '音频地址已失效，自动刷新未获取到新地址，请返回详情页重试';
        this.observer?.onError(msg);
        this.pushLoadedInfo(false, msg);
        return;
      }
      this.mediaUrl = resolved.url;
      this.requestHeaders = resolved.headers;
      this.detectedContentType = '';
      this.startPlayback();
    }).catch((): void => {
      this.observer?.onError('音频地址已失效，重解析失败');
    });
  }

  private createPlayer(gen: number): void {
    const headers: Record<string, string> = {};
    this.requestHeaders.forEach((value: string, key: string): void => {
      headers[key] = value;
    });
    AVPlayerAudit.create('AudioSession').then((created: media.AVPlayer): Promise<void> => {
      if (gen !== this.generation || this.released) {
        return AVPlayerAudit.release('AudioSession-stale', created);
      }
      this.releasePlayerQuiet();
      this.player = created;
      this.bindPlayerEvents(created, gen);
      const src: media.MediaSource = media.createMediaSourceWithUrl(this.mediaUrl, headers);
      if (this.mediaUrl.toLowerCase().indexOf('.m3u8') >= 0
        || AudioSession.isHlsContentType(this.detectedContentType)) {
        src.setMimeType(media.AVMimeTypes.APPLICATION_M3U8);
      }
      return created.setMediaSource(src);
    }).then((): void => {
      if (gen !== this.generation || this.released) return;
      const p: media.AVPlayer | null = this.player;
      if (p !== null) {
        this.prepareAndPlay(p, gen);
      }
    }).catch((raw: ESObject): void => {
      const msg: string = `${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      if (msg.indexOf('stale player') >= 0 || gen !== this.generation || this.released) return;
      hilog.error(DOMAIN, TAG, 'create/setSource failed: %{public}s', msg);
      if (AudioSession.isExpiredLinkError(msg) && !this.urlRefreshed) {
        this.retryWithFreshUrl(gen);
        return;
      }
      this._playing = false;
      this.observer?.onError(msg);
      this.pushLoadedInfo(false, msg);
    });
  }

  private prepareAndPlay(p: media.AVPlayer, gen: number): void {
    if (gen !== this.generation) return;
    const state: string = p.state;
    if (state === 'idle') return; // 等 stateChange(initialized)
    if (state !== 'initialized' && state !== 'stopped') return;
    p.prepare().catch((raw: ESObject): void => {
      if (gen !== this.generation || this.released) return;
      const msg: string = `音频加载失败：${raw instanceof Error ? (raw as Error).message : `${raw}`}`;
      hilog.error(DOMAIN, TAG, 'prepare failed: %{public}s', msg);
      this._playing = false;
      this.prepared = false;
      this.pushLoadedInfo(false, msg);
    });
  }

  private bindPlayerEvents(p: media.AVPlayer, gen: number): void {
    p.on('stateChange', (state: string): void => {
      if (gen !== this.generation || this.released) return;
      this.notifyState(state);
      if (state === 'initialized' && !this.prepared) {
        this.prepareAndPlay(p, gen);
      }
      if (state === 'prepared') {
        this.prepared = true;
        this.duration = p.duration / 1000;
        this.notifyDuration(this.duration);
        this.restorePosition(gen);
        if (this.wantPlay) {
          void this.doPlay(p);
        } else {
          this._playing = false;
          this.notifyState('paused');
        }
        this.queueTitles().catch((): void => {});
      }
      if (state === 'playing') {
        this.setSpeed(this.speed);
        try {
          p.setVolume(this.volume);
        } catch (_e) {}
        this.setupMediaSession().catch((): void => {});
        this.syncMedia().catch((): void => {});
      }
      if (state === 'prepared') {
        // 提前建立系统 AVSession（暂停时也能在控制中心/实况窗恢复播放）
        this.setupMediaSession().catch((): void => {});
      }
      if (state === 'paused') {
        this._playing = false;
        this.persistPosition(true);
        this.syncMedia().catch((): void => {});
      }
      if (state === 'completed') {
        this._playing = false;
        this.persistPosition(true);
        this.seconds = 0;
        this.notifyTime(0);
        if (this.episodeIndex + 1 < this.episodes.length) {
          this.switchEpisode(1).catch((): void => {});
        } else {
          this.notifyState('completed');
          this.syncMedia().catch((): void => {});
        }
      }
    });
    p.on('timeUpdate', (time: number): void => {
      if (gen !== this.generation || this.released) return;
      this.seconds = time / 1000;
      this.notifyTime(this.seconds);
      this.persistPosition(false);
      this.syncMedia().catch((): void => {});
    });
    p.on('durationUpdate', (duration: number): void => {
      if (gen !== this.generation || this.released) return;
      this.duration = duration / 1000;
      this.notifyDuration(this.duration);
      this.mediaSession.updateDuration(Math.floor(duration));
    });
    p.on('error', (err: ESObject): void => {
      if (gen !== this.generation || this.released) return;
      const msg: string = err instanceof Error ? (err as Error).message : `${err}`;
      hilog.error(DOMAIN, TAG, 'player error: %{public}s', msg);
      this._playing = false;
      if (AudioSession.isExpiredLinkError(msg) && !this.urlRefreshed) {
        this.retryWithFreshUrl(gen);
        return;
      }
      this.observer?.onError(msg);
      this.pushLoadedInfo(false, msg);
      this.syncMedia().catch((): void => {});
    });
  }

  private restorePosition(gen: number): void {
    if (this.restored) return;
    this.restored = true;
    const initialMs: number = this.initialResumeMs;
    this.initialResumeMs = 0;
    const apply = (sec: number): void => {
      if (sec <= 1 || gen !== this.generation || this.released) return;
      const durSec: number = this.duration;
      if (durSec > 0 && sec >= durSec - 2) return;
      this.seekTo(sec);
    };
    if (initialMs > 1000) {
      apply(initialMs / 1000);
      return;
    }
    const savedSec: number = PreferencesUtil.getIntSync(this.posPrefKey(this.episodeIndex), 0);
    if (savedSec > 1) {
      apply(savedSec);
    }
  }

  private persistPosition(force: boolean): void {
    if (this.sourceKey.length === 0 || this.vodId.length === 0) return;
    if (this.seconds <= 0 && !force) return;
    const now: number = Date.now();
    const second: number = Math.floor(this.seconds);
    if (!force && (now - this.lastSaveAt < 5000 || second === this.lastSavedSecond)) {
      return;
    }
    this.lastSaveAt = now;
    this.lastSavedSecond = second;
    PreferencesUtil.put(this.posPrefKey(this.episodeIndex), `${second}`).catch((): void => {});
    PreferencesUtil.putInt(`audio_last_${this.sourceKey}_${this.vodId}`, this.episodeIndex).catch((): void => {});
    if (force || now - this.lastSaveHistoryAt >= 15000) {
      this.lastSaveHistoryAt = now;
      this.saveHistory().catch((): void => {});
    }
  }

  private async saveHistory(): Promise<void> {
    if (this.sourceKey.length === 0 || this.vodId.length === 0) return;
    try {
      const existing: HistoryRecord | null = await HistoryRepository.get(this.vodId, this.sourceKey);
      const key: string = `${this.flag}|${this.episodeIndex}`;
      const watched: string[] = [];
      const rawWatched: string = existing !== null ? (existing.watchedEps ?? '') : '';
      if (rawWatched.length > 0) {
        try {
          const arr = JSON.parse(rawWatched) as Object;
          if (Array.isArray(arr)) {
            for (const it of arr as Object[]) {
              if (typeof it === 'string' && it.length > 0 && watched.indexOf(it) < 0) {
                watched.push(it);
              }
            }
          }
        } catch (_e) {}
      }
      if (this.seconds * 1000 > 5000 && watched.indexOf(key) < 0) {
        watched.push(key);
      }
      const prog: Record<string, string> = {};
      const rawProg: string = existing !== null ? (existing.epProgress ?? '') : '';
      if (rawProg.length > 0) {
        try {
          const dict = JSON.parse(rawProg) as Record<string, string>;
          const ks: string[] = Object.keys(dict);
          for (const k of ks) {
            if (typeof dict[k] === 'string') prog[k] = dict[k];
          }
        } catch (_e) {}
      }
      const posMs: number = Math.floor(this.seconds * 1000);
      const durMs: number = Math.floor(this.duration * 1000);
      prog[key] = `${posMs}|${durMs}`;
      await HistoryRepository.save({
        vodId: this.vodId,
        sourceKey: this.sourceKey,
        name: this.vodName,
        pic: this.coverUrl,
        epName: this.episodeName,
        epIndex: this.episodeIndex,
        flag: this.flag,
        updateTime: Date.now(),
        duration: durMs,
        position: posMs,
        watchedEps: JSON.stringify(watched),
        epProgress: JSON.stringify(prog),
        epUrl: this.getEpUrl(),
        episodes: JSON.stringify(this.episodes),
        playerEngine: '音频播放'
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'saveHistory failed: %{public}s', `${e}`);
    }
  }

  private async queueTitles(): Promise<void> {
    if (!this.mediaSession.isActive() || this.episodes.length === 0) return;
    const titles: string[] = this.episodes.map((e: AudioEpisode): string => e.name);
    await this.mediaSession.setQueue(this.vodName, titles);
  }

  private async setupMediaSession(): Promise<void> {
    if (this.mediaSession.isActive() || this.context === null) {
      return;
    }
    const hooks: AudioMediaSessionHooks = new AudioMediaSessionHooks();
    hooks.onPlay = (): void => {
      const s: AudioSession | null = AudioSessionHolder.get();
      if (s !== null && !s.isPlaying()) s.toggle().catch((): void => {});
    };
    hooks.onPause = (): void => {
      const s: AudioSession | null = AudioSessionHolder.get();
      if (s !== null && s.isPlaying()) s.toggle().catch((): void => {});
    };
    hooks.onStop = (): void => {
      AudioSessionHolder.release();
    };
    hooks.onNext = (): void => {
      const s: AudioSession | null = AudioSessionHolder.get();
      if (s !== null) s.switchEpisode(1).catch((): void => {});
    };
    hooks.onPrevious = (): void => {
      const s: AudioSession | null = AudioSessionHolder.get();
      if (s !== null) s.switchEpisode(-1).catch((): void => {});
    };
    hooks.onFastForward = (seconds: number): void => {
      const s: AudioSession | null = AudioSessionHolder.get();
      if (s !== null) s.skipBy(seconds > 0 ? seconds : SKIP_SECONDS);
    };
    hooks.onRewind = (seconds: number): void => {
      const s: AudioSession | null = AudioSessionHolder.get();
      if (s !== null) s.skipBy(-(seconds > 0 ? seconds : SKIP_SECONDS));
    };
    const ok: boolean = await this.mediaSession.start(this.context, hooks, TAG_NAME);
    if (!ok) {
      hilog.warn(DOMAIN, TAG, '媒体会话建立失败: %{public}s', this.mediaSession.lastError());
      return;
    }
    this.lastMediaEpisode = '';
    this.lastMediaBook = '';
    this.lastMediaCover = '';
    this.lastMediaDurSec = -1;
    await this.queueTitles();
    await this.syncMedia();
  }

  private async syncMedia(): Promise<void> {
    if (!this.mediaSession.isActive()) {
      return;
    }
    const book: string = this.vodName.length > 0 ? this.vodName : '听书';
    const now: number = Date.now();
    const metaChanged: boolean = this.episodeName !== this.lastMediaEpisode
      || book !== this.lastMediaBook || this.coverUrl !== this.lastMediaCover
      || (this.duration > 0 && this.lastMediaDurSec !== Math.floor(this.duration));
    if (metaChanged && this.episodeName.length > 0) {
      this.lastMediaEpisode = this.episodeName;
      this.lastMediaBook = book;
      this.lastMediaCover = this.coverUrl;
      this.lastMediaDurSec = Math.floor(this.duration);
      const cover = await this.mediaSession.loadCover(this.coverUrl);
      await this.mediaSession.setMetadata(`audio-ep-${this.episodeIndex}`,
        book, this.episodeName, cover, Math.floor(this.duration * 1000));
      this.lastHistoryPushAt = 0;
    }
    if (metaChanged || now - this.lastHistoryPushAt >= 3000 || !this._playing) {
      this.lastHistoryPushAt = now;
      const state: AudioMediaPlaybackState = this._playing
        ? AudioMediaPlaybackState.PLAYING : AudioMediaPlaybackState.PAUSED;
      await this.mediaSession.setState(state, Math.floor(this.seconds * 1000),
        this.speed, this.episodeIndex);
    }
  }

  private releasePlayer(): void {
    this.generation++;
    this.releasePlayerQuiet();
  }

  private releasePlayerQuiet(): void {
    const p: media.AVPlayer | null = this.player;
    this.player = null;
    if (p === null) {
      return;
    }
    try {
      p.off('stateChange');
      p.off('timeUpdate');
      p.off('durationUpdate');
      p.off('error');
    } catch (_e) {}
    AVPlayerAudit.release('AudioSession', p).catch((_e: Object): void => {});
  }

  /** 用户点停止/关闭：彻底释放会话并撤掉顶部控制窗 */
  release(): void {
    if (this.released) return;
    this.released = true;
    this.bootGen++;
    this.wantPlay = false;
    this.persistPosition(true);
    this.releasePlayer();
    this.observer = null;
    this.mediaSession.destroy(TAG_NAME).catch((): void => {});
  }
}
