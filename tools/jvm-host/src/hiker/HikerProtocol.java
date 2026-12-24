package hiker;

import hiker.model.HikerRuleModel;

import java.util.Locale;

/**
 * C9: Hiker 链接/协议分类与归一化。
 *
 * 覆盖手册 §04 help_link.json 全部 47 条路由：hiker://home|bookmark|js|download|history|
 * collection|adUrl|adRule|setting|settingMore|search|empty|webdav|webRule|debug|explore|
 * localMedia|webSearch|page|files|assets|images，http(s)、rule://、海阔视界口令、
 * pics://、javascript:、toast://、input://、select://、confirm://、copy://、editFile://、
 * openFile://、fileSelect://、web://、x5://、x5WebView://、x5Play://、x5Rule://、
 * webRule://、video://、download://、share://、func://。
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
    public static final String CONFIRM = "confirm";
    public static final String COPY = "copy";
    public static final String DOWNLOAD = "download";
    public static final String SHARE = "share";
    public static final String EDITFILE = "editFile";
    public static final String OPENFILE = "openFile";
    public static final String FILESELECT = "fileSelect";
    public static final String RULE = "rule";
    public static final String WEB = "web";
    public static final String X5 = "x5";
    public static final String X5PLAY = "x5Play";
    public static final String WEBRULE = "webRule";
    public static final String X5RULE = "x5Rule";
    public static final String HIKER_APP = "hikerApp";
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
        if (lower.startsWith("rule://") || lower.startsWith("海阔视界")) return RULE;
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
            if (lowerHead.equals("webrule")) return WEBRULE;
            if (lowerHead.equals("bookmark") || lowerHead.equals("js") || lowerHead.equals("download")
                || lowerHead.equals("history") || lowerHead.equals("collection")
                || lowerHead.equals("adurl") || lowerHead.equals("adrule")
                || lowerHead.equals("setting") || lowerHead.equals("settingmore")
                || lowerHead.equals("webdav") || lowerHead.equals("debug")
                || lowerHead.equals("explore") || lowerHead.equals("localmedia")
                || lowerHead.equals("websearch")) return HIKER_APP;
            return OTHER;
        }
        if (lower.startsWith("file://")) return FILES;
        if (lower.startsWith("video://")) return VIDEO;
        if (lower.startsWith("pics://")) return PICS;
        if (lower.startsWith("toast://")) return TOAST;
        if (lower.startsWith("input://")) return INPUT;
        if (lower.startsWith("select://")) return SELECT;
        if (lower.startsWith("confirm://")) return CONFIRM;
        if (lower.startsWith("copy://")) return COPY;
        if (lower.startsWith("download://")) return DOWNLOAD;
        if (lower.startsWith("share://")) return SHARE;
        if (lower.startsWith("editfile://")) return EDITFILE;
        if (lower.startsWith("openfile://")) return OPENFILE;
        if (lower.startsWith("fileselect://")) return FILESELECT;
        if (lower.startsWith("web://") || lower.startsWith("webview://")) return WEB;
        if (lower.startsWith("x5play://")) return X5PLAY;
        if (lower.startsWith("webrule://")) return WEBRULE;
        if (lower.startsWith("x5rule://")) return X5RULE;
        if (lower.startsWith("x5://") || lower.startsWith("x5webview://")) return X5;
        if (lower.startsWith("func://")) return FUNC;
        if (lower.startsWith("image://")) return IMAGES;
        return OTHER;
    }

    /** 手册 §04：UI/系统动作类路由，绝不可作为播放器播放地址 */
    public static boolean isActionRoute(String url) {
        String c = classify(url);
        return TOAST.equals(c) || INPUT.equals(c) || SELECT.equals(c) || CONFIRM.equals(c)
            || COPY.equals(c) || DOWNLOAD.equals(c) || SHARE.equals(c) || EDITFILE.equals(c)
            || OPENFILE.equals(c) || FILESELECT.equals(c) || FUNC.equals(c)
            || HIKER_APP.equals(c) || RULE.equals(c) || JAVASCRIPT.equals(c);
    }

    /** 手册 §04：网页嗅探/网页组件类路由，需先解析为真实媒体地址 */
    public static boolean isSniffRoute(String url) {
        String c = classify(url);
        return WEBRULE.equals(c) || X5RULE.equals(c) || VIDEO.equals(c)
            || WEB.equals(c) || X5.equals(c);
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
