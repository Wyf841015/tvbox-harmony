package hiker;

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.charset.Charset;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.zip.GZIPInputStream;
import java.util.zip.InflaterInputStream;

/**
 * C4: Hiker 网络 API 的纯 JVM 实现（JDK HttpURLConnection）。
 *
 * 支持：
 * - fetch / request / post / postRequest / fetchCookie / getCookie / batchFetch
 * - options: headers(header)、method、body、timeout、redirect、withHeaders、withStatusCode、
 *   onlyHeaders、toHex、charset
 * - URL 增强：`url;POST;GBK;{Key@Value&&...}`、`？？/＆＆/；；` 冲突字符解码
 * - 响应大小上限 20MB、默认超时 10s、gzip/deflate 解压、Cookie Jar 复用
 *
 * 安全：不暴露 Java 对象给 JS；异常统一转为空串或带 error 字段的 JSON。
 */
public final class HikerHttp {
    public static final int MAX_RESPONSE_BYTES = 20 * 1024 * 1024;
    public static final int DEFAULT_TIMEOUT_MS = 10000;
    public static final int MAX_TIMEOUT_MS = 60000;

    private static final Gson GSON = new GsonBuilder().disableHtmlEscaping().create();

    /** 虚拟文件/资源读取钩子（C7 注入 hiker://files 等实现） */
    public interface ResourceReader {
        String read(String url, boolean toHex) throws Exception;
    }

    private static volatile ResourceReader resourceReader;

    private HikerHttp() {}

    public static void setResourceReader(ResourceReader reader) {
        resourceReader = reader;
    }

    public static String fetch(String url, Map<String, Object> options) {
        return fetch0(url, options, false);
    }

    public static String request(String url, Map<String, Object> options) {
        return fetch0(url, options, true);
    }

    public static String post(String url, Map<String, Object> options, boolean requestMode) {
        Map<String, Object> op = options == null
            ? new LinkedHashMap<String, Object>() : new LinkedHashMap<String, Object>(options);
        op.put("method", "POST");
        return fetch0(url, op, requestMode);
    }

    public static String fetchCookie(String url, Map<String, Object> options) {
        Map<String, Object> op = options == null
            ? new LinkedHashMap<String, Object>() : new LinkedHashMap<String, Object>(options);
        op.put("withHeaders", Boolean.TRUE);
        String res = fetch0(url, op, false);
        if (res == null || res.isEmpty()) return "";
        try {
            Map<?, ?> obj = GSON.fromJson(res, Map.class);
            if (obj == null || !obj.containsKey("headers")) return "";
            Object h = obj.get("headers");
            if (!(h instanceof Map)) return "";
            Map<?, ?> headers = (Map<?, ?>) h;
            Object cookies = null;
            for (Map.Entry<?, ?> e : headers.entrySet()) {
                if (e.getKey() != null && "set-cookie".equalsIgnoreCase(String.valueOf(e.getKey()))) {
                    cookies = e.getValue();
                    break;
                }
            }
            if (cookies == null) return "";
            return GSON.toJson(cookies);
        } catch (Exception e) {
            return "";
        }
    }

    public static String getCookie(String url) {
        String c = HikerCookieJar.get().getCookieHeader(url);
        return c == null ? "" : c;
    }

    /** params: [{url, options}, ...]；返回与输入等长的 JSON 数组字符串（失败项为空串） */
    public static String batchFetch(List<Object> params, int threadNum) {
        if (params == null || params.isEmpty()) return "[]";
        int threads = threadNum > 0 ? Math.min(Math.min(threadNum, 16), params.size()) : Math.min(16, params.size());
        ExecutorService pool = Executors.newFixedThreadPool(Math.max(1, threads));
        try {
            List<Future<String>> futures = new ArrayList<Future<String>>();
            for (Object item : params) {
                final Object it = item;
                futures.add(pool.submit(new Callable<String>() {
                    @Override
                    public String call() {
                        try {
                            if (!(it instanceof Map)) return "";
                            Map<?, ?> m = (Map<?, ?>) it;
                            Object u = m.get("url");
                            if (u == null || String.valueOf(u).isEmpty()) return "";
                            Map<String, Object> op = null;
                            Object o = m.get("options");
                            if (o instanceof Map) {
                                op = new LinkedHashMap<String, Object>();
                                for (Map.Entry<?, ?> e : ((Map<?, ?>) o).entrySet()) {
                                    op.put(String.valueOf(e.getKey()), e.getValue());
                                }
                            }
                            return fetch0(String.valueOf(u), op, false);
                        } catch (Exception e) {
                            return "";
                        }
                    }
                }));
            }
            List<String> out = new ArrayList<String>();
            for (Future<String> f : futures) {
                try {
                    String v = f.get();
                    out.add(v == null ? "" : v);
                } catch (Exception e) {
                    out.add("");
                }
            }
            return GSON.toJson(out);
        } finally {
            pool.shutdownNow();
        }
    }

