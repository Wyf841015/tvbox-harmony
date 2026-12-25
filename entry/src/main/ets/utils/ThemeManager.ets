/**
 * 主题管理 - 深色/浅色/跟随系统
 * 用鸿蒙 ApplicationContext.setColorMode 切换，并用 AppStorage 广播当前是否深色。
 * 页面用 @StorageProp('isDarkMode') 响应式取色。
 */
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { PreferencesUtil } from './PreferencesUtil';

export type ThemeMode = 'system' | 'light' | 'dark';
export const THEME_KEY: string = 'app_theme_mode';

export class ThemeManager {
  /** 读取已保存的主题模式（默认跟随系统） */
  static getSavedMode(): ThemeMode {
    const v: string = PreferencesUtil.getSync(THEME_KEY, 'system');
    if (v === 'light' || v === 'dark') { return v; }
    return 'system';
  }

  static modeToColorMode(mode: ThemeMode): number {
    if (mode === 'light') { return ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT; }
    if (mode === 'dark') { return ConfigurationConstant.ColorMode.COLOR_MODE_DARK; }
    return ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
  }

  static modeLabel(mode: ThemeMode): string {
    if (mode === 'light') { return '浅色'; }
    if (mode === 'dark') { return '深色'; }
    return '跟随系统';
  }

  /** 应用主题模式：切换系统 colorMode 并持久化 */
  static async applyMode(ctx: common.UIAbilityContext, mode: ThemeMode): Promise<void> {
    try {
      ctx.getApplicationContext().setColorMode(ThemeManager.modeToColorMode(mode));
    } catch (e) {
    }
    await PreferencesUtil.put(THEME_KEY, mode);
  }

  /** 依据系统配置刷新 AppStorage 的 isDarkMode 标记 */
  static refreshIsDark(colorMode: number): void {
    const isDark: boolean = colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppStorage.setOrCreate('isDarkMode', isDark);
  }
}

/**
 * 语义化配色 —— 全部走 color token，深浅色由系统 colorMode 自动切换。
 *
 * 改造说明（HarmonyOS 7 规范）：以前这里返回硬编码色值、靠 isDark 三元切换，
 * 现在返回 app.color.* 资源引用，base/dark 两套同名 key，系统自动取。
 * isDark 参数保留是为了不动 316 个调用点，方法内部已不再需要它。
 */
export class Palette {
  /** 旧接口保留（个别地方还要拼字符串） */
  static pick(isDark: boolean, dark: string, light: string): string {
    return isDark ? dark : light;
  }
  /** 页面主背景 */
  static bg(isDark: boolean): Resource { return $r('app.color.background_primary'); }
  /** 卡片/面板背景 */
  static surface(isDark: boolean): Resource { return $r('app.color.comp_background_card'); }
  /** 卡片描边 */
  static border(isDark: boolean): Resource { return $r('app.color.border_divider'); }
  /** 主文字 */
  static textPrimary(isDark: boolean): Resource { return $r('app.color.font_primary'); }
  /** 次要文字 */
  static textSecondary(isDark: boolean): Resource { return $r('app.color.font_secondary'); }
  /** 更弱文字/箭头 */
  static textTertiary(isDark: boolean): Resource { return $r('app.color.font_tertiary'); }
  /** 强调色（品牌蓝，规范 brand，用于文字/图标/指示条） */
  static accent(): Resource { return $r('app.color.brand'); }
  /** 实心强调底色（与 font_on_brand 白字配对，满足 WCAG AA 4.5:1） */
  static accentFill(): Resource { return $r('app.color.brand_fill'); }
  /** 顶部栏背景 */
  static topBar(isDark: boolean): Resource { return $r('app.color.top_bar'); }
  /** 悬浮玻璃背景 */
  static glass(isDark: boolean): Resource { return $r('app.color.glass'); }
  /** 悬浮玻璃描边 */
  static glassBorder(isDark: boolean): Resource { return $r('app.color.glass_border'); }
}
