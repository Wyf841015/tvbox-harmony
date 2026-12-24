package hiker;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/**
 * C2/C3: 单次 JS 执行会话状态（结果、错误、日志、toast、resCode）。
 *
 * 隔离约束：每次解析新建一个 session，不共享跨请求状态；不触碰 Android/TVBox 全局对象。
 */
public class HikerSession {
    public static final String COL_TYPE_VIDEO = "video";

    private final Map<String, String> resCodes = new ConcurrentHashMap<String, String>();
    private final Map<String, Object> rawResults = new ConcurrentHashMap<String, Object>();
    private final Map<String, String> strResults = new ConcurrentHashMap<String, String>();
    private final Map<String, List<Map<String, Object>>> homeResults =
        new ConcurrentHashMap<String, List<Map<String, Object>>>();
    private final Map<String, List<Map<String, Object>>> searchResults =
        new ConcurrentHashMap<String, List<Map<String, Object>>>();

    private volatile Object preResult;
    private volatile Object lastResult;
    private volatile String lastResultType;
    private volatile String error;
    private volatile String pageTitle;
    private volatile String pagePicUrl;
    private volatile boolean refreshRequested;

    private final List<String> logs = Collections.synchronizedList(new ArrayList<String>());
    private final List<String> toasts = Collections.synchronizedList(new ArrayList<String>());
    private static final int MAX_LOGS = 10000;

    /** C7: 会话级变量（getVar/putVar/clearVar，单次执行隔离） */
    private final Map<String, String> vars = new ConcurrentHashMap<String, String>();

    /** C9: 进程级规则变量（getMyVar/putMyVar/clearMyVar，与海阔 JSEngine.varMap 对齐：跨执行保留） */
    private static final int MAX_PROCESS_VARS = 4000;
    private static final Map<String, String> PROCESS_VARS =
        Collections.synchronizedMap(new LinkedHashMap<String, String>(64, 0.75f, true) {
            @Override
            protected boolean removeEldestEntry(Map.Entry<String, String> eldest) {
                return size() > MAX_PROCESS_VARS;
            }
        });

    public static String getProcessVar(String key) {
        return key == null ? null : PROCESS_VARS.get(key);
    }

    public static void putProcessVar(String key, String value) {
        if (key != null && value != null) PROCESS_VARS.put(key, value);
    }

    public static void removeProcessVar(String key) {
        if (key != null) PROCESS_VARS.remove(key);
    }

    /** 清空进程级规则变量（规则删除/重置/测试清理用） */
    public static void clearProcessVars() {
        PROCESS_VARS.clear();
    }

    public static int processVarCount() {
        return PROCESS_VARS.size();
    }

    public boolean isRefreshRequested() {
        return refreshRequested;
    }

    public void setRefreshRequested(boolean refreshRequested) {
        this.refreshRequested = refreshRequested;
    }

    public String getVar(String name) {
        return name == null ? null : vars.get(name);
    }

    public void putVar(String name, String value) {
        if (name != null && value != null) vars.put(name, value);
    }

    public void removeVar(String name) {
        if (name != null) vars.remove(name);
    }

    public String getResCode(String callbackKey) {
        return callbackKey == null ? null : resCodes.get(callbackKey);
    }

    public void putResCode(String callbackKey, String input) {
        if (callbackKey != null) resCodes.put(callbackKey, input == null ? "" : input);
    }

    public void putRawResult(String callbackKey, Object raw, String type) {
        if (callbackKey != null) rawResults.put(callbackKey, raw);
        lastResult = raw;
        lastResultType = type;
    }

    public void putStrResult(String callbackKey, String str) {
        if (callbackKey != null && str != null) strResults.put(callbackKey, str);
        lastResult = str;
        lastResultType = "string";
    }

    public void putPreResult(Object pre) {
        preResult = pre;
    }

    public void putHomeResults(String callbackKey, List<Map<String, Object>> items) {
        if (callbackKey != null) homeResults.put(callbackKey, items);
        lastResult = items;
        lastResultType = "home";
    }

