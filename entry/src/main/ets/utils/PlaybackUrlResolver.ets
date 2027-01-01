/**
 * 播放地址规范化与网盘令牌解析
 *
 * 背景：部分聚合源（如「快映|4K / 夸克原画」）在 vod_play_url 中返回的不是媒体直链，
 * 而是 base64 编码的 JSON 播放令牌，例如：
 *   {"providerId":"quark","shareId":"...","fileId":"...","name":"...",
 *    "playToken":"{\"fid\":\"...\",\"shareFidToken\":\"...\",\"shareId\":\"...\",\"stoken\":\"...\",\"fileName\":\"...\"}",
 *    "mode":"original","quality":"original"}
 * 此前客户端直接把该字符串交给 mpv / AVPlayer / 本地代理，mpv 报
 * `Cannot open file 'eyJwcm92aWRlcklk...': Filename too long`，其他链路则报笼统打开失败。
 *
 * 本模块提供统一入口 resolvePlaybackUrl()：
 * 1. 识别 base64 JSON 播放令牌，按 providerId 与 playToken 换取真实 HTTP(S) 直链；
 * 2. 对任何超过 MAX_PLAYBACK_URL_LEN 的非直链/超长地址做拦截，给出可读错误而非
 *    `Filename too long`；
 * 3. 结果供 mpv、AVPlayer、本地代理、投屏、下载等所有播放链路复用。
 *
 * 夸克/UC 原画令牌的换链采用公开分享 H5 预览接口（无需 Cookie）：
 *   GET /1/clouddrive/share/sharepage/rich_text/preview?fid=&fid_token=&fr=h5&pr=ucpro&pwd_id=&stoken=
 * 失败时依次回退 video/preview 多通道与已登录 Cookie 的 /file/download 接口。
 */
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { base64Decode } from '../util/AESUtil';
import { panRequest, PanHttpResponse } from '../api/pan/PanHttp';
import { PanConfig, PanCredential, PanKind } from './PanConfig';
import { PanClient, PanResolveResult } from '../api/pan/PanTypes';
import { AliClient } from '../api/pan/AliClient';
import { BaiduClient } from '../api/pan/BaiduClient';
import { S115Client } from '../api/pan/S115Client';
import { QuarkClient } from '../api/pan/QuarkClient';
import { GuangYaClient } from '../api/pan/GuangYaClient';
import { WopanClient } from '../api/pan/WopanClient';
import { Pan139Client } from '../api/pan/Pan139Client';

/** POSIX PATH_MAX 为 4096，留足余量；超过此长度的远程非直链/超长地址不再直接交给播放器 */
export const MAX_PLAYBACK_URL_LEN: number = 3072;
/** 设备本机代理（如猫源运行时 127.0.0.1:18988 的夸克代理）会把原始网盘 URL 放在 query 中，
 *  由本机 HTTP 服务消费而非作为文件路径，放宽到 8192 以容纳 4K 原画长令牌 */
export const MAX_LOCAL_PROXY_URL_LEN: number = 8192;

const TAG: string = 'PlaybackUrlResolver';
const DOMAIN: number = 0x0001;
const CACHE_TTL_MS: number = 3 * 60 * 1000;
const CACHE_MAX: number = 32;
const REQ_TIMEOUT_MS: number = 4500;

const GUEST_UA: string = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
  + '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

const DIRECT_URL_KEYS: string[] = [
  'download_url', 'downloadUrl', 'url', 'dlink', 'file_url', 'fileUrl',
  'directUrl', 'playUrl', 'play_url', 'link', 'signedURL', 'signedUrl'
];
/** 139 云盘（移动云盘）Guard 令牌内嵌的已签名 CDN HLS 直链字段，按画质优先级排列 */
const PAN139_URL_KEYS: string[] = ['ultraUrl', 'highUrl', 'normalUrl', 'fastUrl', 'lowUrl'];

interface ResolvedInner {
  url: string;
  headers: Map<string, string>;
  label: string;
}

