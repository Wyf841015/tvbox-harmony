#!/usr/bin/env python3
"""批量验证 qist/tvbox 中「代码层可解析」源的真实存活率。

只探 OK-* 类源（CMS / Drpy / Js / XBPQ），按类型用不同 URL 与判定：
  CMS   : api URL → JSON 含 list/vod_name 或 XML 含 <list>
  Js    : api URL（fixContentPath 后绝对）→ 200 且像 JS
  Drpy  : ext URL（站点脚本）→ 200 且像 JS；api 是 drpy 引擎不探
  XBPQ  : ext 里的 API URL → JSON 含 list/vod_name

输出 JSON 清单到 docs/qist-source-liveness-*.json，并打印汇总。
"""
import json, os, re, ssl, sys, urllib.request, urllib.parse, time
from concurrent.futures import ThreadPoolExecutor, as_completed

ssl._create_default_https_context = ssl._create_unverified_context
REPO = '/home/admin/.hermes/cache/scratch/qist-tvbox/repo'
BASE = 'https://raw.githubusercontent.com/qist/tvbox/main/'
GUARD_JSON = '/vol3/1000/hermes/tvbox-harmony/docs/guard-rules-extracted.json'
TIMEOUT = 12
UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120 Safari/537.36'

guard_apis = set(r['api'] for r in json.load(open(GUARD_JSON, encoding='utf-8'))['rules'])

def enc_url(u):
    """中文/空格 URL 编码，保留结构字符"""
    try:
        return urllib.parse.quote(u, safe=":/?#[]@!$&'()*+,;=%~")
    except Exception:
        return u

def fix(rel):
    if rel.startswith('./'): return BASE + rel[2:]
    if rel.startswith('../'): return BASE + rel[3:]
    return rel

def probe_url(url, want='any'):
    """返回 (status, detail)。status: alive/dead/timeout/blocked"""
    # GitHub raw 在本环境超时，但仓库已克隆到本地：直接读本地文件验证脚本存在且有效
    if 'raw.githubusercontent.com/qist/tvbox/main/' in url:
        rel = url.split('raw.githubusercontent.com/qist/tvbox/main/', 1)[1]
        rel = urllib.parse.unquote(rel)
        local = os.path.join(REPO, rel)
        if not os.path.exists(local):
            return 'dead', f'本地仓库无此文件: {rel}'
        try:
            body = open(local, encoding='utf-8', errors='ignore').read(8192)
        except Exception as e:
            return 'dead', f'本地读取失败 {str(e)[:40]}'
        if want == 'js':
            if re.search(r'\b(function|var|let|const)\b', body):
                return 'alive', f'本地JS有效 {len(body)}B {rel}'
            return 'dead', f'本地JS无特征 {body[:40]!r}'
        return 'alive', f'本地文件存在 {len(body)}B'
    try:
        req = urllib.request.Request(enc_url(url), headers={'User-Agent': UA, 'Accept': '*/*'})
        r = urllib.request.urlopen(req, timeout=TIMEOUT)
        code = r.status
        body = r.read(8192).decode('utf-8', 'ignore')
        low = body.lower()
        if want == 'js':
            if code == 200 and re.search(r'\b(function|var|let|const)\b', low):
                return 'alive', f'HTTP {code} JS-like {len(body)}B'
            if code == 200 and ('loading' in low and len(body) < 500):
                return 'blocked', f'HTTP 200 反爬Loading页'
            return 'dead', f'HTTP {code} 非JS {body[:40]!r}'
        if want == 'json':
            if code == 200 and ('"list"' in low or '"vod_name"' in low or '<list>' in low or 'class=' in low):
                return 'alive', f'HTTP {code} 有数据字段 {len(body)}B'
            if code == 200:
                return 'dead', f'HTTP 200 空/无数据字段 {body[:50]!r}'
            return 'dead', f'HTTP {code}'
        return 'alive', f'HTTP {code} {len(body)}B'
    except Exception as e:
        msg = str(e)
        if 'timed out' in msg or 'timeout' in msg.lower():
            return 'timeout', msg[:50]
        if '403' in msg or '401' in msg or '429' in msg:
            return 'blocked', msg[:50]
        if '404' in msg or '410' in msg:
            return 'dead', msg[:50]
        return 'dead', msg[:50]

