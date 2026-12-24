import org.mozilla.javascript.Context;
import org.mozilla.javascript.Scriptable;

/** A1 验收探针：验证 Rhino 1.7.13 在 JDK17 上可执行 ES6 语法。 */
public class RhinoProbe {
    public static void main(String[] args) {
        Context ctx = Context.enter();
        try {
            ctx.setOptimizationLevel(-1);
            ctx.setLanguageVersion(Context.VERSION_ES6);
            Scriptable scope = ctx.initStandardObjects();
            Object res = ctx.evaluateString(scope,
                "JSON.stringify({v:[2,4,6], es6:((x)=>x*7)(6)})", "probe.js", 1, null);
            System.out.println(Context.toString(res));
        } finally {
            Context.exit();
        }
    }
}