export interface ResolvedPlaybackUrl {
  url: string;
  headers: Map<string, string>;
  /** 是否由网盘令牌转换而来（转换后应替换原请求头，避免旧源 Referer/Cookie 泄漏） */
  converted: boolean;
  /** 线路展示名，如「夸克原画」 */
  label: string;
}

interface TokenCacheEntry {
  at: number;
  value: ResolvedInner;
}

const tokenCache: Map<string, TokenCacheEntry> = new Map();
/** 同令牌并发换链去重（singleflight）：避免播放页/详情页/下载链路同时命中同一令牌时
 *  重复请求网盘接口（夸克等接口有频率与空间限额，重复转存会放大触发概率） */
const tokenInflight: Map<string, Promise<ResolvedInner>> = new Map<string, Promise<ResolvedInner>>();

function firstText(obj: Record<string, Object>, keys: string[]): string {
  for (const k of keys) {
    const v: Object | undefined = obj[k];
    if (v === undefined || v === null) continue;
    const s: string = typeof v === 'string' ? (v as string).trim() : String(v).trim();
    if (s.length > 0 && s !== 'null' && s !== 'undefined') return s;
  }
  return '';
}

function asObject(v: Object | undefined): Record<string, Object> {
  if (v === undefined || v === null) return {};
  if (typeof v === 'string') {
    const s: string = (v as string).trim();
    if (!s.startsWith('{')) return {};
    try { return JSON.parse(s) as Record<string, Object>; } catch (_e) { return {}; }
  }
  if (typeof v === 'object') return v as Record<string, Object>;
  return {};
}

/** 是否为本机 HTTP 代理地址（由设备自身消费，不会被播放器当成文件路径） */
export function isLocalProxyUrl(url: string): boolean {
  const s: string = url.trim();
  return s.startsWith('http://127.0.0.1:') || s.startsWith('http://localhost:') || s.startsWith('http://[::1]:');
}

function isHttpUrl(url: string): boolean {
  const s: string = url.trim();
  if (!s.startsWith('http://') && !s.startsWith('https://')) return false;
  return s.length <= (isLocalProxyUrl(s) ? MAX_LOCAL_PROXY_URL_LEN : MAX_PLAYBACK_URL_LEN);
}

function isTokenObject(obj: Record<string, Object>): boolean {
  const provider: string = firstText(obj, ['providerId', 'provider_id', 'provider']);
  const hasPlayToken: boolean = obj['playToken'] !== undefined
    || obj['play_token'] !== undefined || obj['token'] !== undefined;
  const shareId: string = firstText(obj, ['shareId', 'share_id', 'pwd_id', 'shareCode', 'share_code']);
  const fileId: string = firstText(obj, ['fileId', 'file_id', 'fid', 'pickCode', 'pick_code', 'fs_id', 'fsId']);
  const tokenLike: boolean = firstText(obj, [
    'shareFidToken', 'fid_token', 'share_fid_token', 'fidToken', 'stoken', 'share_token'
  ]).length > 0;
  // 其他网盘令牌可能只带 shareId+fileId（阿里/百度/115）或 pickCode（115），不一定带 providerId
  if (firstText(obj, DIRECT_URL_KEYS).length > 0
    && (provider.length > 0 || shareId.length > 0 || fileId.length > 0 || tokenLike)) return true;
  if (provider.length > 0 && (hasPlayToken || shareId.length > 0 || fileId.length > 0 || tokenLike)) return true;
  return (shareId.length > 0 && fileId.length > 0)
    || (fileId.length > 0 && tokenLike)
    || (shareId.length > 0 && tokenLike);
}

/**
 * 判断并解码 base64 编码的 JSON 播放令牌；普通 URL 返回 null。
 * 支持标准 base64、URL-safe base64、可选 base64:/b64: 前缀与空白字符。
 * 兼容顶层直接带 providerId 的夸克/UC 令牌、providerId 藏在 playToken 内层的其他网盘令牌，
 * 以及紧凑封装 {"a":"pan139","b":"{...}","c":"original"}（任何 base64 JSON 对象均视为令牌，
 * 防止未知网盘封装绕过播放门禁被 mpv 当本地文件名打开）。
 */
