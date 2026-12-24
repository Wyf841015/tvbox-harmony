package hiker;

import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import org.mozilla.javascript.Context;
import org.mozilla.javascript.Scriptable;
import org.mozilla.javascript.Undefined;

import java.net.URL;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * C2/C3: Hiker JS API 的 Java 实现（结果回调、错误、resCode、URL/参数辅助、日志）。
 *
 * 由 HikerRuntime 通过单个 JS 函数 `__hiker(name, args...)` 调用，不暴露任何 Java 对象。
 */
public class HikerApi {
    private static final Gson GSON = new GsonBuilder().disableHtmlEscaping().create();
    private final HikerSession session;

    public HikerApi(HikerSession session) {
        this.session = session;
    }

    /** 从 JS 调用进入；args 为原始 Rhino 值 */
    public Object invoke(Context cx, Scriptable scope, Object[] rawArgs) {
        if (rawArgs == null || rawArgs.length == 0) return null;
        String name = String.valueOf(rawArgs[0]);
        Object[] args = new Object[rawArgs.length - 1];
        for (int i = 1; i < rawArgs.length; i++) args[i - 1] = HikerJs.toJava(rawArgs[i]);
        try {
            return call(cx, scope, name, args);
        } catch (Exception e) {
            session.setError("API " + name + " 执行出错：" + e.getMessage());
            return null;
        }
    }

