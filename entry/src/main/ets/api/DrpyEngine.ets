/**
 * DrpyEngine - 在 native QuickJS 中运行 drpy2 JS 引擎（方案 D）
 *
 * drpy2.min.js 来自 TVBox 生态（drpy 作者，MIT 衍生），是 ESM 模块，
 * 依赖 assets:// 内置库与 4 个远程库。本模块做三件事：
 *   1. ESM → 全局脚本预处理（去 import、export default → var drpy）
 *   2. 注入 shim：cheerio.jp/jinja2、pdfh/pdfa/pd、CryptoJS、request
 *   3. 把引擎 eval 站点脚本改成 new Function（避免 var 重声明）
 *
 * 可行性验证（2026-12-06）：真实 drpy2.min.js + 磁力熊站点脚本在
 * 主机 QuickJS 上 init() 成功，category() 调用链跑通。
 *
 * 限制：cheerio.jp 是简化实现（只支持 class 选择器），完整 DOM 解析
 *       需接 JsBridge.nativePdfh/nativePdfa（留作后续）。
 */
import qjs from 'libqjs_napi.so';
import { ensureBridgeRegistered } from './BridgeRegistry';

interface DrpyResult {
  success: boolean;
  data: string;
  error: string;
}

const engines: Map<string, number> = new Map();

/** ESM → 全局脚本：去 import / export default，修 eval 作用域 */
export function preprocessEngine(esmCode: string): string {
  let s = esmCode;
  // 去 import 语句
  s = s.replace(/^\s*import[^;\n]*;?\s*$/gm, '');
  s = s.replace(/import\s+cheerio\s+from\s*"[^"]*";?/g, '');
  s = s.replace(/import"[^"]*";?/g, '');
  s = s.replace(/import\s+模板\s+from\s*"[^"]*";?/g, '');
  s = s.replace(/import\{gbkTool\}from"[^"]*";?/g, '');
  // export default → var drpy
  s = s.replace(/export\s+default\s*\{([\s\S]*?)\};?\s*$/, 'var drpy = {$1};');
  // defaultParser 移到末尾（避免 TDZ）
  const dp = 'const defaultParser={pdfh:pdfh,pdfa:pdfa,pd:pd};';
  if (s.indexOf(dp) >= 0) {
    s = s.replace(dp, '');
    const idx = s.lastIndexOf('var drpy = {');
    s = s.slice(0, idx) + dp + '\n' + s.slice(idx);
  }
  // eval 作用域隔离：改 new Function
  s = s.replace(/eval\("\(function\(\)\{"\+js\.replace\("var rule","rule"\)\+"\}\)\(\)"\)/g,
                '(new Function(js.replace("var rule","rule")))()');
  s = s.replace(/eval\("\(function\(\)\{"\+ext\.replace\("var rule","rule"\)\+"\}\)\(\)"\)/g,
                '(new Function(ext.replace("var rule","rule")))()');
  return s;
}

/** 注入 shim：把 QuickJS NAPI 函数包装成 drpy 需要的全局依赖 */
function buildShim(): string {
  return `
var console = { log: function(){}, error: function(){} };
var print = function(){};
var cheerio = {
  jp: function(sel, html) {
    if (!html) return '';
    if (sel && sel.charAt(0) === '.') {
      var cls = sel.slice(1).split(/[ :\\[]/)[0];
      var re = new RegExp('class="[^"]*\\\\b' + cls + '\\\\b[^"]*"[^>]*>([^<]*)');
      var m = re.exec(html); return m ? m[1].trim() : '';
    }
    return String(html).replace(/<[^>]*>/g, '').trim().slice(0, 300);
  },
  jinja2: function(tpl, vars) {
    if (!tpl) return '';
    return String(tpl).replace(/\\{(\\w+)\\}/g, function(_, k){ return vars && vars[k] !== undefined ? vars[k] : ''; });
  }
};
var 模板 = { getMubans: function(){ return {}; }, getMuban: function(){ return {}; } };
var gbkTool = { decode: function(b){ return b; } };
var CryptoJS = {
  MD5: function(s){ return { toString: function(){ return s; } }; },
  enc: { Utf8: { parse: function(s){ return s; } }, Base64: { parse: function(s){ return s; } } },
  AES: { decrypt: function(){ return { toString: function(){ return ''; } }; } }
};
var NODERSA = {
  encryptRSAWithPublicKey: function(){ return 'stub'; },
  decryptRSAWithPrivateKey: function(){ return 'stub'; },
  NodeRSA: function(){ return { setOptions:function(){}, encrypt:function(){return 'stub';}, decrypt:function(){return 'stub';} }; }
};
var OcrApi = { classification: function(){ return 'stub'; } };
var request = function(url, opts) {
  if (typeof __napiHttp === 'function') return __napiHttp(url, JSON.stringify(opts || {}));
  return '';
};
var pdfh = function(h, r) { return cheerio.jp(r, h); };
var pdfa = function(h, r) { return [cheerio.jp(r, h)]; };
var pd = function(h, r) { return cheerio.jp(r, h); };
var joinUrl = function(p, c) { return __napiBridge("joinUrl", JSON.stringify([p, c])); };
`;
}

/** 加载 drpy 引擎（每个站点一个独立上下文） */
export function loadEngine(key: string, engineCode: string): boolean {
  ensureBridgeRegistered();
  const old = engines.get(key);
  if (old !== undefined) { qjs.destroy(old); engines.delete(key); }
  const h = qjs.create();
  if (h <= 0) return false;
  const code = buildShim() + '\n' +
    'var E = eval("(function(){\\n" + ' + JSON.stringify(preprocessEngine(engineCode)) +
    ' + "\\nreturn {drpy:drpy,init:init,getRule:getRule};\\n})()");';
  const res = qjs.eval(h, code);
  if (res.indexOf('{"error"') >= 0) {
    qjs.destroy(h);
    console.error('[DrpyEngine] 加载失败: ' + res.substring(0, 200));
    return false;
  }
  engines.set(key, h);
  return true;
}

/** 初始化站点规则（siteCode 为 JS 源码字符串） */
export function initSite(key: string, siteCode: string): DrpyResult {
  const h = engines.get(key);
  if (h === undefined) return { success: false, data: '', error: 'engine not loaded' };
  const res = qjs.eval(h, 'E.init(' + JSON.stringify(siteCode) + '); JSON.stringify(E.getRule("title") || "");');
  if (res.indexOf('{"error"') >= 0) return { success: false, data: '', error: res };
  return { success: true, data: res, error: '' };
}

/** 调用 drpy 方法（category/detail/search/play/home） */
export function call(key: string, method: string, args: Object[]): DrpyResult {
  const h = engines.get(key);
  if (h === undefined) return { success: false, data: '', error: 'engine not loaded' };
  const argsJson = JSON.stringify(args);
  const res = qjs.eval(h, 'JSON.stringify(E.drpy.' + method + '.apply(E.drpy, ' + argsJson + '));');
  if (res.indexOf('{"error"') >= 0) return { success: false, data: '', error: res };
  return { success: true, data: res, error: '' };
}

export function destroy(key: string): void {
  const h = engines.get(key);
  if (h !== undefined) { qjs.destroy(h); engines.delete(key); }
}