export function decodePlaybackToken(rawUrl: string): Record<string, Object> | null {
  if (rawUrl.length < 64 || rawUrl.length > 32768) return null;
  let s: string = rawUrl.trim().replace(/\s+/g, '');
  if (s.indexOf('://') >= 0 || s.startsWith('data:')) return null;
  if (/^(base64|b64):/i.test(s)) { s = s.substring(s.indexOf(':') + 1); }
  if (!/^[A-Za-z0-9+/_-]+={0,2}$/.test(s)) return null;
  const candidates: string[] = [s];
  if (s.indexOf('-') >= 0 || s.indexOf('_') >= 0) {
    candidates.push(s.replace(/-/g, '+').replace(/_/g, '/'));
  }
  for (const c of candidates) {
    const padded: string = c + '='.repeat((4 - c.length % 4) % 4);
    try {
      const bytes: Uint8Array = base64Decode(padded);
      const text: string = new util.TextDecoder('utf-8', { fatal: false }).decodeToString(bytes);
      if (!text.trim().startsWith('{')) continue;
      const obj: Record<string, Object> = JSON.parse(text) as Record<string, Object>;
      // 任何 base64 编码的 JSON 对象都不是可播放媒体 URL，统一识别为令牌；
      // 未知网盘封装（pan139/pan189/pan123 等）也会被拦下并给出可读错误，
      // 不再绕过门禁被 mpv 当本地文件名打开
      return obj;
    } catch (_e) { /* 非令牌字符串，忽略 */ }
  }
  return null;
}

/** 同步检查：是否包含会被播放器当成文件名而报错的伪直链 / 超长地址
 *  本机代理 URL 由本机 HTTP 服务消费，按 MAX_LOCAL_PROXY_URL_LEN 判定 */
export function isUnsafePlaybackUrl(url: string): boolean {
  const s: string = url.trim();
  if (decodePlaybackToken(s) !== null) return true;
  return s.length > (isLocalProxyUrl(s) ? MAX_LOCAL_PROXY_URL_LEN : MAX_PLAYBACK_URL_LEN);
}

/** 播放地址过长时的统一可读提示 */
export function playbackUrlTooLongMessage(url: string): string {
  return '播放地址无效或过长（' + url.length + ' 字符），不是可用的媒体直链；请切换线路或解析接口';
}

function cleanHeaders(): Map<string, string> {
  const m: Map<string, string> = new Map();
  m.set('User-Agent', GUEST_UA);
  return m;
}

function findNestedUrl(v: Object): string {
  if (typeof v === 'string') {
    const s: string = (v as string).trim();
    if (s.startsWith('http') && (s.indexOf('dl-c-') >= 0
      || s.indexOf('drive.quark.cn') >= 0 || s.indexOf('drive.uc.cn') >= 0
      || s.indexOf('aliyuncs.com') >= 0 || s.indexOf('alipan.com') >= 0
      || s.indexOf('baidu.com') >= 0 || s.indexOf('115.com') >= 0
      || s.indexOf('guangyapan.com') >= 0 || s.indexOf('pan.wo.cn') >= 0)) {
      return s;
    }
    return '';
  }
  if (Array.isArray(v)) {
    for (const item of v as Object[]) {
      const found: string = findNestedUrl(item);
      if (found.length > 0) return found;
    }
    return '';
  }
  if (typeof v === 'object' && v !== null) {
    const obj: Record<string, Object> = v as Record<string, Object>;
    for (const k of Object.keys(obj)) {
      const found: string = findNestedUrl(obj[k]);
      if (found.length > 0) return found;
    }
  }
  return '';
}

function parseJsonObject(resp: PanHttpResponse): Record<string, Object> {
  if (resp.status < 200 || resp.status >= 300) {
    throw new Error('HTTP ' + resp.status);
  }
  try { return JSON.parse(resp.body) as Record<string, Object>; } catch (_e) {
    throw new Error('响应不是 JSON');
  }
}

