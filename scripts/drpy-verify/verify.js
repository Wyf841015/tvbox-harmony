/**
 * drpy 引擎接入验证脚本（主机 Node 版，不需要编译 C++）
 *
 * 验证目标：drpy2.min.js 引擎 + 站点规则脚本 + 真实 HTTP + 规则解析
 * 能否在纯 JS 引擎里跑通 home / category。
 *
 * 用法：
 *   node verify.js <drpy2.min.js 路径> <站点脚本路径>
 * 例：
 *   node verify.js /tmp/drpy2.min.js /tmp/drpy.js
 *
 * 已验证结果（2026-12-06，drpy.js 豆瓣源）：
 *   INIT title=drpy host=https://frodo.douban.com
 *   HOME class=8
 *   CAT tid=hot_gaia 603ms | list=30  → 真实豆瓣电影数据
 *
 * 注意：本脚本的 pdfh/pdfa 是简化实现（支持 class/id/tag + 属性 + Text/Html），
 * 生产环境走 ArkTS 的 parseDomSingle/parseDomArray（TVBox 规则完整实现）。
 */
const fs = require('fs');
const { execSync } = require('child_process');

const enginePath = process.argv[2];
const sitePath = process.argv[3];
if (!enginePath || !sitePath) {
  console.error('用法: node verify.js <drpy2.min.js> <站点脚本>');
  process.exit(1);
}

// ───────────── 1. ESM → 全局脚本预处理 ─────────────
function preprocessEngine(esmCode) {
  let s = esmCode;
  s = s.replace(/^\s*import[^;\n]*;?\s*$/gm, '');
  s = s.replace(/import\s+cheerio\s+from\s*"[^"]*";?/g, '');
  s = s.replace(/import"[^"]*";?/g, '');
  s = s.replace(/import\s+模板\s+from\s*"[^"]*";?/g, '');
  s = s.replace(/import\{gbkTool\}from"[^"]*";?/g, '');
  s = s.replace(/export\s+default\s*\{([\s\S]*?)\};?\s*$/, 'var drpy = {$1};');
  const dp = 'const defaultParser={pdfh:pdfh,pdfa:pdfa,pd:pd};';
  if (s.indexOf(dp) >= 0) {
    s = s.replace(dp, '');
    const idx = s.lastIndexOf('var drpy = {');
    if (idx > 0) s = s.slice(0, idx) + dp + '\n' + s.slice(idx);
  }
  return s;
}

// ───────────── 1b. 站点规则预处理：修 js: 规则块的 var 声明冲突 ─────────────
// 引擎在 categoryParse 里用 eval(规则代码) 执行 rule.一级 等 js: 字段，
// 而 categoryParse 自己已经 `let d=[]` / `let url=...`。规则里再写 `var d = []`
// 就是 var 与同作用域 let 同名 → SyntaxError（QuickJS: redeclaration of 'd'）。
function sanitizeSiteCode(code) {
  const fixVars = (body) =>
    body.replace(/\bvar\s+(d|url|p|input|MY_CATE|MY_PAGE|MY_FL|TYPE|desc)\b/g, '$1');
  let out = code.replace(/`([\s\S]*?)`/g, (m, body) =>
    body.indexOf('js:') < 0 ? m : '`' + fixVars(body) + '`');
  out = out.replace(/"((?:[^"\\]|\\.)*)"/g, (m, body) =>
    body.indexOf('js:') < 0 ? m : '"' + fixVars(body) + '"');
  out = out.replace(/'((?:[^'\\]|\\.)*)'/g, (m, body) =>
    body.indexOf('js:') < 0 ? m : "'" + fixVars(body) + "'");
  return out;
}

// ───────────── 2. JSON 路径选择器（cheerio.jp 的真实语义）─────────────
function jpSelect(expr, data) {
  if (data === null || data === undefined) return '';
  if (typeof expr !== 'string' || expr.length === 0) return '';
  let s = expr.trim();
  if (s.charAt(0) === '$') s = s.slice(1);
  if (s.charAt(0) === '.') s = s.slice(1);
  if (s.length === 0) return data;

  const segs = [];
  let cur = '';
  for (let i = 0; i < s.length; i++) {
    const c = s.charAt(i);
    if (c === '.' && s.charAt(i + 1) === '.') {
      if (cur) { segs.push(cur); cur = ''; }
      segs.push('..');
      i++;
    } else if (c === '.') {
      if (cur) { segs.push(cur); cur = ''; }
    } else cur += c;
  }
  if (cur) segs.push(cur);

  function step(node, seg) {
    if (node === null || node === undefined) return undefined;
    if (seg === '..') return node;
    let name = seg;
    let idx = null;
    const br = seg.indexOf('[');
    if (br >= 0) {
      name = seg.slice(0, br);
      idx = seg.slice(br + 1, seg.indexOf(']'));
    }
    let base = node;
    if (name.length > 0) {
      if (typeof base !== 'object') return undefined;
      base = base[name];
    }
    if (base === undefined || base === null) return undefined;
    if (idx === null || idx === '*') return base;
    if (/^\d+$/.test(idx)) return Array.isArray(base) ? base[parseInt(idx, 10)] : undefined;
    return base;
  }

  function deep(node, seg, depth) {
    if (depth > 12 || node === null || node === undefined || typeof node !== 'object') return undefined;
    const hit = step(node, seg);
    if (hit !== undefined && hit !== null) return hit;
    const keys = Array.isArray(node) ? null : Object.keys(node);
    if (keys === null) {
      for (let i = 0; i < node.length; i++) {
        const r = deep(node[i], seg, depth + 1);
        if (r !== undefined && r !== null) return r;
      }
    } else {
      for (const k of keys) {
        const r = deep(node[k], seg, depth + 1);
        if (r !== undefined && r !== null) return r;
      }
    }
    return undefined;
  }

  let out = data;
  for (const seg of segs) {
    if (seg === '..') continue;
    let next = step(out, seg);
    if (next === undefined || next === null) next = deep(out, seg, 0);
    out = next;
    if (out === undefined || out === null) return '';
  }
  return out === undefined || out === null ? '' : out;
}

