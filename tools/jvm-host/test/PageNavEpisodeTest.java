import com.github.catvod.spider.HikerRule;
import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import com.sun.net.httpserver.HttpServer;
import hiker.HikerStore;

import java.io.File;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;

/**
 * 离线回归：小程序式子页目录（hiker://page/audio → hiker://page/aplay）提升为标准选集，
 * 并由 playerContent 执行子页取真实音频直链（不依赖具体规则名/页面名）。
 */
public class PageNavEpisodeTest {
    private static final Gson G = new Gson();
    private static int passed = 0;

    public static void main(String[] args) throws Exception {
        String root = System.getProperty("java.io.tmpdir") + "/hiker-page-nav-test-" + System.currentTimeMillis();
        new File(root, "storage").mkdirs();
        HikerStore.setRootDir(root);
        HikerStore.install();

        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        int port = server.getAddress().getPort();
        server.createContext("/", ex -> {
            byte[] body = "fake-mp3".getBytes(StandardCharsets.UTF_8);
            ex.sendResponseHeaders(200, body.length);
            try (OutputStream os = ex.getResponseBody()) { os.write(body); }
        });
        server.start();
        try {
            run(port);
            System.out.println("PageNavEpisodeTest ALL PASS (" + passed + ")");
        } finally {
            server.stop(0);
        }
    }

    private static void run(int port) {
        String base = "http://127.0.0.1:" + port + "/audio";
        String audioPage = "js:\n"
            + "var _u = String(typeof MY_URL !== 'undefined' ? MY_URL : '');\n"
            + "var _book = '42';\n"
            + "var _out = [];\n"
            + "_out.push({ title: '示例听书', img: 'https://example.com/c.jpg', col_type: 'movie_1',\n"
            + "  url: 'hiker://page/aplay', extra: { url: 'hiker://page/aplay?book=42&i=0' } });\n"
            + "_out.push({ title: '▶️ 从第 1 集开始听', col_type: 'flex_button',\n"
            + "  url: 'hiker://page/aplay', extra: { url: 'hiker://page/aplay?book=42&i=0' } });\n"
            + "for (var i = 0; i < 5; i++) {\n"
            + "  _out.push({ title: '第' + (i + 1) + '章', col_type: 'text_1',\n"
            + "    url: 'hiker://page/aplay',\n"
            + "    extra: { url: 'hiker://page/aplay?book=42&i=' + i } });\n"
            + "}\n"
            + "setResult(_out);";
        String aplayPage = "js:\n"
            + "var _u = String(typeof MY_URL !== 'undefined' ? MY_URL : '');\n"
            + "var _m = /[?&]i=(\\d+)/.exec(_u);\n"
            + "var _i = _m ? parseInt(_m[1], 10) : 0;\n"
            + "setResult([\n"
            + "  { title: '🎧 示例听书', col_type: 'text_2' },\n"
            + "  { title: '▶️ 播放本集', col_type: 'text_2', url: '" + base + "/' + _i + '.mp3?isMusic=true' },\n"
            + "  { title: '📖 目录', col_type: 'flex_button', url: 'hiker://page/audio',\n"
            + "    extra: { url: 'hiker://page/audio?book=42' } }\n"
            + "]);";

        JsonObject rule = new JsonObject();
        rule.addProperty("title", "子页目录测试");
        rule.addProperty("type", "video");
        rule.addProperty("class_name", "听书");
        rule.addProperty("class_url", base);
        rule.addProperty("url", base);
        rule.addProperty("find_rule", "js:setResult([{ title:'示例听书', url:'hiker://page/audio?url=hiker://page/audio？？book=42', col_type:'movie_3' }]);");
        JsonArray pages = new JsonArray();
        pages.add(page("听书", "audio", audioPage));
        pages.add(page("播放", "aplay", aplayPage));
        rule.addProperty("pages", pages.toString());
        String ext = G.toJson(rule);

        HikerRule r = new HikerRule();
        r.init(null, ext);

        JsonObject home = G.fromJson(r.homeContent(true), JsonObject.class);
        JsonArray cl = home.getAsJsonArray("class");
        check(cl.size() == 1 && "听书".equals(cl.get(0).getAsJsonObject().get("type_name").getAsString()),
            "home 分类含听书");

        JsonObject cat = G.fromJson(r.categoryContent("听书", "1", false, new java.util.HashMap<String, String>()), JsonObject.class);
        JsonArray list = cat.getAsJsonArray("list");
        check(list != null && list.size() == 1, "category 返回 1 条");
        String vodId = list.get(0).getAsJsonObject().get("vod_id").getAsString();
        check(vodId.startsWith("hiker://page/audio?url="), "vod_id 含子页 extra.url");

        JsonObject det = G.fromJson(r.detailContent(java.util.Collections.singletonList(vodId)), JsonObject.class);
        JsonObject vod = det.getAsJsonArray("list").get(0).getAsJsonObject();
        String from = vod.get("vod_play_from").getAsString();
        String playUrl = vod.get("vod_play_url").getAsString();
        String[] eps = playUrl.split("#");
        check("默认".equals(from), "vod_play_from=默认");
        check(eps.length == 5, "选集数=5（排除封面头卡与按钮），实际=" + eps.length);
        check(eps[0].startsWith("第1章$hiker://page/aplay?book=42&i=0"), "第 1 集标题与动作正确");
        check(eps[4].startsWith("第5章$hiker://page/aplay?book=42&i=4"), "第 5 集标题与动作正确");

        String pid = eps[2].substring(eps[2].indexOf('$') + 1);
        JsonObject play = G.fromJson(r.playerContent(from, pid, new java.util.ArrayList<String>()), JsonObject.class);
        check(!play.has("ok") && play.has("parse") && "0".equals(String.valueOf(play.get("parse"))), "playerContent 返回 parse=0");
        String url = play.get("url").getAsString();
        check(url.equals(base + "/2.mp3?isMusic=true"), "第 3 集解析出真实音频直链：" + url);
    }

    private static JsonObject page(String name, String path, String rule) {
        JsonObject o = new JsonObject();
        o.addProperty("col_type", "movie_1");
        o.addProperty("name", name);
        o.addProperty("path", path);
        o.addProperty("rule", rule);
        return o;
    }

    private static void check(boolean ok, String msg) {
        if (!ok) throw new AssertionError("FAIL: " + msg);
        passed++;
    }
}
