package hiker;

import org.jsoup.Jsoup;
import org.jsoup.nodes.Document;
import org.jsoup.nodes.Element;
import org.jsoup.select.Elements;

import java.net.MalformedURLException;
import java.net.URL;
import java.util.ArrayList;
import java.util.List;

/**
 * C5: Hiker CommonParser 选择器语义的纯 JVM 移植（jsoup 1.9.2）。
 *
 * 完整保留海阔的选择器语法，而非 TVBox pdfh 简化子集：
 * - `&&` 链式定位、`--` 剔除元素、`||` 或规则、`,n` / `,start:end` 索引切片
 * - `Text` / `Html` / `Attr<name>` / `AttrNo<base>` / `AttrYes`、`!` 去除子串
 * - `.js:` 后置脚本、`+` / `＋` 文本拼接
 * - `fypage` / `fypage@` / `[firstPage=]` / `fyAll` / `fyclass` / `fyyear` / `fyarea` / `fysort`
 */
public class HikerSelector {
    private static final String[] NORMAL_ATTRS = {"href", "src", "class", "title", "alt"};

    /** 由 HikerRuntime 注入的受限 JS 求值器，禁止选择器直接访问宿主类 */
    public interface JsEval {
        String eval(String js, String input);
    }

    private static boolean isEmpty(String s) {
        return s == null || s.trim().isEmpty();
    }

    /** 取链路中最后一个真实元素；兼容 Text/Attr 等直接作用在父元素上的终止规则 */
    public static Element getTrueElement(String rule, Element element) {
        if (element == null || rule == null) return element;
        String r = rule.trim();
        if (r.startsWith("Text") || r.startsWith("Attr")) return element;
        for (String attr : NORMAL_ATTRS) {
            if (attr.equals(r)) return element;
        }
        // 剔除元素
        String[] minus = r.split("--", -1);
        if (minus.length > 1) {
            Element e = getTrueElement(minus[0], element);
            String html = e.outerHtml();
            for (int i = 1; i < minus.length; i++) {
                String rm = getTrueElement(minus[i], e).outerHtml();
                html = html.replace(rm, "");
                e = Jsoup.parse(html);
            }
            return e;
        }
        // 或规则
        String[] ors = r.split("\\|\\|", -1);
        if (ors.length > 1) {
            for (String or : ors) {
                try {
                    Element e = getTrueElement(or, element);
                    if (e != null) return e;
                } catch (Exception ignored) {
                }
            }
            return element;
        }
        String[] idx = r.split(",", -1);
        if (idx.length > 1 && idx[1].trim().matches("-?\\d+")) {
            Elements es = element.select(idx[0]);
            int n = Integer.parseInt(idx[1].trim());
            if (es.isEmpty()) return element;
            int pos = n < 0 ? es.size() + n : n;
            if (pos < 0 || pos >= es.size()) return element;
            return es.get(pos);
        }
        Element first = element.select(r).first();
        return first == null ? element : first;
    }

    /** 列表选择器：支持 `||` 合并与 `,start:end` / `,n` 切片 */
    public static Elements selectElements(Element element, String rule) {
        Elements res = new Elements();
        if (element == null || isEmpty(rule)) return res;
        String[] ors = rule.split("\\|\\|", -1);
        for (String or : ors) {
            try {
                res.addAll(selectElementsWithoutOr(element, or));
            } catch (Exception ignored) {
            }
        }
        return res;
    }

