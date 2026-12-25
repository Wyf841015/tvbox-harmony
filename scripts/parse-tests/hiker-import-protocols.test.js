/**
 * 海阔 17 类导入协议 / 规则合集解析离线测试。
 * 只覆盖纯函数（协议识别、批量条目提取、合集 JSON 解析），不发网络、不写盘。
 */
const assert = require('assert');
const path = require('path');
const { loadEts } = require('./loader');

const store = loadEts(path.join(__dirname, '../../entry/src/main/ets/utils/HikerRuleStore.ets'));
let pass = 0;

function ok(name, cond, detail) {
  assert(cond, name + (detail ? ': ' + detail : ''));
  console.log('  ✓ ' + name);
  pass++;
}

console.log('海阔导入协议识别 17 类:');
const protocolCases = [
  ['home_rule_url', '海阔视界，首页频道合集￥home_rule_url￥http://hiker.nokia.press/hikerule/rulelist.json?id=6526', 'http://hiker.nokia.press/hikerule/rulelist.json?id=6526'],
  ['home_rule', '海阔视界，小程序规则￥home_rule￥{"title":"VIP","find_rule":"js:1"}', '{"title":"VIP","find_rule":"js:1"}'],
  ['search_engine_url', '海阔视界，搜索引擎合集￥search_engine_url￥https://bbs.fy-sys.cn/rule', 'https://bbs.fy-sys.cn/rule'],
  ['search_engine_v2', '海阔视界，搜索引擎￥search_engine_v2￥{"title":"VIP"}', '{"title":"VIP"}'],
  ['js_url', '海阔视界，网页插件￥js_url￥global_movie@https://bbs.fy-sys.cn/rule', 'global_movie@https://bbs.fy-sys.cn/rule'],
  ['ad_url_rule', '海阔视界，广告网址拦截￥ad_url_rule￥https://bbs.baidu.cn/rule&&xn--', 'https://bbs.baidu.cn/rule&&xn--'],
  ['bookmark', '海阔视界，书签规则￥bookmark￥{"title":"VIP"}', '{"title":"VIP"}'],
  ['bookmark_url', '海阔视界，书签规则￥bookmark_url￥hiker://files/share/share-bookmarks.json', 'hiker://files/share/share-bookmarks.json'],
  ['file_url', '海阔视界，本地文件￥file_url￥hiker://files/a.txt@https://bbs.fy-sys.cn/rule', 'hiker://files/a.txt@https://bbs.fy-sys.cn/rule'],
  ['fast_play_urls', '海阔视界，快速播放白名单￥fast_play_urls￥https://bbs.fy-sys.cn/rule', 'https://bbs.fy-sys.cn/rule'],
  ['xt_dialog_rules', '海阔视界，嗅探弹窗黑名单￥xt_dialog_rules￥bbs.fy-sys.com', 'bbs.fy-sys.com'],
  ['ad_subscribe_url', '海阔视界，广告拦截订阅￥ad_subscribe_url￥{"urlV2":"https://a.cn/ad.txt","domBlockRuleUrl":"https://a.cn/ad2.txt"}', '{"urlV2":"https://a.cn/ad.txt","domBlockRuleUrl":"https://a.cn/ad2.txt"}'],
  ['home_sub', '海阔视界，合集规则订阅￥home_sub￥https://gitee.com/sub.json', 'https://gitee.com/sub.json'],
  ['publish_account', '海阔视界，云仓库账号密码设置￥publish_account￥xiaomianao@12345678', 'xiaomianao@12345678'],
  ['require_url', '海阔视界，依赖更新￥require_url￥https://xxx.cn/test.js', 'https://xxx.cn/test.js'],
  ['web-proxy', '海阔视界，浏览器代理规则￥web-proxy￥{"name":"test","match":"test"}', '{"name":"test","match":"test"}'],
];
for (const [kind, text, expectPayload] of protocolCases) {
  const got = store.detectHikerImportProtocol(text);
  ok(kind + ' 识别并截取载荷', got.kind === kind && got.payload === expectPayload, JSON.stringify(got));
}

