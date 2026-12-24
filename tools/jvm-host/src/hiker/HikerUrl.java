package hiker;

/**
 * C6/C9: Hiker 链接增强与标签处理。
 *
 * - `url@rule=<详情规则>`、`url@lazyRule=<动态解析规则>` 拆分
 * - `#noLoading#` 等标记清理
 * - 简单音视频/图片识别
 */
public final class HikerUrl {
    private static final String[] TAGS = {
        "#ignoreVideo=true#", "#isVideo=true#", "#ignoreImg=true#", "#immersiveTheme#",
        "#noRecordHistory#", "#noHistory#", "#noLoading#", "#isMusic=true#",
        "#ignoreMusic=true#", "#autoPage#", "#pre#", "#noPre#", "#fullTheme#",
        "#readTheme#", "#gameTheme#", "#noRefresh#", "#background#", "#autoCache#",
        "#cacheOnly#", "#ignoreM3U8#", "#originalSize#", "#memoryPage#",
        "#fastPlayMode#", "#checkMetadata=false#", "#noCookie#", "#m3u8#", "#isM3u8#"
    };
    /** 手册 §21：#concat# 是分段视频分隔符，不是可删除的页面标识 */
    public static final String CONCAT_DELIM = "#concat#";
    private static final java.util.regex.Pattern THREADS_TAG =
        java.util.regex.Pattern.compile("#threads=\\d+#");

    private static final String[] VIDEO_EXTS = {
        ".mp4", ".m3u8", ".flv", ".avi", ".3gp", "mpeg", ".wmv", ".mov", "rmvb", ".dat", ".mkv",
        "qqBFdownload", "mime=video%2F"
    };
    private static final String[] AUDIO_EXTS = {".mp3", ".wav", ".ogg", ".flac", ".m4a"};
    private static final String[] IMAGE_EXTS = {".ico", ".png", ".jpg", ".jpeg", ".gif", ".webp"};

    private HikerUrl() {}

    public static String clearTag(String url) {
        if (url == null || url.isEmpty()) return url;
        if (url.startsWith("x5Play://")) url = url.substring("x5Play://".length());
        for (String tag : TAGS) {
            int i;
            while ((i = url.indexOf(tag)) >= 0) {
                url = url.substring(0, i) + url.substring(i + tag.length());
            }
        }
        url = THREADS_TAG.matcher(url).replaceAll("");
        return url;
    }

    public static final class RuleSplit {
        public String url = "";
        public String rule = "";
        public String lazyRule = "";
    }

    /** 拆分条目链接中的 @rule= 与 @lazyRule=（与海阔 split 顺序一致） */
    public static RuleSplit split(String raw) {
        RuleSplit out = new RuleSplit();
        if (raw == null) return out;
        String baseAndLazy = raw;
        int ri = raw.indexOf("@rule=");
        if (ri >= 0) {
            baseAndLazy = raw.substring(0, ri);
            out.rule = raw.substring(ri + "@rule=".length());
        }
        int li = baseAndLazy.indexOf("@lazyRule=");
        if (li >= 0) {
            out.url = baseAndLazy.substring(0, li);
            out.lazyRule = baseAndLazy.substring(li + "@lazyRule=".length());
        } else {
            out.url = baseAndLazy;
        }
        return out;
    }

    /** 返回链接中 `;...` 后缀（codeAndHeader），无则空串 */
    public static String codeAndHeader(String urlWithUa) {
        if (urlWithUa == null) return "";
        int i = urlWithUa.indexOf(';');
        return i >= 0 ? urlWithUa.substring(i) : "";
    }

    public static String stripHeaders(String url) {
        if (url == null) return "";
        int i = url.indexOf(';');
        return i >= 0 ? url.substring(0, i) : url;
    }

    public static boolean isVideoOrMusic(String url) {
        if (url == null || url.isEmpty()) return false;
        if (url.contains("ignoreVideo=true") || url.contains("ignoreMusic=true")) return false;
        if (url.contains("isVideo=true") || url.contains("isMusic=true")) return true;
        String path = stripHeaders(clearTag(url)).split("\\?")[0];
        for (String ext : VIDEO_EXTS) {
            if (path.contains(ext)) return true;
        }
        for (String ext : AUDIO_EXTS) {
            if (path.contains(ext)) return true;
        }
        return false;
    }

    public static boolean isImage(String url) {
        if (url == null || url.isEmpty()) return false;
        if (url.startsWith("x5Play://") || url.contains("ignoreImg=true")) return false;
        String path = stripHeaders(clearTag(url)).split("\\?")[0];
        for (String ext : IMAGE_EXTS) {
            if (path.toLowerCase(java.util.Locale.ROOT).contains(ext)) return true;
        }
        return false;
    }
}