    // ---------- core ----------

    private static String fetch0(String rawUrl, Map<String, Object> options, boolean defaultMobileUa) {
        Map<String, Object> op = options == null ? Collections.<String, Object>emptyMap() : options;
        boolean withHeaders = boolOpt(op, "withHeaders", false);
        boolean onlyHeaders = boolOpt(op, "onlyHeaders", false);
        if (onlyHeaders) withHeaders = true;
        boolean withStatusCode = boolOpt(op, "withStatusCode", false);
        boolean redirect = boolOpt(op, "redirect", true);
        boolean toHex = boolOpt(op, "toHex", false);
        int timeout = intOpt(op, "timeout", DEFAULT_TIMEOUT_MS);
        if (timeout <= 0) timeout = DEFAULT_TIMEOUT_MS;
        if (timeout > MAX_TIMEOUT_MS) timeout = MAX_TIMEOUT_MS;

        if (rawUrl == null || rawUrl.trim().isEmpty()) return "";
        String raw = rawUrl.trim();

        // 虚拟文件/本地资源
        if (raw.startsWith("hiker://") || raw.startsWith("file://")) {
            ResourceReader rr = resourceReader;
            if (rr == null) {
                return withHeaders || withStatusCode
                    ? wrapper(null, null, raw, 0, "no resource reader") : "";
            }
            try {
                String r = rr.read(raw, toHex);
                return r == null ? "" : r;
            } catch (Exception e) {
                return withHeaders || withStatusCode
                    ? wrapper(null, null, raw, 0, e.getMessage()) : "";
            }
        }

        UrlSpec spec = parseUrl(raw);
        Map<String, String> headers = new LinkedHashMap<String, String>();
        headers.putAll(spec.headers);
        Map<String, String> optHeaders = headersOpt(op);
        if (optHeaders != null) headers.putAll(optHeaders);

        String method = optStr(op, "method");
        if (method == null || method.isEmpty()) method = spec.method;
        if (method == null || method.isEmpty()) method = "GET";
        method = method.toUpperCase(Locale.ROOT);

        String charset = optStr(op, "charset");
        if (charset == null || charset.isEmpty()) charset = optStr(op, "encoding");
        if (charset == null || charset.isEmpty()) charset = spec.charset;
        if (charset == null || charset.isEmpty()) charset = charsetOfHeader(headers, "content-type");
        if (charset == null || charset.isEmpty()) charset = charsetOfHeader(headers, "Content-Type");

        String bodyText = null;
        Object bodyObj = op.containsKey("body") ? op.get("body") : op.get("data");
        boolean jsonBody = false;
        if (bodyObj != null) {
            if (bodyObj instanceof String) {
                bodyText = (String) bodyObj;
                String t = bodyText.trim();
                if ((t.startsWith("{") && t.endsWith("}")) || (t.startsWith("[") && t.endsWith("]"))) {
                    jsonBody = true;
                } else if (t.contains("=") && !"GET".equals(method) && !"HEAD".equals(method)) {
                    bodyText = encodeForm(bodyText, charset == null ? "UTF-8" : charset);
                }
            } else if (bodyObj instanceof Map) {
                if ("GET".equals(method) || "HEAD".equals(method)) {
                    method = "POST";
                }
                bodyText = encodeFormMap((Map<?, ?>) bodyObj, charset == null ? "UTF-8" : charset);
            } else {
                if ("GET".equals(method) || "HEAD".equals(method)) {
                    method = "POST";
                }
                bodyText = GSON.toJson(bodyObj);
                jsonBody = true;
            }
        }
        if ("POST".equals(method) && bodyText == null) bodyText = "";

        if (defaultMobileUa && !hasHeader(headers, "user-agent")) {
            headers.put("User-Agent", HikerRuntime.MOBILE_UA);
        }
        String cookie = HikerCookieJar.get().getCookieHeader(spec.url);
        if (cookie != null && !hasHeader(headers, "cookie")) {
            headers.put("Cookie", cookie);
        }
        if (jsonBody && !hasHeader(headers, "content-type")) {
            headers.put("Content-Type", "application/json; charset=" + (charset == null ? "UTF-8" : charset));
        } else if (bodyText != null && !jsonBody && !hasHeader(headers, "content-type")) {
            headers.put("Content-Type", "application/x-www-form-urlencoded");
        }

        HttpURLConnection conn = null;
        String error = null;
        int status = 0;
        String finalUrl = spec.url;
        Map<String, List<String>> respHeaders = null;
        String result = null;
        try {
            URL u = new URL(spec.url);
            conn = (HttpURLConnection) u.openConnection();
            conn.setInstanceFollowRedirects(redirect);
            conn.setConnectTimeout(timeout);
            conn.setReadTimeout(timeout);
            try {
                conn.setRequestMethod(method);
            } catch (Exception e) {
                conn.setRequestMethod("GET");
            }
            for (Map.Entry<String, String> e : headers.entrySet()) {
                if (e.getKey() == null || e.getValue() == null) continue;
                conn.setRequestProperty(e.getKey(), e.getValue());
            }
            if (bodyText != null && !"GET".equals(method) && !"HEAD".equals(method)) {
                conn.setDoOutput(true);
                byte[] bytes = bodyText.getBytes(Charset.forName(charset == null ? "UTF-8" : charset));
                OutputStream os = conn.getOutputStream();
                try {
                    os.write(bytes);
                    os.flush();
                } finally {
                    os.close();
                }
            }
            status = conn.getResponseCode();
            finalUrl = conn.getURL() == null ? spec.url : conn.getURL().toString();
            respHeaders = normalizeHeaders(conn.getHeaderFields());
            HikerCookieJar.get().storeFromResponse(finalUrl, respHeaders.get("set-cookie"));

            if (!onlyHeaders && !"HEAD".equals(method)) {
                InputStream in = status >= 400 ? conn.getErrorStream() : conn.getInputStream();
                if (in == null) in = conn.getErrorStream();
                byte[] rawBytes = readAll(in, MAX_RESPONSE_BYTES);
                rawBytes = decompressIfNeeded(rawBytes, respHeaders);
                if (toHex) {
                    result = toHex(rawBytes);
                } else {
                    String cs = charset;
                    if (cs == null || cs.isEmpty()) {
                        cs = charsetOfRespHeader(respHeaders, "content-type");
                    }
                    if (cs == null || cs.isEmpty()) cs = "UTF-8";
                    result = new String(rawBytes, Charset.forName(cs));
                }
            } else {
                result = "";
            }
        } catch (Exception e) {
            error = e.getClass().getSimpleName() + ": " + e.getMessage();
            result = null;
        } finally {
            if (conn != null) {
                try { conn.disconnect(); } catch (Exception ignored) {}
            }
        }

        if (withHeaders || withStatusCode) {
            return wrapper(result, respHeaders, finalUrl, status, error);
        }
        return result == null ? "" : result;
    }

