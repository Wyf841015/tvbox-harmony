/**
 * DexStrings —— 纯 ArkTS 解析 DEX，抽取字符串常量并按类归属
 *
 * 用途：jar 里的 payload 解密后是 classes.dex（约 2.18MB，1200+ 类）。
 * 不需要执行字节码，只要把每个 spider 类用到的字符串捞出来，就能推断出
 * 站点域名、URL 模板、CSS 选择器，从而自动更新规则数据。
 *
 * 这样站点换域名/换新站时：重新下载 jar → 解密 → 重新抽取 → 更新规则，
 * 不再依赖人工预制。
 *
 * DEX 布局（小端）：
 *   0x38 string_ids_size / 0x3C string_ids_off
 *   0x40 type_ids_size   / 0x44 type_ids_off
 *   0x58 method_ids_size / 0x5C method_ids_off
 *   0x60 class_defs_size / 0x64 class_defs_off
 */

interface DexStringEntry {
  /** 所属类描述符，如 Lcom/github/catvod/spider/AiNewHuaJuan; */
  cls: string;
  /** 父类描述符；无父类为空串 */
  superCls: string;
  /** 该类引用到的字符串常量 */
  strings: string[];
}

export interface DexExtractResult {
  ok: boolean;
  classCount: number;
  entries: DexStringEntry[];
  error: string;
}

export class DexStrings {
  private buf: Uint8Array;
  private view: DataView;
  private strOff: number = 0;
  private strSize: number = 0;
  private typeOff: number = 0;
  private typeSize: number = 0;
  private methodOff: number = 0;
  private methodSize: number = 0;
  private classOff: number = 0;
  private classSize: number = 0;

  constructor(data: Uint8Array) {
    this.buf = data;
    this.view = new DataView(data.buffer, data.byteOffset, data.byteLength);
  }

  private u32(off: number): number {
    return this.view.getUint32(off, true);
  }

  private u16(off: number): number {
    return this.view.getUint16(off, true);
  }

  /** 读 MUTF-8 字符串（DEX 用 uleb128 长度 + 变体 UTF-8） */
  private readString(idx: number): string {
    if (idx < 0 || idx >= this.strSize) return '';
    let off = this.u32(this.strOff + idx * 4);
    // 跳过 uleb128 长度
    let len = 0;
    let shift = 0;
    while (off < this.buf.length) {
      const b = this.buf[off++];
      len |= (b & 0x7f) << shift;
      if ((b & 0x80) === 0) break;
      shift += 7;
    }
    // MUTF-8 解码
    let out = '';
    let i = 0;
    const codes: number[] = [];
    while (off < this.buf.length && i < len) {
      const a = this.buf[off];
      if (a < 0x80) {
        codes.push(a);
        off += 1;
        i += 1;
      } else if ((a & 0xe0) === 0xc0) {
        const b2 = this.buf[off + 1];
        codes.push(((a & 0x1f) << 6) | (b2 & 0x3f));
        off += 2;
        i += 1;
      } else if ((a & 0xf0) === 0xe0) {
        const b2 = this.buf[off + 1];
        const b3 = this.buf[off + 2];
        codes.push(((a & 0x0f) << 12) | ((b2 & 0x3f) << 6) | (b3 & 0x3f));
        off += 3;
        i += 1;
      } else {
        off += 1;
        i += 1;
      }
    }
    for (const c of codes) {
      out += String.fromCharCode(c);
    }
    return out;
  }

  private readType(idx: number): string {
    if (idx < 0 || idx >= this.typeSize) return '';
    return this.readString(this.u32(this.typeOff + idx * 4));
  }

  /** 解析 DEX 头 */
  parse(): boolean {
    if (this.buf.length < 0x70) return false;
    // 魔数 dex\n035\0 等
    if (this.buf[0] !== 0x64 || this.buf[1] !== 0x65 || this.buf[2] !== 0x78) return false;
    this.strSize = this.u32(0x38);
    this.strOff = this.u32(0x3c);
    this.typeSize = this.u32(0x40);
    this.typeOff = this.u32(0x44);
    this.methodSize = this.u32(0x58);
    this.methodOff = this.u32(0x5c);
    this.classSize = this.u32(0x60);
    this.classOff = this.u32(0x64);
    return this.strSize > 0 && this.strOff > 0;
  }

