import com.github.catvod.spider.HikerRule;
import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import hiker.HikerRuntime;
import hiker.HikerRuleParser;
import hiker.HikerSession;

import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

import java.util.List;
import java.util.Map;

/** C12 诊断：加载真实聚合影视规则，观察 home/search/detail/play 结果与错误 */
public class JuheProbe {
    private static final Gson GSON = new GsonBuilder().disableHtmlEscaping().create();
    private static final String SPIDER = "com.github.catvod.spider.HikerRule";

    public static void main(String[] args) throws Exception {
        String rulePath = args.length > 0 ? args[0]
            : "D:/HarmonyOS/Workspace/_ref_hikerview/juhe-rule.json";
        String json = new String(Files.readAllBytes(new File(rulePath).toPath()), StandardCharsets.UTF_8);
        File root = Files.createTempDirectory("juhe-probe").toFile();
        File rulesDir = new File(new File(root, "hiker"), "rules");
        rulesDir.mkdirs();
        FileOutputStream fos = new FileOutputStream(new File(rulesDir, "juhe.json"));
        try { fos.write(json.getBytes(StandardCharsets.UTF_8)); } finally { fos.close(); }
        String ext = "hiker:v1;dir=" + root.getAbsolutePath() + ";key=hiker:juhe";

        long tHome = System.currentTimeMillis();
        String home = SpiderRunner.call(SPIDER, "home", ext, "", "", "");
        System.out.println("HOME ms=" + (System.currentTimeMillis() - tHome) + " len=" + home.length() + " " + brief(home, 900));
        JsonArray hl = GSON.fromJson(home, JsonObject.class).getAsJsonArray("list");
        System.out.println("HOME list=" + hl.size());

        // 直接运行 find_rule 观察 session 错误/日志
        JsonObject rule = GSON.fromJson(json, JsonObject.class);
        String find = rule.get("find_rule").getAsString();
        HikerSession s = new HikerRuntime().setRuleJson(json).setUrl("hiker://empty##1")
            .setType("home").setPage("1").runScript(find.substring(3));
        System.out.println("FIND error=" + s.getError());
        System.out.println("FIND homeResults=" + s.getHomeResults().size());
        System.out.println("FIND logs=" + brief(String.valueOf(s.getLogs()), 1200));

        String searchFind = rule.get("searchFind").getAsString();
        HikerSession ds = HikerRuleParser.runtime(json, "hiker://empty##庆余年##1", "search",
            "1", "庆余年", "", "", "", "").runScript(
            "var _r=request(\"hiker://page/dmhdata\");log(\"DMH_JSON_LEN=\"+_r.length);" +
            "var _o=JSON.parse(_r);log(\"RULE_HEAD=\"+_o.rule.substring(0,80));" +
            "try{eval(_o.rule);log(\"DMH_EVAL=OK typeofDMH=\"+typeof DMH)}catch(_e){log(\"DMH_EVAL_ERR=\"+_e)}");
        System.out.println("DMH_DIAG logs=" + brief(String.valueOf(ds.getLogs()), 1500));

        HikerSession ss = HikerRuleParser.runtime(json, "hiker://empty##庆余年##1", "search",
            "1", "庆余年", "", "", "", "").runScript(searchFind.substring(3));
        System.out.println("SEARCH_FIND error=" + ss.getError() + " results=" + ss.getSearchResults().size());
        System.out.println("SEARCH_FIND logs=" + brief(String.valueOf(ss.getLogs()), 1200));

        long tSearch = System.currentTimeMillis();
        String search = SpiderRunner.call(SPIDER, "search", ext, "庆余年", "", "1");
        System.out.println("SEARCH ms=" + (System.currentTimeMillis() - tSearch) + " len=" + search.length() + " " + brief(search, 900));
        JsonArray sl = GSON.fromJson(search, JsonObject.class).getAsJsonArray("list");
        System.out.println("SEARCH list=" + sl.size());

        if (hl.size() > 0) {
            String id = firstVodId(hl);
            System.out.println("DETAIL id=" + brief(id, 300));
            String detail = SpiderRunner.call(SPIDER, "detail", ext, id, "", "");
            System.out.println("DETAIL len=" + detail.length() + " " + brief(detail, 1200));
            JsonObject vod = GSON.fromJson(detail, JsonObject.class).getAsJsonArray("list").get(0).getAsJsonObject();
            String plays = vod.get("vod_play_url").getAsString();
            System.out.println("DETAIL name=" + vod.get("vod_name") + " playLen=" + plays.length());
            String[] eps = plays.split("#");
            System.out.println("DETAIL eps=" + eps.length);
            for (int i = 0; i < Math.min(eps.length, 20); i++) {
                String[] kv = eps[i].split("\\$", 2);
                System.out.println("  EP " + i + " title=" + (kv.length > 0 ? kv[0] : "")
                    + " url=" + brief(kv.length > 1 ? kv[1] : "", 90).replace("\n", " "));
            }
            if (!plays.isEmpty()) {
                String ep = plays.split("#")[0].split("\\$", 2)[1];
                System.out.println("PLAY ep=" + brief(ep, 300));
                String play = SpiderRunner.call(SPIDER, "play", ext, "默认", ep, "");
                System.out.println("PLAY len=" + play.length() + " " + brief(play, 900));
            }
        }
        if (args.length > 1 && "playhunt".equals(args[1])) {
            playHunt(ext, hl, sl);
        }
        if (args.length > 1 && "erjidiag".equals(args[1])) {
            erjiDiag(json);
        }
    }

