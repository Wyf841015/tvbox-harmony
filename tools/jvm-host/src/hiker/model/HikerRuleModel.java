package hiker.model;

import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.google.gson.JsonSyntaxException;

import java.util.ArrayList;
import java.util.List;

/**
 * 海阔视界 rule.json 的弱 schema 模型。
 * 规则字段随版本演进，保留完整 JsonObject，同时提供视频解析链路所需的类型化访问器。
 */
public class HikerRuleModel {
    public final JsonObject root;
    public final String rawJson;

    public HikerRuleModel(String json) {
        if (json == null || json.trim().isEmpty()) {
            throw new IllegalArgumentException("hiker rule json is empty");
        }
        JsonElement el;
        try {
            el = JsonParser.parseString(json);
        } catch (JsonSyntaxException e) {
            throw new IllegalArgumentException("hiker rule json invalid: " + e.getMessage());
        }
        if (!el.isJsonObject()) {
            throw new IllegalArgumentException("hiker rule must be a json object");
        }
        this.root = el.getAsJsonObject();
        this.rawJson = json;
    }

    public static HikerRuleModel fromJson(String json) {
        return new HikerRuleModel(json);
    }

    public String getString(String key, String def) {
        JsonElement v = root.get(key);
        if (v == null || v.isJsonNull()) return def;
        if (v.isJsonPrimitive()) return v.getAsString();
        return v.toString();
    }

    public boolean getBool(String key, boolean def) {
        JsonElement v = root.get(key);
        return (v == null || v.isJsonNull() || !v.isJsonPrimitive()) ? def : v.getAsBoolean();
    }

    public JsonObject getObject(String key) {
        JsonElement v = root.get(key);
        return (v != null && v.isJsonObject()) ? v.getAsJsonObject() : null;
    }

    public JsonArray getArray(String key) {
        JsonElement v = root.get(key);
        return (v != null && v.isJsonArray()) ? v.getAsJsonArray() : null;
    }

    public String getTitle() { return getString("title", ""); }
    public String getVersion() { return getString("version", ""); }
    public String getUrl() { return getString("url", ""); }
    public String getType() { return getString("type", "video"); }
    public String getGroup() { return getString("group", ""); }
    public String getAuthor() { return getString("author", ""); }
    public String getIcon() { return getString("icon", ""); }
    public String getUa() { return getString("ua", ""); }
    public String getProxy() { return getString("proxy", ""); }
    public String getColType() { return getString("col_type", ""); }
    public String getDetailColType() { return getString("detail_col_type", "movie_1"); }
    public String getSdetailColType() { return getString("sdetail_col_type", "movie_1"); }
    public String getFindRule() { return getString("find_rule", ""); }
    public String getSearchUrl() { return getString("search_url", ""); }
    public String getSearchFind() { return getString("searchFind", ""); }
    public String getDetailFindRule() { return getString("detail_find_rule", ""); }
    public String getSdetailFindRule() { return getString("sdetail_find_rule", ""); }
    public String getLastChapterRule() { return getString("last_chapter_rule", ""); }
    public String getPreRule() { return getString("preRule", ""); }

    public String[] getNames(String key) {
        return splitByDelimiter(getString(key, ""));
    }

    public String[] getUrls(String key) {
        return splitByDelimiter(getString(key, ""));
    }

    private static String[] splitByDelimiter(String s) {
        if (s == null || s.trim().isEmpty()) return new String[0];
        String[] parts = s.split("[,，;；\\n]");
        List<String> out = new ArrayList<String>();
        for (String p : parts) {
            String t = p.trim();
            if (!t.isEmpty()) out.add(t);
        }
        return out.toArray(new String[0]);
    }

    /** pages JSON 数组：小程序子页面定义（path/rule/name/type 等）；兼容 pages 为 JSON 字符串的样本 */
    public List<HikerPage> getPages() {
        List<HikerPage> pages = new ArrayList<HikerPage>();
        JsonArray arr = getArray("pages");
        if (arr == null) {
            String raw = getString("pages", "");
            if (raw != null && !raw.trim().isEmpty()) {
                try {
                    JsonElement el = JsonParser.parseString(raw);
                    if (el != null && el.isJsonArray()) arr = el.getAsJsonArray();
                } catch (Exception ignored) {
                }
            }
        }
        if (arr == null) return pages;
        for (int i = 0; i < arr.size(); i++) {
            JsonElement el = arr.get(i);
            if (el != null && el.isJsonObject()) {
                pages.add(new HikerPage(el.getAsJsonObject()));
            }
        }
        return pages;
    }

    public HikerPage findPage(String path) {
        for (HikerPage p : getPages()) {
            if (path.equals(p.path)) return p;
        }
        return null;
    }

    /** 手册 §09：子页面标识支持 path/name 匹配、danmu# 前缀与 intent#js# 外部唤起 */
    public HikerPage findSpecialPage(String path) {
        if (path == null || path.isEmpty()) return null;
        HikerPage exact = findPage(path);
        if (exact != null) return exact;
        for (HikerPage p : getPages()) {
            if (path.equals(p.name)) return p;
        }
        if (path.startsWith("danmu#")) {
            for (HikerPage p : getPages()) {
                String id = p.path.isEmpty() ? p.name : p.path;
                if (id.startsWith("danmu#")) return p;
            }
        }
        return null;
    }

    /** 规则能力位：供 ArkTS 生成 SourceBean 时设置 searchable/filterable */
    public boolean isSearchable() {
        return !getSearchFind().trim().isEmpty() || !getSearchUrl().trim().isEmpty();
    }

    public boolean isFilterable() {
        return getArray("filter_rule") != null || getObject("filter") != null
            || !getString("class_name", "").trim().isEmpty();
    }

    public static class HikerPage {
        public final JsonObject obj;
        public final String path;
        public final String rule;
        public final String name;
        public final String type;

        public HikerPage(JsonObject obj) {
            this.obj = obj;
            this.path = str(obj, "path");
            this.rule = str(obj, "rule");
            this.name = str(obj, "name");
            this.type = str(obj, "type");
        }

        private static String str(JsonObject o, String k) {
            JsonElement v = o.get(k);
            if (v == null || v.isJsonNull()) return "";
            return v.isJsonPrimitive() ? v.getAsString() : v.toString();
        }
    }
}
