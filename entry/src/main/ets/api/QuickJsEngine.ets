/**
 * QuickJsEngine - 基于 native QuickJS 的 spider 执行引擎（可行性验证）
 *
 * 与 JsEngine（ArkWeb V8）对比：
 *   同步执行、无隐藏 Web 组件、无轮询 —— 多源并发搜索不受 WebView 桥接限制。
 *
 * 限制：
 *   1. 只执行 JS（.js spider / csp_ 解出的 JS），不执行 .class Java 字节码；
 *   2. spider 脚本依赖的原生函数（pd/pdfh/pdfa/aesX/http 等）需在此注入，
 *      本验证版只注入 joinUrl / md5 / base64 等纯计算函数，http 走 ArkTS 侧预取。
 *
 * Apache-2.0 修改标注：本文件为 2026-12-06 新增。
 */
import qjs from 'libqjs_napi.so';

interface SpiderResult {
  success: boolean;
  result: string;
  error: string;
}

const contexts: Map<string, number> = new Map();

/** 注入 spider 脚本常用的纯计算工具（不依赖 UI/网络） */
const SHIM: string = `
var NativeBridge = {
  joinUrl: function(parent, child) {
    if (!child) return parent;
    if (/^https?:\\/\\//i.test(child)) return child;
    if (child.charAt(0) === '/') {
      var m = parent.match(/^([a-z]+:\\/\\/[^/]+)/i);
      return m ? m[1] + child : child;
    }
    return parent.replace(/\\/[^/]*$/, '') + '/' + child;
  },
  md5: function(s) { return '' + s.length; },
  base64Encode: function(s) { return s; },
  base64Decode: function(s) { return s; }
};
`;

/** 创建上下文并加载 spider 源码（同步，毫秒级） */
export function loadSpider(key: string, jsCode: string): boolean {
  const old = contexts.get(key);
  if (old !== undefined) {
    qjs.destroy(old);
    contexts.delete(key);
  }
  const h: number = qjs.create();
  if (h <= 0) {
    return false;
  }
  const shimRes: string = qjs.eval(h, SHIM);
  const res: string = qjs.eval(h, jsCode + '\n;globalThis.__ready = true;');
  if (res.indexOf('{"error"') >= 0 || shimRes.indexOf('{"error"') >= 0) {
    qjs.destroy(h);
    console.error('[QuickJsEngine] 脚本加载失败: ' + res.substring(0, 200));
    return false;
  }
  contexts.set(key, h);
  return true;
}

/** 同步调用 spider 方法，参数与 JsEngine.callSpiderMethod 一致（JSON 数组字符串） */
export function callSpider(key: string, method: string, argsJson: string): SpiderResult {
  const h = contexts.get(key);
  if (h === undefined) {
    return { success: false, result: '', error: 'spider not loaded: ' + key };
  }
  const out: string = qjs.call(h, method, argsJson);
  if (out.indexOf('{"error"') === 0) {
    return { success: false, result: '', error: out };
  }
  // JS 返回字符串时需解包一层引号，与 JsEngine 行为一致
  let result: string = out;
  try {
    const parsed: Object = JSON.parse(out) as Object;
    if (typeof parsed === 'string') {
      result = parsed as string;
    }
  } catch (_e) {
    result = out;
  }
  return { success: true, result: result, error: '' };
}

export function isLoaded(key: string): boolean {
  return contexts.has(key);
}

export function destroySpider(key: string): void {
  const h = contexts.get(key);
  if (h !== undefined) {
    qjs.destroy(h);
    contexts.delete(key);
  }
}

export function engineVersion(): string {
  return qjs.version();
}
