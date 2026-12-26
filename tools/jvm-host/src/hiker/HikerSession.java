package hiker;

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;

import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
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
    private volatile int preLine;

    public int getPreLine() { return preLine; }
    public void setPreLine(int n) { this.preLine = n > 0 ? n : 0; }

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

    /** 官方 _globalMap：作用域对象上的进程级共享 Map（plugin.js globalMap0 的后端） */
    private static final int MAX_GLOBAL_MAP = 4000;
    private static final Map<String, Object> GLOBAL_MAP =
        Collections.synchronizedMap(new LinkedHashMap<String, Object>(64, 0.75f, true) {
            @Override
            protected boolean removeEldestEntry(Map.Entry<String, Object> eldest) {
                return size() > MAX_GLOBAL_MAP;
            }
        });

    public static boolean globalMapContains(String key) {
        return key != null && GLOBAL_MAP.containsKey(key);
    }

    public static Object globalMapGet(String key) {
        return key == null ? null : GLOBAL_MAP.get(key);
    }

    public static void globalMapPut(String key, Object value) {
        if (key != null && value != null) GLOBAL_MAP.put(key, value);
    }

    public static Object globalMapRemove(String key) {
        return key == null ? null : GLOBAL_MAP.remove(key);
    }

    public static void clearGlobalMap() {
        GLOBAL_MAP.clear();
    }

    /** 快照与恢复进程级变量（宿主探测规则内 UI 筛选时避免污染首页状态，不暴露给规则 JS） */
    public static Map<String, String> snapshotProcessVars() {
        synchronized (PROCESS_VARS) {
            return new LinkedHashMap<String, String>(PROCESS_VARS);
        }
    }

    public static void restoreProcessVars(Map<String, String> snapshot) {
        if (snapshot == null) return;
        synchronized (PROCESS_VARS) {
            PROCESS_VARS.clear();
            PROCESS_VARS.putAll(snapshot);
        }
    }

    /** 列出当前规则的进程级变量名（去掉 ruleTitle@ 前缀），对齐手册 listMyVarKeys */
    public static String listProcessVarKeys(String ruleTitle) {
        String prefix = (ruleTitle == null ? "" : ruleTitle) + "@";
        List<String> keys = new ArrayList<String>();
        synchronized (PROCESS_VARS) {
            for (String k : PROCESS_VARS.keySet()) {
                if (k.startsWith(prefix)) keys.add(k.substring(prefix.length()));
            }
        }
        return LIST_GSON.toJson(keys);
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

    // ---------- C11: 可变结果列表（updateItem/deleteItem/addItemBefore/After/findItem） ----------

    private static final Gson LIST_GSON = new GsonBuilder().disableHtmlEscaping().create();
    private final Object listLock = new Object();
    private final List<Map<String, Object>> rawItems = new ArrayList<Map<String, Object>>();
    private String rawCallbackKey;
    private boolean rawSearch;

    /** 取出 setResult 入参中的原始条目 Map（保留 extra 对象，供列表变更 API 使用） */
    @SuppressWarnings("unchecked")
    public static List<Map<String, Object>> extractRawItems(Object res) {
        Object data = res;
        if (res instanceof Map) {
            Map<?, ?> m = (Map<?, ?>) res;
            if (m.containsKey("data")) data = m.get("data");
            else if (m.containsKey("list")) data = m.get("list");
        }
        List<Map<String, Object>> out = new ArrayList<Map<String, Object>>();
        if (!(data instanceof List)) return out;
        for (Object it : (List<Object>) data) {
            if (it instanceof Map) out.add((Map<String, Object>) it);
        }
        return out;
    }

    /** 保存当前结果列表的原始副本；后续 update/delete/add 都基于它修改并重新归一化 */
    public void putRawList(String callbackKey, List<Map<String, Object>> raw, boolean search) {
        synchronized (listLock) {
            rawItems.clear();
            if (raw != null) rawItems.addAll(raw);
            rawCallbackKey = callbackKey;
            rawSearch = search;
        }
        publishRawList();
    }

    /** 把可变列表重新归一化写回 homeResults / searchResults（与 setResult 行为一致） */
    public void publishRawList() {
        List<Map<String, Object>> snapshot;
        String key;
        boolean search;
        synchronized (listLock) {
            snapshot = new ArrayList<Map<String, Object>>(rawItems);
            key = rawCallbackKey;
            search = rawSearch;
        }
        List<Map<String, Object>> normalized = normalizeItems(snapshot, search);
        if (normalized == null) normalized = new ArrayList<Map<String, Object>>();
        if (search) putSearchResults(key, normalized);
        else putHomeResults(key, normalized);
    }

    @SuppressWarnings("unchecked")
    private static Map<String, Object> castMap(Object o) {
        return o instanceof Map ? (Map<String, Object>) o : null;
    }

    @SuppressWarnings("unchecked")
    public static Map<String, Object> asExtraMap(Object extra) {
        if (extra instanceof Map) return (Map<String, Object>) extra;
        if (extra instanceof String) {
            String s = ((String) extra).trim();
            if (s.startsWith("{") && s.endsWith("}")) {
                String body = s.substring(1, s.length() - 1);
                try {
                    Object parsed = LIST_GSON.fromJson(s, Object.class);
                    if (parsed instanceof Map) return (Map<String, Object>) parsed;
                } catch (Exception ignored) {
                }
                // 兼容 normalizeItems 对 Map 做的 String.valueOf 结果：{k=v, cls=x, nativeView={kind=..., item={...}}}
                return parseMapString(body);
            }
        }
        return null;
    }

    /** 解析 Map.toString() 形式的嵌套键值，供 normalizeItems 后的 extra 提取元信息 */
    private static Map<String, Object> parseMapString(String body) {
        Map<String, Object> out = new LinkedHashMap<String, Object>();
        int depth = 0;
        int start = 0;
        for (int i = 0; i <= body.length(); i++) {
            char c = i < body.length() ? body.charAt(i) : ',';
            if (c == '{' || c == '[') depth++;
            else if (c == '}' || c == ']') depth--;
            if (depth == 0 && c == ',') {
                String pair = body.substring(start, i).trim();
                int eq = pair.indexOf('=');
                if (eq > 0) {
                    String k = pair.substring(0, eq).trim();
                    String v = pair.substring(eq + 1).trim();
                    out.put(k, parseValueString(v));
                }
                start = i + 1;
            }
        }
        return out;
    }

    private static Object parseValueString(String v) {
        if (v.startsWith("{") && v.endsWith("}")) {
            return parseMapString(v.substring(1, v.length() - 1));
        }
        if (v.startsWith("[") && v.endsWith("]")) {
            String body = v.substring(1, v.length() - 1).trim();
            List<Object> list = new ArrayList<Object>();
            if (!body.isEmpty()) {
                for (String part : body.split(",")) list.add(parseValueString(part.trim()));
            }
            return list;
        }
        return v;
    }

    public static String itemId(Map<String, Object> item) {
        if (item == null) return null;
        Map<String, Object> ex = asExtraMap(item.get("extra"));
        if (ex == null) return null;
        Object id = ex.get("id");
        return id == null ? null : String.valueOf(id);
    }

    public static String itemCls(Map<String, Object> item) {
        if (item == null) return "";
        Map<String, Object> ex = asExtraMap(item.get("extra"));
        if (ex == null) return "";
        Object cls = ex.get("cls");
        return cls == null ? "" : String.valueOf(cls);
    }

    /** cls 支持空格分隔多值；查询值与条目 cls 任一 token 相同即命中（与海阔 findItemsByCls 一致） */
    private static boolean clsMatches(String itemCls, String query) {
        if (itemCls == null || itemCls.trim().isEmpty() || query == null || query.trim().isEmpty()) return false;
        Set<String> have = new HashSet<String>();
        for (String s : itemCls.trim().split("\\s+")) if (!s.isEmpty()) have.add(s);
        for (String s : query.trim().split("\\s+")) {
            if (!s.isEmpty() && have.contains(s)) return true;
        }
        return false;
    }

    private static void applyPatch(Map<String, Object> target, Map<String, Object> patch, String id) {
        List<Map.Entry<String, Object>> entries = new ArrayList<Map.Entry<String, Object>>(patch.entrySet());
        for (Map.Entry<String, Object> e : entries) {
            String k = e.getKey();
            Object v = e.getValue();
            if (k == null || v == null) continue;
            if ("img".equals(k) || "pic".equals(k) || "pic_url".equals(k)) {
                target.remove("img");
                target.remove("pic_url");
                target.put("pic", v);
            } else if ("type".equals(k) || "col_type".equals(k)) {
                target.remove("type");
                target.put("col_type", v);
            } else if ("extra".equals(k)) {
                Map<String, Object> ex = asExtraMap(v);
                if (ex != null) {
                    Map<String, Object> copy = new LinkedHashMap<String, Object>(ex);
                    Object oldId = copy.get("id");
                    if (oldId == null || String.valueOf(oldId).isEmpty()) copy.put("id", id);
                    target.put("extra", copy);
                } else if (v instanceof String) {
                    target.put("extra", v);
                }
            } else {
                target.put(k, v);
            }
        }
    }

    /** updateItem(id, item) 或 updateItem(item)：同一列表中重复 ID 只更新第一个 */
    public boolean updateItem(Object idOrItem, Object patchObj) {
        String id;
        Map<String, Object> patch;
        if (idOrItem instanceof Map) {
            patch = castMap(idOrItem);
            id = itemId(patch);
        } else {
            if (idOrItem == null) return false;
            id = String.valueOf(idOrItem);
            patch = castMap(patchObj);
        }
        if (id == null || id.isEmpty() || patch == null) return false;
        boolean changed = false;
        synchronized (listLock) {
            for (Map<String, Object> it : rawItems) {
                if (!id.equals(itemId(it))) continue;
                applyPatch(it, patch, id);
                changed = true;
                break;
            }
        }
        if (changed) publishRawList();
        return changed;
    }

    /** deleteItem('id') / deleteItem(['id1','id2']) */
    public int deleteItem(Object idsObj) {
        Set<String> ids = new HashSet<String>();
        if (idsObj instanceof String) {
            ids.add((String) idsObj);
        } else if (idsObj instanceof List) {
            for (Object o : (List<?>) idsObj) if (o != null) ids.add(String.valueOf(o));
        } else if (idsObj instanceof Map) {
            String id = itemId(castMap(idsObj));
            if (id != null) ids.add(id);
        }
        if (ids.isEmpty()) return 0;
        int removed = 0;
        synchronized (listLock) {
            Iterator<Map<String, Object>> it = rawItems.iterator();
            while (it.hasNext()) {
                String id = itemId(it.next());
                if (id != null && ids.contains(id)) {
                    it.remove();
                    removed++;
                }
            }
        }
        if (removed > 0) publishRawList();
        return removed;
    }

    /** deleteItemByCls('cls')：删除 extra.cls 命中（空格分隔任一 token 相同）的所有条目 */
    public int deleteItemByCls(String cls) {
        if (cls == null || cls.trim().isEmpty()) return 0;
        int removed = 0;
        synchronized (listLock) {
            Iterator<Map<String, Object>> it = rawItems.iterator();
            while (it.hasNext()) {
                if (clsMatches(itemCls(it.next()), cls)) {
                    it.remove();
                    removed++;
                }
            }
        }
        if (removed > 0) publishRawList();
        return removed;
    }

    @SuppressWarnings("unchecked")
    private static List<Map<String, Object>> castItems(Object itemsObj) {
        List<Map<String, Object>> out = new ArrayList<Map<String, Object>>();
        if (itemsObj instanceof Map) {
            out.add((Map<String, Object>) itemsObj);
        } else if (itemsObj instanceof List) {
            for (Object o : (List<?>) itemsObj) {
                if (o instanceof Map) out.add((Map<String, Object>) o);
            }
        }
        return out;
    }

    /** addItemAfter/Before(anchorId, item|[items])；锚点不存在时追加到末尾（避免内容丢失） */
    public int addItem(String anchorId, Object itemsObj, boolean after) {
        List<Map<String, Object>> add = castItems(itemsObj);
        if (add.isEmpty()) return 0;
        synchronized (listLock) {
            int idx = -1;
            if (anchorId != null && !anchorId.isEmpty()) {
                for (int i = 0; i < rawItems.size(); i++) {
                    if (anchorId.equals(itemId(rawItems.get(i)))) {
                        idx = i;
                        break;
                    }
                }
            }
            int insertAt = idx >= 0 ? (after ? idx + 1 : idx) : rawItems.size();
            rawItems.addAll(insertAt, add);
        }
        publishRawList();
        return add.size();
    }

    /** addItem(item|[items]) / addItems(item|[items])：追加到末尾 */
    public int appendItems(Object itemsObj) {
        List<Map<String, Object>> add = castItems(itemsObj);
        if (add.isEmpty()) return 0;
        synchronized (listLock) {
            rawItems.addAll(add);
        }
        publishRawList();
        return add.size();
    }

    public Map<String, Object> findItem(String id) {
        if (id == null || id.isEmpty()) return null;
        synchronized (listLock) {
            for (Map<String, Object> it : rawItems) {
                if (id.equals(itemId(it))) return new LinkedHashMap<String, Object>(it);
            }
        }
        return null;
    }

    public List<Map<String, Object>> findItemsByCls(String cls) {
        List<Map<String, Object>> out = new ArrayList<Map<String, Object>>();
        if (cls == null || cls.trim().isEmpty()) return out;
        synchronized (listLock) {
            for (Map<String, Object> it : rawItems) {
                if (clsMatches(itemCls(it), cls)) out.add(new LinkedHashMap<String, Object>(it));
            }
        }
        return out;
    }
}
