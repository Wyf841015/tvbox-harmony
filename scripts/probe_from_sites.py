#!/usr/bin/env python3
"""全量尝试：对所有有站点域名的 Guard 源生成规则并联网验证

覆盖三条路径（按顺序尝试，前一条通过就不再往下走）：
  1) 源码提取的完整规则（css / json）        —— 结构信息最准
  2) 源码的 site + URL，选择器用真实 HTML 反推  —— 源码选择器不可信时用
  3) 只有 site，URL 走 macCMS 标准路由 + HTML 反推 —— 源码连 URL 都提取不到的

任何一条最后都要过联网验证（真的要抓到条目才算有效）。

用法：
  python3 scripts/probe_from_sites.py --out docs/guard-rules-extracted.json
"""
import os, re, sys, json, glob, argparse
from concurrent.futures import ThreadPoolExecutor, as_completed

sys.path.insert(0, 'scripts')
from extract_guard_rules import (
    find_site, split_methods, extract_selectors, extract_url_templates,
    extract_patterns, gather, build_rule, build_json_rule, validate,
    field, list_rule, PIC_ATTRS, BAD_HOST)
from html_probe import probe_selectors, fetch
from probe_and_build import enhance, is_real_page, ANTI_BOT
from verify_guard_rules import verify

SRC_DIR = '.decompiled/guard/com/github/catvod/spider'

MACCMS = {
    'cat': '/index.php/vod/show/id/{id}/page/{pg}.html',
    'srch': '/index.php/vod/search.html?wd={wd}&page={pg}',
    'det': '/index.php/vod/detail/id/{id}.html',
}


def skeleton_rule(name, site, item, name_sel, pic_sel, rem_sel, urls=None):
    u = urls or MACCMS
    id_f = field('', 'href', r'/(\d+)\.html')
    name_f = field(name_sel)
    pic_f = field(pic_sel, PIC_ATTRS)
    rem_f = field(rem_sel) if rem_sel else field()
    return {
        'key': name, 'api': 'csp_' + name + 'Guard', 'site': site,
        'altDomains': [], 'mode': 'css', 'ua': '', 'referer': '',
        'home': {'url': '/', 'catItem': '', 'catId': field(), 'catName': field(),
                 'item': item, 'id': id_f, 'name': name_f, 'pic': pic_f,
                 'remarks': rem_f},
        'category': list_rule(u['cat'], item, id_f, name_f, pic_f, rem_f),
        'search': list_rule(u['srch'], item, id_f, name_f, pic_f, rem_f),
        'detail': {'url': u['det'], 'name': field('h1'), 'pic': pic_f,
                   'desc': field('.module-info-introduction-content||.module-info-introduction'),
                   'remarks': rem_f, 'year': field(), 'area': field(),
                   'director': field(), 'actor': field()},
        'play': {'fromItem': '.down-src||.downtab-item||.module-tab-item',
                 'fromName': field('', 'data-dropdown-value'),
                 'urlItem': '.down-card||.module-row-one',
                 'urlName': field('.down-card-name||.module-row-title h4'),
                 'urlHref': field('.down-card-url||.btn-down', 'href')},
    }


def try_one(path):
    """对单个源尝试三条路径，返回 (rule|None, reason, how)"""
    name = os.path.basename(path)[:-5]
    src = open(path, encoding='utf-8', errors='ignore').read()
    site, _lvl = find_site(src)
    if not site:
        return None, '源码里没有站点域名', ''

    methods = split_methods(src)
    sels = extract_selectors(methods)
    tpls = extract_url_templates(methods)
    pats = extract_patterns(src)
    info = gather(name, src, methods, sels, tpls, pats)

    # 1) 源码完整规则
    for fn, mode in ((build_rule, 'css'), (build_json_rule, 'json')):
        try:
            r = fn(name, info, src, methods) if fn is build_json_rule else fn(name, info, methods)
        except Exception:
            r = None
        if r is None or validate(r):
            continue
        ok, msg = verify(r)
        if ok:
            return r, msg, f'源码{mode}规则'

    # 2) 源码 URL + HTML 反推选择器
    try:
        r2, log = enhance(skeleton_rule(name, site, '', '', '', '',
                                       urls=None))
        if r2 and 'home' in r2 and r2['home'].get('item'):
            ok, msg = verify(r2)
            if ok:
                return r2, msg, '源码site+HTML反推'
    except Exception:
        pass

    # 3) 纯 site + macCMS 惯例 + HTML 反推
    try:
        rr = fetch(site + '/')
        if rr.status_code < 400:
            html = rr.text or ''
            if not any(m in (html[:4000]).lower() for m in ANTI_BOT) and is_real_page(html):
                s = probe_selectors(html)
                if s and s.get('item'):
                    r3 = skeleton_rule(name, site, s['item'], s['name'],
                                       s['pic'], s['remarks'] or '')
                    ok, msg = verify(r3)
                    if ok:
                        return r3, msg, 'macCMS惯例+HTML反推'
                    return None, f'HTML 反推成功但验证失败：{msg}', ''
    except Exception as e:
        return None, f'抓取异常 {type(e).__name__}', ''
    return None, '三条路径都未产出可用规则', ''


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--src', default=SRC_DIR)
    ap.add_argument('--out', default='docs/guard-rules-extracted.json')
    ap.add_argument('--workers', type=int, default=5)
    a = ap.parse_args()

    files = [f for f in glob.glob(os.path.join(a.src, '*.java'))
             if '$' not in os.path.basename(f)]
    print(f'扫描 {len(files)} 个主类，并发 {a.workers} 尝试生成并验证规则…\n')

    good, bad = [], []
    with ThreadPoolExecutor(max_workers=a.workers) as pool:
        futs = {pool.submit(try_one, f): f for f in files}
        for fu in as_completed(futs):
            p = futs[fu]
            n = os.path.basename(p)[:-5]
            try:
                r, msg, how = fu.result()
            except Exception as e:
                r, msg, how = None, f'{type(e).__name__}: {e}', ''
            if r:
                good.append((r, msg, how))
                print(f'  ✅ {n:22s} [{how:18s}] {r["site"][:34]:36s} {msg}')
            else:
                bad.append((n, msg))

    good.sort(key=lambda x: x[0]['key'])
    print(f'\n════ 有效规则 {len(good)} 条 ════')
    for r, msg, how in good:
        print(f"  {r['key']:22s} [{r.get('mode')}] {r['site']}")
    print(f'\n未产出 {len(bad)} 个，原因分布：')
    from collections import Counter
    c = Counter(m.split('：')[0].split('(')[0].strip() for _, m in bad)
    for k, v in c.most_common():
        print(f'  {k}: {v}')

    env = {'version': 1,
           'name': '鸿视 Guard 规则（反编译源码 + 真实站点验证）',
           'updatedAt': __import__('datetime').date.today().isoformat(),
           'rules': [r for r, _, _ in good]}
    os.makedirs(os.path.dirname(a.out), exist_ok=True)
    with open(a.out, 'w', encoding='utf-8') as fp:
        json.dump(env, fp, ensure_ascii=False, indent=2)
        fp.write('\n')
    print(f'\n已写出 {a.out}（{len(good)} 条，{os.path.getsize(a.out)} 字节）')


if __name__ == '__main__':
    main()