    private static String wrapper(String body, Map<String, List<String>> headers, String url, int status, String error) {
        Map<String, Object> obj = new LinkedHashMap<String, Object>();
        obj.put("body", body);
        obj.put("headers", headers);
        obj.put("url", url);
        obj.put("statusCode", Integer.valueOf(status));
        obj.put("error", error);
        return GSON.toJson(obj);
    }

    // ---------- URL / headers / options ----------

    public static final class UrlSpec {
        public String url = "";
        public String method = "";
        public String charset = "";
        public Map<String, String> headers = new LinkedHashMap<String, String>();
    }

    /** 解析 `url;method;charset;{Key@Value&&...}` 增强格式 */
    public static UrlSpec parseUrl(String raw) {
        UrlSpec spec = new UrlSpec();
        if (raw == null) return spec;
        String[] parts = raw.split(";", -1);
        spec.url = decodeConflict(parts[0]).trim();
        for (int i = 1; i < parts.length; i++) {
            String seg = parts[i];
            if (seg.isEmpty()) continue;
            String t = seg.trim();
            if (t.startsWith("{") && t.endsWith("}")) {
                parseHeaderBlock(t, spec.headers);
            } else if ("*".equals(t)) {
                if (spec.method.isEmpty()) spec.method = "GET";
            } else if ("get".equalsIgnoreCase(t) || "post".equalsIgnoreCase(t)
                || "put".equalsIgnoreCase(t) || "head".equalsIgnoreCase(t)
                || "delete".equalsIgnoreCase(t)) {
                spec.method = t.toUpperCase(Locale.ROOT);
            } else {
                spec.charset = t;
            }
        }
        return spec;
    }