    private static Elements selectElementsWithoutOr(Element element, String rule) {
        // 规则常以 `body&&a` 形式写相对选择器；当传入 root 已是 DOM 片段（无 body 子元素）时，
        // 把 body 视为当前 root 本身，避免片段内查找 `body&&a` 恒为空。
        if ("body".equalsIgnoreCase(rule.trim())) {
            Elements bodies = element.select("body");
            if (bodies.isEmpty()) {
                Elements self = new Elements();
                self.add(element);
                return self;
            }
            return bodies;
        }
        String[] parts = rule.split(",", -1);
        if (parts.length <= 1) return element.select(rule);
        String[] range = parts[1].split(":", -1);
        if (range.length < 2) {
            // 单索引 `,n` 在 getTrueElement 处理；列表里当普通 CSS 逗号处理
            return element.select(rule);
        }
        int start = 0;
        int end = 0;
        if (!isEmpty(range[0])) {
            try { start = Integer.parseInt(range[0].trim()); } catch (NumberFormatException ignored) {}
        }
        if (!isEmpty(range[1])) {
            try { end = Integer.parseInt(range[1].trim()); } catch (NumberFormatException ignored) {}
        }
        Elements all = element.select(parts[0]);
        if (end > all.size()) end = all.size();
        if (end <= 0) end = all.size() + end;
        if (start < 0) start = 0;
        if (end > all.size()) end = all.size();
        Elements out = new Elements();
        for (int i = start; i < end; i++) out.add(all.get(i));
        return out;
    }

    public static String getTextByRule(Element element, String rule, JsEval jsEval) {
        if (isEmpty(rule) || "*".equals(rule)) return "";
        // 与海阔一致：含 .js: 时只用全角 ＋ 拼接，避免把 JS 表达式里的 + 拆开
        if (rule.contains(".js:") || rule.contains("＋")) {
            return getAndTextByRule(element, rule, "＋", jsEval);
        }
        return getAndTextByRule(element, rule, "\\+", jsEval);
    }

    private static String getAndTextByRule(Element element, String rule, String fs, JsEval jsEval) {
        String[] parts = rule.split(fs, -1);
        StringBuilder sb = new StringBuilder();
        for (String raw : parts) {
            String s = raw.trim();
            if (s.length() >= 2 && ((s.startsWith("'") && s.endsWith("'"))
                || (s.startsWith("\"") && s.endsWith("\"")))) {
                sb.append(s.substring(1, s.length() - 1).replace("\\n", "\n"));
            } else {
                sb.append(getContentWithoutAnd(element, s, jsEval));
            }
        }
        return sb.toString();
    }

    private static String getContentWithoutAnd(Element element, String rule, JsEval jsEval) {
        if (isEmpty(rule)) return "";
        String[] chain = rule.split("&&", -1);
        Element e = chain.length == 1 ? element : getTrueElement(chain[0], element);
        for (int i = 1; i < chain.length - 1; i++) {
            e = getTrueElement(chain[i], e);
        }
        return getText(e, chain[chain.length - 1], jsEval);
    }

    public static String getText(Element element, String lastRule, JsEval jsEval) {
        if (element == null || isEmpty(lastRule) || "*".equals(lastRule)) return "";
        String[] ors = lastRule.split("\\|\\|", -1);
        if (ors.length > 1) {
            for (String or : ors) {
                try {
                    String t = getTextWithoutOr(element, or, jsEval);
                    if (!isEmpty(t)) return t;
                } catch (Exception ignored) {
                }
            }
        }
        return getTextWithoutOr(element, lastRule, jsEval);
    }

    private static String getTextWithoutOr(Element element, String lastRule, JsEval jsEval) {
        String js = "";
        String[] ss = lastRule.split("\\.js:", -1);
        if (ss.length > 1) {
            lastRule = ss[0];
            js = join(ss, 1, ".js:");
        }
        String[] rules = lastRule.split("!", -1);
        String text;
        if (rules.length > 1) {
            text = rawText(element, rules[0]);
            if (!"Html".equals(rules[0])) text = text.replace("\n", " ");
            for (int i = 1; i < rules.length; i++) {
                text = text.replace(rules[i], "");
            }
        } else {
            text = rawText(element, lastRule);
            if (!"Html".equals(lastRule)) text = text.replace("\n", " ");
        }
        if (!isEmpty(js) && jsEval != null) {
            try { text = jsEval.eval(js, text); } catch (Exception ignored) {}
        }
        return text;
    }

    private static String rawText(Element e, String rule) {
        if ("Text".equals(rule)) return e.text();
        if ("Html".equals(rule)) return e.html();
        if (rule.contains("Attr")) return e.attr(rule.replace("Attr", "").trim());
        return e.attr(rule.trim());
    }

