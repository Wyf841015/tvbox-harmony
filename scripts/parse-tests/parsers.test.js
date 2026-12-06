const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('path');
const { loadEts } = require('./loader');

const ROOT = path.resolve(__dirname, '../..');
const J = loadEts(path.join(ROOT, 'entry/src/main/ets/api/JsonParser.ets'));
const X = loadEts(path.join(ROOT, 'entry/src/main/ets/api/XmlParser.ets'));

const HOME_JSON = JSON.stringify({
  class: [
    { type_id: 1, type_name: '电影', type_flag: 'vod' },
    { type_id: 2, type_name: '剧集' },
    { type_id: 3, type_name: '子类', type_pid: 1 }
  ],
  filters: { '1': [{ key: 'year', name: '年份', value: ['2025', '2024'], init: '' }] },
  list: [
    { vod_id: 101, vod_name: '测试影片', vod_pic: 'https://x/p.jpg', vod_year: 2025, vod_area: '大陆', type_id: 1 }
  ]
});

test('JSON 首页：分类去重父级、过滤映射、视频字段', () => {
  const r = J.parseJsonHome(HOME_JSON);
  assert.equal(r.sort.sortList.length, 2, 'type_pid 子类应被过滤');
  assert.equal(r.sort.sortList[0].name, '电影');
  assert.equal(r.list.videoList.length, 1);
  assert.equal(r.list.videoList[0].name, '测试影片');
  assert.equal(r.list.videoList[0].year, 2025);
});

test('JSON 非法输入不抛异常，返回空结构', () => {
  const r1 = J.parseJsonHome('not json');
  assert.equal(r1.sort.sortList.length, 0);
  assert.equal(r1.list.videoList.length, 0);
  const r2 = J.parseJsonHome('{"class":[],"list":[]}');
  assert.equal(r2.sort.sortList.length, 0);
});

test('XML 首页：ty 分类解析', () => {
  const xml = '<rss><ty id="1">电影</ty><ty id="2">剧集</ty></rss>';
  const r = X.parseXmlHome(xml);
  assert.equal(r.sort.sortList.length, 2);
  assert.equal(r.sort.sortList[0].name, '电影');
});

test('XML 解析器兼容 JSON 输入', () => {
  const r = X.parseXmlHome(HOME_JSON);
  assert.equal(r.sort.sortList.length, 2);
  assert.equal(r.list.videoList.length, 1);
});

test('解析器的空响应不抛异常', () => {
  assert.doesNotThrow(() => J.parseJsonHome('{}'));
  assert.doesNotThrow(() => X.parseXmlHome('<rss></rss>'));
});
