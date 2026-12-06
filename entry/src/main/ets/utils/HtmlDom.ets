/**
 * 轻量 HTML DOM 解析 + CSS 选择器（纯逻辑，无 ArkUI 依赖，可单测）
 *
 * 为什么需要：ArkTS 没有 DOM/DOMParser。csp_*Guard 反编译出来的规则用的是
 * CSS 选择器（.module-item / a[href*=/vod/detail/] / .module-info-item-title），
 * XbpqRule 的 A&&B 字符串截取表达不了，因此这里实现一个够用的子集。
 *
 * 支持的 CSS 语法：
 *   tag          .class        #id
 *   [attr]       [attr=val]    [attr*=val]   [attr^=val]   [attr$=val]
 *   组合：div.a[href*=/vod/]     后代（空格）  子代（>）   分组（,）
 *   不支持伪类（:first-child 等）与兄弟选择器（+, ~），解析时被忽略
 */

/** HTML 节点 */
export interface HtmlNode {
  tag: string;
  attrs: Map<string, string>;
  text: string;
  children: HtmlNode[];
  parent: HtmlNode | null;
}

/** 复合选择器中的单个条件 */
interface AttrCond {
  name: string;
  op: string; // '' | '=' | '*=' | '^=' | '$=' | '~='
  value: string;
}

/** 一个复合选择器（如 div.a#b[href*=x]） */
interface Compound {
  tag: string;
  id: string;
  classes: string[];
  attrs: AttrCond[];
}

/** 后代链中的一段：compound + 与上一段的关系（' ' 后代 或 '>' 子代） */
interface SelStep {
  compound: Compound;
  childOnly: boolean;
}

const VOID_TAGS: string[] = ['area', 'base', 'br', 'col', 'embed', 'hr', 'img',
  'input', 'link', 'meta', 'param', 'source', 'track', 'wbr'];

const RAW_TAGS: string[] = ['script', 'style', 'textarea'];

function isVoid(tag: string): boolean {
  for (const v of VOID_TAGS) if (v === tag) return true;
  return false;
}

function isRaw(tag: string): boolean {
  for (const v of RAW_TAGS) if (v === tag) return true;
  return false;
}

function makeNode(tag: string, parent: HtmlNode | null): HtmlNode {
  return {
    tag: tag,
    attrs: new Map<string, string>(),
    text: '',
    children: [],
    parent: parent
  };
}

/** 解析开始标签里的属性串 */
function parseAttrs(node: HtmlNode, attrStr: string): void {
  let i = 0;
  const n = attrStr.length;
  while (i < n) {
    while (i < n && isSpace(attrStr.charCodeAt(i))) i++;
    if (i >= n) break;
    let nameStart = i;
    while (i < n) {
      const c = attrStr.charCodeAt(i);
      if (isSpace(c) || c === 61 /* = */) break;
      i++;
    }
    const name = attrStr.substring(nameStart, i).toLowerCase();
    if (name.length === 0) { i++; continue; }
    while (i < n && isSpace(attrStr.charCodeAt(i))) i++;
    let val = '';
    if (i < n && attrStr.charCodeAt(i) === 61) {
      i++;
      while (i < n && isSpace(attrStr.charCodeAt(i))) i++;
      if (i < n) {
        const q = attrStr.charCodeAt(i);
        if (q === 34 || q === 39) {
          const quote = attrStr.charAt(i);
          i++;
          const vs = i;
          while (i < n && attrStr.charAt(i) !== quote) i++;
          val = attrStr.substring(vs, i);
          i++;
        } else {
          const vs = i;
          while (i < n && !isSpace(attrStr.charCodeAt(i))) i++;
          val = attrStr.substring(vs, i);
        }
      }
    }
    if (name.length > 0 && !node.attrs.has(name)) node.attrs.set(name, decodeEntities(val));
  }
}

function isSpace(c: number): boolean {
  return c === 32 || c === 9 || c === 10 || c === 13 || c === 12;
}

const ENTITY_MAP: string[][] = [
  ['&amp;', '&'], ['&lt;', '<'], ['&gt;', '>'], ['&quot;', '"'],
  ['&#39;', '\''], ['&apos;', '\''], ['&nbsp;', ' ']
];

function decodeEntities(s: string): string {
  if (s.length === 0 || s.indexOf('&') < 0) return s;
  let r = s;
  for (const pair of ENTITY_MAP) r = r.split(pair[0]).join(pair[1]);
  // 数字实体
  if (r.indexOf('&#') >= 0) {
    r = r.replace(/&#(\d+);/g, (m: string, d: string): string => {
      const code = Number(d);
      if (Number.isNaN(code) || code <= 0 || code > 0x10FFFF) return '';
      return String.fromCharCode(code);
    });
    r = r.replace(/&#x([0-9a-fA-F]+);/g, (m: string, h: string): string => {
      const code = parseInt(h, 16);
      if (Number.isNaN(code) || code <= 0 || code > 0x10FFFF) return '';
      return String.fromCharCode(code);
    });
  }
  return r;
}

