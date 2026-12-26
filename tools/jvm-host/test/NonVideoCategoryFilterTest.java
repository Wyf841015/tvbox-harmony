import com.github.catvod.spider.HikerRule;
import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import hiker.HikerStore;

import java.io.File;
import java.util.ArrayList;
import java.util.List;

/** 离线回归：分类解析时隐藏小说/漫画/图片/文章等非音视频分类，保留视频、直播与听书/音频。 */
public class NonVideoCategoryFilterTest {
    private static final Gson G = new Gson();
    private static int passed = 0;

    public static void main(String[] args) throws Exception {
        String root = System.getProperty("java.io.tmpdir") + "/hiker-cat-filter-test-" + System.currentTimeMillis();
        new File(root, "storage").mkdirs();
        HikerStore.setRootDir(root);
        HikerStore.install();

        // 1) type=video 但分类混入漫画/小说/图片；听书与「音乐MV」应保留
        JsonObject r1 = rule("红果短剧", "video", "真人剧&漫剧&AI剧&漫画&小说&听书&图片&音乐MV");
        checkClasses(r1, "", "真人剧,漫剧,AI剧,听书,音乐MV", "只隐藏漫画/小说/图片，保留听书与视频类");

        // 2) 正向音视频词优先于非音视频词（「小说改编剧」是剧集）
        JsonObject r2 = rule("混合影视", "video", "电影&电视剧&小说改编剧&壁纸&图集");
        checkClasses(r2, "", "电影,电视剧,小说改编剧", "正向视频词优先保留");

        // 3) 分类名泛化、规则标题为听书时，分类全部保留（可解析播放）
        JsonObject r3 = rule("275听书", "video", "分类&热门&评书&榜单");
        checkClasses(r3, "", "分类,热门,评书,榜单", "听书规则保留全部分类");

        // 3b) 规则标题确属非音视频内容时隐藏全部分类
        JsonObject r3b = rule("某小说书城", "video", "分类&热门&榜单");
        checkClasses(r3b, "", "", "标题非音视频规则隐藏全部分类");

        // 4) live 规则分类不过滤（央视/卫视/购物/音乐均为直播频道）
        JsonObject r4 = rule("91看电视", "live", "央视&卫视&新闻&购物&音乐");
        checkClasses(r4, "", "央视,卫视,新闻,购物,音乐", "直播规则保留全部分类");

        // 5) 按 type_id 语义过滤（fq=novel 剔除，fq=audio 保留）
        JsonObject r5 = rule("接口分类", "video", "精选&听书&热门");
        r5.addProperty("class_url",
            "https://api.example.com/reading/bookapi/tab?fq=novel"
            + "&https://api.example.com/tab?fq=audio"
            + "&https://api.example.com/tab?fq=drama");
        checkClasses(r5, "", "听书,热门", "type_id 含 fq=novel 剔除、fq=audio 保留");

        // 6) 开关关闭时不过滤
        checkClasses(r1, ";hideNonVideo=0", "真人剧,漫剧,AI剧,漫画,小说,听书,图片,音乐MV", "hideNonVideo=0 显示全部分类");

        System.out.println("NonVideoCategoryFilterTest ALL PASS (" + passed + ")");
    }

    private static JsonObject rule(String title, String type, String classNames) {
        JsonObject o = new JsonObject();
        o.addProperty("title", title);
        o.addProperty("type", type);
        o.addProperty("url", "hiker://empty##fypage");
        o.addProperty("class_name", classNames);
        o.addProperty("class_url", classNames);
        o.addProperty("find_rule", "js:setResult([]);");
        return o;
    }

    private static void checkClasses(JsonObject rule, String extSuffix, String expected, String msg) {
        HikerRule r = new HikerRule();
        r.init(null, G.toJson(rule) + extSuffix);
        JsonObject ho = G.fromJson(r.homeContent(true), JsonObject.class);
        JsonArray cls = ho.getAsJsonArray("class");
        List<String> names = new ArrayList<String>();
        for (int i = 0; i < cls.size(); i++) {
            names.add(cls.get(i).getAsJsonObject().get("type_name").getAsString());
        }
        String actual = join(names);
        if (!expected.equals(actual)) {
            throw new AssertionError("FAIL: " + msg + " expected=[" + expected + "] actual=[" + actual + "]");
        }
        passed++;
    }

    private static String join(List<String> xs) {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < xs.size(); i++) {
            if (i > 0) sb.append(',');
            sb.append(xs.get(i));
        }
        return sb.toString();
    }
}