  /**
   * 抽取每个类引用到的字符串常量。
   * class_def 结构（32 字节）：
   *   +0  class_idx
   *   +8  superclass_idx
   *   +12 interfaces_off
   *   +16 source_file_idx
   *   +20 annotations_off
   *   +24 class_data_off   ← 里面是字段/方法的 uleb128 索引表
   *   +28 static_values_off
   * 这里走 class_data -> method_idx_diff -> method_ids -> name_idx，
   * 但字符串常量在 code_item 里，需要遍历 instructions。
   * 为控制体积，只取「方法名 + 类内出现的所有字符串 id」的近似：
   * 直接扫描 class_data 引用的方法，再从 method_ids 取类描述符分组。
   */
  extract(): DexExtractResult {
    const res: DexExtractResult = { ok: false, classCount: 0, entries: [], error: '' };
    if (!this.parse()) {
      res.error = 'DEX 头解析失败';
      return res;
    }
    res.classCount = this.classSize;

    // 方法索引 -> 所属类描述符
    const methodClass: string[] = [];
    for (let i = 0; i < this.methodSize; i++) {
      const off = this.methodOff + i * 8;
      const clsIdx = this.u16(off);
      methodClass.push(this.readType(clsIdx));
    }

    // 全量字符串按「出现在哪个类的 code 里」分组成本高；
    // 这里按类收集：类自身描述符 + 该类所有方法的字符串（从 code_item 的 const-string 指令取）
    const byClass = new Map<string, string[]>();
    const superOf = new Map<string, string>();
    for (let ci = 0; ci < this.classSize; ci++) {
      const cdOff = this.classOff + ci * 32;
      const clsIdx = this.u32(cdOff);
      const clsDesc = this.readType(clsIdx);
      const supIdx = this.u32(cdOff + 8);
      const supDesc: string = supIdx === 0xFFFFFFFF ? '' : this.readType(supIdx);
      const list: string[] = [];
      const dataOff = this.u32(cdOff + 24);
      if (dataOff > 0) {
        this.collectClassStrings(dataOff, clsDesc, list, methodClass);
      }
      byClass.set(clsDesc, list);
      superOf.set(clsDesc, supDesc);
    }

    byClass.forEach((v: string[], k: string) => {
      res.entries.push({ cls: k, superCls: superOf.get(k) ?? '', strings: v });
    });
    res.ok = true;
    return res;
  }

  /** 读 uleb128 */
  private uleb(off: number): number[] {
    // 返回 [value, nextOff]
    let result = 0;
    let shift = 0;
    let p = off;
    while (p < this.buf.length) {
      const b = this.buf[p++];
      result |= (b & 0x7f) << shift;
      if ((b & 0x80) === 0) break;
      shift += 7;
    }
    return [result, p];
  }

  /** 遍历 class_data，对每个方法读 code_item 里的 const-string */
  private collectClassStrings(dataOff: number, clsDesc: string, out: string[], methodClass: string[]): void {
    let p = dataOff;
    const sf = this.uleb(p);
    const staticFields = sf[0];
    p = sf[1];
    const inf = this.uleb(p);
    const instFields = inf[0];
    p = inf[1];
    const dm = this.uleb(p);
    const directMethods = dm[0];
    p = dm[1];
    const vm = this.uleb(p);
    const virtualMethods = vm[0];
    p = vm[1];

    // 跳过字段表（每项 field_idx_diff + access_flags 两个 uleb）
    for (let i = 0; i < staticFields + instFields; i++) {
      const a = this.uleb(p);
      p = a[1];
      const b = this.uleb(p);
      p = b[1];
    }

    let methodIdx = 0;
    for (let i = 0; i < directMethods + virtualMethods; i++) {
      const diff = this.uleb(p);
      p = diff[1];
      methodIdx += diff[0];
      const flags = this.uleb(p);
      p = flags[1];
      const codeOffR = this.uleb(p);
      p = codeOffR[1];
      const codeOff = codeOffR[0];
      if (codeOff > 0) {
        this.collectCodeStrings(codeOff, out);
      }
    }
  }

