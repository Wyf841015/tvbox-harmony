package com.github.catvod.crawler;

import android.content.Context;
import java.util.HashMap;
import java.util.List;

// 仅为在 app_process 环境下加载 Guard 类而提供的 Spider 基类桩
public class Spider {
    public String siteKey;
    public boolean isRequested;

    public Spider() {}

    public void init(Context context, String extend) {}

    public String homeContent(boolean filter) { return "{}"; }

    public String homeVideoContent() { return "{}"; }

    public String categoryContent(String tid, String pg, boolean filter, HashMap<String, String> extend) { return "{}"; }

    public String detailContent(List<String> ids) { return "{}"; }

    public String searchContent(String key, boolean quick) { return "{}"; }

    public String searchContent(String key, boolean quick, String pg) { return "{}"; }

    public String playerContent(String flag, String id, List<String> vipFlags) { return "{}"; }

    public String action(String action) { return "{}"; }

    public void destroy() {}
}
