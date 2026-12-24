/**
 * HikerRuleStore —— 海阔视界规则独立导入与存储（B2/B3/B4/B5/B6/B8）。
 *
 * 硬隔离：
 * - 规则落在 filesDir/hiker/rules/<key>.json，索引 filesDir/hiker/index.json；
 * - 不写 config_json，不改现有 TVBox 订阅、备份格式与 csp_* 分发顺序；
 * - feature flag `hiker_rules_enabled` 默认关闭，关闭时源列表不含任何 Hiker 源。
 *
 * 支持导入形态：
 * - 云口令：云6oooole/xxxxxx/<id>（GET pasteme.tyrantg.com + Referer，解 ￥home_rule_v2￥ / base64://@name@payload）
 * - 单个 rule.json（JSON 对象）
 * - 规则合集（JSON 数组 / home_rule_url）
 * - .hkzip / .hk小程序.zip（内含 rule.json + 可选 libs.zip/data.zip/require.json）
 * - 纯文本 base64://@name@payload 与 ￥home_rule￥ / ￥home_rule_v2￥ 口令
 */
import fs from '@ohos.file.fs';
import util from '@ohos.util';
import zlib from '@ohos.zlib';
import http from '@ohos.net.http';
import { common } from '@kit.AbilityKit';
import { PreferencesUtil } from './PreferencesUtil';
import { emptySource, SourceBean } from '../model/SourceBean';

/** 默认关闭：未显式开启前，所有既有行为与 0.10.1 完全一致 */
export const HIKER_FEATURE_KEY: string = 'hiker_rules_enabled';

/** 只认 csp_HikerRule，避免误伤其他 csp_* 源 */
export function isHikerApi(api: string): boolean {
  return api.trim() === 'csp_HikerRule';
}

const DIR_NAME: string = 'hiker';
const RULES_DIR: string = 'rules';
const INDEX_FILE: string = 'index.json';
const MAX_RULE_BYTES: number = 4 * 1024 * 1024;
const MAX_COLLECTION: number = 64;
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

export interface HikerImportResult {
  ok: boolean;
  imported: string[];
  skipped: number;
  error: string;
}

function fail(msg: string): Error {
  return new Error(msg);
}

function contextOf(): common.UIAbilityContext {
  const ctx: common.UIAbilityContext | null = PreferencesUtil.getInjectedContext();
  if (ctx !== null) return ctx;
  try {
    return getContext() as common.UIAbilityContext;
  } catch (_e) {
    throw fail('Hiker 规则存储：应用上下文尚未就绪');
  }
}

