/**
 * ContentCategoryFilter —— 分类解析阶段的非视频内容过滤。
 *
 * 与宿主 HikerRule.filterVideoClasses() 同口径：
 * - 不依赖规则/源的 type 字段（部分源标为 video 仍产出小说/图片/听书分类）；
 * - 按分类名、type_id 语义剔除小说/漫画/图片/壁纸/文章等非音视频类；
 * - 听书/评书/有声/音频/音乐等可解析播放，予以保留；
 * - 明确音视频/直播语义优先保留（如「小说改编剧」「音乐MV」「听书」）；
 * - 直播规则/直播源由调用方跳过过滤，保留央视/卫视/购物等频道分类。
 */

import { SortData } from '../model/MovieSort';

const NON_VIDEO_NAME: RegExp = /小说|网文|电子书|书城|图书|书籍|书库|书架|阅读|文学|漫画|条漫|四格|连环画|绘本|画册|字帖|书法|图片|壁纸|美图|写真|图库|相册|图集|高清图|头像|表情包|表情|插画|摄影|套图|街拍|福利图|动图|闪图|段子|笑话|文案|语录|文章|资讯|科普|\b(gif|jpg|png|webp)\b/i;

const NON_VIDEO_ID: RegExp = /(?:^|[^a-z])(novel|books?|read|reader|manga|comic|pics?|pictures?|images?|photos?|wallpapers?|avatars?|emoji|gallery|article|articles|joke|txt|epub|pdf|meitu|shutu|xiezhen|xiaoshuo|manhua)(?:$|[^a-z])|(?:fq=)(comic|novel|book|pic|image|photo|wallpaper)/i;

const POSITIVE_VIDEO: RegExp = /视频|影视|影片|电影|剧|综艺|动漫|动画|纪录|直播|频道|卫视|央视|影院|片场|预告|短片|MV|追剧|看剧|大片|点播|回看|播放|舞台|演唱会|听书|评书|有声|音频|音乐|歌曲|广播|电台|播客|MP3/i;

const NON_VIDEO_RULE_TITLE: RegExp = /小说|漫画|图片|壁纸|美图|图库|阅读|书城|绘本|相册|文案|语录|段子/i;

/** 单个分类是否为非音视频/非直播类 */
export function isNonVideoCategory(name: string, id: string = ''): boolean {
  const n: string = (name ?? '').trim();
  const u: string = (id ?? '').trim().toLowerCase();
  if (POSITIVE_VIDEO.test(n)) return false;
  if (NON_VIDEO_NAME.test(n)) return true;
  return NON_VIDEO_ID.test(u);
}

/** 源名称自身即非音视频内容且无音视频语义时，隐藏其全部分类（例如「XX小说」「XX图库」） */
export function isNonVideoSourceTitle(title: string): boolean {
  const t: string = (title ?? '').trim();
  if (t.length === 0) return false;
  return NON_VIDEO_RULE_TITLE.test(t) && !POSITIVE_VIDEO.test(t);
}

/** 过滤 SortData 分类数组（保留原顺序） */
export function filterNonVideoSortList(list: SortData[], sourceTitle: string = ''): SortData[] {
  if (list.length === 0) return [];
  if (isNonVideoSourceTitle(sourceTitle)) return [];
  const out: SortData[] = [];
  for (const item of list) {
    if (item && !isNonVideoCategory(item.name, item.id)) out.push(item);
  }
  return out;
}
