package hiker;

import java.util.LinkedHashMap;
import java.util.Map;

/** C6: 列表/详情/搜索条目模型（对应海阔 ArticleList / SearchResult 的通用子集） */
public class HikerItem {
    public String title = "";
    public String url = "";
    public String pic = "";
    public String desc = "";
    public String descMore = "";
    public String content = "";
    public String colType = "movie_3";
    public Object extra;

    public Map<String, Object> toMap() {
        Map<String, Object> m = new LinkedHashMap<String, Object>();
        m.put("title", title);
        m.put("url", url);
        m.put("pic", pic);
        m.put("desc", desc);
        m.put("descMore", descMore);
        m.put("content", content);
        m.put("colType", colType);
        if (extra != null) m.put("extra", extra);
        return m;
    }

    public static HikerItem fromMap(Map<String, Object> m) {
        HikerItem it = new HikerItem();
        if (m == null) return it;
        it.title = str(m.get("title"));
        it.url = str(m.get("url"));
        it.pic = firstNonEmpty(m.get("pic"), m.get("pic_url"), m.get("img"));
        it.desc = str(m.get("desc"));
        it.descMore = firstNonEmpty(m.get("descMore"), it.desc);
        it.content = str(m.get("content"));
        String ct = firstNonEmpty(m.get("colType"), m.get("col_type"), m.get("type"));
        if (!ct.isEmpty()) it.colType = ct;
        it.extra = m.get("extra");
        return it;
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
