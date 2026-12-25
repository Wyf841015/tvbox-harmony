import com.github.catvod.spider.HikerRule;
import com.google.gson.Gson;
import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import hiker.HikerSession;
import hiker.HikerStore;

import java.io.File;
import java.util.HashMap;
import java.util.Map;

/** 离线回归：顶栏「分类」按钮为纯 hiker://page/ 跳转时，下钻子页真实分类与筛选并支持分页。 */
public class UiSubpageCategoryTest {
    private static final Gson G = new Gson();
    private static int passed = 0;

    public static void main(String[] args) throws Exception {
        String root = System.getProperty("java.io.tmpdir") + "/hiker-ui-subpage-test-" + System.currentTimeMillis();
        new File(root, "storage").mkdirs();
        HikerStore.setRootDir(root);
        HikerStore.install();

        String homeJs = "var d=[];"
            + "d.push({title:'收藏',col_type:'icon_5',pic_url:'p.png',url:'hiker://page/fav'});"
            + "d.push({title:'分类',col_type:'icon_5',pic_url:'p.png',url:'hiker://page/fen?c=&sort=hot&p=1#fypage'});"
            + "d.push({title:'搜索',col_type:'icon_5',pic_url:'p.png',url:'hiker://page/ss'});"
            + "d.push({title:'首页推荐片',col_type:'movie_3',pic_url:'p.png',url:'hiker://page/detail?id=9'});"
            + "setResult(d);";

        // 子页模拟常见小程序写法：chip 用 decodeURIComponent(encodeURIComponent(v)) 写状态并附带 Date.now() 防重戳
        String fenJs = "function qp(n){var m=String(MY_URL||'').match(new RegExp('[?&]'+n+'=([^&#]*)'));return m?m[1]:''}"
            + "var qstr=String(MY_URL||'').split('?')[1]||'';"
            + "var seen=String(getMyVar('ut_nav',''));var fresh=qstr!==''&&qstr!==seen;"
            + "if(fresh){putMyVar('ut_nav',qstr);putMyVar('ut_c',qp('c'));putMyVar('ut_sort',qp('sort')||'hot');}"
            + "var c=String(getMyVar('ut_c','')),sort=String(getMyVar('ut_sort','hot'))||'hot',area=String(getMyVar('ut_area',''));"
            + "var open=String(getMyVar('ut_open','0'))==='1';"
            + "function link(pairs){var s='(function(){';for(var i=0;i<pairs.length;i++){s+='putMyVar(\"'+pairs[i][0]+'\",decodeURIComponent(\"'+encodeURIComponent(pairs[i][1])+'\"));';}"
            + "s+='putMyVar(\"ut_rst\",decodeURIComponent(\"'+String(Date.now())+'\"));refreshPage(true);return \"hiker://empty\"})()';"
            + "return 'hiker://empty@lazyRule=.js:'+s;}"
            + "var d=[],types=['电影','剧集','动漫'];"
            + "d.push({title:'◀ 首页',col_type:'scroll_button',url:'hiker://page/hs'});"
            + "for(var i=0;i<types.length;i++){d.push({title:(types[i]===c?'🟢 ':'')+types[i],col_type:'scroll_button',url:link([['ut_c',types[i]],['ut_sort',sort],['ut_area',area]])});}"
            + "d.push({title:open?'收起 ▴':'筛选 ▾',col_type:'scroll_button',url:link([['ut_open',open?'0':'1']])});"
            + "if(open){var dims=['排序','地区'];for(var j=0;j<dims.length;j++){var lbl=dims[j];"
            + "  if(lbl==='排序'){d.push({title:lbl,col_type:'scroll_button',url:link([['ut_dim','sort']])});var so=[['hot','热门'],['time','最新']];for(var k=0;k<so.length;k++)d.push({title:so[k][1],col_type:'scroll_button',url:link([['ut_sort',so[k][0]]])});}"
            + "  else {d.push({title:lbl,col_type:'scroll_button',url:link([['ut_dim','area']])});var ar=['大陆','日本'];for(var m=0;m<ar.length;m++)d.push({title:ar[m],col_type:'scroll_button',url:link([['ut_area',ar[m]]])});}"
            + "}}"
            + "for(var n=1;n<=4;n++){d.push({title:(c||'全部')+'-'+sort+'-'+area+'-p'+(MY_PAGE||1)+'-'+n,col_type:'movie_3',pic_url:'p.png',url:'hiker://page/detail?id='+n});}"
            + "setResult(d);";

        JsonArray pages = new JsonArray();
        JsonObject fen = new JsonObject();
        fen.addProperty("name", "分类");
        fen.addProperty("path", "fen");
        fen.addProperty("rule", "js:" + fenJs);
        pages.add(fen);

        JsonObject rule = new JsonObject();
        rule.addProperty("title", "合成子页分类测试");
        rule.addProperty("url", "hiker://empty##fypage");
        rule.addProperty("find_rule", "js:" + homeJs);
        rule.addProperty("pages", G.toJson(pages));

        Map<String, String> before = HikerSession.snapshotProcessVars();
        HikerRule r = new HikerRule();
        r.init(null, G.toJson(rule));
        String home = r.homeContent(true);
        eq(before, HikerSession.snapshotProcessVars(), "homeContent 探测后进程变量不泄漏");

        JsonObject ho = G.fromJson(home, JsonObject.class);
        JsonArray cls = ho.getAsJsonArray("class");
        eq(3, cls.size(), "顶栏展开为 3 个真实分类");
        Map<String, String> tids = new HashMap<String, String>();
        for (JsonElement e : cls) {
            JsonObject c = e.getAsJsonObject();
            String name = c.get("type_name").getAsString();
            ok(!"分类".equals(name), "顶栏不再出现伪分类「分类」");
            tids.put(name, c.get("type_id").getAsString());
        }
        ok(tids.containsKey("电影") && tids.containsKey("剧集") && tids.containsKey("动漫"), "包含电影/剧集/动漫");

        JsonArray filters = ho.getAsJsonObject("filters").getAsJsonArray(tids.get("电影"));
        boolean hasSort = false, hasArea = false;
        for (JsonElement fe : filters) {
            JsonObject f = fe.getAsJsonObject();
            if ("排序".equals(f.get("name").getAsString())) hasSort = true;
            if ("地区".equals(f.get("name").getAsString())) hasArea = true;
        }
        ok(hasSort && hasArea, "筛选下拉包含排序与地区");

        JsonObject p1 = G.fromJson(r.categoryContent(tids.get("剧集"), "1", true, new HashMap<String, String>()), JsonObject.class);
        JsonArray l1 = p1.getAsJsonArray("list");
        eq(4, l1.size(), "剧集分类第 1 页条数");
        ok(l1.get(0).getAsJsonObject().get("vod_name").getAsString().startsWith("剧集-hot--p1-"), "剧集分类走子页而非首页规则");

        JsonObject p2 = G.fromJson(r.categoryContent(tids.get("剧集"), "2", true, new HashMap<String, String>()), JsonObject.class);
        ok(p2.getAsJsonArray("list").get(0).getAsJsonObject().get("vod_name").getAsString().contains("-p2-"),
            "chip 时间戳重置戳已剥离，第 2 页不被重置回第 1 页");

        HashMap<String, String> ext = new HashMap<String, String>();
        ext.put("sort", "time");
        ext.put("area", "日本");
        JsonObject fl = G.fromJson(r.categoryContent(tids.get("动漫"), "1", true, ext), JsonObject.class);
        ok(fl.getAsJsonArray("list").get(0).getAsJsonObject().get("vod_name").getAsString().startsWith("动漫-time-日本-p1-"),
            "下拉筛选 sort/area 回放生效");
        eq(before, HikerSession.snapshotProcessVars(), "categoryContent 渲染后进程变量不泄漏");

        System.out.println("UiSubpageCategoryTest ALL PASS (" + passed + ")");
    }

    private static void ok(boolean cond, String msg) {
        if (!cond) throw new AssertionError("FAIL: " + msg);
        passed++;
    }

    private static void eq(Object expected, Object actual, String msg) {
        if (!expected.equals(actual)) {
            throw new AssertionError("FAIL: " + msg + " expected=" + expected + " actual=" + actual);
        }
        passed++;
    }
}
