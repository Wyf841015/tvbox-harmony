import hiker.HikerRuntime;
import hiker.HikerSession;
import hiker.HikerStore;

import java.io.File;
import java.io.FileOutputStream;
import java.io.OutputStreamWriter;
import java.io.Writer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;

/** C7 存储与虚拟文件离线测试 */
public class StoreTest {
    private static final String RULE_A = "{\"title\":\"规则A\",\"version\":1,\"type\":\"3\"}";
    private static final String RULE_B = "{\"title\":\"规则B\",\"version\":1,\"type\":\"3\"}";
    private static File root;

    public static void main(String[] args) throws Exception {
        root = Files.createTempDirectory("hiker-store-test").toFile();
        HikerStore.setRootDir(new File(root, "hiker").getAbsolutePath());
        try {
            varApiTest();
            itemApiTest();
            fileApiTest();
            privateFileTest();
            traversalTest();
        } finally {
            deleteRecursive(root);
        }
        System.out.println("StoreTest: ALL PASS");
    }

    private static HikerSession run(String rule, String js) {
        return new HikerRuntime().setRuleJson(rule).setUrl("https://e.com/").setType("string").runScript(js);
    }

    private static void varApiTest() {
        HikerSession s = run(RULE_A,
            "putVar('a', '1');\n" +
            "putVar('obj', {x: 1});\n" +
            "putVar({key: 'kv', value: 'val'});\n" +
            "putMyVar('m', 'v');\n" +
            "var r1 = getVar('a') + '|' + getVar('missing', 'def') + '|' + getVar('obj') + '|' + getVar('kv');\n" +
            "var r2 = getMyVar('m', 'd') + '|' + getMyVar('none', 'd2');\n" +
            "clearVar('a');\n" +
            "clearMyVar('m');\n" +
            "var r3 = getVar('a', 'gone') + '|' + getMyVar('m', 'gone2');\n" +
            "setStrResult(r1 + ';' + r2 + ';' + r3);");
        check("var error", s.getError(), null);
        check("var str", s.getStrResult(), "1|def|{\"x\":1.0}|val;v|d2;gone|gone2");

        // 会话隔离：新一次执行看不到上次的 putVar
        HikerSession s2 = run(RULE_A, "setStrResult(getVar('a', 'none') + '|' + getVar('obj', 'none'));");
        check("var session isolation", s2.getStrResult(), "none|none");
    }

    private static void itemApiTest() {
        HikerSession s = run(RULE_A,
            "setItem('token', 'abc');\n" +
            "setItem('num', '42');\n" +
            "setStrResult(getItem('token', '') + '|' + getItem('num', '0') + '|' + getItem('none', 'def'));");
        check("item set error", s.getError(), null);
        check("item get", s.getStrResult(), "abc|42|def");

        // 重启后（新 runtime / 新 session）仍保留
        HikerSession s2 = run(RULE_A, "setStrResult(getItem('token', '') + '|' + getItem('num', '0'));");
        check("item persist", s2.getStrResult(), "abc|42");

        // 规则隔离
        HikerSession s3 = run(RULE_B, "setStrResult(getItem('token', 'other'));");
        check("item rule isolation", s3.getStrResult(), "other");

        // clearItem
        HikerSession s4 = run(RULE_A,
            "clearItem('token');\n" +
            "setStrResult(getItem('token', 'cleared') + '|' + getItem('num', '0'));");
        check("item clear", s4.getStrResult(), "cleared|42");

        // 非字符串参数应报错且不崩溃
        HikerSession s5 = run(RULE_A, "setItem(123, 'v'); setStrResult('after');");
        check("item non-string key", s5.getError() != null && s5.getError().contains("参数类型只能是字符串"), true);

        HikerStore.clearAllItems("规则A");
        HikerSession s6 = run(RULE_A, "setStrResult(getItem('num', 'empty'));");
        check("item clear all", s6.getStrResult(), "empty");
    }

