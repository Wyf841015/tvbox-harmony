package hiker;

import org.jsoup.Jsoup;
import org.jsoup.nodes.Document;
import org.jsoup.nodes.Element;
import org.jsoup.parser.Parser;
import org.jsoup.select.Elements;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * 海阔第二套选择器实现（HtmlParser），对应 JS API `_pdfh` / `_pd` / `_pdfa` / `_pdfl`。
 *
 * 与 `HikerSelector`（CommonParser，供规则字段与 pdfh/pdfa/pd 使用）语法不同，不可互相套用：
 * - 选择器用 `&&` 分段，段内空格是子级；非末段自动补 `:eq(0)`
 * - 支持 `:eq(n)` / 负索引、`--` 排除选择器（select(...).remove()）
 * - 列表求值最后一段保持原样（允许多个命中）
 * - URL 类属性名（URLJOIN_ATTR）按 base 补全；SPECIAL_URL 不补全
 *
 * 规格依据：hjdhnx/hiker-miniapp-spec docs/06 §9.1。
 */
public final class HikerHtmlParser {
    private static final Pattern INDEX_MARKER = Pattern.compile(
        ":(?:eq|lt|gt|first|last|not|even|odd|has|contains|matches|empty)\\b");
    private static final Pattern EQ_PATTERN = Pattern.compile(":eq\\(\\s*(-?\\d+)\\s*\\)");
    private static final Pattern ATTR_SELECTOR = Pattern.compile("\\[\\s*([A-Za-z_:][A-Za-z0-9_.:-]*)\\s*(?:[\\]^$*~|]|=)");
    private static final Pattern URLJOIN_ATTR = Pattern.compile(
        "(?i)^(?:data-|url-|src-)|(?i)(?:url|src|href|-original|-src|-play|-url|style)$");
    private static final Pattern SCHEME = Pattern.compile(
        "(?i)^(?:https?://|hiker://|x5://|x5WebView://|file://|magnet:|thunder:|ftp:|ed2k:|ws:|javascript:|data:)");

    private HikerHtmlParser() {}

    /** 静态缓存上一次解析的 Document（按 html 字符串判等），与官方 HtmlParser 一致 */
    private static String lastHtml;
    private static Document lastDoc;

    private static synchronized Document parseDoc(String html) {
        if (html == null) return null;
        if (html.equals(lastHtml) && lastDoc != null) return lastDoc;
        try {
            Document doc = Jsoup.parse(html, "", Parser.htmlParser());
            doc.outputSettings().prettyPrint(false);
            lastHtml = html;
            lastDoc = doc;
            return doc;
        } catch (Exception ignored) {
            return null;
        }
    }

    /** §9.1 parseHikerToJq：把海阔写法转成空格分隔的选择器序列 */
    public static String parseHikerToJq(String rule, boolean listEval) {
        if (rule == null || rule.trim().isEmpty()) return "";
        String[] segments = rule.contains("&&") ? rule.split("&&", -1) : rule.trim().split("\\s+");
        StringBuilder out = new StringBuilder();
        for (int i = 0; i < segments.length; i++) {
            String seg = segments[i].trim();
            if (seg.isEmpty()) continue;
            if (out.length() > 0) out.append(' ');
            boolean last = (i == segments.length - 1);
            if (last && listEval) {
                out.append(seg);
                continue;
            }
            String[] words = seg.split("\\s+");
            String tail = words[words.length - 1];
            if (hasIndexMarker(tail)) out.append(seg);
            else out.append(seg).append(":eq(0)");
        }
        return out.toString();
    }

    private static boolean hasIndexMarker(String tail) {
        if (INDEX_MARKER.matcher(tail).find()) return true;
        if ("body".equalsIgnoreCase(tail)) return true;
        return tail.startsWith("#");
    }

    /** 解析单个选择步：主选择器 + :eq(n) + 多个 -- 排除选择器 */
    private static Elements selectStep(List<Element> roots, String rawSelector) {
        String[] parts = rawSelector.split("--", -1);
        String main = parts[0].trim();
        Integer eqIdx = null;
        Matcher eq = EQ_PATTERN.matcher(main);
        if (eq.find()) {
            try {
                eqIdx = Integer.valueOf(Integer.parseInt(eq.group(1)));
            } catch (NumberFormatException ignored) {
                eqIdx = Integer.valueOf(0);
            }
            main = EQ_PATTERN.matcher(main).replaceAll("").trim();
        }
        if (main.isEmpty()) main = "body";
        Elements accum = new Elements();
        for (int r = 0; r < roots.size(); r++) {
            Element root = roots.get(r);
            Elements found;
            try {
                found = root.select(main);
            } catch (Exception ignored) {
                continue;
            }
            if (eqIdx != null && !found.isEmpty()) {
                int idx = eqIdx.intValue() < 0 ? found.size() + eqIdx.intValue() : eqIdx.intValue();
                if (idx >= 0 && idx < found.size()) accum.add(found.get(idx));
            } else {
                accum.addAll(found);
            }
        }
        if (parts.length > 1) {
            Elements cloned = new Elements();
            for (int i = 0; i < accum.size(); i++) {
                Element c = accum.get(i).clone();
                for (int p = 1; p < parts.length; p++) {
                    String ex = parts[p].trim();
                    if (ex.isEmpty()) continue;
                    try {
                        c.select(ex).remove();
                    } catch (Exception ignored) {
                    }
                }
                cloned.add(c);
            }
            accum = cloned;
        }
        return accum;
    }

