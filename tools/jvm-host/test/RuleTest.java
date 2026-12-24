import com.github.catvod.spider.HikerRule;
import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.List;
import java.util.Map;

/** C11/D1: HikerRule 端到端离线测试（SpiderRunner 分发 → home/category/search/detail/play） */
public class RuleTest {
    private static final Gson GSON = new GsonBuilder().disableHtmlEscaping().create();
    private static final String SPIDER = "com.github.catvod.spider.HikerRule";
    private static HttpServer server;
    private static int port;
    private static File root;

    public static void main(String[] args) throws Exception {
        root = Files.createTempDirectory("hiker-rule-test").toFile();
        server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        port = server.getAddress().getPort();
        server.createContext("/", RuleTest::handle);
        server.setExecutor(null);
        server.start();
        try {
            selectorRuleTest();
            jsRuleTest();
            errorTest();
        } finally {
            server.stop(0);
            deleteRecursive(root);
        }
        System.out.println("RuleTest: ALL PASS");
    }

    private static void handle(HttpExchange ex) throws IOException {
        String path = ex.getRequestURI().getPath();
        String query = ex.getRequestURI().getQuery();
        String body;
        if ("/home".equals(path)) {
            body = "<html><body>" +
                "<div class='item'><h2>电影一</h2><a href='/detail/1'>电影一</a><img src='/p1.jpg'/><span class='desc'>动作</span></div>" +
                "<div class='item'><h2>电影二</h2><a href='/detail/2'>电影二</a><img src='/p2.jpg'/><span class='desc'>喜剧</span></div>" +
                "</body></html>";
        } else if ("/search".equals(path)) {
            String q = query == null ? "" : query;
            if (q.startsWith("q=")) {
                int amp = q.indexOf('&');
                q = amp >= 0 ? q.substring(2, amp) : q.substring(2);
            }
            body = "<html><body><div class='item'><h2>搜索:" + q + "</h2>"
                + "<a href='/detail/1'>搜索:" + q + "</a><img src='/sp.jpg'/><span class='desc'>结果</span></div></body></html>";
        } else if ("/detail/1".equals(path)) {
            body = "<html><body><div class='playlist'>"
                + "<a href='/play/1.m3u8;{Referer@http://site.test/}'>第1集</a>"
                + "<a href='/play/2.m3u8'>第2集</a>"
                + "</div></body></html>";
        } else {
            body = "<html><body>empty</body></html>";
        }
        byte[] bytes = body.getBytes(StandardCharsets.UTF_8);
        ex.getResponseHeaders().set("Content-Type", "text/html; charset=utf-8");
        ex.sendResponseHeaders(200, bytes.length);
        OutputStream os = ex.getResponseBody();
        os.write(bytes);
        os.close();
    }

