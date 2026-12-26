package hiker;

import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.net.Socket;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Enumeration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import javax.net.ssl.SSLSocketFactory;

import org.jsoup.Jsoup;
import org.jsoup.nodes.Document;
import org.jsoup.nodes.Element;
import org.jsoup.parser.Parser;

/**
 * 手册全链路辅助能力：仅使用受限 Java 原语，不打开反射/任意文件/进程/线程。
 * 供 HikerApi 在沙箱内按需调用。
 */
public final class HikerHandbook {
    private static final Gson GSON = new Gson();
    private static final int MAX_DOWNLOAD_BYTES = 8 * 1024 * 1024;
    /** 规则媒体缓存（hiker://files/_cache/*.mp4）流式落盘上限，防磁盘/内存滥用 */
    private static final long MAX_CACHE_MEDIA_BYTES = 200L * 1024 * 1024;

    /** 手册 §03 与官方 getColTypes() 对齐：57 个枚举剔除 header/footer，导出 55 个 */
    public static final String[] COL_TYPES = {
        "movie_3", "movie_3_marquee", "movie_2", "movie_1", "movie_1_left_pic",
        "icon_1_left_pic", "movie_1_vertical_pic", "movie_1_vertical_pic_blur",
        "text_1", "text_center_1", "text_2", "text_3", "text_4", "text_5",
        "long_text", "rich_text", "pic_3", "pic_3_square", "pic_2", "pic_2_card",
        "pic_1", "pic_1_full", "pic_1_center", "pic_1_card", "icon_4", "icon_4_card",
        "icon_small_4", "icon_small_3", "icon_3_round_fill", "icon_3_fill",
        "icon_round_4", "icon_round_small_4", "icon_2", "icon_2_round",
        "icon_5", "icon_5_no_crop", "line", "line_blank", "avatar",
        "text_icon", "blank_block", "big_blank_block", "big_big_blank_block",
        "x5_webview_single", "flex_button", "scroll_button", "card_pic_2", "card_pic_1",
        "card_pic_2_2", "card_pic_2_2_left", "card_pic_3", "card_pic_3_center",
        "input", "icon_1_search", "video"
    };

    private HikerHandbook() {}

    public static String colTypesJson() {
        JsonArray arr = new JsonArray();
        for (String c : COL_TYPES) arr.add(c);
        return arr.toString();
    }

