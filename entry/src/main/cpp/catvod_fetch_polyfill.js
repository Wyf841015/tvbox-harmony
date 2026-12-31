'use strict';
// 读取 App 设置里同步过来的环境变量（B 站 Cookie 等）
try {
  const fs = require('node:fs');
  const path = require('node:path');
  const envFile = path.join(process.cwd(), 'catvod_env.json');
  const envObj = JSON.parse(fs.readFileSync(envFile, 'utf8'));
  for (const k of Object.keys(envObj)) process.env[k] = String(envObj[k]);
} catch (_e) {}
// phone 上 --jitless 会禁用 WebAssembly，Node 24 的全局 fetch(undici) 需要 WebAssembly，
// 因此在 Node 启动前替换成基于 node:http/https 的轻量实现。仅用于 CatVod 源。
delete globalThis.fetch;
delete globalThis.Headers;
delete globalThis.Request;
delete globalThis.Response;
delete globalThis.FormData;

const http = require('node:http');
const https = require('node:https');
const { URL } = require('node:url');

class Headers {
  constructor(init) {
    this._m = new Map();
    if (init) {
      if (typeof init.forEach === 'function') {
        init.forEach((v, k) => this._m.set(String(k).toLowerCase(), String(v)));
      } else if (typeof init === 'object') {
        for (const k of Object.keys(init)) this._m.set(k.toLowerCase(), String(init[k]));
      }
    }
  }
  get(k) { const v = this._m.get(String(k).toLowerCase()); return v === undefined ? null : v; }
  set(k, v) { this._m.set(String(k).toLowerCase(), String(v)); }
  has(k) { return this._m.has(String(k).toLowerCase()); }
  forEach(cb) { this._m.forEach((v, k) => cb(v, k)); }
  keys() { return this._m.keys(); }
  values() { return this._m.values(); }
  [Symbol.iterator]() { return this._m[Symbol.iterator](); }
}

class Response {
  constructor(body, init) {
    init = init || {};
    this._body = body === undefined || body === null ? Buffer.alloc(0) : Buffer.isBuffer(body) ? body : Buffer.from(String(body));
    this.status = init.status || 200;
    this.statusText = init.statusText || '';
    this.ok = this.status >= 200 && this.status < 300;
    this.headers = new Headers(init.headers);
    this.url = init.url || '';
    this.redirected = false;
  }
  async text() { return this._body.toString('utf8'); }
  async json() { return JSON.parse(this._body.toString('utf8')); }
  async arrayBuffer() { return this._body.buffer.slice(this._body.byteOffset, this._body.byteOffset + this._body.byteLength); }
  get body() { return null; }
}

function normalizeHeaders(h) {
  const out = {};
  if (!h) return out;
  if (h instanceof Headers) h.forEach((v, k) => { out[k] = v; });
  else if (Array.isArray(h)) h.forEach((p) => { out[p[0]] = p[1]; });
  else for (const k of Object.keys(h)) out[k] = h[k];
  return out;
}

globalThis.fetch = function fetch(input, init) {
  init = init || {};
  const url = new URL(typeof input === 'string' ? input : String(input));
  const mod = url.protocol === 'https:' ? https : http;
  const method = (init.method || 'GET').toUpperCase();
  const headers = normalizeHeaders(init.headers);
  let body = init.body;
  if (body && typeof body !== 'string' && !Buffer.isBuffer(body)) body = JSON.stringify(body);
  if (body !== undefined && body !== null && !('content-length' in Object.fromEntries(Object.entries(headers).map(([k, v]) => [k.toLowerCase(), v])))) {
    headers['Content-Length'] = Buffer.byteLength(String(body));
  }
  const doRequest = (u, redirects) => new Promise((resolve, reject) => {
    const req = mod.request(u, { method, headers, timeout: init.timeout || 30000 }, (res) => {
      const chunks = [];
      res.on('data', (c) => chunks.push(c));
      res.on('end', () => {
        const buf = Buffer.concat(chunks);
        const loc = res.headers.location;
        if (loc && [301, 302, 303, 307, 308].includes(res.statusCode) && redirects < 5) {
          const next = new URL(loc, u);
          resolve(doRequest(next, redirects + 1));
          return;
        }
        resolve(new Response(buf, { status: res.statusCode, statusText: res.statusMessage, headers: res.headers, url: u.toString() }));
      });
    });
    req.on('error', reject);
    if (init.signal && init.signal.aborted) { req.destroy(); reject(new Error('aborted')); return; }
    if (init.signal) init.signal.addEventListener('abort', () => req.destroy());
    if (body !== undefined && body !== null) req.write(body);
    req.end();
  });
  return doRequest(url, 0);
};