    private Object call(Context cx, Scriptable scope, String name, Object[] a) {
        switch (name) {
            case "setResult":
                doSetResult(arg(a, 0), arg(a, 1), arg(a, 2), arg(a, 3));
                return null;
            case "setHomeResult":
                doSetHomeResult(arg(a, 0), arg(a, 1), arg(a, 2), arg(a, 3));
                return null;
            case "setSearchResult":
                doSetSearchResult(arg(a, 0), arg(a, 1), arg(a, 2), arg(a, 3));
                return null;
            case "setStrResult":
                doSetStrResult(arg(a, 0), arg(a, 1), arg(a, 2));
                return null;
            case "setLastChapterResult":
                doSetStrResult(arg(a, 0), arg(a, 1), arg(a, 2));
                return null;
            case "setPreResult":
                session.putPreResult(arg(a, 0));
                return null;
            case "setError":
                doSetError(arg(a, 0), arg(a, 2));
                return null;
            case "getResCode":
                return strOrNull(session.getResCode(asString(arg(a, 0))));
            case "getUrl":
                return strOrNull(asString(arg(a, 0)));
            case "getParam":
                return doGetParam(cx, scope, arg(a, 0), arg(a, 1), arg(a, 2));
            case "getRule":
                return strOrNull(asString(arg(a, 0)));
            case "getHome":
                return doGetHome(arg(a, 0), arg(a, 1));
            case "log":
                doLog(arg(a, 0), arg(a, 1));
                return null;
            case "toast":
                session.addToast(asString(arg(a, 0)));
                return null;
            case "back":
            case "refresh":
                return null;
            case "fetch":
                return HikerHttp.fetch(asString(arg(a, 0)), asOptions(arg(a, 1)));
            case "request":
                return HikerHttp.request(asString(arg(a, 0)), asOptions(arg(a, 1)));
            case "post":
                return HikerHttp.post(asString(arg(a, 0)), asOptions(arg(a, 1)), false);
            case "postRequest":
                return HikerHttp.post(asString(arg(a, 0)), asOptions(arg(a, 1)), true);
            case "fetchCookie":
                return HikerHttp.fetchCookie(asString(arg(a, 0)), asOptions(arg(a, 1)));
            case "getCookie":
                return HikerHttp.getCookie(asString(arg(a, 0)));
            case "batchFetch":
                return doBatchFetch(arg(a, 0), arg(a, 1));
            // ---- C7: 存储与虚拟文件 ----
            case "getVar":
                return doGetVar(arg(a, 0), arg(a, 1));
            case "putVar":
                doPutVar(arg(a, 0), arg(a, 1));
                return null;
            case "clearVar":
                session.removeVar(asString(arg(a, 0)));
                return null;
            case "getMyVar":
                return doGetMyVar(arg(a, 0), arg(a, 1), arg(a, 2));
            case "putMyVar":
                doPutMyVar(arg(a, 0), arg(a, 1), arg(a, 2));
                return null;
            case "clearMyVar":
                doClearMyVar(arg(a, 0), arg(a, 1));
                return null;
            case "getItem":
                return doGetItem(arg(a, 0), arg(a, 1), arg(a, 2));
            case "setItem":
                doSetItem(arg(a, 0), arg(a, 1), arg(a, 2));
                return null;
            case "clearItem":
                HikerStore.clearItem(ruleTitle(arg(a, 1)), getStringOrNull(arg(a, 0)));
                return null;
            case "fileExist":
                return HikerStore.fileExist(asString(arg(a, 0)), ruleTitle(arg(a, 1))) ? "true" : "false";
            case "readFile":
                return strOrNull(HikerStore.readFile(asString(arg(a, 0)), ruleTitle(arg(a, 1))));
            case "writeFile":
                HikerStore.writeFile(asString(arg(a, 0)), asString(arg(a, 1)));
                return null;
            case "saveFile":
                HikerStore.saveFile(asString(arg(a, 0)), asString(arg(a, 1)), ruleTitle(arg(a, 2)));
                return null;
            case "deleteFile":
                HikerStore.deleteFile(asString(arg(a, 0)), ruleTitle(arg(a, 1)));
                return null;
            case "getPath":
                return strOrNull(HikerStore.getPath(asString(arg(a, 0))));
            case "writeHexFile":
                HikerStore.writeHexFile(asString(arg(a, 0)), asString(arg(a, 1)));
                return null;
            // ---- C8: 加密/编码 ----
            case "base64Encode":
                return HikerCrypto.base64Encode(asString(arg(a, 0)));
            case "base64Decode":
                return HikerCrypto.base64Decode(asString(arg(a, 0)));
            case "base64EncodeBytes":
                return HikerCrypto.base64EncodeBytes(arg(a, 0));
            case "base64DecodeBytes":
                return HikerCrypto.base64DecodeBytesJson(asString(arg(a, 0)));
            case "base64DecodeString":
                return HikerCrypto.base64DecodeString(asString(arg(a, 0)));
            case "encodeStr":
                return HikerCrypto.encodeStr(asString(arg(a, 0)), asString(arg(a, 1)));
            case "decodeStr":
                return HikerCrypto.decodeStr(asString(arg(a, 0)), asString(arg(a, 1)));
            case "aesEncode":
                return HikerCrypto.aesEncode(asString(arg(a, 0)), asString(arg(a, 1)));
            case "aesDecode":
                return HikerCrypto.aesDecode(asString(arg(a, 0)), asString(arg(a, 1)));
            case "rsaEncrypt":
                return HikerCrypto.rsaEncrypt(asString(arg(a, 0)), asString(arg(a, 1)), arg(a, 2));
            case "rsaDecrypt":
                return HikerCrypto.rsaDecrypt(asString(arg(a, 0)), asString(arg(a, 1)), arg(a, 2));
            case "md5":
                return HikerCrypto.md5(asString(arg(a, 0)));
            case "getCryptoJS":
                return HikerCrypto.getCryptoJS();
            case "getPrivateJS":
                return HikerCrypto.getPrivateJS(asString(arg(a, 0)));
            case "evalPrivateJS":
                return HikerCrypto.evalPrivateJS(asString(arg(a, 0)));
            case "rc4Encode":
                return HikerCrypto.rc4Encode(asString(arg(a, 0)), asString(arg(a, 1)), asString(arg(a, 2)));
            case "rc4Decode":
                return HikerCrypto.rc4Decode(asString(arg(a, 0)), asString(arg(a, 1)), asString(arg(a, 2)));
            default:
                session.setError("不支持的 Hiker API: " + name);
                return null;
        }
    }

    // ---------- C7 helpers ----------

    private Object doGetVar(Object o, Object def) {
        String defaultVal = "";
        if (def != null && !(def instanceof Undefined)) {
            String d = asString(def);
            if (d != null) defaultVal = d;
        }
        if (!(o instanceof String)) return defaultVal;
        String v = session.getVar((String) o);
        return v == null ? defaultVal : v;
    }

