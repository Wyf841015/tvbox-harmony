/**
 * 安装依赖后，把 @fellow99/node-runtime 自带的未裁剪 libnode.so 替换为方案 A 裁剪版。
 *
 * 原包 libnode.so：126,809,264 B，导出 114,601 个符号（绝大多数是 V8/Node 内部 C++ 符号）。
 * 裁剪版 libnode.so：85,453,440 B（-32.6%），只保留 161 个导出符号：
 *   node::Start（NAPI 宿主 dlsym 入口）、uv_default_loop / uv_async_init / uv_async_send /
 *   uv_stop（stopNode 用）、其余 156 个 napi_*。ABI 与 HAP 现有 libc++_shared.so 一致（std::__n1）。
 *
 * 由根 oh-package.json5 的 hooks.postInstall 在 patch-node-device-types.js 之后调用，可重复执行：
 *   - 已是裁剪版（SHA256 匹配）直接跳过；
 *   - 否则从 fork Release 下载 libnode-arm64.so 并校验 SHA256 后替换；
 *   - 下载失败默认告警并保留原包（构建仍可完成，只是 HAP 大 ~41MB）；
 *     传 --required 或设 NODE_RUNTIME_REQUIRED=1 可让失败以非零退出码终止。
 * 可用 NODE_RUNTIME_LIB=<本地 libnode-arm64.so 路径> 离线替换。
 * 不触碰同目录的 libc++_shared.so（必须与 HAP 内其余原生库 ABI 保持一致）。
 */
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const https = require('https');

const EXPECTED_SHA256 = 'f42d05a3716605447dd7e26a8e00642551a2bac39e42850af3c39dcdf1d3f4ee';
const EXPECTED_SIZE = 85453440;
const DOWNLOAD_URL =
  'https://github.com/Wyf841015/ohos-node-runtime/releases/download/v24.2.0-ohos-arm64/libnode-arm64.so';
const DOWNLOAD_URL_PROXY = 'https://gh-proxy.com/' + DOWNLOAD_URL;
const REL_TARGET = path.join('libs', 'arm64-v8a', 'libnode.so');
const MAX_ATTEMPTS = 3;

const args = new Set(process.argv.slice(2));
const CHECK_ONLY = args.has('--check');
const REQUIRED = args.has('--required') || process.env.NODE_RUNTIME_REQUIRED === '1';

function log(msg) {
  console.log('[fetch-node-runtime] ' + msg);
}

function sha256File(file) {
  const h = crypto.createHash('sha256');
  const fd = fs.openSync(file, 'r');
  try {
    const buf = Buffer.allocUnsafe(1024 * 1024);
    let n;
    while ((n = fs.readSync(fd, buf, 0, buf.length, null)) > 0) {
      h.update(buf.subarray(0, n));
    }
  } finally {
    fs.closeSync(fd);
  }
  return h.digest('hex');
}

function resolveTarget(root) {
  const base = path.join(root, 'oh_modules', '@fellow99', 'node-runtime');
  if (!fs.existsSync(base)) {
    return null;
  }
  let real = base;
  try {
    real = fs.realpathSync(base);
  } catch (_) {
    // 某些环境不允许解析符号链接时直接按原路径查找
  }
  const target = path.join(real, REL_TARGET);
  return fs.existsSync(target) ? target : null;
}

function download(url, dest, redirectsLeft) {
  return new Promise((resolve, reject) => {
    const req = https.get(
      url,
      { headers: { 'User-Agent': 'tvbox-harmony-fetch-node-runtime' } },
      (res) => {
        const status = res.statusCode || 0;
        if (status >= 300 && status < 400 && res.headers.location) {
          res.resume();
          if (redirectsLeft <= 0) {
            reject(new Error('too many redirects'));
            return;
          }
          const next = new URL(res.headers.location, url).toString();
          resolve(download(next, dest, redirectsLeft - 1));
          return;
        }
        if (status !== 200) {
          res.resume();
          reject(new Error('HTTP ' + status + ' for ' + url));
          return;
        }
        const out = fs.createWriteStream(dest);
        res.pipe(out);
        out.on('finish', () => out.close(() => resolve()));
        out.on('error', reject);
        res.on('error', reject);
      },
    );
    req.setTimeout(180000, () => req.destroy(new Error('download timeout')));
    req.on('error', reject);
  });
}

function fail(msg) {
  console.error('[fetch-node-runtime] WARN ' + msg);
  if (REQUIRED) {
    console.error('[fetch-node-runtime] --required / NODE_RUNTIME_REQUIRED=1 set, aborting');
    process.exit(1);
  }
  console.error(
    '[fetch-node-runtime] keeping bundled libnode.so (untrimmed, ~126.8MB); ' +
      'retry later with: node scripts/fetch-node-runtime.js',
  );
  process.exit(0);
}

async function main() {
  const root = process.cwd();
  const target = resolveTarget(root);
  if (!target) {
    log('skip (node-runtime not installed under ' + path.join('oh_modules', '@fellow99', 'node-runtime') + ')');
    return;
  }

  const currentSize = fs.statSync(target).size;
  const currentSha = sha256File(target);
  if (currentSha === EXPECTED_SHA256) {
    log('already trimmed: ' + target + ' (' + currentSize + ' B)');
    return;
  }
  if (CHECK_ONLY) {
    log('NOT trimmed: ' + target + ' (' + currentSize + ' B, sha256=' + currentSha.slice(0, 16) + '...)');
    process.exit(1);
  }

  let source = process.env.NODE_RUNTIME_LIB || '';
  let tmp = path.join(path.dirname(target), 'libnode.so.download');
  try {
    if (source) {
      log('using local file from NODE_RUNTIME_LIB: ' + source);
      fs.copyFileSync(source, tmp);
    } else {
      let lastErr = null;
      for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt++) {
        try {
          log('downloading trimmed libnode.so (attempt ' + attempt + '/' + MAX_ATTEMPTS + ')');
          await download(attempt === 1 ? DOWNLOAD_URL : DOWNLOAD_URL_PROXY, tmp, 5);
          lastErr = null;
          break;
        } catch (e) {
          lastErr = e;
          log('download attempt ' + attempt + ' failed: ' + (e && e.message ? e.message : e));
          try {
            if (fs.existsSync(tmp)) {
              fs.unlinkSync(tmp);
            }
          } catch (_) {
            // ignore cleanup failure
          }
        }
      }
      if (lastErr) {
        throw lastErr;
      }
    }

    const size = fs.statSync(tmp).size;
    if (size !== EXPECTED_SIZE) {
      throw new Error('size mismatch: got ' + size + ', expected ' + EXPECTED_SIZE);
    }
    const sha = sha256File(tmp);
    if (sha !== EXPECTED_SHA256) {
      throw new Error('sha256 mismatch: got ' + sha + ', expected ' + EXPECTED_SHA256);
    }
    fs.copyFileSync(tmp, target);
    fs.unlinkSync(tmp);
    log(
      'replaced libnode.so: ' +
        currentSize +
        ' B -> ' +
        size +
        ' B (-' +
        (((currentSize - size) / currentSize) * 100).toFixed(1) +
        '%), sha256=' +
        sha.slice(0, 16) +
        '...',
    );
  } catch (e) {
    try {
      if (fs.existsSync(tmp)) {
        fs.unlinkSync(tmp);
      }
    } catch (_) {
      // ignore cleanup failure
    }
    fail('replace failed: ' + (e && e.message ? e.message : e));
  }
}

main().catch((e) => fail('unexpected error: ' + (e && e.message ? e.message : e)));
