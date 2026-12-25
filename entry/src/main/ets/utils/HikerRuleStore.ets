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
const MAX_ZIP_BYTES: number = 16 * 1024 * 1024;
const MAX_ZIP_ENTRIES: number = 256;
const MAX_ZIP_UNCOMPRESSED: number = 64 * 1024 * 1024;
const CLOUD_API_BASE: string = 'https://pasteme.tyrantg.com/api/getContent/';
const CLOUD_REFERER: string = 'https://pasteme.tyrantg.com/';

export interface HikerIndexEntry {
  key: string;
  name: string;
  version: string;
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
  skipped: number;
  error: string;
}

/** 从分享文本中提取的一条海阔云口令 */
export interface HikerCloudCodeEntry {
  /** 规范化口令：云6oooole/xxxxxx/<id> */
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

/** 提取云口令 ID；云5 未验证，明确报错不猜测映射 */
export function parseHikerCloudCode(code: string): string {
  const m: RegExpMatchArray | null = code.trim().match(/云([56])oooole\/[A-Za-z0-9]+\/([A-Za-z0-9]+)/i);
  if (m === null || m.length < 3) return '';
  if (m[1] === '5') {
    throw fail('云5oooole 映射未验证，暂不支持；请使用云6oooole 口令');
  }
  return m[2];
}

/**
 * 从任意粘贴文本中按顺序提取全部唯一海阔云口令。
 * 自动忽略「小程序：xxx」等说明行、空行与标点，并按 ID 去重（同一口令只出现一次）。
 */
export function extractHikerCloudCodes(text: string): HikerCloudCodeEntry[] {
  const src: string = text === undefined || text === null ? '' : text;
  const out: HikerCloudCodeEntry[] = [];
  const seen: Record<string, boolean> = {};
  const re: RegExp = /云([56])oooole\/([A-Za-z0-9]+)\/([A-Za-z0-9]+)/gi;
  let m: RegExpExecArray | null = re.exec(src);
  while (m !== null) {
    const version: string = m[1];
    const id: string = m[3];
    if (seen[id] !== true) {
      seen[id] = true;
      out.push({
        code: '云' + version + 'oooole/' + m[2] + '/' + id,
        id: id,
        version: version
      });
    }
    m = re.exec(src);
  }
  return out;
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
}

/** 手册 §08 help_auto_import.json 明确的全部 17 类导入标识 */
const IMPORT_PROTOCOLS: string[] = [
  'home_rule_url', 'home_rule_v2', 'home_rule',
  'search_engine_url', 'search_engine_v2',
  'js_url', 'ad_url_rule', 'bookmark', 'bookmark_url', 'file_url',
  'fast_play_urls', 'xt_dialog_rules', 'ad_subscribe_url', 'home_sub',
  'publish_account', 'require_url', 'web-proxy'
];

/** 识别 ￥xxx￥ 口令 / @import=js: 云口令，返回协议类型与载荷 */
export function detectHikerImportProtocol(text: string): HikerImportProtocol {
  const trimmed: string = text.trim();
  for (const kind of IMPORT_PROTOCOLS) {
    const marker: string = '￥' + kind + '￥';
    const idx: number = trimmed.indexOf(marker);
    if (idx >= 0) {
      const after: number = idx + marker.length;
      const end: number = trimmed.indexOf('￥', after);
      const payload: string = (end < 0 ? trimmed.substring(after) : trimmed.substring(after, end)).trim();
      return { kind: kind, payload: payload };
    }
  }
  const impIdx: number = trimmed.indexOf('@import=js:');
  if (impIdx >= 0) {
    return { kind: '@import=js:', payload: trimmed.substring(0, impIdx).trim() };
  }
  return { kind: '', payload: '' };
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

/** 从单段文本或 JSON 中抽取 1~N 条规则对象（B4） */
function extractRulesFromText(text: string): Record<string, Object>[] {
  const out: Record<string, Object>[] = [];
  const decoded: HikerDecodedRule | null = decodeHikerBase64Rule(text);
  if (decoded !== null) {
    if (decoded.json.length > MAX_RULE_BYTES) return out;
    const obj: Record<string, Object> | null = parseRuleJson(decoded.json);
    if (obj !== null) {
      if (typeof obj['title'] !== 'string') obj['title'] = decoded.name;
      out.push(obj);
      return out;
    }
  }
  let parsed: Object | null = null;
  try { parsed = JSON.parse(text) as Object; } catch (_e) { parsed = null; }
  if (parsed !== null && typeof parsed === 'object') {
    if (Array.isArray(parsed)) {
      for (const item of parsed as Object[]) {
        if (item !== null && typeof item === 'object') {
          out.push(item as Record<string, Object>);
        }
      }
    } else {
      const o: Record<string, Object> = parsed as Record<string, Object>;
      // 合集订阅形态：{ home_rule_url: [...] } 或 { rules: [...] }
      const sub: Object | undefined = o['home_rule_url'] ?? o['rules'];
      if (sub !== undefined && Array.isArray(sub)) {
        for (const item of sub as Object[]) {
          if (item !== null && typeof item === 'object') out.push(item as Record<string, Object>);
        }
      } else {
        out.push(o);
      }
    }
  }
  return out;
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
    enabled: true,
    updatedAt: Date.now(),
    bytes: json.length,
  });
  saveHikerIndex(entries.slice(0, MAX_COLLECTION));
  return ruleTitle(obj, fallbackName);
}

