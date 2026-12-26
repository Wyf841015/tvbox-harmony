import com.github.catvod.spider.HikerRule;
import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import hiker.HikerStore;

import java.io.File;

/** 离线回归：首页 icon 导航中的「清除缓存」等纯功能按钮不得合成 TVBox 分类或视频卡片。 */
public class NavControlFilterTest {
    private static final Gson G = new Gson();
    private static int passed = 0;

    public static void main(String[] args) throws Exception {
        String root = System.getProperty("java.io.tmpdir") + "/hiker-nav-control-test-" + System.currentTimeMillis();
        new File(root, "storage").mkdirs();
        HikerStore.setRootDir(root);
        HikerStore.install();

        String homeJs = "var d=[];"
            + "d.push({title:'历史',col_type:'icon_small_3',img:'h.png',url:'hiker://page/hist'});"
            + "d.push({title:'收藏',col_type:'icon_small_3',img:'f.png',url:'hiker://page/fav'});"
            + "d.push({title:'清除缓存',col_type:'icon_small_3',img:'c.png',url:'hiker://empty@lazyRule=.js:"
            + "refreshPage(true);toast(123);return 1'});"
            + "d.push({title:'? 清缓存',col_type:'flex_button',img:'c.png',url:'hiker://empty@lazyRule=.js:"
            + "refreshPage(true);return 1'});"
            + "d.push({title:'? 网页搜',col_type:'flex_button',img:'w.png',url:'#noLoading#@lazyRule=.js:"
            + "toast(123);return 1'});"
            + "d.push({title:'搜索/清理',col_type:'text_1',url:'(function(){refreshPage(true);return 1})()'});"
            + "d.push({title:'短剧',col_type:'icon_small_3',img:'d.png',url:'hiker://page/list?c=drama'});"
            + "d.push({title:'影片A',col_type:'movie_3',pic_url:'p.png',url:'hiker://page/detail?id=1'});"
            + "setResult(d);";

        JsonObject rule = new JsonObject();
        rule.addProperty("title", "导航控件过滤测试");
        rule.addProperty("url", "hiker://empty##fypage");
        rule.addProperty("find_rule", "js:" + homeJs);

        HikerRule r = new HikerRule();
        r.init(null, G.toJson(rule));
        String home = r.homeContent(true);
        JsonObject ho = G.fromJson(home, JsonObject.class);

        JsonArray cls = ho.getAsJsonArray("class");
        eq(1, cls.size(), "仅保留真实导航分类「短剧」");
        eq("短剧", cls.get(0).getAsJsonObject().get("type_name").getAsString(), "分类名称为短剧");

        JsonArray list = ho.getAsJsonArray("list");
        eq(1, list.size(), "首页列表仅保留影片卡片");
        eq("影片A", list.get(0).getAsJsonObject().get("vod_name").getAsString(), "卡片为影片A");
        for (JsonElement e : list) {
            String name = e.getAsJsonObject().get("vod_name").getAsString();
            ok(!"清除缓存".equals(name) && !"搜索/清理".equals(name), "清除缓存/搜索清理未作为视频卡片出现");
        }
        for (JsonElement e : cls) {
            String name = e.getAsJsonObject().get("type_name").getAsString();
            ok(!name.contains("清缓存") && !name.contains("网页搜"), "清缓存/网页搜未合成分类");
        }

        System.out.println("NavControlFilterTest ALL PASS (" + passed + ")");
    }

    private static void ok(boolean cond, String msg) {
        if (!cond) throw new AssertionError("FAIL: " + msg);
        passed++;
    }

    private static void eq(Object expected, Object actual, String msg) {
        if (!expected.equals(actual)) {
            throw new AssertionError("FAIL: " + msg + " expected=" + expected + " actual=" + actual);
        }
        passed++;
    }
}