/** 夸克/UC 游客 H5 预览：rich_text/preview -> 公开 CDN 直链 */
async function richTextPreview(
  base: string, site: string, fid: string, fidToken: string, pwdId: string, stoken: string
): Promise<string> {
  const url: string = base + '/rich_text/preview'
    + '?fid=' + encodeURIComponent(fid)
    + '&fid_token=' + encodeURIComponent(fidToken)
    + '&fr=h5&pr=ucpro'
    + '&pwd_id=' + encodeURIComponent(pwdId)
    + '&stoken=' + encodeURIComponent(stoken);
  const headers: Map<string, string> = new Map();
  headers.set('User-Agent', GUEST_UA);
  headers.set('Accept', 'application/json, text/plain, */*');
  headers.set('Referer', site + '/');
  headers.set('Origin', site);
  headers.set('x-clouddrive-st', 'null');
  const resp: PanHttpResponse = await panRequest(url, {
    method: 'GET', headers, connectTimeout: REQ_TIMEOUT_MS, readTimeout: REQ_TIMEOUT_MS
  });
  const obj: Record<string, Object> = parseJsonObject(resp);
  if (Number(obj['code']) !== 0) return '';
  const data: Record<string, Object> = asObject(obj['data']);
  return firstText(data, ['download_url', 'downloadUrl', 'url']);
}

/** video/preview 多通道兜底（返回 m3u8 / mp4 预览地址） */
async function videoPreview(
  base: string, fr: string, site: string, fid: string, fidToken: string, pwdId: string, stoken: string
): Promise<string> {
  const url: string = base + '/video/preview'
    + '?fid=' + encodeURIComponent(fid)
    + '&fid_token=' + encodeURIComponent(fidToken)
    + '&fr=' + fr + '&pr=ucpro'
    + '&pwd_id=' + encodeURIComponent(pwdId)
    + '&stoken=' + encodeURIComponent(stoken)
    + '&resolution=' + encodeURIComponent('low,normal,high,super,2k,4k')
    + '&supports=' + encodeURIComponent('fmp4,m3u8,dolby_vision');
  const headers: Map<string, string> = new Map();
  headers.set('User-Agent', GUEST_UA);
  headers.set('Accept', 'application/json, text/plain, */*');
  headers.set('Referer', site + '/');
  headers.set('Origin', site);
  headers.set('x-clouddrive-st', 'null');
  const resp: PanHttpResponse = await panRequest(url, {
    method: 'GET', headers, connectTimeout: REQ_TIMEOUT_MS, readTimeout: REQ_TIMEOUT_MS
  });
  const obj: Record<string, Object> = parseJsonObject(resp);
  if (Number(obj['code']) !== 0) return '';
  return findNestedUrl(obj['data']);
}

/** 已登录 Cookie 的 /file/download 兜底（游客预览受限时使用） */
async function cookieDownloadFallback(
  kind: PanKind, fid: string, pwdId: string, stoken: string
): Promise<ResolvedInner | null> {
  const cred: PanCredential = await PanConfig.get(kind);
  if (cred.cookie.length === 0) return null;
  const isUc: boolean = kind === 'uc';
  const domain: string = isUc ? 'https://pc-api.uc.cn' : 'https://drive-pc.quark.cn';
  const referer: string = isUc ? 'https://drive.uc.cn/' : 'https://pan.quark.cn/';
  const headers: Map<string, string> = new Map();
  headers.set('Cookie', cred.cookie);
  headers.set('Referer', referer);
  headers.set('User-Agent', cred.ua.length > 0 ? cred.ua : GUEST_UA);
  headers.set('Content-Type', 'application/json;charset=UTF-8');
  const resp: PanHttpResponse = await panRequest(domain + '/1/clouddrive/file/download?pr=ucpro&fr=pc', {
    method: 'POST',
    body: JSON.stringify({
      'pwd_id': pwdId, 'stoken': stoken, 'fids': [fid], 'fetch_share': 0
    }),
    headers, connectTimeout: REQ_TIMEOUT_MS, readTimeout: REQ_TIMEOUT_MS
  });
  const obj: Record<string, Object> = parseJsonObject(resp);
  const data: Object[] | undefined = obj['data'] as Object[] | undefined;
  if (data === undefined || data.length === 0) return null;
  const rec: Record<string, Object> = asObject(data[0]);
  const url: string = firstText(rec, ['download_url', 'downloadUrl', 'url']);
  if (!isHttpUrl(url)) return null;
  const outHeaders: Map<string, string> = new Map();
  outHeaders.set('Cookie', cred.cookie);
  outHeaders.set('Referer', referer);
  outHeaders.set('User-Agent', cred.ua.length > 0 ? cred.ua : GUEST_UA);
  return { url, headers: outHeaders, label: isUc ? 'UC 原画' : '夸克原画' };
}