    private static void selectorRuleTest() {
        JsonObject rule = new JsonObject();
        rule.addProperty("title", "选择器测试");
        rule.addProperty("url", "http://127.0.0.1:" + port + "/home?pg=fypage&cate=fyclass");
        rule.addProperty("class_name", "动作&喜剧");
        rule.addProperty("class_url", "1&2");
        rule.addProperty("find_rule", ".item;h2&&Text;img&&src;.desc&&Text;a&&href");
        rule.addProperty("search_url", "http://127.0.0.1:" + port + "/search?q=**&pg=fypage");
        rule.addProperty("searchFind", ".item;h2&&Text;a&&href;*;*;img&&src");
        rule.addProperty("detail_find_rule", ".playlist&&a;a&&Text;*;*;a&&href");
        String ext = rule.toString();

        // home
        String home = SpiderRunner.call(SPIDER, "home", ext, "", "", "");
        checkNoOkFalse("home", home);
        JsonObject ho = GSON.fromJson(home, JsonObject.class);
        check("home class size", ho.getAsJsonArray("class").size(), 2);
        check("home class name", ho.getAsJsonArray("class").get(0).getAsJsonObject().get("type_name").getAsString(), "动作");
        JsonArray list = ho.getAsJsonArray("list");
        check("home list size", list.size(), 2);
        check("home vod_name", list.get(0).getAsJsonObject().get("vod_name").getAsString(), "电影一");
        check("home vod_pic", list.get(0).getAsJsonObject().get("vod_pic").getAsString(),
            "http://127.0.0.1:" + port + "/p1.jpg");
        check("home vod_remarks", list.get(0).getAsJsonObject().get("vod_remarks").getAsString(), "动作");
        check("home vod_id", list.get(0).getAsJsonObject().get("vod_id").getAsString(),
            "http://127.0.0.1:" + port + "/detail/1");

        // category（tid=2 -> fyclass=2，pg=2 -> fypage=2）
        String cat = SpiderRunner.call(SPIDER, "category", ext, "2", "2", "{}");
        checkNoOkFalse("category", cat);
        JsonObject co = GSON.fromJson(cat, JsonObject.class);
        check("category page", co.get("page").getAsInt(), 2);
        check("category list size", co.getAsJsonArray("list").size(), 2);

        // search（** 关键词 URL 编码）
        String search = SpiderRunner.call(SPIDER, "search", ext, "英雄", "", "1");
        checkNoOkFalse("search", search);
        JsonArray sl = GSON.fromJson(search, JsonObject.class).getAsJsonArray("list");
        check("search list size", sl.size(), 1);
        check("search title", sl.get(0).getAsJsonObject().get("vod_name").getAsString(), "搜索:英雄");
        check("search pic", sl.get(0).getAsJsonObject().get("vod_pic").getAsString(),
            "http://127.0.0.1:" + port + "/sp.jpg");

        // detail
        String detailId = "http://127.0.0.1:" + port + "/detail/1";
        String detail = SpiderRunner.call(SPIDER, "detail", ext, detailId, "", "");
        checkNoOkFalse("detail", detail);
        JsonObject vod = GSON.fromJson(detail, JsonObject.class).getAsJsonArray("list").get(0).getAsJsonObject();
        check("detail id", vod.get("vod_id").getAsString(), detailId);
        check("detail play_from", vod.get("vod_play_from").getAsString(), "默认");
        String playUrl = vod.get("vod_play_url").getAsString();
        check("detail play count", playUrl.split("#").length, 2);
        check("detail play first", playUrl.split("#")[0],
            "第1集$http://127.0.0.1:" + port + "/play/1.m3u8;{Referer@http://site.test/}");

        // play（带 ;{headers}）
        String play = SpiderRunner.call(SPIDER, "play", ext, "默认",
            "http://127.0.0.1:" + port + "/play/1.m3u8;{Referer@http://site.test/}", "");
        checkNoOkFalse("play", play);
        JsonObject po = GSON.fromJson(play, JsonObject.class);
        check("play url", po.get("url").getAsString(), "http://127.0.0.1:" + port + "/play/1.m3u8");
        check("play parse", po.get("parse").getAsInt(), 0);
        check("play header", po.getAsJsonObject("header").get("Referer").getAsString(), "http://site.test/");
    }