def collect():
    """返回 [(key, name, file, probe_url, want), ...] 仅 OK 类"""
    out = []
    for dp, dns, fns in os.walk(REPO):
        if '.git' in dp.split(os.sep): continue
        for fn in fns:
            if not fn.endswith('.json'): continue
            path = os.path.join(dp, fn)
            try: d = json.load(open(path, encoding='utf-8'))
            except Exception: continue
            if not isinstance(d, dict) or not isinstance(d.get('sites'), list): continue
            rel = os.path.relpath(path, REPO)
            gspider = fix(str(d.get('spider', '')))
            for s in d['sites']:
                if not isinstance(s, dict): continue
                api = fix(str(s.get('api', '') or '').strip())
                ext = fix(str(s.get('ext', '') or '').strip())
                typ = s.get('type', 3)
                try: typ = int(typ)
                except (ValueError, TypeError): typ = 3
                low = api.lower()
                key = f'{s.get("key", "")}'
                name = f'{s.get("name", "?")}'
                # 分类（与 audit_qist_final 一致，含 fixContentPath）
                if low.startswith('csp_xbpq'):
                    m = re.search(r'https?://[^\s\'"]+', ext)
                    if m: out.append((key, name, rel, m.group(0), 'json', 'XBPQ'))
                    else: out.append((key, name, rel, '', 'no-url', 'XBPQ'))
                elif api.startswith('csp_') and api in guard_apis:
                    out.append((key, name, rel, '', 'guard-ok', 'GuardRule'))
                elif 'drpy' in low:
                    if ext.startswith('http'):
                        out.append((key, name, rel, ext, 'js', 'Drpy'))
                    else:
                        out.append((key, name, rel, '', 'no-url', 'Drpy'))
                elif api.endswith('.js') or '.js?' in low:
                    out.append((key, name, rel, api, 'js', 'Js'))
                elif api.lower().endswith('.py') or '.py?' in low:
                    continue  # Python 不在 OK 类
                elif api.startswith('http://') or api.startswith('https://'):
                    out.append((key, name, rel, api, 'json', 'CMS'))
    return out

def main():
    targets = collect()
    print(f'待探源: {len(targets)}', flush=True)
    results = []
    with ThreadPoolExecutor(max_workers=16) as ex:
        futs = {}
        for key, name, rel, url, want, kind in targets:
            if want in ('no-url', 'guard-ok'):
                results.append({'key': key, 'name': name, 'file': rel, 'kind': kind,
                                'status': 'skip', 'detail': f'无探测URL ({want})', 'url': url})
                continue
            f = ex.submit(probe_url, url, want)
            futs[f] = (key, name, rel, url, want, kind)
        for i, f in enumerate(as_completed(futs), 1):
            key, name, rel, url, want, kind = futs[f]
            try: status, detail = f.result()
            except Exception as e: status, detail = 'dead', str(e)[:50]
            results.append({'key': key, 'name': name, 'file': rel, 'kind': kind,
                            'status': status, 'detail': detail, 'url': url})
            if i % 100 == 0: print(f'  已探 {i}/{len(futs)}', flush=True)
    from collections import Counter
    by_kind = {}
    for r in results:
        by_kind.setdefault(r['kind'], Counter())[r['status']] += 1
    total = Counter(r['status'] for r in results)
    print('\n════ 总览 ════')
    for s, n in total.most_common(): print(f'  {s:<8} {n:>4} ({n*100//len(results)}%)')
    print('\n════ 按类型 ════')
    for k, c in sorted(by_kind.items()):
        print(f'  {k:<10} {dict(c)}')
    out = '/vol3/1000/hermes/tvbox-harmony/docs/qist-source-liveness-2026-12-08.json'
    json.dump({'generated': time.strftime('%Y-%m-%d %H:%M:%S'), 'total': len(results),
               'summary': dict(total), 'byKind': {k: dict(c) for k, c in by_kind.items()},
               'results': results}, open(out, 'w', encoding='utf-8'), ensure_ascii=False, indent=2)
    print(f'\n清单: {out}')

if __name__ == '__main__':
    main()