/** 导入文本（云口令 / base64 / JSON / 合集），返回导入结果 */
export function importHikerRuleText(text: string): HikerImportResult {
  if (text.trim().length === 0) return { ok: false, imported: [], skipped: 0, error: '导入内容为空' };
  const objs: Record<string, Object>[] = extractRulesFromText(text);
  if (objs.length === 0) {
    return { ok: false, imported: [], skipped: 0, error: '无法识别的海阔规则格式' };
  }
  const names: string[] = [];
  const ruleKeys: string[] = [];
  let skipped: number = 0;
  for (const obj of objs) {
    if (names.length >= MAX_COLLECTION) break;
    const keys: string[] = Object.keys(obj);
    if (keys.indexOf('find_rule') < 0 && keys.indexOf('pages') < 0 && keys.indexOf('searchFind') < 0) {
      skipped++;
      continue;
    }
    const json: string = JSON.stringify(obj);
    names.push(storeOneRule(obj, '海阔规则'));
    ruleKeys.push(hikerRuleKey(json));
  }
  if (names.length === 0) {
    return { ok: false, imported: [], skipped: skipped, error: '规则缺少 find_rule/pages/searchFind 字段' };
  }
  return { ok: true, imported: names, keys: ruleKeys, skipped: skipped, error: '' };
}

/** 拉取通用规则直链（用于 home_rule_url / home_sub / search_engine_url 等） */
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

/** 按口令形态解析出规则原文（不落盘），供单条与批量导入共用 */
async function loadHikerPayload(clean: string): Promise<string> {
  const id: string = parseHikerCloudCode(clean);
  if (id.length > 0) return await fetchHikerCloudPayload(id);
  const proto: HikerImportProtocol = detectHikerImportProtocol(clean);
  if (proto.kind === '@import=js:') {
    throw fail('@import=js: 需经沙箱执行；已拒绝在宿主直接执行任意 JS');
  }
  if (proto.kind.length === 0) {
    throw fail('未识别云口令，格式应为 云6oooole/xxxxxx/<id>');
  }
  let payload: string = proto.payload;
  if (/^https?:\/\//i.test(payload) && (proto.kind.endsWith('_url') || proto.kind === 'home_sub' || proto.kind === 'search_engine_url')) {
    payload = await fetchHikerUrlPayload(payload);
  }
  return payload;
}

/** 云口令一键导入：云6oooole/xxxxxx/<id> 或手册 §08 各类 ￥xxx￥ 口令 */
export async function importHikerCloudCode(code: string): Promise<HikerImportResult> {
  try {
    const clean: string = normalizeConfigAddress(code);
    const payload: string = await loadHikerPayload(clean);
    return importHikerRuleText(payload);
  } catch (e) {
    return { ok: false, imported: [], skipped: 0, error: e instanceof Error ? e.message : String(e) };
  }
}