/**
 * 解析 HTML 为节点树。容错：非法/未闭合标签直接跳过，不抛异常。
 * 返回一个虚拟 root（tag='#root'），真实内容在 children 里。
 */
export function parseHtml(html: string): HtmlNode {
  const root = makeNode('#root', null);
  if (!html || html.length === 0) return root;

  const stack: HtmlNode[] = [root];
  const n = html.length;
  let i = 0;
  let textStart = 0;

  const flushText = (end: number): void => {
    if (end > textStart) {
      const raw = html.substring(textStart, end);
      const t = decodeEntities(raw).trim();
      if (t.length > 0) {
        const cur = stack[stack.length - 1];
        cur.text = cur.text.length === 0 ? t : cur.text + ' ' + t;
      }
    }
  };

  while (i < n) {
    const lt = html.indexOf('<', i);
    if (lt < 0) { textStart = i; break; }
    if (lt > i) { flushText(lt); }

    // 注释
    if (html.startsWith('<!--', lt)) {
      const e = html.indexOf('-->', lt + 4);
      i = e < 0 ? n : e + 3;
      textStart = i;
      continue;
    }
    // DOCTYPE / 处理指令
    if (html.startsWith('<!', lt)) {
      const e = html.indexOf('>', lt);
      i = e < 0 ? n : e + 1;
      textStart = i;
      continue;
    }

    const gt = html.indexOf('>', lt);
    if (gt < 0) { textStart = lt; break; }
    const inner = html.substring(lt + 1, gt);

    // 结束标签
    if (inner.length > 0 && inner.charAt(0) === '/') {
      const name = inner.substring(1).trim().toLowerCase();
      let k = stack.length - 1;
      while (k > 0) {
        if (stack[k].tag === name) { stack.length = k; break; }
        k--;
      }
      i = gt + 1;
      textStart = i;
      continue;
    }

    // 开始标签
    let p = 0;
    while (p < inner.length && !isSpace(inner.charCodeAt(p)) && inner.charAt(p) !== '/') p++;
    const tag = inner.substring(0, p).toLowerCase();
    if (tag.length === 0) { i = gt + 1; textStart = i; continue; }

    const node = makeNode(tag, stack[stack.length - 1]);
    parseAttrs(node, inner.substring(p));
    node.parent?.children.push(node);

    const selfClose = inner.endsWith('/') || isVoid(tag);
    i = gt + 1;
    textStart = i;

    if (isRaw(tag) && !selfClose) {
      // script/style 内容整体跳过
      const closeTag = '</' + tag;
      const ce = html.toLowerCase().indexOf(closeTag, i);
      const end = ce < 0 ? n : ce;
      node.text = html.substring(i, end).trim();
      // 响应被截断时可能只找到 '</script' 而没有配对的 '>'：
      // indexOf('>') 返回 -1，+1 后 i 变 0 → 主循环退回起点无限重跑，整个应用卡死。
      const ge = ce < 0 ? -1 : html.indexOf('>', ce);
      i = ge < 0 ? n : ge + 1;
      textStart = i;
      continue;
    }
    if (!selfClose) stack.push(node);
  }

  flushText(Math.min(n, html.length));
  return root;
}

/** 取节点所有子孙文本（去多余空白） */
export function nodeText(node: HtmlNode): string {
  let s = node.text;
  for (const c of node.children) {
    const t = nodeText(c);
    if (t.length > 0) s = s.length === 0 ? t : s + ' ' + t;
  }
  return s.replace(/\s+/g, ' ').trim();
}

export function getAttr(node: HtmlNode, name: string): string {
  const v = node.attrs.get(name.toLowerCase());
  return v === undefined ? '' : v;
}

/** 解析一个复合选择器 */
function parseCompound(s: string): Compound {
  const c: Compound = { tag: '', id: '', classes: [], attrs: [] };
  let i = 0;
  const n = s.length;
  let tagDone = false;
  while (i < n) {
    const ch = s.charAt(i);
    if (ch === '.') {
      tagDone = true;
      i++;
      const st = i;
      while (i < n && /[A-Za-z0-9_\-]/.test(s.charAt(i))) i++;
      const cls = s.substring(st, i);
      if (cls.length > 0) c.classes.push(cls);
    } else if (ch === '#') {
      tagDone = true;
      i++;
      const st = i;
      while (i < n && /[A-Za-z0-9_\-]/.test(s.charAt(i))) i++;
      c.id = s.substring(st, i);
    } else if (ch === '[') {
      tagDone = true;
      const e = s.indexOf(']', i);
      if (e < 0) break;
      const body = s.substring(i + 1, e);
      i = e + 1;
      const m = /^([A-Za-z0-9_\-:]+)\s*(\*=|^=|\$=|~=|=)?\s*["']?([^"']*)["']?$/.exec(body.trim());
      if (m) {
        c.attrs.push({ name: m[1].toLowerCase(), op: m[2] ?? '', value: m[3] ?? '' });
      }
    } else if (!tagDone && /[A-Za-z0-9_\-*]/.test(ch)) {
      const st = i;
      while (i < n && /[A-Za-z0-9_\-*]/.test(s.charAt(i))) i++;
      c.tag = s.substring(st, i).toLowerCase();
    } else {
      i++;
    }
  }
  return c;
}

