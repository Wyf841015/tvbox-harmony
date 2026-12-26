/**
 * HikerLiveProvider —— 海阔直播规则（type=live）到直播频道列表的桥接。
 *
 * 设计要点：
 * - 仅消费本地已导入/内置的海阔 live 规则，绝不写回 config_json、不占用影视线路；
 * - 频道 URL 采用 hikerlive://<ruleKey>|<encodedVodId> 伪地址，避免把有时效的 m3u8
 *   缓存在频道列表里过期失效；点击频道时再由 JvmSpider.playerContent 动态换取真实直链；
 * - 规则解析失败只降级跳过该规则，不影响普通 M3U/TXT/JSON 直播源。
 */
import { LiveChannelGroup, LiveChannelItem } from '../model/LiveChannel';
import { JvmSpider } from './JvmSpider';
import { PlayInfo } from '../model/Movie';
import {
  buildHikerSourceBeanByKey,
  ensureBuiltinLiveRule,
  loadLiveHikerEntries
} from '../utils/HikerRuleStore';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0001;
const TAG: string = 'HikerLive';
export const HIKER_LIVE_URL_PREFIX: string = 'hikerlive://';

const MAX_LIVE_RULES: number = 4;
const MAX_LIVE_CLASSES: number = 12;
const MAX_CHANNELS_PER_GROUP: number = 80;

export interface HikerLiveResolved {
  url: string;
  header: Map<string, string>;
}

interface HikerLivePseudo {
  key: string;
  vodId: string;
}

/** 是否为海阔直播伪播放地址 */
export function isHikerLiveUrl(url: string): boolean {
  return url.startsWith(HIKER_LIVE_URL_PREFIX);
}

function makePseudoUrl(key: string, vodId: string): string {
  return HIKER_LIVE_URL_PREFIX + key + '|' + encodeURIComponent(vodId);
}

function parsePseudoUrl(url: string): HikerLivePseudo | null {
  if (!isHikerLiveUrl(url)) return null;
  const body: string = url.substring(HIKER_LIVE_URL_PREFIX.length);
  const sep: number = body.indexOf('|');
  if (sep <= 0 || sep >= body.length - 1) return null;
  const key: string = body.substring(0, sep);
  let vodId: string = '';
  try {
    vodId = decodeURIComponent(body.substring(sep + 1));
  } catch (_e) {
    vodId = body.substring(sep + 1);
  }
  if (key.length === 0 || vodId.length === 0) return null;
  return { key: key, vodId: vodId };
}

function asRecord(obj: Object | undefined): Record<string, Object> | null {
  if (obj === null || obj === undefined || typeof obj !== 'object' || Array.isArray(obj)) return null;
  return obj as Record<string, Object>;
}

function asArray(obj: Object | undefined): Object[] {
  if (obj !== undefined && Array.isArray(obj)) return obj as Object[];
  return [];
}

function strOf(rec: Record<string, Object>, key: string): string {
  const v: Object | undefined = rec[key];
  return v !== undefined && v !== null ? String(v).trim() : '';
}

function buildSpider(key: string): JvmSpider | null {
  const bean = buildHikerSourceBeanByKey(key);
  if (bean === null) return null;
  const spider: JvmSpider = new JvmSpider();
  spider.init(bean);
  return spider;
}

function appendItems(group: LiveChannelGroup, items: Object[], key: string,
  startChannelIndex: number, startChannelNum: number): void {
  for (const item of items) {
    if (group.liveChannelItems.length >= MAX_CHANNELS_PER_GROUP) break;
    const rec: Record<string, Object> | null = asRecord(item);
    if (rec === null) continue;
    const name: string = strOf(rec, 'vod_name');
    const vodId: string = strOf(rec, 'vod_id');
    if (name.length === 0 || vodId.length === 0) continue;
    const ch: LiveChannelItem = new LiveChannelItem();
    ch.channelIndex = startChannelIndex + group.liveChannelItems.length;
    ch.channelNum = startChannelNum + group.liveChannelItems.length;
    ch.channelName = name;
    ch.channelLogo = strOf(rec, 'vod_pic');
    ch.channelUrls = [makePseudoUrl(key, vodId)];
    ch.channelSourceNames = ['聚合线路'];
    ch.sourceIndex = 0;
    ch.sourceNum = 1;
    group.liveChannelItems.push(ch);
  }
}