// Node 内部 fetch 是 lazy getter，普通赋值可能被后续引导阶段重新定义；用不可配置属性钉死。
Object.defineProperty(globalThis, 'fetch', { value: globalThis.fetch, writable: false, configurable: false, enumerable: true });
Object.defineProperty(globalThis, 'Headers', { value: Headers, writable: false, configurable: false, enumerable: true });
Object.defineProperty(globalThis, 'Response', { value: Response, writable: false, configurable: false, enumerable: true });
Object.defineProperty(globalThis, 'Request', { value: function Request(url, init) { return { url, init: init || {} }; }, writable: false, configurable: false, enumerable: true });
// 兜底：任何内部 undici 请求直接返回本 polyfill，绝不触发 WebAssembly。
const Module = require('node:module');
const _load = Module._load;
Module._load = function (request, parent, isMain) {
  if (request === 'undici' || request === 'node:undici' ||
      request === 'node:internal/deps/undici/undici') {
    return { fetch: globalThis.fetch, Headers, Response,
             Request: globalThis.Request, FormData: class FormData {} };
  }
  return _load.apply(this, arguments);
};
// Node 内部 undici 即使被拦截仍可能在某个异步路径被拉起并因 --jitless 无 WebAssembly 抛错。
// 该错误不影响猫源自身的 http/axios 请求，吞掉它避免整个 App 被 Node 的 exit(1) 带崩。
process.on('uncaughtException', (e) => {
  const msg = e && e.message ? String(e.message) : String(e);
  if (msg.indexOf('WebAssembly is not defined') >= 0) {
    console.error('[catvod_fetch_polyfill] suppressed undici WASM error');
    return;
  }
  console.error('[catvod_fetch_polyfill] uncaught: ' + (e && e.stack ? e.stack : msg));
});
process.on('unhandledRejection', (e) => {
  console.error('[catvod_fetch_polyfill] unhandled rejection: ' + (e && e.stack ? e.stack : String(e)));
});

