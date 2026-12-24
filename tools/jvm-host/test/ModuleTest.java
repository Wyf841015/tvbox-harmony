import hiker.HikerProtocol;
import hiker.HikerRuleParser;
import hiker.HikerRuntime;
import hiker.HikerSession;
import hiker.HikerStore;

import java.io.File;
import java.nio.file.Files;

/** C9 协议/页面/模块离线测试（$.require/$.exports/storage0/Hikerurl/页面路由/协议分类/UI 降级） */
public class ModuleTest {
    private static final String RULE = "{"
        + "\"title\":\"模块测试\",\"version\":1,\"type\":\"3\","
        + "\"url\":\"https://e.com/\",\"search_url\":\"https://e.com/s?wd=fyclass\","
        + "\"pages\":["
        + "{\"path\":\"modA\",\"rule\":\"js:$.exports={add:function(a,b){return a+b},tag:'A'};\"},"
        + "{\"path\":\"modB\",\"rule\":\"js:var A=$.require('modA');$.exports={val:A.add(1,2)};\"},"
        + "{\"path\":\"self\",\"rule\":\"js:var S=$.require('self');$.exports={self:true,hasS:typeof S};\"},"
        + "{\"path\":\"hs\",\"rule\":\"js:var x=1;function helper(){return 'hs'+x};\"},"
        + "{\"path\":\"exec\",\"rule\":\"js:$.exports={run:function(){return MY_URL;}};\"},"
        + "{\"path\":\"page1\",\"rule\":\"js:setStrResult('PAGE1|'+MY_URL);\"}"
        + "]}";
    private static final String RULE_B = "{\"title\":\"模块测试B\",\"version\":1,\"type\":\"3\"}";
    private static File root;

    public static void main(String[] args) throws Exception {
        root = Files.createTempDirectory("hiker-module-test").toFile();
        HikerStore.setRootDir(new File(root, "hiker").getAbsolutePath());
        HikerSession.clearProcessVars();
        try {
            requireTest();
            hikerurlTest();
            storage0Test();
            crossRunVarTest();
            pageRequestTest();
            listMutateTest();
            uiDegradeTest();
            publicItemTest();
            protocolTest();
        } finally {
            HikerSession.clearProcessVars();
            deleteRecursive(root);
        }
        System.out.println("ModuleTest: ALL PASS");
    }

    private static HikerSession run(String rule, String js) {
        return new HikerRuntime().setRuleJson(rule).setUrl("https://e.com/").setType("string").runScript(js);
    }

    private static void requireTest() {
        HikerSession s = run(RULE,
            "var A = $.require('modA');\n" +
            "var B = $.require('modB');\n" +
            "var A2 = $.require('hiker://page/modA');\n" +
            "var U = $.require('nope');\n" +
            "var S = $.require('self');\n" +
            "var E = $.require('exec');\n" +
            "writeFile('hiker://files/lib/mod.js', '$.exports = {v: 42};');\n" +
            "var F = $.require('hiker://files/lib/mod.js');\n" +
            "setStrResult(A.add(2,3) + '|' + B.val + '|' + A2.tag + '|' + (typeof U) + '|' + (A === A2) + '|'" +
            " + (S.self + '') + '|' + S.hasS + '|' + E.run() + '|' + F.v);");
        check("require error", s.getError(), null);
        check("require str", s.getStrResult(), "5|3|A|object|true|true|object|https://e.com/|42");

        // require 支持带 ?rule= 的跨规则查找
        HikerSession s2 = new HikerRuntime().setRuleJson(RULE)
            .setRuleLookup(new HikerRuleParser.RuleLookup() {
                @Override
                public String findRuleJsonByTitle(String title) {
                    return "模块测试".equals(title) ? RULE : null;
                }
            })
            .setUrl("https://e.com/").setType("string")
            .runScript("var p = JSON.parse(request('hiker://page/hs?rule=模块测试')); setStrResult(p.path + '|' + (p.rule.indexOf('helper') >= 0));");
        check("require lookup error", s2.getError(), null);
        check("require lookup str", s2.getStrResult(), "hs|true");
    }