    /** 解析 `{Key@Value&&Key2@Value2}`（与海阔 HttpParser.getHeaders 对齐） */
    public static void parseHeaderBlock(String block, Map<String, String> out) {
        if (block == null) return;
        String h = block.trim();
        if (h.startsWith("{")) h = h.substring(1);
        if (h.endsWith("}")) h = h.substring(0, h.length() - 1);
        h = decodeConflict(h);
        for (String pair : h.split("&&")) {
            if (pair.isEmpty()) continue;
            int at = pair.indexOf('@');
            if (at <= 0) continue;
            String k = pair.substring(0, at).trim();
            String v = pair.substring(at + 1);
            if ("getTimeStamp()".equals(v)) v = String.valueOf(System.currentTimeMillis());
            out.put(k, v);
        }
    }

    @SuppressWarnings("unchecked")
    private static Map<String, String> headersOpt(Map<String, Object> op) {
        Object h = op.get("headers");
        if (h == null) h = op.get("header");
        if (!(h instanceof Map)) return null;
        Map<String, String> out = new LinkedHashMap<String, String>();
        for (Map.Entry<?, ?> e : ((Map<?, ?>) h).entrySet()) {
            if (e.getKey() == null || e.getValue() == null) continue;
            out.put(String.valueOf(e.getKey()), decodeConflict(String.valueOf(e.getValue())));
        }
        return out;
    }

    private static boolean hasHeader(Map<String, String> headers, String name) {
        for (String k : headers.keySet()) {
            if (name.equalsIgnoreCase(k)) return true;
        }
        return false;
    }

    private static String charsetOfHeader(Map<String, String> headers, String name) {
        for (Map.Entry<String, String> e : headers.entrySet()) {
            if (name.equalsIgnoreCase(e.getKey())) {
                return parseCharset(e.getValue());
            }
        }
        return null;
    }

    private static String charsetOfRespHeader(Map<String, List<String>> headers, String name) {
        if (headers == null) return null;
        List<String> vals = headers.get(name.toLowerCase(Locale.ROOT));
        if (vals == null || vals.isEmpty()) return null;
        return parseCharset(vals.get(0));
    }

    private static String parseCharset(String contentType) {
        if (contentType == null) return null;
        String lower = contentType.toLowerCase(Locale.ROOT);
        int i = lower.indexOf("charset=");
        if (i < 0) return null;
        String v = contentType.substring(i + "charset=".length()).trim();
        int semi = v.indexOf(';');
        if (semi >= 0) v = v.substring(0, semi);
        v = v.trim().replace("\"", "");
        return v.isEmpty() ? null : v;
    }

    private static boolean boolOpt(Map<String, Object> op, String key, boolean def) {
        Object v = op.get(key);
        if (v == null) return def;
        if (v instanceof Boolean) return ((Boolean) v).booleanValue();
        if (v instanceof Number) return ((Number) v).intValue() != 0;
        return Boolean.parseBoolean(String.valueOf(v));
    }

    private static int intOpt(Map<String, Object> op, String key, int def) {
        Object v = op.get(key);
        if (v == null) return def;
        if (v instanceof Number) return ((Number) v).intValue();
        try {
            return Integer.parseInt(String.valueOf(v).trim());
        } catch (Exception e) {
            return def;
        }
    }

