import hiker.HikerRuntime;
import hiker.HikerSession;

import java.util.List;
import java.util.Map;

/** C2/C3 离线运行时测试（不依赖外网） */
public class RuntimeTest {
    private static final String RULE =
        "{\"title\":\"测试规则\",\"version\":1,\"type\":\"3\",\"search_url\":\"https://e.com/s?wd=fyclass\"}";

    public static void main(String[] args) {
        homeResultTest();
        helperApiTest();
        errorAndPreResultTest();
        searchResultTest();
        setResultTypeDispatchTest();
        sandboxBlockTest();
        evalJsTest();
        timeoutTest();
        System.out.println("RuntimeTest: ALL PASS");
    }

    private static void homeResultTest() {
        HikerRuntime rt = new HikerRuntime()
            .setRuleJson(RULE)
            .setUrl("https://e.com/list?wd=abc")
            .setType("home")
            .setPage("2")
            .setKeyword("关键字")
            .setClassName("动作")
            .setClassUrl("https://e.com/act");
        HikerSession s = rt.runScript(
            "setResult({data:[{title: MY_RULE.title, url: MY_URL, pic_url: 'p.jpg', desc: MY_TYPE + '|' + MY_PAGE + '|' + MY_KEYWORD + '|' + MY_CLASS_NAME + '|' + MY_CLASS_URL, extra: {k: 1}, col_type: 'movie'}]});\n" +
            "log('hello');\n" +
            "setStrResult('home:' + (MOBILE_UA.indexOf('Android') >= 0) + ':' + (PC_UA.indexOf('Windows') >= 0) + ':' + (MY_HOME === 'https://e.com/') + ':' + (MY_TICKET.length > 0));");
        check("home error", s.getError(), null);
        List<Map<String, Object>> items = s.getHomeResults();
        check("home size", items.size(), 1);
        Map<String, Object> it = items.get(0);
        check("title", it.get("title"), "测试规则");
        check("url", it.get("url"), "https://e.com/list?wd=abc");
        check("pic", it.get("pic"), "p.jpg");
        check("desc", it.get("desc"), "home|2|关键字|动作|https://e.com/act");
        check("col_type", it.get("col_type"), "movie");
        check("extra", it.get("extra"), "{k=1.0}");
        check("log", s.getLogs().contains("测试规则: hello"), true);
        check("str", s.getStrResult(), "home:true:true:true:true");
    }

    private static void helperApiTest() {
        HikerRuntime rt = new HikerRuntime()
            .setRuleJson(RULE)
            .setUrl("https://e.com/list?wd=%E5%8A%A8%E7%94%BB？？x&y=1;POST;GBK")
            .setType("string")
            .setInput("RAW_INPUT");
        HikerSession s = rt.runScript(
            "setStrResult(getResCode() + '|' + getParam('wd') + '|' + getParam('none', 'def') + '|' + getUrl() + '|' + getHome() + '|' + (getRule().indexOf('测试规则') >= 0) + '|' + getCode());");
        check("helper error", s.getError(), null);
        check("helper str", s.getStrResult(),
            "RAW_INPUT|%E5%8A%A8%E7%94%BB?x|def|https://e.com/list?wd=%E5%8A%A8%E7%94%BB？？x&y=1;POST;GBK|https://e.com/|true|RAW_INPUT");
    }

    private static void errorAndPreResultTest() {
        HikerRuntime rt = new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/");
        HikerSession s = rt.runScript("setPreResult({a: 1}); setError('boom');");
        check("preResult", ((Map<?, ?>) s.getPreResult()).get("a"), 1.0);
        check("error contains title", s.getError().contains("测试规则"), true);
        check("error contains boom", s.getError().contains("boom"), true);
    }

    private static void searchResultTest() {
        HikerRuntime rt = new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/").setType("search");
        HikerSession s = rt.runScript("setSearchResult([{title: 't', url: 'u', img: 'i', desc: 'd', extra: 'e'}]);");
        check("search error", s.getError(), null);
        List<Map<String, Object>> items = s.getSearchResults();
        check("search size", items.size(), 1);
        check("search title", items.get(0).get("title"), "t");
        check("search pic", items.get(0).get("pic"), "i");
        check("search descMore", items.get(0).get("descMore"), "d");
        check("search col_type", items.get(0).get("col_type"), "video");
    }

    private static void setResultTypeDispatchTest() {
        HikerRuntime rt = new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/").setType("search");
        HikerSession s = rt.runScript("setResult({data:[{title: 'a', url: 'b'}]});");
        check("dispatch search error", s.getError(), null);
        check("dispatch search size", s.getSearchResults().size(), 1);
        check("dispatch home size", s.getHomeResults().size(), 0);

        HikerRuntime rt2 = new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/").setType("lastChapter");
        HikerSession s2 = rt2.runScript("setResult('第一章');");
        check("dispatch lastChapter error", s2.getError(), null);
        check("dispatch lastChapter str", s2.getStrResult(), "第一章");
    }

    private static void sandboxBlockTest() {
        HikerRuntime rt = new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/");
        HikerSession s = rt.runScript(
            "var types = typeof java + ',' + typeof Packages + ',' + typeof javax + ',' + typeof loadClass;\n" +
            "try { java.lang.Runtime.getRuntime().exec('echo hacked'); setStrResult('LEAK'); } catch (e) { setStrResult(types); }");
        check("sandbox no leak", s.getStrResult(), "undefined,undefined,undefined,undefined");
        check("sandbox error", s.getError(), null);

        HikerSession s2 = rt.runScript("__hiker('getClass');");
        check("unknown api no crash", s2.getStrResult(), null);
        check("unknown api error", s2.getError().contains("不支持的 Hiker API"), true);
    }

    private static void evalJsTest() {
        HikerRuntime rt = new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/");
        check("evalJs 1+2", rt.evalJs("1+2"), "3");
        HikerRuntime rt2 = new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/").setInput("abc");
        check("evalJs input", rt2.evalJs("input + 'X'"), "abcX");
        check("evalJs api", rt.evalJs("getHome()"), "https://e.com/");
    }

    private static void timeoutTest() {
        long t0 = System.currentTimeMillis();
        HikerRuntime rt = new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/").setTimeoutMs(300);
        String r = rt.evalJs("while(true){}");
        long cost = System.currentTimeMillis() - t0;
        check("timeout result", r.startsWith("error:"), true);
        check("timeout cost < 5000ms", cost < 5000, true);
    }

    private static void check(String name, Object actual, Object expected) {
        boolean ok;
        if (expected == null) {
            ok = actual == null;
        } else {
            ok = String.valueOf(expected).equals(String.valueOf(actual));
        }
        if (!ok) {
            throw new AssertionError(name + ": expected=" + expected + " actual=" + actual);
        }
    }
}