/** 解析单个选择器（可含空格/>的后代链）为步骤数组 */
function parseSelectorChain(sel: string): SelStep[] {
  const steps: SelStep[] = [];
  let i = 0;
  const n = sel.length;
  let childOnly = false;
  let buf = '';
  const flush = (): void => {
    const t = buf.trim();
    buf = '';
    if (t.length === 0) return;
    steps.push({ compound: parseCompound(t), childOnly: childOnly });
    childOnly = false;
  };
  while (i < n) {
    const ch = sel.charAt(i);
    if (ch === '>') { flush(); childOnly = true; i++; continue; }
    if (isSpace(sel.charCodeAt(i))) { flush(); i++; continue; }
    buf += ch;
    i++;
  }
  flush();
  return steps;
}

function matchAttrCond(node: HtmlNode, cond: AttrCond): boolean {
  const v = node.attrs.get(cond.name);
  if (v === undefined) return false;
  if (cond.op.length === 0) return true;
  switch (cond.op) {
    case '=': return v === cond.value;
    case '*=': return cond.value.length === 0 ? true : v.indexOf(cond.value) >= 0;
    case '^=': return v.startsWith(cond.value);
    case '$=': return v.endsWith(cond.value);
    case '~=': return (' ' + v + ' ').indexOf(' ' + cond.value + ' ') >= 0;
    default: return false;
  }
}

function matchCompound(node: HtmlNode, c: Compound): boolean {
  if (node.tag === '#root') return false;
  if (c.tag.length > 0 && c.tag !== '*' && c.tag !== node.tag) return false;
  if (c.id.length > 0 && getAttr(node, 'id') !== c.id) return false;
  if (c.classes.length > 0) {
    const cls = getAttr(node, 'class');
    if (cls.length === 0) return false;
    const list = cls.split(/\s+/);
    for (const want of c.classes) {
      let hit = false;
      for (const have of list) if (have === want) { hit = true; break; }
      if (!hit) return false;
    }
  }
  for (const cond of c.attrs) if (!matchAttrCond(node, cond)) return false;
  return true;
}

/** 从 node 向上/向后判断整条链是否匹配（steps 最后一段匹配 node） */
function matchChain(node: HtmlNode, steps: SelStep[], idx: number): boolean {
  if (idx < 0) return true;
  if (!matchCompound(node, steps[idx].compound)) return false;
  if (idx === 0) return true;

  const needChild = steps[idx].childOnly;
  if (needChild) {
    const p = node.parent;
    if (p === null || p.tag === '#root') return false;
    return matchChain(p, steps, idx - 1);
  }
  let p = node.parent;
  while (p !== null) {
    if (matchChain(p, steps, idx - 1)) return true;
    p = p.parent;
  }
  return false;
}

function collect(node: HtmlNode, steps: SelStep[], out: HtmlNode[], depth: number): void {
  if (depth > 256) return;
  for (const c of node.children) {
    if (matchChain(c, steps, steps.length - 1)) out.push(c);
    collect(c, steps, out, depth + 1);
  }
}

/** CSS 选择器查询。支持逗号分组，结果按文档顺序去重 */
export function querySelectorAll(root: HtmlNode, selector: string): HtmlNode[] {
  const result: HtmlNode[] = [];
  if (!selector || selector.trim().length === 0) return result;
  for (const one of selector.split(',')) {
    const sel = one.trim();
    if (sel.length === 0) continue;
    const steps = parseSelectorChain(sel);
    if (steps.length === 0) continue;
    const found: HtmlNode[] = [];
    collect(root, steps, found, 0);
    for (const f of found) {
      let dup = false;
      for (const r of result) if (r === f) { dup = true; break; }
      if (!dup) result.push(f);
    }
  }
  return result;
}

export function querySelector(root: HtmlNode, selector: string): HtmlNode | null {
  const all = querySelectorAll(root, selector);
  return all.length > 0 ? all[0] : null;
}

/** 取节点在 DOM 中的路径（调试用） */
export function nodePath(node: HtmlNode): string {
  const parts: string[] = [];
  let cur: HtmlNode | null = node;
  let guard = 0;
  while (cur !== null && cur.tag !== '#root' && guard++ < 32) {
    const id = getAttr(cur, 'id');
    const cls = getAttr(cur, 'class');
    parts.unshift(cur.tag + (id.length > 0 ? '#' + id : '') + (cls.length > 0 ? '.' + cls.split(/\s+/)[0] : ''));
    cur = cur.parent;
  }
  return parts.join(' > ');
}
