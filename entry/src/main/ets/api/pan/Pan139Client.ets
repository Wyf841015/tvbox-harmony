/**
 * 许可声明：本文件依据公开 HTTP 接口协议独立实现，未复制 AGPL-3.0 / CC BY-NC-SA 项目源码。
 * 详见仓库 THIRD-PARTY-NOTICES.md §8「新增网盘接口实现依据」。
 */
/**
 * Pan139Client - 中国移动云盘 / 139 云盘分享链接解析
 *
 * 网页端私有接口（逆向协议，非官方，可能变动）：
 *   POST https://share-kd-njs.yun.139.com/yun-share/richlifeApp/devapp/IOutLink/getOutLinkInfoV6
 *        -> 列分享目录（pCaID="root" 为根目录），返回 caLst / coLst，coLst[].path 为下载路径
 *   POST /yun-share/richlifeApp/devapp/IOutLink/dlFromOutLinkV3
 *        -> 取 CDN 签名直链 data.redrUrl（900s 有效），必须携带登录态 Cookie/Authorization
 *
 * 请求头 mcloud-sign 公式：
 *   bodyJson = JSON.stringify(body)                     // 紧凑、中文不转义
 *   encoded  = encodeURIComponent(bodyJson)             // JS 默认保留 ~()!.'-* 等字符
 *   sorted   = encoded 按字符排序
 *   r        = MD5(base64(sorted))
 *   sign     = MD5(r + MD5(ts + ":" + rand16)).toUpperCase()
 *   mcloud-sign = "{ts},{rand16},{sign}"                // ts = YYYY-MM-DD HH:MM:SS
 *
 * 鉴权素材来自「设置 > Cookie 配置 > 移动云盘 139」：
 *   cred.cookie  -> Cookie 头（并解析 skey / auth_token / ORCHES-I-ACCOUNT-ENCRYPT）
 *   cred.token   -> Authorization（Basic ...）
 *   cred.extra   -> {"skey","authToken","account","aK"}
 */
import { util } from '@kit.ArkTS';
import { PanClient, PanResolveResult, singleResolveResult, emptyResolveResult } from './PanTypes';
import { PanConfig, PanCredential } from '../../utils/PanConfig';
import { panRequest, getRespHeader, PanHttpResponse } from './PanHttp';
import { md5, base64Encode } from '../../util/AESUtil';

const SHARE_BASE: string = 'https://share-kd-njs.yun.139.com/yun-share/richlifeApp/devapp/IOutLink';
const WEB_UA: string = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const REQ_TIMEOUT_MS: number = 8000;
const MAX_WALK_DEPTH: number = 3;
const MAX_WALK_ITEMS: number = 80;

const VIDEO_EXTS: string[] = ['.mp4', '.mkv', '.m3u8', '.avi', '.mov', '.flv', '.ts', '.webm', '.rmvb', '.wmv', '.m4v'];

interface Pan139Auth {
  cookie: string;
  authorization: string;
  skey: string;
  authToken: string;
  account: string;
  ua: string;
}

interface Pan139File {
  name: string;
  path: string;
  size: number;
}

class WalkCounter {
  n: number = 0;
}

interface ShareRef {
  linkID: string;
  passwd: string;
}

interface OutLinkQueryReq {
  linkID: string;
  passwd: string;
  pCaID: string;
  bNum: number;
  eNum: number;
  srtDr: number;
  caSrt: string;
  coSrt: string;
}

interface GetOutLinkInfoBody {
  getOutLinkInfoReq: OutLinkQueryReq;
}

interface CoIdList {
  item: string[];
}

interface DlFromOutLinkReqV3 {
  account: string;
  linkID: string;
  passwd: string;
  coIDLst: CoIdList;
}

interface DlFromOutLinkBody {
  dlFromOutLinkReqV3: DlFromOutLinkReqV3;
}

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

function isVideoName(name: string): boolean {
  const lower: string = name.toLowerCase();
  for (const ext of VIDEO_EXTS) {
    if (lower.endsWith(ext)) return true;
  }
  return false;
}

function pad2(n: number): string {
  return n < 10 ? '0' + n : String(n);
}

