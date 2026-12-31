import { UIContext, promptAction, ComponentContent } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';

/**
 * 自定义说明弹窗参数。
 * 用 ComponentContent + wrapBuilder 从 Ability / 工具函数创建，不依赖页面内 CustomDialogController。
 */
/** 弹窗条目：分类抬头（【新增】/【优化】/【修复】）不编号且加粗，具体内容按顺序编号 */
export class NoticeItem {
  text: string = '';
  category: boolean = false;
  order: number = 0;

  constructor(text: string, category: boolean, order: number) {
    this.text = text;
    this.category = category;
    this.order = order;
  }
}

export class NoticeDialogParams {
  title: string = '';
  subtitle: string = '';
  items: NoticeItem[] = [];
  raw: boolean = false;
  rawText: string = '';
  /** 由 openNoticeDialog 注入：用配对 API 关闭当前弹窗（openCustomDialog ↔ closeCustomDialog） */
  onClose: () => void;
  onDone: () => void;

  constructor(title: string, subtitle: string, items: NoticeItem[],
    onClose: () => void, onDone?: () => void, raw: boolean = false, rawText: string = '') {
    this.title = title;
    this.subtitle = subtitle;
    this.items = items;
    this.raw = raw;
    this.rawText = rawText;
    this.onClose = onClose;
    this.onDone = onDone ?? ((): void => {});
  }
}

/** 通用说明弹窗内容：分类抬头加粗不编号，具体内容左对齐 + 自动编号 */
@Builder
export function NoticeDialogContent(params: NoticeDialogParams): void {
  Column({ space: 12 }) {
    Text(params.title)
      .fontSize(20)
      .fontWeight(FontWeight.Bold)
      .fontColor($r('app.color.font_primary'))
      .textAlign(TextAlign.Start)
      .width('100%')

    if (params.subtitle.length > 0) {
      Text(params.subtitle)
        .fontSize(14)
        .fontColor($r('app.color.font_secondary'))
        .textAlign(TextAlign.Start)
        .width('100%')
    }

    Scroll() {
      if (params.raw) {
        Text(params.rawText)
          .fontSize(14)
          .fontColor($r('app.color.font_primary'))
          .textAlign(TextAlign.Start)
          .lineHeight(22)
          .width('100%')
      } else {
        Column({ space: 10 }) {
          ForEach(params.items, (item: NoticeItem, index: number) => {
            if (item.category) {
              Text(item.text)
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.brand'))
                .textAlign(TextAlign.Start)
                .width('100%')
                .margin({ top: index > 0 ? 6 : 0 })
            } else {
              Row({ space: 8 }) {
                Text(item.order + '.')
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.brand'))
                  .width(26)
                  .textAlign(TextAlign.Start)
                Text(item.text)
                  .fontSize(14)
                  .fontColor($r('app.color.font_primary'))
                  .textAlign(TextAlign.Start)
                  .layoutWeight(1)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
            }
          }, (item: NoticeItem, index: number): string => index + '_' + item.text)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ right: 2 })
      }
    }
    .width('100%')
    .constraintSize({ maxHeight: 420 })
    .align(Alignment.TopStart)

    Row() {
      Blank()
      Text('知道了')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.font_on_brand'))
        .backgroundColor($r('app.color.brand_fill'))
        .borderRadius(16)
        .padding({ left: 20, right: 20, top: 10, bottom: 10 })
        .height(44)
        .onClick(() => {
          // 先通过配对 API 关闭当前弹窗，确认关闭后再打开下一个；
          // 先 onDone 会在旧弹窗未关闭时叠加新弹窗，部分机型会闪退
          params.onClose();
        })
    }
    .width('100%')
  }
  .width('100%')
  .padding(20)
  .backgroundColor($r('app.color.comp_background_card'))
  .borderRadius(20)
  .alignItems(HorizontalAlign.Start)
}

export interface NoticeLineResult {
  subtitle: string;
  lines: string[];
}