/** 按夸克/UC 分享令牌换取公开 CDN 直链 */
async function resolveQuarkLike(kind: PanKind, play: Record<string, Object>, top: Record<string, Object>): Promise<ResolvedInner> {
  const fid: string = firstText(play, ['fid', 'fileId', 'file_id']) || firstText(top, ['fileId', 'file_id', 'fid']);
  const fidToken: string = firstText(play, ['shareFidToken', 'fid_token', 'share_fid_token', 'fidToken', 'token']);
  const pwdId: string = firstText(play, ['shareId', 'share_id', 'pwd_id']) || firstText(top, ['shareId', 'share_id', 'pwd_id']);
  const stoken: string = firstText(play, ['stoken', 'share_token']) || firstText(top, ['stoken', 'share_token']);
  const label: string = kind === 'uc' ? 'UC 原画' : '夸克原画';
  if (fid.length === 0 || pwdId.length === 0 || stoken.length === 0) {
    throw new Error(label + '令牌缺少 fid / shareId / stoken');
  }
  const isUc: boolean = kind === 'uc';
  const primaryBase: string = isUc ? 'https://pc-api.uc.cn/1/clouddrive/share/sharepage'
    : 'https://drive.quark.cn/1/clouddrive/share/sharepage';
  const primarySite: string = isUc ? 'https://drive.uc.cn' : 'https://vt.quark.cn';
  let lastErr: string = '';
  // 1) H5 预览（免登录，签发公开 CDN 直链，支持 Range）
  if (fidToken.length > 0) {
    try {
      const u: string = await richTextPreview(primaryBase, primarySite, fid, fidToken, pwdId, stoken);
      if (isHttpUrl(u)) return { url: u, headers: cleanHeaders(), label };
    } catch (e) { lastErr = (e as Error).message; }
  }
  // 2) video/preview 多通道（原画受限时给出可播预览流）
  const attempts: string[][] = isUc
    ? [
      ['https://pc-api.uc.cn/1/clouddrive/share/sharepage', 'h5', 'https://drive.uc.cn'],
      ['https://drive-pc.uc.cn/1/clouddrive/share/sharepage', 'pc', 'https://drive.uc.cn']
    ]
    : [
      ['https://drive.quark.cn/1/clouddrive/share/sharepage', 'h5', 'https://vt.quark.cn'],
      ['https://drive.quark.cn/1/clouddrive/share/sharepage', 'pc', 'https://pan.quark.cn'],
      ['https://drive-h.quark.cn/1/clouddrive/share/sharepage', 'h5', 'https://pan.quark.cn']
    ];
  for (const a of attempts) {
    try {
      const u: string = await videoPreview(a[0], a[1], a[2], fid, fidToken, pwdId, stoken);
      if (isHttpUrl(u)) return { url: u, headers: cleanHeaders(), label };
    } catch (e) { lastErr = (e as Error).message; }
  }
  // 3) 已配置 Cookie 时走登录态下载接口
  try {
    const r: ResolvedInner | null = await cookieDownloadFallback(kind, fid, pwdId, stoken);
    if (r !== null) return r;
  } catch (e) { lastErr = (e as Error).message; }
  throw new Error(label + '令牌换取直链失败' + (lastErr.length > 0 ? '（' + lastErr + '）' : '')
    + '；请确认分享有效或切换其他线路');
}

