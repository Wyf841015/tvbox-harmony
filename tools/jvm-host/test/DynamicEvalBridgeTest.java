import com.github.catvod.spider.HikerRule;
import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonObject;
import hiker.HikerRuntime;
import hiker.HikerSession;
import hiker.HikerStore;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Collections;

/** 离线回归：动态 eval 的受限 Java 桥重写、JString 序列化、脚本缓存隔离与详情多线路分组。 */
public class DynamicEvalBridgeTest {
    private static final Gson G = new Gson();
    private static int passed = 0;

    public static void main(String[] args) throws Exception {
        String root = System.getProperty("java.io.tmpdir") + "/hiker-dyn-eval-test-" + System.currentTimeMillis();
        new File(root, "storage").mkdirs();
        HikerStore.setRootDir(root);
        HikerStore.install();

        dynamicEvalJavaBridgeTest();
        dynamicEvalSandboxBoundaryTest();
        scriptCacheIsolationTest();
        multiLineDetailTest();
        nonLineButtonsDoNotSplitTest();

        System.out.println("DynamicEvalBridgeTest: ALL PASS (" + passed + ")");
    }

    private static HikerRuntime newRt(String title) {
        String rule = "{\"title\":\"" + title + "\",\"version\":1,\"type\":\"3\"}";
        return new HikerRuntime().setRuleJson(rule).setUrl("https://example.com/").setType("home");
    }

    private static void dynamicEvalJavaBridgeTest() {
        // 模拟河豚4K：内层 lazyRule -> eval(协议层源码) -> 协议层函数内部再用 Base64 / java.lang.String / AES
        String protoLayer = "function protoDecode(b64) {"
            + "var b = android.util.Base64.decode(b64, 2);"
            + "return new java.lang.String(b, 'UTF-8');"
            + "}"
            + "function protoCrypto(plain) {"
            + "var keyBytes = new java.lang.String('0123456789abcdef', 'UTF-8').getBytes('UTF-8');"
            + "var ivBytes = new java.lang.String('abcdef0123456789', 'UTF-8').getBytes('UTF-8');"
            + "var ks = new javax.crypto.spec.SecretKeySpec(keyBytes, 'AES');"
            + "var iv = new javax.crypto.spec.IvParameterSpec(ivBytes);"
            + "var enc = javax.crypto.Cipher.getInstance('AES/CBC/PKCS5Padding');"
            + "enc.init(1, ks, iv);"
            + "var cipher = enc.doFinal(asBytesHelper(plain));"
            + "var dec = javax.crypto.Cipher.getInstance('AES/CBC/PKCS5Padding');"
            + "dec.init(2, ks, iv);"
            + "var back = dec.doFinal(cipher);"
            + "return new java.lang.String(back, 'UTF-8');"
            + "}"
            + "function asBytesHelper(s) { return new java.lang.String(String(s), 'UTF-8').getBytes('UTF-8'); }";
        String b64Plain = Base64.getEncoder().encodeToString("https://cdn.example.com/a/b.m3u8".getBytes(StandardCharsets.UTF_8));

        String js = "function outer(payload) {"
            + "var src = '" + escapeJs(protoLayer) + "';"
            + "eval(src);"
            + "var u = String(protoDecode('" + b64Plain + "'));"
            + "var jsonSer = JSON.stringify({url: protoDecode('" + b64Plain + "')});"
            + "var rt = protoCrypto(u);"
            + "return JSON.stringify({u: u, ser: jsonSer, rt: rt});"
            + "}"
            + "outer('x');";
        String out = newRt("动态桥测试").evalJs(js);
        JsonObject o = G.fromJson(out, JsonObject.class);
        check("动态 eval 内 android.util.Base64 + java.lang.String", o.get("u").getAsString(), "https://cdn.example.com/a/b.m3u8");
        check("JString JSON.stringify 输出字符串字面量", o.get("ser").getAsString(), "{\"url\":\"https://cdn.example.com/a/b.m3u8\"}");
        check("动态 eval 内 javax.crypto.Cipher AES 加解密往返", o.get("rt").getAsString(), "https://cdn.example.com/a/b.m3u8");
    }

