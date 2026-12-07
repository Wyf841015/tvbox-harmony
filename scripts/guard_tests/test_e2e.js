// 端到端：模拟 GuardRuleSpider 完整流程（真实 HTTP + 规则驱动解析）
const https = require('https');
const http = require('http');
const fs = require('fs');
const M = require('/tmp/tvsrc/domtest/out/all.js');

const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';

// 从生成的 GuardRulesData.ets 里取出规则 JSON
function loadRules() {
  const src = fs.readFileSync('/vol3/1000/hermes/tvbox-harmony/entry/src/main/ets/api/GuardRulesData.ets', 'utf8');
  const m = /export const GUARD_RULES_JSON: string = ("(?:[^"\\]|\\.)*");/.exec(src);
  if (!m) throw new Error('规则常量未找到');
  const jsonStr = JSON.parse(m[1]);   // 第一层：TS 字符串字面量
  return JSON.parse(jsonStr);         // 第二层：规则 JSON
}

function fetchUrl(url, referer) {
  return new Promise((resolve, reject) => {
    const lib = url.startsWith('https') ? https : http;
    const req = lib.get(url, {
      headers: { 'User-Agent': UA, 'Referer': referer || url, 'Accept': 'text/html,application/json,*/*' },
      rejectUnauthorized: false,
      timeout: 25000
    }, (res) => {
      if (res.statusCode >= 300 && res.statusCode < 400 && res.headers.location) {
        const next = res.headers.location.startsWith('http') ? res.headers.location : new URL(res.headers.location, url).href;
        res.resume();
        return fetchUrl(next, referer).then(resolve).catch(reject);
      }
      const chunks = [];
      res.on('data', c => chunks.push(c));
      res.on('end', () => resolve({ status: res.statusCode, body: Buffer.concat(chunks).toString('utf8') }));
    });
    req.on('error', reject);
    req.on('timeout', () => { req.destroy(); reject(new Error('timeout')); });
  });
}

function fillUrl(tpl, site, id, pg, wd) {
  let s = tpl;
  s = s.split('{id}').join(id).split('{cateId}').join(id);
  s = s.split('{pg}').join(String(pg)).split('{catePg}').join(String(pg));
  s = s.split('{wd}').join(encodeURIComponent(wd));
  if (s.startsWith('http')) return s;
  if (s.startsWith('//')) return 'https:' + s;
  if (site.endsWith('/') && s.startsWith('/')) return site + s.substring(1);
  if (!site.endsWith('/') && !s.startsWith('/')) return site + '/' + s;
  return site + s;
}

// 模拟 GuardRuleSpider.parseList + withPrefix
function parseList(body, rule, item, idF, nameF, picF, remF, base) {
  const withPrefix = (f, prefix) => Object.assign({}, f, { prefix: (f.prefix && f.prefix.length) ? f.prefix : prefix });
  return M.parseCssList(body, item, withPrefix(idF, ''), withPrefix(nameF, ''), withPrefix(picF, base), withPrefix(remF, ''));
}

let pass = 0, fail = 0;
function check(name, cond, extra) {
  if (cond) { pass++; console.log('  ✅', name, extra ?? ''); }
  else { fail++; console.log('  ❌', name, extra ?? ''); }
}

(async () => {
  const rules = loadRules();
  console.log(`加载规则 ${rules.length} 条: ${rules.map(r => r.key).join(', ')}\n`);

  for (const r of rules) {
    console.log(`════════ ${r.key} (${r.site}) ════════`);
    const base = r.site;

    // ---- 首页 ----
    const homeUrl = fillUrl(r.home.url, base, '', 1, '');
    let body;
    try {
      const res = await fetchUrl(homeUrl, base + '/');
      body = res.body;
      check(`首页 HTTP ${res.status}`, res.status === 200, `${body.length} 字节`);
    } catch (e) {
      check('首页请求', false, e.message);
      console.log('');
      continue;
    }

    const cats = M.parseCssCategories(body, r.home.catItem, r.home.catId, r.home.catName);
    check('分类数 > 0', cats.length > 0, cats.slice(0, 6).map(c => c.name + '=' + c.id).join(', '));

    const vids = parseList(body, r, r.home.item, r.home.id, r.home.name, r.home.pic, r.home.remarks, base);
    check('首页视频条目 > 0', vids.length > 0, `${vids.length} 条`);
    if (vids.length > 0) {
      console.log('    首条:', JSON.stringify(vids[0]));
      check('id 非空', vids[0].id.length > 0, vids[0].id);
      check('name 非空', vids[0].name.length > 0, vids[0].name);
      const withPic = vids.filter(v => v.pic.startsWith('http'));
      check('封面有效比例 > 50%', withPic.length / vids.length > 0.5,
        `${withPic.length}/${vids.length}`);
    }

    const homeJson = JSON.parse(M.buildHomeJson(cats, vids));
    check('输出 TVBox home JSON',
      Array.isArray(homeJson.class) && Array.isArray(homeJson.list),
      `class=${homeJson.class.length} list=${homeJson.list.length}`);

    // ---- 分类第一页 ----
    if (cats.length > 0) {
      const cid = cats[0].id;
      const catUrl = fillUrl(r.category.url, base, cid, 1, '');
      try {
        const res2 = await fetchUrl(catUrl, base + '/');
        const v2 = parseList(res2.body, r, r.category.item, r.category.id, r.category.name, r.category.pic, r.category.remarks, base);
        check(`分类 id=${cid} 解析`, res2.status === 200, `HTTP ${res2.status}, ${v2.length} 条`);
      } catch (e) {
        check(`分类 id=${cid}`, false, e.message);
      }
    }

    // ---- 搜索 ----
    const searchUrl = fillUrl(r.search.url, base, '', 1, '庆余年');
    try {
      const res3 = await fetchUrl(searchUrl, base + '/');
      const v3 = parseList(res3.body, r, r.search.item, r.search.id, r.search.name, r.search.pic, r.search.remarks, base);
      check('搜索解析', res3.status === 200, `HTTP ${res3.status}, ${v3.length} 条`);
      if (v3.length > 0) console.log('    搜索首条:', JSON.stringify(v3[0]));
    } catch (e) {
      check('搜索', false, e.message);
    }

    // ---- 详情 ----
    if (vids.length > 0) {
      const did = vids[0].id;
      const dUrl = did.startsWith('http') ? did : fillUrl(r.detail.url, base, did, 1, '');
      try {
        const res4 = await fetchUrl(dUrl, base + '/');
        const root = M.parseHtml(res4.body);
        const nm = M.pickField(root, r.detail.name);
        const ds = M.pickField(root, r.detail.desc);
        check('详情解析', res4.status === 200, `HTTP ${res4.status}, 标题="${nm}", 简介 ${ds.length} 字`);
        const play = M.parsePlayList(res4.body, r.play);
        check('播放列表', play.length >= 2, play.length >= 2 ? `线路=${play[0].split('$$$').length} 剧集=${play[1].split('#').length}` : '未解析到');
      } catch (e) {
        check('详情', false, e.message);
      }
    }
    console.log('');
  }

  console.log(`========== 结果: ${pass} 通过 / ${fail} 失败 ==========`);
  process.exit(fail === 0 ? 0 : 1);
})();
