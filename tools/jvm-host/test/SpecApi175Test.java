import hiker.HikerRuntime;
import hiker.HikerSession;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/** 官方 8.83 规格 175 个可见名对齐后的离线验收测试（无外网依赖） */
public class SpecApi175Test {
    private static final String RULE =
        "{\"title\":\"规格对齐测试\",\"version\":1,\"type\":\"3\"}";
    private static final String HTML =
        "<html><body><div id='box'><ul class='list'>"
        + "<li><a href='/v/1'>甲</a><img src='/p/1.jpg'><span class='ad'>广告</span></li>"
        + "<li><a href='/v/2'>乙</a><img src='/p/2.jpg'><span class='ad'>广告</span></li>"
        + "</ul></div></body></html>";

    public static void main(String[] args) {
        htmlParserTest();
        jsonAndUaTest();
        aliasAndSemanticTest();
        degradationTest();
        System.out.println("SpecApi175Test: ALL PASS");
    }

    private static HikerSession run(String js) {
        return new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/list")
            .setType("home").runScript(js);
    }

    private static void htmlParserTest() {
        // _pdfh：&& 链、非末段自动 :eq(0)、-- 排除选择器
        HikerSession s = run(
            "var h = " + quote(HTML) + ";\n"
            + "setStrResult(["
            + "_pdfh(h, '#box&&.list--.ad&&li&&a'),"
            + "_pd(h, '#box&&.list--.ad&&li&&a[href]', 'https://e.com/list'),"
            + "_pdfa(h, '#box&&.list--.ad&&li').length,"
            + "_pdfl(h, '#box&&.list--.ad&&li', 'a', 'a[href]', 'https://e.com/list').length"
            + "].join('|'));");
        check("_pdfh/_pd/_pdfa/_pdfl error", s.getError(), null);
        check("_pdfh + _pd + counts", s.getStrResult(), "甲|https://e.com/v/1|2|2");

        // _pdfa 返回 outerHTML 数组 JSON；空命中返回 '[]'（由 JSON.parse 得到空数组）
        HikerSession s2 = run(
            "var h = " + quote(HTML) + ";\n"
            + "setStrResult((_pdfa(h, '#box&&.list--.ad&&li')[0].indexOf('甲') >= 0) + '|' + _pdfa(h, '#not-exist').length);");
        check("_pdfa empty error", s2.getError(), null);
        check("_pdfa outerHtml", s2.getStrResult(), "true|0");
    }

    private static void jsonAndUaTest() {
        HikerSession s = run(
            "setStrResult(["
            + "toCorrectJSONString(\"{a:'1',b:2,}\"),"
            + "toCorrectJSONString('[1,2]'),"
            + "JSON.parse(getUaObject()).mobileUa.indexOf('Android') >= 0,"
            + "getColTypes().length,"
            + "getColTypes().indexOf('big_blank_block') >= 0"
            + "].join('|'));");
        check("json/ua error", s.getError(), null);
        check("json/ua/colTypes", s.getStrResult(), "{\"a\":\"1\",\"b\":2}|null|true|55|true");

        HikerSession s2 = run(
            "putVar2('k2', {a:1}); cacheCode('var x = 1;');"
            + "setStrResult((JSON.parse(getVar('k2')).a == 1) + '|' + (getJsPlugin().indexOf('$.fn') >= 0) + '|' + typeof getJsLazyPlugin());");
        check("putVar2/cacheCode error", s2.getError(), null);
        check("putVar2/getJsPlugin", s2.getStrResult(), "true|true|string");
    }

    private static void aliasAndSemanticTest() {
        HikerSession s = run(
            "setStrResult(["
            + "typeof ewr, typeof fcbw, typeof getAppVersion, getAppVersion(),"
            + "typeof refresh, typeof refreshPage, typeof setPageReverse"
            + "].join('|'));");
        check("alias error", s.getError(), null);
        check("alias/version", s.getStrResult(), "function|function|function|883|function|function|function");

        // refresh 兼容取向：绑定 setPageReverse
        HikerSession s2 = run("refresh(); setStrResult(__hiker('isPageReversed') + '');");
        check("refresh alias error", s2.getError(), null);
        check("refresh alias binds reverse", s2.getStrResult(), "true");

        // refresh(false) 不倒序
        HikerSession s3 = run("refresh(false); setStrResult(__hiker('isPageReversed') + '');");
        check("refresh(false) error", s3.getError(), null);
        check("refresh(false) keeps order", s3.getStrResult(), "false");
    }

    private static void degradationTest() {
        HikerSession s = run(
            "setStrResult(["
            + "typeof addWebProxyRule, typeof removeWebProxyRule, typeof refreshWebProxyRule,"
            + "typeof png2Ts, typeof refreshReadData, typeof refreshVideoSource,"
            + "typeof findJavaClass, typeof getCurrentActivity, typeof getEpubContent0,"
            + "typeof proxyClearM3u8, typeof checkPrivacyPassword, typeof getPrivacyPasswordLen,"
            + "typeof isLogin, typeof justTestSign, typeof copyFiles, typeof closeMe"
            + "].join('|'));");
        check("degradation error", s.getError(), null);
        List<String> expected = new ArrayList<String>(Arrays.asList(
            "function", "function", "function", "function", "function", "function",
            "function", "function", "function", "function", "function", "function",
            "function", "function", "function", "function"));
        check("degradation count", s.getStrResult().split("\\|").length, expected.size());
        for (int i = 0; i < expected.size(); i++) {
            check("degradation[" + i + "]", s.getStrResult().split("\\|")[i], expected.get(i));
        }
        HikerSession s2 = run("setStrResult(isLogin() + '|' + checkPrivacyPassword('x') + '|' + getPrivacyPasswordLen() + '|' + copyFiles('a','b'));");
        check("degradation values error", s2.getError(), null);
        check("degradation values", s2.getStrResult(), "true|true|0|0");
    }

    private static String quote(String s) {
        return "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"") + "\"";
    }

    private static void check(String label, Object actual, Object expected) {
        if (expected == null ? actual != null : !expected.equals(actual)) {
            throw new AssertionError(label + ": expected=" + expected + " actual=" + actual);
        }
    }
}