    private static void hikerurlTest() {
        HikerSession s = run(RULE,
            "var a = $('hiker://empty#noLoading#').rule(function(x,y){ return x+y; }, 1, 2);\n" +
            "var b = $('hiker://empty123').lazyRule(function(v){ return 'v'+v; }, 7);\n" +
            "var c = $('http://e.com/a').param(3).lazyRule(function(n){ return n*2; });\n" +
            "var d = $.toString(function(z){ return z; }, 'q');\n" +
            "var e = $('http://e.com').x5Rule(function(){ return 1; });\n" +
            "setStrResult((a.indexOf('hiker://empty#noLoading#@rule=js:') === 0) + '|' + (a.indexOf(')(1,2)') > 0) + '|'" +
            " + (b.indexOf('hiker://empty123@lazyRule=.js:') === 0) + '|' + (b.indexOf(')(7)') > 0) + '|'" +
            " + (c.indexOf(')(3)') > 0) + '|' + (d.indexOf('\"q\"') > 0) + '|'" +
            " + (e.indexOf('x5WebView://javascript:var input=') === 0));");
        check("hikerurl error", s.getError(), null);
        check("hikerurl str", s.getStrResult(), "true|true|true|true|true|true|true");
    }

    private static void storage0Test() {
        HikerSession s = run(RULE,
            "storage0.putMyVar('s0obj', {a: 1, b: [1, 2]});\n" +
            "var o = storage0.getMyVar('s0obj');\n" +
            "var miss = storage0.getMyVar('none', 'DEF');\n" +
            "var raw = getMyVar('s0obj', '');\n" +
            "storage0.setItem('s0item', {c: 'x'});\n" +
            "var it = storage0.getItem('s0item');\n" +
            "storage0.putVar('s0var', {v: 9});\n" +
            "var vv = storage0.getVar('s0var');\n" +
            "setStrResult(o.a + '|' + o.b.length + '|' + miss + '|' + (raw.indexOf('\"a\"') >= 0) + '|' + it.c + '|' + vv.v);");
        check("storage0 error", s.getError(), null);
        check("storage0 str", s.getStrResult(), "1|2|DEF|true|x|9");
    }

    private static void crossRunVarTest() {
        HikerSession s1 = run(RULE,
            "putMyVar('cross', 'v1');\n" +
            "storage0.putMyVar('crossObj', {n: 5});\n" +
            "putVar('sv', '1');\n" +
            "setStrResult('ok');");
        check("cross run1 error", s1.getError(), null);
        check("cross run1", s1.getStrResult(), "ok");

        // 进程级规则变量（getMyVar/putMyVar 与海阔一致跨执行保留）；getVar 仍为单次会话隔离
        HikerSession s2 = run(RULE,
            "setStrResult(getMyVar('cross', 'def') + '|' + storage0.getMyVar('crossObj').n + '|' + getVar('sv', 'none'));");
        check("cross run2 error", s2.getError(), null);
        check("cross run2", s2.getStrResult(), "v1|5|none");

        HikerSession s3 = run(RULE, "clearMyVar('cross'); setStrResult(getMyVar('cross', 'gone'));");
        check("cross clear", s3.getStrResult(), "gone");
        check("process var count positive", HikerSession.processVarCount() > 0, true);
    }

    private static void pageRequestTest() {
        HikerSession s = run(RULE,
            "var raw = request('hiker://page/hs');\n" +
            "var p = JSON.parse(raw);\n" +
            "var r = request('hiker://page/nope');\n" +
            "var u = request('hiker://empty');\n" +
            "var p1 = JSON.parse(request('hiker://page/page1?url=https://e.com/x&k=v'));\n" +
            "setStrResult(p.path + '|' + (p.rule.indexOf('function helper') >= 0) + '|' + (r === '') + '|'" +
            " + (u === '') + '|' + p1.path);");
        check("page request error", s.getError(), null);
        check("page request str", s.getStrResult(), "hs|true|true|true|page1");

        HikerRuleParser.PageResult pr = HikerRuleParser.parsePage(
            RULE, "hiker://page/page1?url=https%3A%2F%2Fe.com%2Fx&k=v", null);
        check("parsePage path", pr.path, "page1");
        check("parsePage url", pr.url, "https%3A%2F%2Fe.com%2Fx");
        check("parsePage rule", pr.rule.indexOf("setStrResult") >= 0, true);
        check("parsePage rawJson", pr.rawJson.indexOf("\"path\":\"page1\"") >= 0, true);
    }

