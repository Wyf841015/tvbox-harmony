/**
 * DanmakuToggle - 播放器右上角弹幕开关
 *
 * 与 OrientationToggle / AVCastPicker 保持一致的图标按钮风格：
 * 32×32vp 圆形图标、48×48vp 命中热区、开启态强调色填充。
 */
import { Palette } from '../utils/ThemeManager';

@Component
export struct DanmakuToggle {
  @Prop isOn: boolean = false;
  @Prop marginLeft: boolean = false;
  onToggle: () => void = (): void => {};

  build() {
    Stack() {
      Text('弹')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.isOn ? $r('app.color.font_on_brand') : $r('app.color.media_text'))
    }
    .width(32)
    .height(32)
    .borderRadius(16)
    .alignContent(Alignment.Center)
    .backgroundColor(this.isOn ? Palette.accentFill() : $r('app.color.media_overlay'))
    .border({ width: 1, color: this.isOn ? Palette.accent() : $r('app.color.media_border_light') })
    .responseRegion({ x: -8, y: -8, width: 48, height: 48 })
    .accessibilityDescription(this.isOn ? '关闭弹幕' : '开启弹幕')
    .accessibilityRole(AccessibilityRoleType.BUTTON)
    .hitTestBehavior(HitTestMode.Block)
    .clickEffect({ level: ClickEffectLevel.LIGHT })
    .onClick(() => { this.onToggle(); })
    .margin(this.marginLeft ? { left: 8 } : { right: 8 })
  }
}
