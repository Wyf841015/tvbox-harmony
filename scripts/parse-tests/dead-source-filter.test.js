/**
 * 死站过滤决策测试。
 * 覆盖：有可用源 / 无可用源 / 全部超时三种场景。
 * 直接测 ParseDiagnostic 里的纯函数（Node 内可用源码抠取 eval）。
 */
const fs = require('fs');
const path = require('path');
const assert = require('assert');

const { loadEts } = require('./loader');
const diag = loadEts(path.join(__dirname, '../../entry/src/main/ets/api/ParseDiagnostic.ets'));
const decideHiddenKeys = diag.decideHiddenKeys;
assert.strictEqual(typeof decideHiddenKeys, 'function', 'decideHiddenKeys 未导出');

let pass = 0;
function check(name, actual, expected) {
  assert.deepStrictEqual(actual, expected, name);
  console.log(`  ✓ ${name}`);
  pass++;
}

console.log('decideHiddenKeys 测试:');
// 1. 有可用源 → 隐藏所有失败源（包括超时）
check('有可用源时隐藏全部失败源',
  decideHiddenKeys(['a'], ['b', 'c', 'd'], ['b']),
  ['b', 'c', 'd']);

// 2. 无可用源 → 只隐藏明确死站
check('无可用源时只隐藏明确死站',
  decideHiddenKeys([], ['b', 'c', 'd'], ['b', 'c']),
  ['b', 'c']);

// 3. 全部超时（网络故障）→ 一个都不隐藏，首页不空
check('全部超时时不隐藏任何源',
  decideHiddenKeys([], ['a', 'b', 'c'], []),
  []);

// 4. 部分明确死站 + 部分超时 → 只隐藏死站
check('混合场景只隐藏死站',
  decideHiddenKeys([], ['dead1', 'dead2', 'timeout1', 'timeout2'], ['dead1', 'dead2']),
  ['dead1', 'dead2']);

// 5. 不修改原数组
const bad = ['b', 'c'];
const dead = ['b'];
decideHiddenKeys([], bad, dead);
check('不修改输入数组', bad, ['b', 'c']);

// 6. 空输入
check('空输入返回空', decideHiddenKeys([], [], []), []);

console.log(`\n通过 ${pass}/6`);
