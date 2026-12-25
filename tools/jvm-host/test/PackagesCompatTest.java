import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

import hiker.HikerRuleParser;
import hiker.HikerRuntime;
import hiker.HikerStore;

import java.io.File;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.file.Files;

import javax.crypto.Cipher;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * 受控 Packages/java 兼容层与规则媒体缓存落盘离线测试。
 * 覆盖短剧/剧场规则用到的：byte[] 句柄、ByteArrayOutputStream、AES-CTR 5 参原地 doFinal/update、
 * File/Files/Paths、GZIP、Base64、Array.newInstance、System.arraycopy，以及 _cache/*.mp4 大文件下载。
 */
public class PackagesCompatTest {
    private static int passed = 0;
    private static final byte[] BIG = new byte[9 * 1024 * 1024];

    public static void main(String[] args) throws Exception {
        for (int i = 0; i < BIG.length; i++) BIG[i] = (byte) ((i * 31 + 7) & 0xff);
        packagesBasicsTest();
        bytesArrayTest();
        fileApiTest();
        cipherTest();
        parsePageDecodedUrlTest();
        mediaCacheDownloadTest();
        System.out.println("PackagesCompatTest ALL PASS (" + passed + ")");
    }

    private static String js(String code) {
        return new HikerRuntime().setRuleJson("{}").setUrl("hiker://empty")
            .setType("string").evalJs(code);
    }

    private static void eq(String name, String actual, String expected) {
        if (expected == null ? actual != null : !expected.equals(actual)) {
            throw new AssertionError(name + ": expected=" + expected + " actual=" + actual);
        }
        passed++;
    }

    private static void check(String name, boolean cond) {
        if (!cond) throw new AssertionError(name);
        passed++;
    }

    private static void packagesBasicsTest() {
        String out = js(
            "var b = new Packages.java.io.ByteArrayOutputStream();\n" +
            "b.write([65,66,67]);\n" +
            "var sdk = Packages.android.os.Build.VERSION.SDK_INT;\n" +
            "var dec = Packages.android.util.Base64.decode('SGVsbG8=', 0);\n" +
            "var enc = Packages.java.util.Base64.getUrlEncoder().withoutPadding().encodeToString([72,105]);\n" +
            "b.toString() + '|' + sdk + '|' + dec[0] + ',' + dec[4] + '|' + enc;");
        eq("packages basics", out, "ABC|34|72,111|SGk");
    }

    private static void bytesArrayTest() {
        String out = js(
            "var a = Packages.java.lang.reflect.Array.newInstance(Packages.java.lang.Byte.TYPE, 4096);\n" +
            "for (var i = 0; i < 4096; i++) a[i] = i % 251;\n" +
            "a[4095] = 66;\n" +
            "var c = Packages.java.lang.reflect.Array.newInstance(Packages.java.lang.Byte.TYPE, 4096);\n" +
            "Packages.java.lang.System.arraycopy(a, 0, c, 0, 4096);\n" +
            "var s = new Packages.java.lang.String('x');\n" +
            "var t = Packages.java.lang.reflect.Array.newInstance(Packages.java.lang.String, 2);\n" +
            "c[0] + '|' + c[4095] + '|' + c.length + '|' + (t.length === 2);");
        eq("bytes array", out, "0|66|4096|true");
    }

