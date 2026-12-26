import com.github.catvod.spider.HikerRule;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.sun.net.httpserver.HttpServer;

import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;

/** video:// 网页嗅探离线测试（本地 HttpServer，不依赖外网） */
public class VideoSniffTest {
    private static final String SPIDER = "com.github.catvod.spider.HikerRule";
    private static String base;

    public static void main(String[] args) throws Exception {
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        base = "http://127.0.0.1:" + server.getAddress().getPort();
        server.createContext("/escaped", ex -> send(ex,
            "<script>var cfg={\"url\":\"https:\\/\\/cdn.example.com\\/v\\/a\\/index.m3u8\"};</script>"));
        server.createContext("/voddetail/1.html", ex -> send(ex,
            "<ul><li class='active' data-href='/vodplay/1-1-1.html'>播放</li></ul>"));
        server.createContext("/vodplay/1-1-1.html", ex -> send(ex,
            "<script>{\"url\":\"https:\\/\\/media.example.com\\/x.m3u8?a=1&amp;b=2\"}</script>"));
        server.createContext("/frame", ex -> send(ex,
            "<iframe src='//127.0.0.1:" + server.getAddress().getPort() + "/inner.html'></iframe>"));
        server.createContext("/inner.html", ex -> send(ex,
            "<script>playerConfig = {\"file\":\"/video/movie.mp4\"};</script>"));
        server.createContext("/loop1", ex -> send(ex, "<a href='/loop2'>next</a>"));
        server.createContext("/loop2", ex -> send(ex, "<a href='/loop1'>prev</a>"));
        server.createContext("/imgonly", ex -> send(ex,
            "<img src='https://cdn.example.com/pic.jpg'><script src='/a.js'></script>"));
        server.start();
        try {
            escapedJsonUrl();
            detailToPlayPage();
            iframeAndRelative();
            rejectLoopAndNonMedia();
            System.out.println("VideoSniffTest: ALL PASS");
        } finally {
            server.stop(0);
        }
    }

    private static String play(String page) {
        return SpiderRunner.call(SPIDER, "play", "", "", "video://" + page, "");
    }

    private static JsonObject parse(String raw) {
        return JsonParser.parseString(raw).getAsJsonObject();
    }

    private static void check(boolean cond, String msg) {
        if (!cond) throw new AssertionError(msg);
    }

    private static void escapedJsonUrl() {
        JsonObject o = parse(play(base + "/escaped"));
        check("https://cdn.example.com/v/a/index.m3u8".equals(o.get("url").getAsString()),
            "escaped json url: " + o);
        check("0".equals(String.valueOf(o.get("parse"))), "parse=0");
    }

    private static void detailToPlayPage() {
        JsonObject o = parse(play(base + "/voddetail/1.html"));
        check("https://media.example.com/x.m3u8?a=1&b=2".equals(o.get("url").getAsString()),
            "detail -> play page: " + o);
    }

    private static void iframeAndRelative() {
        JsonObject o = parse(play(base + "/frame"));
        check((base + "/video/movie.mp4").equals(o.get("url").getAsString()),
            "iframe + relative: " + o);
    }

    private static void rejectLoopAndNonMedia() {
        JsonObject o1 = parse(play(base + "/loop1"));
        check(o1.get("url").getAsString().isEmpty() && o1.has("error"), "loop rejected: " + o1);
        JsonObject o2 = parse(play(base + "/imgonly"));
        check(o2.get("url").getAsString().isEmpty() && o2.has("error"), "non-media rejected: " + o2);
    }

    private static void send(com.sun.net.httpserver.HttpExchange ex, String html) throws java.io.IOException {
        byte[] b = html.getBytes(StandardCharsets.UTF_8);
        ex.getResponseHeaders().add("Content-Type", "text/html; charset=utf-8");
        ex.sendResponseHeaders(200, b.length);
        ex.getResponseBody().write(b);
        ex.close();
    }
}