/** 其他网盘令牌：若 playToken 自带直链则直接用，否则尝试对应的标准 PanClient */
async function resolveOtherProvider(
  provider: string, play: Record<string, Object>, top: Record<string, Object>
): Promise<ResolvedInner> {
  const direct: string = firstText(play, DIRECT_URL_KEYS) || firstText(top, DIRECT_URL_KEYS);
  if (isHttpUrl(direct)) return { url: direct, headers: cleanHeaders(), label: provider + ' 原画' };
  const shareId: string = firstText(play, ['shareId', 'share_id', 'pwd_id']) || firstText(top, ['shareId', 'share_id', 'pwd_id']);
  const fileId: string = firstText(play, ['fileId', 'file_id', 'fid', 'pickCode', 'pick_code'])
    || firstText(top, ['fileId', 'file_id', 'fid', 'pickCode', 'pick_code']);
  const pwd: string = firstText(play, ['sharePwd', 'share_pwd', 'pwd', 'passcode', 'code'])
    || firstText(top, ['sharePwd', 'share_pwd', 'pwd', 'passcode', 'code']);
  let client: PanClient | null = null;
  let shareUrl: string = '';
  const p: string = provider.toLowerCase();
  if (p === 'ali' || p === 'alipan' || p === 'aliyun' || p === 'aliyundrive') {
    client = new AliClient();
    if (shareId.length > 0 && fileId.length > 0) {
      shareUrl = 'ali://' + shareId + '@' + fileId + (pwd.length > 0 ? '?share_pwd=' + encodeURIComponent(pwd) : '');
    }
  } else if (p === 'baidu' || p === 'baidupan' || p === 'bd') {
    client = new BaiduClient();
    if (shareId.length > 0 && fileId.length > 0) {
      shareUrl = 'baidu://' + shareId + '@' + fileId + (pwd.length > 0 ? '?pwd=' + encodeURIComponent(pwd) : '');
    }
  } else if (p === '115' || p === 's115' || p === '115pan') {
    client = new S115Client();
    if (fileId.length > 0) shareUrl = '115://' + fileId;
    else if (shareId.length > 0) shareUrl = 'https://115.com/s/' + shareId + (pwd.length > 0 ? '?password=' + encodeURIComponent(pwd) : '');
  } else if (p === 'guangya' || p === 'gy' || p === 'guangyapan') {
    client = new GuangYaClient();
    if (shareId.length > 0) shareUrl = 'guangya://' + shareId + (pwd.length > 0 ? '?pwd=' + encodeURIComponent(pwd) : '');
  } else if (p === 'wopan' || p === 'wo') {
    client = new WopanClient();
    if (shareId.length > 0) shareUrl = 'wopan://' + shareId + (fileId.length > 0 ? '@' + fileId : '')
      + (pwd.length > 0 ? '?pwd=' + encodeURIComponent(pwd) : '');
  } else if (p === 'pan139' || p === '139' || p === '移动云盘') {
    client = new Pan139Client();
    if (shareId.length > 0) {
      const pathVal: string = firstText(play, ['path', 'coPath', 'filePath'])
        || firstText(top, ['path', 'coPath', 'filePath']);
      if (pathVal.length > 0) {
        try {
          const direct139: string = await new Pan139Client().resolveByShare(shareId, pathVal, pwd);
          if (isHttpUrl(direct139)) {
            return { url: direct139, headers: cleanHeaders(), label: '移动云盘 139 原画' };
          }
        } catch (e) {
          throw new Error('139 云盘换取直链失败：' + (e as Error).message);
        }
      }
      shareUrl = 'pan139://' + shareId + (pwd.length > 0 ? '@' + encodeURIComponent(pwd) : '');
    }
  }
  if (client !== null && shareUrl.length > 0) {
    const res: PanResolveResult = await client.resolve(shareUrl);
    if (res.items.length > 0 && isHttpUrl(res.items[0].url)) {
      return { url: res.items[0].url, headers: res.items[0].headers, label: res.items[0].label };
    }
    if (res.error.length > 0) throw new Error(res.error);
  }
  throw new Error('暂不支持的网盘播放令牌（providerId=' + provider
    + '；目前支持夸克/UC/阿里/百度/115/光鸭/联通/移动云盘 139），请切换其他线路');
}