    /** 官方 API toCorrectJSONString：容错解析对象文本并规范化输出；只接受对象，失败返回字面量 'null' */
    public static String toCorrectJSONString(String text) {
        if (text == null || text.trim().isEmpty()) return "null";
        String s = text.trim();
        if (!s.startsWith("{")) return "null";
        StringBuilder sb = new StringBuilder(s.length());
        boolean inStr = false;
        char quote = 0;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (inStr) {
                if (c == '\\' && i + 1 < s.length()) {
                    sb.append(c).append(s.charAt(++i));
                    continue;
                }
                if (c == quote) {
                    inStr = false;
                    sb.append('"');
                    continue;
                }
                if (c == '"') sb.append('\\');
                sb.append(c);
                continue;
            }
            if (c == '\'' || c == '"') {
                inStr = true;
                quote = c;
                sb.append('"');
                continue;
            }
            if (c == '/' && i + 1 < s.length() && s.charAt(i + 1) == '/') {
                while (i < s.length() && s.charAt(i) != '\n') i++;
                continue;
            }
            if (c == '/' && i + 1 < s.length() && s.charAt(i + 1) == '*') {
                i += 2;
                while (i + 1 < s.length() && !(s.charAt(i) == '*' && s.charAt(i + 1) == '/')) i++;
                i++;
                continue;
            }
            sb.append(c);
        }
        String norm = sb.toString();
        // 给未加引号的对象键补双引号
        norm = Pattern.compile("([{,])(\\s*)([A-Za-z_$][A-Za-z0-9_$-]*)(\\s*:)")
            .matcher(norm).replaceAll("$1$2\"$3\"$4");
        // 去掉尾逗号
        norm = Pattern.compile(",\\s*([}\\]])")
            .matcher(norm).replaceAll("$1");
        try {
            JsonElement el = new JsonParser().parse(norm);
            if (el == null || !el.isJsonObject()) return "null";
            return GSON.toJson(el.getAsJsonObject());
        } catch (Exception ignored) {
            return "null";
        }
    }

    /** 手册 §70：空格分词精准匹配，不忽略大小写时严格按 token 顺序匹配 */
    public static boolean searchContains(String text, String key, boolean ignoreCase) {
        if (text == null || key == null) return false;
        String t = ignoreCase ? text.toLowerCase() : text;
        String k = ignoreCase ? key.toLowerCase() : key;
        if (k.trim().isEmpty()) return true;
        String[] tokens = k.trim().split("\\s+");
        int pos = 0;
        for (String token : tokens) {
            if (token.isEmpty()) continue;
            int idx = t.indexOf(token, pos);
            if (idx < 0) return false;
            pos = idx + token.length();
        }
        return true;
    }

    /** 手册 §74：16 进制字符串转 base64 */
    public static String hexToBase64(String hex) {
        if (hex == null || hex.trim().isEmpty()) return "";
        String h = hex.trim();
        if ((h.length() & 1) == 1) h = h.substring(0, h.length() - 1);
        byte[] bytes = new byte[h.length() / 2];
        for (int i = 0; i < bytes.length; i++) {
            int hi = Character.digit(h.charAt(i * 2), 16);
            int lo = Character.digit(h.charAt(i * 2 + 1), 16);
            if (hi < 0 || lo < 0) return "";
            bytes[i] = (byte) ((hi << 4) | lo);
        }
        return java.util.Base64.getEncoder().encodeToString(bytes);
    }

    public static String hexToBytesJson(String hex) {
        if (hex == null || hex.trim().isEmpty()) return "[]";
        String h = hex.trim();
        if ((h.length() & 1) == 1) h = h.substring(0, h.length() - 1);
        JsonArray arr = new JsonArray();
        for (int i = 0; i + 1 < h.length(); i += 2) {
            int hi = Character.digit(h.charAt(i), 16);
            int lo = Character.digit(h.charAt(i + 1), 16);
            if (hi < 0 || lo < 0) break;
            arr.add((hi << 4) | lo);
        }
        return arr.toString();
    }

    /** 手册 §68：图片 URL 转 data:image/...;base64,... */
    public static String convertBase64Image(String url) {
        if (url == null || url.trim().isEmpty()) return "";
        String u = url.trim();
        if (u.startsWith("data:")) return u;
        Map<String, Object> op = new LinkedHashMap<String, Object>();
        op.put("toHex", Boolean.TRUE);
        String hex = HikerHttp.fetch(u, op);
        if (hex == null || hex.isEmpty()) return "";
        String b64 = hexToBase64(hex);
        if (b64.isEmpty()) return "";
        String ct = "image/jpeg";
        String lower = u.toLowerCase();
        if (lower.endsWith(".png") || lower.contains(".png?")) ct = "image/png";
        else if (lower.endsWith(".gif") || lower.contains(".gif?")) ct = "image/gif";
        else if (lower.endsWith(".webp") || lower.contains(".webp?")) ct = "image/webp";
        return "data:" + ct + ";base64," + b64;
    }

    /** 手册 §47：md5 支持 hiker://files/ 指向的本地文件 */
    public static String md5(String input) {
        if (input == null) return "";
        String s = input.trim();
        if (s.startsWith("hiker://files/") || s.startsWith("file://")) {
            String content = HikerStore.readFile(s, "");
            if (content == null) return "";
            return HikerCrypto.md5(content);
        }
        return HikerCrypto.md5(s);
    }

    /** 手册 §63：获取本机首个可用 IPv4 */
    public static String getIP() {
        try {
            Enumeration<NetworkInterface> ifaces = NetworkInterface.getNetworkInterfaces();
            while (ifaces != null && ifaces.hasMoreElements()) {
                NetworkInterface ni = ifaces.nextElement();
                if (ni.isLoopback() || !ni.isUp()) continue;
                Enumeration<InetAddress> addrs = ni.getInetAddresses();
                while (addrs.hasMoreElements()) {
                    InetAddress a = addrs.nextElement();
                    if (a instanceof Inet4Address && !a.isLoopbackAddress()) return a.getHostAddress();
                }
            }
        } catch (Exception ignored) {
        }
        return "127.0.0.1";
    }

    /** 手册 §55：下载文件到 hiker://files/ 虚拟路径（限制大小，防内存溢出） */
    public static String downloadFile(String url, String target, Map<String, Object> headers) {
        if (url == null || target == null || url.trim().isEmpty() || target.trim().isEmpty()) return "";
        String t = target.trim();
        // 规则媒体缓存（_cache/*.mp4）体积远超 hex 内存上限：流式写临时文件后原子提交，仅此受控路径放行
        File media = HikerStore.resolveCacheMedia(t);
        if (media != null) {
            File dir = media.getParentFile();
            if (dir == null) return "";
            if (!dir.isDirectory() && !dir.mkdirs() && !dir.isDirectory()) return "";
            File tmp = new File(dir, media.getName() + ".dl.tmp");
            try {
                long n = HikerHttp.fetchToFile(url.trim(), headers, tmp, MAX_CACHE_MEDIA_BYTES);
                if (n > 0 && HikerStore.commitCacheMedia(t, tmp)) return HikerStore.getPath(t);
            } catch (Exception ignored) {
            } finally {
                try { if (tmp.exists()) tmp.delete(); } catch (Exception ignored) {}
            }
            return "";
        }
        Map<String, Object> op = headers == null ? new LinkedHashMap<String, Object>() : new LinkedHashMap<String, Object>(headers);
        op.put("toHex", Boolean.TRUE);
        String hex = HikerHttp.fetch(url.trim(), op);
        if (hex == null || hex.isEmpty()) return "";
        String h = hex.trim();
        if ((h.length() & 1) == 1) h = h.substring(0, h.length() - 1);
        if (h.length() / 2 > MAX_DOWNLOAD_BYTES) return "";
        HikerStore.writeHexFile(target.trim(), h);
        return HikerStore.getPath(target.trim());
    }

    /** 手册 §25：按备选地址依次下载并保存图片 */
    public static String saveImage(String urls, String target) {
        if (urls == null || target == null || urls.trim().isEmpty()) return "";
        String[] candidates = urls.split("\\|\\|");
        for (String u : candidates) {
            String p = downloadFile(u.trim(), target, null);
            if (p != null && !p.isEmpty()) return p;
        }
        return "";
    }

    /** 手册 §50：缓存 m3u8 索引文件，返回 file://...##原地址 形式 */
    public static String cacheM3u8(String url, Map<String, Object> options, String fileName) {
        if (url == null || url.trim().isEmpty()) return "";
        String raw = url.trim();
        String clean = HikerUrl.clearTag(raw);
        boolean forceM3u8 = raw.contains("#isM3u8#") || raw.contains("#m3u8");
        boolean looksNotM3u8 = clean.toLowerCase().contains(".mp4")
            && !clean.toLowerCase().contains("m3u8") && !forceM3u8;
        if (looksNotM3u8) return clean;
        String text = HikerHttp.fetch(clean, options);
        if (text == null || text.trim().isEmpty()) return clean;
        String body = text.trim();
        if (!body.startsWith("#EXTM3U") && !forceM3u8) return clean;
        String fixed = HikerApi.fixM3u8Text(clean, body);
        String name = fileName == null || fileName.trim().isEmpty()
            ? "m3u8_" + HikerCrypto.md5(clean) + ".m3u8"
            : fileName.trim();
        if (!name.endsWith(".m3u8")) name = name + ".m3u8";
        String virtual = "hiker://files/cache/" + name;
        HikerStore.saveFile(virtual, fixed, "");
        String path = HikerStore.getPath(virtual);
        if (path == null || path.isEmpty()) return clean;
        return path + "##" + clean;
    }

    /** 手册 §64：轻量 XPath 子集（满足 //tag、@attr、text()、[n]、[@attr='v'] 与 nodeset 遍历） */
    public static Object xpath(Object input, String expression, String returnType) {
        if (input == null || expression == null || expression.trim().isEmpty()) return "";
        String type = returnType == null || returnType.trim().isEmpty() ? "string" : returnType.trim();
        String expr = expression.trim();
        if ("node".equals(type) || "nodeset".equals(type)) {
            List<Node> nodes = selectNodes(input, expr);
            return "node".equals(type) ? (nodes.isEmpty() ? "" : nodes.get(0)) : nodes;
        }
        String value = evalXPath(input, expr, type);
        if ("number".equals(type)) {
            try { return Double.parseDouble(value); } catch (Exception e) { return Double.NaN; }
        }
        if ("boolean".equals(type)) {
            return !value.isEmpty() && !"false".equalsIgnoreCase(value) && !"0".equals(value);
        }
        return value;
    }

    public static String xpathString(Object input, String expression) {
        Object v = xpath(input, expression, "string");
        return v == null ? "" : String.valueOf(v);
    }

    public static List<String> xpathArray(Object input, String expression) {
        List<String> out = new ArrayList<String>();
        List<Node> nodes = selectNodes(input, expression);
        for (Node n : nodes) {
            String s = n.value;
            if (s != null && !s.isEmpty()) out.add(s);
        }
        return out;
    }

    /** 极简 HTML/XML 节点树，仅用于 XPath 查询，不执行脚本 */
    public static final class Node {
        public final String tag;
        public String value;
        public final Map<String, String> attrs = new LinkedHashMap<String, String>();
        public final List<Node> children = new ArrayList<Node>();
        public StringBuilder text = new StringBuilder();

        Node(String tag) { this.tag = tag; }

        public String getTextContent() { return text.toString(); }
        public int getChildCount() { return children.size(); }
        public Node item(int i) { return i >= 0 && i < children.size() ? children.get(i) : null; }
    }

    private static final Pattern TAG_PATTERN = Pattern.compile(
        "<\\s*(/?)\\s*([a-zA-Z][a-zA-Z0-9_:-]*)([^>]*?)(/?)>", Pattern.DOTALL);
    private static final Pattern ATTR_PATTERN = Pattern.compile(
        "([a-zA-Z_:][a-zA-Z0-9_.:-]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))");

    private static Node parseRoot(String html) {
        Node root = new Node("#root");
        List<Node> stack = new ArrayList<Node>();
        stack.add(root);
        Matcher m = TAG_PATTERN.matcher(html);
        int last = 0;
        while (m.find()) {
            if (m.start() > last) {
                String t = html.substring(last, m.start());
                if (t.trim().isEmpty()) t = " ";
                stack.get(stack.size() - 1).text.append(t);
            }
            last = m.end();
            boolean closing = "/".equals(m.group(1));
            String tag = m.group(2).toLowerCase();
            String attrs = m.group(3);
            boolean selfClose = "/".equals(m.group(4));
            boolean voidTag = isVoidTag(tag);
            if (closing) {
                for (int i = stack.size() - 1; i > 0; i--) {
                    if (tag.equals(stack.get(i).tag)) {
                        while (stack.size() > i) stack.remove(stack.size() - 1);
                        break;
                    }
                }
            } else {
                Node n = new Node(tag);
                Matcher am = ATTR_PATTERN.matcher(attrs);
                while (am.find()) {
                    String k = am.group(1).toLowerCase();
                    String v = am.group(2) != null ? am.group(2)
                        : (am.group(3) != null ? am.group(3) : am.group(4));
                    n.attrs.put(k, v == null ? "" : v);
                }
                stack.get(stack.size() - 1).children.add(n);
                if (!selfClose && !voidTag) stack.add(n);
            }
        }
        if (last < html.length()) stack.get(stack.size() - 1).text.append(html.substring(last));
        return root;
    }

    private static boolean isVoidTag(String tag) {
        return "br".equals(tag) || "img".equals(tag) || "input".equals(tag) || "meta".equals(tag)
            || "link".equals(tag) || "hr".equals(tag) || "source".equals(tag);
    }

    private static List<Node> selectNodes(Object input, String expr) {
        Node root = (input instanceof Node) ? (Node) input : parseRoot(String.valueOf(input));
        String s = expr.trim();
        if (".".equals(s) || "/".equals(s)) {
            List<Node> out = new ArrayList<Node>();
            out.add(root);
            return out;
        }
        boolean descendant = s.startsWith("//");
        String path = s.replaceFirst("^//?", "");
        String[] parts = path.split("/");
        List<Node> current = new ArrayList<Node>();
        current.add(root);
        for (int p = 0; p < parts.length; p++) {
            String part = parts[p].trim();
            if (part.isEmpty()) continue;
            boolean relDescendant = p == 0 && descendant;
            int attrIdx = part.lastIndexOf("/@");
            String attrName = null;
            if (attrIdx >= 0) {
                attrName = part.substring(attrIdx + 2).trim();
                part = part.substring(0, attrIdx).trim();
            } else if (part.startsWith("@")) {
                attrName = part.substring(1).trim();
                part = "";
            }
            if (!part.isEmpty()) current = matchTag(current, part, relDescendant);
            if (attrName != null) {
                List<Node> out = new ArrayList<Node>();
                for (Node n : current) {
                    String v = n.attrs.get(attrName.toLowerCase());
                    if (v != null) {
                        Node a = new Node("@" + attrName);
                        a.value = v;
                        out.add(a);
                    }
                }
                current = out;
            }
        }
        return current;
    }

    private static final Pattern STEP_PATTERN = Pattern.compile(
        "^([a-zA-Z*][a-zA-Z0-9_:-]*)?(?:\\[([^\\]]+)\\])?$");

    private static List<Node> matchTag(List<Node> current, String step, boolean descendant) {
        Matcher sm = STEP_PATTERN.matcher(step);
        if (!sm.matches()) return new ArrayList<Node>();
        String tag = sm.group(1) == null ? "*" : sm.group(1).toLowerCase();
        String pred = sm.group(2);
        int index = -1;
        String predAttr = null, predVal = null;
        if (pred != null) {
            pred = pred.trim();
            if (pred.matches("\\d+")) index = Integer.parseInt(pred) - 1;
            else {
                Matcher pm = Pattern.compile("^@([a-zA-Z0-9_.:-]+)\\s*=\\s*['\"]?([^'\"]*)['\"]?$").matcher(pred);
                if (pm.matches()) {
                    predAttr = pm.group(1).toLowerCase();
                    predVal = pm.group(2);
                }
            }
        }
        List<Node> out = new ArrayList<Node>();
        for (Node base : current) {
            List<Node> pool = new ArrayList<Node>();
            collect(base, tag, descendant, pool);
            if (index >= 0) {
                if (index < pool.size()) out.add(pool.get(index));
            } else {
                for (Node n : pool) {
                    if (predAttr != null) {
                        String v = n.attrs.get(predAttr);
                        if (v == null || !v.equals(predVal)) continue;
                    }
                    out.add(n);
                }
            }
        }
        return out;
    }

    private static void collect(Node base, String tag, boolean descendant, List<Node> out) {
        for (Node c : base.children) {
            if ("*".equals(tag) || tag.equals(c.tag)) out.add(c);
            if (descendant) collect(c, tag, true, out);
            else if (!"*".equals(tag) && !tag.equals(c.tag)) collect(c, tag, false, out);
        }
    }

    private static String evalXPath(Object input, String expr, String type) {
        String s = expr.trim();
        if (s.endsWith("/text()")) {
            List<Node> nodes = selectNodes(input, s.substring(0, s.length() - 7));
            StringBuilder sb = new StringBuilder();
            for (Node n : nodes) {
                if (sb.length() > 0) sb.append(' ');
                sb.append(n.value != null ? n.value : n.getTextContent().trim());
            }
            return sb.toString();
        }
        if (s.contains("/@") || s.startsWith("@")) {
            List<Node> nodes = selectNodes(input, s);
            return nodes.isEmpty() ? "" : nodes.get(0).value;
        }
        if ("string(.)".equals(s) || "text()".equals(s)) {
            List<Node> nodes = selectNodes(input, ".");
            return nodes.isEmpty() ? "" : nodes.get(0).getTextContent().trim();
        }
        List<Node> nodes = selectNodes(input, s);
        if (nodes.isEmpty()) return "";
        if ("number".equals(type) && nodes.get(0).value != null) return nodes.get(0).value;
        return nodes.get(0).getTextContent().trim();
    }

    /** 手册 §35：解析 $(url,headers).image(fn) 生成的 @headers= / @js= 图片地址 */
    public static String resolveImageUrl(String raw, String ruleJson, String baseUrl) {
        if (raw == null || raw.trim().isEmpty()) return "";
        String s = raw.trim();
        if ("*".equals(s)) return "*";
        int jsIdx = s.indexOf("@js=");
        if (jsIdx > 0) {
            String base = s.substring(0, jsIdx);
            String js = s.substring(jsIdx + 4).trim();
            if (!js.isEmpty()) {
                try {
                    String out = new HikerRuntime()
                        .setRuleJson(ruleJson == null ? "{}" : ruleJson)
                        .setUrl(baseUrl == null ? "" : baseUrl)
                        .setType("eval")
                        .setInput(stripImageHeaders(base))
                        .evalJs(js);
                    if (out != null && !out.isEmpty() && !out.startsWith("error:") && !"undefined".equals(out)) {
                        return out.trim();
                    }
                } catch (Exception ignored) {
                }
            }
            return stripImageHeaders(base);
        }
        return stripImageHeaders(s);
    }

    private static String stripImageHeaders(String s) {
        int idx = s.indexOf("@headers=");
        return idx > 0 ? s.substring(0, idx) : s;
    }

    /** 校验 JSON 字符串合法性（用于可选解析） */
    public static JsonElement tryParseJson(String s) {
        if (s == null || s.trim().isEmpty()) return null;
        try { return JsonParser.parseString(s); } catch (Exception e) { return null; }
    }

    // ---------- 手册 §10 WebDAV 开放接口（受限 HTTP + hiker://files/ 文件域） ----------

    private static final int DAV_TIMEOUT = 12000;

    private static String davAuth(String user, String password) {
        String cred = (user == null ? "" : user) + ":" + (password == null ? "" : password);
        return "Basic " + Base64.getEncoder().encodeToString(cred.getBytes(StandardCharsets.UTF_8));
    }

    private static final class DavResp {
        final int status;
        final byte[] body;
        DavResp(int status, byte[] body) { this.status = status; this.body = body; }
    }

    private static DavResp davRequest(String url, String method, String auth, Map<String, String> extra, byte[] body) throws Exception {
        URL u0 = new URL(url);
        String host = u0.getHost();
        int port = u0.getPort() > 0 ? u0.getPort() : ("https".equals(u0.getProtocol()) ? 443 : 80);
        String path = u0.getFile().isEmpty() ? "/" : u0.getFile();
        Socket sock = "https".equals(u0.getProtocol())
            ? SSLSocketFactory.getDefault().createSocket(host, port)
            : new Socket(host, port);
        sock.setSoTimeout(DAV_TIMEOUT);
        try {
            OutputStream os = sock.getOutputStream();
            StringBuilder req = new StringBuilder();
            req.append(method).append(' ').append(path).append(" HTTP/1.1\r\n");
            req.append("Host: ").append(host).append(port == 80 || port == 443 ? "" : ":" + port).append("\r\n");
            req.append("Connection: close\r\n");
            if (auth != null) req.append("Authorization: ").append(auth).append("\r\n");
            if (extra != null) {
                for (Map.Entry<String, String> e : extra.entrySet()) {
                    req.append(e.getKey()).append(": ").append(e.getValue()).append("\r\n");
                }
            }
            if (body != null) req.append("Content-Length: ").append(body.length).append("\r\n");
            req.append("\r\n");
            os.write(req.toString().getBytes(StandardCharsets.ISO_8859_1));
            if (body != null) os.write(body);
            os.flush();

            InputStream in = sock.getInputStream();
            String line = davLine(in);
            int status = 0;
            if (line != null && line.startsWith("HTTP/")) {
                int sp = line.indexOf(' ');
                if (sp > 0) status = (int) parseIntSafe(line.substring(sp + 1, Math.min(line.length(), sp + 4)));
            }
            boolean chunked = false;
            int contentLength = -1;
            while (true) {
                String h = davLine(in);
                if (h == null || h.trim().isEmpty()) break;
                int colon = h.indexOf(':');
                if (colon < 0) continue;
                String k = h.substring(0, colon).trim().toLowerCase(java.util.Locale.ROOT);
                String v = h.substring(colon + 1).trim();
                if ("transfer-encoding".equals(k) && v.toLowerCase(java.util.Locale.ROOT).contains("chunked")) chunked = true;
                else if ("content-length".equals(k)) contentLength = (int) Math.min(64L * 1024 * 1024, parseIntSafe(v));
            }
            byte[] resp = chunked ? davReadChunked(in, 64 * 1024 * 1024)
                : (contentLength >= 0 ? davReadExact(in, contentLength) : davRead(in, 64 * 1024 * 1024));
            return new DavResp(status, resp);
        } finally {
            try { sock.close(); } catch (Exception ignored) {}
        }
    }

    private static String davLine(InputStream in) throws Exception {
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        int b;
        while ((b = in.read()) >= 0) {
            if (b == '\n') break;
            if (b != '\r') bos.write(b);
        }
        return b < 0 && bos.size() == 0 ? null : new String(bos.toByteArray(), StandardCharsets.ISO_8859_1);
    }

    private static byte[] davReadExact(InputStream in, int len) throws Exception {
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        while (bos.size() < len) {
            int n = in.read(buf, 0, Math.min(buf.length, len - bos.size()));
            if (n < 0) break;
            bos.write(buf, 0, n);
        }
        return bos.toByteArray();
    }

    private static byte[] davReadChunked(InputStream in, int limit) throws Exception {
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        while (true) {
            String s = davLine(in);
            if (s == null) break;
            int semi = s.indexOf(';');
            int len = (int) Long.parseLong((semi >= 0 ? s.substring(0, semi) : s).trim(), 16);
            if (len == 0) { davLine(in); break; }
            if (bos.size() + len > limit) break;
            bos.write(davReadExact(in, len));
            davLine(in);
        }
        return bos.toByteArray();
    }

    private static byte[] davRead(InputStream in, int limit) throws Exception {
        if (in == null) return new byte[0];
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        byte[] buf = new byte[8192];
        int n;
        while ((n = in.read(buf)) > 0) {
            if (bos.size() + n > limit) break;
            bos.write(buf, 0, n);
        }
        return bos.toByteArray();
    }

    private static boolean davTag(Element el, String name) {
        if (el == null) return false;
        String t = el.tagName().toLowerCase(java.util.Locale.ROOT);
        String n = name.toLowerCase(java.util.Locale.ROOT);
        return t.equals(n) || t.endsWith(":" + n);
    }

    private static Element davChild(Element parent, String name) {
        if (parent == null) return null;
        for (Element e : parent.children()) if (davTag(e, name)) return e;
        return null;
    }

    /** op: list / download / upload / delete / makeDir；返回 JSON 字符串或 "1" / "error:..." */
    public static String webdav(String op, String url, String user, String password, String extra) {
        if (url == null || !(url.startsWith("http://") || url.startsWith("https://"))) return "error:WebDAV 仅支持 http(s) 地址";
        String auth = davAuth(user, password);
        try {
            if ("list".equals(op)) {
                String query = "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
                    + "<d:propfind xmlns:d=\"DAV:\"><d:prop><d:displayname/><d:getcontentlength/>"
                    + "<d:getlastmodified/><d:resourcetype/></d:prop></d:propfind>";
                Map<String, String> h = new LinkedHashMap<String, String>();
                h.put("Depth", "1");
                h.put("Content-Type", "application/xml; charset=utf-8");
                DavResp r = davRequest(url, "PROPFIND", auth, h, query.getBytes(StandardCharsets.UTF_8));
                int st = r.status;
                byte[] raw = r.body;
                if (st >= 400) return "error:WebDAV PROPFIND " + st;
                Document xml = Jsoup.parse(new String(raw, StandardCharsets.UTF_8), "", Parser.xmlParser());
                JsonArray arr = new JsonArray();
                String base = url.endsWith("/") ? url : url + "/";
                for (Element resp : xml.getAllElements()) {
                    if (!davTag(resp, "response")) continue;
                    Element hrefEl = davChild(resp, "href");
                    if (hrefEl == null) continue;
                    String href = hrefEl.text().trim();
                    if (href.isEmpty()) continue;
                    String full = new URL(new URL(base), href).toExternalForm();
                    if (full.equals(url) || full.equals(base)) continue;
                    Element prop = davChild(resp, "propstat");
                    prop = prop == null ? resp : davChild(prop, "prop");
                    boolean isDir = davChild(prop, "resourcetype") != null
                        && davChild(davChild(prop, "resourcetype"), "collection") != null;
                    Element dn = davChild(prop, "displayname");
                    String name = dn != null && !dn.text().trim().isEmpty() ? dn.text().trim() : "";
                    if (name.isEmpty()) {
                        String path = new URL(full).getPath();
                        int slash = path.lastIndexOf('/');
                        try { name = java.net.URLDecoder.decode(slash >= 0 ? path.substring(slash + 1) : path, "UTF-8"); }
                        catch (Exception ignored) { name = slash >= 0 ? path.substring(slash + 1) : path; }
                    }
                    Element sz = davChild(prop, "getcontentlength");
                    JsonObject o = new JsonObject();
                    o.addProperty("name", name);
                    o.addProperty("url", full);
                    o.addProperty("isDir", isDir);
                    o.addProperty("size", sz == null ? 0 : parseIntSafe(sz.text()));
                    if (!isDir) o.addProperty("playUrl", full + ";{Authorization@" + auth + "}");
                    arr.add(o);
                }
                return GSON.toJson(arr);
            }
            if ("download".equals(op)) {
                File target = HikerStore.resolvePublic(extra);
                if (target == null) return "error:WebDAV 下载目标超出沙箱目录";
                DavResp r = davRequest(url, "GET", auth, null, null);
                int st = r.status;
                byte[] b = r.body;
                if (st >= 400) return "error:WebDAV GET " + st;
                File parent = target.getParentFile();
                if (parent != null) parent.mkdirs();
                FileOutputStream fos = new FileOutputStream(target);
                try { fos.write(b); } finally { fos.close(); }
                return "1";
            }
            if ("upload".equals(op)) {
                File src = HikerStore.resolvePublic(extra);
                if (src == null || !src.isFile()) return "error:WebDAV 上传源文件不存在";
                byte[] b = davRead(new java.io.FileInputStream(src), 64 * 1024 * 1024);
                DavResp r = davRequest(url, "PUT", auth, null, b);
                int st = r.status;
                return st >= 200 && st < 300 ? "1" : "error:WebDAV PUT " + st;
            }
            if ("delete".equals(op)) {
                DavResp r = davRequest(url, "DELETE", auth, null, null);
                int st = r.status;
                return st >= 200 && st < 300 ? "1" : "error:WebDAV DELETE " + st;
            }
            if ("makeDir".equals(op)) {
                DavResp r = davRequest(url, "MKCOL", auth, null, null);
                int st = r.status;
                return st >= 200 && st < 300 ? "1" : "error:WebDAV MKCOL " + st;
            }
            return "error:未知 WebDAV 操作 " + op;
        } catch (Exception e) {
            return "error:WebDAV " + e;
        }
    }

    private static long parseIntSafe(String s) {
        try { return Long.parseLong(s.trim()); } catch (Exception ignored) { return 0; }
    }

    // ---------- 手册 §10 EPUB 开放接口（仅读取 hiker://files/ 下 EPUB） ----------

    private static ZipFile epubOpen(String path) throws Exception {
        File f = HikerStore.resolvePublic(path);
        if (f == null || !f.isFile()) throw new IllegalArgumentException("EPUB 文件不存在或超出沙箱目录");
        return new ZipFile(f);
    }

    private static byte[] epubEntry(ZipFile zf, String name) throws Exception {
        ZipEntry e = zf.getEntry(name);
        if (e == null) return new byte[0];
        InputStream in = zf.getInputStream(e);
        try { return davRead(in, 16 * 1024 * 1024); } finally { in.close(); }
    }

    private static String epubOpfPath(ZipFile zf) throws Exception {
        byte[] container = epubEntry(zf, "META-INF/container.xml");
        if (container.length == 0) return "";
        Document doc = Jsoup.parse(new String(container, StandardCharsets.UTF_8), "", Parser.xmlParser());
        for (Element e : doc.getAllElements()) {
            if ("rootfile".equals(e.tagName().toLowerCase(java.util.Locale.ROOT))) {
                String full = e.attr("full-path");
                if (!full.isEmpty()) return full;
            }
        }
        return "";
    }

    private static String epubJoin(String dir, String rel) {
        if (dir == null || dir.isEmpty()) return rel;
        if (rel.startsWith("/")) return rel.substring(1);
        return dir + rel;
    }

    private static String epubDir(String opfPath) {
        int i = opfPath.lastIndexOf('/');
        return i < 0 ? "" : opfPath.substring(0, i + 1);
    }

    /** 返回 [{title, url}]，url 为 EPUB 内章节路径，供 getEpubContent 使用 */
    public static String getEpubChapters(String path) {
        try (ZipFile zf = epubOpen(path)) {
            String opf = epubOpfPath(zf);
            if (opf.isEmpty()) return "[]";
            String dir = epubDir(opf);
            Document xml = Jsoup.parse(new String(epubEntry(zf, opf), StandardCharsets.UTF_8), "", Parser.xmlParser());
            Map<String, String> manifest = new LinkedHashMap<String, String>();
            Map<String, String> media = new LinkedHashMap<String, String>();
            String ncx = "";
            for (Element e : xml.getAllElements()) {
                if ("item".equals(e.tagName().toLowerCase(java.util.Locale.ROOT))) {
                    String id = e.attr("id"), href = e.attr("href"), mt = e.attr("media-type");
                    if (!id.isEmpty() && !href.isEmpty()) manifest.put(id, epubJoin(dir, href));
                    if ("application/x-dtbncx+xml".equals(mt)) ncx = epubJoin(dir, href);
                    else if (href.toLowerCase(java.util.Locale.ROOT).endsWith(".ncx")) ncx = epubJoin(dir, href);
                }
            }
            Map<String, String> navTitles = new LinkedHashMap<String, String>();
            if (!ncx.isEmpty()) {
                Document ncxDoc = Jsoup.parse(new String(epubEntry(zf, ncx), StandardCharsets.UTF_8), "", Parser.xmlParser());
                for (Element np : ncxDoc.getAllElements()) {
                    if ("navpoint".equals(np.tagName().toLowerCase(java.util.Locale.ROOT))) {
                        Element label = davChild(np, "navLabel");
                        Element text = label == null ? null : davChild(label, "text");
                        Element content = davChild(np, "content");
                        if (text != null && content != null) {
                            String src = content.attr("src");
                            int hash = src.indexOf('#');
                            if (hash >= 0) src = src.substring(0, hash);
                            navTitles.put(epubJoin(dir, src), text.text().trim());
                        }
                    }
                }
            }
            JsonArray arr = new JsonArray();
            for (Element e : xml.getAllElements()) {
                if (!"itemref".equals(e.tagName().toLowerCase(java.util.Locale.ROOT))) continue;
                String href = manifest.get(e.attr("idref"));
                if (href == null || href.isEmpty()) continue;
                JsonObject o = new JsonObject();
                String title = navTitles.get(href);
                o.addProperty("title", title == null || title.isEmpty() ? href : title);
                o.addProperty("url", href);
                arr.add(o);
            }
            return GSON.toJson(arr);
        } catch (Exception ignored) {
            return "[]";
        }
    }

    public static String getEpubContent(String path, String chapterUrl) {
        if (chapterUrl == null || chapterUrl.trim().isEmpty()) return "";
        String chap = chapterUrl.trim();
        int hash = chap.indexOf('#');
        if (hash >= 0) chap = chap.substring(0, hash);
        try (ZipFile zf = epubOpen(path)) {
            String name = null;
            if (zf.getEntry(chap) != null) name = chap;
            else {
                String opfDir = epubDir(epubOpfPath(zf));
                String alt = epubJoin(opfDir, chap);
                if (zf.getEntry(alt) != null) name = alt;
                else {
                    for (Enumeration<? extends ZipEntry> en = zf.entries(); en.hasMoreElements(); ) {
                        String z = en.nextElement().getName();
                        if (z.equals(chap) || z.endsWith("/" + chap) || z.endsWith(chap)) { name = z; break; }
                    }
                }
            }
            if (name == null) return "";
            byte[] raw = epubEntry(zf, name);
            Document doc = Jsoup.parse(new String(raw, StandardCharsets.UTF_8), "", Parser.htmlParser());
            doc.select("script,iframe,object,embed,link,meta").remove();
            Element body = doc.body();
            return body == null ? "" : body.html();
        } catch (Exception ignored) {
            return "";
        }
    }

    public static String getEpubMetadata(String path) {
        JsonObject out = new JsonObject();
        try (ZipFile zf = epubOpen(path)) {
            String opf = epubOpfPath(zf);
            if (opf.isEmpty()) return "{}";
            Document xml = Jsoup.parse(new String(epubEntry(zf, opf), StandardCharsets.UTF_8), "", Parser.xmlParser());
            for (Element e : xml.getAllElements()) {
                if (!"metadata".equals(e.tagName().toLowerCase(java.util.Locale.ROOT))) continue;
                for (Element c : e.children()) {
                    String t = c.tagName().toLowerCase(java.util.Locale.ROOT);
                    String key = t.contains(":") ? t.substring(t.indexOf(':') + 1) : t;
                    String val = c.text().trim();
                    if (!key.isEmpty() && !val.isEmpty()) out.addProperty(key, val);
                }
                break;
            }
        } catch (Exception ignored) {
        }
        return GSON.toJson(out);
    }
}