    public void putSearchResults(String callbackKey, List<Map<String, Object>> items) {
        if (callbackKey != null) searchResults.put(callbackKey, items);
        lastResult = items;
        lastResultType = "search";
    }

    public void setError(String msg) {
        if (msg != null && msg.length() > 2000) msg = msg.substring(0, 2000) + "...文本过长被截断";
        error = msg;
    }

    public String getError() {
        return error;
    }

    public boolean hasError() {
        return error != null && !error.isEmpty();
    }

    public Object getPreResult() {
        return preResult;
    }

    public Object getLastResult() {
        return lastResult;
    }

    public String getLastResultType() {
        return lastResultType;
    }

    public String getStrResult() {
        for (String v : strResults.values()) return v;
        return null;
    }

    public List<Map<String, Object>> getHomeResults() {
        for (List<Map<String, Object>> v : homeResults.values()) return v;
        return new ArrayList<Map<String, Object>>();
    }

    public List<Map<String, Object>> getSearchResults() {
        for (List<Map<String, Object>> v : searchResults.values()) return v;
        return new ArrayList<Map<String, Object>>();
    }

    public String getPageTitle() {
        return pageTitle;
    }

    public void setPageTitle(String pageTitle) {
        this.pageTitle = pageTitle;
    }

    public String getPagePicUrl() {
        return pagePicUrl;
    }

    public void setPagePicUrl(String pagePicUrl) {
        this.pagePicUrl = pagePicUrl;
    }

    public void addLog(String log) {
        if (logs.size() >= MAX_LOGS) logs.remove(0);
        logs.add(log);
    }

    public List<String> getLogs() {
        synchronized (logs) {
            return new ArrayList<String>(logs);
        }
    }

    public void addToast(String msg) {
        if (msg != null) toasts.add(msg);
    }

    public List<String> getToasts() {
        synchronized (toasts) {
            return new ArrayList<String>(toasts);
        }
    }

    /**
     * 把 setHomeResult/setSearchResult/setResult 的入参归一化为列表项。
     * 兼容 `{data:[...]}` 与直接数组；字段与海阔 convertToArticleList 对齐。
     */
    @SuppressWarnings("unchecked")
    public static List<Map<String, Object>> normalizeItems(Object res, boolean search) {
        Object data = res;
        if (res instanceof Map) {
            Map<?, ?> m = (Map<?, ?>) res;
            if (m.containsKey("data")) {
                data = m.get("data");
            } else if (m.containsKey("list")) {
                data = m.get("list");
            }
        }
        if (!(data instanceof List)) return null;
        List<Map<String, Object>> out = new ArrayList<Map<String, Object>>();
        for (Object it : (List<Object>) data) {
            if (!(it instanceof Map)) continue;
            Map<String, Object> src = (Map<String, Object>) it;
            Map<String, Object> item = new LinkedHashMap<String, Object>();
            item.put("title", str(src.get("title")));
            item.put("url", str(src.get("url")));
            String pic = firstNonEmpty(src.get("img"), src.get("pic"), src.get("pic_url"));
            item.put("pic", pic);
            item.put("desc", str(src.get("desc")));
            item.put("content", str(src.get("content")));
            item.put("col_type", firstNonEmpty(src.get("col_type"), src.get("type"), COL_TYPE_VIDEO));
            Object extra = src.get("extra");
            if (extra == null || extra instanceof String) {
                item.put("extra", extra);
            } else {
                item.put("extra", String.valueOf(extra));
            }
            if (search) item.put("descMore", str(src.get("desc")));
            out.add(item);
        }
        return out;
    }

    private static String str(Object o) {
        return o == null ? "" : String.valueOf(o);
    }

    private static String firstNonEmpty(Object... vals) {
        for (Object v : vals) {
            if (v != null && !String.valueOf(v).isEmpty()) return String.valueOf(v);
        }
        return "";
    }
}