    private static void fileApiTest() {
        String out = js(
            "var f = Packages.java.io.File.createTempFile('hgtest_', '.mp4');\n" +
            "var buf = Packages.java.lang.reflect.Array.newInstance(Packages.java.lang.Byte.TYPE, 4096);\n" +
            "for (var i = 0; i < 4096; i++) buf[i] = i % 251;\n" +
            "var fo = new Packages.java.io.FileOutputStream(f);\n" +
            "fo.write(buf, 0, 4096); fo.flush(); fo.close();\n" +
            "var path = String(f.getAbsolutePath());\n" +
            "var rd = Packages.java.nio.file.Files.readAllBytes(Packages.java.nio.file.Paths.get(path));\n" +
            "var r1 = rd.length + '|' + rd[0] + '|' + rd[4095] + '|' + f.exists() + '|' + f.length();\n" +
            "Packages.java.nio.file.Files.write(Packages.java.nio.file.Paths.get(path), buf);\n" +
            "var r2 = f.delete();\n" +
            "var blocked = 'ok'; try { new Packages.java.io.File('/etc/hosts'); blocked = 'leak'; } catch (e) { blocked = 'blocked'; }\n" +
            "r1 + '|' + r2 + '|' + blocked;");
        eq("file api", out, "4096|0|79|true|4096|true|blocked");

        String gz = js(
            "var src = [72,101,108,108,111,45,72,105,107,101,114];\n" +
            "var baos = new Packages.java.io.ByteArrayOutputStream();\n" +
            "var gz = new Packages.java.util.zip.GZIPOutputStream(baos);\n" +
            "gz.write(src, 0, src.length); gz.close();\n" +
            "var raw = baos.toByteArray();\n" +
            "var gis = new Packages.java.util.zip.GZIPInputStream(new Packages.java.io.ByteArrayInputStream(raw));\n" +
            "var out = []; var v;\n" +
            "while ((v = gis.read()) >= 0) out.push(v);\n" +
            "raw.length + '>' + out.length + ':' + out[0] + ':' + out[10];");
        check("gzip roundtrip", gz.startsWith("") && gz.matches("\\d+>11:72:114"));
        passed++;
    }

    private static String hex(byte[] data) {
        StringBuilder sb = new StringBuilder(data.length * 2);
        for (byte b : data) {
            sb.append(Character.forDigit((b >> 4) & 0xF, 16));
            sb.append(Character.forDigit(b & 0xF, 16));
        }
        return sb.toString();
    }

    private static String cipherJs(String cipherHex, int n, boolean twoStep) throws Exception {
        byte[] buf = new byte[n];
        for (int i = 0; i < n; i++) buf[i] = (byte) (cipherHex.charAt(i * 2) == 0 ? 0 : 0);
        // 直接传十六进制，由 JS 侧填充到 byte[] 句柄
        String arr = "var ct = '" + cipherHex + "';\n" +
            "var n = " + n + ";\n" +
            "var buf = Packages.java.lang.reflect.Array.newInstance(Packages.java.lang.Byte.TYPE, n);\n" +
            "for (var i = 0; i < n; i++) buf[i] = parseInt(ct.substr(i * 2, 2), 16);\n" +
            "var iv = Packages.java.lang.reflect.Array.newInstance(Packages.java.lang.Byte.TYPE, 16);\n" +
            "for (var j = 0; j < 16; j++) iv[j] = j;\n" +
            "var sk = new Packages.javax.crypto.spec.SecretKeySpec([0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15], 'AES');\n" +
            "var c = Packages.javax.crypto.Cipher.getInstance('AES/CTR/NoPadding');\n" +
            "c.init(2, sk, new Packages.javax.crypto.spec.IvParameterSpec(iv));\n";
        if (twoStep) {
            arr += "var pre = '';\n" +
                "var u = c.update(buf, 0, 2048, buf, 0);\n" +
                "c.doFinal(buf, 2048, n - 2048, buf, 2048);\n" +
                "pre = u + ':';\n";
        } else {
            arr += "c.doFinal(buf, 0, n, buf, 0);\n";
        }
        arr += "var s = ''; for (var k = 0; k < n; k++) s += String.fromCharCode(buf[k] & 255); " +
            (twoStep ? "pre + s" : "s");
        return js(arr);
    }

    private static void cipherTest() throws Exception {
        int n = 4096;
        byte[] plain = new byte[n];
        for (int i = 0; i < n; i++) plain[i] = (byte) ('a' + (i % 26));
        byte[] key = new byte[16], iv = new byte[16];
        for (int i = 0; i < 16; i++) { key[i] = (byte) i; iv[i] = (byte) i; }
        Cipher enc = Cipher.getInstance("AES/CTR/NoPadding");
        enc.init(Cipher.ENCRYPT_MODE, new SecretKeySpec(key, "AES"), new IvParameterSpec(iv));
        byte[] ct = enc.doFinal(plain);
        String expected = new String(plain, "ISO-8859-1");

        String out1 = cipherJs(hex(ct), n, false);
        eq("cipher inplace doFinal5", out1, expected);
        String out2 = cipherJs(hex(ct), n, true);
        eq("cipher update5 + final5", out2, "2048:" + expected);
    }