const prefixLong = store.detectHikerImportProtocol('海阔视界，首页频道合集￥home_rule_url￥http://a.cn/rule.json');
ok('home_rule_url 不被 home_rule 抢先匹配', prefixLong.kind === 'home_rule_url', prefixLong.kind);
const v2 = store.detectHikerImportProtocol('海阔视界￥home_rule_v2￥base64://@Demo@eyJ0aXRsZSI6IkRlbW8ifQ==');
ok('home_rule_v2 识别', v2.kind === 'home_rule_v2' && v2.payload.startsWith('base64://@'), v2.payload);
const dollar = store.detectHikerImportProtocol('海阔视界$home_rule_url$http://hiker.nokia.press/hikerule/rulelist.json?id=6526');
ok('半角 $ 分隔符兼容', dollar.kind === 'home_rule_url' && dollar.payload === 'http://hiker.nokia.press/hikerule/rulelist.json?id=6526', JSON.stringify(dollar));
const extra = store.detectHikerImportProtocol('海阔视界￥ad_block_url￥http://a.cn/ad.txt');
ok('官方源码扩展协议 ad_block_url 识别', extra.kind === 'ad_block_url', extra.kind);

console.log('@import=js: 剪贴板云口令:');
const impFetch = store.detectHikerImportProtocol('https://xxx.cn/test.json@import=js:fetch(input)');
ok('fetch(input) 提取 input/script', impFetch.kind === '@import=js:' && impFetch.input === 'https://xxx.cn/test.json' && impFetch.script === 'fetch(input)', JSON.stringify(impFetch));
const impWrite = store.detectHikerImportProtocol('https://xxx.cn/test.js@import=js:writeFile(\'hiker://files/cache/test.js\', fetch(input))');
ok('writeFile 提取 input/script', impWrite.input === 'https://xxx.cn/test.js'
  && impWrite.script === 'writeFile(\'hiker://files/cache/test.js\', fetch(input))', JSON.stringify(impWrite));
const impMulti = store.detectHikerImportProtocol('云口令示例：第一个测试\nhttps://xxx.cn/test.json@import=js:fetch(input)');
ok('多行时取标记前一行作为 input', impMulti.input === 'https://xxx.cn/test.json', JSON.stringify(impMulti));

console.log('批量条目提取:');
const mixed = [
  '云6oooole/abcdef/psbc8xpsd8hotyck',
  '小程序：测试',
  '海阔视界，首页频道合集￥home_rule_url￥http://hiker.nokia.press/hikerule/rulelist.json?id=6526',
  '海阔视界，合集规则订阅￥home_sub￥https://gitee.com/sub.json',
  '海阔视界，首页频道合集￥home_rule_url￥http://hiker.nokia.press/hikerule/rulelist.json?id=6526',
].join('\n');
const entries = store.extractHikerImportEntries(mixed);
ok('顺序与去重', entries.length === 3 && entries[0].kind === 'cloud6'
  && entries[1].kind === 'home_rule_url' && entries[2].kind === 'home_sub', JSON.stringify(entries));
ok('云口令字段', entries[0].cloudId === 'psbc8xpsd8hotyck' && entries[0].cloudVersion === '6');
ok('旧 extractHikerCloudCodes 保持兼容', store.extractHikerCloudCodes(mixed).length === 1);

