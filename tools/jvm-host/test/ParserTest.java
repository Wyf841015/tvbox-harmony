import com.sun.net.httpserver.HttpServer;
import hiker.HikerItem;
import hiker.HikerRuleParser;
import hiker.HikerSession;
import hiker.HikerUrl;
import hiker.model.HikerRuleModel;

import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.List;

/** C6 离线规则流程测试（选择器 + JS + 子页面 + lazyRule + 最新章节 + preRule） */
public class ParserTest {
    private static final String LIST_HTML =
        "<div class='list'>" +
        "  <a class='item' href='/v/1.html'><img data-src='https://img/1.jpg'><span class='t'>第一部</span><em>更新至12集</em></a>" +
        "  <a class='item' href='https://e.com/v/2.html'><img data-src='https://img/2.jpg'><span class='t'>第二部</span><em>全30集</em></a>" +
        "</div>";

    private static final String SEARCH_HTML =
        "<div class='s-item'><a href='/v/1.html'><span class='t'>搜索一</span><img src='https://img/s1.jpg'></a>" +
        "<span class='d'>描述一</span><span class='c'>内容一</span></div>" +
        "<div class='s-item'><a href='https://e.com/v/2.html'><span class='t'>搜索二</span><img src='https://img/s2.jpg'></a>" +
        "<span class='d'>描述二</span><span class='c'>内容二</span></div>";

    private static final String DETAIL_HTML =
        "<div class='detail'><h1>第一部</h1><span class='info'>2026年 动作</span>" +
        "<a class='play' href='https://cdn/1.m3u8'>第1集</a><a class='play' href='https://cdn/2.m3u8'>第2集</a></div>";

    private static final String RULE =
        "{\"title\":\"测试规则\",\"type\":\"3\",\"col_type\":\"movie_2\",\"detail_col_type\":\"movie_1\"," +
        "\"url\":\"https://e.com/list/fypage.html\"," +
        "\"find_rule\":\"div.list&&a.item;span.t&&Text;img&&Attr data-src;em&&Text;href==>div.detail&&h1&&Text\"," +
        "\"search_url\":\"https://e.com/search?wd=**\"," +
        "\"searchFind\":\".s-item;.t&&Text;a&&href;.d&&Text;.c&&Text;img&&src\"," +
        "\"preRule\":\"log('pre-run');\"," +
        "\"last_chapter_rule\":\"js: setResult('第12集');\"," +
        "\"pages\":\"[{\\\"path\\\":\\\"detail\\\",\\\"rule\\\":\\\"div.detail;h1&&Text;;.info&&Text;a.play&&href\\\",\\\"type\\\":\\\"text_2\\\"}]\"}";