    public static String getUrlByRule(String baseUrl, Element element, String rule, JsEval jsEval) {
        if (isEmpty(rule)) return "";
        if ("*".equals(rule)) return baseUrl;
        String[] chain = rule.split("&&", -1);
        Element e = chain.length == 1 ? element : getTrueElement(chain[0], element);
        for (int i = 1; i < chain.length - 1; i++) {
            e = getTrueElement(chain[i], e);
        }
        return getUrl(e, chain[chain.length - 1], baseUrl, jsEval);
    }

    public static String getUrl(Element element, String lastRule, String lastUrl, JsEval jsEval) {
        if (element == null || isEmpty(lastRule) || "*".equals(lastRule)) return "";
        String[] ors = lastRule.split("\\|\\|", -1);
        if (ors.length > 1) {
            for (String or : ors) {
                try {
                    String u = getUrlWithoutOr(element, or, lastUrl, jsEval);
                    if (!isEmpty(u)) return u;
                } catch (Exception ignored) {
                }
            }
        }
        return getUrlWithoutOr(element, lastRule, lastUrl, jsEval);
    }

    private static String getUrlWithoutOr(Element e, String lastRule, String lastUrl, JsEval jsEval) {
        String js = "";
        String[] ss = lastRule.split("\\.js:", -1);
        if (ss.length > 1) {
            lastRule = ss[0];
            js = join(ss, 1, ".js:");
        }
        String url;
        if (lastRule.startsWith("Text")) {
            url = e.text();
        } else if ("Html".equals(lastRule)) {
            url = e.html();
        } else if (lastRule.startsWith("AttrNo")) {
            return joinUrl(lastUrl, e.attr(lastRule.substring("AttrNo".length()).trim()));
        } else if (lastRule.startsWith("AttrYes")) {
            url = e.attr(lastRule.substring("AttrYes".length()).trim());
        } else if (lastRule.startsWith("Attr")) {
            url = e.attr(lastRule.substring("Attr".length()).trim());
        } else {
            url = e.attr(lastRule.trim());
        }
        if (isEmpty(js)) {
            if (!"Html".equals(lastRule)) url = url.replaceAll("\\s+", "");
        } else if (jsEval != null) {
            try {
                url = jsEval.eval(js, url);
                String t = url == null ? "" : url.trim().toLowerCase();
                if (t.startsWith("http") || t.startsWith("x5://")) return url.trim();
            } catch (Exception ignored) {
                if (!"Html".equals(lastRule)) url = url.replaceAll("\\s+", "");
            }
        }
        if (isEmpty(url) || "Html".equals(lastRule)) return url;
        if (url.startsWith("http://") || url.startsWith("https://")) return url;
        if (url.startsWith("//")) return "https:" + url;
        if (url.startsWith("magnet:") || url.startsWith("thunder:") || url.startsWith("ftp://")
            || url.startsWith("ed2k:") || url.startsWith("hiker://")) return url;
        if (url.startsWith("/") || url.startsWith("./") || url.startsWith("../") || url.startsWith("?")) {
            return joinUrl(lastUrl, url);
        }
        String[] dollars = url.split("\\$", -1);
        if (dollars.length > 1 && dollars[1].startsWith("http")) return dollars[1];
        if (url.contains("url(")) {
            String[] u2 = url.split("url\\(", -1);
            if (u2.length > 1 && u2[1].startsWith("http")) return u2[1].split("\\)")[0];
        }
        return joinUrl(lastUrl, url);
    }

    public static String joinUrl(String parent, String child) {
        if (isEmpty(parent)) return child;
        try {
            return new URL(new URL(parent), child).toExternalForm();
        } catch (MalformedURLException e) {
            return child;
        }
    }

    public static String parseDomForUrl(String html, String rule, String movieUrl, JsEval jsEval) {
        Document doc = Jsoup.parse(html);
        String[] chain = rule.split("&&", -1);
        Element e = chain.length == 1 ? doc : getTrueElement(chain[0], doc);
        for (int i = 1; i < chain.length - 1; i++) e = getTrueElement(chain[i], e);
        return getUrl(e, chain[chain.length - 1], movieUrl, jsEval);
    }