function rand16(): string {
  const chars: string = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  let out: string = '';
  for (let i: number = 0; i < 16; i++) {
    out += chars.charAt(Math.floor(Math.random() * chars.length));
  }
  return out;
}

/** 复刻网页端 mcloud-sign 请求头 */
async function mcloudSign(bodyJson: string): Promise<string> {
  const d: Date = new Date();
  const ts: string = d.getFullYear() + '-' + pad2(d.getMonth() + 1) + '-' + pad2(d.getDate())
    + ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes()) + ':' + pad2(d.getSeconds());
  const a: string = rand16();
  // encodeURIComponent 与 JS 保持一致（不编码 ~()!.'-* 等字符）；排序作用于整个编码串的字符级
  const encoded: string = encodeURIComponent(bodyJson);
  const chars: string[] = encoded.split('');
  chars.sort();
  const sorted: string = chars.join('');
  const b64: string = base64Encode(util.TextEncoder.create().encodeInto(sorted));
  const r: string = await md5(b64);
  const t: string = await md5(ts + ':' + a);
  const sign: string = (await md5(r + t)).toUpperCase();
  return ts + ',' + a + ',' + sign;
}

function cookieValue(cookie: string, name: string): string {
  const parts: string[] = cookie.split(';');
  const lower: string = name.toLowerCase();
  for (const part of parts) {
    const eq: number = part.indexOf('=');
    if (eq <= 0) continue;
    if (part.substring(0, eq).trim().toLowerCase() !== lower) continue;
    let v: string = part.substring(eq + 1).trim();
    try { v = decodeURIComponent(v); } catch (_e) {}
    return v;
  }
  return '';
}

function parseAuth(cred: PanCredential): Pan139Auth {
  const cookie: string = cred.cookie.trim();
  let auth: string = cred.token.trim();
  let skey: string = '';
  let authToken: string = '';
  let account: string = '';
  if (cred.extra.length > 0) {
    try {
      const obj: Record<string, Object> = JSON.parse(cred.extra) as Record<string, Object>;
      skey = firstText(obj, ['skey', 'mcloudSkey', 'mcloud-skey']);
      authToken = firstText(obj, ['authToken', 'auth_token', 'x-m4c-token']);
      account = firstText(obj, ['account', 'x-m4c-account']);
    } catch (_e) {}
  }
  const jarSkey: string = cookieValue(cookie, 'skey');
  if (skey.length === 0) skey = jarSkey;
  if (authToken.length === 0) authToken = cookieValue(cookie, 'auth_token');
  if (account.length === 0) account = cookieValue(cookie, 'ORCHES-I-ACCOUNT-ENCRYPT');
  if (auth.length === 0) auth = cookieValue(cookie, 'authorization');
  if (auth.length > 0 && !auth.toLowerCase().startsWith('basic ')) auth = 'Basic ' + auth;
  return {
    cookie, authorization: auth, skey, authToken, account,
    ua: cred.ua.length > 0 ? cred.ua : WEB_UA
  };
}

function buildHeaders(bodyJson: string, auth: Pan139Auth): Map<string, string> {
  const h: Map<string, string> = new Map();
  h.set('Content-Type', 'application/json;charset=UTF-8');
  h.set('Accept', 'application/json, text/plain, */*');
  h.set('Origin', 'https://yun.139.com');
  h.set('Referer', 'https://yun.139.com/');
  h.set('User-Agent', auth.ua);
  h.set('mcloud-client', '10702');
  h.set('mcloud-version', '7.13.3');
  h.set('mcloud-channel', '1000101');
  h.set('x-SvcType', '1');
  h.set('Caller', 'web');
  if (auth.cookie.length > 0) h.set('Cookie', auth.cookie);
  if (auth.authorization.length > 0) h.set('Authorization', auth.authorization);
  if (auth.skey.length > 0) h.set('mcloud-skey', auth.skey);
  if (auth.authToken.length > 0) h.set('x-m4c-token', auth.authToken);
  if (auth.account.length > 0) h.set('x-m4c-account', auth.account);
  return h;
}

