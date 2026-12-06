/**
 * QuickJsEngine - 基于 native QuickJS 的 spider 执行引擎（完全替代 ArkWeb V8 版）
 *
 * 与旧 JsEngine 的差异：
 *   - 同步执行、无隐藏 Web 组件、无轮询
 *   - 原生函数（pd/pdfh/pdfa/pdfla/aesX/base64/md5/joinUrl）经 C++ 回调 ArkTS JsBridge
 *   - http/https 经 C++ socket + mbedtls 同步实现，无需 WebView 或预取
 *   - prefetchHttps 保留为兜底（TLS 握手失败的自签站点可预取后走缓存）
 *
 * Apache-2.0 修改标注：本文件为 2026-12-06 新增。
 */
import qjs from 'libqjs_napi.so';
import * as JsBridge from './JsBridge';
import { httpGet } from '../utils/HttpUtil';

interface SpiderResult {
  success: boolean;
  result: string;
  error: string;
}

const contexts: Map<string, number> = new Map();
let bridgeRegistered: boolean = false;

/**
 * spider 脚本环境：把 NAPI 注入的 __napiBridge / __napiHttp 包装成
 * TVBox spider 期望的原生函数接口。__napiBridge/__napiHttp 由 C++ 在 create() 时注册。
 */
function buildShim(): string {
  return `
var NativeBridge = {
  __call: function(name, args) { return __napiBridge(name, JSON.stringify(args)); },
  joinUrl: function(p, c) { return this.__call('joinUrl', [p, c]); },
  pdfh: function(h, r) { return this.__call('pdfh', [h, r]); },
  pd: function(h, r, u) { return this.__call('pd', [h, r, u || '']); },
  pdfa: function(h, r) { return this.__call('pdfa', [h, r]); },
  pdfla: function(h, p, t, u, a) { return this.__call('pdfla', [h, p, t, u, a]); },
  aesX: function(m, e, i, ib, k, iv, ob) {
    return this.__call('aesX', [m, e, i, ib, k, iv, ob]);
  },
  base64Encode: function(s) { return this.__call('base64Encode', [s]); },
  base64Decode: function(s) { return this.__call('base64Decode', [s]); },
  md5: function(s) { return this.__call('md5', [s]); },
  http: function(url, options) { return __napiHttp(url, JSON.stringify(options || {})); },
  get: function(url) { return __napiHttp(url, '{}'); },
  post: function(url, body) { return __napiHttp(url, JSON.stringify({method:'POST', body:body})); }
};
var __httpsCache = {};
function httpsPrefetch(url, body) { __httpsCache[url] = body; }
var pdfh = function(h, r) { return NativeBridge.pdfh(h, r); };
var pd = function(h, r, u) { return NativeBridge.pd(h, r, u || ''); };
var pdfa = function(h, r) { return NativeBridge.pdfa(h, r); };
var joinUrl = function(p, c) { return NativeBridge.joinUrl(p, c); };
var md5 = function(s) { return NativeBridge.md5(s); };
var base64Encode = function(s) { return NativeBridge.base64Encode(s); };
var base64Decode = function(s) { return NativeBridge.base64Decode(s); };
`;
}

/** 注册 ArkTS 桥对象（一次即可） */
function ensureBridge(): void {
  if (bridgeRegistered) return;
  const bridge: Record<string, Object> = {
    'joinUrl': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativeJoinUrl(a[0], a[1]);
    },
    'pdfh': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativePdfh(a[0], a[1]);
    },
    'pd': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativePd(a[0], a[1], a[2]);
    },
    'pdfa': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativePdfa(a[0], a[1]);
    },
    'pdfla': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativePdfla(a[0], a[1], a[2], a[3], a[4]);
    },
    'aesX': (argsJson: string): string => {
      const a: Object[] = JSON.parse(argsJson) as Object[];
      return JsBridge.nativeAesX(String(a[0]), a[1] as boolean, String(a[2]),
        a[3] as boolean, String(a[4]), String(a[5]), a[6] as boolean);
    },
    'base64Encode': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativeBase64Encode(a[0]);
    },
    'base64Decode': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativeBase64Decode(a[0]);
    },
    'md5': (argsJson: string): string => {
      const a: string[] = JSON.parse(argsJson) as string[];
      return JsBridge.nativeMd5(a[0]);
    }
  };
  qjs.registerBridge(bridge);
  bridgeRegistered = true;
}

/** https 预取：ArkTS 异步 HTTP 完成后写入 QuickJS 缓存 */
export async function prefetchHttps(key: string, urls: string[]): Promise<void> {
  const h: number | undefined = contexts.get(key);
  if (h === undefined) return;
  for (const u of urls) {
    let body: string = '';
    try {
      body = await httpGet(u);
    } catch (_e) {
      body = '';
    }
    qjs.eval(h, 'httpsPrefetch(' + JSON.stringify(u) + ', ' + JSON.stringify(body) + ');');
  }
}

/** 创建上下文并加载 spider 源码（同步） */
export function loadSpider(key: string, jsCode: string): boolean {
  ensureBridge();
  const old = contexts.get(key);
  if (old !== undefined) {
    qjs.destroy(old);
    contexts.delete(key);
  }
  const h: number = qjs.create();
  if (h <= 0) return false;
  const res: string = qjs.eval(h, buildShim() + '\n' + jsCode + '\n;globalThis.__ready = true;');
  if (res.indexOf('{"error"') >= 0) {
    qjs.destroy(h);
    console.error('[QuickJsEngine] 脚本加载失败: ' + res.substring(0, 200));
    return false;
  }
  contexts.set(key, h);
  return true;
}

/** 同步调用 spider 方法 */
export function callSpider(key: string, method: string, argsJson: string): SpiderResult {
  const h = contexts.get(key);
  if (h === undefined) {
    return { success: false, result: '', error: 'spider not loaded: ' + key };
  }
  const out: string = qjs.call(h, method, argsJson);
  if (out.indexOf('{"error"') === 0) {
    return { success: false, result: '', error: out };
  }
  let result: string = out;
  try {
    const parsed: Object = JSON.parse(out) as Object;
    if (typeof parsed === 'string') result = parsed as string;
  } catch (_e) {}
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
