const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '../..');
const src = fs.readFileSync(path.join(ROOT, 'entry/src/main/ets/api/DrpyEngine.ets'), 'utf8');

// 提取 buildShim 的模板字符串（编译期不检查其中的 JS 语法）
const m = src.match(/function buildShim\(\): string \{\s*return `([\s\S]*?)`;\s*\}/);
if (!m) { throw new Error('未找到 buildShim 模板'); }
const shim = m[1].replace(/\$\{JP_SOURCE\}/g, '/* jp source */');

test('shim 是可解析的 JS（模板字符串编译期不检查）', () => {
  assert.doesNotThrow(() => new Function(shim));
});

test('shim 提供 drpy 站点依赖的全部全局', () => {
  // 对齐 JsEngine 里确实提供过的全局（crypto 从未提供，不算缺口）
  for (const name of ['cheerio', 'CryptoJS', '模板', 'gbkTool',
                      'local', 'req', 'fetch', 'pdfh', 'pdfa', 'pd', 'JSON5', 'JSEncrypt']) {
    assert.ok(shim.includes('var ' + name + ' ') || shim.includes('var ' + name + '='),
      '缺少全局: ' + name);
  }
});

test('shim 的哈希与 GBK 桥已接入', () => {
  assert.ok(shim.includes("'sha1'"), 'SHA1 桥未接入');
  assert.ok(shim.includes("'sha256'"), 'SHA256 桥未接入');
  assert.ok(shim.includes("'gbkDecode'"), 'GBK 桥未接入');
  assert.ok(shim.includes("'aesX'"), 'AES 桥未接入');
});

test('cheerio 提供 load/min/jp/jinja2', () => {
  for (const fn of ['load:', 'min:', 'jp:', 'jinja2:']) {
    assert.ok(shim.includes(fn), 'cheerio 缺少 ' + fn);
  }
});

test('模板提供 HOST/UA/pdfh/pdfa/pd/req/urljoin/getRules', () => {
  for (const key of ['HOST:', 'MOBILE_UA:', 'PC_UA:', 'pdfh:', 'pdfa:', 'pd:', 'req:', 'urljoin:', 'getRules:']) {
    assert.ok(shim.includes(key), '模板缺少 ' + key);
  }
});