async function postSigned(action: string, body: Object, auth: Pan139Auth): Promise<Record<string, Object>> {
  const bodyJson: string = JSON.stringify(body);
  const headers: Map<string, string> = buildHeaders(bodyJson, auth);
  headers.set('mcloud-sign', await mcloudSign(bodyJson));
  const resp: PanHttpResponse = await panRequest(SHARE_BASE + '/' + action, {
    method: 'POST', body: bodyJson, headers,
    connectTimeout: REQ_TIMEOUT_MS, readTimeout: REQ_TIMEOUT_MS
  });
  if (resp.status < 200 || resp.status >= 300) throw new Error('HTTP ' + resp.status);
  let obj: Record<string, Object>;
  try { obj = JSON.parse(resp.body) as Record<string, Object>; } catch (_e) {
    throw new Error('移动云盘响应不是 JSON');
  }
  const code: string = firstText(obj, ['resultCode', 'code', 'result_code']);
  const desc: string = firstText(obj, ['desc', 'message', 'msg']);
  if (code === '200000401' || desc.indexOf('鉴权失败') >= 0) {
    throw new Error('移动云盘 139 鉴权失败（登录态已失效），请在【设置】→【Cookie 配置】重新抓取 Cookie');
  }
  if (desc.indexOf('提取码') >= 0 || code === '200000402') {
    throw new Error('该移动云盘 139 分享需要提取码');
  }
  if (code.length > 0 && code !== '0' && code !== '000000' && code !== '200000000' && desc.length > 0) {
    throw new Error(desc + '（' + code + '）');
  }
  return obj;
}

/** 取分享目录内容：caLst=子目录，coLst=文件 */
async function listDir(
  linkID: string, passwd: string, pCaID: string, bNum: number, eNum: number, auth: Pan139Auth
): Promise<Record<string, Object>> {
  const req: OutLinkQueryReq = {
    'linkID': linkID, 'passwd': passwd, 'pCaID': pCaID,
    'bNum': bNum, 'eNum': eNum, 'srtDr': 1, 'caSrt': '', 'coSrt': ''
  };
  const body: GetOutLinkInfoBody = { 'getOutLinkInfoReq': req };
  const obj: Record<string, Object> = await postSigned('getOutLinkInfoV6', body, auth);
  const data: Record<string, Object> = asObject(obj['data']);
  if (Object.keys(data).length > 0) return data;
  const rsp: Record<string, Object> = asObject(obj['getOutLinkInfoRsp']);
  if (Object.keys(rsp).length > 0) return rsp;
  return obj;
}

function itemsOf(data: Record<string, Object>, key: string): Object[] {
  const v: Object | undefined = data[key];
  if (v === undefined || v === null) return [];
  if (Array.isArray(v)) return v as Object[];
  const inner: Record<string, Object> = asObject(v);
  const list: Object | undefined = inner['item'];
  if (list !== undefined && list !== null && Array.isArray(list)) return list as Object[];
  return [];
}

/** 在分享树中递归查找可播放视频文件 */
async function findVideoFile(
  linkID: string, passwd: string, pCaID: string, depth: number, counter: WalkCounter, auth: Pan139Auth
): Promise<Pan139File | null> {
  if (depth > MAX_WALK_DEPTH || counter.n > MAX_WALK_ITEMS) return null;
  let bNum: number = 1;
  for (let page: number = 0; page < 4; page++) {
    if (counter.n > MAX_WALK_ITEMS) break;
    const data: Record<string, Object> = await listDir(linkID, passwd, pCaID, bNum, 60, auth);
    const files: Object[] = itemsOf(data, 'coLst');
    const dirs: Object[] = itemsOf(data, 'caLst');
    for (const item of files) {
      const rec: Record<string, Object> = asObject(item);
      const name: string = firstText(rec, ['coName', 'fileName', 'name']);
      const path: string = firstText(rec, ['path', 'coPath', 'filePath']);
      if (name.length === 0 || path.length === 0) continue;
      counter.n++;
      if (isVideoName(name)) {
        return { name, path, size: Number(rec['coSize'] ?? 0) };
      }
    }
    for (const item of dirs) {
      const rec: Record<string, Object> = asObject(item);
      const caID: string = firstText(rec, ['caID', 'dirId', 'id']);
      if (caID.length === 0 || counter.n > MAX_WALK_ITEMS) continue;
      const found: Pan139File | null = await findVideoFile(linkID, passwd, caID, depth + 1, counter, auth);
      if (found !== null) return found;
    }
    if (files.length + dirs.length < 60) break;
    bNum += 60;
  }
  return null;
}

