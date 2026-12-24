package hiker;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.UnsupportedEncodingException;
import java.net.URLDecoder;
import java.net.URLEncoder;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.PublicKey;
import java.security.spec.PKCS8EncodedKeySpec;
import java.security.spec.X509EncodedKeySpec;
import java.util.Base64;
import java.util.List;
import java.util.Map;

import javax.crypto.Cipher;
import javax.crypto.spec.SecretKeySpec;

/**
 * C8: Hiker 加密/编码/插件脚本支持。
 *
 * 对齐海阔 JSEngine 的语义：
 * - encodeStr/decodeStr：海阔 encodeUrl 对 UTF-8 与 "*" 原样返回，仅非 UTF-8（如 GBK）做 URL 编码
 * - base64：标准 Base64（NO_WRAP）
 * - AES：AES/ECB/PKCS5Padding，密钥不足 32 字符补 '0'，Base64 输出
 * - RSA：RSA/ECB/PKCS1Padding，支持 type 1/2、long 1/2、block true/false
 * - md5：字符串或 hiker://files 文件
 * - rc4：参考仓库缺失该类源码，按标准 RC4 + Base64 实现（key 与 charset 按 UTF-8）
 * - getCryptoJS：内嵌 CryptoJS（assets/aes.js）
 */
public final class HikerCrypto {
    public static final String AES_DEFAULT_KEY = "1234567890kkkk";

    private static final String RSA_DEFAULT_CONFIG = "RSA/ECB/PKCS1Padding";
    private static final int RSA_FIXED_ENCRYPT_BLOCK = 117;
    private static final int RSA_FIXED_DECRYPT_BLOCK = 128;

    private static volatile String cryptoJs;

    private HikerCrypto() {}

    // ---------- encode / decode ----------

    public static String encodeStr(String str, String code) {
        if (str == null) return "";
        if (code == null || code.isEmpty() || "UTF-8".equalsIgnoreCase(code) || "*".equals(code)) {
            return str;
        }
        try {
            return URLEncoder.encode(str, code);
        } catch (UnsupportedEncodingException e) {
            return str;
        }
    }

    public static String decodeStr(String str, String code) {
        if (str == null) return "";
        String c = (code == null || code.isEmpty()) ? "UTF-8" : code;
        String s = str.replaceAll("%(?![0-9a-fA-F]{2})", "%25").replaceAll("\\+", "%2B");
        try {
            return URLDecoder.decode(s, c);
        } catch (UnsupportedEncodingException e) {
            return s;
        }
    }

    // ---------- base64 ----------

    public static String base64Encode(String s) {
        if (s == null) return "";
        return Base64.getEncoder().encodeToString(s.getBytes(StandardCharsets.UTF_8));
    }

    public static String base64Decode(String s) {
        if (s == null) return "";
        try {
            byte[] data = Base64.getMimeDecoder().decode(s);
            return new String(data, StandardCharsets.UTF_8);
        } catch (Exception e) {
            return "";
        }
    }

    public static String base64EncodeBytes(Object input) {
        byte[] data = toBytes(input);
        return Base64.getEncoder().encodeToString(data);
    }

    public static String base64DecodeBytesJson(String s) {
        StringBuilder sb = new StringBuilder("[");
        try {
            byte[] data = Base64.getMimeDecoder().decode(s == null ? "" : s);
            for (int i = 0; i < data.length; i++) {
                if (i > 0) sb.append(',');
                sb.append(data[i]);
            }
        } catch (Exception ignored) {
        }
        sb.append(']');
        return sb.toString();
    }

    public static String base64DecodeString(String s) {
        return base64Decode(s);
    }

    private static byte[] toBytes(Object input) {
        if (input instanceof List) {
            List<?> list = (List<?>) input;
            byte[] out = new byte[list.size()];
            for (int i = 0; i < out.length; i++) {
                Object v = list.get(i);
                int n = v instanceof Number ? ((Number) v).intValue() : 0;
                out[i] = (byte) n;
            }
            return out;
        }
        if (input instanceof String) {
            return ((String) input).getBytes(StandardCharsets.UTF_8);
        }
        return new byte[0];
    }

    // ---------- md5 ----------

    public static String md5(String input) {
        if (input == null) return "";
        byte[] data;
        if (input.startsWith("hiker://files/") || input.startsWith("file://")) {
            File f = HikerStore.resolvePublic(input);
            if (f != null && f.isFile()) {
                try {
                    data = readAllBytes(f);
                } catch (Exception e) {
                    data = input.getBytes(StandardCharsets.UTF_8);
                }
            } else {
                data = input.getBytes(StandardCharsets.UTF_8);
            }
        } else {
            data = input.getBytes(StandardCharsets.UTF_8);
        }
        return md5Bytes(data);
    }

    public static String md5Bytes(byte[] data) {
        try {
            MessageDigest md = MessageDigest.getInstance("MD5");
            return hex(md.digest(data));
        } catch (Exception e) {
            return "";
        }
    }

