// 端到端验证：用 ArkTS 同款逻辑（tsc 转译产物）解析真实站点 HTML
const fs = require('fs');
const M = require('./out/all.js');

const html = fs.readFileSync('/tmp/tvsrc/hjzc_home.html', 'utf8');

function f(sel, attr, pattern, group) {
  return { sel: sel ?? '', attr: attr ?? '', pattern: pattern ?? '', group: group ?? 1, replace: '', prefix: '' };
}

let pass = 0, fail = 0;
function check(name, cond, extra) {
  if (cond) { pass++; console.log('  ✅', name, extra ?? ''); }
  else { fail++; console.log('  ❌', name, extra ?? ''); }
}

// ---- 1. DOM 解析 ----
const t0 = Date.now();
const root = M.parseHtml(html);
const ms = Date.now() - t0;
console.log(`\n[1] parseHtml: ${html.length} 字节 → ${ms}ms`);
check('解析耗时 < 2000ms', ms < 2000, `${ms}ms`);

// ---- 2. 列表条目 ----
console.log('\n[2] 列表选择器 .module-poster-item');
const items = M.querySelectorAll(root, '.module-poster-item');
check('命中条目 10+ 条', items.length >= 10, `命中 ${items.length} 条`);

// ---- 3. 字段抽取 ----
console.log('\n[3] 字段抽取（按反编译出来的选择器）');
const idF = f('', 'href');
const nameF = f('.module-poster-item-title', '');
const picF = f('.module-item-pic img', 'data-original|data-src|src');
const remF = f('.module-item-note', '');

const vids = M.parseCssList(html, '.module-poster-item', idF, nameF, picF, remF);
check('抽到视频条目 10+', vids.length >= 10, `${vids.length} 条`);
if (vids.length > 0) {
  const v = vids[0];
  console.log('    首条:', JSON.stringify(v));
  check('id 含 /vod/detail/', v.id.includes('/vod/detail/'), v.id);
  check('name 非空', v.name.length > 0, v.name);
  check('pic 是 http', v.pic.startsWith('http'), v.pic);
  check('remarks 非空', v.remarks.length > 0, v.remarks);
  const bad = vids.filter(x => x.pic.length > 0 && !x.pic.startsWith('http'));
  const empty = vids.filter(x => x.pic.length === 0);
  check('pic 要么合法 http 要么留空(无占位图)', bad.length === 0,
        bad.length ? `异常 ${bad.length} 条` : `留空 ${empty.length} 条(该条无真封面)`);
}

// ---- 4. id 正则提取 ----
console.log('\n[4] 正则提取 id');
const idPat = f('', 'href', '/id/(\\d+)', 1);
const vids2 = M.parseCssList(html, '.module-poster-item', idPat, nameF, picF, remF);
check('id 纯数字', vids2.length > 0 && /^\d+$/.test(vids2[0].id), vids2[0] && vids2[0].id);

// ---- 5. 分类 ----
console.log('\n[5] 分类抽取');
const catId = f('', 'href', '/id/(\\d+)', 1);
const catName = f('', 'title');
const cats = M.parseCssCategories(html, '.navbar-item a[href*=/index.php/vod/type/id/]', catId, catName);
check('分类数 > 3', cats.length > 3, `${cats.length} 个: ${cats.map(c => c.name + '=' + c.id).join(', ')}`);

// ---- 6. 输出 JSON 结构 ----
console.log('\n[6] 输出 TVBox 标准 JSON');
const homeJson = M.buildHomeJson(cats, vids);
const parsed = JSON.parse(homeJson);
check('有 class 数组', Array.isArray(parsed.class) && parsed.class.length > 0);
check('有 list 数组', Array.isArray(parsed.list) && parsed.list.length > 0);
check('每项有 vod_id/vod_name/vod_pic', parsed.list[0].vod_id && parsed.list[0].vod_name);

// ---- 7. URL 模板 ----
console.log('\n[7] URL 模板填充');
check('{id}/{pg}', M.fillUrl('/index.php/vod/show/id/{id}/page/{pg}.html', 'https://a.com', '1', 3, '') === 'https://a.com/index.php/vod/show/id/1/page/3.html');
check('{wd} 编码', M.fillUrl('/s?wd={wd}', 'https://a.com', '', 1, '庆余年').includes('%E5%BA%86'));
check('相对补全', M.fillUrl('/x', 'https://a.com/', '', 1, '') === 'https://a.com/x');

// ---- 8. CSS 选择器引擎边界 ----
console.log('\n[8] CSS 选择器引擎');
check('tag 选择器', M.querySelectorAll(root, 'img').length >= 10, `${M.querySelectorAll(root, 'img').length} 个 img`);
check('class 选择器', M.querySelectorAll(root, '.module-item-note').length > 10, `${M.querySelectorAll(root, '.module-item-note').length} 个`);
check('属性含匹配', M.querySelectorAll(root, 'a[href*=/vod/detail/]').length >= 10, `${M.querySelectorAll(root, 'a[href*=/vod/detail/]').length} 个`);
check('后代组合', M.querySelectorAll(root, '.module-item-pic img').length >= 10, `${M.querySelectorAll(root, '.module-item-pic img').length} 个`);
check('逗号分组', M.querySelectorAll(root, '.module-item-note, .module-poster-item-title').length > 20, `${M.querySelectorAll(root, '.module-item-note, .module-poster-item-title').length} 个`);
check('子代 >', M.querySelectorAll(root, '.module-item-cover > .module-item-note').length > 10);
check('不存在选择器返回空', M.querySelectorAll(root, '.no-such-class-xyz').length === 0);

// ---- 9. JSON 模式 ----
console.log('\n[9] JSON 模式');
const apiJson = JSON.stringify({ code: 1, list: [
  { vod_id: '11', vod_name: '甲', vod_pic: 'http://p/1.jpg', vod_remarks: 'HD' },
  { vod_id: '22', vod_name: '乙', vod_pic: 'http://p/2.jpg', vod_remarks: 'TS' }
]});
const jv = M.parseJsonList(apiJson, 'list', f('vod_id'), f('vod_name'), f('vod_pic'), f('vod_remarks'));
check('JSON 数组抽取', jv.length === 2 && jv[0].name === '甲', JSON.stringify(jv[0]));

const nested = JSON.stringify({ data: { items: [{ id: 7, title: '丙' }] } });
const jv2 = M.parseJsonList(nested, 'data.items', f('id'), f('title'), f(), f());
check('嵌套路径 data.items', jv2.length === 1 && jv2[0].id === '7' && jv2[0].name === '丙');

console.log(`\n========== 结果: ${pass} 通过 / ${fail} 失败 ==========`);
process.exit(fail === 0 ? 0 : 1);