    private static List<Element> select(String html, String rule, boolean listEval) {
        Document doc = parseDoc(html);
        if (doc == null || rule == null || rule.trim().isEmpty()) return Collections.emptyList();
        String jq = parseHikerToJq(rule, listEval);
        if (jq.isEmpty()) return Collections.emptyList();
        List<Element> roots = Collections.<Element>singletonList(doc);
        String[] steps = jq.split("\\s+");
        for (int i = 0; i < steps.length; i++) {
            roots = new ArrayList<Element>(selectStep(roots, steps[i]));
            if (roots.isEmpty()) return roots;
        }
        return roots;
    }

    /** `_pdfa(html, rule)`：命中节点 outerHTML 数组 JSON 串；空命中 '[]' */
    public static String parseDomForArray(String html, String rule) {
        List<Element> list = select(html, rule, true);
        StringBuilder sb = new StringBuilder("[");
        for (int i = 0; i < list.size(); i++) {
            if (i > 0) sb.append(',');
            sb.append(escapeJson(list.get(i).outerHtml()));
        }
        return sb.append(']').toString();
    }

    /** `_pdfl(html, listRule, titleRule, urlRule, base)`：每项「标题$链接」的 JSON 串 */
    public static String parseDomForUrlList(String html, String listRule, String titleRule,
                                            String urlRule, String base) {
        List<Element> list = select(html, listRule, true);
        StringBuilder sb = new StringBuilder("[");
        for (int i = 0; i < list.size(); i++) {
            String outer = list.get(i).outerHtml();
            String title = parseDomForUrl(outer, titleRule, "").trim();
            String url = parseDomForUrl(outer, urlRule, base);
            if (i > 0) sb.append(',');
            sb.append(escapeJson(title + "$" + url));
        }
        return sb.append(']').toString();
    }

    /** `_pdfh(html, rule)` / `_pd(html, rule, base)`：单值求值（文本 / HTML / 属性） */
    public static String parseDomForUrl(String html, String rule, String base) {
        List<Element> list = select(html, rule, false);
        if (list.isEmpty()) return "";
        Element el = list.get(0);
        String[] segs = (rule == null ? "" : rule).split("&&", -1);
        String lastSeg = segs[segs.length - 1].trim();
        return extractValue(lastSeg, el, base == null ? "" : base);
    }

    private static String extractValue(String seg, Element el, String base) {
        if (seg.isEmpty()) return el.text();
        String[] bang = seg.split("!", -1);
        String head = bang[0].trim();
        boolean urlJoin = false;
        if (head.toLowerCase(Locale.ROOT).endsWith("urljoin")) {
            urlJoin = true;
            head = head.substring(0, head.length() - 7).trim();
        }
        String value;
        String matchedAttr = null;
        if ("Text".equals(head) || head.startsWith("Text ")) {
            value = el.text();
        } else if ("Html".equals(head) || head.startsWith("Html ")) {
            value = el.html();
        } else if ("Attr".equals(head) || head.startsWith("Attr")) {
            matchedAttr = head.length() > 4 ? head.substring(4).trim() : "";
            value = matchedAttr.isEmpty() ? "" : el.attr(matchedAttr);
        } else {
            Matcher am = ATTR_SELECTOR.matcher(head);
            if (am.find()) {
                matchedAttr = am.group(1);
                value = el.attr(matchedAttr);
            } else {
                value = el.text();
            }
        }
        if (urlJoin && !value.isEmpty() && !base.isEmpty() && !SCHEME.matcher(value).find()) {
            value = HikerSelector.joinUrl(base, value);
        }
        if (bang.length > 1) {
            for (int i = 1; i < bang.length; i++) {
                String rm = bang[i].trim();
                if (!rm.isEmpty()) value = value.replace(rm, "");
            }
        }
        if (base != null && !base.isEmpty() && !value.isEmpty()
            && (urlJoin || isUrlAttr(matchedAttr))
            && !SCHEME.matcher(value).find()
            && !value.startsWith("$")) {
            value = HikerSelector.joinUrl(base, value);
        }
        return value;
    }

    private static boolean isUrlAttr(String attr) {
        return attr != null && !attr.isEmpty() && URLJOIN_ATTR.matcher(attr).find();
    }

    /** 返回带包围双引号的合法 JSON 字符串（供 _pdfa / _pdfl 的 JSON.parse 使用） */
    private static String escapeJson(String s) {
        if (s == null) return "\"\"";
        StringBuilder sb = new StringBuilder(s.length() + 16);
        sb.append('"');
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            switch (c) {
                case '"': sb.append("\\\""); break;
                case '\\': sb.append("\\\\"); break;
                case '\n': sb.append("\\n"); break;
                case '\r': sb.append("\\r"); break;
                case '\t': sb.append("\\t"); break;
                case '\b': sb.append("\\b"); break;
                case '\f': sb.append("\\f"); break;
                default:
                    if (c < 0x20) sb.append(String.format("\\u%04x", (int) c));
                    else sb.append(c);
            }
        }
        return sb.append('"').toString();
    }
}