    private static byte[] readAllBytes(File f) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        try (InputStream in = new java.io.FileInputStream(f)) {
            byte[] buf = new byte[8192];
            int n;
            while ((n = in.read(buf)) > 0) {
                out.write(buf, 0, n);
                if (out.size() > HikerStore.MAX_RESOURCE_BYTES) throw new IOException("文件过大");
            }
        }
        return out.toByteArray();
    }

    // ---------- AES ----------

    public static String aesEncode(String key, String data) {
        if (key == null || data == null) return "";
        try {
            Cipher cipher = Cipher.getInstance("AES/ECB/PKCS5Padding");
            cipher.init(Cipher.ENCRYPT_MODE, aesKey(key));
            byte[] enc = cipher.doFinal(data.getBytes(StandardCharsets.UTF_8));
            return Base64.getEncoder().encodeToString(enc);
        } catch (Exception e) {
            return "";
        }
    }

    public static String aesDecode(String key, String data) {
        if (key == null || data == null) return "";
        try {
            byte[] raw = Base64.getMimeDecoder().decode(data);
            Cipher cipher = Cipher.getInstance("AES/ECB/PKCS5Padding");
            cipher.init(Cipher.DECRYPT_MODE, aesKey(key));
            return new String(cipher.doFinal(raw), StandardCharsets.UTF_8);
        } catch (Exception e) {
            return "";
        }
    }

    private static SecretKeySpec aesKey(String key) {
        String k = key;
        if (k.length() < 32) {
            StringBuilder sb = new StringBuilder(k);
            for (int i = k.length(); i < 32; i++) sb.append('0');
            k = sb.toString();
        }
        return new SecretKeySpec(k.getBytes(StandardCharsets.UTF_8), "AES");
    }

    public static String getPrivateJS(String code) {
        return aesEncode(AES_DEFAULT_KEY, code);
    }

    public static String evalPrivateJS(String code) {
        return aesDecode(AES_DEFAULT_KEY, code);
    }

    // ---------- RC4 (best effort) ----------

    public static String rc4Encode(String data, String key, String charset) {
        if (data == null || key == null) return "";
        try {
            byte[] out = rc4(data.getBytes(charsetOf(charset)), key.getBytes(StandardCharsets.UTF_8));
            return Base64.getEncoder().encodeToString(out);
        } catch (Exception e) {
            return "";
        }
    }

    public static String rc4Decode(String data, String key, String charset) {
        if (data == null || key == null) return "";
        try {
            byte[] raw = Base64.getMimeDecoder().decode(data);
            byte[] out = rc4(raw, key.getBytes(StandardCharsets.UTF_8));
            return new String(out, charsetOf(charset));
        } catch (Exception e) {
            return "";
        }
    }

    private static byte[] rc4(byte[] data, byte[] key) {
        if (key.length == 0) return data;
        int[] s = new int[256];
        for (int i = 0; i < 256; i++) s[i] = i;
        int j = 0;
        for (int i = 0; i < 256; i++) {
            j = (j + s[i] + (key[i % key.length] & 0xFF)) & 0xFF;
            int tmp = s[i];
            s[i] = s[j];
            s[j] = tmp;
        }
        byte[] out = new byte[data.length];
        int i = 0;
        j = 0;
        for (int k = 0; k < data.length; k++) {
            i = (i + 1) & 0xFF;
            j = (j + s[i]) & 0xFF;
            int tmp = s[i];
            s[i] = s[j];
            s[j] = tmp;
            int t = (s[i] + s[j]) & 0xFF;
            out[k] = (byte) (data[k] ^ s[t]);
        }
        return out;
    }

    private static Charset charsetOf(String name) {
        if (name == null || name.isEmpty()) return StandardCharsets.UTF_8;
        try {
            return Charset.forName(name);
        } catch (Exception e) {
            return StandardCharsets.UTF_8;
        }
    }

    // ---------- RSA ----------

    public static String rsaEncrypt(String data, String key, Object options) {
        return rsa(data, key, options, true);
    }

    public static String rsaDecrypt(String data, String key, Object options) {
        return rsa(data, key, options, false);
    }

    @SuppressWarnings("unchecked")
    private static String rsa(String data, String key, Object options, boolean encrypt) {
        if (data == null || key == null) return "";
        String config = RSA_DEFAULT_CONFIG;
        int type = 1;
        int mode = 1;
        boolean autoBlock = true;
        if (options instanceof Map) {
            Map<String, Object> op = (Map<String, Object>) options;
            Object c = op.get("config");
            if (c != null && !String.valueOf(c).isEmpty()) config = String.valueOf(c);
            type = intOf(op.get("type"), 1);
            mode = intOf(op.get("long"), 1);
            Object b = op.get("block");
            if (b instanceof Boolean) autoBlock = (Boolean) b;
            else if (b != null) autoBlock = Boolean.parseBoolean(String.valueOf(b));
        }
        try {
            Cipher cipher = Cipher.getInstance(config);
            java.security.Key k;
            if (encrypt) {
                if (type == 2) {
                    k = privateKey(key);
                    cipher.init(Cipher.ENCRYPT_MODE, k);
                } else {
                    k = publicKey(key);
                    cipher.init(Cipher.ENCRYPT_MODE, k);
                }
            } else {
                if (type == 2) {
                    k = publicKey(key);
                    cipher.init(Cipher.DECRYPT_MODE, k);
                } else {
                    k = privateKey(key);
                    cipher.init(Cipher.DECRYPT_MODE, k);
                }
            }
            if (encrypt) {
                byte[] bytes = data.getBytes(StandardCharsets.UTF_8);
                byte[] enc;
                if (mode == 2) {
                    int block = autoBlock ? rsaKeyBytes(k) - 11 : RSA_FIXED_ENCRYPT_BLOCK;
                    if (block <= 0) block = RSA_FIXED_ENCRYPT_BLOCK;
                    enc = doChunk(cipher, bytes, block);
                } else {
                    enc = cipher.doFinal(bytes);
                }
                return Base64.getEncoder().encodeToString(enc);
            } else {
                byte[] raw = Base64.getMimeDecoder().decode(data);
                byte[] dec;
                if (mode == 2) {
                    int block = autoBlock ? rsaKeyBytes(k) : RSA_FIXED_DECRYPT_BLOCK;
                    if (block <= 0) block = RSA_FIXED_DECRYPT_BLOCK;
                    dec = doChunk(cipher, raw, block);
                } else {
                    dec = cipher.doFinal(raw);
                }
                return new String(dec, StandardCharsets.UTF_8);
            }
        } catch (Exception e) {
            return "";
        }
    }

    private static int intOf(Object o, int def) {
        if (o instanceof Number) return ((Number) o).intValue();
        if (o instanceof String) {
            try {
                return Integer.parseInt((String) o);
            } catch (Exception ignored) {
            }
        }
        return def;
    }

    private static int rsaKeyBytes(java.security.Key k) {
        if (k instanceof java.security.interfaces.RSAPublicKey) {
            return ((java.security.interfaces.RSAPublicKey) k).getModulus().bitLength() / 8;
        }
        if (k instanceof java.security.interfaces.RSAPrivateKey) {
            return ((java.security.interfaces.RSAPrivateKey) k).getModulus().bitLength() / 8;
        }
        return 0;
    }

    private static byte[] doChunk(Cipher cipher, byte[] input, int block) throws Exception {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        int off = 0;
        while (off < input.length) {
            int len = Math.min(block, input.length - off);
            byte[] part = cipher.doFinal(input, off, len);
            out.write(part, 0, part.length);
            off += len;
        }
        return out.toByteArray();
    }

    private static PublicKey publicKey(String base64) throws Exception {
        byte[] raw = Base64.getMimeDecoder().decode(base64);
        return KeyFactory.getInstance("RSA").generatePublic(new X509EncodedKeySpec(raw));
    }

    private static PrivateKey privateKey(String base64) throws Exception {
        byte[] raw = Base64.getMimeDecoder().decode(base64);
        return KeyFactory.getInstance("RSA").generatePrivate(new PKCS8EncodedKeySpec(raw));
    }

    // ---------- CryptoJS ----------

    public static String getCryptoJS() {
        String v = cryptoJs;
        if (v != null) return v;
        synchronized (HikerCrypto.class) {
            if (cryptoJs != null) return cryptoJs;
            InputStream in = HikerCrypto.class.getClassLoader().getResourceAsStream("hiker/aes.js");
            if (in == null) {
                cryptoJs = "";
                return cryptoJs;
            }
            try {
                ByteArrayOutputStream out = new ByteArrayOutputStream();
                byte[] buf = new byte[8192];
                int n;
                while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
                cryptoJs = new String(out.toByteArray(), StandardCharsets.UTF_8);
            } catch (IOException e) {
                cryptoJs = "";
            } finally {
                try {
                    in.close();
                } catch (IOException ignored) {
                }
            }
            return cryptoJs;
        }
    }

    // ---------- hex ----------

    public static byte[] hexToBytes(String hex) {
        if (hex == null) return new byte[0];
        String h = hex.trim();
        int n = h.length() / 2;
        byte[] out = new byte[n];
        for (int i = 0; i < n; i++) {
            int hi = Character.digit(h.charAt(i * 2), 16);
            int lo = Character.digit(h.charAt(i * 2 + 1), 16);
            if (hi < 0 || lo < 0) return java.util.Arrays.copyOf(out, i);
            out[i] = (byte) ((hi << 4) | lo);
        }
        return out;
    }

    private static String hex(byte[] data) {
        StringBuilder sb = new StringBuilder(data.length * 2);
        for (byte b : data) {
            sb.append(Character.forDigit((b >> 4) & 0xF, 16));
            sb.append(Character.forDigit(b & 0xF, 16));
        }
        return sb.toString();
    }
}