/**
 * 加载全部启用的海阔直播规则并转换为 LiveChannelGroup 数组。
 * startGroupIndex / startChannelIndex / startChannelNum 用于追加到现有列表后连续编号。
 */
export async function loadHikerLiveGroups(startGroupIndex: number = 0,
  startChannelIndex: number = 0, startChannelNum: number = 0): Promise<LiveChannelGroup[]> {
  const result: LiveChannelGroup[] = [];
  try {
    ensureBuiltinLiveRule();
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'ensureBuiltinLiveRule failed: %{public}s', JSON.stringify(e));
  }
  const entries = loadLiveHikerEntries();
  if (entries.length === 0) return result;
  const limit: number = Math.min(entries.length, MAX_LIVE_RULES);
  let groupIdx: number = startGroupIndex;
  let channelIdx: number = startChannelIndex;
  let channelNum: number = startChannelNum;
  for (let i: number = 0; i < limit; i++) {
    const entry = entries[i];
    const spider: JvmSpider | null = buildSpider(entry.key);
    if (spider === null) continue;
    try {
      const homeRaw: string = await spider.homeContent(false);
      const homeObj: Record<string, Object> | null = asRecord(JSON.parse(homeRaw) as Object);
      if (homeObj === null) continue;
      const classes: Object[] = asArray(homeObj['class']);
      const homeList: Object[] = asArray(homeObj['list']);
      if (classes.length === 0) {
        if (homeList.length > 0) {
          const g: LiveChannelGroup = new LiveChannelGroup();
          g.groupIndex = groupIdx++;
          g.groupName = entry.name;
          appendItems(g, homeList, entry.key, channelIdx, channelNum);
          if (g.liveChannelItems.length > 0) {
            channelIdx += g.liveChannelItems.length;
            channelNum += g.liveChannelItems.length;
            result.push(g);
          }
        }
        continue;
      }
      const classLimit: number = Math.min(classes.length, MAX_LIVE_CLASSES);
      for (let c: number = 0; c < classLimit; c++) {
        const clsRec: Record<string, Object> | null = asRecord(classes[c]);
        if (clsRec === null) continue;
        const tid: string = strOf(clsRec, 'type_id');
        const typeName: string = strOf(clsRec, 'type_name');
        if (tid.length === 0) continue;
        const extend: Map<string, string> = new Map<string, string>();
        extend.set('cateId', tid);
        let list: Object[] = [];
        try {
          const catRaw: string = await spider.categoryContent(tid, 1, extend);
          const catObj: Record<string, Object> | null = asRecord(JSON.parse(catRaw) as Object);
          if (catObj !== null) list = asArray(catObj['list']);
        } catch (e) {
          hilog.warn(DOMAIN, TAG, 'category failed key=%{public}s tid=%{public}s: %{public}s',
            entry.key, tid, JSON.stringify(e));
        }
        if (list.length === 0) continue;
        const g: LiveChannelGroup = new LiveChannelGroup();
        g.groupIndex = groupIdx++;
        g.groupName = typeName.length > 0 ? entry.name + '·' + typeName : entry.name;
        appendItems(g, list, entry.key, channelIdx, channelNum);
        if (g.liveChannelItems.length > 0) {
          channelIdx += g.liveChannelItems.length;
          channelNum += g.liveChannelItems.length;
          result.push(g);
        }
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'load live rule failed key=%{public}s: %{public}s',
        entry.key, JSON.stringify(e));
    } finally {
      spider.destroy();
    }
  }
  return result;
}

/** 把海阔直播伪地址解析成真实播放直链与请求头 */
export async function resolveHikerLiveUrl(url: string): Promise<HikerLiveResolved> {
  const parsed = parsePseudoUrl(url);
  if (parsed === null) throw new Error('无效的聚合直播地址');
  const spider: JvmSpider | null = buildSpider(parsed.key);
  if (spider === null) throw new Error('聚合直播规则不存在：' + parsed.key);
  try {
    const info: PlayInfo | null = await spider.playerContent('', parsed.vodId);
    if (info === null || info.url.length === 0) throw new Error('聚合直播未解析出播放地址');
    if (isHikerLiveUrl(info.url)) throw new Error('聚合直播播放地址未展开');
    return { url: info.url, header: info.header };
  } finally {
    spider.destroy();
  }
}