    private static void jsRuleTest() throws Exception {
        // erji 页面：模拟 setResult 占位 + addItemAfter 填内容 + deleteItem 清理
        String erjiJs = "setResult([{col_type:'blank_block', extra:{id:'anchor'}}]);\n"
            + "addItemAfter('anchor', [\n"
            + "  {title:'详情标题', img:'big.jpg', desc:'简介', content:'详细剧情', col_type:'movie_1', url:'hiker://empty'},\n"
            + "  {title:'第1集', url:'hiker://empty#noLoading#@lazyRule=js:\"https://cdn.test/v.m3u8;{Referer@https://site.test/}\"', col_type:'text_2', extra:{cls:'eps', id:'e1'}},\n"
            + "  {title:'第2集', url:'hiker://empty#noLoading#@lazyRule=js:\"https://cdn.test/v2.m3u8\"', col_type:'text_2', extra:{cls:'eps', id:'e2'}},\n"
            + "  {title:'按钮', url:'hiker://empty#noLoading#@lazyRule=js:\"hiker://empty\"', col_type:'flex_button', extra:{id:'btn'}}\n"
            + "]);\n"
            + "deleteItem('anchor');";
        JsonObject erjiPage = new JsonObject();
        erjiPage.addProperty("path", "erji");
        erjiPage.addProperty("rule", "js:" + erjiJs);
        JsonArray pages = new JsonArray();
        pages.add(erjiPage);

        JsonObject rule = new JsonObject();
        rule.addProperty("title", "JS测试");
        rule.addProperty("url", "hiker://empty##fypage");
        rule.addProperty("search_url", "hiker://empty##**##fypage");
        rule.addProperty("find_rule", "js:setResult([{title:'JS1', url:'hiker://empty101#immersiveTheme##autoCache#@rule=js:$.require(\"erji\")', img:'p.jpg', desc:'D1', extra:{id:'i1'}}]);");
        rule.addProperty("searchFind", "js:var p=MY_URL.split('##'); setResult([{title:'S:'+p[1]+':'+p[2], url:'hiker://empty101@rule=js:$.require(\"erji\")', img:'sp.jpg'}]);");
        rule.add("pages", pages);

        String key = "hiker:abc123def4567890";
        File rulesDir = new File(new File(root, "hiker"), "rules");
        if (!rulesDir.exists() && !rulesDir.mkdirs()) throw new IOException("mkdir rules failed");
        File ruleFile = new File(rulesDir, "abc123def4567890.json");
        FileOutputStream fos = new FileOutputStream(ruleFile);
        try {
            fos.write(rule.toString().getBytes(StandardCharsets.UTF_8));
        } finally {
            fos.close();
        }
        String ext = "hiker:v1;dir=" + root.getAbsolutePath() + ";key=" + key;

        // home：确认 ext 文件信封读取与 @rule= 链接透传
        String home = SpiderRunner.call(SPIDER, "home", ext, "", "", "");
        checkNoOkFalse("js home", home);
        JsonArray hl = GSON.fromJson(home, JsonObject.class).getAsJsonArray("list");
        check("js home size", hl.size(), 1);
        String vodId = hl.get(0).getAsJsonObject().get("vod_id").getAsString();
        check("js home vod_name", hl.get(0).getAsJsonObject().get("vod_name").getAsString(), "JS1");
        check("js home rule", vodId.contains("@rule=js:$.require(\"erji\")"), true);

        // search：** / fypage 替换（hiker:// 协议保留原始关键词）
        String search = SpiderRunner.call(SPIDER, "search", ext, "测试", "", "1");
        checkNoOkFalse("js search", search);
        JsonArray sl = GSON.fromJson(search, JsonObject.class).getAsJsonArray("list");
        check("js search title", sl.get(0).getAsJsonObject().get("vod_name").getAsString(), "S:测试:1");

        // detail：执行 @rule=js:$.require("erji")，验证 C11a 列表变更 + 选集提取
        String detail = SpiderRunner.call(SPIDER, "detail", ext, vodId, "", "");
        checkNoOkFalse("js detail", detail);
        JsonObject vod = GSON.fromJson(detail, JsonObject.class).getAsJsonArray("list").get(0).getAsJsonObject();
        check("js detail name", vod.get("vod_name").getAsString(), "详情标题");
        check("js detail pic", vod.get("vod_pic").getAsString(), "big.jpg");
        check("js detail content", vod.get("vod_content").getAsString(), "详细剧情");
        String plays = vod.get("vod_play_url").getAsString();
        check("js detail play count", plays.split("#").length, 2);
        check("js detail play first", plays.split("#")[0].startsWith("第1集$hiker://empty@lazyRule="), true);
        check("js detail no button", plays.contains("按钮"), false);

        // play：从详情第 1 集链接执行 lazyRule 得直链 + headers
        String ep1 = plays.split("#")[0].split("\\$", 2)[1];
        String play = SpiderRunner.call(SPIDER, "play", ext, "默认", ep1, "");
        checkNoOkFalse("js play", play);
        JsonObject po = GSON.fromJson(play, JsonObject.class);
        check("js play url", po.get("url").getAsString(), "https://cdn.test/v.m3u8");
        check("js play header", po.getAsJsonObject("header").get("Referer").getAsString(), "https://site.test/");

        // play：toast:// 返回错误信息（合法 JSON，不含 ok:false）
        String toastLink = "hiker://empty#noLoading#@lazyRule=js:\"toast://无可播地址\"";
        String err = SpiderRunner.call(SPIDER, "play", ext, "默认", toastLink, "");
        checkNoOkFalse("js play toast", err);
        check("js play toast error", GSON.fromJson(err, JsonObject.class).get("error").getAsString(), "无可播地址");
    }

    private static void errorTest() {
        String home = SpiderRunner.call(SPIDER, "home", "", "", "", "");
        checkNoOkFalse("empty ext home", home);
        check("empty ext home json", GSON.fromJson(home, JsonObject.class).getAsJsonArray("list").size(), 0);
        String play = SpiderRunner.call(SPIDER, "play", "", "默认", "", "");
        checkNoOkFalse("empty play", play);
        check("empty play url", GSON.fromJson(play, JsonObject.class).get("url").getAsString(), "");
        String bad = SpiderRunner.call(SPIDER, "home", "hiker:v1;dir=/nonexistent/hiker;key=hiker:missing", "", "", "");
        checkNoOkFalse("missing rule home", bad);
    }

    private static void checkNoOkFalse(String name, String json) {
        if (json == null || json.indexOf("\"ok\":false") >= 0) {
            throw new AssertionError(name + " 返回非法 JSON: " + json);
        }
        try {
            GSON.fromJson(json, JsonObject.class);
        } catch (Exception e) {
            throw new AssertionError(name + " 不是 JSON 对象: " + json);
        }
    }

    private static void check(String name, Object actual, Object expected) {
        if (expected == null ? actual != null : !expected.equals(actual)) {
            throw new AssertionError(name + ": expected=" + expected + " actual=" + actual);
        }
    }

    private static void deleteRecursive(File f) {
        if (f == null || !f.exists()) return;
        File[] children = f.listFiles();
        if (children != null) {
            for (File c : children) deleteRecursive(c);
        }
        f.delete();
    }
}
