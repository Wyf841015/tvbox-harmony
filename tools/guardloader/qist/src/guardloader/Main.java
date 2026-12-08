package guardloader;

import android.app.Application;
import android.content.Context;
import android.content.pm.ApplicationInfo;

import java.io.File;
import java.lang.reflect.Field;
import java.lang.reflect.Method;

/**
 * 在 Android app_process 环境下完整复刻宿主（TVBox/catvod）的加载流程：
 *
 *   Init$Loader.<clinit> 持有 Init 单例，Init 有三个静态字段：
 *     Application app / ClassLoader classLoader / DexClassLoader dexLoader
 *   先反射注入 app + classLoader，再触发 DexNative.<clinit>
 *   （它会把 assets/wexguard_v{7,8}.so 释放到 cache/.wexfnwXXXX 并 System.load），
 *   最后调 DexNative.getLoader(app) 看它释放出的 config.db 是否已解密。
 */
public class Main {

    static final String TAG = "[GuardLoader] ";
    static final File ROOT = new File("/data/local/tmp/guardwork_qist");

    /** Application 类型的伪 Context：app_process 默认 context 无 data dir，这里全部覆盖 */
    static class FakeApp extends Application {
        FakeApp() { ROOT.mkdirs(); }

        private File dir(String n) { File f = new File(ROOT, n); f.mkdirs(); return f; }

        @Override public Context getApplicationContext() { return this; }
        @Override public File getCacheDir() { return dir("cache"); }
        @Override public File getCodeCacheDir() { return dir("code_cache"); }
        @Override public File getFilesDir() { return dir("files"); }
        @Override public File getNoBackupFilesDir() { return dir("no_backup"); }
        @Override public File getExternalCacheDir() { return dir("ext_cache"); }
        @Override public File getExternalFilesDir(String t) { return dir("ext_files"); }
        @Override public File getDir(String n, int m) { return dir(n); }
        @Override public String getPackageName() { return "com.github.catvod.spider"; }
        @Override public String getOpPackageName() { return "com.github.catvod.spider"; }
        @Override public ClassLoader getClassLoader() { return Main.class.getClassLoader(); }
        @Override public Context createPackageContext(String n, int f) { return this; }

        @Override public ApplicationInfo getApplicationInfo() {
            ApplicationInfo ai = new ApplicationInfo();
            ai.packageName = "com.github.catvod.spider";
            ai.dataDir = ROOT.getAbsolutePath();
            ai.sourceDir = ROOT.getAbsolutePath();
            ai.nativeLibraryDir = ROOT.getAbsolutePath();
            ai.flags = ApplicationInfo.FLAG_DEBUGGABLE;
            return ai;
        }
    }

    public static void main(String[] args) {
        log("start");
        try {
            if (android.os.Looper.myLooper() == null) {
                android.os.Looper.prepare();
                log("Looper.prepare() OK -> " + android.os.Looper.myLooper());
            }
        } catch (Throwable t) { log("Looper.prepare fail: " + t); }
        try { run(args); } catch (Throwable t) { log("FATAL " + t); t.printStackTrace(System.out); }
        log("done");
    }

