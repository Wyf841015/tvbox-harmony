import hiker.HikerJsCompat;
import hiker.HikerRuntime;
import hiker.HikerSession;

/** C12: Rhino ES6 兼容预处理离线测试（属性简写 / 模板字符串 / 动态 eval 作用域） */
public class CompatTest {
    private static int passed = 0;

    public static void main(String[] args) {
        eq("var page=1; var o={wd:'x',page,page_size:'20'}; o.page", "1");
        eq("var page=2; var o={wd:'x',page,page_size:'20'}; o.page_size", "20");
        eq("var n='世界'; var s=`你好 ${n}!`; s", "你好 世界!");
        eq("var a=1,b=2; var s=`${a}+${b}=${a+b}`; s", "1+2=3");
        eq("var s='a,b'; var o={s, k:'v'}; o.s", "a,b");
        eq("var s=\"a{b}c\"; var o={s}; o.s", "a{b}c");
        eq("var o={a:1, b:2}; var {a}=o; a", "1");
        eq("var x=3; var o={f(){return x}}; o.f()", "3");
        eq("var r=/[{}]`x/g; r.source", "[{}]`x");
        eq("var s='// not comment'; var t='/* not comment */'; s.length+t.length", "31");
        // 动态 eval 解码后仍含简写与模板串，且能访问所在函数局部变量
        eq("function f(){ var page=9, name='EP'; var src=\"var o={page, name}; `\"+name+\":`+(o.page+o.name).length\";" +
            " return eval(src); } f()", "EP:3");
        eq("var src='var kw=5, page; var o={kw,page}; o.kw'; eval(src)", "5");
        // 幂等性：二次转换不改变结果
        String once = HikerJsCompat.transform("var page=1; var o={page}; var s=`v${page}`;");
        eq(String.valueOf(HikerJsCompat.transform(once).equals(once)), "true");
        System.out.println("CompatTest ALL PASS (" + passed + ")");
    }

    private static void eq(String js, String expected) {
        String val = new HikerRuntime().setRuleJson("{}").setUrl("hiker://empty")
            .setType("home").setPage("1").evalJs(js);
        if (!expected.equals(val)) {
            throw new AssertionError("expected=" + expected + " actual=" + val + " for " + js);
        }
        passed++;
    }
}