    private static void dynamicEvalSandboxBoundaryTest() {
        String js = "function chk() {"
            + "var inner = eval('JSON.stringify({j:typeof java,jx:typeof javax,a:typeof android,p:typeof Packages})');"
            + "var rtBlocked = false, fileBlocked = false, nativeRuntimeBlocked = false;"
            + "try { eval('java.lang.Runtime.getRuntime().exec(\"calc\")'); } catch (e1) { rtBlocked = true; }"
            + "try { var f = new java.io.File('/tmp/x'); f.delete(); } catch (e2) { fileBlocked = true; }"
            + "try { var f2 = new java.io.File('/tmp/x'); } catch (e3) { fileBlocked = fileBlocked && true; }"
            + "try { var r = new java.lang.ProcessBuilder('calc').start(); } catch (e4) { nativeRuntimeBlocked = true; }"
            + "return JSON.stringify({inner: inner, outerJ: typeof java, outerA: typeof android, outerP: typeof Packages,"
            + "rtBlocked: rtBlocked, fileBlocked: fileBlocked, pbBlocked: nativeRuntimeBlocked});"
            + "}"
            + "chk();";
        String out = newRt("安全边界测试").evalJs(js);
        JsonObject o = G.fromJson(out, JsonObject.class);
        JsonObject inner = G.fromJson(o.get("inner").getAsString(), JsonObject.class);
        check("动态 eval 内无全局 java", inner.get("j").getAsString(), "undefined");
        check("动态 eval 内无全局 javax", inner.get("jx").getAsString(), "undefined");
        check("动态 eval 内无全局 android", inner.get("a").getAsString(), "undefined");
        check("动态 eval 内无全局 Packages", inner.get("p").getAsString(), "undefined");
        check("动态 eval 外无全局 java/android/Packages", o.get("outerJ").getAsString() + "/" + o.get("outerA").getAsString() + "/" + o.get("outerP").getAsString(), "undefined/undefined/undefined");
        check("动态 eval 内 java.lang.Runtime 不可执行", o.get("rtBlocked").getAsBoolean(), true);
        check("动态 eval 内 java.io.File 不可操作", o.get("fileBlocked").getAsBoolean(), true);
        check("动态 eval 内 ProcessBuilder 不可启动", o.get("pbBlocked").getAsBoolean(), true);
    }

    private static void scriptCacheIsolationTest() {
        // 同一脚本连续执行命中编译缓存后，let/const/var 声明与 getMyVar 变量不得在多次运行间串数据
        String script = "let __cacheLet = getMyVar('ck', '0');"
            + "const __cacheConst = parseInt(__cacheLet, 10) + 1;"
            + "var __cacheVar = __cacheConst * 2;"
            + "setResult([{title: String(__cacheVar), url: 'https://e.com/' + __cacheVar + '.mp4'}]);";
        for (int i = 1; i <= 12; i++) {
            HikerRuntime rt = newRt("缓存隔离测试");
            HikerSession.putProcessVar("缓存隔离测试@ck", String.valueOf(i));
            HikerSession s = rt.runScript(script);
            if (s.hasError()) throw new AssertionError("脚本缓存执行报错 #" + i + ": " + s.getError());
            String title = String.valueOf(s.getHomeResults().get(0).get("title"));
            check("脚本缓存第 " + i + " 次运行状态隔离", title, String.valueOf((i + 1) * 2));
        }
        // 超出缓存容量（>8）后重跑首个脚本仍能正确执行
        HikerSession.putProcessVar("缓存隔离测试@ck", "99");
        HikerSession s = newRt("缓存隔离测试").runScript(script);
        check("脚本缓存 LRU 淘汰后重跑正确", String.valueOf(s.getHomeResults().get(0).get("title")), "200");
    }

    private static String detailPageJs() {
        return "js:var mm = String(MY_URL).match(/[?&]id=([^&]+)/);"
            + "var vid = mm ? mm[1] : '1';"
            + "var cur = parseInt(getMyVar('demo_line_' + vid, '0'), 10) || 0;"
            + "function link(k, v) { return 'hiker://empty@lazyRule=.js:(function(){putMyVar(\"' + k + '\",\"' + v + '\");refreshPage(false);return \"hiker://empty\"})()'; }"
            + "var names = ['线路A', '线路B', '线路C'];"
            + "var d = [];"
            + "d.push({title: '▍影片简介 展开', col_type: 'text_1', url: 'hiker://empty'});"
            + "for (var i = 0; i < 3; i++) {"
            + "  d.push({title: names[i], col_type: 'scroll_button', url: i === cur ? 'hiker://empty' : link('demo_line_' + vid, String(i)), extra: {lineVisible: false}});"
            + "}"
            + "for (var j = 1; j <= 2; j++) {"
            + "  var u = 'https://cdn' + cur + '.example.com/ep' + j + '.mp4';"
            + "  var lazy = 'hiker://empty@lazyRule=.js:(function(p){return p + \"#isVideo=true#\"})(\"' + u + '\")';"
            + "  d.push({title: '第' + j + '集', col_type: 'text_4', url: lazy, extra: {lineVisible: false}});"
            + "}"
            + "d.push({title: '☆ 收藏', col_type: 'text_1', url: link('demo_fav', '1')});"
            + "setResult(d);";
    }

