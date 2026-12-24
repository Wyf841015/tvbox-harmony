import hiker.HikerSelector;
import org.jsoup.Jsoup;
import org.jsoup.nodes.Element;

/** C5 离线选择器测试（不依赖外网） */
public class SelectorTest {
    private static final String HTML =
        "<div class='list'>" +
        "  <a class='item' href='/v/1.html'><span class='t'>海阔 视界</span><em>更新至12集</em></a>" +
        "  <a class='item' href='https://cdn.example.com/2.jpg' data-src='https://cdn.example.com/p2.jpg'><span class='t'>第二部</span></a>" +
        "  <a class='ad' href='/ad.html'>广告</a>" +
        "</div>";

    public static void main(String[] args) {
        Element root = Jsoup.parse(HTML);
        String list = "div.list && a.item -- .ad";
        // selectElements 不解析 --，先按真实语义用 && + selectElements
        Element listEl = HikerSelector.getTrueElement("div.list", root);
        check("a.item", HikerSelector.selectElements(listEl, "a.item").size(), 2);
        check("a.item,0:1", HikerSelector.selectElements(listEl, "a.item,0:1").size(), 1);
        check("a.item||a.ad", HikerSelector.selectElements(listEl, "a.item||a.ad").size(), 3);
        Element first = HikerSelector.selectElements(listEl, "a.item").get(0);
        Element second = HikerSelector.selectElements(listEl, "a.item").get(1);
        check("text+concat", HikerSelector.getTextByRule(first, "span.t&&Text+'-'+em&&Text", null), "海阔 视界-更新至12集");
        check("attr", HikerSelector.getUrlByRule("https://example.com/", first, "href", null), "https://example.com/v/1.html");
        check("attr absolute", HikerSelector.getUrlByRule("https://example.com/", second, "Attr data-src", null), "https://cdn.example.com/p2.jpg");
        check("parseDomForList", HikerSelector.parseDomForList(HTML, "div.list&&a.item").size(), 2);
        check("parseDomForList ad", HikerSelector.parseDomForList(HTML, "div.list&&a.ad").size(), 1);
        // `&&` 拆分在 parseDomForList/getTextByRule 层完成，getTrueElement 只处理单段内的 `--`
        check("exclude em", HikerSelector.selectElements(HikerSelector.getTrueElement("a.item--em", listEl), "em").size(), 0);
        check("fypage", HikerSelector.parsePageClassUrl("https://e.com/list/fypage.html", 3,
            "动作", "", "", "", "class"), "https://e.com/list/3.html");
        check("fypage@*2", HikerSelector.parsePageClassUrl("https://e.com/fypage@*2@/list.html", 3,
            "动作", "", "", "", "class"), "https://e.com/6/list.html");
        check("js post", HikerSelector.getTextByRule(first, "span.t&&Text.js:('X'+input)", (js, in) -> "X" + in),
            "X海阔 视界");
        System.out.println("SelectorTest: ALL PASS");
    }

    private static void check(String name, Object actual, Object expected) {
        if (!String.valueOf(expected).equals(String.valueOf(actual))) {
            throw new AssertionError(name + ": expected=" + expected + " actual=" + actual);
        }
    }
}
