import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import hiker.HikerRuntime;
import hiker.HikerSession;
import hiker.HikerStore;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

/**
 * C12 样本 3：qiusunshine/hiker-rules 38 个小程序规则离线/联网探测。
 * 通过 SpiderRunner.call("com.github.catvod.spider.HikerRule", "homeContent", ...) 走真实 D1 链路。
 * 用法：java ... Sample38Probe [38个规则JSON路径]
 */
public class Sample38Probe {
    private static final Gson GSON = new Gson();
    private static final String SPIDER = "com.github.catvod.spider.HikerRule";

    public static void main(String[] args) throws Exception {
        String path = args.length > 0 ? args[0]
            : "D:/HarmonyOS/Workspace/_ref_hikerview/samples/qiusunshine_38.json";
        File src = new File(path);
        if (!src.isFile()) {
            System.out.println("SKIP: 样本文件不存在 " + path);
            return;
        }
        File root = Files.createTempDirectory("hiker-sample38").toFile();
        HikerStore.setRootDir(root.getAbsolutePath());
        HikerStore.install();
        File rulesDir = new File(root, "hiker/rules");
        rulesDir.mkdirs();
        JsonArray arr = JsonParser.parseString(
            new String(Files.readAllBytes(src.toPath()), StandardCharsets.UTF_8)).getAsJsonArray();
        if (args.length > 1) {
            int idx = Integer.parseInt(args[1]) - 1;
            JsonObject rule = arr.get(idx).getAsJsonObject();
            HikerStore.setRootDir(root.getAbsolutePath());
            String url = rule.has("url") ? rule.get("url").getAsString() : "";
            HikerRuntime rt = new HikerRuntime().setRuleJson(rule.toString()).setUrl(url)
                .setType("home").setPage("1").setTimeoutMs(4000);
            HikerSession s = rt.runScript(rule.has("find_rule") ? rule.get("find_rule").getAsString() : "");
            System.out.println("DEBUG #" + (idx + 1) + " " + rule.get("title"));
            System.out.println("URL=" + url);
            System.out.println("ERROR=" + s.getError());
            System.out.println("LOGS=" + s.getLogs());
            System.out.println("HOME=" + s.getHomeResults().size() + " SEARCH=" + s.getSearchResults().size()
                + " STR=" + s.getStrResult());
            return;
        }
        int ok = 0, empty = 0, err = 0;
        for (int i = 0; i < arr.size(); i++) {
            JsonObject rule = arr.get(i).getAsJsonObject();
            String title = rule.has("title") ? rule.get("title").getAsString() : ("#" + i);
            String key = "hiker:" + String.format("%016x", i + 1);
            File f = new File(rulesDir, key.substring(6) + ".json");
            Files.write(f.toPath(), rule.toString().getBytes(StandardCharsets.UTF_8));
            String ext = "hiker:v1;dir=" + root.getAbsolutePath() + ";key=" + key;
            long t0 = System.currentTimeMillis();
            String raw;
            try {
                raw = SpiderRunner.call(SPIDER, "home", ext, "1", "");
            } catch (Throwable e) {
                raw = "{\"ok\":false,\"error\":\"THROW: " + e + "\"}";
            }
            long ms = System.currentTimeMillis() - t0;
            String status;
            String detail = "";
            try {
                JsonObject o = JsonParser.parseString(raw).getAsJsonObject();
                if (!o.has("ok") || o.get("ok").getAsBoolean()) {
                    JsonArray list = o.getAsJsonArray("list");
                    int n = list == null ? 0 : list.size();
                    status = n > 0 ? "OK" : "EMPTY";
                    detail = "list=" + n;
                } else {
                    status = "ERROR";
                    detail = o.has("error") ? o.get("error").getAsString() : raw;
                }
            } catch (Exception e) {
                status = "ERROR";
                detail = raw.length() > 180 ? raw.substring(0, 180) : raw;
            }
            if ("OK".equals(status)) ok++;
            else if ("EMPTY".equals(status)) empty++;
            else err++;
            if (detail.length() > 180) detail = detail.substring(0, 180);
            System.out.println(String.format("[%02d] %-18s %-5s %5dms %s", i + 1, title, status, ms, detail));
        }
        System.out.println("Sample38Probe: OK=" + ok + " EMPTY=" + empty + " ERROR=" + err + " TOTAL=" + arr.size());
    }
}
