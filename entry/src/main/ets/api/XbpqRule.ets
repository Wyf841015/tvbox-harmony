/**
 * XBPQ 规则引擎（纯逻辑，不依赖 ArkUI，可在 Node 里单测）
 *
 * csp_XBPQ 源的 ext 是明文规则 JSON（中文键名），不需要执行 JAR：
 *   分类 = 电影$52#电视剧$69#          名称$ID# 分隔
 *   分类url = https://.../{cateId}/{catePg}.html
 *   数组 = <li class="xxx&&</li>       A&&B 取中间内容
 *   图片 = data-original="&&"
 *   链接 = href="&&"
 *   替换 = [替换:a>>b#c>>d]
 *
 * 输出为 TVBox 标准 JSON，直接交给 JsonParser。
 */

export interface XbpqCategory {
  id: string;
  name: string;
}

interface XbpqClassOut {
  type_id: string;
  type_name: string;
}

interface XbpqVodOut {
  vod_id: string;
  vod_name: string;
  vod_pic: string;
  vod_remarks: string;
}

interface XbpqHomeOut {
  class: XbpqClassOut[];
  list: XbpqVodOut[];
}

interface XbpqListOut {
  page: number;
  pagecount: number;
  limit: number;
  total: number;
  list: XbpqVodOut[];
}

export interface XbpqVideo {
  id: string;
  name: string;
  pic: string;
  remarks: string;
}

/** 解析 电影$52#电视剧$69# 形式 */
export function xbpqParseCategories(s: string): XbpqCategory[] {
  const out: XbpqCategory[] = [];
  if (!s || s.length === 0) return out;
  for (const part of s.split('#')) {
    const p = part.trim();
    if (p.length === 0) continue;
    const i = p.lastIndexOf('$');
    if (i > 0) {
      out.push({ id: p.substring(i + 1).trim(), name: p.substring(0, i).trim() });
    } else {
      out.push({ id: p, name: p });
    }
  }
  return out;
}

/** 占位符替换：{cateId} {catePg} {wd} {pg} {year} {area} {by} {class} */
export function xbpqFill(tpl: string, ctx: Map<string, string>): string {
  let s = tpl;
  ctx.forEach((v: string, k: string): void => {
    s = s.split('{' + k + '}').join(v);
  });
  return s;
}

/** 应用 A&&B 截取规则，支持 [替换:a>>b#c>>d] / [包含:x] / [不包含:x] */
export function xbpqApply(html: string, expr: string): string {
  if (!expr || expr.trim().length === 0) return '';
  const e = expr.trim();
  const parts = e.split('&&');
  let s: string = html;
  if (parts.length >= 2) {
    const a = parts[0];
    const b = parts.slice(1).join('&&');
    const i = s.indexOf(a);
    if (i < 0) return '';
    const st = i + a.length;
    const j = b.length > 0 ? s.indexOf(b, st) : s.length;
    if (j < 0) return '';
    s = s.substring(st, j);
  } else if (parts.length === 1 && parts[0].length > 0) {
    if (s.indexOf(parts[0]) < 0) return '';
  }
  // 替换表达式（截取后处理）
  const m = /\[替换:([^\]]+)\]/.exec(e);
  if (m) {
    for (const pair of m[1].split('#')) {
      const kv = pair.split('>>');
      if (kv.length === 2) s = s.split(kv[0]).join(kv[1]);
    }
  }
  return s.trim();
}

/** 从规则里抽字符串字段（兼容键名变体） */
function ruleGet(rule: Record<string, string>, names: string[]): string {
  for (const n of names) {
    const v = rule[n];
    if (v !== undefined && v !== null) return String(v);
  }
  return '';
}

/** 从 HTML 块里按规则切出列表。返回 TVBox list 数组用的视频对象 */
export function xbpqParseList(html: string, rule: Record<string, string>): XbpqVideo[] {
  const out: XbpqVideo[] = [];
  if (!html || html.length === 0) return out;

  const arrExpr = ruleGet(rule, ['数组', '搜索数组']);
  const blocks: string[] = [];
  if (arrExpr.length > 0) {
    const pp = arrExpr.split('&&');
    if (pp.length >= 2) {
      let rest = html;
      const endMark = pp.slice(1).join('&&');
      let guard = 0;
      while (guard++ < 500) {
        const i = rest.indexOf(pp[0]);
        if (i < 0) break;
        const st = i + pp[0].length;
        const j = endMark.length > 0 ? rest.indexOf(endMark, st) : rest.length;
        if (j < 0) { blocks.push(rest.substring(st)); break; }
        blocks.push(rest.substring(st, j));
        rest = rest.substring(j + endMark.length);
      }
    }
  }
  // 规则没给数组表达式时，启发式切 <li> / <a> 块
  if (blocks.length === 0) {
    const liRe = /<li\b[^>]*>[\s\S]*?<\/li>/gi;
    let m: RegExpExecArray | null = null;
    while ((m = liRe.exec(html)) !== null) blocks.push(m[0]);
  }
  if (blocks.length === 0) {
    const aRe = /<a\b[^>]*>[\s\S]*?<\/a>/gi;
    let m: RegExpExecArray | null = null;
    while ((m = aRe.exec(html)) !== null) blocks.push(m[0]);
  }

  const picRule = ruleGet(rule, ['图片', '搜索图片']);
  const titleRule = ruleGet(rule, ['标题', '搜索标题']);
  const linkRule = ruleGet(rule, ['链接', '搜索链接']);
  const subRule = ruleGet(rule, ['副标题', '搜索副标题']);

  for (const b of blocks) {
    let pic = xbpqApply(b, picRule);
    let name = xbpqApply(b, titleRule);
    let id = xbpqApply(b, linkRule);
    let remarks = xbpqApply(b, subRule);

    // 规则为空时的兜底抽取
    if (pic.length === 0) {
      const pm = /(?:data-original|data-src|src)=["']([^"']+)["']/.exec(b);
      if (pm) pic = pm[1];
    }
    if (name.length === 0) {
      const tm = /(?:title|alt)=["']([^"']+)["']/.exec(b);
      if (tm) name = tm[1];
      else name = b.replace(/<[^>]+>/g, '').trim();
    }
    if (id.length === 0) {
      const hm = /href=["']([^"']+)["']/.exec(b);
      if (hm) id = hm[1];
    }
    if (name.length === 0 || id.length === 0) continue;
    out.push({ id: id, name: name, pic: pic, remarks: remarks });
  }
  return out;
}

/** 转成 TVBox home JSON（带分类） */
export function xbpqHomeJson(cats: XbpqCategory[], vids: XbpqVideo[]): string {
  const cls: XbpqClassOut[] = [];
  for (const c of cats) cls.push({ type_id: c.id, type_name: c.name });
  const list: XbpqVodOut[] = [];
  for (const v of vids) {
    list.push({
      vod_id: v.id,
      vod_name: v.name,
      vod_pic: v.pic,
      vod_remarks: v.remarks
    });
  }
  const out: XbpqHomeOut = { class: cls, list: list };
  return JSON.stringify(out);
}

/** 转成 TVBox category/search JSON（只有 list + 分页） */
export function xbpqListJson(vids: XbpqVideo[], pg: number): string {
  const list: XbpqVodOut[] = [];
  for (const v of vids) {
    list.push({
      vod_id: v.id,
      vod_name: v.name,
      vod_pic: v.pic,
      vod_remarks: v.remarks
    });
  }
  const out: XbpqListOut = {
    page: pg,
    pagecount: 9999,
    limit: 20,
    total: vids.length,
    list: list
  };
  return JSON.stringify(out);
}