    public static void main(String[] args) throws Exception {
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/page", ex -> {
            byte[] b = DETAIL_HTML.getBytes(StandardCharsets.UTF_8);
            ex.getResponseHeaders().set("Content-Type", "text/html; charset=utf-8");
            ex.sendResponseHeaders(200, b.length);
            OutputStream os = ex.getResponseBody();
            os.write(b);
            os.close();
        });
        server.start();
        String base = "http://127.0.0.1:" + server.getAddress().getPort();
        try {
            selectorListTest(base);
            jsListTest(base);
            selectorSearchTest(base);
            jsSearchTest(base);
            detailTest(base);
            lazyRuleTest(base);
            pageTest();
            lastChapterAndPreTest(base);
            urlTest();
        } finally {
            server.stop(0);
        }
        System.out.println("ParserTest: ALL PASS");
    }

    private static void selectorListTest(String base) {
        String pageUrl = base + "/list/2.html";
        List<HikerItem> items = HikerRuleParser.parseList(
            "div.list&&a.item;span.t&&Text;img&&Attr data-src;em&&Text;href==>div.detail&&h1&&Text",
            LIST_HTML, pageUrl, RULE, "home", 2, "", "", "", "", "movie_2", false);
        check("list size", items.size(), 2);
        HikerItem a = items.get(0);
        check("title", a.title, "第一部");
        check("pic", a.pic, "https://img/1.jpg");
        check("desc", a.desc, "更新至12集");
        check("url", a.url, base + "/v/1.html@rule=div.detail&&h1&&Text");
        check("colType", a.colType, "movie_2");
        check("url2", items.get(1).url, "https://e.com/v/2.html@rule=div.detail&&h1&&Text");
    }

    private static void jsListTest(String base) {
        String rule = "js: setResult({data:[{title: MY_RULE.title + '-' + MY_TYPE + '-' + MY_PAGE + '-' + MY_URL," +
            " url: 'https://e.com/play/1', pic_url: 'https://img/p.jpg', desc: 'd', col_type: 'movie_2'}]});";
        List<HikerItem> items = HikerRuleParser.parseList(rule, "<html></html>", base + "/list/1.html", RULE,
            "home", 1, "", "动作", "https://e.com/act", "", "movie_2", false);
        check("js list size", items.size(), 1);
        check("js title", items.get(0).title, "测试规则-home-1-" + base + "/list/1.html");
        check("js pic", items.get(0).pic, "https://img/p.jpg");
        check("js colType", items.get(0).colType, "movie_2");
    }

    private static void selectorSearchTest(String base) {
        List<HikerItem> items = HikerRuleParser.parseSearch(
            ".s-item;.t&&Text;a&&href;.d&&Text;.c&&Text;img&&src",
            SEARCH_HTML, base + "/search?wd=x", RULE, 1, "关键字", "");
        check("search size", items.size(), 2);
        HikerItem a = items.get(0);
        check("search title", a.title, "搜索一");
        check("search url", a.url, base + "/v/1.html");
        check("search desc", a.desc, "测试规则");
        check("search descMore", a.descMore, "描述一");
        check("search content", a.content, "内容一");
        check("search pic", a.pic, "https://img/s1.jpg");
        check("search colType", a.colType, "video");
    }

    private static void jsSearchTest(String base) {
        String rule = "js: setSearchResult({data:[{title: '结果-' + MY_KEYWORD + '-' + MY_TYPE, url: 'https://e.com/v/9', desc: 'dd', pic_url: 'pp'}]});";
        List<HikerItem> items = HikerRuleParser.parseSearch(rule, "<html></html>", base + "/search?wd=k", RULE,
            1, "海阔", "");
        check("js search size", items.size(), 1);
        check("js search title", items.get(0).title, "结果-海阔-search");
        check("js search url", items.get(0).url, "https://e.com/v/9");
        check("js search descMore", items.get(0).descMore, "dd");
        check("js search pic", items.get(0).pic, "pp");
        check("js search colType", items.get(0).colType, "video");
    }

    private static void detailTest(String base) {
        List<HikerItem> items = HikerRuleParser.parseDetail(
            "div.detail;h1&&Text;;span.info&&Text", DETAIL_HTML, base + "/v/1.html", RULE, "", "movie_1");
        check("detail size", items.size(), 1);
        check("detail title", items.get(0).title, "第一部");
        check("detail desc", items.get(0).desc, "2026年 动作");
        check("detail colType", items.get(0).colType, "movie_1");

        List<HikerItem> items2 = HikerRuleParser.parseDetail(
            "div.detail;h1&&Text;;.info&&Text;a.play&&href;text_2", DETAIL_HTML, base + "/v/1.html", RULE, "", "movie_1");
        check("detail2 size", items2.size(), 1);
        check("detail2 colType", items2.get(0).colType, "text_2");
        check("detail2 url", items2.get(0).url, "https://cdn/1.m3u8");
        check("detail2 title", items2.get(0).title, "第一部");
    }

    private static void lazyRuleTest(String base) {
        String realUrl = base + "/page";
        String js = HikerRuleParser.resolveLazyRule(".js: 'X' + input", realUrl, RULE, "");
        check("lazy js", js, "X" + realUrl);
        String sel = HikerRuleParser.resolveLazyRule("a.play,1&&href", realUrl, RULE, "");
        check("lazy selector", sel, "https://cdn/2.m3u8");
    }

    private static void pageTest() {
        HikerRuleModel model = new HikerRuleModel(RULE);
        check("pages size", model.getPages().size(), 1);
        check("page path", model.getPages().get(0).path, "detail");
        check("page rule", model.getPages().get(0).rule, "div.detail;h1&&Text;;.info&&Text;a.play&&href");
        HikerRuleParser.PageResult pr = HikerRuleParser.parsePage(RULE, "hiker://page/detail?url=https://e.com/v/1", null);
        check("page colType", pr.colType, "text_2");
        check("page url", pr.url, "https://e.com/v/1");
        check("page rule", pr.rule, "div.detail;h1&&Text;;.info&&Text;a.play&&href");
    }

    private static void lastChapterAndPreTest(String base) {
        String lc = HikerRuleParser.parseLastChapter("js: setResult('第12集');", "<html></html>", base + "/v/1", RULE, "");
        check("lastChapter js", lc, "第12集");
        String lc2 = HikerRuleParser.parseLastChapter("h1&&Text", DETAIL_HTML, base + "/v/1", RULE, "");
        check("lastChapter sel", lc2, "第一部");
        HikerSession pre = HikerRuleParser.runPreRule(RULE, base + "/list/1.html", "preHome", "");
        check("pre error", pre.getError(), null);
        check("pre log", pre.getLogs().contains("测试规则: pre-run"), true);
    }

    private static void urlTest() {
        check("clearTag", HikerUrl.clearTag("https://e.com/v#noLoading#?a=1"), "https://e.com/v?a=1");
        HikerUrl.RuleSplit s = HikerUrl.split("https://e.com/v/1@lazyRule=a&&href@rule=div;span&&Text");
        check("split url", s.url, "https://e.com/v/1");
        check("split lazy", s.lazyRule, "a&&href");
        check("split rule", s.rule, "div;span&&Text");
        check("codeAndHeader", HikerUrl.codeAndHeader("https://e.com/v;get;GBK;{A@1}"), ";get;GBK;{A@1}");
        check("video", HikerUrl.isVideoOrMusic("https://cdn/1.m3u8;{Cookie@a=1}"), true);
        check("not video", HikerUrl.isVideoOrMusic("https://cdn/1.jpg"), false);
        check("image", HikerUrl.isImage("https://cdn/1.JPG?x=1"), true);
    }

    private static void check(String name, Object actual, Object expected) {
        if (expected == null) {
            if (actual != null) throw new AssertionError(name + ": expected=null actual=" + actual);
            return;
        }
        if (!String.valueOf(expected).equals(String.valueOf(actual))) {
            throw new AssertionError(name + ": expected=" + expected + " actual=" + actual);
        }
    }
}
