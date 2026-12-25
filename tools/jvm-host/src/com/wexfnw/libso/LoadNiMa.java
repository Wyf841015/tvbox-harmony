package com.wexfnw.libso;

/**
 * wexguard 原生过滤库 com.wexfnw.libso.LoadNiMa 的纯 JVM 替身。
 *
 * 原版类的 <clinit> 会通过 InitOrigin.classLoader().getResourceAsStream("assets/libwex_v8.so")
 * 读取随 payload 分发的 ARM64 原生库，写到 cacheDir 后 System.load()。在纯 JVM 宿主中：
 *  1) convertGuardJar 只把 payload classes.dex 转成 godex_*.jar，assets/libwex_v*.so 不在 jar 内；
 *  2) InitOrigin.classLoader() 还会被 NativeAmns loader 覆写，同样看不到 payload assets。
 * 于是 getResourceAsStream 返回 null → InputStream.read(null) 抛 NPE → <clinit> 失败 →
 * 所有引用 LoadNiMa.contains() 的 csp_*Guard 源在 categoryContent/detailContent 阶段
 * 直接抛 ExceptionInInitializerError（例如 aiwex 订阅的 csp_WexAiJianPianGuard）。
 *
 * 宿主通过 SpiderRunner.ChildFirstLoader 的 parent-first 白名单优先加载本类，
 * contains() 统一返回 false（不做黑名单过滤），保证解析链路可用且不依赖原生 so。
 */
public class LoadNiMa {
    public static boolean contains(String s) {
        return false;
    }
}