// ───────────── 3. 简化 TVBox 规则解析（验证用）─────────────
const stripTags = (h) => String(h)
  .replace(/<script[\s\S]*?<\/script>/gi, '')
  .replace(/<[^>]*>/g, ' ')
  .replace(/\s+/g, ' ')
  .trim();

function matchEl(html, sel) {
  sel = sel.trim();
  let re = null;
  if (sel.charAt(0) === '.') {
    const cls = sel.slice(1).split(/[.:\[\s]/)[0];
    re = new RegExp('<([a-zA-Z0-9]+)[^>]*class="[^"]*\\b' + cls + '\\b[^"]*"[^>]*>([\\s\\S]*?)</\\1>', 'g');
  } else if (sel.charAt(0) === '#') {
    const id = sel.slice(1).split(/[.:\[\s]/)[0];
    re = new RegExp('<([a-zA-Z0-9]+)[^>]*id="' + id + '"[^>]*>([\\s\\S]*?)</\\1>', 'g');
  } else if (/^[a-zA-Z][a-zA-Z0-9]*$/.test(sel)) {
    re = new RegExp('<' + sel + '[^>]*>([\\s\\S]*?)</' + sel + '>', 'g');
  } else return [];
  const out = [];
  let m;
  while ((m = re.exec(html))) out.push(m[0]);
  return out;
}

function evalChain(html, parts, wantAll) {
  let cur = [html];
  for (let i = 0; i < parts.length; i++) {
    const p = parts[i].trim();
    const isLast = i === parts.length - 1;
    if (isLast && /^(Text|text)$/.test(p)) return cur.map(stripTags);
    if (isLast && /^(Html|html)$/.test(p)) return cur;
    if (isLast && /^[a-zA-Z][\w-]*$/.test(p) && !/^[A-Z]/.test(p)) {
      const res = [];
      for (const c of cur) {
        const m = new RegExp('\\b' + p + '="([^"]*)"').exec(c);
        if (m) res.push(m[1]);
      }
      return res;
    }
    const nxt = [];
    for (const c of cur) {
      const found = matchEl(c, p);
      for (const f of found) nxt.push(f);
      if (!wantAll && found.length) break;
    }
    cur = nxt;
    if (!cur.length) return [];
  }
  return cur;
}

const splitAlts = (rule) => String(rule).split(';').map((x) => x.split('&&').filter((y) => y.trim()));

const pdfh = (html, rule) => {
  for (const alt of splitAlts(rule)) {
    const r = evalChain(html, alt, false);
    if (r && r.length && r[0]) return r[0];
  }
  return '';
};
const pdfa = (html, rule) => {
  let best = [];
  for (const alt of splitAlts(rule)) {
    const r = evalChain(html, alt, true);
    if (r && r.length > best.length) best = r;
  }
  return best;
};
const pd = (html, rule) => pdfh(html, rule);

// ───────────── 4. HTTP（同步 curl，模拟 ArkTS 的 C++ socket + mbedtls）─────────────
// 注意：引擎内部自己定义 function request()，它会覆盖这里的同名变量；
// 引擎的 request 最终调用宿主必须提供的全局 req(url, obj) -> {content, headers}。
function __curl(url, opts) {
  if (process.env.DRPY_DEBUG) console.error('[REQ] ' + url + ' | opts=' + JSON.stringify(opts || {}).slice(0, 300));
  try {
    let hdr = '-A "Mozilla/5.0"';
    if (opts && opts.headers) {
      hdr = Object.keys(opts.headers)
        .map((k) => '-H ' + JSON.stringify(k + ': ' + opts.headers[k]))
        .join(' ');
    }
    const body = execSync('curl -sL --max-time 25 ' + hdr + ' ' + JSON.stringify(url), {
      encoding: 'utf8',
      maxBuffer: 20 * 1024 * 1024
    });
    if (process.env.DRPY_DEBUG) console.error('[RES] ' + body.length + 'B ' + body.slice(0, 120).replace(/\s+/g, ' '));
    return body;
  } catch (e) {
    return '';
  }
}

/** 宿主 HTTP 原语：引擎 request() 的最终出口 */
function req(url, obj) {
  const content = __curl(url, obj || {});
  return { content: content, headers: {}, code: 200 };
}

/** 便捷包装（站点脚本里直接 request(url) 时用） */
function request(url, opts) {
  return __curl(url, opts || {});
}

// ───────────── 5. shim ─────────────
const localStore = {};
const shim = {
  console: { log() {}, error() {} },
  print() {},
  cheerio: {
    jp(expr, data) {
      if (typeof data === 'string') {
        try { data = JSON.parse(data); } catch (e) { return ''; }
      }
      return jpSelect(expr, data);
    },
    jinja2(tpl, vars) {
      if (!tpl) return '';
      return String(tpl).replace(/\{(\w+)\}/g, (_, k) => (vars && vars[k] !== undefined ? vars[k] : ''));
    }
  },
  模板: { getMubans: () => ({}), getMuban: () => ({}) },
  gbkTool: { decode: (b) => b },
  CryptoJS: {
    MD5: (s) => ({ toString: () => s }),
    enc: { Utf8: { parse: (s) => s }, Base64: { parse: (s) => s } },
    AES: { decrypt: () => ({ toString: () => '' }), encrypt: () => ({ toString: () => '' }) }
  },
  NODERSA: {
    encryptRSAWithPublicKey: () => '',
    decryptRSAWithPrivateKey: () => '',
    NodeRSA: () => ({ setOptions() {}, encrypt: () => '', decrypt: () => '' })
  },
  OcrApi: { classification: () => '' },
  request,
  req,
  fetch: (u) => request(u, {}),
  pdfh,
  pdfa,
  pd,
  pdfla: () => [],
  local: {
    set: (scope, k, v) => { localStore[scope + '|' + k] = v; },
    get: (scope, k) => (localStore[scope + '|' + k] === undefined ? '' : localStore[scope + '|' + k]),
    delete: (scope, k) => { delete localStore[scope + '|' + k]; }
  },
  joinUrl(base, rel) {
    if (!rel) return base;
    if (/^https?:/.test(rel)) return rel;
    if (!base) return rel;
    return String(base).replace(/\/+$/, '') + '/' + String(rel).replace(/^\/+/, '');
  }
};

// ───────────── 6. 加载引擎 ─────────────
// shim 与引擎同处一个函数作用域：引擎顶层 var 不能污染全局；
// 同时 init 里的 eval 必须能访问闭包变量 rule（drpy 写回站点配置的唯一途径）。
const engineCode = preprocessEngine(fs.readFileSync(enginePath, 'utf8'));
const factory = new Function(
  'console', 'print', 'cheerio', '模板', 'gbkTool', 'CryptoJS', 'NODERSA', 'OcrApi',
  'request', 'req', 'fetch', 'pdfh', 'pdfa', 'pd', 'pdfla', 'local', 'joinUrl',
  engineCode + '\nreturn {drpy: drpy, init: init, getRule: getRule};'
);
const E = factory(
  shim.console, shim.print, shim.cheerio, shim.模板, shim.gbkTool, shim.CryptoJS,
  shim.NODERSA, shim.OcrApi, shim.request, shim.req, shim.fetch, shim.pdfh, shim.pdfa, shim.pd,
  shim.pdfla, shim.local, shim.joinUrl
);
console.log('引擎加载: ' + typeof E.init);

// ───────────── 7. init 站点 + 调接口 ─────────────
const siteCode = sanitizeSiteCode(fs.readFileSync(sitePath, 'utf8'));
E.init(siteCode);
console.log('INIT title=' + E.getRule('title') + ' host=' + E.getRule('host'));

const parse = (v) => (typeof v === 'string' ? JSON.parse(v) : v);

try {
  const t0 = Date.now();
  const home = parse(E.drpy.home(true));
  console.log('HOME ' + (Date.now() - t0) + 'ms | class=' + (home.class ? home.class.length : 0));
  if (home.class && home.class.length) {
    console.log('  分类: ' + JSON.stringify(home.class.slice(0, 4)));
    const tid = home.class[1] ? home.class[1].type_id : home.class[0].type_id;
    const t1 = Date.now();
    const cat = parse(E.drpy.category(tid, '1', {}, {}));
    console.log('CAT tid=' + tid + ' ' + (Date.now() - t1) + 'ms | list=' +
      (cat.list ? cat.list.length : 0) + ' page=' + cat.page + '/' + cat.pagecount);
    if (cat.list && cat.list.length) {
      console.log('  首条: ' + JSON.stringify(cat.list[0]).slice(0, 240));
    }
  }
} catch (e) {
  console.log('ERR: ' + e);
}
