package hiker;

import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * 手册全链路辅助能力：仅使用受限 Java 原语，不打开反射/任意文件/进程/线程。
 * 供 HikerApi 在沙箱内按需调用。
 */
public final class HikerHandbook {
    private static final Gson GSON = new Gson();
    private static final int MAX_DOWNLOAD_BYTES = 8 * 1024 * 1024;

    /** 手册 §03 / help_col_type.json 明确列出的全部 53 种显示样式 */
    public static final String[] COL_TYPES = {
        "movie_3", "movie_3_marquee", "movie_2", "movie_1", "movie_1_left_pic",
        "icon_1_left_pic", "movie_1_vertical_pic", "movie_1_vertical_pic_blur",
        "text_1", "text_center_1", "text_2", "text_3", "text_4", "text_5",
        "long_text", "rich_text", "pic_3", "pic_3_square", "pic_2", "pic_2_card",
        "pic_1", "pic_1_full", "pic_1_center", "icon_4", "icon_4_card",
        "icon_small_4", "icon_small_3", "icon_3_round_fill", "icon_3_fill",
        "icon_round_4", "icon_round_small_4", "icon_2", "icon_2_round",
        "icon_5", "icon_5_no_crop", "混用", "line", "line_blank", "avatar",
        "text_icon", "blank_block", "x5_webview_single", "flex_button",
        "scroll_button", "card_pic_2", "card_pic_1", "card_pic_2_2",
        "card_pic_2_2_left", "card_pic_3", "card_pic_3_center", "input",
        "icon_1_search", "video"
    };

    private HikerHandbook() {}

    public static String colTypesJson() {
        JsonArray arr = new JsonArray();
        for (String c : COL_TYPES) arr.add(c);
        return arr.toString();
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
}