    public static List<String> parseDomForList(String html, String rule) {
        List<String> out = new ArrayList<String>();
        Document doc = Jsoup.parse(html);
        String[] chain = rule.split("&&", -1);
        Element e = chain.length == 1 ? doc : getTrueElement(chain[0], doc);
        for (int i = 1; i < chain.length - 1; i++) e = getTrueElement(chain[i], e);
        Elements es = selectElements(e, chain[chain.length - 1]);
        for (Element item : es) out.add(item.outerHtml());
        return out;
    }

    public static List<String> parseDomForHtmlList(String html, String listRule, String urlRule, JsEval jsEval) {
        List<String> out = new ArrayList<String>();
        Document doc = Jsoup.parse(html);
        String[] chain = listRule.split("&&", -1);
        Element e = chain.length == 1 ? doc : getTrueElement(chain[0], doc);
        for (int i = 1; i < chain.length - 1; i++) e = getTrueElement(chain[i], e);
        Elements es = selectElements(e, chain[chain.length - 1]);
        String[] uChain = urlRule.split("&&", -1);
        for (Element item : es) {
            Element target = uChain.length == 1 ? item : getTrueElement(uChain[0], item);
            for (int i = 1; i < uChain.length - 1; i++) target = getTrueElement(uChain[i], target);
            out.add(getUrl(target, uChain[uChain.length - 1], "", jsEval));
        }
        return out;
    }

    /** 分页 URL 展开：fypage / fypage@-1@*2@/fyclass / [firstPage=...] / fyAll / fyclass... */
    public static String parsePageClassUrl(String urlWithUa, int page, String classUrl,
                                           String yearUrl, String areaUrl, String sortUrl, String firstHeader) {
        if (isEmpty(urlWithUa)) return urlWithUa;
        String[] all = urlWithUa.split(";", -1);
        String[] firstParts = all[0].split("\\[firstPage=", -1);
        String url;
        if (page == 1 && firstParts.length > 1) {
            url = firstParts[1].split("\\]")[0];
        } else if (firstParts[0].contains("fypage@")) {
            String[] seg = firstParts[0].split("fypage@", -1);
            String[] ops = seg[1].split("@", -1);
            int p = page;
            for (int i = 0; i < ops.length - 1; i++) {
                String op = ops[i];
                if (op.length() < 2) continue;
                int v;
                try { v = Integer.parseInt(op.substring(1)); } catch (NumberFormatException ex) { continue; }
                if (op.startsWith("-")) p -= v;
                else if (op.startsWith("+")) p += v;
                else if (op.startsWith("*")) p *= v;
                else if (op.startsWith("/")) p /= Math.max(1, v);
            }
            url = seg[0] + p + ops[ops.length - 1];
        } else {
            url = firstParts[0].replace("fypage", String.valueOf(page));
        }
        if (url.contains("fyAll")) {
            String target = firstHeader == null ? "" : firstHeader;
            if ("area".equals(target)) url = url.replace("fyAll", nullToEmpty(areaUrl));
            else if ("year".equals(target)) url = url.replace("fyAll", nullToEmpty(yearUrl));
            else if ("sort".equals(target)) url = url.replace("fyAll", nullToEmpty(sortUrl));
            else url = url.replace("fyAll", nullToEmpty(classUrl));
        } else {
            url = url.replace("fyclass", nullToEmpty(classUrl))
                .replace("fyyear", nullToEmpty(yearUrl))
                .replace("fyarea", nullToEmpty(areaUrl))
                .replace("fysort", nullToEmpty(sortUrl));
        }
        StringBuilder sb = new StringBuilder(url);
        for (int i = 1; i < all.length; i++) sb.append(";").append(all[i]);
        return sb.toString();
    }

    private static String nullToEmpty(String s) { return s == null ? "" : s; }

    private static String join(String[] parts, int from, String sep) {
        StringBuilder sb = new StringBuilder();
        for (int i = from; i < parts.length; i++) {
            if (i > from) sb.append(sep);
            sb.append(parts[i]);
        }
        return sb.toString();
    }
}