async function resolveTokenObject(token: Record<string, Object>): Promise<ResolvedInner> {
  // 紧凑封装 {"a":"pan139","b":"{...}"}：内层 JSON 在 b 中
  const envelope: Record<string, Object> = asObject(token['b']);
  const play: Record<string, Object> = envelope['b'] !== undefined
    ? envelope : asObject(token['playToken'] ?? token['play_token'] ?? token['token']);
  const top: Record<string, Object> = token;
  const direct: string = firstText(play, DIRECT_URL_KEYS) || firstText(top, DIRECT_URL_KEYS);
  if (isHttpUrl(direct)) {
    return { url: direct, headers: cleanHeaders(), label: firstText(top, ['quality', 'mode', 'c']) || '原画' };
  }
  const providerRaw: string = firstText(top, ['providerId', 'provider_id', 'provider', 'a'])
    || firstText(play, ['providerId', 'provider_id', 'provider']);
  const provider: string = providerRaw.toLowerCase();
  // 139 云盘（移动云盘）紧凑令牌 {"a":"pan139","b":"{shareCode,path,normalUrl,fastUrl,...}","c":"original"}
  // 内层已带 139 签发的 CDN HLS 直链（wxkdhls.mcloud.139.com，AWS4 签名，8h 有效），
  // 无需 139 账号登录即可直接解包播放；fast 线路优先取 fastUrl。
  if (provider === 'pan139' || provider === '139') {
    const keys: string[] = firstText(top, ['c']) === 'fast'
      ? ['fastUrl', ...PAN139_URL_KEYS]
      : PAN139_URL_KEYS;
    for (const k of keys) {
      const u: string = firstText(envelope, [k]) || firstText(play, [k]) || firstText(top, [k]);
      if (isHttpUrl(u)) {
        return { url: u, headers: cleanHeaders(), label: '移动云盘 139 原画' };
      }
    }
    // 令牌未内嵌签名直链：用已配置的移动云盘 139 Cookie/Authorization 换链
    const shareCode: string = firstText(envelope, ['shareCode', 'linkID', 'linkId'])
      || firstText(play, ['shareCode', 'linkID', 'linkId'])
      || firstText(top, ['shareCode', 'linkID', 'linkId']);
    const filePath: string = firstText(envelope, ['path', 'coPath', 'filePath'])
      || firstText(play, ['path', 'coPath', 'filePath'])
      || firstText(top, ['path', 'coPath', 'filePath']);
    if (shareCode.length > 0 && filePath.length > 0) {
      const passCode: string = firstText(envelope, ['passCode', 'passwd'])
        || firstText(play, ['passCode', 'passwd'])
        || firstText(top, ['passCode', 'passwd']);
      try {
        const url139: string = await new Pan139Client().resolveByShare(shareCode, filePath, passCode);
        if (isHttpUrl(url139)) {
          return { url: url139, headers: cleanHeaders(), label: '移动云盘 139 原画' };
        }
      } catch (e) {
        throw new Error('139 云盘换取直链失败：' + (e as Error).message);
      }
    }
    const cred139: PanCredential = await PanConfig.get('pan139');
    if (!PanConfig.isConfigured(cred139)) {
      throw new Error('139 云盘播放令牌未携带可用直链，请先在【设置】→【Cookie 配置】登录移动云盘 139');
    }
    throw new Error('139 云盘播放令牌未携带可用直链（可能已过期），请切换其他线路或解析接口');
  }
  // 已知但客户端尚无换链通道的网盘（如 189 / 123 云盘）：明确拒绝，
  // 不给 mpv 传 base64 伪直链，提示用户切换线路
  if (provider === 'pan189' || provider === 'pan123') {
    throw new Error('暂不支持的网盘播放令牌（' + providerRaw + '），请切换其他线路或解析接口');
  }
  if (provider === 'quark' || provider === 'kuake' || provider === '夸克') {
    return await resolveQuarkLike('quark', play, top);
  }
  if (provider === 'uc' || provider === 'yousee' || provider === '优汐') {
    return await resolveQuarkLike('uc', play, top);
  }
  if (envelope['b'] !== undefined && isTokenObject(envelope)) {
    return await resolveTokenObject(envelope);
  }
  if (provider.length > 0) return await resolveOtherProvider(provider, play, top);
  // 无 providerId 但有分享字段：默认按夸克令牌尝试
  if (firstText(play, ['shareFidToken', 'fid_token', 'share_fid_token']).length > 0
    || firstText(top, ['stoken', 'share_token']).length > 0) {
    return await resolveQuarkLike('quark', play, top);
  }
  throw new Error('播放令牌缺少 providerId（网盘标识），无法确定换链通道；请切换其他线路');
}