    private void doPutVar(Object o, Object o2) {
        if (o2 != null && !(o2 instanceof Undefined) && o instanceof String) {
            String v = (o2 instanceof String) ? (String) o2 : GSON.toJson(o2);
            session.putVar((String) o, v);
            return;
        }
        if (!(o instanceof Map)) return;
        Map<?, ?> map = (Map<?, ?>) o;
        Object k = map.get("key");
        if (k == null) return;
        Object v = map.get("value");
        String val = v == null ? "" : (v instanceof String ? (String) v : GSON.toJson(v));
        session.putVar(String.valueOf(k), val);
    }

    private Object doGetMyVar(Object o, Object def, Object ruleKey) {
        if (!(o instanceof String)) return "";
        String defaultVal = "";
        if (def != null && !(def instanceof Undefined)) {
            String d = asString(def);
            if (d != null) defaultVal = d;
        }
        String v = session.getVar(ruleTitle(ruleKey) + "@" + o);
        return v == null ? defaultVal : v;
    }

    private void doPutMyVar(Object o, Object o2, Object ruleKey) {
        if (!(o instanceof String)) return;
        if (o2 == null || o2 instanceof Undefined) return;
        String v = (o2 instanceof String) ? (String) o2 : GSON.toJson(o2);
        session.putVar(ruleTitle(ruleKey) + "@" + o, v);
    }

    private void doClearMyVar(Object o, Object ruleKey) {
        if (!(o instanceof String)) return;
        session.removeVar(ruleTitle(ruleKey) + "@" + o);
    }

    private Object doGetItem(Object k1, Object def, Object ruleKey) {
        String key = getStringOrNull(k1);
        String defaultValue = getStringOrNull(def);
        if (defaultValue == null) defaultValue = "";
        return strOrNull(HikerStore.getItem(ruleTitle(ruleKey), key, defaultValue));
    }

    private void doSetItem(Object k1, Object v, Object ruleKey) {
        String key = getStringOrNull(k1);
        String value = getStringOrNull(v);
        if (key == null || value == null) throw new IllegalArgumentException("参数类型只能是字符串");
        HikerStore.setItem(ruleTitle(ruleKey), key, value);
    }

    private static String getStringOrNull(Object o) {
        if (o == null || o instanceof Undefined) return null;
        return o instanceof String ? (String) o : null;
    }

    @SuppressWarnings("unchecked")
    private static Map<String, Object> asOptions(Object o) {
        if (o instanceof Map) return (Map<String, Object>) o;
        return null;
    }

    @SuppressWarnings("unchecked")
    private static Object doBatchFetch(Object params, Object threadNum) {
        if (!(params instanceof List)) return "[]";
        int threads = 0;
        if (threadNum instanceof Number) threads = ((Number) threadNum).intValue();
        else if (threadNum != null && !(threadNum instanceof Undefined)) {
            try { threads = Integer.parseInt(String.valueOf(threadNum)); } catch (Exception ignored) {}
        }
        return HikerHttp.batchFetch((List<Object>) params, threads);
    }

    private void doSetResult(Object o, Object callbackKey, Object ruleKey, Object typeKey) {
        String type = asString(typeKey);
        if ("lastChapter".equals(type)) {
            doSetStrResult(o, callbackKey, ruleKey);
        } else if ("search".equals(type)) {
            doSetSearchResult(o, callbackKey, ruleKey, typeKey);
        } else {
            doSetHomeResult(o, callbackKey, ruleKey, typeKey);
        }
    }

    private void doSetHomeResult(Object o, Object callbackKey, Object ruleKey, Object typeKey) {
        if ("search".equals(asString(typeKey))) {
            doSetSearchResult(o, callbackKey, ruleKey, typeKey);
            return;
        }
        List<Map<String, Object>> items = HikerSession.normalizeItems(o, false);
        if (items == null) {
            session.setError(prefixRuleTitle(ruleKey, "分类结果解析失败！请检查规则：setHomeResult is not JSONObject"));
            return;
        }
        session.putRawResult(asString(callbackKey), o, "home");
        session.putHomeResults(asString(callbackKey), items);
    }

    private void doSetSearchResult(Object o, Object callbackKey, Object ruleKey, Object typeKey) {
        if ("home".equals(asString(typeKey))) {
            doSetHomeResult(o, callbackKey, ruleKey, typeKey);
            return;
        }
        List<Map<String, Object>> items = HikerSession.normalizeItems(o, true);
        if (items == null) {
            session.setError(prefixRuleTitle(ruleKey, "搜索结果解析失败！请检查规则"));
            return;
        }
        session.putRawResult(asString(callbackKey), o, "search");
        session.putSearchResults(asString(callbackKey), items);
    }