    /** C12：诊断聚合影视 erji 详情页产生的条目与日志 */
    private static void erjiDiag(String json) {
        String id = "hiker://empty874529627#immersiveTheme##gameTheme##autoCache#@rule=js:$.require(\"erji\")";
        HikerSession s = HikerRuleParser.runtime(json, id, "home", "1", "", "", "", "", "")
            .runScript("try{ var r = $.require(\"erji\"); log(\"ERJI_TYPE=\" + typeof r); }catch(e){ log(\"ERJI_ERR=\" + e); }");
        System.out.println("ERJIDIAG error=" + s.getError() + " home=" + s.getHomeResults().size()
            + " search=" + s.getSearchResults().size() + " str=" + brief(String.valueOf(s.getStrResult()), 400));
        System.out.println("ERJIDIAG logs=" + brief(String.valueOf(s.getLogs()), 4000));
        java.util.List<Map<String, Object>> all = new java.util.ArrayList<Map<String, Object>>();
        all.addAll(s.getHomeResults());
        for (int i = 0; i < Math.min(all.size(), 40); i++) {
            Map<String, Object> m = all.get(i);
            System.out.println("  ITEM " + i + " cls=" + m.get("col_type") + " title="
                + brief(String.valueOf(m.get("title")), 80) + " url=" + brief(String.valueOf(m.get("url")), 160)
                + " extra=" + brief(String.valueOf(m.get("extra")), 200));
        }
    }

    /** C12：在真实首页/搜索 ID 中寻找有播放源的一条，验证 detail → play 完整链路 */
    private static void playHunt(String ext, JsonArray hl, JsonArray sl) throws Exception {
        java.util.List<String> ids = new java.util.ArrayList<String>();
        for (JsonArray src : new JsonArray[]{hl, sl}) {
            if (src == null) continue;
            for (int i = 0; i < src.size() && ids.size() < 20; i++) {
                JsonObject o = src.get(i).getAsJsonObject();
                String u = o.has("vod_id") ? o.get("vod_id").getAsString() : "";
                if (!u.isEmpty() && !ids.contains(u)) ids.add(u);
            }
        }
        System.out.println("PLAYHUNT candidates=" + ids.size());
        for (int i = 0; i < ids.size(); i++) {
            String id = ids.get(i);
            String detail = SpiderRunner.call(SPIDER, "detail", ext, id, "", "");
            JsonObject dobj;
            try { dobj = GSON.fromJson(detail, JsonObject.class); } catch (Exception e) { continue; }
            JsonArray dlist = dobj != null && dobj.has("list") ? dobj.getAsJsonArray("list") : null;
            if (dlist == null || dlist.size() == 0) continue;
            JsonObject vod = dlist.get(0).getAsJsonObject();
            String plays = vod.has("vod_play_url") ? vod.get("vod_play_url").getAsString() : "";
            String name = vod.has("vod_name") ? vod.get("vod_name").getAsString() : "";
            if (plays.isEmpty()) {
                System.out.println("PLAYHUNT [" + i + "] no source name=" + name);
                continue;
            }
            System.out.println("PLAYHUNT [" + i + "] FOUND name=" + name + " playLen=" + plays.length()
                + " playFrom=" + vod.get("vod_play_from"));
            String[] eps = plays.split("#");
            for (int e = 0; e < Math.min(eps.length, 3); e++) {
                String[] kv = eps[e].split("\\$", 2);
                if (kv.length < 2) continue;
                String play = SpiderRunner.call(SPIDER, "play", ext, "默认", kv[1], "");
                System.out.println("PLAYHUNT EP" + e + " title=" + kv[0] + " -> " + brief(play, 600));
            }
            return;
        }
        System.out.println("PLAYHUNT none with playable source");
    }

    private static String firstVodId(JsonArray list) {
        String best = "";
        for (int i = 0; i < list.size(); i++) {
            JsonObject o = list.get(i).getAsJsonObject();
            String u = o.has("vod_id") ? o.get("vod_id").getAsString() : "";
            if (u.contains("@rule=")) return u;
            if (best.isEmpty() && !u.isEmpty()) best = u;
        }
        return best;
    }

    private static String brief(String s, int max) {
        if (s == null) return "null";
        return s.length() <= max ? s : s.substring(0, max) + "...[" + s.length() + "]";
    }
}
