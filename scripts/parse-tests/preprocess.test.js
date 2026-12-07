const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('path');
const { loadEts } = require('./loader');

const ROOT = path.resolve(__dirname, '../..');
const D = loadEts(path.join(ROOT, 'entry/src/main/ets/api/DrpyEngine.ets'));

test('预处理剥离四类 import，保留业务代码', () => {
  const src = [
    'import "./lib/utils.js";',
    'import cheerio from "cheerio";',
    'import { jp, pd } from "./lib/dom.js";',
    'import 模板 from "./lib/tpl.js";',
    'var rule = { 一级: { url: "x" } };'
  ].join('\n');
  const out = D.preprocessEngine(src);
  assert.ok(!out.includes('import '), '所有 import 应被剥离');
  assert.ok(out.includes('var rule'), '业务代码应保留');
  assert.ok(!out.includes('cheerio'), '不能残留导入的标识符');
});

test('export default 转成 var drpy', () => {
  const src = 'var rule = {}; export default { 一级: rule, name: "test" };';
  const out = D.preprocessEngine(src);
  assert.ok(out.includes('var drpy = {'), out);
  assert.ok(!out.includes('export default'));
});

test('defaultParser 移到 var drpy 之前（避免 TDZ）', () => {
  const src = [
    'const defaultParser={pdfh:pdfh,pdfa:pdfa,pd:pd};',
    'var rule = {};',
    'export default { name: "x" };'
  ].join('\n');
  const out = D.preprocessEngine(src);
  const dp = out.indexOf('const defaultParser');
  const drpy = out.indexOf('var drpy = {');
  assert.ok(dp >= 0 && drpy >= 0, '两段都应存在');
  assert.ok(dp < drpy, 'defaultParser 必须在 drpy 之前');
});

test('站点脚本 var 声明冲突修正', () => {
  const src = 'var d = []; rule.一级.js = "var d = []; return d;";';
  const out = D.preprocessEngine(src);
  assert.ok(typeof out === 'string' && out.length > 0);
});
