/**
 * D3：直接执行 HikerRuleStore.ets 中的 inspectZipSafety，
 * 验证 zip 炸弹、条目数、路径穿越（.. / 绝对路径 / 反斜杠 / 盘符）与异常压缩方式被阻断。
 */
const fs = require('fs');
const path = require('path');
const assert = require('assert');

const src = fs.readFileSync(path.join(__dirname, '../../entry/src/main/ets/utils/HikerRuleStore.ets'), 'utf8');
const start = src.indexOf('function inspectZipSafety(');
const end = src.indexOf('\n/** 清理导入临时目录', start);
assert(start >= 0 && end > start, 'inspectZipSafety 未找到');

const fnSrc = src.slice(start, end)
  .replace(/: (ArrayBuffer|DataView|Uint8Array|fs\.Stat|fs\.File|string|number)/g, '');
const inspectZipSafety = new Function(
  'fs', 'util', 'MAX_ZIP_BYTES', 'MAX_ZIP_ENTRIES', 'MAX_ZIP_UNCOMPRESSED',
  `${fnSrc}; return inspectZipSafety;`
)({
  OpenMode: { READ_ONLY: 0 },
  statSync: () => ({ size: buf.length }),
  openSync: () => ({ fd: 1 }),
  readSync: (_fd, target, _opt) => {
    Buffer.from(buf).copy(Buffer.from(target));
    return buf.length;
  },
  closeSync: () => {},
}, { TextDecoder: function () { return { decodeToString: (u8) => Buffer.from(u8).toString('utf8') }; } },
  16 * 1024 * 1024, 256, 64 * 1024 * 1024);

let buf = Buffer.alloc(0);
function buildZip(entries, opts = {}) {
  const cds = entries.map((e) => {
    const name = Buffer.from(e.name || 'rule.json', 'utf8');
    const cd = Buffer.alloc(46 + name.length);
    cd.writeUInt32LE(0x02014b50, 0);
    cd.writeUInt16LE(e.method === undefined ? 8 : e.method, 10);
    cd.writeUInt32LE(e.compSize === undefined ? 50 : e.compSize, 20);
    cd.writeUInt32LE(e.uncSize === undefined ? 100 : e.uncSize, 24);
    cd.writeUInt16LE(name.length, 28);
    name.copy(cd, 46);
    return cd;
  });
  const cdBuf = Buffer.concat(cds);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(opts.count === undefined ? entries.length : opts.count, 10);
  eocd.writeUInt32LE(cdBuf.length, 12);
  eocd.writeUInt32LE(opts.cdOffset === undefined ? 0 : opts.cdOffset, 16);
  buf = Buffer.concat([cdBuf, eocd]);
}

let pass = 0;
function check(name, actual, expectPart) {
  assert(typeof actual === 'string', name + ': 应返回错误字符串，实际=' + actual);
  assert(actual.includes(expectPart), name + ': 期望包含 "' + expectPart + '"，实际="' + actual + '"');
  console.log(`  ✓ ${name} -> ${actual}`);
  pass++;
}

console.log('inspectZipSafety (D3 zip 导入安全) 测试:');
buildZip([{ name: 'rule.json' }]);
assert.strictEqual(inspectZipSafety('dummy'), '', '安全 zip 应放行');
console.log('  ✓ 安全 zip 放行');
pass++;

buildZip([{ name: '../evil.json' }]);
check('路径穿越 ..', inspectZipSafety('dummy'), '非法路径');

buildZip([{ name: '/etc/passwd' }]);
check('绝对路径', inspectZipSafety('dummy'), '非法路径');

buildZip([{ name: 'a\\..\\b.json' }]);
check('反斜杠穿越', inspectZipSafety('dummy'), '非法路径');

buildZip([{ name: 'C:/evil.json' }]);
check('盘符路径', inspectZipSafety('dummy'), '非法路径');

buildZip([{ name: 'big.bin', uncSize: 100 * 1024 * 1024 }]);
check('zip 炸弹（解压 100MB）', inspectZipSafety('dummy'), '64MB 上限');

const many = [];
for (let i = 0; i < 257; i++) many.push({ name: 'f' + i + '.json' });
buildZip(many);
check('条目数超限（257）', inspectZipSafety('dummy'), '条目数超过');

buildZip([{ name: 'rule.json', method: 9 }]);
check('异常压缩方式（deflate64）', inspectZipSafety('dummy'), '不支持的压缩方式');

buf = Buffer.from([0x50, 0x4b, 0x05, 0x06, 0x00]);
check('缺少完整 EOCD', inspectZipSafety('dummy'), '缺少中央目录');

buildZip([{ name: 'rule.json' }], { cdOffset: 99999 });
check('中央目录越界', inspectZipSafety('dummy'), '中央目录越界');

console.log(`\n通过 ${pass}/${pass}`);
