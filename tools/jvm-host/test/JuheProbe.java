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

        String home = SpiderRunner.call(SPIDER, "home", ext, "", "", "");
        System.out.println("HOME len=" + home.length() + " " + brief(home, 900));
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

        String search = SpiderRunner.call(SPIDER, "search", ext, "庆余年", "", "1");
        System.out.println("SEARCH len=" + search.length() + " " + brief(search, 900));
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
