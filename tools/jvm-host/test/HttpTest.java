import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import com.sun.net.httpserver.HttpServer;
import hiker.HikerHttp;
import hiker.HikerRuntime;
import hiker.HikerSession;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Map;

/** C4 离线网络 API 测试（本地 HttpServer，不依赖外网） */
public class HttpTest {
    private static String base;

    public static void main(String[] args) throws Exception {
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/html", ex -> send(ex, 200, "text/html; charset=utf-8", "<h1>你好</h1>".getBytes(StandardCharsets.UTF_8), null));
        server.createContext("/gbk", ex -> {
            String xTest = ex.getRequestHeaders().getFirst("X-Test");
            send(ex, 200, "text/html", ("中文GBK:" + xTest).getBytes(Charset.forName("GBK")), null);
        });
        server.createContext("/echo", ex -> {
            String body = readBody(ex.getRequestBody());
            String s = ex.getRequestMethod() + "|" + ex.getRequestURI().getRawQuery() + "|" + body
                + "|" + ex.getRequestHeaders().getFirst("Content-Type")
                + "|" + ex.getRequestHeaders().getFirst("X-Test")
                + "|" + ex.getRequestHeaders().getFirst("Cookie")
                + "|" + ex.getRequestHeaders().getFirst("User-Agent");
            send(ex, 200, "text/plain; charset=utf-8", s.getBytes(StandardCharsets.UTF_8), null);
        });
        server.createContext("/setcookie", ex -> {
            ex.getResponseHeaders().add("Set-Cookie", "sid=abc; Path=/");
            send(ex, 200, "text/plain", "ok".getBytes(StandardCharsets.UTF_8), null);
        });
        server.createContext("/redir", ex -> {
            ex.getResponseHeaders().add("Location", base + "/echo");
            send(ex, 302, "text/plain", new byte[0], null);
        });
        server.createContext("/hex", ex -> send(ex, 200, "application/octet-stream", new byte[]{0x41, 0x42}, null));
        server.createContext("/slow", ex -> {
            try { Thread.sleep(1500); } catch (InterruptedException ignored) {}
            send(ex, 200, "text/plain", "late".getBytes(StandardCharsets.UTF_8), null);
        });
        server.start();
        int port = server.getAddress().getPort();
        base = "http://127.0.0.1:" + port;
        try {
            urlEnhanceTest();
            fetchTest();
            postTest();
            cookieTest();
            redirectAndStatusTest();
            hexAndBatchTest();
            timeoutTest();
            jsEndToEndTest();
        } finally {
            server.stop(0);
        }
        System.out.println("HttpTest: ALL PASS");
    }

    private static void urlEnhanceTest() {
        HikerHttp.UrlSpec s = HikerHttp.parseUrl("https://e.com/a?x=1？？y;POST;GBK;{X-Test@1&&Cookie@a=1；；b=2}");
        check("url", s.url, "https://e.com/a?x=1?y");
        check("method", s.method, "POST");
        check("charset", s.charset, "GBK");
        check("hdr x-test", s.headers.get("X-Test"), "1");
        check("hdr cookie", s.headers.get("Cookie"), "a=1;b=2");
        // 真实请求：GBK 解码 + URL 头
        String body = HikerHttp.fetch(base + "/gbk;get;GBK;{X-Test@yes}", null);
        check("gbk body", body, "中文GBK:yes");
    }

    private static void fetchTest() {
        String html = HikerHttp.fetch(base + "/html", null);
        check("fetch html", html.contains("你好"), true);
        Map<String, Object> op = new java.util.LinkedHashMap<String, Object>();
        op.put("withHeaders", Boolean.TRUE);
        String wrapped = HikerHttp.fetch(base + "/html", op);
        check("withHeaders body", wrapped.contains("\"body\":\"<h1>你好</h1>\""), true);
        check("withHeaders status", wrapped.contains("\"statusCode\":200"), true);
        check("withHeaders headers", wrapped.contains("\"content-type\""), true);
    }

    private static void postTest() {
        Map<String, Object> op = new java.util.LinkedHashMap<String, Object>();
        op.put("body", "a=1&b=中");
        String r = HikerHttp.post(base + "/echo", op, false);
        check("post form body", r.contains("POST|"), true);
        check("post form encoded", r.contains("a=1&b=%E4%B8%AD"), true);
        check("post form ct", r.contains("application/x-www-form-urlencoded"), true);

        Map<String, Object> op2 = new java.util.LinkedHashMap<String, Object>();
        Map<String, Object> form = new java.util.LinkedHashMap<String, Object>();
        form.put("x", "1");
        op2.put("body", form);
        String r2 = HikerHttp.post(base + "/echo", op2, false);
        check("post map body", r2.contains("|x=1|"), true);

        Map<String, Object> op3 = new java.util.LinkedHashMap<String, Object>();
        op3.put("method", "POST");
        op3.put("body", "{\"a\":1}");
        String r3 = HikerHttp.fetch(base + "/echo", op3);
        check("post json body", r3.contains("|{\"a\":1}|application/json"), true);
    }

