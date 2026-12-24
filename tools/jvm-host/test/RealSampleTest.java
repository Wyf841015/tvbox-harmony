import com.github.catvod.spider.HikerRule;
import com.google.gson.Gson;
import com.google.gson.GsonBuilder;
import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

import java.io.File;
import java.io.FileOutputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

/**
 * C12 真实规则样本 4（TyrantG/hikerViewRules/VIDEO/400.js 风格）：
 * 本地 HTTP fixture 验证 pdfa/pdfh/pd、$(...).lazyRule、getMyVar/putMyVar、getResCode、
 * 数组解构、const/箭头函数、setResult 与详情选集/播放映射，不依赖外网。
 */
public class RealSampleTest {
    private static final Gson GSON = new GsonBuilder().disableHtmlEscaping().create();
    private static final String SPIDER = "com.github.catvod.spider.HikerRule";
    private static int passed = 0;

    private static final String JS400 =
        "const baseParse = _ => {\n" +
        "  let d = []\n" +
        "  let [url, page] = MY_URL.split('##')\n" +
        "  const class_url = getMyVar('400.tyrantgenesis.class_url')\n" +
        "  if (class_url !== MY_RULE.class_url) {\n" +
        "    clearMyVar('400.tyrantgenesis.url')\n" +
        "    putMyVar('400.tyrantgenesis.class_url', MY_RULE.class_url)\n" +
        "  }\n" +
        "  url = getMyVar('400.tyrantgenesis.url', url)\n" +
        "  url = url.replace('.html', '-'+page+'.html')\n" +
        "  const html = fetch(url)\n" +
        "  if (parseInt(page) === 1) {\n" +
        "    const category = pdfa(html, '.gm-meta&&a')\n" +
        "    category.forEach(cate => {\n" +
        "      let className = pdfh(cate, 'a&&class')\n" +
        "      let title = pdfh(cate, 'a&&Text')\n" +
        "      d.push({\n" +
        "        title: className === 'on' ? '““””<b><span style=\"color: #1cb96f\">'+title+\"</span></b>\" : title,\n" +
        "        url: $(pd(cate, 'a&&href')).lazyRule(() => {\n" +
        "          putMyVar('400.tyrantgenesis.url', input)\n" +
        "          refreshPage(true)\n" +
        "          return \"hiker://empty\"\n" +
        "        }),\n" +
        "        col_type: 'scroll_button',\n" +
        "      })\n" +
        "    })\n" +
        "    d.push({ col_type: 'blank_block' })\n" +
        "  }\n" +
        "  const list = pdfa(html, '.gm-list&&.item')\n" +
        "  list.forEach(item => {\n" +
        "    let pic_url = pdfh(item, 'img&&data-src')\n" +
        "    d.push({\n" +
        "      title: pdfh(item, '.info&&.title&&Text'),\n" +
        "      desc: pdfh(item, '.tag2&&Text'),\n" +
        "      pic_url: pic_url.startsWith('http') ? pic_url : 'https:'+pic_url,\n" +
        "      url: pd(item, '.title&&href')+'#immersiveTheme#',\n" +
        "      col_type: 'movie_3_marquee',\n" +
        "    })\n" +
        "  })\n" +
        "  setResult(d);\n" +
        "}\n" +
        "const secParse = _ => {\n" +
        "  let d = [];\n" +
        "  const html = getResCode()\n" +
        "  const video_info = pdfh(html, '.gm-vod&&Html')\n" +
        "  const video_content = pdfa(video_info, '.more&&.info')\n" +
        "  d.push({\n" +
        "    title: video_content.filter((item, index) => index < 3).map(item => pdfh(item, '.info&&Text')).join('\\n'),\n" +
        "    desc: pdfh(video_content[video_content.length - 1], '.info&&Text'),\n" +
        "    url: MY_URL,\n" +
        "    pic_url: pd(video_info, 'img&&src'),\n" +
        "    col_type: 'movie_1_vertical_pic_blur',\n" +
        "  })\n" +
        "  const video_source_json = html.match(/var post = (.*?);/)[1]\n" +
        "  const video_source = JSON.parse(video_source_json).vods\n" +
        "  video_source.forEach(source => {\n" +
        "    let list = source.source\n" +
        "    d.push({ title: source.name, url: list[0][1], col_type: 'avatar' })\n" +
        "    list.forEach(item => {\n" +
        "      d.push({ title: item[0], url: item[1], col_type: 'text_3' })\n" +
        "    })\n" +
        "  })\n" +
        "  setResult(d);\n" +
        "}\n";