    private void doSetStrResult(Object o, Object callbackKey, Object ruleKey) {
        if (!(o instanceof String)) {
            session.setError(prefixRuleTitle(ruleKey, "解析失败！请检查规则"));
            return;
        }
        session.putStrResult(asString(callbackKey), (String) o);
    }

    private void doSetError(Object o, Object ruleKey) {
        String msg = errorText(o);
        String prefix = ruleTitle(ruleKey);
        String full = (prefix.isEmpty() ? "" : prefix) + "解析失败！" + msg;
        session.setError(full);
    }

    private Object doGetParam(Context cx, Scriptable scope, Object key, Object defaultVal, Object urlKey) {
        String k = asString(key);
        Map<String, String> params = parseParams(asString(urlKey));
        if (k != null && params.containsKey(k)) return params.get(k);
        if (defaultVal instanceof Undefined) return Undefined.instance;
        return HikerJs.toJs(cx, scope, defaultVal);
    }

    private Object doGetHome(Object url, Object urlKey) {
        String u = asString(url);
        if (u == null || u.isEmpty()) u = asString(urlKey);
        if (u == null || u.isEmpty()) return "";
        try {
            URL parsed = new URL(u);
            return parsed.getProtocol() + "://" + parsed.getHost() + "/";
        } catch (Exception e) {
            return "";
        }
    }

    private void doLog(Object o, Object ruleKey) {
        String title = ruleTitle(ruleKey);
        String msg = o instanceof String ? (String) o : String.valueOf(o);
        session.addLog(title.isEmpty() ? msg : title + ": " + msg);
    }

    // ---------- helpers ----------

    private static Object arg(Object[] a, int i) {
        return i >= 0 && i < a.length ? a[i] : null;
    }

    private static String asString(Object o) {
        if (o == null || o instanceof Undefined) return null;
        if (o instanceof String) return (String) o;
        if (o instanceof Number || o instanceof Boolean) return String.valueOf(o);
        return String.valueOf(o);
    }

    private static Object strOrNull(String s) {
        return s == null ? Undefined.instance : s;
    }

    private static String ruleTitle(Object ruleKey) {
        if (ruleKey instanceof Map) {
            Map<?, ?> m = (Map<?, ?>) ruleKey;
            Object dn = m.get("displayName");
            if (dn != null && !String.valueOf(dn).isEmpty()) return String.valueOf(dn);
            Object t = m.get("title");
            if (t != null) return String.valueOf(t);
        }
        return "";
    }

    private static String prefixRuleTitle(Object ruleKey, String msg) {
        String t = ruleTitle(ruleKey);
        return t.isEmpty() ? msg : t + "---" + msg;
    }

    private static String errorText(Object o) {
        if (o == null || o instanceof Undefined) return "";
        if (o instanceof String) return (String) o;
        if (o instanceof Map) {
            Map<?, ?> m = (Map<?, ?>) o;
            if (m.containsKey("message")) return String.valueOf(m.get("message"));
            return String.valueOf(o);
        }
        return String.valueOf(o);
    }

    private static String decodeConflict(String s) {
        if (s == null) return null;
        return s.replace("？？", "?").replace("＆＆", "&").replace("；；", ";");
    }

    /** 与海阔 HttpParser.getParamsByUrl 对齐：去掉 ; 附加段，解析 ? 后 k=v（值做冲突字符解码） */
    public static Map<String, String> parseParams(String url) {
        Map<String, String> out = new HashMap<String, String>();
        if (url == null || url.isEmpty()) return out;
        String first = url.split(";", -1)[0];
        int q = first.indexOf('?');
        if (q < 0) return out;
        String query = first.substring(q + 1);
        for (String pair : query.split("&")) {
            if (pair.isEmpty()) continue;
            int eq = pair.indexOf('=');
            if (eq < 0) continue;
            String k = pair.substring(0, eq);
            String v = decodeConflict(pair.substring(eq + 1));
            out.put(k, v);
        }
        return out;
    }
}