// ===== GitHub 镜像加速：拦截 node:http / node:https（axios / follow-redirects 等） =====
// 猫源 spider 内部请求（axios）走 node:http/https，不经过上面的 fetch polyfill。
// 这里在 request 层做「镜像优先、失败回落直连」的 URL 改写：
//   - 仅处理 GitHub 系域名的 GET/HEAD，且不带 Authorization/Cookie（不把凭证交给第三方镜像）
//   - 镜像配置由 App 写入 catvod_mirror.json，按 mtime 热读取
//   - 返回兼容 ClientRequest 的 EventEmitter 包装，镜像失败/错误状态自动切下一个候选
(function installGithubMirrorPatch() {
  const nodeFs = require('node:fs');
  const nodePath = require('node:path');
  const EventEmitter = require('node:events').EventEmitter;
  const nodeHttp = require('node:http');
  const nodeHttps = require('node:https');
  const NodeURL = require('node:url').URL;

  const GITHUB_HOSTS = ['raw.githubusercontent.com', 'github.com', 'gist.githubusercontent.com',
    'codeload.github.com', 'objects.githubusercontent.com', 'githubusercontent.com', 'github.io'];
  const DEFAULT_SITES = ['https://gh-proxy.com/', 'https://gitproxy.click/'];
  const MAX_REDIRECTS = 5;

  const origHttpRequest = nodeHttp.request;
  const origHttpsRequest = nodeHttps.request;

  function isGithubHost(host) {
    const h = String(host || '').toLowerCase();
    if (!h) return false;
    for (let i = 0; i < GITHUB_HOSTS.length; i++) {
      const gh = GITHUB_HOSTS[i];
      if (h === gh || h.endsWith('.' + gh)) return true;
    }
    return false;
  }

  // 这些 GitHub 域名返回的应是文件/二进制；镜像若回 200 text/html 说明被劫持或错误页
  function isFileGithubHost(host) {
    const h = String(host || '').toLowerCase();
    return h === 'raw.githubusercontent.com' || h === 'gist.githubusercontent.com' ||
      h === 'objects.githubusercontent.com' || h === 'codeload.github.com';
  }

  let mirrorMtime = -1;
  let mirrorCfg = { enabled: true, sites: DEFAULT_SITES.slice() };

  function loadMirrorCfg() {
    try {
      const cfgPath = nodePath.join(process.cwd(), 'catvod_mirror.json');
      const st = nodeFs.statSync(cfgPath);
      const mt = st.mtimeMs || st.mtime || 0;
      if (mt !== mirrorMtime) {
        mirrorMtime = mt;
        const raw = JSON.parse(nodeFs.readFileSync(cfgPath, 'utf8'));
        const arr = raw && Array.isArray(raw.sites) ? raw.sites : [];
        const sites = [];
        for (let i = 0; i < arr.length; i++) {
          let s = String(arr[i] || '').trim();
          if (!s) continue;
          if (s.indexOf('http://') !== 0 && s.indexOf('https://') !== 0) s = 'https://' + s;
          if (s.charAt(s.length - 1) !== '/') s += '/';
          if (sites.indexOf(s) < 0) sites.push(s);
        }
        mirrorCfg = { enabled: !(raw && raw.enabled === false), sites: sites };
      }
    } catch (_e) {}
    return mirrorCfg;
  }

  function parseArgs(args, defaultProtocol) {
    let urlArg = null;
    let options = {};
    let cb = null;
    const a0 = args[0];
    if (typeof a0 === 'string' || a0 instanceof NodeURL) {
      urlArg = a0;
      if (typeof args[1] === 'function') {
        cb = args[1];
      } else if (args[1] && typeof args[1] === 'object') {
        options = args[1];
        if (typeof args[2] === 'function') cb = args[2];
      }
    } else if (a0 && typeof a0 === 'object') {
      options = a0;
      if (typeof args[1] === 'function') cb = args[1];
    } else {
      return { targetUrl: null, options: options, cb: cb };
    }
    let targetUrl = null;
    try {
      if (urlArg) {
        targetUrl = new NodeURL(String(urlArg));
      } else {
        const proto = options.protocol || defaultProtocol;
        let hostname = options.hostname || '';
        let port = options.port || '';
        if (!hostname && options.host) {
          const parts = String(options.host).split(':');
          hostname = parts[0];
          if (!port && parts[1]) port = parts[1];
        }
        let p = options.path || options.pathname || '/';
        if (!options.path && options.search) p += options.search;
        if (p.charAt(0) !== '/') p = '/' + p;
        targetUrl = new NodeURL(proto + '//' + hostname + (port ? ':' + port : '') + p);
      }
    } catch (_e) {
      targetUrl = null;
    }
    return { targetUrl: targetUrl, options: options, cb: cb };
  }

  function shouldRewrite(parsed) {
    const u = parsed.targetUrl;
    if (!u) return false;
    if (u.protocol !== 'http:' && u.protocol !== 'https:') return false;
    if (!isGithubHost(u.hostname)) return false;
    const method = String(parsed.options.method || 'GET').toUpperCase();
    if (method !== 'GET' && method !== 'HEAD') return false;
    if (parsed.options.auth) return false;
    const headers = parsed.options.headers || {};
    const keys = Object.keys(headers);
    for (let i = 0; i < keys.length; i++) {
      const lk = String(keys[i]).toLowerCase();
      if (lk === 'authorization' || lk === 'cookie' || lk === 'proxy-authorization') return false;
    }
    const cfg = loadMirrorCfg();
    return cfg.enabled && cfg.sites.length > 0;
  }

  function buildOptions(parsed, targetUrl, isMirror) {
    const base = parsed.options || {};
    const out = {};
    const keys = Object.keys(base);
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i];
      if (k === 'protocol' || k === 'host' || k === 'hostname' || k === 'port' || k === 'path' ||
          k === 'pathname' || k === 'search' || k === 'href' || k === 'origin' || k === 'servername' ||
          k === 'auth' || k === 'createConnection') continue;
      if (isMirror && (k === 'agent' || k === 'lookup')) continue;
      out[k] = base[k];
    }
    out.protocol = targetUrl.protocol;
    out.hostname = targetUrl.hostname;
    if (targetUrl.port) out.port = targetUrl.port;
    out.path = targetUrl.pathname + targetUrl.search;
    out.method = String(base.method || 'GET').toUpperCase();
    const headers = {};
    const src = base.headers || {};
    const hkeys = Object.keys(src);
    for (let i = 0; i < hkeys.length; i++) {
      const hk = hkeys[i];
      const lk = String(hk).toLowerCase();
      if (lk === 'host' || lk === 'hostname' || lk === 'content-length') continue;
      headers[hk] = src[hk];
    }
    out.headers = headers;
    return out;
  }

  function discardRes(res) {
    try { res.on('error', function () {}); } catch (_e) {}
    try { res.resume(); } catch (_e) {}
  }

  class MirrorRequest extends EventEmitter {
    constructor(parsed) {
      super();
      this._parsed = parsed;
      this._destroyed = false;
      this._ended = false;
      this._chunks = [];
      this._current = null;
      this._candidates = [];
      this._timeoutMs = 0;
      this._noDelay = null;
      this._keepAlive = null;
      this._headerOverrides = {};
      this._removedHeaders = {};
      this._redirects = 0;
      this._visited = {};
      this._finished = false;
      const initial = parsed.targetUrl.href;
      this._visited[initial] = true;
      this._buildCandidates(initial);
      if (typeof parsed.cb === 'function') this.on('response', parsed.cb);
      this._start(0);
    }

    _buildCandidates(href) {
      this._targetHref = href;
      try { this._targetHost = new NodeURL(href).hostname; } catch (_e) { this._targetHost = ''; }
      const cfg = loadMirrorCfg();
      const list = [];
      if (cfg.enabled) {
        for (let i = 0; i < cfg.sites.length; i++) {
          list.push({ href: cfg.sites[i] + href, mirror: true });
        }
      }
      list.push({ href: href, mirror: false });
      this._candidates = list;
    }

    _start(index) {
      if (this._destroyed) return;
      const cand = this._candidates[index];
      if (!cand) {
        const err = new Error('gh-mirror: no candidate');
        process.nextTick(() => { if (!this._destroyed) this.emit('error', err); });
        return;
      }
      let req = null;
      try {
        const u = new NodeURL(cand.href);
        const opts = buildOptions(this._parsed, u, cand.mirror);
        const ovKeys = Object.keys(this._headerOverrides);
        for (let i = 0; i < ovKeys.length; i++) {
          const k = ovKeys[i];
          if (!this._removedHeaders[k]) opts.headers[k] = this._headerOverrides[k];
        }
        const isHttps = u.protocol === 'https:';
        const fn = isHttps ? origHttpsRequest : origHttpRequest;
        req = fn.call(isHttps ? nodeHttps : nodeHttp, opts);
      } catch (e) {
        if (index < this._candidates.length - 1) {
          this._start(index + 1);
          return;
        }
        const err = e;
        process.nextTick(() => { if (!this._destroyed) this.emit('error', err); });
        return;
      }
      if (cand.mirror) {
        console.log('[gh-mirror] ' + String(this._parsed.options.method || 'GET').toUpperCase() + ' ' + cand.href);
      }
      this._attach(req, index);
    }

    _attach(req, index) {
      const self = this;
      this._current = req;
      if (this._timeoutMs > 0) { try { req.setTimeout(this._timeoutMs); } catch (_e) {} }
      if (this._noDelay !== null) { try { req.setNoDelay(this._noDelay); } catch (_e) {} }
      if (this._keepAlive !== null) { try { req.setSocketKeepAlive(this._keepAlive[0], this._keepAlive[1]); } catch (_e) {} }
      const forward = ['socket', 'timeout', 'upgrade', 'connect', 'continue', 'information', 'finish', 'drain', 'abort', 'close'];
      for (let i = 0; i < forward.length; i++) {
        (function (ev) {
          req.on(ev, function () {
            if (self._current !== req) return;
            const a = Array.prototype.slice.call(arguments);
            self.emit.apply(self, [ev].concat(a));
          });
        })(forward[i]);
      }
      req.on('error', function (err) {
        if (self._current !== req) return;
        self._onReqError(err, index);
      });
      req.on('response', function (res) {
        if (self._current !== req) { discardRes(res); return; }
        self._onRes(res, index, req);
      });
      if (this._ended) {
        for (let i = 0; i < this._chunks.length; i++) {
          try { req.write(this._chunks[i]); } catch (_e) {}
        }
        try { req.end(); } catch (_e) {}
      }
    }

    _detachAndDestroy() {
      const old = this._current;
      this._current = null;
      if (old) { try { old.destroy(); } catch (_e) {} }
    }

    _onReqError(err, index) {
      if (this._destroyed) {
        this.emit('error', err);
        return;
      }
      if (index < this._candidates.length - 1) {
        console.log('[gh-mirror] fallback after error: ' + (err && err.message ? err.message : String(err)));
        this._detachAndDestroy();
        this._start(index + 1);
        return;
      }
      this.emit('error', err);
    }

    _onRes(res, index, req) {
      const code = res.statusCode || 0;
      const cand = this._candidates[index];
      const loc = res.headers ? res.headers.location : undefined;
      // 镜像返回 200 text/html（被劫持/错误页）：文件类 GitHub 域名直接换下一个候选
      if (cand.mirror && code === 200 && isFileGithubHost(this._targetHost) && index < this._candidates.length - 1) {
        const ct = String((res.headers && res.headers['content-type']) || '').toLowerCase();
        if (ct.indexOf('text/html') === 0) {
          console.log('[gh-mirror] fallback after html page');
          discardRes(res);
          this._detachAndDestroy();
          this._start(index + 1);
          return;
        }
      }
      if (code >= 300 && code < 400 && loc) {
        let nextUrl = null;
        try { nextUrl = new NodeURL(String(loc), cand.href); } catch (_e) {}
        if (nextUrl && isGithubHost(nextUrl.hostname) && this._redirects < MAX_REDIRECTS && !this._visited[nextUrl.href]) {
          discardRes(res);
          this._redirects++;
          this._visited[nextUrl.href] = true;
          this._detachAndDestroy();
          this._buildCandidates(nextUrl.href);
          this._start(0);
          return;
        }
        if (cand.mirror && index < this._candidates.length - 1) {
          console.log('[gh-mirror] fallback after redirect ' + code + ' -> ' + String(loc).substring(0, 100));
          discardRes(res);
          this._detachAndDestroy();
          this._start(index + 1);
          return;
        }
        this._emitResponse(res);
        return;
      }
      if (code >= 400 && index < this._candidates.length - 1) {
        console.log('[gh-mirror] fallback after status ' + code);
        discardRes(res);
        this._detachAndDestroy();
        this._start(index + 1);
        return;
      }
      this._emitResponse(res);
    }

    _emitResponse(res) {
      if (this._finished) { discardRes(res); return; }
      this._finished = true;
      this.emit('response', res);
    }

    write(chunk, encoding, cb) {
      if (typeof encoding === 'function') { cb = encoding; encoding = undefined; }
      let buf;
      if (typeof chunk === 'string') buf = Buffer.from(chunk, encoding || 'utf8');
      else if (Buffer.isBuffer(chunk)) buf = chunk;
      else if (chunk instanceof Uint8Array) buf = Buffer.from(chunk);
      else buf = Buffer.from(String(chunk));
      this._chunks.push(buf);
      if (this._current) return this._current.write(chunk, encoding, cb);
      if (typeof cb === 'function') process.nextTick(cb);
      return true;
    }

    end(chunk, encoding, cb) {
      if (typeof chunk === 'function') { cb = chunk; chunk = undefined; encoding = undefined; }
      else if (typeof encoding === 'function') { cb = encoding; encoding = undefined; }
      if (chunk !== undefined && chunk !== null) {
        let buf;
        if (typeof chunk === 'string') buf = Buffer.from(chunk, encoding || 'utf8');
        else if (Buffer.isBuffer(chunk)) buf = chunk;
        else buf = Buffer.from(chunk);
        this._chunks.push(buf);
      }
      this._ended = true;
      if (this._current) {
        if (chunk !== undefined && chunk !== null) this._current.end(chunk, encoding, cb);
        else if (typeof cb === 'function') this._current.end(cb);
        else this._current.end();
      } else if (typeof cb === 'function') {
        process.nextTick(cb);
      }
      return this;
    }

    abort() {
      if (this._destroyed) return;
      this._destroyed = true;
      if (this._current) { try { this._current.abort(); } catch (_e) {} }
    }

    destroy(err) {
      if (this._destroyed) return this;
      this._destroyed = true;
      if (this._current) { try { this._current.destroy(err); } catch (_e) {} }
      return this;
    }

    setTimeout(ms, cb) {
      this._timeoutMs = ms;
      if (typeof cb === 'function') this.once('timeout', cb);
      if (this._current && this._current.setTimeout) this._current.setTimeout(ms);
      return this;
    }

    setNoDelay(v) {
      this._noDelay = v === undefined ? true : v;
      if (this._current && this._current.setNoDelay) this._current.setNoDelay(this._noDelay);
      return this;
    }

    setSocketKeepAlive(enable, initialDelay) {
      this._keepAlive = [enable, initialDelay];
      if (this._current && this._current.setSocketKeepAlive) this._current.setSocketKeepAlive(enable, initialDelay);
      return this;
    }

    flushHeaders() {
      if (this._current && this._current.flushHeaders) this._current.flushHeaders();
    }

    setHeader(name, value) {
      const key = String(name);
      this._headerOverrides[key] = value;
      delete this._removedHeaders[key];
      if (this._current && this._current.setHeader) this._current.setHeader(name, value);
      return this;
    }

    removeHeader(name) {
      const key = String(name);
      delete this._headerOverrides[key];
      this._removedHeaders[key] = true;
      if (this._current && this._current.removeHeader) this._current.removeHeader(name);
    }

    getHeader(name) {
      if (Object.prototype.hasOwnProperty.call(this._headerOverrides, name)) return this._headerOverrides[name];
      if (this._current && this._current.getHeader) return this._current.getHeader(name);
      return undefined;
    }

    getHeaders() {
      if (this._current && this._current.getHeaders) return this._current.getHeaders();
      return {};
    }

    get socket() { return this._current ? this._current.socket : null; }
    get connection() { return this.socket; }
    get aborted() { return this._destroyed; }
    get destroyed() { return this._destroyed; }
    get writableEnded() { return this._ended; }
  }

  function dispatch(defaultProtocol, mod, origFn, args) {
    let parsed = null;
    try { parsed = parseArgs(args, defaultProtocol); } catch (_e) { parsed = null; }
    if (!parsed || !parsed.targetUrl || !shouldRewrite(parsed)) {
      return origFn.apply(mod, args);
    }
    return new MirrorRequest(parsed);
  }

  nodeHttp.request = function request() {
    return dispatch('http:', nodeHttp, origHttpRequest, Array.prototype.slice.call(arguments));
  };
  nodeHttps.request = function request() {
    return dispatch('https:', nodeHttps, origHttpsRequest, Array.prototype.slice.call(arguments));
  };
  nodeHttp.get = function get() {
    const req = nodeHttp.request.apply(nodeHttp, arguments);
    req.end();
    return req;
  };
  nodeHttps.get = function get() {
    const req = nodeHttps.request.apply(nodeHttps, arguments);
    req.end();
    return req;
  };
})();