/** 带登录态换取 CDN 签名直链（900s 有效） */
async function dlFromOutLink(
  linkID: string, filePath: string, passwd: string, auth: Pan139Auth
): Promise<string> {
  const coIds: CoIdList = { 'item': [filePath] };
  const req: DlFromOutLinkReqV3 = {
    'account': auth.account,
    'linkID': linkID,
    'passwd': passwd ?? '',
    'coIDLst': coIds
  };
  const body: DlFromOutLinkBody = { 'dlFromOutLinkReqV3': req };
  const obj: Record<string, Object> = await postSigned('dlFromOutLinkV3', body, auth);
  const data: Record<string, Object> = asObject(obj['data']);
  const url: string = firstText(data, ['redrUrl', 'downloadUrl', 'url'])
    || firstText(obj, ['redrUrl', 'downloadUrl', 'url']);
  if (!url.startsWith('http://') && !url.startsWith('https://')) {
    throw new Error('移动云盘 139 未返回有效 CDN 直链');
  }
  return url;
}

export class Pan139Client implements PanClient {
  match(rawUrl: string): boolean {
    if (rawUrl.length === 0) return false;
    const lower: string = rawUrl.toLowerCase();
    return lower.startsWith('pan139://')
      || lower.includes('yun.139.com/shareweb')
      || lower.includes('yun.139.com/sharewap')
      || lower.includes('yun.139.com/w/#/share/')
      || lower.includes('caiyun.139.com/m/i')
      || lower.includes('caiyun.139.com/w/');
  }

