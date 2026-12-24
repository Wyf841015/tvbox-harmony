import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import hiker.HikerHttp;
import hiker.HikerRuntime;
import hiker.HikerSandbox;
import hiker.HikerSession;
import hiker.HikerStore;

import java.io.File;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;

/** D3 安全沙箱离线单测（不依赖外网、不触碰真机） */
public class SecurityTest {
    private static final String RULE =
        "{\"title\":\"安全测试规则\",\"version\":1,\"type\":\"3\"}";
    private static String base;

    public static void main(String[] args) throws Exception {
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/huge", ex -> send(ex, 200, new byte[HikerHttp.MAX_RESPONSE_BYTES + 1024]));
        server.createContext("/ok", ex -> send(ex, 200, "SAFE".getBytes(StandardCharsets.UTF_8)));
        server.start();
        base = "http://127.0.0.1:" + server.getAddress().getPort();
        try {
            shutterWhitelistTest();
            javaInteropBlockedTest();
            localFileReadBlockedTest();
            networkProtocolWhitelistTest();
            responseLimitTest();
            infiniteLoopTimeoutTest();
            storePathTraversalBlockedTest();
            System.out.println("SecurityTest ALL PASS (7)");
        } finally {
            server.stop(0);
        }
    }

    /** 1. 严格 ClassShutter 白名单 */
    private static void shutterWhitelistTest() {
        String[] denied = {
            "java.lang.Runtime", "java.lang.ProcessBuilder", "java.lang.System",
            "java.lang.Thread", "java.lang.ClassLoader", "java.lang.reflect.Method",
            "java.io.File", "java.io.FileInputStream", "java.net.URL",
            "javax.crypto.Cipher", "sun.misc.Unsafe", "jdk.internal.misc.Unsafe",
            "com.github.catvod.spider.HikerRule", "org.mozilla.javascript.tools.shell.Main"
        };
        for (String name : denied) {
            check("shutter deny " + name, HikerSandbox.isClassAllowed(name), false);
        }
        check("shutter allow hiker.*", HikerSandbox.isClassAllowed("hiker.HikerApi"), true);
        check("shutter deny rhino internals by name", HikerSandbox.isClassAllowed("org.mozilla.javascript.NativeObject"), false);
    }

    /** 2. 禁止 java.* 互操作、反射、loadJavaClass */
    private static void javaInteropBlockedTest() {
        HikerRuntime rt = new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/");
        HikerSession s = rt.runScript(
            "var r = [];\n" +
            "try { java.lang.Runtime.getRuntime().exec('echo pwn'); r.push('RUNTIME'); } catch (e) { r.push('ok'); }\n" +
            "try { new java.lang.ProcessBuilder('calc').start(); r.push('PB'); } catch (e) { r.push('ok'); }\n" +
            "try { var c = java.lang.Class.forName('java.lang.Runtime'); r.push('CLASS'); } catch (e) { r.push('ok'); }\n" +
            "try { loadJavaClass('java.lang.Runtime'); r.push('LOAD'); } catch (e) { r.push('ok'); }\n" +
            "try { new Packages.java.io.File('/etc/passwd'); r.push('PKG'); } catch (e) { r.push('ok'); }\n" +
            "setStrResult(r.join('|'));");
        check("java interop blocked", s.getStrResult(), "ok|ok|ok|ok|ok");
        check("java interop no crash", s.getError(), null);
        HikerSession s2 = rt.runScript("__hiker('loadJavaClass', 'java.lang.Runtime'); setStrResult('DONE');");
        check("loadJavaClass api denied", s2.getError().contains("不支持的 Hiker API"), true);
    }

    /** 3. 禁止读取 /etc/passwd 与宿主任意文件 */
    private static void localFileReadBlockedTest() {
        HikerRuntime rt = new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/");
        HikerSession s = rt.runScript(
            "var a = readFile('file:///etc/passwd');\n" +
            "var b = fetch('file:///etc/passwd');\n" +
            "var c = readFile('hiker://files/../../../../etc/passwd');\n" +
            "setStrResult([a === '', b === '', c === ''].join('|'));");
        check("local file read blocked", s.getStrResult(), "true|true|true");
        check("local file read no crash", s.getError(), null);
    }