    private static void cookieTest() {
        HikerCookieJarCheck();
        String fc = HikerHttp.fetchCookie(base + "/setcookie", null);
        check("fetchCookie", fc.contains("sid=abc"), true);
        String echo = HikerHttp.fetch(base + "/echo", null);
        check("cookie sent", echo.contains("|sid=abc|"), true);
        check("getCookie", HikerHttp.getCookie(base + "/echo"), "sid=abc");
    }

    private static void HikerCookieJarCheck() {
        // 保证测试独立：清空 jar 后再验证
        hiker.HikerCookieJar.get().clear();
    }

    private static void redirectAndStatusTest() {
        Map<String, Object> op = new java.util.LinkedHashMap<String, Object>();
        op.put("redirect", Boolean.FALSE);
        op.put("withStatusCode", Boolean.TRUE);
        String r = HikerHttp.fetch(base + "/redir", op);
        check("no redirect status", r.contains("\"statusCode\":302"), true);
        String r2 = HikerHttp.fetch(base + "/redir", null);
        check("follow redirect", r2.contains("GET|"), true);
    }

    private static void hexAndBatchTest() {
        Map<String, Object> op = new java.util.LinkedHashMap<String, Object>();
        op.put("toHex", Boolean.TRUE);
        check("toHex", HikerHttp.fetch(base + "/hex", op), "4142");

        Map<String, Object> p1 = new java.util.LinkedHashMap<String, Object>();
        p1.put("url", base + "/hex");
        Map<String, Object> o1 = new java.util.LinkedHashMap<String, Object>();
        o1.put("toHex", Boolean.TRUE);
        p1.put("options", o1);
        Map<String, Object> p2 = new java.util.LinkedHashMap<String, Object>();
        p2.put("url", base + "/html");
        List<Object> params = new java.util.ArrayList<Object>();
        params.add(p1);
        params.add(p2);
        String batch = HikerHttp.batchFetch(params, 2);
        check("batch", batch.contains("4142") && batch.contains("你好"), true);
    }

    private static void timeoutTest() {
        Map<String, Object> op = new java.util.LinkedHashMap<String, Object>();
        op.put("timeout", 200);
        long t0 = System.currentTimeMillis();
        String r = HikerHttp.fetch(base + "/slow", op);
        long cost = System.currentTimeMillis() - t0;
        check("timeout empty", r, "");
        check("timeout cost < 1200", cost < 1200, true);
        // withHeaders 时错误写入 error 字段
        op.put("withHeaders", Boolean.TRUE);
        String r2 = HikerHttp.fetch(base + "/slow", op);
        check("timeout wrapper error", r2.contains("\"error\":\"") && !r2.contains("\"error\":null"), true);
    }

    private static void jsEndToEndTest() {
        HikerRuntime rt = new HikerRuntime().setRuleJson("{\"title\":\"网络测试\"}").setUrl(base);
        HikerSession s = rt.runScript(
            "var a = fetch(MY_URL + '/html');\n" +
            "var b = fetch(MY_URL + '/html', {withHeaders: true});\n" +
            "var c = request(MY_URL + '/echo');\n" +
            "var d = post(MY_URL + '/echo', {body: 'k=v'});\n" +
            "var e = fetchCookie(MY_URL + '/setcookie');\n" +
            "var g = getCookie(MY_URL + '/echo');\n" +
            "var h = batchFetch([{url: MY_URL + '/html'}, {url: MY_URL + '/hex', options: {toHex: true}}], 2);\n" +
            "setStrResult([a.indexOf('你好')>=0, b.indexOf('\"statusCode\":200')>=0, c.indexOf('Android')>=0, d.indexOf('POST|')>=0, e.indexOf('sid=abc')>=0, g, h[0].indexOf('你好')>=0, h[1]].join('|'));");
        check("js error", s.getError(), null);
        check("js result", s.getStrResult(), "true|true|true|true|true|sid=abc|true|4142");
    }

    private static void send(HttpExchange ex, int code, String contentType, byte[] body, String extra) throws IOException {
        ex.getResponseHeaders().set("Content-Type", contentType);
        if (extra != null) ex.getResponseHeaders().set("X-Extra", extra);
        ex.sendResponseHeaders(code, body.length == 0 ? -1 : body.length);
        OutputStream os = ex.getResponseBody();
        if (body.length > 0) os.write(body);
        os.close();
    }

    private static String readBody(InputStream in) throws IOException {
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        byte[] buf = new byte[1024];
        int n;
        while ((n = in.read(buf)) != -1) bos.write(buf, 0, n);
        return new String(bos.toByteArray(), StandardCharsets.UTF_8);
    }

    private static void check(String name, Object actual, Object expected) {
        if (!String.valueOf(expected).equals(String.valueOf(actual))) {
            throw new AssertionError(name + ": expected=" + expected + " actual=" + actual);
        }
    }
}