  /** 解析分享 ID 与提取码；识别不了时宁可报错，不猜提取码 */
  private parseShareUrl(rawUrl: string): ShareRef {
    let rest: string = rawUrl.trim();
    const lower: string = rest.toLowerCase();
    if (lower.startsWith('pan139://')) {
      rest = rest.substring(9);
      const q: number = rest.indexOf('?');
      let head: string = q >= 0 ? rest.substring(0, q) : rest;
      const query: string = q >= 0 ? rest.substring(q + 1) : '';
      let passwd: string = '';
      const at: number = head.indexOf('@');
      if (at >= 0) {
        passwd = head.substring(at + 1);
        head = head.substring(0, at);
      }
      if (passwd.length === 0) passwd = this.queryValue(query, ['pwd', 'passwd', 'passCode', 'code']);
      const hash: number = head.indexOf('#');
      if (hash >= 0) {
        if (passwd.length === 0) passwd = head.substring(hash + 1);
        head = head.substring(0, hash);
      }
      const out: ShareRef = { 'linkID': head.replace(/^\/+/, ''), 'passwd': passwd };
      return out;
    }
    // 整段分享文案里的「提取码: xxxx」
    let passwd: string = '';
    const m: RegExpExecArray | null = /提取码[:：]\s*([A-Za-z0-9]{4,8})/.exec(rest);
    if (m !== null) passwd = m[1];

    const hashIdx: number = rest.indexOf('#');
    const beforeHash: string = hashIdx >= 0 ? rest.substring(0, hashIdx) : rest;
    const frag: string = hashIdx >= 0 ? rest.substring(hashIdx + 1) : '';
    const allQuery: string = (beforeHash.indexOf('?') >= 0 ? beforeHash.substring(beforeHash.indexOf('?') + 1) : '')
      + (frag.indexOf('?') >= 0 ? '&' + frag.substring(frag.indexOf('?') + 1) : '');
    const qPasswd: string = this.queryValue(allQuery, ['pwd', 'passwd', 'passCode', 'code']);
    if (passwd.length === 0) passwd = qPasswd;

    let linkID: string = '';
    const patterns: RegExp[] = [
      /\/shareweb\/#\/w\/i\/([A-Za-z0-9_-]+)/i,
      /\/sharewap\/#\/m\/i\/([A-Za-z0-9_-]+)/i,
      /\/w\/#\/share\/([A-Za-z0-9_-]+)/i,
      /caiyun\.139\.com\/m\/i\?([A-Za-z0-9_-]+)/i,
      /caiyun\.139\.com\/w\/([A-Za-z0-9_-]+)/i
    ];
    for (const p of patterns) {
      const hit: RegExpExecArray | null = p.exec(rest);
      if (hit !== null && hit.length > 1) { linkID = hit[1]; break; }
    }
    if (linkID.length === 0) {
      // 手机版 #/m/i?2xTrGM6yFun6u：问号后第一段即 linkID
      const mHit: RegExpExecArray | null = /\/m\/i\?([A-Za-z0-9_-]+)/i.exec(rest);
      if (mHit !== null && mHit.length > 1) linkID = mHit[1];
    }
    if (linkID.length === 0 && frag.length > 0) {
      const fParts: string[] = frag.split(/[?#]/);
      for (const fp of fParts) {
        if (/^[A-Za-z0-9_-]{6,}$/.test(fp)) { linkID = fp; break; }
      }
    }
    if (linkID.length === 0) {
      const main: string = beforeHash.split('?')[0];
      const segs: string[] = main.split('/');
      for (let i: number = segs.length - 1; i >= 0; i--) {
        if (/^[A-Za-z0-9_-]{6,}$/.test(segs[i])) { linkID = segs[i]; break; }
      }
    }
    if (linkID.length === 0) throw new Error('无法从链接中识别移动云盘 139 分享 ID');
    const out: ShareRef = { 'linkID': linkID, 'passwd': passwd };
    return out;
  }

  private queryValue(query: string, names: string[]): string {
    const parts: string[] = query.split('&');
    for (const part of parts) {
      const eq: number = part.indexOf('=');
      if (eq <= 0) continue;
      const k: string = part.substring(0, eq);
      for (const n of names) {
        if (k === n) {
          try { return decodeURIComponent(part.substring(eq + 1)); } catch (_e) { return part.substring(eq + 1); }
        }
      }
    }
    return '';
  }

  /** 供 PlaybackUrlResolver 使用：已有 shareCode + path 时，直接用登录态换取 CDN 直链 */
  async resolveByShare(shareCode: string, filePath: string, passCode: string): Promise<string> {
    const cred: PanCredential = await PanConfig.get('pan139');
    const auth: Pan139Auth = parseAuth(cred);
    if (auth.cookie.length === 0 && auth.authorization.length === 0 && auth.skey.length === 0) {
      throw new Error('移动云盘 139 解析需登录态：请在【设置】→【Cookie 配置】登录移动云盘 139 或填入 Cookie / Authorization');
    }
    return await dlFromOutLink(shareCode, filePath, passCode, auth);
  }

  async resolve(rawUrl: string): Promise<PanResolveResult> {
    try {
      const share: ShareRef = this.parseShareUrl(rawUrl);
      const cred: PanCredential = await PanConfig.get('pan139');
      const auth: Pan139Auth = parseAuth(cred);
      if (auth.cookie.length === 0 && auth.authorization.length === 0 && auth.skey.length === 0) {
        throw new Error('需先登录移动云盘 139：请在【设置】→【Cookie 配置】抓取 Cookie 或填入 Authorization');
      }
      const file: Pan139File | null = await findVideoFile(
        share.linkID, share.passwd, 'root', 0, new WalkCounter(), auth
      );
      if (file === null) throw new Error('分享中未找到可播放文件（或需要提取码）');
      const url: string = await dlFromOutLink(share.linkID, file.path, share.passwd, auth);
      const headers: Map<string, string> = new Map();
      headers.set('Referer', 'https://yun.139.com/');
      headers.set('User-Agent', auth.ua);
      return singleResolveResult(url, headers, file.name.length > 0 ? file.name : '移动云盘 139 原画');
    } catch (e) {
      return emptyResolveResult('移动云盘 139 解析失败：' + (e as Error).message);
    }
  }
}