    /** 4. 网络仅允许 http/https（hiker://file:// 受限走虚拟文件根） */
    private static void networkProtocolWhitelistTest() {
        HikerRuntime rt = new HikerRuntime().setRuleJson(RULE).setUrl(base + "/ok");
        HikerSession s = rt.runScript(
            "var a = fetch('ftp://127.0.0.1/x');\n" +
            "var b = fetch('gopher://127.0.0.1/x');\n" +
            "var c = fetch('jar:file:///etc/passwd!/');\n" +
            "var d = fetch(MY_URL + '/ok');\n" +
            "setStrResult([a === '', b === '', c === '', d].join('|'));");
        check("protocol whitelist", s.getStrResult(), "true|true|true|SAFE");
        check("protocol whitelist no crash", s.getError(), null);
    }

    /** 5. 超长响应被 readAll 上限切断，进程存活并可继续请求 */
    private static void responseLimitTest() {
        HikerRuntime rt = new HikerRuntime().setRuleJson(RULE).setUrl(base + "/huge");
        HikerSession s = rt.runScript(
            "var a = fetch(MY_URL);\n" +
            "var b = fetch('" + base + "/ok');\n" +
            "setStrResult([a.length, b].join('|'));");
        check("oversized response blocked", s.getStrResult(), "0|SAFE");
        check("oversized response no crash", s.getError(), null);
    }

    /** 6. 无限循环被看门狗超时终止，且清理中断标记不污染调用线程 */
    private static void infiniteLoopTimeoutTest() {
        long t0 = System.currentTimeMillis();
        HikerRuntime rt = new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/").setTimeoutMs(250);
        String r = rt.evalJs("while(true){}");
        long cost = System.currentTimeMillis() - t0;
        check("infinite loop result", r.startsWith("error:"), true);
        check("infinite loop bounded time", cost < 5000, true);
        check("interrupt flag cleared", Thread.currentThread().isInterrupted(), false);
        check("runtime reusable", rt.evalJs("1+1"), "2");
    }

    /** 7. HikerStore 路径穿越与文件上限 */
    private static void storePathTraversalBlockedTest() throws IOException {
        File root = new File(System.getProperty("java.io.tmpdir"), "hiker-security-" + System.nanoTime());
        HikerStore.setRootDir(root.getAbsolutePath());
        String[] bad = {
            "file:///etc/passwd",
            "hiker://files/../../../../etc/passwd",
            "hiker://files/" + "A".repeat(HikerStore.MAX_RESOURCE_BYTES + 10),
        };
        for (String url : bad) {
            String content;
            try {
                content = HikerStore.readResource(url, false);
            } catch (IOException e) {
                content = "";
            }
            check("store deny " + url.substring(0, Math.min(40, url.length())), content, "");
        }
        File ok = new File(HikerStore.getFilesDir(), "safe.txt");
        ok.getParentFile().mkdirs();
        java.nio.file.Files.write(ok.toPath(), "SAFE".getBytes(StandardCharsets.UTF_8));
        check("store allow public", HikerStore.readResource("hiker://files/safe.txt", false), "SAFE");
    }

    private static void send(HttpExchange ex, int code, byte[] body) throws IOException {
        ex.sendResponseHeaders(code, body.length == 0 ? -1 : body.length);
        if (body.length > 0) {
            try (OutputStream os = ex.getResponseBody()) {
                int off = 0;
                while (off < body.length) {
                    int n = Math.min(65536, body.length - off);
                    os.write(body, off, n);
                    off += n;
                }
            }
        } else {
            ex.close();
        }
    }

    private static void check(String name, Object actual, Object expected) {
        if (!String.valueOf(expected).equals(String.valueOf(actual))) {
            throw new AssertionError(name + ": expected=" + expected + " actual=" + actual);
        }
    }
}
