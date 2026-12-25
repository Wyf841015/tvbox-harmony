/**
 * PlayerGestureHint - 播放器手势引导（首次进入时一次性提示）
 *
 * 仅展示一次轻量 Toast，不拦截播放流程、不改变任何默认手势行为。
 */
import { promptAction } from '@kit.ArkUI';
import { PreferencesUtil } from './PreferencesUtil';

const HINT_KEY: string = 'player_gesture_hint_shown';

export function showPlayerGestureHintOnce(): void {
  try {
    if (PreferencesUtil.getBoolSync(HINT_KEY, false)) {
      return;
    }
    PreferencesUtil.putBool(HINT_KEY, true).catch((): void => {});
    promptAction.showToast({
      message: '左右滑动快进/快退 · 上下滑动调亮度/音量 · 双击暂停/播放',
      duration: 3200
    });
  } catch (_e) {}
}