/** 分类抬头：【新增】/【优化】/【修复】等，不参与编号且加粗显示 */
function isNoticeCategory(line: string): boolean {
  return /^【[^】]+】$/.test(line.trim());
}

/** 把正文行转成弹窗条目：分类抬头不编号，具体内容连续编号 */
export function buildNoticeItems(lines: string[]): NoticeItem[] {
  const items: NoticeItem[] = [];
  let order: number = 0;
  for (let i = 0; i < lines.length; i++) {
    const text: string = lines[i];
    const category: boolean = isNoticeCategory(text);
    if (!category) { order++; }
    items.push(new NoticeItem(text, category, category ? 0 : order));
  }
  return items;
}

/** 把正文按行拆开并去掉项目符号，便于统一编号；标题行和版本抬头不编号 */
export function noticeLines(body: string, title: string): NoticeLineResult {
  const lines: string[] = [];
  const raw: string[] = body.split('\n');
  for (let i = 0; i < raw.length; i++) {
    const original: string = raw[i].trim();
    if (original.length === 0 || original === title) continue;
    if (/^\d+\.\d+\.\d+\s*更新内容/.test(original)) {
      // 版本抬头作为副标题单独展示，不参与编号
      continue;
    }
    const cleaned: string = original.replace(/^[·•*\-]\s*/, '').replace(/^\d+[.、)]\s*/, '');
    if (cleaned.length > 0) lines.push(cleaned);
  }
  const result: NoticeLineResult = { subtitle: '', lines: lines };
  return result;
}

/**
 * 显示自定义说明弹窗；onDone 在关闭完成后触发，用于串联「版权声明 → 版本更新」。
 * 使用官方 openCustomDialog(content) / closeCustomDialog(content) 配对关闭，
 * 避免 DialogController.close() 在快速关闭场景静默失败导致弹窗残留；
 * 打开失败时也会触发 onDone，保证串联流程不卡死。
 */
export async function openNoticeDialog(uiContext: UIContext, title: string, body: string,
  onDone?: () => void, raw: boolean = false): Promise<void> {
  let closing: boolean = false;
  let finished: boolean = false;
  let content: ComponentContent<NoticeDialogParams> | null = null;
  const finish = (): void => {
    if (finished) return;
    finished = true;
    if (onDone) onDone();
  };
  const close = async (): Promise<void> => {
    if (closing) return;
    closing = true;
    const node: ComponentContent<NoticeDialogParams> | null = content;
    if (node !== null) {
      try {
        await uiContext.getPromptAction().closeCustomDialog(node);
      } catch (_e) {
        // 弹窗未成功打开或已关闭时 close 可能抛错，忽略
      }
      try { node.dispose(); } catch (_e) {}
      content = null;
    }
    finish();
  };
  try {
    const subtitle: string = /^\d+\.\d+\.\d+\s*更新内容/m.test(body)
      ? (body.split('\n').find((l: string): boolean => /更新内容/.test(l)) ?? '').trim()
      : '';
    const parsed = noticeLines(body, title);
    const params: NoticeDialogParams =
      new NoticeDialogParams(title, subtitle, buildNoticeItems(parsed.lines),
        (): void => { close().catch((_e: Error): void => { finish(); }); }, onDone, raw, body);
    content = new ComponentContent<NoticeDialogParams>(uiContext, wrapBuilder(NoticeDialogContent), params);
    const options: promptAction.BaseDialogOptions = { autoCancel: false };
    await uiContext.getPromptAction().openCustomDialog(content, options);
  } catch (e) {
    hilog.warn(0x0001, 'NoticeDialog', 'open notice dialog failed: %{public}s', String(e));
    const node: ComponentContent<NoticeDialogParams> | null = content;
    content = null;
    if (node !== null) {
      try { node.dispose(); } catch (_e) {}
    }
    // 打开失败必须放行后续串联流程，否则版权声明已落标记但版本更新永远丢失
    finish();
  }
}