    private static void multiLineDetailTest() {
        String ruleJson = "{\"title\":\"离线多线测试\",\"version\":1,\"type\":\"3\",\"pages\":["
            + "{\"path\":\"detail\",\"name\":\"detail\",\"type\":\"js\",\"rule\":"
            + G.toJson(detailPageJs()) + "}]}";
        HikerStore.setRootDir(System.getProperty("java.io.tmpdir") + "/hiker-dyn-ml-" + System.currentTimeMillis() + "/storage");
        HikerRule r = new HikerRule();
        r.init(null, ruleJson);
        HikerSession.putProcessVar("离线多线测试@demo_line_77", "0");
        long t0 = System.currentTimeMillis();
        String det = r.detailContent(Collections.singletonList("hiker://page/detail?id=77"));
        long cost = System.currentTimeMillis() - t0;
        JsonObject vod = G.fromJson(det, JsonObject.class).getAsJsonArray("list").get(0).getAsJsonObject();
        String from = vod.get("vod_play_from").getAsString();
        String playUrl = vod.get("vod_play_url").getAsString();
        String[] flags = from.split("\\$\\$\\$");
        String[] groups = playUrl.split("\\$\\$\\$");
        check("多线路名称按 $$$ 分组", from, "线路A$$$线路B$$$线路C");
        check("多线路分组数一致", groups.length, 3);
        for (int i = 0; i < 3; i++) {
            String[] eps = groups[i].split("#");
            check("线路" + i + " 含 2 集", eps.length, 2);
            String ep0Url = eps[0].substring(eps[0].indexOf('$') + 1);
            String p = r.playerContent(flags[i], ep0Url, new ArrayList<String>());
            JsonObject po = G.fromJson(p, JsonObject.class);
            check("线路" + i + " 第1集可播放", po.has("parse") && po.get("parse").getAsInt() == 0, true);
            check("线路" + i + " 第1集 URL 指向对应线路", po.get("url").getAsString(), "https://cdn" + i + ".example.com/ep1.mp4");
        }
        check("多线路展开后原线路进程变量保持不变", HikerSession.getProcessVar("离线多线测试@demo_line_77"), "0");

        // 再次请求走 60s 缓存也应返回相同分组
        long t1 = System.currentTimeMillis();
        String det2 = r.detailContent(Collections.singletonList("hiker://page/detail?id=77"));
        check("详情多线路缓存命中返回一致分组", G.fromJson(det2, JsonObject.class).getAsJsonArray("list").get(0).getAsJsonObject().get("vod_play_from").getAsString(), from);
        if (System.currentTimeMillis() - t1 > 2000) throw new AssertionError("多线路缓存未命中，耗时 " + (System.currentTimeMillis() - t1) + "ms");
        if (cost > 20000) throw new AssertionError("详情展开耗时超出安全预算: " + cost + "ms");
        System.out.println("  multiLineDetailTest firstCostMs=" + cost);
    }

    private static void nonLineButtonsDoNotSplitTest() {
        String js = "js:function link(v){return 'hiker://empty@lazyRule=.js:(function(){putMyVar(\"ut_cate\",\"'+v+'\");refreshPage(false);return \"hiker://empty\"})()';}"
            + "var d=[];"
            + "d.push({title:'电影',col_type:'scroll_button',url:link('movie')});"
            + "d.push({title:'剧集',col_type:'scroll_button',url:link('tv')});"
            + "d.push({title:'第1集',col_type:'text_4',url:'https://cdn.example.com/a.mp4'});"
            + "d.push({title:'第2集',col_type:'text_4',url:'https://cdn.example.com/b.mp4'});"
            + "setResult(d);";
        String ruleJson = "{\"title\":\"非线路按钮测试\",\"version\":1,\"type\":\"3\",\"pages\":["
            + "{\"path\":\"detail\",\"name\":\"detail\",\"type\":\"js\",\"rule\":" + G.toJson(js) + "}]}";
        HikerRule r = new HikerRule();
        r.init(null, ruleJson);
        String det = r.detailContent(Collections.singletonList("hiker://page/detail?id=9"));
        JsonObject vod = G.fromJson(det, JsonObject.class).getAsJsonArray("list").get(0).getAsJsonObject();
        check("分类等普通筛选按钮不误判为播放线路", vod.get("vod_play_from").getAsString(), "默认");
        check("普通筛选按钮详情选集正常", vod.get("vod_play_url").getAsString().split("#").length, 2);
    }

    private static String escapeJs(String s) {
        return s.replace("\\", "\\\\").replace("'", "\\'").replace("\n", "\\n").replace("\r", "");
    }

    private static void check(String name, Object actual, Object expected) {
        if (expected == null ? actual == null : expected.equals(actual)) {
            passed++;
            System.out.println("  PASS " + name);
        } else {
            throw new AssertionError("FAIL " + name + ": expected=" + expected + " actual=" + actual);
        }
    }
}
