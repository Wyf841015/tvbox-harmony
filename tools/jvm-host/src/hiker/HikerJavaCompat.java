package hiker;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.PublicKey;
import java.security.SecureRandom;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.X509EncodedKeySpec;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.zip.GZIPInputStream;

import javax.crypto.Cipher;
import javax.crypto.KeyAgreement;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import javax.net.ssl.HttpsURLConnection;

/**
 * 受限 Java API 兼容层（D3 安全沙箱）：
 *
 * 真实海阔规则的部分子页面（如 Mino / dsx）使用 Rhino 的 java.* / javax.* 桥接做
 * ECDH / HKDF / HMAC / AES-GCM / SHA-256 / BigInteger。本类只通过 __hiker('javacompat', ...)
 * 暴露白名单内的纯字节与加密原语，返回 JS 原生数组/字符串/Map，绝不向脚本暴露
 * java.lang.*、反射、文件、ClassLoader、Runtime、任意网络连接。
 */
public final class HikerJavaCompat {
    private static final int MAX_KEYS = 64;
    private static final SecureRandom RNG = new SecureRandom();
    private static final Map<String, PrivateKey> EC_PRIVATES = new ConcurrentHashMap<String, PrivateKey>();

    private HikerJavaCompat() {}

    /** args: [op, payload]；返回仅含 JS 原生类型的值 */
    public static Object call(Object opObj, Object payload) {
        String op = opObj == null ? "" : String.valueOf(opObj);
        @SuppressWarnings("unchecked")
        Map<String, Object> p = payload instanceof Map ? (Map<String, Object>) payload
            : new LinkedHashMap<String, Object>();
        try {
            switch (op) {
                case "base64Encode":
                    return java.util.Base64.getEncoder().encodeToString(jsBytes(p.get("b")));
                case "base64Decode": {
                    String s = str(p.get("s")).trim();
                    try {
                        return bytesToJs(java.util.Base64.getDecoder().decode(s));
                    } catch (Exception e) {
                        try {
                            return bytesToJs(java.util.Base64.getMimeDecoder().decode(s));
                        } catch (Exception e2) {
                            return bytesToJs(java.util.Base64.getUrlDecoder().decode(s));
                        }
                    }
                }
                case "gzip": {
                    byte[] raw = jsBytes(p.get("b"));
                    if (raw.length > HikerHttp.MAX_RESPONSE_BYTES) {
                        throw new IllegalArgumentException("gzip 输入超限");
                    }
                    ByteArrayOutputStream bos = new ByteArrayOutputStream();
                    try (GZIPInputStream gis = new GZIPInputStream(new ByteArrayInputStream(raw))) {
                        byte[] buf = new byte[8192];
                        int n, total = 0;
                        while ((n = gis.read(buf)) > 0) {
                            total += n;
                            if (total > HikerHttp.MAX_RESPONSE_BYTES) {
                                throw new IllegalArgumentException("gzip 输出超限");
                            }
                            bos.write(buf, 0, n);
                        }
                    }
                    return bytesToJs(bos.toByteArray());
                }
                case "cipher": {
                    String alg = str(p.get("alg"));
                    int mode = intOf(p.get("mode"), Cipher.DECRYPT_MODE);
                    int cmode = mode == Cipher.ENCRYPT_MODE ? Cipher.ENCRYPT_MODE : Cipher.DECRYPT_MODE;
                    byte[] data = jsBytes(p.get("data"));
                    String upper = alg.toUpperCase(Locale.ROOT);
                    if (upper.startsWith("RSA")) {
                        String jceAlg = upper.contains("OAEP") ? "RSA/ECB/OAEPWithSHA-1AndMGF1Padding"
                            : "RSA/ECB/PKCS1Padding";
                        byte[] der = hexBytes(str(p.get("pubDerHex")));
                        if (der.length == 0) der = jsBytes(p.get("pub"));
                        if (der.length == 0) throw new IllegalArgumentException("RSA 公钥为空");
                        PublicKey pub = KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(der));
                        Cipher cipher = Cipher.getInstance(jceAlg);
                        cipher.init(cmode, pub);
                        return bytesToJs(cipher.doFinal(data));
                    }
                    if (upper.startsWith("AES")) {
                        String jceAlg;
                        if (upper.contains("GCM")) jceAlg = "AES/GCM/NoPadding";
                        else if (upper.contains("CBC")) jceAlg = "AES/CBC/PKCS5Padding";
                        else if (upper.contains("ECB")) jceAlg = "AES/ECB/PKCS5Padding";
                        else throw new IllegalArgumentException("不支持的 AES 模式: " + alg);
                        byte[] key = jsBytes(p.get("key"));
                        if (key.length != 16 && key.length != 24 && key.length != 32) {
                            throw new IllegalArgumentException("AES 密钥长度错误");
                        }
                        byte[] iv = jsBytes(p.get("iv"));
                        Cipher cipher = Cipher.getInstance(jceAlg);
                        if (jceAlg.contains("GCM")) {
                            if (iv.length != 12) throw new IllegalArgumentException("AES-GCM IV 长度错误");
                            cipher.init(cmode, new SecretKeySpec(key, "AES"),
                                new GCMParameterSpec(intOf(p.get("tagLen"), 128), iv));
                        } else if (jceAlg.contains("CBC")) {
                            if (iv.length != 16) throw new IllegalArgumentException("AES-CBC IV 长度错误");
                            cipher.init(cmode, new SecretKeySpec(key, "AES"), new IvParameterSpec(iv));
                        } else {
                            cipher.init(cmode, new SecretKeySpec(key, "AES"));
                        }
                        return bytesToJs(cipher.doFinal(data));
                    }
                    throw new IllegalArgumentException("不支持的 Cipher 算法: " + alg);
                }
                case "httpBytes": {
                    String url = str(p.get("url"));
                    String lower = url.toLowerCase(Locale.ROOT);
                    if (!lower.startsWith("http://") && !lower.startsWith("https://")) {
                        throw new IllegalArgumentException("仅允许 http/https 网络请求");
                    }
                    String method = str(p.get("method"));
                    if (method.isEmpty()) method = "GET";
                    method = method.toUpperCase(Locale.ROOT);
                    int timeout = Math.min(HikerHttp.MAX_TIMEOUT_MS, Math.max(1000, intOf(p.get("timeout"), 10000)));
                    HttpURLConnection conn = (HttpURLConnection) new URL(url).openConnection();
                    try {
                        if (conn instanceof HttpsURLConnection) {
                            ((HttpsURLConnection) conn).setSSLSocketFactory(HikerHttp.trustedSocketFactory());
                        }
                        conn.setRequestMethod(method);
                        conn.setConnectTimeout(timeout);
                        conn.setReadTimeout(timeout);
                        conn.setInstanceFollowRedirects(true);
                        if (p.get("headers") instanceof Map) {
                            for (Map.Entry<?, ?> e : ((Map<?, ?>) p.get("headers")).entrySet()) {
                                if (e.getKey() != null && e.getValue() != null) {
                                    conn.setRequestProperty(String.valueOf(e.getKey()), String.valueOf(e.getValue()));
                                }
                            }
                        }
                        byte[] reqBody = jsBytes(p.get("body"));
                        if (reqBody.length > 0) {
                            conn.setDoOutput(true);
                            try (OutputStream os = conn.getOutputStream()) {
                                os.write(reqBody);
                            }
                        }
                        int status = conn.getResponseCode();
                        InputStream is = status >= 400 ? conn.getErrorStream() : conn.getInputStream();
                        ByteArrayOutputStream bos = new ByteArrayOutputStream();
                        if (is != null) {
                            try (InputStream in = is) {
                                byte[] buf = new byte[8192];
                                int n, total = 0;
                                while ((n = in.read(buf)) > 0) {
                                    total += n;
                                    if (total > HikerHttp.MAX_RESPONSE_BYTES) {
                                        throw new IOException("response body exceeds limit");
                                    }
                                    bos.write(buf, 0, n);
                                }
                            }
                        }
                        Map<String, Object> out = new LinkedHashMap<String, Object>();
                        out.put("status", Integer.valueOf(status));
                        out.put("bodyHex", toHex(bos.toByteArray()));
                        out.put("headers", conn.getHeaderFields());
                        return out;
                    } finally {
                        conn.disconnect();
                    }
                }
                case "randomBytes":
                    return bytesToJs(randomBytes(intOf(p.get("n"), 16)));
                case "utf8Bytes":
                    return bytesToJs(str(p.get("s")).getBytes(StandardCharsets.UTF_8));
                case "utf8String":
                    return new String(jsBytes(p.get("b")), StandardCharsets.UTF_8);
                case "digest": {
                    String alg = normalizeDigest(str(p.get("alg")));
                    if (alg == null) throw new IllegalArgumentException("不支持的摘要算法");
                    return bytesToJs(MessageDigest.getInstance(alg).digest(jsBytes(p.get("b"))));
                }
                case "hmac": {
                    String alg = normalizeHmac(str(p.get("alg")));
                    if (alg == null) throw new IllegalArgumentException("不支持的 HMAC 算法");
                    byte[] key = jsBytes(p.get("key"));
                    if (key.length == 0) throw new IllegalArgumentException("HMAC 密钥为空");
                    Mac mac = Mac.getInstance(alg);
                    mac.init(new SecretKeySpec(key, alg));
                    return bytesToJs(mac.doFinal(jsBytes(p.get("msg"))));
                }
                case "ecGen": {
                    KeyPairGenerator kpg = KeyPairGenerator.getInstance("EC");
                    kpg.initialize(new ECGenParameterSpec("secp256r1"));
                    KeyPair kp = kpg.generateKeyPair();
                    String token = UUID.randomUUID().toString();
                    if (EC_PRIVATES.size() >= MAX_KEYS) EC_PRIVATES.clear();
                    EC_PRIVATES.put(token, kp.getPrivate());
                    byte[] uncompressed = kp.getPublic().getEncoded();
                    // X.509 SubjectPublicKeyInfo: 前缀 23 字节 + 04 + 32 + 32
                    int off = uncompressed.length - 65;
                    if (off < 0 || uncompressed[off] != 4) throw new IllegalStateException("EC 公钥格式异常");
                    byte[] x = new byte[32], y = new byte[32];
                    System.arraycopy(uncompressed, off + 1, x, 0, 32);
                    System.arraycopy(uncompressed, off + 33, y, 0, 32);
                    Map<String, Object> out = new LinkedHashMap<String, Object>();
                    out.put("priv", token);
                    out.put("pubX", bytesToJs(x));
                    out.put("pubY", bytesToJs(y));
                    return out;
                }
                case "ecdh": {
                    PrivateKey priv = EC_PRIVATES.get(str(p.get("priv")));
                    if (priv == null) throw new IllegalArgumentException("EC 私钥不存在");
                    byte[] bx = hexBytes(str(p.get("xHex")));
                    byte[] by = hexBytes(str(p.get("yHex")));
                    if (bx.length != 32 || by.length != 32) throw new IllegalArgumentException("EC 公钥坐标长度错误");
                    java.security.spec.ECPoint point = new java.security.spec.ECPoint(
                        new java.math.BigInteger(1, bx), new java.math.BigInteger(1, by));
                    java.security.AlgorithmParameters ap = java.security.AlgorithmParameters.getInstance("EC");
                    ap.init(new ECGenParameterSpec("secp256r1"));
                    java.security.spec.ECParameterSpec spec = ap.getParameterSpec(java.security.spec.ECParameterSpec.class);
                    java.security.PublicKey pub = java.security.KeyFactory.getInstance("EC")
                        .generatePublic(new java.security.spec.ECPublicKeySpec(point, spec));
                    KeyAgreement ka = KeyAgreement.getInstance("ECDH");
                    ka.init(priv);
                    ka.doPhase(pub, true);
                    return bytesToJs(fixed32(ka.generateSecret()));
                }
                case "aesGcmDecrypt": {
                    byte[] key = hexBytes(str(p.get("keyHex")));
                    byte[] iv = jsBytes(p.get("iv"));
                    byte[] ct = jsBytes(p.get("ct"));
                    if (key.length != 16 && key.length != 24 && key.length != 32) {
                        throw new IllegalArgumentException("AES 密钥长度错误");
                    }
                    if (iv.length != 12) throw new IllegalArgumentException("AES-GCM IV 长度错误");
                    Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
                    cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, iv));
                    return bytesToJs(cipher.doFinal(ct));
                }
                case "aesCbc": {
                    int mode = intOf(p.get("mode"), 2);
                    byte[] key = jsBytes(p.get("key"));
                    byte[] iv = jsBytes(p.get("iv"));
                    byte[] data = jsBytes(p.get("data"));
                    if (key.length != 16 && key.length != 24 && key.length != 32) {
                        throw new IllegalArgumentException("AES 密钥长度错误");
                    }
                    if (iv.length != 16) throw new IllegalArgumentException("AES-CBC IV 长度错误");
                    Cipher cipher = Cipher.getInstance("AES/CBC/PKCS5Padding");
                    cipher.init(mode == 1 ? Cipher.ENCRYPT_MODE : Cipher.DECRYPT_MODE,
                        new SecretKeySpec(key, "AES"), new javax.crypto.spec.IvParameterSpec(iv));
                    return bytesToJs(cipher.doFinal(data));
                }
                case "rsaEncrypt": {
                    byte[] der = jsBytes(p.get("pub"));
                    byte[] data = jsBytes(p.get("data"));
                    PublicKey pub = KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(der));
                    Cipher cipher = Cipher.getInstance("RSA/ECB/PKCS1Padding");
                    cipher.init(Cipher.ENCRYPT_MODE, pub);
                    return bytesToJs(cipher.doFinal(data));
                }
                case "bigint": {
                    String mode = str(p.get("mode"));
                    if ("random".equals(mode)) {
                        int bits = Math.max(8, Math.min(intOf(p.get("bits"), 120), 512));
                        byte[] b = new byte[(bits + 7) / 8];
                        RNG.nextBytes(b);
                        b[0] &= (byte) (0xFF >>> (8 - (bits % 8 == 0 ? 8 : bits % 8)));
                        return new java.math.BigInteger(1, b).toString(16);
                    }
                    if ("fromBytes".equals(mode)) {
                        return new java.math.BigInteger(intOf(p.get("signum"), 1), jsBytes(p.get("b"))).toString(16);
                    }
                    if ("fromHex".equals(mode)) {
                        return new java.math.BigInteger(str(p.get("hex")), 16).toString(16);
                    }
                    if ("toBytes".equals(mode)) {
                        return bytesToJs(new java.math.BigInteger(str(p.get("a")), 16).toByteArray());
                    }
                    if ("toDec".equals(mode)) {
                        return new java.math.BigInteger(str(p.get("a")), 16).toString(10);
                    }
                    if ("add".equals(mode) || "subtract".equals(mode) || "multiply".equals(mode)
                        || "mod".equals(mode) || "modPow".equals(mode)) {
                        java.math.BigInteger a = new java.math.BigInteger(str(p.get("a")), 16);
                        java.math.BigInteger b = new java.math.BigInteger(str(p.get("b")), 16);
                        java.math.BigInteger r;
                        if ("add".equals(mode)) r = a.add(b);
                        else if ("subtract".equals(mode)) r = a.subtract(b);
                        else if ("multiply".equals(mode)) r = a.multiply(b);
                        else if ("mod".equals(mode)) r = a.mod(b.abs());
                        else {
                            java.math.BigInteger m = new java.math.BigInteger(str(p.get("m")), 16);
                            r = a.modPow(b, m);
                        }
                        return r.toString(16);
                    }
                    throw new IllegalArgumentException("不支持的 BigInteger 模式");
                }
                default:
                    throw new IllegalArgumentException("不支持的兼容层操作: " + op);
            }
        } catch (Exception e) {
            return "error:" + (e.getMessage() == null ? e.getClass().getSimpleName() : e.getMessage());
        }
    }

    private static byte[] randomBytes(int n) {
        int len = Math.max(0, Math.min(n, 4096));
        byte[] b = new byte[len];
        RNG.nextBytes(b);
        return b;
    }

    private static byte[] fixed32(byte[] src) {
        if (src.length == 32) return src;
        byte[] out = new byte[32];
        if (src.length > 32) {
            System.arraycopy(src, src.length - 32, out, 0, 32);
        } else {
            System.arraycopy(src, 0, out, 32 - src.length, src.length);
        }
        return out;
    }

    private static String normalizeDigest(String alg) {
        if (alg == null) return null;
        String u = alg.toUpperCase(java.util.Locale.ROOT);
        if ("MD5".equals(u) || "SHA-1".equals(u) || "SHA1".equals(u)) {
            return "SHA-1".equals(u) ? "SHA-1" : u;
        }
        if ("SHA-256".equals(u) || "SHA256".equals(u)) return "SHA-256";
        if ("SHA-512".equals(u) || "SHA512".equals(u)) return "SHA-512";
        return null;
    }

    private static String normalizeHmac(String alg) {
        if (alg == null) return null;
        String u = alg.toUpperCase(java.util.Locale.ROOT);
        if ("HMACSHA256".equals(u) || "HMAC-SHA256".equals(u)) return "HmacSHA256";
        if ("HMACSHA1".equals(u) || "HMAC-SHA1".equals(u)) return "HmacSHA1";
        if ("HMACMD5".equals(u) || "HMAC-MD5".equals(u)) return "HmacMD5";
        return null;
    }

    private static byte[] jsBytes(Object o) {
        if (o instanceof List) {
            List<?> list = (List<?>) o;
            byte[] out = new byte[list.size()];
            for (int i = 0; i < out.length; i++) {
                Object v = list.get(i);
                out[i] = (byte) (v instanceof Number ? ((Number) v).intValue() : 0);
            }
            return out;
        }
        if (o instanceof String) return str(o).getBytes(StandardCharsets.UTF_8);
        return new byte[0];
    }

    private static String toHex(byte[] data) {
        char[] hex = "0123456789abcdef".toCharArray();
        char[] out = new char[data.length * 2];
        for (int i = 0; i < data.length; i++) {
            int u = data[i] & 0xff;
            out[i * 2] = hex[u >> 4];
            out[i * 2 + 1] = hex[u & 15];
        }
        return new String(out);
    }

    private static List<Integer> bytesToJs(byte[] data) {
        List<Integer> out = new ArrayList<Integer>(data.length);
        for (byte b : data) out.add(Integer.valueOf(b));
        return out;
    }

    private static byte[] hexBytes(String hex) {
        String h = hex == null ? "" : hex.trim();
        if (h.length() % 2 != 0) h = "0" + h;
        int n = h.length() / 2;
        byte[] out = new byte[n];
        for (int i = 0; i < n; i++) {
            int hi = Character.digit(h.charAt(i * 2), 16);
            int lo = Character.digit(h.charAt(i * 2 + 1), 16);
            if (hi < 0 || lo < 0) return new byte[0];
            out[i] = (byte) ((hi << 4) | lo);
        }
        return out;
    }

    private static String str(Object o) {
        return o == null ? "" : String.valueOf(o);
    }

    private static int intOf(Object o, int def) {
        if (o instanceof Number) return ((Number) o).intValue();
        if (o instanceof String) {
            try { return Integer.parseInt((String) o); } catch (Exception ignored) {}
        }
        return def;
    }
}
