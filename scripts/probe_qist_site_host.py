#!/usr/bin/env python3
"""第二轮：对「脚本存在」的 Drpy / Js 源提取 host，联网验证真实站点存活。

drpy JS 脚本里通常有 host: 'https://xxx.com' 或 homeUrl / api 域名。
从这里提取真实站点域名做 HEAD/GET 探测，区分：
  - site-alive : 站点域名可访问
  - site-dead  : 站点 404/连接拒绝/DNS 失败
  - site-timeout: 超时
  - no-host    : 脚本里没有明确 host（无法判断）
"""
import json, os, re, ssl, urllib.request, urllib.parse
from concurrent.futures import ThreadPoolExecutor, as_completed

ssl._create_default_https_context = ssl._create_unverified_context
REPO = '/home/admin/.hermes/cache/scratch/qist-tvbox/repo'
BASE = 'https://raw.githubusercontent.com/qist/tvbox/main/'
LIVENESS = '/vol3/1000/hermes/tvbox-harmony/docs/qist-source-liveness-2026-12-08.json'
UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120'

def extract_host(local_path):
    """从 drpy/js 脚本里提取最可信的站点 host。优先 host: 字段，其次首个非 CDN 域名。"""
    try:
        body = open(local_path, encoding='utf-8', errors='ignore').read()
    except Exception:
        return ''
    # host: 'https://xxx.com'
    m = re.search(r"\bhost\s*:\s*['\"](https?://[^'\"]+)['\"]", body)
    if m:
        return m.group(1).rstrip('/')
    # homeUrl / apiUrl / searchUrl
    m = re.search(r"\b(?:homeUrl|apiUrl|searchUrl)\s*:\s*['\"](https?://[^'\"]+)['\"]", body)
    if m:
        return m.group(1).rstrip('/')
    # 首个 http 域名，排除已知 CDN/lib/代理
    for u in re.findall(r"https?://[a-zA-Z0-9.\-]+(?::\d+)?", body):
        if any(x in u for x in ['raw.githubusercontent', 'gh-proxy', 'cdn.jsdelivr', 'github.com',
                                'gitlab.com', 'jsdelivr', 'unpkg.com']):
            continue
        return u.rstrip('/')
    return ''

def probe_site(host):
    try:
        req = urllib.request.Request(host, headers={'User-Agent': UA})
        r = urllib.request.urlopen(req, timeout=10)
        r.read(512)
        return 'site-alive', f'HTTP {r.status}'
    except Exception as e:
        msg = str(e)
        if 'timed out' in msg.lower(): return 'site-timeout', msg[:40]
        if '404' in msg: return 'site-dead', 'HTTP 404'
        if '403' in msg or '401' in msg: return 'site-alive', 'HTTP ' + msg[-3:]  # 反爬但站点存在
        return 'site-dead', msg[:40]

def main():
    data = json.load(open(LIVENESS, encoding='utf-8'))
    # 脚本存在 = alive 且 kind in Drpy/Js
    targets = []
    for r in data['results']:
        if r['status'] != 'alive' or r['kind'] not in ('Drpy', 'Js'):
            continue
        rel = r['url'].split('raw.githubusercontent.com/qist/tvbox/main/', 1)[-1] if 'raw.githubusercontent' in r['url'] else ''
        local = os.path.join(REPO, urllib.parse.unquote(rel))
        if not os.path.exists(local):
            continue
        host = extract_host(local)
        targets.append((r, host, local))
    print(f'脚本存在的 Drpy/Js 源: {len(targets)}', flush=True)
    print(f'有 host: {sum(1 for _, h, _ in targets if h)}', flush=True)

    results = []
    with ThreadPoolExecutor(max_workers=16) as ex:
        futs = {}
        for r, host, local in targets:
            if not host:
                results.append((r, 'no-host', ''))
                continue
            f = ex.submit(probe_site, host)
            futs[f] = (r, host)
        for i, f in enumerate(as_completed(futs), 1):
            r, host = futs[f]
            try: st, detail = f.result()
            except Exception as e: st, detail = 'site-dead', str(e)[:40]
            results.append((r, st, f'{host} {detail}'))
            if i % 100 == 0: print(f'  已探 {i}/{len(futs)}', flush=True)

    from collections import Counter
    c = Counter(st for _, st, _ in results)
    print('\n════ 站点存活 ════')
    for st, n in c.most_common(): print(f'  {st:<14} {n:>4} ({n*100//len(results)}%)')

    out = '/vol3/1000/hermes/tvbox-harmony/docs/qist-site-liveness-2026-12-08.json'
    payload = []
    for r, st, detail in results:
        payload.append({'key': r['key'], 'name': r['name'], 'file': r['file'],
                        'kind': r['kind'], 'script': r['url'], 'siteStatus': st, 'siteDetail': detail})
    json.dump({'generated': __import__('time').strftime('%Y-%m-%d %H:%M:%S'),
               'summary': dict(c), 'results': payload}, open(out, 'w', encoding='utf-8'),
              ensure_ascii=False, indent=2)
    print(f'\n清单: {out}')

if __name__ == '__main__':
    main()