function ensureDir(path: string): void {
  try {
    if (!fs.accessSync(path)) fs.mkdirSync(path, { recursion: true });
  } catch (_e) {
    try { fs.mkdirSync(path, { recursion: true }); } catch (_e2) {}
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

export function isHikerRulesEnabledSync(): boolean {
  return PreferencesUtil.getBoolSync(HIKER_FEATURE_KEY, false);
}

export async function isHikerRulesEnabled(): Promise<boolean> {
  return await PreferencesUtil.getBool(HIKER_FEATURE_KEY, false);
}

export async function setHikerRulesEnabled(enabled: boolean): Promise<void> {
  await PreferencesUtil.putBool(HIKER_FEATURE_KEY, enabled);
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
  const tmp: string = path + '.tmp';
  const file: fs.File = fs.openSync(tmp, fs.OpenMode.CREATE | fs.OpenMode.TRUNCATE | fs.OpenMode.WRITE_ONLY);
  try {
    const data: Uint8Array = new util.TextEncoder().encodeInto(text);
    let off: number = 0;
    while (off < data.length) {
      const n: number = fs.writeSync(file.fd, data.buffer, { offset: off, length: data.length - off });
      if (n <= 0) throw fail('写入 Hiker 规则失败：短写');
      off += n;
    }
  } finally {
    fs.closeSync(file);
  }
  if (fs.accessSync(path)) fs.unlinkSync(path);
  fs.renameSync(tmp, path);
}

export function loadHikerIndex(): HikerIndexEntry[] {
  const raw: string = readTextAllowMissing(indexPath());
  if (raw.length === 0) return [];
  try {
    const arr: Object = JSON.parse(raw);
    if (!(arr instanceof Array)) return [];
    const out: HikerIndexEntry[] = [];
    for (const item of arr) {
      const o: Record<string, Object> = item as Record<string, Object>;
      const key: string = typeof o['key'] === 'string' ? o['key'] as string : '';
      if (key.length === 0) continue;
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
    const json: Object = JSON.parse(body);
    const data: Object = (json as Record<string, Object>)['data'];
    if (typeof data !== 'string' || data.length === 0) throw fail('云口令响应缺少 data 字段');
    return data;
  } finally {
    client.destroy();
  }
}

/** 解 base64://@name@payload，或从 ￥home_rule(_v2)￥ 口令里提取 */
export function decodeHikerBase64Rule(text: string): { name: string; json: string } | null {
  const trimmed: string = text.trim();
  let payload: string = trimmed;
  if (trimmed.includes('￥home_rule')) {
    const idx: number = trimmed.indexOf('￥', trimmed.indexOf('￥home_rule') + 1);
    if (idx < 0) return null;
    payload = trimmed.substring(idx + 1).trim();
  }
  const m: RegExpMatchArray | null = payload.match(/base64:\/\/@([^@]+)@([\s\S]+)$/);
  if (m === null || m.length < 3) return null;
  const bytes: Uint8Array = new util.Base64().decodeSync(m[2].trim().replace(/\s+/g, ''));
  const json: string = new util.TextDecoder('utf-8').decodeToString(bytes);
  return { name: m[1].trim(), json: json };
}

/** 从单段文本或 JSON 中抽取 1~N 条规则对象（B4） */
function extractRulesFromText(text: string): Record<string, Object>[] {
  const out: Record<string, Object>[] = [];
  const decoded = decodeHikerBase64Rule(text);
  if (decoded !== null) {
    const obj: Record<string, Object> | null = parseRuleJson(decoded.json);
    if (obj !== null) {
      if (typeof obj['title'] !== 'string') obj['title'] = decoded.name;
      out.push(obj);
      return out;
    }
  }
  const obj: Object | null = ((): Object | null => {
    try { return JSON.parse(text); } catch (_e) { return null; }
  })();
  if (obj !== null && typeof obj === 'object') {
    if (obj instanceof Array) {
      for (const item of obj) {
        if (item !== null && typeof item === 'object') {
          out.push(item as Record<string, Object>);
        }
      }
    } else {
      const o: Record<string, Object> = obj as Record<string, Object>;
      // 合集订阅形态：{ home_rule_url: [...] } 或 { rules: [...] }
      const sub: Object | undefined = o['home_rule_url'] ?? o['rules'];
      if (sub instanceof Array) {
        for (const item of sub) {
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
  let skipped: number = 0;
  for (const obj of objs) {
    if (!obj.hasOwnProperty('find_rule') && !obj.hasOwnProperty('pages') && !obj.hasOwnProperty('searchFind')) {
      skipped++;
      continue;
    }
    names.push(storeOneRule(obj, '海阔规则'));
  }
  if (names.length === 0) {
    return { ok: false, imported: [], skipped: skipped, error: '规则缺少 find_rule/pages/searchFind 字段' };
  }
  return { ok: true, imported: names, skipped: skipped, error: '' };
}

/** 云口令一键导入：云6oooole/xxxxxx/<id> */
export async function importHikerCloudCode(code: string): Promise<HikerImportResult> {
  try {
    const id: string = parseHikerCloudCode(code);
    if (id.length === 0) return { ok: false, imported: [], skipped: 0, error: '未识别云口令，格式应为 云6oooole/xxxxxx/<id>' };
    const payload: string = await fetchHikerCloudPayload(id);
    return importHikerRuleText(payload);
  } catch (e) {
    return { ok: false, imported: [], skipped: 0, error: e instanceof Error ? e.message : String(e) };
  }
}

/** 安全复制 URI 到沙箱临时文件，返回沙箱路径 */
function copyUriToSandbox(uri: string, dest: string): void {
  const src: fs.File = fs.openSync(uri, fs.OpenMode.READ_ONLY);
  try {
    const st: fs.Stat = fs.statSync(src.fd);
    if (st.size <= 0 || st.size > 32 * 1024 * 1024) throw fail('文件为空或超过 32MB 上限');
    const out: fs.File = fs.openSync(dest, fs.OpenMode.CREATE | fs.OpenMode.TRUNCATE | fs.OpenMode.WRITE_ONLY);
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

/** 导入本地 .json / .hiker / .hkzip 文件 */
export function importHikerRuleFile(uri: string): HikerImportResult {
  const lower: string = uri.toLowerCase();
  const tmpDir: string = rootDir() + '/import_tmp';
  ensureDir(tmpDir);
  try {
    if (lower.endsWith('.zip') || lower.endsWith('.hkzip')) {
      const zipPath: string = tmpDir + '/pkg_' + Date.now() + '.zip';
      const outDir: string = tmpDir + '/pkg_' + Date.now();
      copyUriToSandbox(uri, zipPath);
      ensureDir(outDir);
      zlib.decompressFile(zipPath, outDir, {});
      try { fs.unlinkSync(zipPath); } catch (_e) {}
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
  const path: string = rulesDir() + '/' + key.replace(/^hiker:/, '') + '.json';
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
  return readTextAllowMissing(rulesDir() + '/' + key.replace(/^hiker:/, '') + '.json');
}

/** B5：把本地 Hiker 规则映射成内存 SourceBean（绝不写回 config_json） */
export function loadHikerSourceBeans(): SourceBean[] {
  if (!isHikerRulesEnabledSync()) return [];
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