    private static void listMutateTest() {
        HikerSession s = run(RULE,
            "setResult([\n" +
            "  {title:'A', url:'uA', col_type:'movie_3', extra:{id:'a', cls:'box'}},\n" +
            "  {title:'B', url:'uB', extra:{id:'b'}},\n" +
            "  {title:'C', url:'uC', extra:{id:'c', cls:'tab sel'}},\n" +
            "  {title:'D', url:'uD', extra:{id:'d', cls:'box'}}\n" +
            "]);\n" +
            "updateItem('a', {title:'A2'});\n" +
            "updateItem({extra:{id:'b'}, title:'B2', url:'uB2'});\n" +
            "addItemAfter('a', {title:'X', url:'uX', extra:{id:'x'}});\n" +
            "addItemBefore('b', [{title:'Y', url:'uY', extra:{id:'y'}}, {title:'Z', url:'uZ', extra:{id:'z'}}]);\n" +
            "deleteItem('c');\n" +
            "deleteItemByCls('sel');\n" +
            "var fi = findItem('x');\n" +
            "var fc = findItemsByCls('box');\n" +
            "var fb = _findItemsByCls('tab');\n" +
            "setStrResult((fi ? fi.title + '|' + fi.url : 'none') + '|' + fc.length + '|' + fb.length);");
        check("list mutate error", s.getError(), null);
        check("list mutate str", s.getStrResult(), "X|uX|2|0");
        StringBuilder titles = new StringBuilder();
        for (java.util.Map<String, Object> m : s.getHomeResults()) {
            if (titles.length() > 0) titles.append(',');
            titles.append(m.get("title"));
        }
        check("list mutate order", titles.toString(), "A2,X,Y,Z,B2,D");
        check("list mutate url kept", s.getHomeResults().get(0).get("url"), "uA");
        check("list mutate url updated", s.getHomeResults().get(4).get("url"), "uB2");

        // 搜索列表变更：setResult 在 MY_TYPE=search 时写回 searchResults
        HikerSession s2 = new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/").setType("search")
            .runScript("setResult([{title:'S1', url:'s1', extra:{id:'s1'}}]);\n" +
                "addItemAfter('s1', {title:'S2', url:'s2', extra:{id:'s2'}});\n" +
                "updateItem('s2', {desc:'D2'});\n" +
                "deleteItem(['s1']);");
        check("search mutate error", s2.getError(), null);
        check("search mutate size", s2.getSearchResults().size(), 1);
        check("search mutate title", s2.getSearchResults().get(0).get("title"), "S2");
        check("search mutate desc", s2.getSearchResults().get(0).get("desc"), "D2");

        // 锚点不存在时追加到末尾
        HikerSession s3 = run(RULE,
            "setResult([{title:'A', url:'a', extra:{id:'a'}}]);\n" +
            "addItemAfter('missing', {title:'M', url:'m', extra:{id:'m'}});\n" +
            "addItem({title:'T', url:'t', extra:{id:'t'}});\n" +
            "deleteItemByCls('none');\n" +
            "setStrResult(findItem('m').title + '|' + findItem('t').title + '|' + (findItem('nope') === null));");
        check("append fallback error", s3.getError(), null);
        check("append fallback str", s3.getStrResult(), "M|T|true");
    }

