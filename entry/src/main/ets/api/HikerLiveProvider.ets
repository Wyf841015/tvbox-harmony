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
import http from '@ohos.net.http';

const DOMAIN: number = 0x0001;
const TAG: string = 'HikerLive';
export const HIKER_LIVE_URL_PREFIX: string = 'hikerlive://';

const MAX_LIVE_RULES: number = 4;
const MAX_LIVE_CLASSES: number = 12;
const MAX_CHANNELS_PER_GROUP: number = 80;
const MAX_JSON_API_BYTES: number = 2 * 1024 * 1024;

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
      let catChannelTotal: number = 0;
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
          catChannelTotal += g.liveChannelItems.length;
          result.push(g);
        }
      }
      // 分类列表为空或全部分类请求均无频道时，回退使用首页 list（部分直播规则把频道全放首页）
      if (catChannelTotal === 0 && homeList.length > 0) {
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
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'load live rule failed key=%{public}s: %{public}s',
        entry.key, JSON.stringify(e));
    } finally {
      spider.destroy();
    }
  }
  return result;
}

/** 可交给播放器直接播放的媒体地址（含 video:// 嗅探路由，需再由宿主展开） */
function isDirectLiveMediaUrl(url: string): boolean {
  const s: string = url.trim();
  if (/^(rtmp|rtsp|video):\/\//i.test(s)) return true;
  if (!/^https?:\/\//i.test(s)) return false;
  const clean: string = s.split('#')[0];
  return /\.(m3u8|mp4|flv|mkv|ts|webm|mov|mp3|m4a|aac|ogg)(\?|$)/i.test(clean)
    || /[?&](isVideo|isMusic)=true/i.test(s);
}

/** 非媒体直链候选：多为频道 JSON 接口（如 get_source.php?ename=...），需二段解析 */
function isJsonApiCandidate(url: string): boolean {
  const u: string = url.trim();
  if (!/^https?:\/\//i.test(u)) return false;
  const clean: string = u.split('#')[0];
  if (/\.(m3u8|mp4|flv|mkv|ts|webm|mov|mp3|m4a|aac|ogg)(\?|$)/i.test(clean)) return false;
  if (/[?&](isVideo|isMusic)=true/i.test(u)) return false;
  return /[?&]|(\.php|\.json|\.ashx|\.aspx)(\?|$|\/)/i.test(u);
}

interface HikerLiveCleanUrl {
  url: string;
  referer: string;
}

/** 清洗海阔私有协议/标记，得到播放器可识别的直链与可选 Referer */
function cleanLiveMediaUrl(raw: string): HikerLiveCleanUrl {
  let s: string = raw.trim();
  if (s.startsWith('kdsvod://')) s = s.substring('kdsvod://'.length);
  else if (s.startsWith('htmlplay://')) s = s.replace('htmlplay://', 'video://');
  if (s.startsWith('{')) {
    try {
      const o: Record<string, Object> = JSON.parse(s) as Record<string, Object>;
      const urls: Object | undefined = o['urls'] ?? o['url'];
      const first: string = Array.isArray(urls) ? (urls.length > 0 ? String(urls[0]) : '')
        : (urls !== undefined && urls !== null ? String(urls) : '');
      const hs: Object | undefined = o['headers'] ?? o['header'];
      let referer: string = '';
      if (Array.isArray(hs) && hs.length > 0) {
        const h0: Record<string, Object> = hs[0] as Record<string, Object>;
        referer = String(h0['Referer'] ?? h0['referer'] ?? '');
      } else if (hs !== null && hs !== undefined && typeof hs === 'object') {
        const h0: Record<string, Object> = hs as Record<string, Object>;
        referer = String(h0['Referer'] ?? h0['referer'] ?? '');
      }
      const out: HikerLiveCleanUrl = { url: first.trim(), referer: referer };
      return out;
    } catch (_e) {
      const empty: HikerLiveCleanUrl = { url: '', referer: '' };
      return empty;
    }
  }
  const refIdx: number = s.indexOf('@@referer=');
  let referer: string = '';
  if (refIdx >= 0) {
    referer = s.substring(refIdx + '@@referer='.length).trim();
    s = s.substring(0, refIdx);
  }
  const hashIdx: number = s.indexOf('#');
  if (hashIdx >= 0) {
    const tag: string = s.substring(hashIdx + 1).toLowerCase();
    if (tag === 'isvideo=true' || tag === 'ismusic=true') s = s.substring(0, hashIdx);
  }
  const out: HikerLiveCleanUrl = { url: s.trim(), referer: referer };
  return out;
}

/** 从任意 JSON 节点中优先抽取 liveSource/urls/url 等媒体候选 */
function collectJsonMediaCandidates(node: Object | undefined, out: string[], depth: number): void {
  if (node === null || node === undefined || depth > 4 || out.length >= 16) return;
  if (typeof node === 'string') {
    const s: string = (node as string).trim();
    if (s.length > 0) out.push(s);
    return;
  }
  if (Array.isArray(node)) {
    for (const item of node as Object[]) collectJsonMediaCandidates(item, out, depth + 1);
    return;
  }
  if (typeof node !== 'object') return;
  const rec: Record<string, Object> = node as Record<string, Object>;
  const keys: string[] = ['liveSource', 'urls', 'url', 'play_url', 'm3u8', 'data', 'list'];
  for (const k of keys) collectJsonMediaCandidates(rec[k], out, depth + 1);
}

/** 把单条候选（直链 / JSON urls / video:// / @lazyRule）归一化为真实可播直链 */
async function resolveLiveCandidate(spider: JvmSpider, candidate: string, flag: string,
  baseHeaders: Map<string, string>, depth: number): Promise<HikerLiveResolved | null> {
  if (depth > 2) return null;
  const cleaned = cleanLiveMediaUrl(candidate.replace(/%23/g, '#'));
  const header: Map<string, string> = new Map<string, string>();
  baseHeaders.forEach((v: string, k: string): void => { header.set(k, v); });
  if (cleaned.referer.length > 0 && !header.has('Referer')) header.set('Referer', cleaned.referer);
  const url: string = cleaned.url;
  if (url.length === 0) return null;
  if (isDirectLiveMediaUrl(url) && !url.startsWith('video://') && !url.startsWith('{')) {
    return { url: url, header: header };
  }
  if (url.startsWith('@lazyRule=') || url.startsWith('@rule=') || url.startsWith('js:')
    || url.startsWith('video://') || url.startsWith('hiker://') || url.startsWith('{')) {
    try {
      const info: PlayInfo | null = await spider.playerContent(flag, url);
      if (info !== null && info.url.length > 0 && isDirectLiveMediaUrl(info.url)
        && !info.url.startsWith('video://') && !isJsonApiCandidate(info.url)) {
        const merged: Map<string, string> = new Map<string, string>(header);
        info.header.forEach((v: string, k: string): void => { merged.set(k, v); });
        return { url: info.url, header: merged };
      }
    } catch (_e) {}
  }
  return null;
}

/** 阶段一：走规则 detailContent 展开 vod_play_url 中的真实线路 */
async function tryResolveLiveFromDetail(spider: JvmSpider, vodId: string,
  baseHeaders: Map<string, string>): Promise<HikerLiveResolved | null> {
  try {
    const raw: string = await spider.detailContent([vodId]);
    if (raw.length === 0) return null;
    const parsed: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
    const list: Object[] = Array.isArray(parsed['list']) ? parsed['list'] as Object[] : [];
    if (list.length === 0) return null;
    const vod: Record<string, Object> = list[0] as Record<string, Object>;
    const flags: string[] = String(vod['vod_play_from'] ?? '').split('$$$');
    const groups: string[] = String(vod['vod_play_url'] ?? '').split('$$$');
    for (let g: number = 0; g < groups.length && g < 8; g++) {
      const flag: string = flags.length > g ? flags[g] : '';
      for (const ep of groups[g].split('#')) {
        const sep: number = ep.lastIndexOf('$');
        const candidate: string = (sep >= 0 ? ep.substring(sep + 1) : ep).trim();
        const r: HikerLiveResolved | null = await resolveLiveCandidate(
          spider, candidate, flag, baseHeaders, 0);
        if (r !== null) return r;
      }
    }
  } catch (_e) {}
  return null;
}

/** 阶段二：直接请求频道 JSON 接口，解析 liveSource / urls / url 等数组中的 m3u8 */
async function tryResolveLiveFromJsonApi(spider: JvmSpider, apiUrl: string,
  baseHeaders: Map<string, string>): Promise<HikerLiveResolved | null> {
  const client: http.HttpRequest = http.createHttp();
  try {
    const reqHeader: Record<string, string> = { 'User-Agent': 'Mozilla/5.0' };
    baseHeaders.forEach((v: string, k: string): void => { reqHeader[k] = v; });
    const resp: http.HttpResponse = await client.request(apiUrl, {
      method: http.RequestMethod.GET,
      header: reqHeader,
      connectTimeout: 8000,
      readTimeout: 10000,
      expectDataType: http.HttpDataType.STRING,
    });
    if (resp.responseCode !== 200) return null;
    const body: string = typeof resp.result === 'string' ? resp.result : String(resp.result);
    const head: string = body.trim().substring(0, 1);
    if (body.length === 0 || body.length > MAX_JSON_API_BYTES || (head !== '{' && head !== '[')) {
      return null;
    }
    const candidates: string[] = [];
    collectJsonMediaCandidates(JSON.parse(body) as Object, candidates, 0);
    for (const c of candidates) {
      const r: HikerLiveResolved | null = await resolveLiveCandidate(spider, c, '', baseHeaders, 0);
      if (r !== null) return r;
    }
  } catch (_e) {}
  finally {
    client.destroy();
  }
  return null;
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
    // playerContent 直接给出 m3u8 等媒体直链时无需二段解析
    if (!isJsonApiCandidate(info.url)) return { url: info.url, header: info.header };
    const fromDetail: HikerLiveResolved | null = await tryResolveLiveFromDetail(
      spider, parsed.vodId, info.header);
    if (fromDetail !== null) return fromDetail;
    const fromJson: HikerLiveResolved | null = await tryResolveLiveFromJsonApi(
      spider, info.url, info.header);
    if (fromJson !== null) return fromJson;
    throw new Error('聚合直播频道接口未解析出可播直链');
  } finally {
    spider.destroy();
  }
}