    static void run(String[] args) throws Exception {
        FakeApp app = new FakeApp();
        log("fake app: cache=" + app.getCacheDir() + " cl=" + app.getClassLoader());
        ClassLoader guardCl = Main.class.getClassLoader();
        log("resource assets/wexguard_v8.so = " + guardCl.getResource("assets/wexguard_v8.so"));
        log("resource assets/wexshinidie.guard = " + guardCl.getResource("assets/wexshinidie.guard"));

        // 1) 注入 Init 的三个静态字段
        Class<?> initLoaderC = Class.forName("com.github.catvod.spider.Init$Loader");
        Field instF = initLoaderC.getDeclaredField("oOoOoOoOoOoOoO0o");
        instF.setAccessible(true);
        Object initInst = instF.get(null);
        log("Init instance = " + initInst);

        Class<?> initC = Class.forName("com.github.catvod.spider.Init");
        for (Field f : initC.getDeclaredFields()) {
            f.setAccessible(true);
            if (f.getType() == Application.class) {
                f.set(initInst, app);
                log("set Init." + f.getName() + " = app");
            } else if (f.getType() == ClassLoader.class) {
                f.set(initInst, guardCl);
                log("set Init." + f.getName() + " = guardCl");
            }
        }
        // 验证 context()/classLoader() 生效
        Method ctxM = initC.getDeclaredMethod("context");
        ctxM.setAccessible(true);
        log("Init.context() = " + ctxM.invoke(null));
        Method clM = initC.getDeclaredMethod("classLoader");
        clM.setAccessible(true);
        log("Init.classLoader() = " + clM.invoke(null));

        // 2) 触发 DexNative.<clinit>：释放 so 到 cache 并 System.load
        Class<?> dexNative;
        try {
            dexNative = Class.forName("com.github.catvod.spider.DexNative");
            log("DexNative = " + dexNative);
        } catch (Throwable t) {
            log("DexNative fail: " + t);
            Throwable c = t;
            while (c != null) { log("  cause: " + c); c = c.getCause(); }
            t.printStackTrace(System.out);
            logTree(ROOT, 0);
            return;
        }
        for (Method m : dexNative.getDeclaredMethods())
            log("  native: " + m.getName());
        logTree(ROOT, 0);

        // 3) 调 getLoader（同时后台轮询抓取 so 写出的解密 DEX，它写完会被删掉）
        Object loader = null;
        File sharedbDir = new File(ROOT, "code_cache/sharedb");
        final boolean[] keepDumping = {true};
        final File dumpDir = new File("/data/local/tmp/guarddump_qist");
        dumpDir.mkdirs();
        Thread dumper = new Thread(new Runnable() {
            @Override public void run() {
                while (keepDumping[0]) {
                    try {
                        File[] kids = sharedbDir.listFiles();
                        if (kids != null) {
                            for (File k : kids) {
                                if (k.isFile() && k.length() > 0) {
                                    File dst = new File(dumpDir, k.getName());
                                    if (!dst.exists() || dst.length() != k.length()) {
                                        byte[] data = readAll(k);
                                        if (data != null && data.length > 0) {
                                            writeAll(dst, data);
                                            log("DUMPED " + k.getName() + " -> " + dst + "  " + data.length + "B  head=" + hex(data, 8));
                                        }
                                    }
                                }
                            }
                        }
                    } catch (Throwable ignore) {}
                    try { Thread.sleep(2); } catch (Throwable ignore) {}
                }
            }
        });
        dumper.setDaemon(true);
        dumper.start();

        try {
            Method gl = dexNative.getDeclaredMethod("getLoader", Object.class);
            gl.setAccessible(true);
            loader = gl.invoke(null, app);
            log("getLoader -> " + loader);
        } catch (Throwable t) {
            log("getLoader FAILED: " + t);
            Throwable c = t.getCause();
            while (c != null) { log("  cause: " + c); c = c.getCause(); }
            t.printStackTrace(System.out);
        }
        keepDumping[0] = false;
        log("--- dump 收尾 ---");
        logTree(dumpDir, 0);
        logTree(ROOT, 0);

        // 4) 试 getSpider 并调用它的方法拿真实数据
        try {
            Method gs = dexNative.getDeclaredMethod("getSpider", Object.class, String.class);
            gs.setAccessible(true);
            // 支持命令行指定源类名，缺省测几个典型源
            String[] targets = args.length > 0 ? args : new String[]{
                    "com.github.catvod.spider.AiNewHuaJuanGuard",
                    "com.github.catvod.spider.AiNewWoggGuard",
                    "com.github.catvod.spider.BiliGuard",
                    "com.github.catvod.spider.NewDouBanGuard",
                    "com.github.catvod.spider.AiQwMkvGuard",
                    "com.github.catvod.spider.WexAppV7Guard"
            };
            for (String target : targets) {
                log("==================== " + target + " ====================");
                Object sp = null;
                try {
                    sp = gs.invoke(null, loader, target);
                } catch (Throwable t) {
                    log("  getSpider FAILED: " + root(t));
                }
                if (sp == null) { log("  -> null"); continue; }
                Class<?> sc = sp.getClass();
                log("  impl = " + sc.getName() + "  super=" + sc.getSuperclass().getSimpleName());
                try {
                    Method im = sc.getMethod("init", Context.class, String.class);
                    im.setAccessible(true);
                    im.invoke(sp, app, "");
                } catch (Throwable t) {
                    log("  init FAILED: " + root(t));
                }
                callAndPrint(sp, "homeContent", new Class[]{boolean.class}, new Object[]{false}, 400);
                callAndPrint(sp, "searchContent", new Class[]{String.class, boolean.class}, new Object[]{"庆余年", false}, 400);
            }
        } catch (Throwable t) {
            log("getSpider FAILED: " + t);
            Throwable c = t.getCause();
            while (c != null) { log("  cause: " + c); c = c.getCause(); }
            t.printStackTrace(System.out);
        }
    }

    static Throwable root(Throwable t) {
        Throwable c = t;
        while (c.getCause() != null) c = c.getCause();
        return c;
    }

    static void callAndPrint(Object sp, String name, Class<?>[] sig, Object[] args, int maxLen) {
        try {
            Method m = sp.getClass().getMethod(name, sig);
            m.setAccessible(true);
            long t0 = System.currentTimeMillis();
            Object r = m.invoke(sp, args);
            long ms = System.currentTimeMillis() - t0;
            String s = String.valueOf(r);
            log("  " + name + " (" + ms + "ms) " + (s.length() > maxLen ? s.substring(0, maxLen) + "...[" + s.length() + " chars]" : s));
        } catch (Throwable t) {
            log("  " + name + " FAILED: " + root(t));
        }
    }

    static byte[] readAll(File f) {
        try {
            java.io.FileInputStream in = new java.io.FileInputStream(f);
            try {
                long len = f.length();
                if (len <= 0 || len > 64L * 1024 * 1024) return null;
                byte[] buf = new byte[(int) len];
                int off = 0;
                while (off < buf.length) {
                    int n = in.read(buf, off, buf.length - off);
                    if (n <= 0) break;
                    off += n;
                }
                if (off == buf.length) return buf;
                byte[] out = new byte[off];
                System.arraycopy(buf, 0, out, 0, off);
                return out;
            } finally { in.close(); }
        } catch (Throwable t) { return null; }
    }

    static void writeAll(File f, byte[] data) {
        try {
            java.io.FileOutputStream out = new java.io.FileOutputStream(f);
            try { out.write(data); } finally { out.close(); }
        } catch (Throwable ignore) {}
    }

    static String hex(byte[] b, int n) {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < Math.min(n, b.length); i++) sb.append(String.format("%02x", b[i]));
        return sb.toString();
    }

    static void logTree(File f, int d) {
        if (f == null || d > 5) return;
        File[] kids = f.listFiles();
        if (kids == null) return;
        for (File k : kids) {
            if (k.isDirectory()) { log("  [d] " + k.getAbsolutePath()); logTree(k, d + 1); }
            else log("  [f] " + k.getAbsolutePath() + "  " + k.length() + "B");
        }
    }

    static void log(String s) { System.out.println(TAG + s); }
}