/**
 * 统一入口：把源返回的播放地址规范化为播放器可直接打开的 HTTP(S) 直链。
 * - 普通短 URL：原样返回，保留原请求头；
 * - base64 JSON 令牌：解码并换取真实直链，替换请求头（避免旧源 Cookie/Referer 泄漏）；
 * - 超长且无法解码的 URL：抛可读错误，避免 mpv 报 Filename too long。
 */
export async function resolvePlaybackUrl(
  rawUrl: string, baseHeaders?: Map<string, string>
): Promise<ResolvedPlaybackUrl> {
  const trimmed: string = rawUrl.trim();
  // 本机代理地址（含猫源运行时的夸克原画长代理 URL）是合法 HTTP 端点，原样放行
  if (isLocalProxyUrl(trimmed) && trimmed.length <= MAX_LOCAL_PROXY_URL_LEN) {
    return { url: trimmed, headers: baseHeaders ?? new Map(), converted: false, label: '' };
  }
  const token: Record<string, Object> | null = decodePlaybackToken(trimmed);
  if (token === null) {
    if (trimmed.length > MAX_PLAYBACK_URL_LEN) {
      throw new Error(playbackUrlTooLongMessage(trimmed));
    }
    return { url: trimmed, headers: baseHeaders ?? new Map(), converted: false, label: '' };
  }
  const cached: TokenCacheEntry | undefined = tokenCache.get(trimmed);
  if (cached !== undefined && Date.now() - cached.at < CACHE_TTL_MS) {
    return { url: cached.value.url, headers: cached.value.headers, converted: true, label: cached.value.label };
  }
  let pending: Promise<ResolvedInner> | undefined = tokenInflight.get(trimmed);
  if (pending === undefined) {
    const task: Promise<ResolvedInner> = (async (): Promise<ResolvedInner> => {
      try {
        return await resolveTokenObject(token);
      } finally {
        tokenInflight.delete(trimmed);
      }
    })();
    tokenInflight.set(trimmed, task);
    pending = task;
  }
  const resolved: ResolvedInner = await pending;
  if (!isHttpUrl(resolved.url)) {
    throw new Error(playbackUrlTooLongMessage(resolved.url));
  }
  if (tokenCache.size >= CACHE_MAX) {
    let oldestKey: string = '';
    let oldestAt: number = Number.MAX_SAFE_INTEGER;
    tokenCache.forEach((v: TokenCacheEntry, k: string): void => {
      if (v.at < oldestAt) { oldestAt = v.at; oldestKey = k; }
    });
    if (oldestKey.length > 0) tokenCache.delete(oldestKey);
  }
  const entry: TokenCacheEntry = { at: Date.now(), value: resolved };
  tokenCache.set(trimmed, entry);
  hilog.info(DOMAIN, TAG, 'resolved playback token provider=%{public}s -> %{public}s',
    resolved.label, resolved.url.length > 120 ? resolved.url.substring(0, 120) + '...' : resolved.url);
  return { url: resolved.url, headers: resolved.headers, converted: true, label: resolved.label };
}

/** 清除令牌换链缓存（配置切换/重置数据时调用） */
export function clearPlaybackTokenCache(): void {
  tokenCache.clear();
}
