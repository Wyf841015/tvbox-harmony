#!/usr/bin/env python3
"""源码 + 真实 HTML 双源合成规则，并联网验证

分工（这是关键）：
  Java 源码   → 站点域名、URL 路径模板、id 正则、json 字段名（结构信息，稳定）
  真实 HTML   → 列表容器 / 标题 / 封面 / 备注选择器（当前模板，唯一确定）

只对「首页能拿到完整 HTML」的站点做选择器反推：
  HTTP 4xx/5xx、内容 < 30KB、命中反爬标记 → 直接放弃，不猜。

用法：
  python3 scripts/probe_and_build.py --in /tmp/guard_extracted.json --out /tmp/guard_probed.json
"""
import re, json, argparse, sys
from concurrent.futures import ThreadPoolExecutor, as_completed

import requests

sys.path.insert(0, 'scripts')
from html_probe import probe_selectors, fetch
from verify_guard_rules import verify

ANTI_BOT = ('just a moment', 'cf-browser-verification', 'attention required',
            '人机验证', '访问验证', '安全验证', 'captcha', '验证码')
MIN_HTML = 8000


def is_real_page(html: str) -> bool:
    """判断拿到的是真页面而不是拦截页/空壳：够大 + 有链接或图片"""
    if len(html) < MIN_HTML:
        return False
    links = len(re.findall(r'<a[^>]+href', html, re.I))
    imgs = len(re.findall(r'<img', html, re.I))
    return links >= 8 or imgs >= 3


def field(sel='', attr='', pat='', grp=1):
    return {'sel': sel, 'attr': attr, 'pattern': pat, 'group': grp,
            'replace': '', 'prefix': ''}


def enhance(rule):
    """用真实 HTML 反推选择器；首页没有列表时改抓分类页"""
    site = rule['site'].rstrip('/')
    cat_url = (rule.get('category') or {}).get('url') or ''
    # 列表页优先：首页常是分类导航/轮播，条目结构在列表页才标准
    try_sites = []
    if cat_url:
        c = cat_url if cat_url.startswith('/') else '/' + cat_url
        c = c.replace('{id}', '1').replace('{pg}', '1').replace('{cateId}', '1')
        try_sites.append(site + c)
        if '/index.php/vod/show/' in c:
            try_sites.append(site + '/index.php/vod/type/id/1.html')
    try_sites.append(site + '/')
    last_msg = ''
    for url in try_sites:
        try:
            r = fetch(url)
        except Exception as e:
            last_msg = f'抓取失败 {type(e).__name__}'
            continue
        if r.status_code >= 400:
            last_msg = f'HTTP {r.status_code}'
            continue
        html = r.text or ''
        if any(m in (html[:4000]).lower() for m in ANTI_BOT):
            last_msg = '反爬页'
            continue
        if not is_real_page(html):
            last_msg = f'内容过短/空壳 {len(html)}B'
            continue
        s = probe_selectors(html)
        if not s or not s['item']:
            last_msg = '反推不到列表结构'
            continue
        home = rule['home']
        for seg in (home, rule['category'], rule['search']):
            seg['item'] = s['item']
            seg['name'] = field(s['name'])
            seg['pic'] = field(s['pic'], 'data-original|data-src|data-echo|src')
            if s['remarks']:
                seg['remarks'] = field(s['remarks'])
        rule['detail']['pic'] = field(s['pic'], 'data-original|data-src|data-echo|src')
        rule['detail']['name'] = field('h1')
        return rule, f"反推({url.split('/')[-1] or '/'}) item={s['item']}({s['count']}) name={s['name']}"
    return rule, last_msg


def enhance_only_if_needed(rule):
    """先按源码提取的规则验证；通过就不动它。
    只有验证失败才用真实 HTML 反推选择器（反推会覆盖源站当前模板，不应破坏已可用的规则）。"""
    try:
        ok, msg = verify(rule)
    except Exception as e:
        ok, msg = False, f'{type(e).__name__}'
    if ok:
        return rule, f'源码规则直接可用（{msg}）'
    r2, log = enhance(rule)
    if log.startswith('反推'):
        return r2, f'源码规则失败({msg}) → {log}'
    return rule, f'源码规则失败({msg})，反推也未成：{log}'


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--in', dest='inp', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--workers', type=int, default=5)
    a = ap.parse_args()

    env = json.load(open(a.inp, encoding='utf-8'))
    rules = env['rules'] if isinstance(env, dict) else env
    print(f'候选 {len(rules)} 条，先做 HTML 反推…\n')

    out, logs = [], []
    with ThreadPoolExecutor(max_workers=a.workers) as pool:
        futs = {pool.submit(enhance_only_if_needed, r): r for r in rules}
        for f in as_completed(futs):
            r0 = futs[f]
            r, msg = f.result()
            logs.append((r0['key'], msg))
            out.append(r)

    logs.sort()
    for k, m in logs:
        print(f'  {k:22s} {m}')

    print(f'\n合成后联网验证 {len(out)} 条…')
    passed, failed = [], []
    with ThreadPoolExecutor(max_workers=a.workers) as pool:
        futs = {pool.submit(verify, r): r for r in out}
        for f in as_completed(futs):
            r = futs[f]
            ok, msg = f.result()
            (passed if ok else failed).append((r, msg))

    passed.sort(key=lambda x: x[0]['key'])
    failed.sort(key=lambda x: x[0]['key'])
    for r, msg in passed:
        print(f"  ✅ [{r.get('mode')}] {r['key']:22s} {r['site'][:38]:40s} {msg}")
    print()
    for r, msg in failed:
        print(f"  ❌ [{r.get('mode')}] {r['key']:22s} {r['site'][:38]:40s} {msg}")
    print(f'\n通过 {len(passed)} / {len(out)}')

    env2 = dict(env) if isinstance(env, dict) else {'version': 1}
    env2['rules'] = [r for r, _ in passed]
    env2['name'] = '鸿视 Guard 规则（源码提取 + HTML 反推 + 联网验证）'
    with open(a.out, 'w', encoding='utf-8') as fp:
        json.dump(env2, fp, ensure_ascii=False, indent=2)
        fp.write('\n')
    print(f'已写出 {a.out}（{len(passed)} 条）')


if __name__ == '__main__':
    main()