    public static void main(String[] args) throws Exception {
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        int port = server.getAddress().getPort();
        String base = "http://127.0.0.1:" + port;
        final String homeHtml =
            "<div class='gm-meta'><a class='on' href='" + base + "/index.html'>全部</a>"
            + "<a href='" + base + "/cat/2.html'>电影</a></div>"
            + "<div class='gm-list'><div class='item'>"
            + "<img data-src='//img.test/p1.jpg'>"
            + "<div class='info'><a class='title' href='" + base + "/detail/1'>测试影片</a>"
            + "<div class='tag2'>HD</div></div></div></div>";
        final String detailHtml =
            "<div class='gm-vod'><img src='" + base + "/cover.jpg'>"
            + "<div class='more'><div class='info'>测试影片</div><div class='info'>剧情简介</div><div class='info'>87分钟</div></div></div>"
            + "<script>var post = {\"vods\":[{\"name\":\"线路A\",\"source\":[[\"第1集\",\"" + base + "/play/1.m3u8\"],[\"第2集\",\"" + base + "/play/2.m3u8\"]]}]};</script>";
        server.createContext("/", ex -> {
            String path = ex.getRequestURI().getPath();
            byte[] body = (path.startsWith("/detail/") ? detailHtml : homeHtml).getBytes(StandardCharsets.UTF_8);
            ex.getResponseHeaders().add("Content-Type", "text/html; charset=UTF-8");
            ex.sendResponseHeaders(200, body.length);
            try (OutputStream os = ex.getResponseBody()) { os.write(body); }
        });
        server.start();
        try {
            File root = Files.createTempDirectory("hiker-400").toFile();
            File rulesDir = new File(new File(root, "hiker"), "rules");
            rulesDir.mkdirs();
            JsonObject rule = new JsonObject();
            rule.addProperty("title", "400样本");
            rule.addProperty("url", base + "/index.html##fypage");
            rule.addProperty("class_name", "电影&剧集");
            rule.addProperty("class_url", base + "/index.html##fypage&" + base + "/index.html##fypage");
            rule.addProperty("find_rule", "js:\n" + JS400 + "\nbaseParse();");
            rule.addProperty("detail_find_rule", "js:\n" + JS400 + "\nsecParse();");
            rule.addProperty("search_url", base + "/index.html##fypage?q=**");
            rule.addProperty("searchFind", "js:\n" + JS400 + "\nbaseParse();");
            FileOutputStream fos = new FileOutputStream(new File(rulesDir, "sample400.json"));
            try { fos.write(rule.toString().getBytes(StandardCharsets.UTF_8)); } finally { fos.close(); }
            String ext = "hiker:v1;dir=" + root.getAbsolutePath() + ";key=hiker:sample400";

            String home = SpiderRunner.call(SPIDER, "home", ext, "", "", "");
            checkNoOkFalse("400 home", home);
            JsonObject ho = GSON.fromJson(home, JsonObject.class);
            JsonArray classes = ho.getAsJsonArray("class");
            check("400 class size", classes.size(), 2);
            JsonArray hl = ho.getAsJsonArray("list");
            check("400 home size", hl.size(), 3);
            check("400 home cat", hl.get(0).getAsJsonObject().get("vod_name").getAsString().contains("全部"), true);
            check("400 home lazyRule", hl.get(0).getAsJsonObject().get("vod_id").getAsString().contains("@lazyRule="), true);
            JsonObject video = hl.get(2).getAsJsonObject();
            check("400 home title", video.get("vod_name").getAsString(), "测试影片");
            check("400 home pic", video.get("vod_pic").getAsString(), "https://img.test/p1.jpg");
            check("400 home desc", video.get("vod_remarks").getAsString(), "HD");

            String category = SpiderRunner.call(SPIDER, "category", ext, base + "/index.html##fypage", "1", "");
            checkNoOkFalse("400 category", category);
            check("400 category size", GSON.fromJson(category, JsonObject.class).getAsJsonArray("list").size(), 3);

            String search = SpiderRunner.call(SPIDER, "search", ext, "测试", "", "1");
            checkNoOkFalse("400 search", search);
            check("400 search size", GSON.fromJson(search, JsonObject.class).getAsJsonArray("list").size(), 3);

            String detail = SpiderRunner.call(SPIDER, "detail", ext, video.get("vod_id").getAsString(), "", "");
            checkNoOkFalse("400 detail", detail);
            JsonObject vod = GSON.fromJson(detail, JsonObject.class).getAsJsonArray("list").get(0).getAsJsonObject();
            check("400 detail content", vod.get("vod_content").getAsString(), "87分钟");
            String plays = vod.get("vod_play_url").getAsString();
            check("400 detail play count", plays.split("#").length, 2);
            check("400 detail ep1", plays, "第1集$" + base + "/play/1.m3u8#第2集$" + base + "/play/2.m3u8");

            String play = SpiderRunner.call(SPIDER, "play", ext, "默认", base + "/play/1.m3u8", "");
            checkNoOkFalse("400 play", play);
            check("400 play url", GSON.fromJson(play, JsonObject.class).get("url").getAsString(), base + "/play/1.m3u8");
            System.out.println("RealSampleTest ALL PASS (" + passed + ")");
        } finally {
            server.stop(0);
        }
    }

    private static void check(String name, Object actual, Object expected) {
        if (!String.valueOf(expected).equals(String.valueOf(actual))) {
            throw new AssertionError(name + " expected=" + expected + " actual=" + actual);
        }
        passed++;
    }

    private static void checkNoOkFalse(String name, String json) {
        if (json == null || json.contains("\"ok\":false")) throw new AssertionError(name + " -> " + json);
    }
}
