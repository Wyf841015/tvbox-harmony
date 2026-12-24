/**
 * 受限 Java API 兼容层（D3 安全沙箱）。
 * 只暴露真实海阔子页面（Mino / dsx）所需的封闭字节与加密原语，
 * 所有运算经 __hiker('javacompat', op, payload) 由白名单 Java 类执行；
 * 不提供 java.lang.Runtime / Class / ClassLoader / System.exit / java.io.File /
 * java.net.URL / 任意反射或文件访问。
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
  var BYTE_TYPE = '__hiker_byte__';

  var JString = function (s, enc) {
    this._s = (typeof s === 'string') ? s : jc('utf8String', { b: asBytes(s) });
  };
  JString.prototype.toString = function () { return this._s; };
  JString.prototype.getBytes = function (enc) { return jc('utf8Bytes', { s: this._s }); };
  JString.prototype.valueOf = function () { return this._s; };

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
    return radix === 16 ? this._hex : String(parseInt(this._hex || '0', 16));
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

  var JECGenParameterSpec = function (name) { this.name = String(name || ''); };
  var JECParameterSpec = function () {};
  var JECPoint = function (x, y) { this._xHex = x && x._hex; this._yHex = y && y._hex; };
  var JECPublicKeySpec = function (pt, spec) { this.point = pt; };

  var JSecretKeySpec = function (key, alg) { this._key = asBytes(key); this._alg = String(alg || ''); };
  var JGCMParameterSpec = function (tagLen, iv) { this.tagLen = Number(tagLen); this.iv = asBytes(iv); };

  var J = {
    lang: {
      Byte: { TYPE: BYTE_TYPE },
      Integer: JInteger,
      String: JString,
      StringBuilder: JStringBuilder,      System: {
        arraycopy: function (src, sp, dst, dp, len) {
          for (var i = 0; i < len; i++) dst[dp + i] = src[sp + i];
        }
      },
      Thread: { sleep: function (ms) { /* 沙箱单线程，禁止阻塞 */ } },
      reflect: {
        Array: {
          newInstance: function (type, n) {
            if (type !== BYTE_TYPE) throw new Error('unsupported array type');
            var a = new Array(Number(n) || 0);
            for (var i = 0; i < a.length; i++) a[i] = 0;
            return a;
          }
        }
      },
      Math: { BigInteger: JBigInteger }
    },
    io: { ByteArrayOutputStream: JByteArrayOutputStream },
    util: { Base64: _base64 },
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
              if (a === 'RSA') return { _rsaPub: spec.der };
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
        X509EncodedKeySpec: function (der) { this.der = asBytes(der); }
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
          if (a !== 'AES/GCM/NoPadding' && a !== 'AES/CBC/PKCS5Padding' && a !== 'RSA/ECB/PKCS1Padding') {
            throw new Error('unsupported Cipher: ' + a);
          }
          var gcm = (a === 'AES/GCM/NoPadding');
          var rsa = (a === 'RSA/ECB/PKCS1Padding');
          var mode = 0, key = null, spec = null;
          return {
            init: function (m, ks, sp) { mode = Number(m); key = ks; spec = sp; },
            doFinal: function (bytes) {
              if (rsa) {
                if (!key || !key._rsaPub) throw new Error('RSA 公钥未设置');
                return jc('rsaEncrypt', { pub: key._rsaPub, data: asBytes(bytes) });
              }
              if (!key || !key._key) throw new Error('Cipher 密钥未设置');
              if (gcm) {
                if (mode !== 2 || !spec) throw new Error('unsupported Cipher mode');
                return jc('aesGcmDecrypt', { keyHex: bytesHex(key._key), iv: spec.iv, ct: asBytes(bytes) });
              }
              if (!spec || !spec.iv) throw new Error('AES-CBC 参数不完整');
              return jc('aesCbc', { mode: mode, key: key._key, iv: spec.iv, data: asBytes(bytes) });
            }
          };
        }
      },
      spec: {
        SecretKeySpec: JSecretKeySpec,
        GCMParameterSpec: JGCMParameterSpec,
        IvParameterSpec: function (iv) { this.iv = asBytes(iv); }
      }
    }
  };
  var A = { util: { Base64: _base64 } };
  return { java: J, javax: Q, android: A };
  }
  this.__hikerJavaCompat = __hikerJavaCompat;
  this.__hikerJC = __hikerJavaCompat();
})();