    private static void uiDegradeTest() {
        HikerSession s = run(RULE,
            "updateItem({title: 'x'});\n" +
            "deleteItem('a');\n" +
            "deleteItemByCls('c');\n" +
            "addItemBefore('f', []);\n" +
            "addItemAfter('a', []);\n" +
            "addItem([]);\n" +
            "setTextColor('#fff');\n" +
            "refreshPage();\n" +
            "addListener('onRefresh', $.toString(function(){}));\n" +
            "showLoading('x');\n" +
            "hideLoading();\n" +
            "confirm({title: 't'});\n" +
            "setPageTitle('新标题');\n" +
            "setPagePicUrl('p.jpg');\n" +
            "setPublicItem('pk', 'pv');\n" +
            "setStrResult(getPublicItem('pk', '') + '|' + getAppVersion());");
        check("ui degrade error", s.getError(), null);
        check("ui degrade str", s.getStrResult(), "pv|1900");
        check("ui page title", s.getPageTitle(), "新标题");
        check("ui page pic", s.getPagePicUrl(), "p.jpg");
        check("ui refresh flag", s.isRefreshRequested(), true);
    }

    private static void publicItemTest() {
        HikerSession s = run(RULE_B, "setStrResult(getPublicItem('pk', 'none') + '|' + getPublicItem('missing', 'def'));");
        check("public item read", s.getStrResult(), "pv|def");
        HikerSession s2 = run(RULE_B, "clearPublicItem('pk'); setStrResult(getPublicItem('pk', 'gone'));");
        check("public item clear", s2.getStrResult(), "gone");
    }

    private static void protocolTest() {
        check("classify empty", HikerProtocol.classify("hiker://empty123#immersiveTheme#"), "empty");
        check("classify home", HikerProtocol.classify("hiker://home"), "home");
        check("classify search", HikerProtocol.classify("hiker://search?wd=x"), "search");
        check("classify page", HikerProtocol.classify("hiker://page/erji?vid=1"), "page");
        check("classify files", HikerProtocol.classify("hiker://files/a.txt"), "files");
        check("classify assets", HikerProtocol.classify("hiker://assets/home.js"), "assets");
        check("classify http", HikerProtocol.classify("https://a.com/x"), "http");
        check("classify video", HikerProtocol.classify("video://a.com/x"), "video");
        check("classify pics", HikerProtocol.classify("pics://a.jpg"), "pics");
        check("classify toast", HikerProtocol.classify("toast://hi"), "toast");
        check("classify input", HikerProtocol.classify("input://k"), "input");
        check("classify select", HikerProtocol.classify("select://x"), "select");
        check("classify web", HikerProtocol.classify("web://https://a.com"), "web");
        check("classify x5", HikerProtocol.classify("x5://https://a.com"), "x5");
        check("classify x5Play", HikerProtocol.classify("x5Play://https://a.com/v.m3u8#noLoading#"), "x5Play");
        check("normalize x5Play", HikerProtocol.normalize("x5Play://https://a.com/v.m3u8#noLoading#"),
            "https://a.com/v.m3u8");
        check("payload toast", HikerProtocol.payload("toast://hello"), "hello");
        check("resolve home", HikerProtocol.resolve("hiker://home", RULE), "https://e.com/");
        check("resolve search", HikerProtocol.resolve("hiker://search", RULE), "https://e.com/s?wd=fyclass");
        check("resolve empty", HikerProtocol.resolve("hiker://empty", RULE), "");
        check("resolve page", HikerProtocol.resolve("hiker://page/page1?url=https://e.com/x&k=v", RULE),
            "https://e.com/x");
        check("isHiker", HikerProtocol.isHiker("hiker://page/x"), true);
        check("isHttp", HikerProtocol.isHttp("http://e.com"), true);
    }

    private static void deleteRecursive(File f) {
        if (f == null || !f.exists()) return;
        File[] children = f.listFiles();
        if (children != null) {
            for (File c : children) deleteRecursive(c);
        }
        f.delete();
    }

    private static void check(String name, Object actual, Object expected) {
        if (expected == null ? actual != null : !expected.equals(actual)) {
            throw new AssertionError(name + ": expected=" + expected + " actual=" + actual);
        }
    }
}
