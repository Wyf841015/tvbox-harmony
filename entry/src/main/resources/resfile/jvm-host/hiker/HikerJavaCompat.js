/**
 * D3 受控 Java API 兼容层（沙箱边界内受控扩展）。
 *
 * 真实海阔规则的子页面（Mino / dsx / 河豚 gz46）使用 java.* / javax.* / android.*
 * 互操作完成字节处理、Base64、加密、GZIP 与 HTTP 请求。本文件以纯 JS 外观 +
 * __hiker('javacompat', op, payload) 受控原语实现，所有运算由白名单 Java 类执行；
 * 不提供 java.lang.Runtime / ProcessBuilder / ClassLoader / 反射 / 任意文件访问，
 * 网络仅允许 http/https，且共享 HikerHttp 的 TLS 信任库与响应上限。
 */
(function () {
  function __hikerJavaCompat() {
  function jc(op, payload) {
    var r = __hiker('javacompat', op, payload || {});
    if (typeof r === 'string' && r.indexOf('error:') === 0) throw new Error(r.slice(6));
    return r;
  }
  function asBytes(v) {
    if (Array.isArray(v)) return v;
    if (typeof v === 'string') return jc('utf8Bytes', { s: v });
    if (typeof JString !== 'undefined' && v instanceof JString) return jc('utf8Bytes', { s: v._s });
    if (v && typeof v.length === 'number' && typeof v.get === 'function') {
      var out = [], i;
      for (i = 0; i < v.length; i++) out.push(Number(v.get(i)) & 0xff);
      return out;
    }
    if (v && typeof v.length === 'number' && typeof v !== 'function') {
      var a = [], k;
      for (k = 0; k < v.length; k++) a.push(Number(v[k]) & 0xff);
      return a;
    }
    return [];
  }
  function bytesHex(b) {
    var h = '0123456789abcdef', s = '', a = asBytes(b);
    for (var i = 0; i < a.length; i++) {
      var u = a[i] & 0xff;
      s += h.charAt(u >> 4) + h.charAt(u & 15);
    }
    return s;
  }
  function hexBytes(s) {
    var str = String(s || ''), out = [];
    if (str.length % 2) str = '0' + str;
    for (var i = 0; i < str.length; i += 2) out.push(parseInt(str.substr(i, 2), 16) & 0xff);
    return out;
  }
  var BYTE_TYPE = '__hiker_byte__';

  var JString = function (s, enc) {
    if (typeof s === 'string') {
      this._s = s;
    } else {
      this._s = jc('utf8String', { b: asBytes(s) });
    }
    this.length = this._s.length;
  };
  JString.prototype.toString = function () { return this._s; };
  JString.prototype.valueOf = function () { return this._s; };
  JString.prototype.toJSON = function () { return this._s; };
  JString.prototype.getBytes = function (enc) { return jc('utf8Bytes', { s: this._s }); };

  var JInteger = function (v) { this._v = Number(v) | 0; };
  JInteger.prototype.byteValue = function () { return (this._v << 24) >> 24; };
  JInteger.prototype.intValue = function () { return this._v; };
  JInteger.toString = function (v) { return String(Number(v) | 0); };
  JInteger.toHexString = function (v) { return (Number(v) >>> 0).toString(16); };

  var JStringBuilder = function () { this._s = ''; };
  JStringBuilder.prototype.append = function (v) { this._s += String(v == null ? 'null' : v); return this; };
  JStringBuilder.prototype.toString = function () { return this._s; };

  var JBigInteger = function (a, b) {
    if (typeof a === 'number' && b && typeof b.nextBytes === 'function') {
      this._hex = jc('bigint', { mode: 'random', bits: a });
    } else if (typeof a === 'number' && b && b.length !== undefined) {
      this._hex = jc('bigint', { mode: 'fromBytes', signum: a, b: asBytes(b) });
    } else if (typeof a === 'string' && typeof b === 'number') {
      this._hex = jc('bigint', { mode: 'fromHex', hex: a });
    } else {
      this._hex = '0';
    }
  };
  JBigInteger.prototype.toString = function (radix) {
    return radix === 16 ? this._hex : String(jc('bigint', { mode: 'toDec', a: this._hex }));
  };
  JBigInteger.prototype.toByteArray = function () {
    return jc('bigint', { mode: 'toBytes', a: this._hex });
  };
  JBigInteger.prototype.add = function (o) {
    return new JBigInteger(jc('bigint', { mode: 'add', a: this._hex, b: o._hex }), 16);
  };
  JBigInteger.prototype.subtract = function (o) {
    return new JBigInteger(jc('bigint', { mode: 'subtract', a: this._hex, b: o._hex }), 16);
  };
  JBigInteger.prototype.multiply = function (o) {
    return new JBigInteger(jc('bigint', { mode: 'multiply', a: this._hex, b: o._hex }), 16);
  };
  JBigInteger.prototype.mod = function (o) {
    return new JBigInteger(jc('bigint', { mode: 'mod', a: this._hex, b: o._hex }), 16);
  };
  JBigInteger.prototype.modPow = function (e, m) {
    return new JBigInteger(jc('bigint', { mode: 'modPow', a: this._hex, b: e._hex, m: m._hex }), 16);
  };

  var JSecureRandom = function () {};
  JSecureRandom.prototype.nextBytes = function (arr) {
    var r = jc('randomBytes', { n: arr.length });
    for (var i = 0; i < arr.length; i++) arr[i] = r[i];
  };

  var JByteArrayOutputStream = function () { this._b = []; };
  JByteArrayOutputStream.prototype.write = function (arr, off, len) {
    var a = asBytes(arr), o = off === undefined ? 0 : Number(off);
    var n = len === undefined ? a.length - o : Math.min(Number(len), a.length - o);
    for (var i = 0; i < n; i++) this._b.push(a[o + i]);
  };
  JByteArrayOutputStream.prototype.size = function () { return this._b.length; };
  JByteArrayOutputStream.prototype.toByteArray = function () { return this._b.slice(); };
  JByteArrayOutputStream.prototype.toString = function (enc) { return jc('utf8String', { b: this._b }); };
  JByteArrayOutputStream.prototype.close = function () {};
  JByteArrayOutputStream.prototype.flush = function () {};

  var JByteArrayInputStream = function (arr) {
    this._b = asBytes(arr);
    this._p = 0;
  };
  JByteArrayInputStream.prototype.read = function (buf, off, len) {
    if (this._p >= this._b.length) return -1;
    if (!buf) return this._b[this._p++] & 0xff;
    var o = off === undefined ? 0 : Number(off);
    var n = Math.min(len === undefined ? buf.length - o : Number(len), this._b.length - this._p);
    if (n <= 0) return 0;
    for (var i = 0; i < n; i++) buf[o + i] = this._b[this._p + i];
    this._p += n;
    return n;
  };
  JByteArrayInputStream.prototype.available = function () { return this._b.length - this._p; };
  JByteArrayInputStream.prototype.close = function () {};

  var JGzipInputStream = function (src) {
    var data = (src && src._b !== undefined) ? src._b : (typeof src === 'string' ? jc('utf8Bytes', { s: src }) : asBytes(src));
    this._d = jc('gzip', { b: data });
    this._p = 0;
  };
  JGzipInputStream.prototype.read = function (buf, off, len) {
    if (this._p >= this._d.length) return -1;
    if (!buf) return this._d[this._p++] & 0xff;
    var o = off === undefined ? 0 : Number(off);
    var n = Math.min(len === undefined ? buf.length - o : Number(len), this._d.length - this._p);
    if (n <= 0) return 0;
    for (var i = 0; i < n; i++) buf[o + i] = this._d[this._p + i];
    this._p += n;
    return n;
  };
  JGzipInputStream.prototype.close = function () {};

  var JBase64Encoder = function () {};
  JBase64Encoder.prototype.encodeToString = function (b) { return jc('base64Encode', { b: asBytes(b) }); };
  var JBase64Decoder = function () {};
  JBase64Decoder.prototype.decode = function (s) { return jc('base64Decode', { s: String(s) }); };
  var JBase64 = {
    NO_WRAP: 2, DEFAULT: 0, NO_PADDING: 1, CRLF: 4, URL_SAFE: 8,
    getEncoder: function () { return new JBase64Encoder(); },
    getDecoder: function () { return new JBase64Decoder(); },
    encodeToString: function (b, flags) { return jc('base64Encode', { b: asBytes(b) }); },
    decode: function (s, flags) { return jc('base64Decode', { s: String(s) }); },
    decodeToString: function (s, flags) { return jc('utf8String', { b: jc('base64Decode', { s: String(s) }) }); }
  };

  var JECGenParameterSpec = function (name) { this.name = String(name || ''); };
  var JECParameterSpec = function () {};
  var JECPoint = function (x, y) { this._xHex = x && x._hex; this._yHex = y && y._hex; };
  var JECPublicKeySpec = function (pt, spec) { this.point = pt; };

  var JSecretKeySpec = function (key, alg) {
    this._key = asBytes(key);
    this.__secret = this._key;
    this._alg = String(alg || '');
  };
  var JIvParameterSpec = function (iv) { this.iv = asBytes(iv); this.__iv = this.iv; };
  var JGCMParameterSpec = function (tagLen, iv) {
    this.tagLen = Number(tagLen);
    this.iv = asBytes(iv);
    this.__iv = this.iv;
    this.__tagLen = this.tagLen;
  };

  // java.nio.ByteBuffer（纯内存字节数组外观）
  var JByteBuffer = function (arr) {
    this._b = asBytes(arr);
    this._pos = 0;
    this._limit = this._b.length;
    this._order = 'BIG_ENDIAN';
  };
  JByteBuffer.allocate = function (n) {
    var b = [], k = Math.max(0, Math.min(1 << 20, Number(n) || 0));
    for (var i = 0; i < k; i++) b.push(0);
    return new JByteBuffer(b);
  };
  JByteBuffer.wrap = function (arr) { return new JByteBuffer(arr); };
  JByteBuffer.prototype.order = function (o) { this._order = String(o && o._order || o || 'BIG_ENDIAN'); return this; };
  JByteBuffer.prototype.capacity = function () { return this._b.length; };
  JByteBuffer.prototype.limit = function (v) {
    if (v === undefined) return this._limit;
    this._limit = Math.min(this._b.length, Math.max(0, Number(v) || 0));
    return this;
  };
  JByteBuffer.prototype.position = function (v) {
    if (v === undefined) return this._pos;
    this._pos = Math.min(this._limit, Math.max(0, Number(v) || 0));
    return this;
  };
  JByteBuffer.prototype.flip = function () { this._limit = this._pos; this._pos = 0; return this; };
  JByteBuffer.prototype.clear = function () { this._pos = 0; this._limit = this._b.length; return this; };
  JByteBuffer.prototype.put = function (a, off, len) {
    if (typeof a === 'number') { if (this._pos < this._limit) this._b[this._pos++] = a & 0xff; return this; }
    var src = asBytes(a), s = off || 0, n = len === undefined ? src.length - s : Number(len);
    for (var i = 0; i < n && this._pos < this._limit; i++) this._b[this._pos++] = src[s + i];
    return this;
  };
  JByteBuffer.prototype.get = function (a, off, len) {
    if (a === undefined) return this._pos < this._limit ? this._b[this._pos++] : -1;
    var s = off || 0, n = len === undefined ? a.length - s : Number(len);
    for (var i = 0; i < n && this._pos < this._limit; i++) a[s + i] = this._b[this._pos++];
    return this;
  };
  JByteBuffer.prototype.array = function () { return this._b.slice(); };
  JByteBuffer.prototype.remaining = function () { return Math.max(0, this._limit - this._pos); };

  // java.net.URL / HttpURLConnection：仅 http/https，统一走受控字节网络原语
  function JInputStream(data) {
    this._d = asBytes(data);
    this._p = 0;
  }
  JInputStream.prototype.read = function (buf, off, len) {
    if (this._p >= this._d.length) return -1;
    if (!buf) return this._d[this._p++] & 0xff;
    var o = off === undefined ? 0 : Number(off);
    var n = Math.min(len === undefined ? buf.length - o : Number(len), this._d.length - this._p);
    if (n <= 0) return 0;
    for (var i = 0; i < n; i++) buf[o + i] = this._d[this._p + i];
    this._p += n;
    return n;
  };
  JInputStream.prototype.close = function () {};

  function JOutputStream(conn) { this._c = conn; }
  JOutputStream.prototype.write = function (a, off, len) {
    var src = asBytes(a), s = off === undefined ? 0 : Number(off);
    var n = len === undefined ? src.length - s : Number(len);
    for (var i = 0; i < n; i++) this._c._body.push(src[s + i]);
  };
  JOutputStream.prototype.flush = function () {};
  JOutputStream.prototype.close = function () {};

  function httpReason(status) {
    var reasons = {
      200: 'OK', 201: 'Created', 204: 'No Content', 206: 'Partial Content',
      301: 'Moved Permanently', 302: 'Found', 303: 'See Other', 304: 'Not Modified',
      307: 'Temporary Redirect', 308: 'Permanent Redirect',
      400: 'Bad Request', 401: 'Unauthorized', 403: 'Forbidden', 404: 'Not Found',
      405: 'Method Not Allowed', 408: 'Request Timeout', 409: 'Conflict',
      410: 'Gone', 413: 'Payload Too Large', 415: 'Unsupported Media Type',
      429: 'Too Many Requests', 500: 'Internal Server Error',
      501: 'Not Implemented', 502: 'Bad Gateway', 503: 'Service Unavailable',
      504: 'Gateway Timeout'
    };
    return reasons[Number(status)] || ('HTTP ' + status);
  }

  function JHttpURLConnection(url) {
    this._url = String(url);
    this._method = 'GET';
    this._headers = {};
    this._connectTimeout = 10000;
    this._readTimeout = 10000;
    this._body = [];
    this._status = 0;
    this._resp = null;
  }
  JHttpURLConnection.prototype.setRequestMethod = function (m) { this._method = String(m || 'GET').toUpperCase(); };
  JHttpURLConnection.prototype.setConnectTimeout = function (t) { this._connectTimeout = Number(t) || 10000; };
  JHttpURLConnection.prototype.setReadTimeout = function (t) { this._readTimeout = Number(t) || 10000; };
  JHttpURLConnection.prototype.setInstanceFollowRedirects = function () {};
  JHttpURLConnection.prototype.getInstanceFollowRedirects = function () { return true; };
  JHttpURLConnection.prototype.setRequestProperty = function (k, v) { if (k) this._headers[String(k)] = String(v); };
  JHttpURLConnection.prototype.addRequestProperty = function (k, v) { this.setRequestProperty(k, v); };
  JHttpURLConnection.prototype.setDoOutput = function () {};
  JHttpURLConnection.prototype.setDoInput = function () {};
  JHttpURLConnection.prototype.setUseCaches = function () {};
  JHttpURLConnection.prototype.setDefaultUseCaches = function () {};
  JHttpURLConnection.prototype.setAllowUserInteraction = function () {};
  JHttpURLConnection.prototype.setFixedLengthStreamingMode = function () {};
  JHttpURLConnection.prototype.setChunkedStreamingMode = function () {};
  JHttpURLConnection.prototype.connect = function () { this.getResponseCode(); };
  JHttpURLConnection.prototype.usingProxy = function () { return false; };
  JHttpURLConnection.prototype.getOutputStream = function () { return new JOutputStream(this); };
  JHttpURLConnection.prototype.getResponseCode = function () {
    if (this._resp !== null) return this._status;
    var r = jc('httpBytes', {
      url: this._url,
      method: this._method,
      headers: this._headers,
      body: this._body,
      timeout: Math.min(60000, Math.max(this._connectTimeout, this._readTimeout))
    });
    this._resp = (r && typeof r === 'object' && r.bodyHex !== undefined) ? r : { status: 0, bodyHex: '', headers: {} };
    this._status = Number(this._resp.status) || 0;
    return this._status;
  };
  JHttpURLConnection.prototype.getInputStream = function () {
    this.getResponseCode();
    return new JInputStream(hexBytes(this._resp.bodyHex));
  };
  JHttpURLConnection.prototype.getErrorStream = function () { return this.getInputStream(); };
  JHttpURLConnection.prototype.getContentLength = function () {
    var v = this.getHeaderField('Content-Length');
    return v === null ? -1 : (Number(v) || -1);
  };
  JHttpURLConnection.prototype.getContentLengthLong = function () { return Number(this.getHeaderField('Content-Length')) || -1; };
  JHttpURLConnection.prototype.getContentType = function () { return this.getHeaderField('Content-Type'); };
  /** 兼容 Java List<String> 的最小列表（支持 [i] / get(i) / size()） */
  function JHeaderList(values) {
    for (var i = 0; i < values.length; i++) this[i] = values[i];
    this.length = values.length;
  }
  JHeaderList.prototype.get = function (i) { return this[Number(i)]; };
  JHeaderList.prototype.size = function () { return this.length; };

  JHttpURLConnection.prototype.getResponseMessage = function () { return httpReason(this._status); };
  JHttpURLConnection.prototype.getHeaderField = function (k) {
    this.getResponseCode();
    if (k == null) return httpReason(this._status) + ' (' + this._status + ')';
    var h = this._resp.headers || {}, lk = String(k).toLowerCase();
    for (var key in h) if (String(key).toLowerCase() === lk) return String(h[key]);
    return null;
  };
  JHttpURLConnection.prototype.getHeaderFields = function () {
    this.getResponseCode();
    // Java 契约：Map<String, List<String>>，null 键为状态行
    var raw = this._resp.headers || {}, out = {};
    out[null] = new JHeaderList([this.getHeaderField(null)]);
    for (var key in raw) {
      if (Object.prototype.hasOwnProperty.call(raw, key)) out[String(key).toLowerCase()] = new JHeaderList([String(raw[key])]);
    }
    out.get = function (k) {
      if (k == null) return out[null];
      var lk = String(k).toLowerCase();
      return Object.prototype.hasOwnProperty.call(out, lk) ? out[lk] : null;
    };
    return out;
  };
  JHttpURLConnection.prototype.disconnect = function () {};
  var JURL = function (url) { this._url = String(url == null ? '' : url); };
  JURL.prototype.openConnection = function () { return new JHttpURLConnection(this._url); };
  JURL.prototype.toString = function () { return this._url; };

  var J = {
    lang: {
      Byte: { TYPE: BYTE_TYPE },
      Integer: JInteger,
      String: JString,
      StringBuilder: JStringBuilder,
      System: {
        arraycopy: function (src, sp, dst, dp, len) {
          for (var i = 0; i < len; i++) dst[dp + i] = src[sp + i];
        }
      },
      Thread: { sleep: function (ms) { /* 沙箱单线程，禁止阻塞 */ } },
      reflect: {
        Array: {
          newInstance: function (type, n) {
            if (type !== BYTE_TYPE) throw new Error('unsupported array type');
            var a = new Array(Math.max(0, Math.min(1 << 20, Number(n) || 0)));
            for (var i = 0; i < a.length; i++) a[i] = 0;
            return a;
          }
        }
      },
      Math: { BigInteger: JBigInteger }
    },
    io: {
      ByteArrayInputStream: JByteArrayInputStream,
      ByteArrayOutputStream: JByteArrayOutputStream
    },
    util: {
      Base64: JBase64,
      Arrays: {
        copyOfRange: function (a, from, to) {
          var src = asBytes(a), f = Math.max(0, Number(from) || 0), t = Number(to);
          if (isNaN(t)) t = src.length;
          return Array.prototype.slice.call(src, f, Math.max(f, t));
        },
        copyOf: function (a, n) {
          var src = asBytes(a), len = Math.max(0, Math.min(1 << 20, Number(n) || 0));
          var out = new Array(len);
          for (var i = 0; i < len; i++) out[i] = i < src.length ? src[i] : 0;
          return out;
        },
        fill: function (a, v) {
          var dst = asBytes(a);
          for (var i = 0; i < dst.length; i++) dst[i] = v;
          return dst;
        }
      },
      UUID: {
        randomUUID: function () {
          var h = '';
          for (var i = 0; i < 32; i++) h += Math.floor(Math.random() * 16).toString(16);
          return h.slice(0, 8) + '-' + h.slice(8, 12) + '-4' + h.slice(13, 16)
            + '-a' + h.slice(17, 20) + '-' + h.slice(20, 32);
        }
      },
      zip: { GZIPInputStream: JGzipInputStream }
    },
    net: { URL: JURL, HttpURLConnection: JHttpURLConnection },
    nio: {
      ByteBuffer: JByteBuffer,
      ByteOrder: { BIG_ENDIAN: { _order: 'BIG_ENDIAN' }, LITTLE_ENDIAN: { _order: 'LITTLE_ENDIAN' } },
      charset: { StandardCharsets: { UTF_8: 'UTF-8' } }
    },
    math: { BigInteger: JBigInteger },
    security: {
      SecureRandom: JSecureRandom,
      MessageDigest: {
        getInstance: function (alg) {
          var a = String(alg || '');
          return { digest: function (b) { return jc('digest', { alg: a, b: asBytes(b) }); } };
        }
      },
      AlgorithmParameters: {
        getInstance: function (alg) {
          if (String(alg) !== 'EC') throw new Error('unsupported AlgorithmParameters');
          return {
            init: function (spec) {},
            getParameterSpec: function (cls) { return new JECParameterSpec(); }
          };
        }
      },
      KeyPairGenerator: {
        getInstance: function (alg) {
          if (String(alg) !== 'EC') throw new Error('unsupported KeyPairGenerator');
          return {
            initialize: function (spec) {},
            generateKeyPair: function () {
              var o = jc('ecGen', {});
              var priv = { _priv: o.priv };
              var pub = {
                getW: function () {
                  return {
                    getAffineX: function () { return new JBigInteger(1, o.pubX); },
                    getAffineY: function () { return new JBigInteger(1, o.pubY); }
                  };
                }
              };
              return { getPrivate: function () { return priv; }, getPublic: function () { return pub; } };
            }
          };
        }
      },
      KeyFactory: {
        getInstance: function (alg) {
          var a = String(alg || '');
          if (a !== 'EC' && a !== 'RSA') throw new Error('unsupported KeyFactory');
          return {
            getParameterSpec: function (clazz) { return new JECParameterSpec(); },
            generatePublic: function (spec) {
              if (a === 'RSA') {
                var der = asBytes(spec && spec.der !== undefined ? spec.der : (spec && spec.__der));
                return { _rsaPub: der, _pubDer: bytesHex(der), __pubDer: bytesHex(der), __alg: a };
              }
              return { _ecPub: spec.point };
            }
          };
        }
      },
      spec: {
        ECGenParameterSpec: JECGenParameterSpec,
        ECParameterSpec: JECParameterSpec,
        ECPoint: JECPoint,
        ECPublicKeySpec: JECPublicKeySpec,
        X509EncodedKeySpec: function (der) { this.der = asBytes(der); this.__der = this.der; }
      }
    }
  };
  var Q = {
    crypto: {
      DECRYPT_MODE: 2,
      ENCRYPT_MODE: 1,
      Mac: {
        getInstance: function (alg) {
          var a = String(alg || '');
          var key = null;
          return {
            init: function (ks) { key = ks && ks._key ? ks._key : []; },
            doFinal: function (msg) { return jc('hmac', { alg: a, key: key, msg: asBytes(msg) }); }
          };
        }
      },
      KeyAgreement: {
        getInstance: function (alg) {
          if (String(alg) !== 'ECDH') throw new Error('unsupported KeyAgreement');
          var priv = null, pub = null;
          return {
            init: function (k) { priv = k && k._priv; },
            doPhase: function (k) { pub = k && k._ecPub; return pub; },
            generateSecret: function () {
              if (!priv || !pub) throw new Error('ECDH 参数不完整');
              return jc('ecdh', { priv: priv, xHex: pub._xHex, yHex: pub._yHex });
            }
          };
        }
      },
      Cipher: {
        DECRYPT_MODE: 2,
        ENCRYPT_MODE: 1,
        getInstance: function (alg) {
          var a = String(alg || '');
          var mode = 0, key = null, spec = null;
          return {
            init: function (m, ks, sp) { mode = Number(m); key = ks; spec = sp; },
            doFinal: function (bytes) {
              var p = { alg: a, mode: mode, data: asBytes(bytes) };
              if (key && key.__pubDer !== undefined) p.pubDerHex = key.__pubDer;
              else if (key && key._pubDer !== undefined) p.pubDerHex = key._pubDer;
              else if (key && key._rsaPub !== undefined) p.pub = asBytes(key._rsaPub);
              else if (key && key._key !== undefined) p.key = asBytes(key._key);
              else if (key && key.__secret !== undefined) p.key = asBytes(key.__secret);
              else throw new Error('Cipher 密钥未设置');
              var iv = spec && (spec.__iv !== undefined ? spec.__iv : spec.iv);
              if (iv !== undefined && iv !== null) p.iv = asBytes(iv);
              var tagLen = spec && (spec.__tagLen !== undefined ? spec.__tagLen : spec.tagLen);
              if (tagLen !== undefined && tagLen !== null) p.tagLen = Number(tagLen);
              return jc('cipher', p);
            }
          };
        }
      },
      spec: {
        SecretKeySpec: JSecretKeySpec,
        GCMParameterSpec: JGCMParameterSpec,
        IvParameterSpec: JIvParameterSpec
      }
    }
  };
  var A = { util: { Base64: JBase64 } };
  return { java: J, javax: Q, android: A };
  }
  this.__hikerJavaCompat = __hikerJavaCompat;
  this.__hikerJC = __hikerJavaCompat();
})();