// ============ 全源通用：本地 spider 代理 m3u8 分片 URL 扩展名兜底 ============
// 背景：FFmpeg HLS demuxer 的 allowed_segment_extensions 只按 URL path 的扩展名校验。
// 部分 spider 代理把分片/变体写成 /proxy/xxx/0?...&type=ts（path 无扩展名，类型只在 query），
// 导致 "URL ... is not in allowed_segment_extensions"、avformat_open_input failed err=-1094995529。
// 这里在猫源 Node 本地 HTTP 响应层对【所有】spider 代理输出的 m3u8 播放列表统一规整：
// 仅当 URL 指向本机代理（或相对路径）且 path 缺少媒体扩展名时，
// 按 query type= / query path= / EXT-X-STREAM-INF / EXTINF 推断扩展名并补到 path 上；
// 不改动 query、路由参数、签名、远程 URL 与分片二进制内容。
(() => {
  const origWriteHead = http.ServerResponse.prototype.writeHead;
  const origSetHeader = http.ServerResponse.prototype.setHeader;
  const origWrite = http.ServerResponse.prototype.write;
  const origEnd = http.ServerResponse.prototype.end;

  const EXTS = new Set([
    'm3u8', 'ts', 'm4s', 'mp4', 'm4v', 'mov', 'aac', 'mp3', 'flv',
    'mkv', 'avi', 'webvtt', 'vtt', 'ogg', 'ogv', 'wav', 'mpd'
  ]);
  const M3U8_CT_RE = /mpegurl|x-mpegurl/i;
  const M3U8_URL_RE = /\.m3u8(?:[?#]|$)|(?:[?&]type=[^&]*m3u8(?:&|$))/i;
  const LOCAL_HOST_RE = /^(?:127\.0\.0\.1|localhost|\[::1\]|0\.0\.0\.0)(?::\d+)?$/i;

  function toBuf(chunk, enc) {
    if (Buffer.isBuffer(chunk)) return chunk;
    if (typeof chunk === 'string') return Buffer.from(chunk, enc || 'utf8');
    if (chunk instanceof Uint8Array) return Buffer.from(chunk);
    return Buffer.from(String(chunk));
  }

  function extFromPathname(pathname) {
    const idx = pathname.lastIndexOf('.');
    if (idx < 0) return null;
    const slash = pathname.lastIndexOf('/');
    if (idx < slash) return null;
    const ext = pathname.slice(idx + 1).toLowerCase();
    return EXTS.has(ext) ? ext : null;
  }

  function inferExt(rawUrl, isVariant) {
    let u;
    try { u = new URL(rawUrl, 'http://127.0.0.1/'); } catch (_e) { return null; }
    if (extFromPathname(u.pathname)) return null;
    // 1) 代理把真实类型放在 query type=，如 type=ts / type=wexfnw.m3u8
    const type = u.searchParams.get('type');
    if (type) {
      const t = String(type).trim().toLowerCase();
      const dot = t.lastIndexOf('.');
      const cand = dot >= 0 ? t.slice(dot + 1) : t;
      if (EXTS.has(cand)) return cand;
      if (t.indexOf('m3u8') >= 0) return 'm3u8';
      if (t.indexOf('ts') >= 0) return 'ts';
    }
    // 2) 代理把原始远端路径放在 query path=
    const origPath = u.searchParams.get('path');
    if (origPath) {
      const m = /\.([A-Za-z0-9]{1,6})(?:[?#]|$)/.exec(origPath);
      if (m && EXTS.has(m[1].toLowerCase())) return m[1].toLowerCase();
    }
    // 3) 变体播放列表 / 普通分片
    return isVariant ? 'm3u8' : 'ts';
  }

  function rewriteOne(raw, isVariant, localHost) {
    const s = String(raw || '').trim();
    if (!s) return raw;
    if (/^https?:\/\//i.test(s)) {
      let u;
      try { u = new URL(s); } catch (_e) { return raw; }
      if (!LOCAL_HOST_RE.test(u.host) && u.host !== localHost) return raw;
    } else if (/^[a-z][a-z0-9+.-]*:/i.test(s)) {
      return raw;
    }
    const ext = inferExt(s, isVariant);
    if (ext === null) return raw;
    // 仅在 path 尾部补扩展名，完整保留协议、主机、query 与 fragment
    let cut = s.length;
    const q = s.indexOf('?');
    const h = s.indexOf('#');
    if (q >= 0) cut = Math.min(cut, q);
    if (h >= 0) cut = Math.min(cut, h);
    const head = s.slice(0, cut).replace(/\/+$/, '');
    return head + '.' + ext + s.slice(cut);
  }

  function rewritePlaylist(text, localHost) {
    const lines = text.split('\n');
    let variant = false;
    let changed = 0;
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const t = line.trim();
      if (!t) continue;
      if (t.charAt(0) === '#') {
        if (/^#EXT-X-STREAM-INF:/i.test(t)) variant = true;
        if (/^#EXT-X-MAP:/i.test(t)) {
          const next = line.replace(/URI="([^"]+)"/, (_m, uri) => 'URI="' + rewriteOne(uri, false, localHost) + '"');
          if (next !== line) { lines[i] = next; changed++; }
        } else if (/^#EXT-X-MEDIA:/i.test(t)) {
          const next = line.replace(/URI="([^"]+)"/, (_m, uri) => 'URI="' + rewriteOne(uri, true, localHost) + '"');
          if (next !== line) { lines[i] = next; changed++; }
        }
        continue;
      }
      const next = rewriteOne(line, variant, localHost);
      variant = false;
      if (next !== line) { lines[i] = next; changed++; }
    }
    if (changed > 0) console.log('[catvod_m3u8_fix] rewritten ' + changed + ' local proxy urls');
    return changed > 0 ? lines.join('\n') : text;
  }

  function captureArgs(res, statusCode, statusMessage, headers) {
    let h = headers;
    let msg = statusMessage;
    if (typeof statusMessage === 'string') msg = statusMessage;
    else { h = statusMessage; msg = undefined; }
    const merged = Object.assign({}, res.getHeaders ? res.getHeaders() : {}, h || {});
    const ct = String(merged['content-type'] || '');
    const ce = String(merged['content-encoding'] || '').toLowerCase();
    const req = res.req;
    const reqUrl = req && req.url ? String(req.url) : '';
    const accept = req && req.headers && req.headers.accept ? String(req.headers.accept) : '';
    const disp = String(merged['content-disposition'] || '').toLowerCase();
    const skip = statusCode < 200 || statusCode >= 300 ||
      (ce.length > 0 && ce !== 'identity') ||
      disp.indexOf('attachment') >= 0;
    if (!skip && (M3U8_CT_RE.test(ct) || M3U8_URL_RE.test(reqUrl) || M3U8_CT_RE.test(accept))) {
      return { capture: true, headers: merged, msg: msg };
    }
    return { capture: false, headers: merged, msg: msg };
  }

  http.ServerResponse.prototype.writeHead = function (statusCode, statusMessage, headers) {
    const info = captureArgs(this, statusCode, statusMessage, headers);
    if (!info.capture) return origWriteHead.apply(this, arguments);
    this._m3u8Capture = true;
    this._m3u8Chunks = [];
    // 正文长度可能因补扩展名变化，移除 Content-Length 让 Node 使用 chunked 编码
    if (typeof this.removeHeader === 'function') this.removeHeader('Content-Length');
    const clean = {};
    for (const k of Object.keys(info.headers)) {
      if (k.toLowerCase() !== 'content-length') clean[k] = info.headers[k];
    }
    if (info.msg !== undefined) return origWriteHead.call(this, statusCode, info.msg, clean);
    return origWriteHead.call(this, statusCode, clean);
  };

  http.ServerResponse.prototype.setHeader = function (name, value) {
    if (this._m3u8Capture && String(name).toLowerCase() === 'content-length') return this;
    return origSetHeader.apply(this, arguments);
  };

  http.ServerResponse.prototype.write = function (chunk, encoding, cb) {
    if (!this._m3u8Capture) return origWrite.apply(this, arguments);
    if (typeof encoding === 'function') { cb = encoding; encoding = undefined; }
    this._m3u8Chunks.push(toBuf(chunk, encoding));
    if (typeof cb === 'function') process.nextTick(cb);
    return true;
  };

  http.ServerResponse.prototype.end = function (chunk, encoding, cb) {
    if (!this._m3u8Capture) return origEnd.apply(this, arguments);
    if (typeof chunk === 'function') { cb = chunk; chunk = undefined; encoding = undefined; }
    else if (typeof encoding === 'function') { cb = encoding; encoding = undefined; }
    if (chunk !== undefined && chunk !== null) this._m3u8Chunks.push(toBuf(chunk, encoding));
    const body = Buffer.concat(this._m3u8Chunks).toString('utf8');
    this._m3u8Capture = false;
    this._m3u8Chunks = null;
    let out = body;
    if (body.indexOf('#EXTM3U') >= 0) {
      const req = this.req;
      const localHost = (req && req.headers && req.headers.host) ? String(req.headers.host) : '127.0.0.1:' + (process.env.PORT || '18988');
      out = rewritePlaylist(body, localHost);
    }
    const buf = Buffer.from(out, 'utf8');
    if (typeof cb === 'function') return origEnd.call(this, buf, cb);
    return origEnd.call(this, buf);
  };
})();

console.log('[catvod_fetch_polyfill] loaded');