    private static void parsePageDecodedUrlTest() {
        String rule = "{\"title\":\"T\",\"version\":1,\"pages\":[{\"path\":\"p\",\"rule\":\"js:1\"}]}";
        try {
            HikerRuleParser.PageResult pr = HikerRuleParser.parsePage(
                rule, "hiker://page/p?url=https%3A%2F%2Fe.com%2Fx%3Fa%3D1%26b%3D2", null);
            eq("parsePage raw url", pr.url, "https%3A%2F%2Fe.com%2Fx%3Fa%3D1%26b%3D2");
            eq("parsePage decodedUrl", pr.decodedUrl, "https://e.com/x?a=1&b=2");
        } catch (Exception e) {
            throw new AssertionError("parsePage failed: " + e);
        }
        passed++;
    }

    private static void deleteRecursive(File f) {
        if (f == null || !f.exists()) return;
        File[] cs = f.listFiles();
        if (cs != null) for (File c : cs) deleteRecursive(c);
        f.delete();
    }

    private static void mediaCacheDownloadTest() throws Exception {
        File root = Files.createTempDirectory("hiker-pkg-test").toFile();
        HikerStore.setRootDir(new File(root, "hiker").getAbsolutePath());
        HikerStore.install();
        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/big", ex -> respond(ex, BIG));
        server.createContext("/small", ex -> respond(ex, "hello".getBytes("UTF-8")));
        server.setExecutor(null);
        server.start();
        int port = server.getAddress().getPort();
        try {
            check("resolveCacheMedia accept", HikerStore.resolveCacheMedia("hiker://files/_cache/a.mp4") != null);
            check("resolveCacheMedia reject root mp4", HikerStore.resolveCacheMedia("hiker://files/a.mp4") == null);
            check("resolveCacheMedia reject txt", HikerStore.resolveCacheMedia("hiker://files/_cache/a.txt") == null);
            check("resolveCacheMedia reject traversal", HikerStore.resolveCacheMedia("hiker://files/_cache/../a.mp4") == null);

            String code =
                "var p = downloadFile('http://127.0.0.1:" + port + "/big', 'hiker://files/_cache/big_test.mp4', {});\n" +
                "var q = downloadFile('http://127.0.0.1:" + port + "/small', 'hiker://files/_cache/small.txt', {});\n" +
                "var b = downloadFile('http://127.0.0.1:" + port + "/big', 'hiker://files/big_plain.bin', {});\n" +
                "setStrResult(p + '|' + q + '|' + b + '|' + fileExist('hiker://files/_cache/big_test.mp4') + '|'" +
                " + (readFile('hiker://files/_cache/big_test.mp4') === '') + '|' + writeFile('hiker://files/_cache/w.mp4', 'x') + '|'" +
                " + fileExist('hiker://files/_cache/w.mp4') + '|' + readFile('hiker://files/_cache/small.txt'));";
            String out = new HikerRuntime().setRuleJson("{\"title\":\"P\"}").setUrl("hiker://empty")
                .setType("string").runScript(code).getStrResult();
            String bigUrl = HikerStore.getPath("hiker://files/_cache/big_test.mp4");
            String smallUrl = HikerStore.getPath("hiker://files/_cache/small.txt");
            eq("download cache", out,
                bigUrl + "|" + smallUrl + "||true|true|undefined|false|hello");

            File big = new File(new File(HikerStore.getFilesDir(), "_cache"), "big_test.mp4");
            check("big exists", big.isFile() && big.length() == BIG.length);
            byte[] disk = Files.readAllBytes(big.toPath());
            check("big content head", disk[0] == BIG[0] && disk[12345] == BIG[12345]);
            check("big content tail", disk[disk.length - 1] == BIG[BIG.length - 1]);
            check("no tmp leftover", !new File(big.getParentFile(), big.getName() + ".dl.tmp").exists());
            check("plain target not created", !new File(HikerStore.getFilesDir(), "big_plain.bin").exists());
            check("small content", Files.readAllBytes(new File(new File(HikerStore.getFilesDir(), "_cache"), "small.txt").toPath())
                .length == 5);
        } finally {
            server.stop(0);
            deleteRecursive(root);
        }
    }

    private static void respond(HttpExchange ex, byte[] data) throws IOException {
        ex.sendResponseHeaders(200, data.length);
        try (OutputStream os = ex.getResponseBody()) {
            os.write(data);
        }
    }
}