    private static void fileApiTest() {
        HikerSession s = run(RULE_A,
            "writeFile('hiker://files/a/b.txt', 'hello');\n" +
            "var p = getPath('hiker://files/a/b.txt');\n" +
            "setStrResult(exist('hiker://files/a/b.txt') + '|' + fileExist('hiker://files/a/b.txt') + '|'" +
            " + readFile('hiker://files/a/b.txt') + '|' + (p.indexOf('file://') === 0) + '|'" +
            " + fetch('hiker://files/a/b.txt') + '|' + fetch('hiker://files/a/b.txt', {toHex: true}) + '|'" +
            " + fetch('hiker://files/nope.txt'));");
        check("file error", s.getError(), null);
        check("file str", s.getStrResult(), "true|true|hello|true|hello|68656c6c6f|");

        // file:// 回读（位于 files 根内）
        String path = HikerStore.getPath("hiker://files/a/b.txt");
        HikerSession s2 = run(RULE_A, "setStrResult(readFile('" + path + "'));");
        check("file url read", s2.getStrResult(), "hello");

        // 删除
        HikerSession s3 = run(RULE_A,
            "deleteFile('hiker://files/a/b.txt');\n" +
            "setStrResult(exist('hiker://files/a/b.txt') + '|' + readFile('hiker://files/a/b.txt'));");
        check("file delete", s3.getStrResult(), "false|");

        // 受限后缀（与海阔一致：zip/db/apk/mp4/png/jpg 不读不写）
        HikerSession s4 = run(RULE_A,
            "writeFile('hiker://files/a.png', 'x');\n" +
            "writeFile('hiker://files/a.mp4', 'x');\n" +
            "setStrResult(exist('hiker://files/a.png') + '|' + exist('hiker://files/a.mp4'));");
        check("file blocked suffix", s4.getStrResult(), "false|false");
    }

    private static void privateFileTest() {
        HikerSession a = run(RULE_A,
            "saveFile('priv.txt', 'secret');\n" +
            "setStrResult(exist('priv.txt') + '|' + readFile('priv.txt'));");
        check("private file", a.getStrResult(), "true|secret");

        // 其他规则不可见
        HikerSession b = run(RULE_B,
            "setStrResult(exist('priv.txt') + '|' + readFile('priv.txt'));");
        check("private isolation", b.getStrResult(), "false|");

        // 删除私有文件
        HikerSession a2 = run(RULE_A,
            "deleteFile('priv.txt');\n" +
            "setStrResult(exist('priv.txt') + '|' + readFile('priv.txt'));");
        check("private delete", a2.getStrResult(), "false|");
    }

    private static void traversalTest() throws Exception {
        File outside = new File(root, "outside.txt");
        try (Writer w = new OutputStreamWriter(new FileOutputStream(outside), StandardCharsets.UTF_8)) {
            w.write("outside");
        }
        String outsideUrl = "file://" + outside.getAbsolutePath().replace('\\', '/');

        HikerSession s = run(RULE_A,
            "writeFile('hiker://files/../../evil.txt', 'x');\n" +
            "writeFile('hiker://files/../outside.txt', 'x');\n" +
            "saveFile('../evil2.txt', 'x');\n" +
            "var r = readFile('hiker://files/../../outside.txt') + '|' + readFile('" + outsideUrl + "') + '|'" +
            " + exist('hiker://files/../../outside.txt') + '|' + exist('" + outsideUrl + "') + '|'" +
            " + getPath('hiker://files/../../outside.txt');\n" +
            "setStrResult(r);");
        check("traversal error", s.getError(), null);
        check("traversal blocked", s.getStrResult(), "||false|false|");

        check("traversal no outside write", new File(root, "evil.txt").exists(), false);
        check("traversal no outside write 2", new File(root, "evil2.txt").exists(), false);
        // saveFile('../evil2.txt') 按海阔语义取 basename 落到规则私有目录，不会越界
        check("traversal private basename",
            HikerStore.fileExist("evil2.txt", "规则A"), true);

        // 绝对路径写入被拒绝
        File abs = new File(root, "abs.txt");
        HikerSession s2 = run(RULE_A,
            "writeFile('" + abs.getAbsolutePath().replace("\\", "/") + "', 'x');\n" +
            "setStrResult(exist('" + abs.getAbsolutePath().replace("\\", "/") + "') + '');");
        check("absolute rejected", s2.getStrResult(), "false");
        check("absolute no write", abs.exists(), false);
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
