package hiker;

import hiker.model.HikerRuleModel;

import java.util.Locale;

/**
 * C9: Hiker 链接/协议分类与归一化。
 *
 * 覆盖：hiker://empty|home|search|page|files|assets|images、http(s)、video://、pics://、
 * toast://、input://、select://、web://、x5://、x5Play://、func://、javascript:。
 *
 * 仅做纯字符串解析，不访问网络/文件；供 HikerRule（C11）与宿主路由使用。
 */
public final class HikerProtocol {
    public static final String EMPTY = "empty";
    public static final String HOME = "home";
    public static final String SEARCH = "search";
    public static final String PAGE = "page";
    public static final String FILES = "files";
    public static final String ASSETS = "assets";
    public static final String IMAGES = "images";
    public static final String HTTP = "http";
    public static final String VIDEO = "video";
    public static final String PICS = "pics";
    public static final String TOAST = "toast";
    public static final String INPUT = "input";
    public static final String SELECT = "select";
    public static final String WEB = "web";
    public static final String X5 = "x5";
    public static final String X5PLAY = "x5Play";
    public static final String FUNC = "func";
    public static final String JAVASCRIPT = "javascript";
    public static final String OTHER = "other";

    private HikerProtocol() {}

    /** 分类链接协议（忽略标签与前后空白） */
    public static String classify(String rawUrl) {
        if (rawUrl == null) return OTHER;
        String url = rawUrl.trim();
        if (url.isEmpty()) return OTHER;
        String lower = url.toLowerCase(Locale.ROOT);
        if (lower.startsWith("javascript:")) return JAVASCRIPT;
        if (lower.startsWith("http://") || lower.startsWith("https://")) return HTTP;
        if (lower.startsWith("hiker://")) {
            String rest = url.substring("hiker://".length());
            String head = rest.split("[#?;]", 2)[0];
            String lowerHead = head.toLowerCase(Locale.ROOT);
            if (lowerHead.startsWith("empty")) return EMPTY;
            if (lowerHead.startsWith("home")) return HOME;
            if (lowerHead.startsWith("search")) return SEARCH;
            if (lowerHead.startsWith("page/")) return PAGE;
            if (lowerHead.startsWith("files/") || lowerHead.equals("files")) return FILES;
            if (lowerHead.startsWith("assets/")) return ASSETS;
            if (lowerHead.startsWith("images/") || lowerHead.startsWith("image/")) return IMAGES;
            return OTHER;
        }
        if (lower.startsWith("file://")) return FILES;
        if (lower.startsWith("video://")) return VIDEO;
        if (lower.startsWith("pics://")) return PICS;
        if (lower.startsWith("toast://")) return TOAST;
        if (lower.startsWith("input://")) return INPUT;
        if (lower.startsWith("select://")) return SELECT;
        if (lower.startsWith("web://") || lower.startsWith("webview://")) return WEB;
        if (lower.startsWith("x5play://")) return X5PLAY;
        if (lower.startsWith("x5://") || lower.startsWith("x5webview://")) return X5;
        if (lower.startsWith("func://")) return FUNC;
        if (lower.startsWith("image://")) return IMAGES;
        return OTHER;
    }

    /** 去掉协议前缀后的内容（如 toast://xxx -> xxx、hiker://page/xx -> xx） */
    public static String payload(String rawUrl) {
        if (rawUrl == null) return "";
        String url = rawUrl.trim();
        int idx = url.indexOf("://");
        if (idx >= 0) return url.substring(idx + 3);
        if (url.toLowerCase(Locale.ROOT).startsWith("javascript:")) {
            return url.substring("javascript:".length());
        }
        return url;
    }

    public static boolean isHiker(String url) {
        return url != null && url.trim().toLowerCase(Locale.ROOT).startsWith("hiker://");
    }

    public static boolean isHttp(String url) {
        String c = classify(url);
        return HTTP.equals(c);
    }

    /** 归一化：清理 #标签#、剥离 x5Play:// 前缀 */
    public static String normalize(String rawUrl) {
        return HikerUrl.clearTag(rawUrl);
    }

    /** 是否需要在宿主层特殊处理（非普通 http 直链） */
    public static boolean isSpecial(String url) {
        String c = classify(url);
        return !HTTP.equals(c) && !OTHER.equals(c);
    }

    /**
     * 解析规则级虚拟链接对应的真实地址：
     * - hiker://home -> 规则 url
     * - hiker://search -> 规则 search_url
     * - hiker://empty -> ""
     * - hiker://page/xxx?url=... -> url 参数
     * - 其余原样返回
     */
    public static String resolve(String rawUrl, String ruleJson) {
        String c = classify(rawUrl);
        String url = rawUrl == null ? "" : rawUrl.trim();
        if (EMPTY.equals(c)) return "";
        if (HOME.equals(c) || SEARCH.equals(c)) {
            try {
                HikerRuleModel m = new HikerRuleModel(ruleJson);
                String r = HOME.equals(c) ? m.getUrl() : m.getSearchUrl();
                return r == null ? "" : r.trim();
            } catch (Exception e) {
                return "";
            }
        }
        if (PAGE.equals(c)) {
            String u = HikerApi.parseParams(url).get("url");
            return u == null ? url : u;
        }
        return url;
    }
}
