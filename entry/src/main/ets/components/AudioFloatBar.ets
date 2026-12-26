/**
 * 听书顶部控制窗（悬浮胶囊，应用级浮层承载）。
 *
 * 参考 legado-harmony AudioFloatBar：
 * - 收起态：52×52 圆形封面；展开态：封面 + 播放暂停 / 上一章 / 下一章 / 快退15s / 快进15s / 关闭；
 * - 展开/收起用 curves.springMotion 弹簧过渡；支持单指拖动并钳制在屏幕内；
 * - 单击封面回到听书播放页，右侧箭头按钮展开/收起播控条；拖动结束不误触点击；
 * - 状态直接从 AudioSessionHolder 读取（1.5s 对齐一次），播放页可见时由 Overlay 抑制不显示。
 */
import { curves, display } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AudioSessionHolder, AudioSession } from '../playback/AudioSession';

const TAG: string = 'AudioFloatBar';
const CAPSULE_H: number = 52;
const COVER_SIZE: number = 38;
const BTN_SIZE: number = 32;
const CLOSE_SIZE: number = 26;
const EXPAND_BTN: number = 28;
const GAP: number = 5;
const PAD: number = 7;
const COLLAPSED_W: number = PAD + COVER_SIZE + GAP + EXPAND_BTN + PAD;
const EXPANDED_W: number = PAD + COVER_SIZE + GAP * 7 + BTN_SIZE * 5 + CLOSE_SIZE + EXPAND_BTN + PAD;
const SKIP_SECONDS: number = 15;
const ANIM_MS: number = 320;
const SYNC_INTERVAL_MS: number = 1200;
const ROTATE_TICK_MS: number = 50;
const ROTATE_STEP_DEG: number = 3;
const KEY_APP_FOREGROUND: string = 'appForeground';

@Component
export struct AudioFloatBar {
  @State private playing: boolean = false;
  @State private expanded: boolean = false;
  @State private coverScale: number = 1.0;
  @State private coverAngle: number = 0;
  @State private coverUrl: string = '';
  @State private bookName: string = '';
  @State private chapterName: string = '';
  @Prop topSafeVp: number = 0;

  @StorageProp(KEY_APP_FOREGROUND) @Watch('onForegroundChange') private appForeground: boolean = true;

  @State private dragDx: number = 0;
  @State private dragDy: number = 0;
  private baseDx: number = 0;
  private baseDy: number = 0;
  private limitX: number = -1;
  private movedResetTimer: number = -1;
  private moved: boolean = false;
  private syncTimer: number = -1;
  private rotateTimer: number = -1;

  aboutToAppear(): void {
    this.syncSession();
    this.syncTimer = setInterval((): void => {
      this.syncSession();
    }, SYNC_INTERVAL_MS);
  }

  aboutToDisappear(): void {
    if (this.syncTimer >= 0) {
      clearInterval(this.syncTimer);
      this.syncTimer = -1;
    }
    if (this.movedResetTimer >= 0) {
      clearTimeout(this.movedResetTimer);
      this.movedResetTimer = -1;
    }
    this.stopRotation();
  }

  private session(): AudioSession | null {
    return AudioSessionHolder.get();
  }

  private syncSession(): void {
    const s: AudioSession | null = this.session();
    if (s !== null) {
      this.playing = s.isPlaying();
      this.coverUrl = s.getCoverUrl();
      this.bookName = s.getVodName();
      this.chapterName = s.getEpisodeName();
    } else {
      this.playing = false;
    }
    this.applyRotation();
  }

  private toggleExpanded(): void {
    this.getUIContext().animateTo({
      duration: ANIM_MS,
      curve: curves.springMotion(0.5, 0.7, 0.6)
    }, (): void => {
      this.expanded = !this.expanded;
      this.coverScale = this.expanded ? 1.06 : 1.0;
      // 展开/收起改变自身宽度后重算水平边界，避免已经贴边的胶囊被裁切
      this.limitX = -1;
    });
  }