  /** code_item：+0 regs u16, +2 ins u16, +4 outs u16, +6 tries u16, +8 debug_off u32, +12 insns_size u32, +16 指令 */
  private collectCodeStrings(codeOff: number, out: string[]): void {
    const insnsSize = this.u32(codeOff + 12);
    const base = codeOff + 16;
    let i = 0;
    while (i < insnsSize) {
      const unit = this.u16(base + i * 2);
      const op = unit & 0xff;
      // const-string(0x1a) / const-string/jumbo(0x1b)
      if (op === 0x1a) {
        const strIdx = this.u16(base + (i + 1) * 2);
        const s = this.readString(strIdx);
        if (s.length > 0 && out.indexOf(s) < 0) out.push(s);
        i += 2;
        continue;
      }
      if (op === 0x1b) {
        const lo = this.u16(base + (i + 1) * 2);
        const hi = this.u16(base + (i + 2) * 2);
        const strIdx = lo | (hi << 16);
        const s = this.readString(strIdx);
        if (s.length > 0 && out.indexOf(s) < 0) out.push(s);
        i += 3;
        continue;
      }
      i += 1;
    }
  }
}

/** 从抽取结果里挑出「像站点/接口/选择器」的字符串 */
export interface RuleHints {
  cls: string;
  /** 客户端身份线索：payload 里出现的小程序/App 身份 URL，
   *  如 https://servicewechat.com/wx2f9b06c1de1ccfca/84/page-frame.html。
   *  反爬站点常校验 Referer/UA 是否来自正确客户端，这是还原身份的依据。 */
  clientHints: string[];
  /** 父类描述符 */
  superCls: string;
  /** 规则字符串实际来自哪个类（自身或父类） */
  fromCls: string;
  hosts: string[];
  urlTemplates: string[];
  selectors: string[];
}


/** 判断一个字符串像不像 CSS 选择器（含组合选择器） */
function isSelectorLike(s: string): boolean {
  if (s.length === 0 || s.length > 200) return false;
  if (s.indexOf('Lcom/') === 0 || s.indexOf('Ljava/') === 0) return false;
  if (s.indexOf('(') >= 0 && s.indexOf(')') >= 0 && s.indexOf('.') < 0) return false;
  const hasMarker: boolean = s.startsWith('.') || s.startsWith('#') ||
    s.indexOf('[href') >= 0 || s.indexOf('[data-') >= 0 || s.indexOf('[class') >= 0 ||
    s.indexOf('[src') >= 0;
  if (!hasMarker) return false;
  // 排除正则（含 \d \s 之类）
  if (s.indexOf('\\d') >= 0 || s.indexOf('\\s') >= 0 || s.indexOf('\\w') >= 0) return false;
  return true;
}


/**
 * 从任意字符串里提取"站点根"，不是站点则返回空串。
 *
 * payload 的字符串表里混着大量非站点内容，早期直接"http 开头就收"导致
 * 把 API 端点、图片地址、正则当成站点去探测，全部失败：
 *   https://m.cloud.189.cn/v2/getUserBriefInfo.action  ← 天翼云 API
 *   https://doh.pub/dns-query                          ← DNS over HTTPS
 *   https://xxx.cdn.bcebos.com/.../a.jpg               ← 一张图片
 *   https://pan\.quark\.cn/s/[a-z]+                    ← 正则表达式
 */
function normalizeSite(s: string): string {
  if (s.length < 12 || s.length > 200) return '';
  if (!s.startsWith('http://') && !s.startsWith('https://')) return '';
  // 正则元字符 → 这是规则模板不是 URL
  const regexMeta: string[] = ['\\', '[', ']', '(', ')', '{', '}', '*', '+'];
  for (const m of regexMeta) {
    if (s.indexOf(m) >= 0) return '';
  }
  // 静态资源
  const low: string = s.toLowerCase();
  for (const ext of ['.jpg', '.jpeg', '.png', '.gif', '.webp', '.svg', '.ico', '.css', '.js', '.m3u8', '.mp4']) {
    if (low.indexOf(ext) >= 0) return '';
  }
  // 明显是接口而非站点首页
  const apiMarks: string[] = ['/v2/', '/api/', '.action', 'dns-query', '/fileManager/',
    '/getUserBriefInfo', 'www.bilibili.com', 'github.com'];
  for (const m of apiMarks) {
    if (low.indexOf(m) >= 0) return '';
  }
  // 取出 scheme://host
  const idx: number = s.indexOf('://');
  if (idx < 0) return '';
  const rest: string = s.substring(idx + 3);
  let end: number = rest.length;
  for (let i = 0; i < rest.length; i++) {
    const c: string = rest.charAt(i);
    if (c === '/' || c === '?' || c === '#' || c === ';') {
      end = i;
      break;
    }
  }
  const host: string = rest.substring(0, end);
  if (host.length < 4) return '';
  // host 必须是 域名或 IP:端口，不能含空格
  if (host.indexOf(' ') >= 0 || host.indexOf('=') >= 0) return '';
  // 图片 CDN / 接口子域不是站点首页，探测它们必然失败
  const hostLow: string = host.toLowerCase();
  for (const pfx of ['img.', 'cdn.', 'pic.', 'static.', 'assets.', 'res.', 'api.', 'data.', 'file.', 'm.']) {
    if (hostLow.startsWith(pfx)) return '';
  }
  return s.substring(0, idx + 3) + host;
}

