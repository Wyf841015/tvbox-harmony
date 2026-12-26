/**
 * HikerRuleStore —— 海阔视界规则独立导入与存储（B2/B3/B4/B5/B6/B8）。
 *
 * 硬隔离：
 * - 规则落在 filesDir/hiker/rules/<key>.json，索引 filesDir/hiker/index.json；
 * - 不写 config_json，不改现有 TVBox 订阅、备份格式与 csp_* 分发顺序；
 * - 海阔规则已正式支持，默认启用，无实验性开关；规则独立存放，不写 config_json；
 * - 配置地址弹窗提供云口令导入与批量导入，导入后作为独立海阔线路切换。
 *
 * 支持导入形态：
 * - 云口令：云6oooole/xxxxxx/<id>（GET pasteme.tyrantg.com + Referer，解 ￥home_rule_v2￥ / base64://@name@payload）
 * - 云口令：云5oooole/<id> 或 https://cmd.im/<id>（GET cmd.im/<id>，提取 test_box 正文口令）
 * - 单个 rule.json（JSON 对象）
 * - 规则合集（JSON 数组 / home_rule_url / search_engine_url）
 * - .hkzip / .hk小程序.zip（内含 rule.json + 可选 libs.zip/data.zip/require.json）
 * - .hk合集.zip / .hkpkg 合集包（含 .hiker/.txt/.json/.hkshell COPY 指令）
 * - 纯文本 base64://@name@payload 与手册 §08 全部 17 类 ￥xxx￥ 导入协议
 */
import fs from '@ohos.file.fs';
import util from '@ohos.util';
import zlib from '@ohos.zlib';
import http from '@ohos.net.http';
import { common } from '@kit.AbilityKit';
import { PreferencesUtil, getInjectedContext } from './PreferencesUtil';
import { normalizeConfigAddress } from './ConfigLineStore';
import { emptySource, SourceBean } from '../model/SourceBean';

/** 兼容性保留：海阔规则已默认启用，不再依赖 feature flag */
export const HIKER_FEATURE_KEY: string = 'hiker_rules_enabled';

/** 只认 csp_HikerRule，避免误伤其他 csp_* 源 */
export function isHikerApi(api: string): boolean {
  return api.trim() === 'csp_HikerRule';
}

const DIR_NAME: string = 'hiker';
const RULES_DIR: string = 'rules';
const INDEX_FILE: string = 'index.json';
const KEY_CLOUD_MAP: string = 'hiker_cloud_code_map_v1';
const MAX_CLOUD_MAP: number = 512;
const MAX_BATCH_CODES: number = 64;
const MAX_RULE_BYTES: number = 4 * 1024 * 1024;
const MAX_COLLECTION: number = 64;
const MAX_RULE_IMPORT: number = 128;
const MAX_RULE_REFS: number = 24;
const MAX_ZIP_BYTES: number = 16 * 1024 * 1024;
const MAX_ZIP_ENTRIES: number = 256;
const MAX_ZIP_UNCOMPRESSED: number = 64 * 1024 * 1024;
const CLOUD_API_BASE: string = 'https://pasteme.tyrantg.com/api/getContent/';
const CLOUD_REFERER: string = 'https://pasteme.tyrantg.com/';
const CLOUD5_API_BASE: string = 'https://cmd.im/';
/** 内置聚合直播规则（ZRF聚合直播，type=live）：仅写入直播列表，不写入影视线路 */
export const HIKER_BUILTIN_LIVE_KEY: string = 'hiker:7a52464d454c4956';
const HIKER_BUILTIN_LIVE_ASSET: string = 'hiker/7a52464d454c4956.json';

export interface HikerIndexEntry {
  key: string;
  name: string;
  version: string;
  /** 规则类别（video/audio/read/...）；旧索引缺省为空，读取规则 JSON 兜底 */
  type: string;
  enabled: boolean;
  updatedAt: number;
  bytes: number;
}

export interface HikerDecodedRule {
  name: string;
  json: string;
}

export interface HikerImportResult {
  ok: boolean;
  imported: string[];
  /** 导入成功规则的稳定 key（hiker:<16hex>），用于生成独立线路 */
  keys?: string[];
  /** 因非视频/音频类别而未写入线路的规则（名称（类别）） */
  unsupported?: string[];
  skipped: number;
  error: string;
}

/** 从分享文本中提取的一条海阔云口令 */
export interface HikerCloudCodeEntry {
  /** 规范化口令：云5oooole/<id> 或 云6oooole/xxxxxx/<id> */
  code: string;
  /** 口令 ID */
  id: string;
  /** 云口令版本：5 / 6 */
  version: string;
}

/** 批量导入结果：区分新导入、重复跳过与失败原因 */
export interface HikerRuleKeyPreview {
  name: string;
  key: string;
}

export interface HikerBatchFailure {
  code: string;
  reason: string;
}

export interface HikerBatchImportResult {
  ok: boolean;
  imported: string[];
  keys: string[];
  duplicates: string[];
  failed: HikerBatchFailure[];
  /** 非视频/音频类别、未写入线路的规则（名称（类别）） */
  unsupported: string[];
  /** 本次识别到的唯一口令总数 */
  total: number;
  error: string;
}

function fail(msg: string): Error {
  return new Error(msg);
}

function contextOf(): common.UIAbilityContext {
  const ctx: common.UIAbilityContext | null = getInjectedContext();
  if (ctx !== null) return ctx;
  try {
    return getContext() as common.UIAbilityContext;
  } catch (_e) {
    throw fail('Hiker 规则存储：应用上下文尚未就绪');
  }
}

function ensureDir(path: string): void {
  try {
    if (!fs.accessSync(path)) fs.mkdirSync(path, true);
  } catch (_e) {
    try { fs.mkdirSync(path, true); } catch (_e2) {}
  }
}

function rootDir(): string {
  const dir: string = contextOf().filesDir + '/' + DIR_NAME;
  ensureDir(dir);
  return dir;
}

function rulesDir(): string {
  const dir: string = rootDir() + '/' + RULES_DIR;
  ensureDir(dir);
  return dir;
}

function indexPath(): string {
  return rootDir() + '/' + INDEX_FILE;
}

/** FNV-1a 64 位风格短哈希，生成稳定、无路径字符的 key */
export function hikerRuleKey(content: string): string {
  let h1: number = 0x811c9dc5;
  let h2: number = 0x01000193;
  for (let i: number = 0; i < content.length; i++) {
    const c: number = content.charCodeAt(i);
    h1 = Math.imul(h1 ^ c, 0x01000193) >>> 0;
    h2 = Math.imul(h2 ^ (c + i), 0x85ebca6b) >>> 0;
  }
  return 'hiker:' + h1.toString(16).padStart(8, '0') + h2.toString(16).padStart(8, '0');
}

/** 海阔规则已正式支持：始终启用（保留旧接口兼容调用方） */
export function isHikerRulesEnabledSync(): boolean {
  return true;
}

export async function isHikerRulesEnabled(): Promise<boolean> {
  return true;
}

/** 兼容旧调用：海阔规则默认启用，开关写入不再生效 */
export async function setHikerRulesEnabled(_enabled: boolean): Promise<void> {
  await PreferencesUtil.delete(HIKER_FEATURE_KEY);
}

/** 供 HikerRule.java 使用的 ext 信封：hiker:v1;dir=<filesDir>;key=<key> */
export function buildHikerExt(key: string): string {
  return 'hiker:v1;dir=' + contextOf().filesDir + ';key=' + key;
}

function readTextAllowMissing(path: string): string {
  try {
    if (!fs.accessSync(path)) return '';
    const st: fs.Stat = fs.statSync(path);
    if (st.size <= 0 || st.size > MAX_RULE_BYTES) return '';
    const file: fs.File = fs.openSync(path, fs.OpenMode.READ_ONLY);
    try {
      const buf: ArrayBuffer = new ArrayBuffer(st.size);
      const n: number = fs.readSync(file.fd, buf, { offset: 0, length: st.size });
      return new util.TextDecoder('utf-8').decodeToString(new Uint8Array(buf, 0, n));
    } finally {
      fs.closeSync(file);
    }
  } catch (_e) {
    return '';
  }
}