  private dragLimitX(): number {
    if (this.limitX > 0) return this.limitX;
    let screenVp: number = 360;
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      screenVp = px2vp(d.width);
    } catch (_e) {}
    const selfW: number = this.expanded ? EXPANDED_W : COLLAPSED_W;
    this.limitX = Math.max(20, (screenVp - selfW) / 2 - 8);
    return this.limitX;
  }

  private startRotation(): void {
    if (this.rotateTimer >= 0) return;
    this.rotateTimer = setInterval((): void => {
      this.coverAngle = (this.coverAngle + ROTATE_STEP_DEG) % 360;
    }, ROTATE_TICK_MS);
  }

  private stopRotation(): void {
    if (this.rotateTimer >= 0) {
      clearInterval(this.rotateTimer);
      this.rotateTimer = -1;
    }
  }

  private onForegroundChange(): void {
    this.applyRotation();
  }

  private applyRotation(): void {
    if (this.playing && this.appForeground) {
      this.startRotation();
    } else {
      this.stopRotation();
    }
  }

  /** 回到听书播放页（必须带会话当前章节索引，避免回跳成第 1 集） */
  private openPlayer(): void {
    const s: AudioSession | null = this.session();
    if (s === null) return;
    this.expanded = false;
    this.getUIContext().getRouter().pushUrl({
      url: 'pages/AudioPlayerPage',
      params: {
        vodId: s.getVodId(),
        sourceKey: s.getSourceKey(),
        name: s.getVodName(),
        flag: s.getFlag(),
        epIndex: s.getEpisodeIndex(),
        epName: s.getEpisodeName(),
        epUrl: s.getEpUrl(),
        pic: s.getCoverUrl(),
        resumeMs: 0
      }
    }).catch((e: Object): void => {
      hilog.error(0x0001, TAG, 'openPlayer failed: %{public}s', JSON.stringify(e));
    });
  }

  private onToggle(): void {
    const s: AudioSession | null = this.session();
    if (s === null) return;
    this.playing = !this.playing;
    s.toggle().then((): void => {
      this.syncSession();
    }).catch((): void => {
      this.syncSession();
    });
  }

  private onChapter(delta: number): void {
    const s: AudioSession | null = this.session();
    if (s !== null) s.switchEpisode(delta).catch((): void => {});
  }

  private onSkip(forward: boolean): void {
    const s: AudioSession | null = this.session();
    if (s !== null) s.skipBy(forward ? SKIP_SECONDS : -SKIP_SECONDS);
  }

  private onStop(): void {
    AudioSessionHolder.release();
  }

  @Builder
  private controlButton(icon: Resource, desc: string, action: () => void) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(icon)
        .fontSize(16)
        .fontColor([$r('app.color.font_primary')])
    }
    .width(BTN_SIZE)
    .height(BTN_SIZE)
    .backgroundColor($r('app.color.comp_background_chip'))
    .accessibilityDescription(desc)
    .stateStyles({ pressed: { opacity: 0.55 }, disabled: { opacity: 0.4 } })
    .onClick((): void => {
      action();
    })
  }

  build() {
    Row({ space: GAP }) {
      // ── 封面：单击展开/收起，双击回听书播放页 ──
      Stack() {
        if (this.coverUrl.length > 0) {
          Image(this.coverUrl)
            .width(COVER_SIZE)
            .height(COVER_SIZE)
            .borderRadius(COVER_SIZE / 2)
            .objectFit(ImageFit.Cover)
            .draggable(false)
        } else {
          SymbolGlyph($r('sys.symbol.headphones'))
            .fontSize(20)
            .fontColor([$r('app.color.brand')])
        }
      }
      .width(COVER_SIZE)
      .height(COVER_SIZE)
      .borderRadius(COVER_SIZE / 2)
      .backgroundColor($r('app.color.brand_container'))
      .clip(true)
      .scale({ x: this.coverScale, y: this.coverScale })
      .rotate({ angle: this.coverAngle })
      .margin({ left: PAD })
      .accessibilityDescription('返回听书播放页')
      .onClick((): void => {
        if (this.moved) return;
        this.openPlayer();
      })

      // ── 展开态：5 个播控键 + 弱化关闭（播放键内联避免 @Builder 参数按值冻结） ──
      if (this.expanded) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph(this.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
            .fontSize(17)
            .fontColor([$r('app.color.font_on_brand')])
        }
        .width(BTN_SIZE)
        .height(BTN_SIZE)
        .backgroundColor($r('app.color.brand_fill'))
        .accessibilityDescription(this.playing ? '暂停听书' : '继续听书')
        .stateStyles({ pressed: { opacity: 0.55 }, disabled: { opacity: 0.4 } })
        .onClick((): void => {
          this.onToggle();
        })

        this.controlButton($r('sys.symbol.backward_end_fill'), '上一集', (): void => {
          this.onChapter(-1);
        })
        this.controlButton($r('sys.symbol.gobackward_15'), '快退15秒', (): void => {
          this.onSkip(false);
        })
        this.controlButton($r('sys.symbol.goforward_15'), '快进15秒', (): void => {
          this.onSkip(true);
        })
        this.controlButton($r('sys.symbol.forward_end_fill'), '下一集', (): void => {
          this.onChapter(1);
        })

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(14)
            .fontColor([$r('app.color.font_secondary')])
        }
        .width(CLOSE_SIZE)
        .height(CLOSE_SIZE)
        .backgroundColor(Color.Transparent)
        .accessibilityDescription('停止听书并关闭控制窗')
        .stateStyles({ pressed: { opacity: 0.55 }, disabled: { opacity: 0.4 } })
        .onClick((): void => {
          this.onStop();
        })
      }

      // ── 显式展开/收起按钮：避免用户想回播放页却误触成展开 ──
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph(this.expanded ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
          .fontSize(15)
          .fontColor([$r('app.color.font_secondary')])
      }
      .width(EXPAND_BTN)
      .height(EXPAND_BTN)
      .backgroundColor($r('app.color.comp_background_chip'))
      .margin({ right: PAD })
      .accessibilityDescription(this.expanded ? '收起听书控制条' : '展开听书控制条')
      .stateStyles({ pressed: { opacity: 0.55 } })
      .onClick((): void => {
        this.toggleExpanded();
      })
    }
    .width(this.expanded ? EXPANDED_W : COLLAPSED_W)
    .height(CAPSULE_H)
    .borderRadius(CAPSULE_H / 2)
    .backgroundColor($r('app.color.comp_background_card'))
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
    .border({ width: 1, color: $r('app.color.glass_border') })
    .shadow({ radius: 12, color: '#1F000000', offsetX: 0, offsetY: 3 })
    .margin({ top: this.topSafeVp + 8 })
    .offset({ x: this.dragDx, y: this.dragDy })
    .gesture(
      PanGesture({ fingers: 1, distance: 6 })
        .onActionStart((): void => {
          this.baseDx = this.dragDx;
          this.baseDy = this.dragDy;
          this.moved = false;
        })
        .onActionUpdate((event: GestureEvent): void => {
          const lx: number = this.dragLimitX();
          let screenHvp: number = 780;
          try {
            screenHvp = px2vp(display.getDefaultDisplaySync().height);
          } catch (_e) {}
          const topMargin: number = this.topSafeVp + 8;
          const minDy: number = -Math.max(0, topMargin - 6);
          const maxDy: number = Math.max(minDy + 40, screenHvp - topMargin - CAPSULE_H - 24);
          this.dragDx = Math.max(-lx, Math.min(lx, this.baseDx + event.offsetX));
          this.dragDy = Math.max(minDy, Math.min(maxDy, this.baseDy + event.offsetY));
          if (Math.abs(event.offsetX) > 4 || Math.abs(event.offsetY) > 4) {
            this.moved = true;
          }
        })
        .onActionEnd((): void => {
          if (this.movedResetTimer >= 0) clearTimeout(this.movedResetTimer);
          this.movedResetTimer = setTimeout((): void => {
            this.movedResetTimer = -1;
            this.moved = false;
          }, 120);
        })
    )
  }
}

/**
 * 顶部控制窗的全局 Builder：包一层全屏 Stack 固定在顶部居中（OverlayManager 默认居中节点）。
 * 外层 hitTestBehavior(Transparent) 保证不挡住页面的按钮与手势。
 */
@Builder
export function audioFloatOverlayBuilder(): void {
  Stack({ alignContent: Alignment.Top }) {
    AudioFloatBar({ topSafeVp: AppStorage.get<number>('SAFE_TOP') ?? 0 })
  }
  .width('100%')
  .height('100%')
  .hitTestBehavior(HitTestMode.Transparent)
}
