/**
 * 听书顶部控制窗的应用级浮层（跨页面可见）。
 *
 * 参考 legado-harmony AudioFloatOverlay：
 * - 用 UIContext.getOverlayManager().addComponentContent 挂在主窗口 UI 树顶层，
 *   不用 windowStage.createSubWindow（真机子窗口创建失败/拖动不跟手）；
 * - 会话在就挂上、会话没了就移除（2s 轮询同步，因为后台播放时页面可能早已销毁）；
 * - 听书播放页可见时 setSuppressed(true) 抑制，避免页面完整播控之上再叠一层胶囊。
 */
import { ComponentContent, UIContext } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AudioSessionHolder } from '../playback/AudioSession';
import { audioFloatOverlayBuilder } from './AudioFloatBar';

const DOMAIN: number = 0x0001;
const TAG: string = 'AudioFloatOverlay';
const OVERLAY_INDEX: number = 100000;
const SYNC_INTERVAL_MS: number = 1500;

export class AudioFloatOverlay {
  private static uiCtx: UIContext | null = null;
  private static content: ComponentContent<ESObject> | null = null;
  private static timer: number = -1;
  private static suppressed: boolean = false;

  /** 由 EntryAbility 在窗口创建后调用一次（必须主窗口的 UIContext） */
  static attach(uiCtx: UIContext): void {
    AudioFloatOverlay.uiCtx = uiCtx;
    if (AudioFloatOverlay.timer < 0) {
      AudioFloatOverlay.timer = setInterval((): void => {
        AudioFloatOverlay.sync();
      }, SYNC_INTERVAL_MS);
    }
    AudioFloatOverlay.sync();
    hilog.info(DOMAIN, TAG, 'attach ok');
  }

  private static sync(): void {
    const alive: boolean = AudioSessionHolder.get() !== null && !AudioFloatOverlay.suppressed;
    const shown: boolean = AudioFloatOverlay.content !== null;
    if (alive && !shown) {
      AudioFloatOverlay.show();
    } else if (!alive && shown) {
      AudioFloatOverlay.hide();
    }
  }

  static show(): void {
    if (AudioFloatOverlay.content !== null) return;
    const uiCtx: UIContext | null = AudioFloatOverlay.uiCtx;
    if (uiCtx === null) return;
    try {
      const node: ComponentContent<ESObject> =
        new ComponentContent(uiCtx, wrapBuilder(audioFloatOverlayBuilder));
      uiCtx.getOverlayManager().addComponentContent(node, OVERLAY_INDEX);
      AudioFloatOverlay.content = node;
      hilog.info(DOMAIN, TAG, 'top float bar added');
    } catch (raw) {
      hilog.error(DOMAIN, TAG, 'show failed: %{public}s', JSON.stringify(raw));
    }
  }

  static hide(): void {
    const node: ComponentContent<ESObject> | null = AudioFloatOverlay.content;
    const uiCtx: UIContext | null = AudioFloatOverlay.uiCtx;
    if (node === null || uiCtx === null) return;
    AudioFloatOverlay.content = null;
    try {
      uiCtx.getOverlayManager().removeComponentContent(node);
      node.dispose();
      hilog.info(DOMAIN, TAG, 'top float bar removed');
    } catch (raw) {
      hilog.error(DOMAIN, TAG, 'hide failed: %{public}s', JSON.stringify(raw));
    }
  }

  static setSuppressed(value: boolean): void {
    AudioFloatOverlay.suppressed = value;
    AudioFloatOverlay.sync();
  }

  static isShown(): boolean {
    return AudioFloatOverlay.content !== null;
  }
}