function writeTextAtomic(path: string, text: string): void {
  // 随机后缀避免并发写同一目标时共用 .tmp 造成竞态
  const tmp: string = path + '.' + Date.now().toString(36) + '.' +
    Math.floor(Math.random() * 0xffffff).toString(36) + '.tmp';
  let file: fs.File | null = null;
  try {
    file = fs.openSync(tmp, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
    const data: Uint8Array = new util.TextEncoder().encodeInto(text);
    let off: number = 0;
    while (off < data.length) {
      const n: number = fs.writeSync(file.fd, data.buffer, { offset: off, length: data.length - off });
      if (n <= 0) throw fail('写入 Hiker 规则失败：短写');
      off += n;
    }
    fs.closeSync(file);
    file = null;
    if (fs.accessSync(path)) fs.unlinkSync(path);
    fs.renameSync(tmp, path);
  } finally {
    if (file !== null) { try { fs.closeSync(file); } catch (_e) {} }
    if (fs.accessSync(tmp)) { try { fs.unlinkSync(tmp); } catch (_e) {} }
  }
}

/** 规则 key 只允许 hiker: + 16 位十六进制，杜绝索引污染导致的路径穿越 */
function safeRuleFileName(key: string): string {
  const id: string = key.replace(/^hiker:/, '');
  return /^[0-9a-f]{16}$/.test(id) ? id : '';
}

export function loadHikerIndex(): HikerIndexEntry[] {
  const raw: string = readTextAllowMissing(indexPath());
  if (raw.length === 0) return [];
  try {
    const arr: Object[] = JSON.parse(raw) as Object[];
    if (!Array.isArray(arr)) return [];
    const out: HikerIndexEntry[] = [];
    for (const item of arr) {
      const o: Record<string, Object> = item as Record<string, Object>;
      const key: string = typeof o['key'] === 'string' ? o['key'] as string : '';
      if (safeRuleFileName(key).length === 0) continue;
      out.push({
        key: key,
        name: typeof o['name'] === 'string' ? o['name'] as string : key,
        version: typeof o['version'] === 'string' ? o['version'] as string : '',
        type: typeof o['type'] === 'string' ? (o['type'] as string).trim().toLowerCase() : '',
        enabled: o['enabled'] !== false,
        updatedAt: typeof o['updatedAt'] === 'number' ? o['updatedAt'] as number : 0,
        bytes: typeof o['bytes'] === 'number' ? o['bytes'] as number : 0,
      });
    }
    return out;
  } catch (_e) {
    return [];
  }
}

function saveHikerIndex(entries: HikerIndexEntry[]): void {
  writeTextAtomic(indexPath(), JSON.stringify(entries));
}

function parseRuleJson(text: string): Record<string, Object> | null {
  try {
    const obj: Object = JSON.parse(text);
    if (obj !== null && typeof obj === 'object' && !(obj instanceof Array)) {
      return obj as Record<string, Object>;
    }
  } catch (_e) {}
  return null;
}

function ruleTitle(obj: Record<string, Object>, fallback: string): string {
  const t: Object | undefined = obj['title'];
  return typeof t === 'string' && (t as string).trim().length > 0 ? (t as string).trim() : fallback;
}

function ruleVersion(obj: Record<string, Object>): string {
  const v: Object | undefined = obj['version'];
  return typeof v === 'string' || typeof v === 'number' ? String(v) : '';
}

/** 线路仅保留视频/音频类海阔规则；music 归入音频 */
const HIKER_LINE_TYPES: string[] = ['video', 'audio', 'music'];

/** 视频/剧集类布局样式（Hiker col_type）：movie_* / tv_* 等承载影视卡片 */
function isVideoColType(value: Object | undefined): boolean {
  if (typeof value !== 'string') return false;
  const c: string = (value as string).trim().toLowerCase();
  if (c.length === 0) return false;
  return c === 'video' || c.startsWith('movie_') || c.startsWith('tv_') || c.startsWith('video_')
    || c.startsWith('short_') || c.startsWith('drama_') || c.startsWith('anime_');
}

/** 规则自身是否带视频布局信号（用于识别 type=other 但实际承载影视内容的规则） */
function ruleHasVideoLayout(obj: Record<string, Object>): boolean {
  if (isVideoColType(obj['col_type']) || isVideoColType(obj['sdetail_col_type'])) return true;
  const pages: Object | undefined = obj['pages'];
  if (Array.isArray(pages)) {
    for (const p of pages as Object[]) {
      if (p !== null && typeof p === 'object') {
        const rec: Record<string, Object> = p as Record<string, Object>;
        if (isVideoColType(rec['col_type'])) return true;
      }
    }
  }
  return false;
}

/** 汇总规则中所有字符串字段（含 pages 子对象），仅用于关键词判定，不执行脚本 */
function collectRuleText(obj: Record<string, Object>): string {
  const parts: string[] = [];
  for (const key of Object.keys(obj)) {
    const v: Object | undefined = obj[key];
    if (typeof v === 'string') {
      parts.push(v as string);
    } else if (Array.isArray(v)) {
      for (const sub of v as Object[]) {
        if (sub !== null && typeof sub === 'object') {
          const rec: Record<string, Object> = sub as Record<string, Object>;
          for (const sk of Object.keys(rec)) {
            const sv: Object | undefined = rec[sk];
            if (typeof sv === 'string') parts.push(sv as string);
          }
        }
      }
    }
  }
  return parts.join('\n').toLowerCase();
}

/** 直播规则专属特征（频道源数组、直播专用协议、频道接口） */
function ruleHasStrongLiveSignal(obj: Record<string, Object>): boolean {
  const text: string = collectRuleText(obj);
  if (/livesource|livesourcename|kdsvod:\/\/|htmlplay:\/\/|get_channel\.php|get_source\.php/.test(text)) {
    return true;
  }
  const cls: string = (typeof obj['class_name'] === 'string' ? obj['class_name'] as string : '')
    + (typeof obj['class_url'] === 'string' ? obj['class_url'] as string : '');
  return /央视/.test(cls) && /卫视/.test(cls) && /直播|频道|iptv|m3u8/i.test(text);
}

/** 直播规则组合特征（频道分类 + m3u8/live 语义） */
function ruleHasLiveSignal(obj: Record<string, Object>): boolean {
  if (ruleHasStrongLiveSignal(obj)) return true;
  const text: string = collectRuleText(obj);
  const cls: string = (typeof obj['class_name'] === 'string' ? obj['class_name'] as string : '')
    + (typeof obj['class_url'] === 'string' ? obj['class_url'] as string : '');
  const hasChannelClass: boolean = /央视|卫视|电视台|电视频道/.test(cls);
  return hasChannelClass && /m3u8|直播频道|iptv|hls/i.test(text);
}

/** 规则类别：缺省按 video 兼容早期无 type 字段的规则；
 * type=all/other 且带直播特征时推断为 live（供直播列表消费），
 * 其中 type=other 且带影视布局时仍按 video 处理 */
export function hikerRuleTypeOf(obj: Record<string, Object>): string {
  const t: Object | undefined = obj['type'];
  const s: string = typeof t === 'string' ? (t as string).trim().toLowerCase() : '';
  if (s.length === 0) return 'video';
  if (s === 'all') {
    if (ruleHasStrongLiveSignal(obj)) return 'live';
    if (ruleHasVideoLayout(obj)) return 'video';
    if (ruleHasLiveSignal(obj)) return 'live';
    return s;
  }
  if (s === 'other') {
    if (ruleHasVideoLayout(obj)) return 'video';
    if (ruleHasLiveSignal(obj)) return 'live';
  }
  return s;
}

/** 该类别是否支持写入海阔线路（视频 / 音频；live 走直播列表） */
export function isHikerLineType(type: string): boolean {
  const t: string = type.trim().toLowerCase();
  return t.length === 0 || HIKER_LINE_TYPES.indexOf(t) >= 0;
}

/** 该类别是否允许导入并存入本地规则库（含直播类，供直播列表消费） */
export function isHikerStoredType(type: string): boolean {
  return isHikerLineType(type) || type.trim().toLowerCase() === 'live';
}

/** 规则是否属于可写入视频/音频线路的海阔规则 */
export function isHikerRuleSupported(obj: Record<string, Object>): boolean {
  return isHikerLineType(hikerRuleTypeOf(obj));
}

/** 规则是否属于可存入本地规则库的海阔规则（含直播） */
export function isHikerRuleStorable(obj: Record<string, Object>): boolean {
  return isHikerStoredType(hikerRuleTypeOf(obj));
}

/** 规则类别显示名 */
export function hikerRuleTypeLabel(type: string): string {
  const t: string = type.trim().toLowerCase();
  if (t.length === 0 || t === 'video') return '视频';
  if (t === 'audio' || t === 'music') return '音频';
  if (t === 'read' || t === 'book' || t === 'novel') return '阅读';
  if (t === 'news') return '新闻';
  if (t === 'cartoon' || t === 'comic') return '漫画';
  if (t === 'live') return '直播';
  if (t === 'all') return '综合';
  if (t === 'tool') return '工具';
  return t;
}

/** 非视频/音频规则提示文本：名称（类别） */
export function unsupportedHikerRuleLabel(obj: Record<string, Object>, fallback: string): string {
  return ruleTitle(obj, fallback) + '（' + hikerRuleTypeLabel(hikerRuleTypeOf(obj)) + '）';
}

/** 提取云口令 ID；云5 为二段 云5oooole/<id>（或 cmd.im/<id>），云6 为三段 云6oooole/xxxxxx/<id> */
export function parseHikerCloudCode(code: string): string {
  const t: string = code.trim();
  const m5: RegExpMatchArray | null = t.match(/^(?:云5oooole\/|https?:\/\/cmd\.im\/)([A-Za-z0-9]+)/i);
  if (m5 !== null && m5.length >= 2) return m5[1];
  const m6: RegExpMatchArray | null = t.match(/^云6oooole\/[A-Za-z0-9]+\/([A-Za-z0-9]+)/i);
  if (m6 !== null && m6.length >= 2) return m6[1];
  const m6url: RegExpMatchArray | null = t.match(/^https?:\/\/pasteme\.tyrantg\.com\/xxxxxx\/([A-Za-z0-9]+)/i);
  if (m6url !== null && m6url.length >= 2) return m6url[1];
  return '';
}

/** 是否为云5（CmdImporter / cmd.im）口令 */
export function isHikerCloud5Code(code: string): boolean {
  const t: string = code.trim();
  return /^云5oooole\/[A-Za-z0-9]+/i.test(t) || /^https?:\/\/cmd\.im\/[A-Za-z0-9]+/i.test(t);
}

/**
 * 从任意粘贴文本中按顺序提取全部唯一海阔云口令。
 * 自动忽略「小程序：xxx」等说明行、空行与标点，并按「版本 + ID」去重（同一口令只出现一次）。
 */
export function extractHikerCloudCodes(text: string): HikerCloudCodeEntry[] {
  const src: string = text === undefined || text === null ? '' : text;
  const out: HikerCloudCodeEntry[] = [];
  const seen: Record<string, boolean> = {};
  const re: RegExp = /云6oooole\/([A-Za-z0-9]+)\/([A-Za-z0-9]+)|云5oooole\/([A-Za-z0-9]+)|https?:\/\/cmd\.im\/([A-Za-z0-9]+)/gi;
  let m: RegExpExecArray | null = re.exec(src);
  while (m !== null) {
    let version: string = '6';
    let id: string = '';
    let code: string = '';
    if (m[1] !== undefined && m[2] !== undefined) {
      version = '6';
      id = m[2];
      code = '云6oooole/' + m[1] + '/' + id;
    } else if (m[3] !== undefined) {
      version = '5';
      id = m[3];
      code = '云5oooole/' + id;
    } else if (m[4] !== undefined) {
      version = '5';
      id = m[4];
      code = 'https://cmd.im/' + id;
    }
    const dedupe: string = version + '|' + id;
    if (id.length > 0 && seen[dedupe] !== true) {
      seen[dedupe] = true;
      out.push({ code: code, id: id, version: version });
    }
    m = re.exec(src);
  }
  return out;
}

/** 解码 cmd.im 页面正文中的常见 HTML 实体 */
function decodeHtmlEntities(text: string): string {
  let out: string = text;
  out = out.replace(/&amp;/g, '&');
  out = out.replace(/&lt;/g, '<');
  out = out.replace(/&gt;/g, '>');
  out = out.replace(/&quot;/g, '"');
  out = out.replace(/&#39;/g, "'");
  out = out.replace(/&apos;/g, "'");
  out = out.replace(/&nbsp;/g, ' ');
  return out;
}

/** 从 cmd.im 笔记页提取 test_box 正文（即海阔口令原文，非 JSON 信封） */
function extractCmdImText(html: string): string {
  const startTag: string = '<div class="test_box">';
  const from: number = html.indexOf(startTag);
  if (from < 0) return '';
  const bodyStart: number = from + startTag.length;
  const end: number = html.indexOf('</div>', bodyStart);
  if (end < 0) return '';
  let body: string = html.substring(bodyStart, end).trim();
  // 书签类纯 HTML 内容没有海阔口令标记，需剥离标签取文本；口令类内容保留原样
  if (body.indexOf('￥') < 0 && body.indexOf('@import=js:') < 0 && body.indexOf('<') >= 0) {
    body = body.replace(/<[^>]+>/g, ' ');
  }
  return decodeHtmlEntities(body).trim();
}

/** 拉取云5口令内容（GET https://cmd.im/<id>，正文为口令文本） */
export async function fetchHikerCloud5Payload(id: string): Promise<string> {
  if (!/^[A-Za-z0-9]+$/.test(id)) throw fail('非法云5口令 ID');
  const client: http.HttpRequest = http.createHttp();
  try {
    const resp: http.HttpResponse = await client.request(CLOUD5_API_BASE + id, {
      method: http.RequestMethod.GET,
      header: { 'User-Agent': 'Mozilla/5.0', 'Accept': 'text/html,application/xhtml+xml,*/*;q=0.8' },
      connectTimeout: 15000,
      readTimeout: 20000,
      expectDataType: http.HttpDataType.STRING,
    });
    if (resp.responseCode !== 200) throw fail('云5口令请求失败 HTTP ' + resp.responseCode);
    const body: string = typeof resp.result === 'string' ? resp.result : String(resp.result);
    if (body.length > MAX_RULE_BYTES * 2) throw fail('云5口令响应超过大小限制');
    const payload: string = extractCmdImText(body);
    if (payload.length === 0) throw fail('云5口令页面未找到正文内容');
    return payload;
  } finally {
    client.destroy();
  }
}

/** 拉取云口令内容（带 Hiker 要求的 Referer） */
export async function fetchHikerCloudPayload(id: string): Promise<string> {
  if (!/^[A-Za-z0-9]+$/.test(id)) throw fail('非法云口令 ID');
  const client: http.HttpRequest = http.createHttp();
  try {
    const resp: http.HttpResponse = await client.request(CLOUD_API_BASE + id, {
      method: http.RequestMethod.GET,
      header: { 'Referer': CLOUD_REFERER, 'User-Agent': 'Mozilla/5.0' },
      connectTimeout: 15000,
      readTimeout: 20000,
      expectDataType: http.HttpDataType.STRING,
    });
    if (resp.responseCode !== 200) throw fail('云口令请求失败 HTTP ' + resp.responseCode);
    const body: string = typeof resp.result === 'string' ? resp.result : String(resp.result);
    if (body.length > MAX_RULE_BYTES * 2) throw fail('云口令响应超过大小限制');
    const json: Object = JSON.parse(body);
    const data: Object = (json as Record<string, Object>)['data'];
    if (typeof data !== 'string' || data.length === 0) throw fail('云口令响应缺少 data 字段');
    if (data.length > MAX_RULE_BYTES * 2) throw fail('云口令内容超过大小限制');
    return data;
  } finally {
    client.destroy();
  }
}

export interface HikerImportProtocol {
  kind: string;
  payload: string;
  /** @import=js: 专用：标记前一行内容（作为 input 变量） */
  input?: string;
  /** @import=js: 专用：标记后的 JS 文本 */
  script?: string;
}

/** 一条可导入的海阔口令（云口令 / ￥xxx￥ 协议 / @import=js:） */
export interface HikerImportEntry {
  /** cloud6 / cloud5 / 协议标识 / @import=js: */
  kind: string;
  /** 用于提示与失败列表的规范化口令文本 */
  code: string;
  payload: string;
  cloudId?: string;
  cloudVersion?: string;
  input?: string;
  script?: string;
}

/**
 * 手册 §08 help_auto_import.json 的 17 类标识 + 官方源码 AutoImportHelper 里的扩展标识。
 * 顺序上长标识在前，避免 home_rule 抢先匹配 home_rule_url / home_rule_v2。
 */
const IMPORT_PROTOCOLS: string[] = [
  'home_rule_url', 'home_rule_v2', 'home_rule',
  'search_engine_url', 'search_engine_v2',
  'js_url', 'ad_url_rule', 'ad_subscribe_url', 'ad_block_url',
  'bookmark', 'bookmark_url', 'file_url',
  'fast_play_urls', 'xt_dialog_rules', 'home_sub',
  'publish_account', 'publish', 'page_detail', 'projection_screen', 'xiu_tan',
  'require_url', 'web-proxy'
];

/** 正常产出视频规则的协议（其余协议本应用无对应子系统，导入时明确说明原因） */
const RULE_IMPORT_KINDS: string[] = ['home_rule_url', 'home_sub', 'home_rule_v2', 'home_rule'];

interface HikerMarkerHit {
  kind: string;
  index: number;
  markerLen: number;
  sep: string;
}

function findProtocolHits(text: string, includeImportJs: boolean): HikerMarkerHit[] {
  const hits: HikerMarkerHit[] = [];
  for (const kind of IMPORT_PROTOCOLS) {
    for (const sep of ['￥', '$']) {
      const marker: string = sep + kind + sep;
      let from: number = 0;
      while (from < text.length) {
        const idx: number = text.indexOf(marker, from);
        if (idx < 0) break;
        hits.push({ kind: kind, index: idx, markerLen: marker.length, sep: sep });
        from = idx + marker.length;
      }
    }
  }
  if (includeImportJs) {
    const tag: string = '@import=js:';
    let from: number = 0;
    while (from < text.length) {
      const idx: number = text.indexOf(tag, from);
      if (idx < 0) break;
      hits.push({ kind: '@import=js:', index: idx, markerLen: tag.length, sep: '' });
      from = idx + tag.length;
    }
  }
  hits.sort((a: HikerMarkerHit, b: HikerMarkerHit): number => {
    if (a.index !== b.index) return a.index - b.index;
    if (a.markerLen !== b.markerLen) return b.markerLen - a.markerLen;
    return a.kind.length - b.kind.length;
  });
  // 剔除同位置被更长标识覆盖的短命中（如 ￥home_rule￥ 落在 ￥home_rule_url￥ 内不会出现，
  // 但半角/全角混用时可能出现交叉）
  const out: HikerMarkerHit[] = [];
  for (const h of hits) {
    const prev: HikerMarkerHit | undefined = out.length > 0 ? out[out.length - 1] : undefined;
    if (prev !== undefined && h.index < prev.index + prev.markerLen) continue;
    out.push(h);
  }
  return out;
}

function payloadAtHit(text: string, hit: HikerMarkerHit): string {
  const start: number = hit.index + hit.markerLen;
  let raw: string;
  if (hit.sep === '￥') {
    const end: number = text.indexOf('￥', start);
    raw = end < 0 ? text.substring(start) : text.substring(start, end);
  } else {
    // 半角 $ 分隔时，payload 可能包含 $（JS/JSON），取到行尾或下一个全角 ￥
    let end: number = text.length;
    const nl: number = text.indexOf('\n', start);
    if (nl >= 0 && nl < end) end = nl;
    const cr: number = text.indexOf('\r', start);
    if (cr >= 0 && cr < end) end = cr;
    const full: number = text.indexOf('￥', start);
    if (full >= 0 && full < end) end = full;
    raw = text.substring(start, end);
  }
  raw = raw.trim();
  // URL 型载荷后常跟「，支持单个规则...」说明或换行后的「小程序：xxx」，截断到空白/标点前
  if (/^(https?:\/\/|hiker:\/\/)/i.test(raw)) {
    const m: RegExpMatchArray | null = raw.match(/^[^\s，,。；;]+/);
    if (m !== null) raw = m[0];
  }
  return raw;
}

function importJsAtHit(text: string, hit: HikerMarkerHit): HikerImportProtocol {
  const before: string = text.substring(0, hit.index);
  let lineStart: number = before.lastIndexOf('\n');
  const cr: number = before.lastIndexOf('\r');
  if (cr > lineStart) lineStart = cr;
  const input: string = (lineStart >= 0 ? before.substring(lineStart + 1) : before).trim();
  const script: string = text.substring(hit.index + hit.markerLen).trim();
  return { kind: '@import=js:', payload: input, input: input, script: script };
}

/** 识别 ￥xxx￥ / $xxx$ 口令或 @import=js:，返回首个协议的载荷 */
export function detectHikerImportProtocol(text: string): HikerImportProtocol {
  const trimmed: string = text.trim();
  const hits: HikerMarkerHit[] = findProtocolHits(trimmed, true);
  if (hits.length === 0) return { kind: '', payload: '' };
  const hit: HikerMarkerHit = hits[0];
  if (hit.kind === '@import=js:') return importJsAtHit(trimmed, hit);
  return { kind: hit.kind, payload: payloadAtHit(trimmed, hit) };
}

interface HikerIndexedEntry {
  index: number;
  entry: HikerImportEntry;
}

/**
 * 从整段分享文本中按出现顺序提取全部唯一口令：云口令、17 类 ￥xxx￥ 协议、@import=js:。
 * 供配置地址批量导入与校验使用；同一口令只保留一次。
 */
export function extractHikerImportEntries(text: string): HikerImportEntry[] {
  const src: string = text === undefined || text === null ? '' : text;
  const items: HikerIndexedEntry[] = [];
  const seen: Record<string, boolean> = {};
  // 云口令（云6 三段 / 云5 二段 / cmd.im 直链）
  const re: RegExp = /云6oooole\/([A-Za-z0-9]+)\/([A-Za-z0-9]+)|云5oooole\/([A-Za-z0-9]+)|https?:\/\/cmd\.im\/([A-Za-z0-9]+)/gi;
  let m: RegExpExecArray | null = re.exec(src);
  while (m !== null) {
    let version: string = '6';
    let id: string = '';
    let code: string = '';
    if (m[1] !== undefined && m[2] !== undefined) {
      version = '6';
      id = m[2];
      code = '云6oooole/' + m[1] + '/' + id;
    } else if (m[3] !== undefined) {
      version = '5';
      id = m[3];
      code = '云5oooole/' + id;
    } else if (m[4] !== undefined) {
      version = '5';
      id = m[4];
      code = 'https://cmd.im/' + id;
    }
    const dedupe: string = 'cloud|' + version + '|' + id;
    if (id.length > 0 && seen[dedupe] !== true) {
      seen[dedupe] = true;
      const cloudEntry: HikerImportEntry = {
        kind: 'cloud' + version,
        code: code,
        payload: id,
        cloudId: id,
        cloudVersion: version
      };
      const item: HikerIndexedEntry = { index: m.index, entry: cloudEntry };
      items.push(item);
    }
    m = re.exec(src);
  }
  // ￥xxx￥ / $xxx$ / @import=js:
  const hits: HikerMarkerHit[] = findProtocolHits(src, true);
  for (const hit of hits) {
    let entry: HikerImportEntry;
    if (hit.kind === '@import=js:') {
      const p: HikerImportProtocol = importJsAtHit(src, hit);
      entry = {
        kind: '@import=js:', code: '@import=js:' + (p.input ?? ''),
        payload: p.payload, input: p.input, script: p.script
      };
    } else {
      const payload: string = payloadAtHit(src, hit);
      entry = {
        kind: hit.kind,
        code: '￥' + hit.kind + '￥' + (payload.length > 80 ? payload.substring(0, 77) + '...' : payload),
        payload: payload
      };
    }
    const dedupe: string = 'proto|' + entry.kind + '|' + entry.payload + '|' + (entry.script ?? '');
    if (seen[dedupe] !== true) {
      seen[dedupe] = true;
      const item: HikerIndexedEntry = { index: hit.index, entry: entry };
      items.push(item);
    }
  }
  items.sort((a: HikerIndexedEntry, b: HikerIndexedEntry): number => a.index - b.index);
  return items.map((x: HikerIndexedEntry): HikerImportEntry => x.entry);
}

/** 解 base64://@name@payload，或从手册任一 ￥xxx￥ 口令里提取 */
export function decodeHikerBase64Rule(text: string): HikerDecodedRule | null {
  const trimmed: string = text.trim();
  let payload: string = trimmed;
  const proto: HikerImportProtocol = detectHikerImportProtocol(trimmed);
  if (proto.kind.length > 0 && proto.kind !== '@import=js:') {
    payload = proto.payload;
  }
  const m: RegExpMatchArray | null = payload.match(/base64:\/\/@([^@]+)@([\s\S]+)$/);
  if (m === null || m.length < 3) return null;
  const bytes: Uint8Array = new util.Base64().decodeSync(m[2].trim().replace(/\s+/g, ''));
  const json: string = new util.TextDecoder('utf-8').decodeToString(bytes);
  const decoded: HikerDecodedRule = { name: m[1].trim(), json: json };
  return decoded;
}

export interface HikerRuleRef {
  title: string;
  url: string;
}

export interface HikerPayloadParse {
  rules: Record<string, Object>[];
  refs: HikerRuleRef[];
}

function isRuleObject(obj: Record<string, Object>): boolean {
  const keys: string[] = Object.keys(obj);
  return keys.indexOf('find_rule') >= 0 || keys.indexOf('pages') >= 0 || keys.indexOf('searchFind') >= 0;
}

function tryParseJson(text: string): Object | null {
  try {
    return JSON.parse(text) as Object;
  } catch (_e) {
    return null;
  }
}

function tryDecodeRuleRef(value: string): string {
  const s: string = value.trim();
  if (s.startsWith('rule://')) {
    try {
      const bytes: Uint8Array = new util.Base64().decodeSync(s.substring('rule://'.length).replace(/\s+/g, ''));
      return new util.TextDecoder('utf-8').decodeToString(bytes).trim();
    } catch (_e) {
      return '';
    }
  }
  return '';
}

function normalizeEmbeddedRule(obj: Record<string, Object>, raw: string, fallback: string): string {
  let s: string = raw.trim();
  if (s.length === 0) return '';
  if (s.startsWith('rule://')) {
    s = tryDecodeRuleRef(s).trim();
  }
  const proto: HikerImportProtocol = detectHikerImportProtocol(s);
  if (proto.kind.length > 0 && proto.kind !== '@import=js:') {
    s = proto.payload.trim();
    if (s.startsWith('rule://')) s = tryDecodeRuleRef(s).trim();
  }
  if (s.startsWith('base64://')) {
    const d: HikerDecodedRule | null = decodeHikerBase64Rule(s);
    if (d !== null) s = d.json.trim();
  }
  if (typeof obj['title'] !== 'string' && fallback.length > 0) obj['title'] = fallback;
  return s;
}

const WRAPPER_KEYS: string[] = [
  'home_rule_url', 'rules', 'ruleList', 'rulelist', 'rule_list', 'data', 'list',
  'items', 'sub', 'collections', 'result', 'content', 'rows', 'records', 'body'
];

function walkRuleNode(node: Object | null, fallback: string, depth: number, out: HikerPayloadParse): void {
  if (node === null || node === undefined) return;
  if (out.rules.length >= MAX_RULE_IMPORT || depth > 7) return;
  if (Array.isArray(node)) {
    for (const item of node as Object[]) {
      if (out.rules.length >= MAX_RULE_IMPORT) break;
      walkRuleNode(item, fallback, depth + 1, out);
    }
    return;
  }
  if (typeof node !== 'object') return;
  const o: Record<string, Object> = node as Record<string, Object>;
  if (isRuleObject(o)) {
    if (typeof o['title'] !== 'string' || (o['title'] as string).trim().length === 0) {
      if (fallback.length > 0) o['title'] = fallback;
    }
    out.rules.push(o);
    return;
  }
  // 合集/仓库条目里常见 { title, rule: "rule://..." / "￥home_rule￥..." / "{...}" }
  const embedded: Object | undefined = o['rule'];
  if (typeof embedded === 'string' && depth < 4) {
    const s: string = normalizeEmbeddedRule(o, embedded as string, fallback);
    const entryNameVal: Object | undefined = o['title'] ?? o['name'];
    const entryName: string = typeof entryNameVal === 'string' && (entryNameVal as string).trim().length > 0
      ? (entryNameVal as string).trim() : fallback;
    if (s.startsWith('{') || s.startsWith('[')) {
      const parsed: Object | null = tryParseJson(s);
      if (parsed !== null) walkRuleNode(parsed, entryName, depth + 1, out);
      return;
    }
  }
  let hasWrapper: boolean = false;
  for (const key of WRAPPER_KEYS) {
    const val: Object | undefined = o[key];
    if (val === undefined || val === null) continue;
    hasWrapper = true;
    if (typeof val === 'string') {
      const s: string = (val as string).trim();
      if (s.startsWith('{') || s.startsWith('[')) {
        const parsed: Object | null = tryParseJson(s);
        if (parsed !== null) walkRuleNode(parsed, fallback, depth + 1, out);
      }
    } else if (typeof val === 'object') {
      walkRuleNode(val, fallback, depth + 1, out);
    }
  }
  // 合集索引条目 { title, url }：没有规则字段也没有包装字段时作为待拉取引用
  if (!hasWrapper && depth < 3 && out.refs.length < MAX_RULE_REFS) {
    const urlVal: Object | undefined = o['url'] ?? o['link'] ?? o['ruleUrl'];
    if (typeof urlVal === 'string' && /^https?:\/\//i.test((urlVal as string).trim())) {
      const nameVal: Object | undefined = o['title'] ?? o['name'];
      const name: string = typeof nameVal === 'string' && (nameVal as string).trim().length > 0
        ? (nameVal as string).trim() : fallback;
      out.refs.push({ title: name, url: (urlVal as string).trim() });
    }
  }
}

/**
 * 纯同步解析：把规则原文（base64 口令 / 单规则 / 数组 / 常见合集包装 / 索引链接）拆成
 * 规则对象列表与待拉取 URL 引用。导入与离线测试共用。
 */
export function parseHikerPayloadText(text: string, fallback: string = ''): HikerPayloadParse {
  const out: HikerPayloadParse = { rules: [], refs: [] };
  const trimmed: string = text.trim();
  if (trimmed.length === 0 || trimmed.length > MAX_RULE_BYTES * 2) return out;
  // 下载内容本身就是分享口令文本（如「海阔视界，小程序规则￥home_rule￥{...}」）
  if (!trimmed.startsWith('{') && !trimmed.startsWith('[') && !trimmed.startsWith('base64://')) {
    const wrapped: HikerImportProtocol = detectHikerImportProtocol(trimmed);
    if (wrapped.kind.length > 0 && wrapped.kind !== '@import=js:' && wrapped.payload.length > 0) {
      if (wrapped.payload.startsWith('base64://')) return parseHikerPayloadText(wrapped.payload, fallback);
      const innerParsed: Object | null = tryParseJson(wrapped.payload);
      if (innerParsed !== null) {
        walkRuleNode(innerParsed, fallback, 0, out);
        return out;
      }
    }
  }
  const decoded: HikerDecodedRule | null = decodeHikerBase64Rule(trimmed);
  if (decoded !== null) {
    if (decoded.json.length > MAX_RULE_BYTES * 2) return out;
    const parsed: Object | null = tryParseJson(decoded.json);
    if (parsed !== null) {
      walkRuleNode(parsed, decoded.name.length > 0 ? decoded.name : fallback, 0, out);
    }
    return out;
  }
  const parsed: Object | null = tryParseJson(trimmed);
  if (parsed !== null) {
    walkRuleNode(parsed, fallback, 0, out);
  }
  return out;
}

/** 从单段文本或 JSON 中抽取 1~N 条规则对象（B4） */
function extractRulesFromText(text: string): Record<string, Object>[] {
  return parseHikerPayloadText(text).rules;
}

/** 落盘一条规则并按 key/version 去重更新 */
function storeOneRule(obj: Record<string, Object>, fallbackName: string): string {
  const json: string = JSON.stringify(obj);
  const key: string = hikerRuleKey(json);
  const path: string = rulesDir() + '/' + key.substring(6) + '.json';
  writeTextAtomic(path, json);
  const entries: HikerIndexEntry[] = loadHikerIndex().filter((e: HikerIndexEntry): boolean => e.key !== key);
  entries.unshift({
    key: key,
    name: ruleTitle(obj, fallbackName),
    version: ruleVersion(obj),
    type: hikerRuleTypeOf(obj),
    enabled: true,
    updatedAt: Date.now(),
    bytes: json.length,
  });
  saveHikerIndex(entries.slice(0, MAX_COLLECTION));
  return ruleTitle(obj, fallbackName);
}

/** 合并落盘一组已解析规则（按内容 key 去重），返回导入结果；非视频/音频类规则不写入线路 */
function storeRulesList(objs: Record<string, Object>[], fallbackName: string): HikerImportResult {
  if (objs.length === 0) {
    return { ok: false, imported: [], skipped: 0, error: '未解析到海阔规则（需含 find_rule/pages/searchFind 字段）' };
  }
  const names: string[] = [];
  const ruleKeys: string[] = [];
  const unsupported: string[] = [];
  const seen: Record<string, boolean> = {};
  let skipped: number = 0;
  for (const obj of objs) {
    if (names.length + skipped + unsupported.length >= MAX_RULE_IMPORT) break;
    if (!isRuleObject(obj)) {
      skipped++;
      continue;
    }
    if (!isHikerRuleStorable(obj)) {
      const label: string = unsupportedHikerRuleLabel(obj, fallbackName);
      if (unsupported.indexOf(label) < 0) unsupported.push(label);
      continue;
    }
    const json: string = JSON.stringify(obj);
    const key: string = hikerRuleKey(json);
    if (seen[key] === true) continue;
    seen[key] = true;
    if (ruleKeys.length >= MAX_COLLECTION) break;
    names.push(storeOneRule(obj, fallbackName));
    ruleKeys.push(key);
  }
  if (names.length === 0) {
    if (unsupported.length > 0) {
      return {
        ok: false, imported: [], keys: [], skipped: skipped, unsupported: unsupported,
        error: '非视频类线路不支持（仅支持视频/音频类海阔规则）：' + unsupported.join('、')
      };
    }
    return { ok: false, imported: [], skipped: skipped, error: '规则缺少 find_rule/pages/searchFind 字段' };
  }
  return { ok: true, imported: names, keys: ruleKeys, skipped: skipped, unsupported: unsupported, error: '' };
}

/** 导入文本（单个规则 / base64 口令 / JSON 数组 / 常见合集包装），返回导入结果 */
export function importHikerRuleText(text: string): HikerImportResult {
  if (text.trim().length === 0) return { ok: false, imported: [], skipped: 0, error: '导入内容为空' };
  const parsed: HikerPayloadParse = parseHikerPayloadText(text);
  if (parsed.rules.length === 0) {
    return { ok: false, imported: [], skipped: 0, error: '无法识别的海阔规则格式' };
  }
  return storeRulesList(parsed.rules, '海阔规则');
}

/** 拉取通用规则直链（用于 home_rule_url / home_sub 等） */
async function fetchHikerUrlPayload(url: string): Promise<string> {
  if (!/^https?:\/\//i.test(url)) throw fail('非法规则直链');
  const client: http.HttpRequest = http.createHttp();
  try {
    const resp: http.HttpResponse = await client.request(url, {
      method: http.RequestMethod.GET,
      header: { 'User-Agent': 'Mozilla/5.0' },
      connectTimeout: 15000,
      readTimeout: 20000,
      expectDataType: http.HttpDataType.STRING,
    });
    if (resp.responseCode !== 200) throw fail('规则直链请求失败 HTTP ' + resp.responseCode);
    const body: string = typeof resp.result === 'string' ? resp.result : String(resp.result);
    if (body.length > MAX_RULE_BYTES) throw fail('规则内容超过 4MB 限制');
    return body;
  } finally {
    client.destroy();
  }
}

/** 读取 hiker://files/ 公开文件（与 HikerStore rootDir/files 一致） */
function readHikerPublicText(uri: string): string {
  const prefix: string = 'hiker://files/';
  if (!uri.startsWith(prefix)) throw fail('仅支持 hiker://files/ 本地文件');
  const rel: string = uri.substring(prefix.length).replace(/^\/+/, '');
  if (rel.length === 0 || rel.includes('..') || rel.includes('\\')) throw fail('非法海阔文件路径');
  const path: string = contextOf().filesDir + '/hiker/files/' + rel;
  const text: string = readTextAllowMissing(path);
  if (text.length === 0) throw fail('海阔本地文件不存在或为空：' + uri);
  return text;
}

/** 写入 hiker://files/ 公开文件（规则运行时 readFile/writeFile 可见） */
function writeHikerPublicText(target: string, text: string): string {
  let rel: string = target.trim();
  if (rel.startsWith('hiker://files/')) rel = rel.substring('hiker://files/'.length);
  rel = rel.replace(/^\/+/, '');
  if (rel.length === 0 || rel.includes('..') || rel.includes('\\')) throw fail('非法海阔文件路径');
  if (text.length > MAX_RULE_BYTES) throw fail('写入内容超过 4MB 限制');
  const full: string = contextOf().filesDir + '/hiker/files/' + rel;
  const parent: string = full.substring(0, full.lastIndexOf('/'));
  if (parent.length > 0) ensureDir(parent);
  writeTextAtomic(full, text);
  return 'hiker://files/' + rel;
}

/**
 * 异步解析规则载荷：同步解析出规则与「合集索引链接」，再逐个拉取索引链接（最多 24 个）。
 * 兼容 rulelist.json 返回的数组、{data:{list}}、{ruleList}、{rules}、{title,url} 索引等形态。
 */
async function collectRulesFromPayload(payload: string, fallback: string): Promise<Record<string, Object>[]> {
  const first: HikerPayloadParse = parseHikerPayloadText(payload, fallback);
  const rules: Record<string, Object>[] = first.rules.slice();
  const refs: HikerRuleRef[] = first.refs.slice();
  let index: number = 0;
  while (index < refs.length && index < MAX_RULE_REFS && rules.length < MAX_RULE_IMPORT) {
    const ref: HikerRuleRef = refs[index];
    index++;
    try {
      let body: string = await fetchHikerUrlPayload(ref.url);
      const proto: HikerImportProtocol = detectHikerImportProtocol(body);
      if (proto.kind.length > 0 && proto.kind !== '@import=js:') {
        body = proto.payload;
        if (/^https?:\/\//i.test(body)) body = await fetchHikerUrlPayload(body);
      }
      const parsed: HikerPayloadParse = parseHikerPayloadText(body, ref.title);
      for (const r of parsed.rules) {
        if (rules.length >= MAX_RULE_IMPORT) break;
        rules.push(r);
      }
      for (const sub of parsed.refs) {
        if (refs.length >= MAX_RULE_REFS) break;
        refs.push(sub);
      }
    } catch (_e) {
      // 单个索引拉取失败不影响其余合集规则；全部失败时由调用方提示
    }
  }
  return rules;
}

/** 非规则类协议：本应用没有对应子系统，明确说明原因而不是静默当作规则 JSON 解析失败 */
function unsupportedReason(kind: string): string {
  if (kind === 'search_engine_url' || kind === 'search_engine_v2') {
    return '搜索引擎规则：本应用搜索为视频源聚合，不含海阔浏览器独立搜索引擎，暂不支持生效';
  }
  if (kind === 'js_url') return '网页插件 js_url：本应用无海阔浏览器插件引擎，暂不支持生效';
  if (kind === 'ad_url_rule' || kind === 'ad_block_url' || kind === 'ad_subscribe_url') {
    return '广告拦截规则：本应用无海阔浏览器广告拦截模块，暂不支持生效';
  }
  if (kind === 'bookmark' || kind === 'bookmark_url') {
    return '书签规则：本应用无海阔书签浏览系统，不能导入为视频源';
  }
  if (kind === 'fast_play_urls' || kind === 'xt_dialog_rules') {
    return '嗅探/快速播放白名单：本应用无海阔浏览器嗅探模块，暂不支持生效';
  }
  if (kind === 'web-proxy') return '浏览器代理 web-proxy：语法与 TVBox 代理不同且本应用无海阔浏览器，暂不支持生效';
  if (kind === 'publish_account' || kind === 'publish') return '云仓库账号/发布：本应用未接入海阔云仓库，暂不支持生效';
  if (kind === 'require_url') return '依赖更新 require_url：本应用规则运行时按需直接加载远程依赖，无独立依赖更新库';
  if (kind === 'page_detail' || kind === 'projection_screen' || kind === 'xiu_tan') {
    return '扩展协议 ' + kind + '：本应用无对应海阔宿主能力，暂不支持生效';
  }
  return '暂不支持的海阔导入协议：' + kind;
}

/** @import=js: 安全白名单：仅执行手册示例中的 fetch(input) 与 writeFile('hiker://files/...', fetch(input)) */
async function importHikerClipboardJs(proto: HikerImportProtocol): Promise<HikerImportResult> {
  const input: string = (proto.input ?? '').trim();
  const script: string = (proto.script ?? '').trim();
  if (input.length === 0) throw fail('@import=js: 缺少 input（标记前一行内容）');
  if (!/^https?:\/\//i.test(input)) throw fail('@import=js: 仅支持 http(s) 输入地址');
  if (/^fetch\(\s*input\s*\)$/.test(script)) {
    const body: string = await fetchHikerUrlPayload(input);
    const rules: Record<string, Object>[] = await collectRulesFromPayload(body, '海阔规则');
    if (rules.length === 0) throw fail('@import=js: fetch(input) 返回内容不是海阔规则');
    return storeRulesList(rules, '海阔规则');
  }
  const m: RegExpMatchArray | null = script.match(
    /^writeFile\(\s*(['"])(hiker:\/\/files\/[^'"]+)\1\s*,\s*fetch\(\s*input\s*\)\s*\)$/);
  if (m !== null && m.length >= 3) {
    const body: string = await fetchHikerUrlPayload(input);
    const saved: string = writeHikerPublicText(m[2], body);
    return { ok: true, imported: [saved], keys: [], skipped: 0, error: '' };
  }
  throw fail('@import=js: 仅放行白名单脚本 fetch(input) / writeFile(\'hiker://files/...\', fetch(input))；其它任意 JS 按 D3 沙箱边界拒绝');
}

/** file_url：hiker://files/<本地路径>@<远程URL> 拉取远程内容写入公开文件 */
async function importHikerFileProtocol(payload: string): Promise<HikerImportResult> {
  const text: string = payload.trim();
  const m: RegExpMatchArray | null = text.match(/^(hiker:\/\/files\/[^@\s]+)@(https?:\/\/\S+)$/i);
  if (m !== null && m.length >= 3) {
    const body: string = await fetchHikerUrlPayload(m[2]);
    const saved: string = writeHikerPublicText(m[1], body);
    return { ok: true, imported: [saved], keys: [], skipped: 0, error: '' };
  }
  if (text.startsWith('hiker://files/')) {
    const body: string = readHikerPublicText(text);
    const rules: Record<string, Object>[] = await collectRulesFromPayload(body, '海阔规则');
    if (rules.length > 0) return storeRulesList(rules, '海阔规则');
  }
  throw fail('file_url 仅支持 hiker://files/<路径>@<URL> 或 hiker://files/ 规则文件');
}

/** 解析云端/规则类口令对应的规则列表（不落盘）；非规则协议返回空数组 */
async function resolveEntryRules(entry: HikerImportEntry): Promise<Record<string, Object>[]> {
  if (entry.kind === 'cloud5') {
    const id: string = entry.cloudId !== undefined && entry.cloudId.length > 0 ? entry.cloudId : entry.payload;
    const payload: string = await fetchHikerCloud5Payload(id);
    return await collectRulesFromPayload(payload, '海阔规则');
  }
  if (entry.kind === 'cloud6') {
    const id: string = entry.cloudId !== undefined && entry.cloudId.length > 0 ? entry.cloudId : entry.payload;
    const payload: string = await fetchHikerCloudPayload(id);
    return await collectRulesFromPayload(payload, '海阔规则');
  }
  if (RULE_IMPORT_KINDS.indexOf(entry.kind) >= 0) {
    let text: string = entry.payload;
    if (text.length === 0) throw fail('口令缺少内容：' + entry.kind);
    if (/^https?:\/\//i.test(text)) text = await fetchHikerUrlPayload(text);
    else if (/^hiker:\/\//i.test(text)) text = readHikerPublicText(text);
    const fallback: string = entry.kind === 'home_sub' ? '海阔订阅规则' : '海阔规则';
    return await collectRulesFromPayload(text, fallback);
  }
  return [];
}

/** 解析并导入一条完整口令条目（云口令 / 规则协议 / 文件写入 / 白名单 @import=js:） */
async function importHikerEntry(entry: HikerImportEntry): Promise<HikerImportResult> {
  if (entry.kind === '@import=js:') {
    return await importHikerClipboardJs({
      kind: '@import=js:', payload: entry.payload, input: entry.input, script: entry.script
    });
  }
  if (entry.kind === 'file_url') return await importHikerFileProtocol(entry.payload);
  if (entry.kind === 'cloud5' || entry.kind === 'cloud6' || RULE_IMPORT_KINDS.indexOf(entry.kind) >= 0) {
    const rules: Record<string, Object>[] = await resolveEntryRules(entry);
    if (rules.length === 0) {
      throw fail(entry.kind.startsWith('cloud')
        ? '云口令内容未解析到海阔规则（需含 find_rule/pages/searchFind）'
        : '未解析到海阔规则（返回内容需为规则 JSON、规则数组或合集索引）');
    }
    return storeRulesList(rules, entry.kind === 'home_sub' ? '海阔订阅规则' : '海阔规则');
  }
  throw fail(unsupportedReason(entry.kind));
}

/** 云口令 / 手册 §08 各类 ￥xxx￥ 口令一键导入 */
export async function importHikerCloudCode(code: string): Promise<HikerImportResult> {
  try {
    const raw: string = code.trim();
    const protoRaw: HikerImportProtocol = detectHikerImportProtocol(raw);
    if (protoRaw.kind === '@import=js:') return await importHikerClipboardJs(protoRaw);
    const clean: string = normalizeConfigAddress(code);
    const entries: HikerImportEntry[] = extractHikerImportEntries(clean);
    if (entries.length > 0) return await importHikerEntry(entries[0]);
    const id: string = parseHikerCloudCode(clean);
    if (id.length > 0) {
      const payload: string = isHikerCloud5Code(clean)
        ? await fetchHikerCloud5Payload(id) : await fetchHikerCloudPayload(id);
      const rules: Record<string, Object>[] = await collectRulesFromPayload(payload, '海阔规则');
      return storeRulesList(rules, '海阔规则');
    }
    throw fail('未识别云口令，格式应为 云5oooole/<id>、云6oooole/xxxxxx/<id> 或 ￥home_rule_url￥URL');
  } catch (e) {
    return { ok: false, imported: [], skipped: 0, error: e instanceof Error ? e.message : String(e) };
  }
}

/** 只解析规则名称与稳定 key，不落盘；用于批量导入前判断重复 */
export function parseHikerRuleKeys(payload: string): HikerRuleKeyPreview[] {
  const objs: Record<string, Object>[] = extractRulesFromText(payload);
  const out: HikerRuleKeyPreview[] = [];
  for (const obj of objs) {
    if (!isRuleObject(obj)) continue;
    const json: string = JSON.stringify(obj);
    out.push({ name: ruleTitle(obj, '海阔规则'), key: hikerRuleKey(json) });
  }
  return out;
}

async function loadHikerCloudCodeMap(): Promise<Record<string, string>> {
  const raw: string = await PreferencesUtil.get(KEY_CLOUD_MAP, '{}');
  try {
    const obj: Object = JSON.parse(raw);
    if (obj !== null && typeof obj === 'object' && !(obj instanceof Array)) {
      return obj as Record<string, string>;
    }
  } catch (_e) {}
  return {};
}

async function saveHikerCloudCodeMap(map: Record<string, string>): Promise<void> {
  const all: string[] = Object.keys(map);
  if (all.length > MAX_CLOUD_MAP) {
    const trimmed: Record<string, string> = {};
    for (let i: number = all.length - MAX_CLOUD_MAP; i < all.length; i++) {
      trimmed[all[i]] = map[all[i]];
    }
    await PreferencesUtil.put(KEY_CLOUD_MAP, JSON.stringify(trimmed));
  } else {
    await PreferencesUtil.put(KEY_CLOUD_MAP, JSON.stringify(map));
  }
}

interface BatchStoreOutcome {
  names: string[];
  keys: string[];
  duplicates: string[];
  unsupported: string[];
  firstKey: string;
}

/** 批量导入专用：仅写入尚未存在的规则 key，已存在的归入 duplicates；非视频/音频类不写入线路 */
function storeFreshRules(rules: Record<string, Object>[], fallback: string,
  indexKeys: Record<string, HikerIndexEntry>): BatchStoreOutcome {
  const out: BatchStoreOutcome = { names: [], keys: [], duplicates: [], unsupported: [], firstKey: '' };
  const seen: Record<string, boolean> = {};
  for (const obj of rules) {
    if (!isRuleObject(obj)) continue;
    if (!isHikerRuleStorable(obj)) {
      const label: string = unsupportedHikerRuleLabel(obj, fallback);
      if (out.unsupported.indexOf(label) < 0) out.unsupported.push(label);
      continue;
    }
    const json: string = JSON.stringify(obj);
    const key: string = hikerRuleKey(json);
    if (seen[key] === true) continue;
    seen[key] = true;
    if (out.firstKey.length === 0) out.firstKey = key;
    const existing: HikerIndexEntry | undefined = indexKeys[key];
    if (existing !== undefined) {
      out.duplicates.push(existing.name);
      continue;
    }
    if (out.names.length >= MAX_COLLECTION) break;
    const storedName: string = storeOneRule(obj, fallback);
    indexKeys[key] = {
      key: key, name: storedName, version: ruleVersion(obj), type: hikerRuleTypeOf(obj),
      enabled: true, updatedAt: Date.now(), bytes: json.length
    };
    out.names.push(storedName);
    out.keys.push(key);
  }
  return out;
}

/**
 * 批量导入海阔口令：云口令 + 全部 ￥xxx￥ 协议 + @import=js: 一次全部处理，
 * 自动按「口令 ID + 规则内容 key」去重；已存在的云口令不再请求网络。
 */
export async function batchImportHikerCloudCodes(rawText: string,
  onProgress?: (done: number, total: number) => void): Promise<HikerBatchImportResult> {
  const all: HikerImportEntry[] = extractHikerImportEntries(rawText);
  const entries: HikerImportEntry[] = all.slice(0, MAX_BATCH_CODES);
  const res: HikerBatchImportResult = {
    ok: false, imported: [], keys: [], duplicates: [], failed: [], unsupported: [], total: all.length, error: ''
  };
  if (entries.length === 0) {
    res.error = '未识别到海阔口令，支持 云5oooole/<id>、云6oooole/xxxxxx/<id> 与 ￥home_rule_url￥URL 等 ￥xxx￥ 导入协议';
    return res;
  }
  const map: Record<string, string> = await loadHikerCloudCodeMap();
  const indexKeys: Record<string, HikerIndexEntry> = {};
  for (const e of loadHikerIndex()) indexKeys[e.key] = e;
  let mapDirty: boolean = false;
  for (let i: number = 0; i < entries.length; i++) {
    const entry: HikerImportEntry = entries[i];
    try {
      if (entry.kind === 'cloud5' || entry.kind === 'cloud6') {
        const id: string = entry.cloudId !== undefined && entry.cloudId.length > 0 ? entry.cloudId : entry.payload;
        const mapKey: string = entry.kind + '|' + id;
        const knownKey: string | undefined = map[mapKey] ?? map[id];
        if (knownKey !== undefined && indexKeys[knownKey] !== undefined) {
          res.duplicates.push(indexKeys[knownKey].name);
        } else {
          const rules: Record<string, Object>[] = await resolveEntryRules(entry);
          if (rules.length === 0) throw fail('云口令内容未解析到海阔规则（需含 find_rule/pages/searchFind）');
          const o: BatchStoreOutcome = storeFreshRules(rules, '海阔规则', indexKeys);
          for (const n of o.names) res.imported.push(n);
          for (const k of o.keys) res.keys.push(k);
          for (const d of o.duplicates) res.duplicates.push(d);
          for (const u of o.unsupported) res.unsupported.push(u);
          if (o.firstKey.length > 0) {
            map[mapKey] = o.firstKey;
            mapDirty = true;
          }
        }
      } else if (entry.kind === '@import=js:' || entry.kind === 'file_url') {
        const r: HikerImportResult = await importHikerEntry(entry);
        if (r.ok) {
          for (const n of r.imported) res.imported.push(n);
          if (r.keys !== undefined) {
            for (const k of r.keys) res.keys.push(k);
          }
        } else {
          res.failed.push({ code: entry.code, reason: r.error.length > 0 ? r.error : '导入失败' });
        }
        if (r.unsupported !== undefined) {
          for (const u of r.unsupported) res.unsupported.push(u);
        }
      } else if (RULE_IMPORT_KINDS.indexOf(entry.kind) >= 0) {
        const rules: Record<string, Object>[] = await resolveEntryRules(entry);
        if (rules.length === 0) throw fail('未解析到海阔规则（返回内容需为规则 JSON、规则数组或合集索引）');
        const fallback: string = entry.kind === 'home_sub' ? '海阔订阅规则' : '海阔规则';
        const o: BatchStoreOutcome = storeFreshRules(rules, fallback, indexKeys);
        for (const n of o.names) res.imported.push(n);
        for (const k of o.keys) res.keys.push(k);
        for (const d of o.duplicates) res.duplicates.push(d);
        for (const u of o.unsupported) res.unsupported.push(u);
      } else {
        throw fail(unsupportedReason(entry.kind));
      }
    } catch (e) {
      res.failed.push({ code: entry.code, reason: e instanceof Error ? e.message : String(e) });
    }
    if (onProgress !== undefined) onProgress(i + 1, entries.length);
  }
  if (mapDirty) await saveHikerCloudCodeMap(map);
  res.ok = res.imported.length > 0 || res.duplicates.length > 0;
  if (!res.ok) {
    res.error = res.failed.length > 0 ? res.failed[0].reason
      : (res.unsupported.length > 0
        ? '非视频类线路不支持（仅支持视频/音频类海阔规则）：' + res.unsupported.join('、')
        : '导入失败');
  }
  if (all.length > MAX_BATCH_CODES) {
    res.error = '单次最多导入 ' + MAX_BATCH_CODES + ' 条，已处理前 ' + MAX_BATCH_CODES + ' 条'
      + (res.error.length > 0 ? '；' + res.error : '');
  }
  return res;
}

/** 手册 §09：安全执行 .hkshell 的 COPY 指令（仅允许 COPY，限定在 hiker://files/ 沙箱内） */
function applyHikerShellCopy(outDir: string, shellPath: string): number {
  const text: string = readTextAllowMissing(shellPath);
  if (text.length === 0) return 0;
  const safeBase: string = contextOf().filesDir + '/hiker/files';
  ensureDir(safeBase);
  let copied: number = 0;
  for (const rawLine of text.split(/\r?\n/)) {
    const line: string = rawLine.trim();
    if (line.length === 0 || line.startsWith('#')) continue;
    if (!line.startsWith('COPY ')) continue; // js: 脚本需沙箱，宿主拒绝执行
    const parts: string[] = line.substring(5).trim().split(/\s+/);
    if (parts.length !== 2) continue;
    const srcRel: string = parts[0].replace(/^\/+/, '');
    const dstRaw: string = parts[1];
    if (!dstRaw.startsWith('hiker://files/')) continue;
    const dstRel: string = dstRaw.substring('hiker://files/'.length).replace(/^\/+/, '');
    if (srcRel.includes('..') || dstRel.includes('..')) continue;
    const src: string = outDir + '/' + srcRel;
    const dst: string = safeBase + '/' + (dstRel.endsWith('/') ? dstRel + srcRel.split('/').pop() : dstRel);
    if (dst.indexOf(safeBase + '/') !== 0) continue;
    try {
      if (!fs.accessSync(src)) continue;
      const parent: string = dst.substring(0, dst.lastIndexOf('/'));
      ensureDir(parent);
      fs.copyFileSync(src, dst);
      copied++;
    } catch (_e) {}
  }
  return copied;
}

/** 安全复制 URI 到沙箱临时文件，返回沙箱路径 */
function copyUriToSandbox(uri: string, dest: string): void {
  const src: fs.File = fs.openSync(uri, fs.OpenMode.READ_ONLY);
  try {
    const st: fs.Stat = fs.statSync(src.fd);
    if (st.size <= 0 || st.size > 32 * 1024 * 1024) throw fail('文件为空或超过 32MB 上限');
    const out: fs.File = fs.openSync(dest, fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.WRITE_ONLY);
    try {
      const buf: ArrayBuffer = new ArrayBuffer(1024 * 1024);
      let total: number = 0;
      while (total < st.size) {
        const want: number = Math.min(buf.byteLength, st.size - total);
        const n: number = fs.readSync(src.fd, buf, { offset: total, length: want });
        if (n <= 0) break;
        let off: number = 0;
        while (off < n) {
          const w: number = fs.writeSync(out.fd, buf, { offset: off, length: n - off });
          if (w <= 0) throw fail('复制导入文件失败');
          off += w;
        }
        total += n;
      }
    } finally {
      fs.closeSync(out);
    }
  } finally {
    fs.closeSync(src);
  }
}

/**
 * D3：解压前先检查 ZIP 中央目录，阻断 zip 炸弹、路径穿越（.. / 绝对路径 / 反斜杠 / 盘符）
 * 与异常压缩方式；返回空串表示安全，否则返回拒绝原因。
 */
function inspectZipSafety(path: string): string {
  const st: fs.Stat = fs.statSync(path);
  if (st.size <= 0 || st.size > MAX_ZIP_BYTES) return 'zip 文件为空或超过 16MB 上限';
  const file: fs.File = fs.openSync(path, fs.OpenMode.READ_ONLY);
  const buf: ArrayBuffer = new ArrayBuffer(st.size);
  try {
    const n: number = fs.readSync(file.fd, buf, { offset: 0, length: st.size });
    if (n !== st.size) return 'zip 读取不完整';
  } finally {
    fs.closeSync(file);
  }
  const dv: DataView = new DataView(buf);
  let eocd: number = -1;
  const minPos: number = Math.max(0, dv.byteLength - 65557);
  for (let i: number = dv.byteLength - 22; i >= minPos; i--) {
    if (dv.getUint32(i, true) === 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) return 'zip 缺少中央目录结束记录';
  const count: number = dv.getUint16(eocd + 10, true);
  const cdSize: number = dv.getUint32(eocd + 12, true);
  const cdOffset: number = dv.getUint32(eocd + 16, true);
  if (count > MAX_ZIP_ENTRIES) return 'zip 条目数超过 ' + MAX_ZIP_ENTRIES + ' 上限';
  if (cdOffset + cdSize > dv.byteLength) return 'zip 中央目录越界';
  let pos: number = cdOffset;
  let totalUncompressed: number = 0;
  for (let i: number = 0; i < count; i++) {
    if (pos + 46 > dv.byteLength || dv.getUint32(pos, true) !== 0x02014b50) return 'zip 中央目录损坏';
    const method: number = dv.getUint16(pos + 10, true);
    const compSize: number = dv.getUint32(pos + 20, true);
    const uncSize: number = dv.getUint32(pos + 24, true);
    const nameLen: number = dv.getUint16(pos + 28, true);
    const extraLen: number = dv.getUint16(pos + 30, true);
    const commentLen: number = dv.getUint16(pos + 32, true);
    if (pos + 46 + nameLen > dv.byteLength) return 'zip 文件名越界';
    if (method !== 0 && method !== 8) return 'zip 包含不支持的压缩方式';
    const name: string = new util.TextDecoder('utf-8').decodeToString(
      new Uint8Array(buf, pos + 46, nameLen));
    if (name.includes('..') || name.startsWith('/') || name.includes('\\') || name.includes(':')) {
      return 'zip 包含非法路径: ' + name;
    }
    totalUncompressed += uncSize;
    if (totalUncompressed > MAX_ZIP_UNCOMPRESSED) return 'zip 解压后体积超过 64MB 上限';
    if (compSize > MAX_ZIP_BYTES) return 'zip 单条目压缩体积超限';
    pos += 46 + nameLen + extraLen + commentLen;
  }
  return '';
}

/** 清理导入临时目录，避免残留大文件堆积 */
function cleanupImportTemp(zipPath: string, outDir: string): void {
  try { if (fs.accessSync(zipPath)) fs.unlinkSync(zipPath); } catch (_e) {}
  try {
    if (!fs.accessSync(outDir)) return;
    for (const name of fs.listFileSync(outDir)) {
      const p: string = outDir + '/' + name;
      try {
        if (fs.statSync(p).isDirectory()) {
          for (const sub of fs.listFileSync(p)) {
            try { fs.unlinkSync(p + '/' + sub); } catch (_e2) {}
          }
          fs.rmdirSync(p);
        } else {
          fs.unlinkSync(p);
        }
      } catch (_e3) {}
    }
    fs.rmdirSync(outDir);
  } catch (_e4) {}
}

/** 导入本地 .json / .hiker / .hkzip 文件 */
export function importHikerRuleFile(uri: string): HikerImportResult {
  const lower: string = uri.toLowerCase();
  const tmpDir: string = rootDir() + '/import_tmp';
  ensureDir(tmpDir);
  try {
    if (lower.endsWith('.zip') || lower.endsWith('.hkzip')) {
      const stamp: string = String(Date.now());
      const zipPath: string = tmpDir + '/pkg_' + stamp + '.zip';
      const outDir: string = tmpDir + '/pkg_' + stamp;
      try {
        copyUriToSandbox(uri, zipPath);
        const unsafe: string = inspectZipSafety(zipPath);
        if (unsafe.length > 0) return { ok: false, imported: [], skipped: 0, error: unsafe };
        ensureDir(outDir);
        zlib.decompressFile(zipPath, outDir, {});
        const isCollection: boolean = lower.endsWith('.hk合集.zip') || lower.endsWith('.hkpkg');
        if (isCollection) {
          const names: string[] = [];
          const keys: string[] = [];
          const unsupportedAll: string[] = [];
          let skipped: number = 0;
          const collectFiles: string[] = fs.listFileSync(outDir);
          for (const name of collectFiles) {
            const lowerName: string = name.toLowerCase();
            if (lowerName.endsWith('.hkshell')) {
              applyHikerShellCopy(outDir, outDir + '/' + name);
              continue;
            }
            if (!lowerName.endsWith('.hiker') && !lowerName.endsWith('.txt') && !lowerName.endsWith('.json')) continue;
            const text: string = readTextAllowMissing(outDir + '/' + name);
            if (text.length === 0) continue;
            const r: HikerImportResult = importHikerRuleText(text);
            if (r.ok) {
              for (let i: number = 0; i < r.imported.length && names.length < MAX_COLLECTION; i++) {
                names.push(r.imported[i]);
                if (r.keys !== undefined) keys.push(r.keys[i]);
              }
            } else {
              skipped++;
            }
            if (r.unsupported !== undefined) {
              for (const u of r.unsupported) {
                if (unsupportedAll.indexOf(u) < 0) unsupportedAll.push(u);
              }
            }
          }
          if (names.length > 0) {
            return { ok: true, imported: names, keys: keys, skipped: skipped, unsupported: unsupportedAll, error: '' };
          }
          if (unsupportedAll.length > 0) {
            return {
              ok: false, imported: [], skipped: skipped, unsupported: unsupportedAll,
              error: '非视频类线路不支持（仅支持视频/音频类海阔规则）：' + unsupportedAll.join('、')
            };
          }
          return { ok: false, imported: [], skipped: skipped, error: '合集包内未找到合法海阔规则' };
        }
        const candidates: string[] = [outDir + '/rule.json', outDir + '/rules.json'];
        for (const c of candidates) {
          const text: string = readTextAllowMissing(c);
          if (text.length > 0) {
            const r: HikerImportResult = importHikerRuleText(text);
            if (r.ok) return r;
          }
        }
        // hkzip 也可能直接以小程序名命名 rule.json
        const files: string[] = fs.listFileSync(outDir);
        for (const name of files) {
          if (!name.endsWith('.json')) continue;
          const text: string = readTextAllowMissing(outDir + '/' + name);
          if (text.length === 0) continue;
          const r: HikerImportResult = importHikerRuleText(text);
          if (r.ok) return r;
        }
        return { ok: false, imported: [], skipped: 0, error: 'hkzip 内未找到合法 rule.json' };
      } finally {
        cleanupImportTemp(zipPath, outDir);
      }
    }
    const text: string = readTextAllowMissing(uri);
    if (text.length === 0) return { ok: false, imported: [], skipped: 0, error: '读取文件失败或文件超过 4MB' };
    return importHikerRuleText(text);
  } catch (e) {
    return { ok: false, imported: [], skipped: 0, error: e instanceof Error ? e.message : String(e) };
  }
}

export function deleteHikerRule(key: string): void {
  const entries: HikerIndexEntry[] = loadHikerIndex().filter((e: HikerIndexEntry): boolean => e.key !== key);
  saveHikerIndex(entries);
  const id: string = safeRuleFileName(key);
  if (id.length === 0) return;
  const path: string = rulesDir() + '/' + id + '.json';
  try { if (fs.accessSync(path)) fs.unlinkSync(path); } catch (_e) {}
}

export function setHikerRuleEnabled(key: string, enabled: boolean): void {
  const entries: HikerIndexEntry[] = loadHikerIndex();
  for (const e of entries) {
    if (e.key === key) e.enabled = enabled;
  }
  saveHikerIndex(entries);
}

/** 读取规则原文（供测试/诊断） */
export function readHikerRuleJson(key: string): string {
  const id: string = safeRuleFileName(key);
  if (id.length === 0) return '';
  return readTextAllowMissing(rulesDir() + '/' + id + '.json');
}

/** 规则 key -> 类别缓存（key 由内容哈希生成，内容变化会换 key，缓存不会陈旧） */
const HIKER_TYPE_CACHE: Map<string, string> = new Map<string, string>();

/** 读取已存规则的类别：优先索引字段，旧索引缺失时解析规则 JSON 并缓存 */
function hikerRuleTypeByKey(key: string, hint: string = ''): string {
  const cached: string | undefined = HIKER_TYPE_CACHE.get(key);
  if (cached !== undefined) return cached;
  // 以规则 JSON 实际内容为准重新判定（旧索引可能把 type=other 但影视布局的规则记成 other）
  const json: string = readHikerRuleJson(key);
  if (json.length > 0) {
    const obj: Record<string, Object> | null = parseRuleJson(json);
    if (obj !== null) {
      const t: string = hikerRuleTypeOf(obj);
      HIKER_TYPE_CACHE.set(key, t);
      return t;
    }
  }
  return hint.trim().toLowerCase();
}

/** 按规则 key 读取规则类别（video/audio/music/live 等），供详情页分流音频播放器使用 */
export function hikerRuleTypeForKey(key: string): string {
  const clean: string = key.trim();
  if (clean.length === 0) return '';
  const entry: HikerIndexEntry | undefined = loadHikerIndex().find(
    (e: HikerIndexEntry): boolean => e.key === clean);
  return hikerRuleTypeByKey(clean, entry !== undefined ? entry.type : '');
}

/** 已导入规则是否属于支持写入线路的视频/音频类（非视频类线路不支持） */
export function isHikerRuleKeySupported(key: string): boolean {
  const clean: string = key.trim();
  const entry: HikerIndexEntry | undefined = loadHikerIndex().find(
    (e: HikerIndexEntry): boolean => e.key === clean);
  if (entry === undefined) return false;
  const t: string = hikerRuleTypeByKey(clean, entry.type);
  return t.length > 0 && isHikerLineType(t);
}

/** 可写入线路的海阔规则索引：启用且类别为视频/音频（其余非视频类线路不写入） */
export function loadSupportedHikerEntries(): HikerIndexEntry[] {
  const out: HikerIndexEntry[] = [];
  for (const e of loadHikerIndex()) {
    if (!e.enabled) continue;
    const t: string = hikerRuleTypeByKey(e.key, e.type);
    if (t.length === 0 || !isHikerLineType(t)) continue;
    out.push(e);
  }
  return out;
}

/** B5：把本地 Hiker 规则映射成内存 SourceBean（绝不写回 config_json）；仅视频/音频类生成线路 */
export function loadHikerSourceBeans(): SourceBean[] {
  const out: SourceBean[] = [];
  for (const entry of loadSupportedHikerEntries()) {
    const json: string = readHikerRuleJson(entry.key);
    if (json.length === 0) continue;
    const obj: Record<string, Object> | null = parseRuleJson(json);
    if (obj === null) continue;
    if (!isHikerRuleSupported(obj)) continue;
    const bean: SourceBean = emptySource();
    bean.key = entry.key;
    bean.name = ruleTitle(obj, entry.name);
    bean.api = 'csp_HikerRule';
    bean.type = 3;
    bean.ext = buildHikerExt(entry.key);
    bean.jar = '';
    const searchFind: Object | undefined = obj['searchFind'];
    const searchUrl: Object | undefined = obj['search_url'];
    const hasSearch: boolean = (typeof searchFind === 'string' && searchFind.trim().length > 0)
      || (typeof searchUrl === 'string' && searchUrl.trim().length > 0);
    bean.searchable = hasSearch ? 1 : 0;
    bean.quickSearch = hasSearch ? 1 : 0;
    const className: Object | undefined = obj['class_name'];
    const filterRule: Object | undefined = obj['filter_rule'];
    bean.filterable = (filterRule !== undefined || (typeof className === 'string' && className.trim().length > 0)) ? 1 : 0;
    out.push(bean);
  }
  return out;
}

/**
 * 安装内置聚合直播规则（type=live，随包 resfile）：
 * - 只落 filesDir/hiker/rules 与 index.json，不写 config_json、不进影视线路；
 * - 若用户已显式禁用该规则，则尊重禁用状态不重装；
 * - 返回规则 key，失败返回空串。
 */
export function ensureBuiltinLiveRule(): string {
  const key: string = HIKER_BUILTIN_LIVE_KEY;
  const id: string = safeRuleFileName(key);
  if (id.length === 0) return '';
  const entries: HikerIndexEntry[] = loadHikerIndex();
  const existing: HikerIndexEntry | undefined = entries.find(
    (e: HikerIndexEntry): boolean => e.key === key);
  if (existing !== undefined && !existing.enabled) return '';
  const path: string = rulesDir() + '/' + id + '.json';
  if (!fs.accessSync(path)) {
    try {
      const data: Uint8Array = contextOf().resourceManager.getRawFileContentSync(HIKER_BUILTIN_LIVE_ASSET);
      const text: string = new util.TextDecoder('utf-8').decodeToString(data);
      if (text.length === 0) return '';
      writeTextAtomic(path, text);
    } catch (_e) {
      return '';
    }
  }
  const json: string = readTextAllowMissing(path);
  const obj: Record<string, Object> | null = parseRuleJson(json);
  if (obj === null) return '';
  if (existing === undefined) {
    entries.unshift({
      key: key, name: ruleTitle(obj, 'ZRF聚合直播'), version: ruleVersion(obj),
      type: hikerRuleTypeOf(obj), enabled: true, updatedAt: Date.now(), bytes: json.length
    });
    saveHikerIndex(entries);
  } else if (existing.type !== 'live') {
    existing.type = 'live';
    saveHikerIndex(entries);
  }
  return key;
}

/** 已启用的直播类海阔规则索引（内置 + 用户导入），供直播列表消费 */
export function loadLiveHikerEntries(): HikerIndexEntry[] {
  const out: HikerIndexEntry[] = [];
  for (const e of loadHikerIndex()) {
    if (!e.enabled) continue;
    const t: string = hikerRuleTypeByKey(e.key, e.type);
    if (t !== 'live') continue;
    out.push(e);
  }
  return out;
}

/** 按规则 key 构造内存 SourceBean（不写回 config_json） */
export function buildHikerSourceBeanByKey(key: string): SourceBean | null {
  const json: string = readHikerRuleJson(key);
  if (json.length === 0) return null;
  const obj: Record<string, Object> | null = parseRuleJson(json);
  if (obj === null) return null;
  const bean: SourceBean = emptySource();
  bean.key = key;
  bean.name = ruleTitle(obj, key);
  bean.api = 'csp_HikerRule';
  bean.type = 3;
  bean.ext = buildHikerExt(key);
  bean.jar = '';
  bean.searchable = 0;
  bean.quickSearch = 0;
  bean.filterable = 0;
  return bean;
}