export function inferRuleHints(entries: DexStringEntry[]): RuleHints[] {
  const out: RuleHints[] = [];
  const byCls: Map<string, RuleHints> = new Map();
  for (const e of entries) {
    const hosts: string[] = [];
    const siteCount: Map<string, number> = new Map();
    const hints: string[] = [];
    const tpls: string[] = [];
    const sels: string[] = [];
    for (const s of e.strings) {
      // 客户端身份线索：小程序 page-frame / App 内部域名
      if (s.indexOf('servicewechat.com/') >= 0 || s.indexOf('/page-frame.html') >= 0) {
        if (hints.indexOf(s) < 0) hints.push(s);
      }
      const site: string = normalizeSite(s);
      if (site.length > 0) {
        if (hosts.indexOf(site) < 0) hosts.push(site);
        // 站点根域名在类里会反复出现，计频用于排序
        const c: number = siteCount.get(site) ?? 0;
        siteCount.set(site, c + 1);
      } else if (s.indexOf('{') >= 0 && s.indexOf('}') >= 0 && s.indexOf('/') >= 0) {
        if (tpls.indexOf(s) < 0) tpls.push(s);
      } else if (s.indexOf('/') >= 0 && (s.indexOf('vod') >= 0 || s.indexOf('index.php') >= 0 || s.indexOf('api') >= 0)) {
        if (tpls.indexOf(s) < 0) tpls.push(s);
      } else if (isSelectorLike(s)) {
        // 组合选择器很常见（'.a.b, .c' / '.module-item-pic img'），
        // 不能因为含空格或逗号就丢掉——它们往往正是字段规则的原文。
        if (sels.indexOf(s) < 0) sels.push(s);
      }
    }
    if (hosts.length > 1) {
      hosts.sort((a: string, b: string): number => {
        const ca: number = siteCount.get(a) ?? 0;
        const cb: number = siteCount.get(b) ?? 0;
        if (ca !== cb) return cb - ca;
        // 同频次时取更短的（站点根比深层路径更可能）
        return a.length - b.length;
      });
    }
    byCls.set(e.cls, {
      cls: e.cls, superCls: e.superCls, fromCls: e.cls, clientHints: hints,
      hosts: hosts, urlTemplates: tpls, selectors: sels
    });
  }

  // 第二轮：父类继承。
  // payload 里大量 spider 是「子类只写域名、解析逻辑全在基类」，
  // 典型如 7 个子类继承 AiMacPanSite（基类里有完整的 MacCMS 规则）、
  // EmbyBase（标准 /emby/Items 接口）、ManJuAiBase。
  // 不做继承的话这些类的 selectors/urlTemplates 是空的，探测必然失败。
  for (const e of entries) {
    const own: RuleHints | undefined = byCls.get(e.cls);
    if (own === undefined) continue;
    // 自身规则够用就不借
    if (own.selectors.length + own.urlTemplates.length >= 4) continue;
    let supDesc: string = e.superCls;
    let guard = 0;
    while (supDesc.length > 0 && guard < 6) {
      guard++;
      const sup: RuleHints | undefined = byCls.get(supDesc);
      if (sup === undefined) break;
      if (sup.selectors.length + sup.urlTemplates.length === 0) {
        // 父类也没规则，继续往上找
        supDesc = sup.superCls;
        continue;
      }
      own.urlTemplates = sup.urlTemplates.slice();
      own.selectors = sup.selectors.slice();
      own.fromCls = sup.cls;
      if (own.clientHints.length === 0) own.clientHints = sup.clientHints.slice();
      break;
    }
  }

  byCls.forEach((v: RuleHints) => {
    if (v.hosts.length > 0 || v.urlTemplates.length > 0 || v.selectors.length > 0) out.push(v);
  });
  return out;
}
