import { VodSeries } from '../model/Movie';

/**
 * 剧集列表数据源（LazyForEach 用）。
 *
 * 两个必须做对的点（HarmonyOS 7 规范）：
 *   1. getData 越界返回可构造兜底对象 —— 数据收缩那一帧，框架仍会按旧索引取一次
 *   2. 每次数据变化必须 setData（内部发 onDataReloaded）—— 原地改 @State 字段
 *      LazyForEach 不会自己刷新，漏掉会出现"界面不更新"
 */
const EMPTY_SERIES: VodSeries = { name: '', url: '', selected: false };

export class SeriesDataSource implements IDataSource {
  private items: VodSeries[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): VodSeries {
    if (index < 0 || index >= this.items.length) return EMPTY_SERIES;
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const idx: number = this.listeners.indexOf(listener);
    if (idx >= 0) {
      this.listeners.splice(idx, 1);
    }
  }

  setData(items: VodSeries[]): void {
    this.items = items;
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }
}