console.log('规则 JSON / 合集包装解析:');
const ruleA = { title: 'A', find_rule: 'js:1', searchFind: 'js:2' };
const ruleB = { title: 'B', pages: [{ path: 'home', rule: 'js:3' }] };
let parsed = store.parseHikerPayloadText(JSON.stringify(ruleA));
ok('单规则', parsed.rules.length === 1 && parsed.rules[0].title === 'A');
parsed = store.parseHikerPayloadText(JSON.stringify([ruleA, ruleB]));
ok('数组合集', parsed.rules.length === 2 && parsed.rules[1].title === 'B');
parsed = store.parseHikerPayloadText(JSON.stringify({ home_rule_url: [ruleA, ruleB] }));
ok('{home_rule_url:[...]} 包装', parsed.rules.length === 2);
parsed = store.parseHikerPayloadText(JSON.stringify({ rules: [ruleA] }));
ok('{rules:[...]} 包装', parsed.rules.length === 1);
parsed = store.parseHikerPayloadText(JSON.stringify({ code: 200, data: { list: [ruleA, ruleB] }, msg: 'ok' }));
ok('{code,data:{list}} 嵌套包装', parsed.rules.length === 2 && parsed.rules[0].title === 'A');
parsed = store.parseHikerPayloadText(JSON.stringify({ ruleList: [ruleA, { title: 'C', url: 'https://e.cn/c.json' }] }));
ok('{ruleList} 混合规则与索引', parsed.rules.length === 1 && parsed.refs.length === 1 && parsed.refs[0].title === 'C');
parsed = store.parseHikerPayloadText(JSON.stringify([{ title: 'D', link: 'http://e.cn/d' }]));
ok('纯索引数组', parsed.rules.length === 0 && parsed.refs.length === 1 && parsed.refs[0].url === 'http://e.cn/d');
parsed = store.parseHikerPayloadText(JSON.stringify({ ruleList: [{ title: 'E', rule: JSON.stringify({ find_rule: 'js:1' }) }] }));
ok('rule 字段内嵌 JSON 字符串并继承条目标题', parsed.rules.length === 1 && parsed.rules[0].title === 'E', JSON.stringify(parsed.rules));
parsed = store.parseHikerPayloadText('海阔视界，小程序规则￥home_rule￥{"title":"W","find_rule":"js:9"}');
ok('下载内容为完整分享口令文本', parsed.rules.length === 1 && parsed.rules[0].title === 'W');
parsed = store.parseHikerPayloadText(JSON.stringify({ title: '无规则字段', foo: 'bar' }));
ok('普通 JSON 不会被误当规则', parsed.rules.length === 0 && parsed.refs.length === 0);

console.log('配置地址自动识别线路类型:');
const lineStore = loadEts(path.join(__dirname, '../../entry/src/main/ets/utils/ConfigLineStore.ets'));
const hikerTexts = [
  '￥home_rule_url￥http://hiker.nokia.press/hikerule/rulelist.json?id=6526',
  '￥search_engine_url￥https://a.cn/rule',
  '海阔视界，网页插件￥js_url￥global_movie@https://bbs.fy-sys.cn/rule',
  'https://xxx.cn/test.json@import=js:fetch(input)',
  '海阔视界$home_sub$https://gitee.com/sub.json',
];
for (const t of hikerTexts) {
  ok('识别为海阔: ' + t.substring(0, 24), lineStore.detectConfigLineKind(t) === 'hiker', lineStore.detectConfigLineKind(t));
}
ok('普通 TVBox 地址仍为 tvbox', lineStore.detectConfigLineKind('http://example.com/tvbox.json') === 'tvbox');
ok('@import=js: 规范化保留整段', lineStore.normalizeConfigAddress('x\nhttps://xxx.cn/test.json@import=js:fetch(input)')
  === 'x\nhttps://xxx.cn/test.json@import=js:fetch(input)');

console.log('海阔规则类别判定（type=other 且带影视布局按视频处理）:');
ok('type=other + col_type movie_3 视为视频', store.hikerRuleTypeOf({ type: 'other', col_type: 'movie_3' }) === 'video');
ok('type=other + sdetail_col_type movie_1 视为视频', store.hikerRuleTypeOf({ type: 'other', sdetail_col_type: 'movie_1' }) === 'video');
ok('type=other + pages[].col_type movie_1 视为视频', store.hikerRuleTypeOf({ type: 'other', pages: [{ col_type: 'movie_1' }] }) === 'video');
ok('type=other + 纯文本布局仍为非视频', store.hikerRuleTypeOf({ type: 'other', col_type: 'text_1' }) === 'other');
ok('type=other 无布局字段仍为非视频', store.hikerRuleTypeOf({ type: 'other' }) === 'other');
ok('显式 read 不因布局被改写', store.hikerRuleTypeOf({ type: 'read', col_type: 'movie_3' }) === 'read');
ok('type=other + movie_3 支持写入线路', store.isHikerRuleSupported({ type: 'other', col_type: 'movie_3' }) === true);
ok('type=other 无影视布局不支持写入线路', store.isHikerRuleSupported({ type: 'other', col_type: 'text_1' }) === false);

console.log(`\n通过 ${pass}/${pass}`);
