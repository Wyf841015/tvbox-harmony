/**
 * PlayerEngineSwitch - 播放器右上角播放内核切换按钮
 *
 * 替代原先只读的内核文字标识，与 DanmakuToggle / OrientationToggle 同款按钮风格；
 * 点击弹出内核选择框，确认后写回 player_engine 偏好并触发当前播放页即时切换。
 */
import { promptAction } from '@kit.ArkUI';
import { ENGINE_OPTIONS } from '../playback/PlayerEngineRouter';

interface EngineDialogButton {
  text: string;
  color: string | Resource;
}

@Component
export struct PlayerEngineSwitch {
  @Prop current: string = '';
  @Prop options: string[] = ENGINE_OPTIONS;
  @Prop marginLeft: boolean = false;
  @State private dialogShowing: boolean = false;
  onSelect: (engine: string) => void = (): void => {};

  private shortLabel(): string {
    if (this.current.indexOf('mpv') >= 0) return 'mpv';
    if (this.current.indexOf('ijk') >= 0) return 'ijk';
    return '系统';
  }

  private choose(): void {
    if (this.dialogShowing) { return; }
    this.dialogShowing = true;
    const opts: string[] = this.options.length > 0 ? this.options : ENGINE_OPTIONS;
    const buttons: EngineDialogButton[] = [];
    for (const item of opts) {
      buttons.push({ text: item, color: $r('app.color.dialog_action_primary') });
    }
    buttons.push({ text: '取消', color: $r('app.color.dialog_action_secondary') });
    promptAction.showDialog({
      title: '切换播放内核',
      message: '切换后将使用所选内核继续播放当前内容',
      buttons: buttons
    }).then((r): void => {
      this.dialogShowing = false;
      if (r.index < 0 || r.index >= opts.length) return;
      const chosen: string = opts[r.index];
      // 先给出即时反馈并让选择菜单关闭，再执行可能耗时的页面切换，避免用户误以为点击无效反复点击
      promptAction.showToast({ message: '正在切换到 ' + chosen + '…', duration: 1200 });
      setTimeout((): void => {
        this.onSelect(chosen);
      }, 80);
    }).catch((): void => {
      this.dialogShowing = false;
    });
  }

  build() {
    Stack() {
      Text(this.shortLabel())
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.media_text'))
    }
    .width(40)
    .height(32)
    .borderRadius(16)
    .alignContent(Alignment.Center)
    .backgroundColor($r('app.color.media_overlay'))
    .border({ width: 1, color: $r('app.color.media_border_light') })
    .responseRegion({ x: -4, y: -8, width: 48, height: 48 })
    .accessibilityDescription('切换播放内核，当前：' + this.current)
    .accessibilityRole(AccessibilityRoleType.BUTTON)
    .hitTestBehavior(HitTestMode.Block)
    .clickEffect({ level: ClickEffectLevel.LIGHT })
    .onClick(() => { this.choose(); })
    .margin(this.marginLeft ? { left: 8 } : { right: 8 })
  }
}
