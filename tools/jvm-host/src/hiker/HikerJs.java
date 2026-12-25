package hiker;

import org.mozilla.javascript.ConsString;
import org.mozilla.javascript.Context;
import org.mozilla.javascript.NativeArray;
import org.mozilla.javascript.NativeJavaObject;
import org.mozilla.javascript.NativeObject;
import org.mozilla.javascript.Scriptable;
import org.mozilla.javascript.ScriptableObject;
import org.mozilla.javascript.Undefined;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * C2/C3: Rhino 值与 Java 值之间的无反射转换，以及 JS 字面量转义。
 *
 * 安全约束：绝不向脚本暴露 NativeJavaObject；Java -> JS 只产出 JS 原生对象/数组/原始值。
 */
public final class HikerJs {
    private HikerJs() {}

    public static boolean isUndefined(Object o) {
        return o == null || o instanceof Undefined;
    }

    /** JS 值 -> Java（Map/List/String/Double/Boolean/null） */
    public static Object toJava(Object input) {
        if (input == null || input instanceof Undefined) return null;
        if (input instanceof ConsString) return input.toString();
        if (input instanceof NativeJavaObject) return input.toString();
        if (input instanceof NativeObject) {
            NativeObject obj = (NativeObject) input;
            Map<String, Object> map = new LinkedHashMap<String, Object>();
            for (Object k : obj.keySet()) {
                Object v = obj.get(k);
                if (v instanceof Undefined) v = null;
                map.put(String.valueOf(k), toJava(v));
            }
            return map;
        }
        if (input instanceof NativeArray) {
            NativeArray arr = (NativeArray) input;
            List<Object> list = new ArrayList<Object>();
            for (int i = 0; i < arr.size(); i++) {
                list.add(toJava(arr.get(i)));
            }
            return list;
        }
        if (input instanceof String || input instanceof Number || input instanceof Boolean) {
            return input;
        }
        // Rhino 类型化数组（Uint8Array 等）实现了 java.util.List
        if (input instanceof List) {
            List<?> src = (List<?>) input;
            List<Object> out = new ArrayList<Object>(src.size());
            for (Object o : src) out.add(toJava(o));
            return out;
        }
        // 其它 Rhino 脚本对象（如 NativeError）按字符串处理，避免泄漏宿主对象
        try {
            return input.toString();
        } catch (Exception e) {
            return null;
        }
    }

    /** Java -> JS（只使用 JS 原生类型，不包装 Java 对象） */
    public static Object toJs(Context cx, Scriptable scope, Object value) {
        if (value == null) return null;
        if (value instanceof String || value instanceof Boolean) return value;
        if (value instanceof Number) return Double.valueOf(((Number) value).doubleValue());
        if (value instanceof HikerJavaCompat.JsBytes) {
            HikerJavaCompat.JsBytes bytes = (HikerJavaCompat.JsBytes) value;
            bytes.setParentScope(scope);
            bytes.setPrototype(ScriptableObject.getObjectPrototype(scope));
            return bytes;
        }
        if (value instanceof Map) {
            NativeObject obj = new NativeObject();
            obj.setParentScope(scope);
            obj.setPrototype(ScriptableObject.getObjectPrototype(scope));
            for (Map.Entry<?, ?> e : ((Map<?, ?>) value).entrySet()) {
                ScriptableObject.putProperty(obj, String.valueOf(e.getKey()), toJs(cx, scope, e.getValue()));
            }
            return obj;
        }
        if (value instanceof List) {
            List<?> list = (List<?>) value;
            Object[] arr = new Object[list.size()];
            for (int i = 0; i < arr.length; i++) {
                arr[i] = toJs(cx, scope, list.get(i));
            }
            return cx.newArray(scope, arr);
        }
        return String.valueOf(value);
    }

    /** 生成安全的单引号 JS 字符串字面量（含引号） */
    public static String jsString(String s) {
        if (s == null) return "''";
        StringBuilder sb = new StringBuilder(s.length() + 16);
        sb.append('\'');
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            switch (c) {
                case '\\': sb.append("\\\\"); break;
                case '\'': sb.append("\\'"); break;
                case '"': sb.append("\\\""); break;
                case '\n': sb.append("\\n"); break;
                case '\r': sb.append("\\r"); break;
                case '\t': sb.append("\\t"); break;
                case '\b': sb.append("\\b"); break;
                case '\f': sb.append("\\f"); break;
                case '\u2028': sb.append("\\u2028"); break;
                case '\u2029': sb.append("\\u2029"); break;
                default:
                    if (c < 0x20) {
                        sb.append(String.format("\\u%04x", (int) c));
                    } else {
                        sb.append(c);
                    }
            }
        }
        sb.append('\'');
        return sb.toString();
    }

    /** 生成 `var NAME = <literal>;`，value 为 null 时生成 null */
    public static String jsVar(String name, String value) {
        return "var " + name + " = " + (value == null ? "null" : jsString(value)) + ";\n";
    }
}
