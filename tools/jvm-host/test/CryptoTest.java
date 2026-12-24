import hiker.HikerRuntime;
import hiker.HikerSession;
import hiker.HikerStore;

import java.io.File;
import java.nio.file.Files;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.util.Base64;

/** C8 加密/编码/插件脚本离线测试 */
public class CryptoTest {
    private static final String RULE = "{\"title\":\"加密测试\",\"version\":1,\"type\":\"3\"}";
    private static File root;

    public static void main(String[] args) throws Exception {
        root = Files.createTempDirectory("hiker-crypto-test").toFile();
        HikerStore.setRootDir(new File(root, "hiker").getAbsolutePath());
        try {
            base64AndUrlTest();
            md5Test();
            aesTest();
            rc4Test();
            hexAndBase64ObjTest();
            rsaTest();
            privateJsTest();
            cryptoJsTest();
        } finally {
            deleteRecursive(root);
        }
        System.out.println("CryptoTest: ALL PASS");
    }

    private static HikerSession run(String js) {
        return new HikerRuntime().setRuleJson(RULE).setUrl("https://e.com/").setType("string").runScript(js);
    }

    private static void base64AndUrlTest() {
        HikerSession s = run(
            "setStrResult(base64Encode('hello') + '|' + base64Decode('aGVsbG8=') + '|' + base64Encode('中文') + '|'" +
            " + base64Decode(base64Encode('中文')) + '|' + encodeStr('中文', 'GBK') + '|'" +
            " + decodeStr('%D6%D0%CE%C4', 'GBK') + '|' + encodeStr('中文', 'UTF-8') + '|'" +
            " + decodeStr('a+b', 'UTF-8') + '|' + base64Decode('not-base64!!'));");
        check("base64/url error", s.getError(), null);
        check("base64/url", s.getStrResult(), "aGVsbG8=|hello|5Lit5paH|中文|%D6%D0%CE%C4|中文|中文|a+b|");
    }

    private static void md5Test() {
        HikerSession s = run(
            "writeHexFile('hiker://files/ab.bin', '4142');\n" +
            "setStrResult(md5('abc') + '|' + md5('') + '|' + md5('hiker://files/ab.bin'));");
        check("md5 error", s.getError(), null);
        check("md5", s.getStrResult(), "900150983cd24fb0d6963f7d28e17f72|d41d8cd98f00b204e9800998ecf8427e|b86fc6b051f63d73de262d4c34e3a0a9");
    }

    private static void aesTest() {
        HikerSession s = run(
            "var e = aesEncode('1234567890123456', 'hello');\n" +
            "setStrResult(e + '|' + aesDecode('1234567890123456', e) + '|' + aesDecode('wrongkey', e));");
        check("aes error", s.getError(), null);
        check("aes", s.getStrResult(), "ftzBwhjj73BJZLAJMD0W3Q==|hello|");
    }

    private static void rc4Test() {
        HikerSession s = run(
            "var e = rc4.encode('Plaintext', 'Key', 'UTF-8');\n" +
            "var e2 = rc4.encode('你好', 'key', 'UTF-8');\n" +
            "setStrResult(e + '|' + rc4.decode(e, 'Key', 'UTF-8') + '|' + rc4.decode(e2, 'key', 'UTF-8'));");
        check("rc4 error", s.getError(), null);
        check("rc4", s.getStrResult(), "u/MW6NlArwrT|Plaintext|你好");
    }

    private static void hexAndBase64ObjTest() {
        HikerSession s = run(
            "var b = hexToBytes('4142');\n" +
            "var b3 = hexToBytes('aaa');\n" +
            "var dec = _base64.decode('QUI=');\n" +
            "setStrResult(b.length + ':' + b[0] + ':' + b[1] + '|' + b3.length + '|'" +
            " + _base64.encodeToString(b, _base64.NO_WRAP) + '|' + _base64.decodeToString('QUI=') + '|'" +
            " + dec.length + ':' + dec[0] + ':' + dec[1]);");
        check("hex/base64 error", s.getError(), null);
        check("hex/base64", s.getStrResult(), "2:65:66|1|QUI=|AB|2:65:66");
    }

    private static void rsaTest() throws Exception {
        KeyPairGenerator gen = KeyPairGenerator.getInstance("RSA");
        gen.initialize(1024);
        KeyPair kp = gen.generateKeyPair();
        String pub = Base64.getEncoder().encodeToString(kp.getPublic().getEncoded());
        String pri = Base64.getEncoder().encodeToString(kp.getPrivate().getEncoded());

        HikerSession s = run(
            "var pub = '" + pub + "';\n" +
            "var pri = '" + pri + "';\n" +
            "var e1 = rsaEncrypt('hello', pub, {type: 1});\n" +
            "var d1 = rsaDecrypt(e1, pri, {type: 1});\n" +
            "var e2 = rsaEncrypt('hello', pri, {type: 2});\n" +
            "var d2 = rsaDecrypt(e2, pub, {type: 2});\n" +
            "var longText = '';\n" +
            "for (var i = 0; i < 300; i++) longText += 'a';\n" +
            "var e3 = rsaEncrypt(longText, pub, {type: 1, long: 2});\n" +
            "var d3 = rsaDecrypt(e3, pri, {type: 1, long: 2});\n" +
            "var e4 = rsaEncrypt(longText, pub, {type: 1, long: 2, block: false});\n" +
            "var d4 = rsaDecrypt(e4, pri, {type: 1, long: 2, block: false});\n" +
            "var bad = rsaEncrypt('hello', 'not-a-key', null);\n" +
            "setStrResult(d1 + '|' + d2 + '|' + (d3 === longText) + '|' + (d4 === longText) + '|' + (e1.length > 0) + '|' + bad);");
        check("rsa error", s.getError(), null);
        check("rsa", s.getStrResult(), "hello|hello|true|true|true|");
    }

    private static void privateJsTest() {
        HikerSession s = run(
            "var code = 'var pv = 7; setStrResult(\"pv=\" + pv + \"|\" + (typeof pv));';\n" +
            "var enc = getPrivateJS(code);\n" +
            "evalPrivateJS(enc);");
        check("private js error", s.getError(), null);
        check("private js", s.getStrResult(), "pv=7|number");

        HikerSession s2 = run(
            "var enc = getPrivateJS('abc');\n" +
            "setStrResult(aesDecode('1234567890kkkk', enc));");
        check("private js encode", s2.getStrResult(), "abc");
    }

    private static void cryptoJsTest() {
        HikerSession s = run(
            "eval(getCryptoJS());\n" +
            "var md5v = CryptoJS.MD5('abc').toString();\n" +
            "var enc = CryptoJS.AES.encrypt('hello', CryptoJS.enc.Utf8.parse('1234567890123456'), " +
            "{mode: CryptoJS.mode.ECB, padding: CryptoJS.pad.Pkcs7}).toString();\n" +
            "var dec = CryptoJS.AES.decrypt(enc, CryptoJS.enc.Utf8.parse('1234567890123456'), " +
            "{mode: CryptoJS.mode.ECB, padding: CryptoJS.pad.Pkcs7}).toString(CryptoJS.enc.Utf8);\n" +
            "setStrResult(md5v + '|' + dec + '|' + enc);");
        check("cryptojs error", s.getError(), null);
        String r = s.getStrResult();
        check("cryptojs md5", r != null && r.startsWith("900150983cd24fb0d6963f7d28e17f72|hello|"), true);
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
