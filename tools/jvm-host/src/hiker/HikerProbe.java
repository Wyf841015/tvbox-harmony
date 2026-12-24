package hiker;

import org.jsoup.Jsoup;
import org.mozilla.javascript.Context;
import org.mozilla.javascript.Scriptable;

/**
 * A6 编译探针：确认 JVM 宿主运行时可同时加载 Rhino 与 jsoup，
 * 且不改变 SpiderRunner 现有 call/callJar 行为。
 */
public class HikerProbe {
    public static String probe() {
        Context ctx = Context.enter();
        try {
            ctx.setOptimizationLevel(-1);
            ctx.setLanguageVersion(200);
            Scriptable scope = ctx.initStandardObjects();
            Object js = ctx.evaluateString(scope,
                "JSON.stringify({v:[2,4,6], es6:((x)=>x*7)(6)})", "hiker_probe.js", 1, null);
            String text = Jsoup.parse("<div class='t'>海阔视界</div>").select("div.t").text();
            return "{\"rhino\":" + Context.toString(js) + ",\"jsoup\":\"" + text + "\"}";
        } finally {
            Context.exit();
        }
    }

    public static void main(String[] args) {
        System.out.println(probe());
    }
}
