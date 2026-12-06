/**
 * 颜色字符串常量 —— 只给「类型只接受 string / string|number|Color」的 ArkUI API 用。
 *
 * 为什么还需要硬编码字符串：
 *   系统栏（statusBarColor / navigationBarColor）与 Slider（normalColor / activeColor）
 *   的类型不接受 Resource，所以不能走 $r('app.color.*')。这些值集中在**本文件**
 *   一处管理，业务代码只引用具名常量，不允许再散落字面量。
 *
 * 设计规范对齐：值与 color.json 的 brand / transparent / font_primary 保持一致。
 */
export class ColorHex {
  static readonly transparent: string = '#00000000';
  static readonly white: string = '#FFFFFF';
  static readonly black: string = '#000000';
  /** brand 浅色（color.json: brand light） */
  static readonly brand: string = '#FF0A59F7';
  /** brand 深色（color.json: brand dark） */
  static readonly brandDark: string = '#FF317AF7';
}