    private static String optStr(Map<String, Object> op, String key) {
        Object v = op.get(key);
        return v == null ? null : String.valueOf(v);
    }

    private static String encodeForm(String body, String charset) {
        StringBuilder sb = new StringBuilder();
        for (String pair : body.split("&")) {
            if (pair.isEmpty()) continue;
            int eq = pair.indexOf('=');
            String k = eq < 0 ? pair : pair.substring(0, eq);
            String v = eq < 0 ? "" : pair.substring(eq + 1);
            if (sb.length() > 0) sb.append('&');
            sb.append(encode(k, charset)).append('=').append(encode(decodeConflict(v), charset));
        }
        return sb.toString();
    }

    private static String encodeFormMap(Map<?, ?> map, String charset) {
        StringBuilder sb = new StringBuilder();
        for (Map.Entry<?, ?> e : map.entrySet()) {
            if (e.getKey() == null) continue;
            if (sb.length() > 0) sb.append('&');
            sb.append(encode(String.valueOf(e.getKey()), charset)).append('=')
                .append(encode(e.getValue() == null ? "" : String.valueOf(e.getValue()), charset));
        }
        return sb.toString();
    }

    private static String encode(String s, String charset) {
        try {
            return URLEncoder.encode(s, charset);
        } catch (Exception e) {
            try {
                return URLEncoder.encode(s, "UTF-8");
            } catch (Exception ex) {
                return s;
            }
        }
    }

    public static String decodeConflict(String s) {
        if (s == null) return null;
        return s.replace("？？", "?").replace("＆＆", "&").replace("；；", ";");
    }

    // ---------- response ----------

    private static Map<String, List<String>> normalizeHeaders(Map<String, List<String>> raw) {
        Map<String, List<String>> out = new LinkedHashMap<String, List<String>>();
        if (raw == null) return out;
        for (Map.Entry<String, List<String>> e : raw.entrySet()) {
            if (e.getKey() == null) continue;
            String k = e.getKey().toLowerCase(Locale.ROOT);
            List<String> vals = e.getValue() == null ? new ArrayList<String>() : new ArrayList<String>(e.getValue());
            List<String> prev = out.get(k);
            if (prev == null) {
                out.put(k, vals);
            } else {
                prev.addAll(vals);
            }
        }
        return out;
    }

    private static byte[] readAll(InputStream in, int max) throws IOException {
        if (in == null) return new byte[0];
        try {
            ByteArrayOutputStream bos = new ByteArrayOutputStream();
            byte[] buf = new byte[8192];
            int total = 0;
            int n;
            while ((n = in.read(buf)) != -1) {
                total += n;
                if (total > max) throw new IOException("response body exceeds limit " + max);
                bos.write(buf, 0, n);
            }
            return bos.toByteArray();
        } finally {
            try { in.close(); } catch (Exception ignored) {}
        }
    }

    private static byte[] decompressIfNeeded(byte[] data, Map<String, List<String>> headers) {
        if (data == null || data.length == 0 || headers == null) return data;
        List<String> enc = headers.get("content-encoding");
        if (enc == null || enc.isEmpty()) return data;
        String e = String.valueOf(enc.get(0)).toLowerCase(Locale.ROOT);
        try {
            if (e.contains("gzip")) {
                return readAll(new GZIPInputStream(new java.io.ByteArrayInputStream(data)), MAX_RESPONSE_BYTES);
            }
            if (e.contains("deflate")) {
                return readAll(new InflaterInputStream(new java.io.ByteArrayInputStream(data)), MAX_RESPONSE_BYTES);
            }
        } catch (Exception ignored) {
        }
        return data;
    }

    private static String toHex(byte[] bytes) {
        if (bytes == null || bytes.length == 0) return "";
        char[] digits = "0123456789abcdef".toCharArray();
        char[] out = new char[bytes.length * 2];
        for (int i = 0; i < bytes.length; i++) {
            int v = bytes[i] & 0xFF;
            out[i * 2] = digits[v >>> 4];
            out[i * 2 + 1] = digits[v & 0x0F];
        }
        return new String(out);
    }
}
