/**
 * 播放器统一错误态（HarmonyOS 7 分层操作规范）。
 * 主操作实心强调、次操作描边、第三操作文字链接，避免多个同级实心按钮造成选择瘫痪。
 */
import { Palette } from '../utils/ThemeManager';

@Component
export struct PlayerErrorState {
  @Prop title: string = '播放失败';
  @Prop message: string = '';
  @Prop primaryText: string = '重试';
  @Prop secondaryText: string = '搜索';
  @Prop tertiaryText: string = '';
  onPrimary: () => void = (): void => {};
  onSecondary: () => void = (): void => {};
  onTertiary: () => void = (): void => {};

  build() {
    Column({ space: 10 }) {
      Stack() {
        Text('!')
          .fontSize(24)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.media_error_text'))
      }
      .width(56)
      .height(56)
      .borderRadius(28)
      .alignContent(Alignment.Center)
      .backgroundColor($r('app.color.media_overlay'))
      .border({ width: 1, color: $r('app.color.media_error_text') })

      Text(this.title)
        .fontSize(18)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.media_text'))
        .margin({ top: 4 })

      if (this.message.length > 0) {
        Text(this.message)
          .fontSize(13)
          .fontColor($r('app.color.media_text_secondary'))
          .textAlign(TextAlign.Center)
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: 12, right: 12 })
      }

      Column({ space: 10 }) {
        Button(this.primaryText)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.font_on_brand'))
          .backgroundColor(Palette.accentFill())
          .borderRadius(24)
          .width(200)
          .height(48)
          .accessibilityRole(AccessibilityRoleType.BUTTON)
          .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
          .onClick(() => this.onPrimary())

        if (this.secondaryText.length > 0) {
          Button(this.secondaryText)
            .fontSize(16)
            .fontColor($r('app.color.media_text'))
            .backgroundColor(Color.Transparent)
            .border({ width: 1, color: $r('app.color.media_border') })
            .borderRadius(24)
            .width(200)
            .height(48)
            .accessibilityRole(AccessibilityRoleType.BUTTON)
            .stateStyles({ pressed: { opacity: 0.6 }, disabled: { opacity: 0.4 } })
            .onClick(() => this.onSecondary())
        }

        if (this.tertiaryText.length > 0) {
          Text(this.tertiaryText)
            .fontSize(14)
            .fontColor($r('app.color.media_text_secondary'))
            .height(48)
            .padding({ left: 16, right: 16 })
            .textAlign(TextAlign.Center)
            .accessibilityRole(AccessibilityRoleType.BUTTON)
            .stateStyles({ pressed: { opacity: 0.6 } })
            .onClick(() => this.onTertiary())
        }
      }
      .margin({ top: 12 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.media_background'))
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 24, right: 24 })
  }
}
