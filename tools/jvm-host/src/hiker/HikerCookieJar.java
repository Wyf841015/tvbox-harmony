package hiker;

import java.net.URI;
import java.text.ParseException;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/**
 * C4: 进程内 Cookie Jar（按 host 存储，线程安全）。
 *
 * 仅保存 name=value 与属性中的 domain/path 简化匹配；供 fetch 自动携带与 getCookie 查询。
 */
public final class HikerCookieJar {
    private static final HikerCookieJar INSTANCE = new HikerCookieJar();

    /** host(lowercase) -> (name -> value) */
    private static final int MAX_HOSTS = 2000;
    private static final int MAX_COOKIES_PER_HOST = 100;
    private final Map<String, Map<String, String>> store = new ConcurrentHashMap<String, Map<String, String>>();

    private HikerCookieJar() {}

    public static HikerCookieJar get() {
        return INSTANCE;
    }

    public void storeFromResponse(String requestUrl, List<String> setCookies) {
        if (setCookies == null || setCookies.isEmpty()) return;
        String host = hostOf(requestUrl);
        if (host == null) return;
        for (String raw : setCookies) {
            if (raw == null) continue;
            String[] parts = raw.split(";");
            if (parts.length == 0) continue;
            String nv = parts[0].trim();
            int eq = nv.indexOf('=');
            if (eq <= 0) continue;
            String name = nv.substring(0, eq).trim();
            String value = nv.substring(eq + 1).trim();
            String targetHost = host;
            boolean expired = false;
            for (int i = 1; i < parts.length; i++) {
                String attr = parts[i].trim();
                String lower = attr.toLowerCase(Locale.ROOT);
                if (lower.startsWith("domain=")) {
                    String d = attr.substring("domain=".length()).trim().toLowerCase(Locale.ROOT);
                    if (d.startsWith(".")) d = d.substring(1);
                    // 只允许把 Cookie 归属到请求 host 或其合法父域，拒绝跨域 Domain 注入
                    if (!d.isEmpty() && domainAllowed(host, d)) targetHost = d;
                } else if (lower.startsWith("max-age=")) {
                    try {
                        if (Long.parseLong(attr.substring("max-age=".length()).trim()) <= 0) expired = true;
                    } catch (NumberFormatException ignored) {}
                } else if (lower.startsWith("expires=")) {
                    if (expiredDate(attr.substring("expires=".length()).trim())) expired = true;
                }
            }
            if (expired) {
                remove(targetHost, name);
            } else {
                put(targetHost, name, value);
            }
        }
        if (store.size() > MAX_HOSTS) pruneExpired();
    }

    private static boolean domainAllowed(String host, String domain) {
        if (host.equals(domain)) return true;
        if (!domain.contains(".")) return false;
        if (host.matches("^\\d{1,3}(\\.\\d{1,3}){3}$") || host.contains(":")) return false;
        return host.endsWith("." + domain);
    }

    private static boolean expiredDate(String raw) {
        if (raw == null || raw.isEmpty()) return false;
        String[] formats = { "EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, dd-MMM-yyyy HH:mm:ss zzz" };
        for (String fmt : formats) {
            try {
                SimpleDateFormat sdf = new SimpleDateFormat(fmt, Locale.US);
                sdf.setLenient(true);
                Date d = sdf.parse(raw);
                return d != null && d.getTime() <= System.currentTimeMillis();
            } catch (ParseException ignored) {}
        }
        return raw.contains("1970");
    }

    private void pruneExpired() {
        Iterator<Map.Entry<String, Map<String, String>>> it = store.entrySet().iterator();
        while (it.hasNext()) {
            Map<String, String> m = it.next().getValue();
            synchronized (m) {
                if (m.isEmpty()) it.remove();
            }
        }
    }

    private void put(String host, String name, String value) {
        Map<String, String> m = store.get(host);
        if (m == null) {
            if (store.size() >= MAX_HOSTS) return;
            m = new LinkedHashMap<String, String>();
            Map<String, String> prev = store.putIfAbsent(host, m);
            if (prev != null) m = prev;
        }
        synchronized (m) {
            if (!m.containsKey(name) && m.size() >= MAX_COOKIES_PER_HOST) return;
            m.put(name, value);
        }
    }

    private void remove(String host, String name) {
        Map<String, String> m = store.get(host);
        if (m == null) return;
        synchronized (m) {
            m.remove(name);
        }
    }

    /** 返回给该 URL 的 Cookie 请求头值；无则返回 null */
    public String getCookieHeader(String url) {
        String host = hostOf(url);
        if (host == null) return null;
        StringBuilder sb = new StringBuilder();
        // 先匹配精确 host，再匹配父域
        String h = host;
        while (h != null && !h.isEmpty()) {
            Map<String, String> m = store.get(h);
            if (m != null) {
                synchronized (m) {
                    for (Map.Entry<String, String> e : m.entrySet()) {
                        if (sb.length() > 0) sb.append("; ");
                        sb.append(e.getKey()).append('=').append(e.getValue());
                    }
                }
            }
            int dot = h.indexOf('.');
            if (dot <= 0 || h.indexOf('.', dot + 1) < 0) break;
            h = h.substring(dot + 1);
        }
        return sb.length() == 0 ? null : sb.toString();
    }

    public void clear() {
        store.clear();
    }

    private static String hostOf(String url) {
        if (url == null || url.isEmpty()) return null;
        try {
            String host = URI.create(url).getHost();
            return host == null ? null : host.toLowerCase(Locale.ROOT);
        } catch (Exception e) {
            return null;
        }
    }
}
