/**
 * P0-1 死站过滤修复测试：classifyError 必须能从纯文本 HTTP 错误识别死站。
 * 从源码抠出 classifyError 纯函数，不依赖 ArkUI。
 */
const fs = require('fs');
const path = require('path');
const assert = require('assert');

const src = fs.readFileSync(path.join(__dirname, '../../entry/src/main/ets/api/ParseDiagnostic.ets'), 'utf8');
const start = src.indexOf('export function classifyError');
const end = src.indexOf('export function recordFail', start);
assert(start >= 0 && end > start, 'classifyError 未找到');
const fnSrc = src.slice(start, end)
  .replace('export function', 'function')
  .replace(/: ParseFailKind/g, '')
  .replace(/: string/g, '').replace(/: number/g, '');
const classify = new Function(`${fnSrc}; return classifyError;`)();

let pass = 0;
function check(name, err, status, expected) {
  const actual = classify(err, status);
  assert.strictEqual(actual, expected, `${name}: 期望 ${expected} 实际 ${actual}`);
  console.log(`  ✓ ${name} → ${actual}`);
  pass++;
}

console.log('classifyError 死站识别测试:');
check('HTTP 404 文本(status=0)', 'HTTP 404: https://dead.com', 0, 'http');
check('HTTP 403 文本', 'HTTP 403: https://blocked.com', 0, 'http');
check('HTTP 500 文本', 'HTTP 500: https://err.com', 0, 'http');
check('DNS ENOTFOUND', 'getaddrinfo ENOTFOUND dead.com', 0, 'http');
check('连接拒绝', 'connect ECONNREFUSED 1.2.3.4:80', 0, 'http');
check('超时文本', 'ETIMEDOUT', 0, 'timeout');
check('格式错误', 'JSON parse error', 0, 'format');
check('脚本错误', 'TypeError: not defined', 0, 'script');
check('空数据', 'empty', 0, 'empty');
check('未知错误', 'some weird error', 0, 'unknown');
check('真实 HTTP 码', 'whatever', 404, 'http');
console.log(`\n通过 ${pass}/${pass}`);