/** 只解析规则名称与稳定 key，不落盘；用于批量导入前判断重复 */
export function parseHikerRuleKeys(payload: string): HikerRuleKeyPreview[] {
  const objs: Record<string, Object>[] = extractRulesFromText(payload);
  const out: HikerRuleKeyPreview[] = [];
  for (const obj of objs) {
    const keys: string[] = Object.keys(obj);
    if (keys.indexOf('find_rule') < 0 && keys.indexOf('pages') < 0 && keys.indexOf('searchFind') < 0) continue;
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

/**
 * 批量导入海阔云口令：一次将所有口令加入独立线路，自动按「口令 ID + 规则内容 key」去重。
 * 已存在的口令直接跳过不再请求网络；不同口令指向同一规则内容时也只保留一条线路。
 */
export async function batchImportHikerCloudCodes(rawText: string,
  onProgress?: (done: number, total: number) => void): Promise<HikerBatchImportResult> {
  const all: HikerCloudCodeEntry[] = extractHikerCloudCodes(rawText);
  const entries: HikerCloudCodeEntry[] = all.slice(0, MAX_BATCH_CODES);
  const res: HikerBatchImportResult = {
    ok: false, imported: [], keys: [], duplicates: [], failed: [], total: all.length, error: ''
  };
  if (entries.length === 0) {
    res.error = '未识别到海阔云口令，格式：云6oooole/xxxxxx/<id>';
    return res;
  }
  const map: Record<string, string> = await loadHikerCloudCodeMap();
  const indexKeys: Record<string, HikerIndexEntry> = {};
  for (const e of loadHikerIndex()) indexKeys[e.key] = e;
  let mapDirty: boolean = false;
  for (let i: number = 0; i < entries.length; i++) {
    const entry: HikerCloudCodeEntry = entries[i];
    const knownKey: string | undefined = map[entry.id];
    if (knownKey !== undefined && indexKeys[knownKey] !== undefined) {
      res.duplicates.push(indexKeys[knownKey].name);
      if (onProgress !== undefined) onProgress(i + 1, entries.length);
      continue;
    }
    if (entry.version === '5') {
      res.failed.push({ code: entry.code, reason: '云5 映射未验证，暂不支持' });
      if (onProgress !== undefined) onProgress(i + 1, entries.length);
      continue;
    }
    try {
      const payload: string = await fetchHikerCloudPayload(entry.id);
      const previews: HikerRuleKeyPreview[] = parseHikerRuleKeys(payload);
      if (previews.length === 0) {
        res.failed.push({ code: entry.code, reason: '规则缺少 find_rule/pages/searchFind' });
      } else {
        const fresh: HikerRuleKeyPreview[] = previews.filter(
          (p: HikerRuleKeyPreview): boolean => indexKeys[p.key] === undefined);
        if (fresh.length === 0) {
          // 合集口令中全部规则都已存在时，才算真正重复
          for (const p of previews) res.duplicates.push(indexKeys[p.key].name);
          map[entry.id] = previews[0].key;
          mapDirty = true;
        } else {
          const r: HikerImportResult = importHikerRuleText(payload);
          if (r.ok && r.keys !== undefined && r.keys.length > 0) {
            const freshSet: Set<string> = new Set<string>(fresh.map((p: HikerRuleKeyPreview): string => p.key));
            for (let j: number = 0; j < r.keys.length; j++) {
              const k: string = r.keys[j];
              if (!freshSet.has(k)) continue;
              indexKeys[k] = {
                key: k, name: r.imported[j], version: '', enabled: true, updatedAt: Date.now(), bytes: 0
              };
              res.keys.push(k);
              res.imported.push(r.imported[j]);
            }
            map[entry.id] = r.keys[0];
            mapDirty = true;
            if (res.imported.length === 0) {
              res.duplicates.push(previews[0].name);
            }
          } else {
            res.failed.push({ code: entry.code, reason: r.error.length > 0 ? r.error : '规则落盘失败' });
          }
        }
      }
    } catch (e) {
      res.failed.push({ code: entry.code, reason: e instanceof Error ? e.message : String(e) });
    }
    if (onProgress !== undefined) onProgress(i + 1, entries.length);
  }
  if (mapDirty) await saveHikerCloudCodeMap(map);
  res.ok = res.imported.length > 0 || res.duplicates.length > 0;
  if (!res.ok) res.error = res.failed.length > 0 ? res.failed[0].reason : '导入失败';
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
  const safeBase: string = contextOf().filesDir + '/hiker_files';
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
          }
          if (names.length > 0) return { ok: true, imported: names, keys: keys, skipped: skipped, error: '' };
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

/** B5：把本地 Hiker 规则映射成内存 SourceBean（绝不写回 config_json） */
export function loadHikerSourceBeans(): SourceBean[] {
  const out: SourceBean[] = [];
  for (const entry of loadHikerIndex()) {
    if (!entry.enabled) continue;
    const json: string = readHikerRuleJson(entry.key);
    if (json.length === 0) continue;
    const obj: Record<string, Object> | null = parseRuleJson(json);
    if (obj === null) continue;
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
