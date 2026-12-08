#!/usr/bin/env python3
"""qist Guard 规则生成（P1）。

对从解密 payload 提取出的候选站点，用真实 HTML 反推选择器（路径 2），
过 verify_css 验证闸门，只保留真能抓到视频条目的规则。

用法：python3 scripts/gen_qist_rules.py --out docs/guard-rules-qist.json
"""
import argparse, json, sys, re
sys.path.insert(0, 'scripts')
from html_probe import probe_selectors, fetch
from verify_guard_rules import verify_css

# 从 qist 解密 DEX 逐类字符串提取的候选（有 URL 的）
# site 取自 DEX 字符串，name 取自 config 的 csp_XxxGuard api
CANDIDATES = {
    'Dm84': 'http://dmbus.cc',
    'FirstAid': 'https://m.youlai.cn',
    'Hanquan': 'https://www.jennyhow.com',
    'Huashu': 'https://www.wasu.cn',
    'PianDi': 'https://dongpian17.com',
    'SixV': 'https://www.xb6v.com',
    'BpanSo': 'https://www.melost.cn',
    'YueTing': 'https://tingyou.fm',
    'YpanSo': 'https://www.melost.cn',
}

PIC_ATTRS = 'data-original|data-src|data-echo|src'

def field(sel='', attr='', pattern='', group=1, replace='', prefix=''):
    return {'sel': sel, 'attr': attr, 'pattern': pattern, 'group': group,
            'replace': replace, 'prefix': prefix}

def build_rule(cls, site, probe):
    """probe = {item,name,pic,remarks,count} → GuardRule dict"""
    rule = {
        'key': cls,
        'api': 'csp_%sGuard' % cls,
        'site': site,
        'altDomains': [],
        'mode': 'css',
        'ua': '',
        'referer': '',
        'home': {
            'url': '/', 'catItem': '',
            'catId': field(), 'catName': field(),
            'item': probe['item'],
            'id': field(attr='href', pattern='/(\\d+)\\.html'),
            'name': field(sel=probe.get('name', '')),
            'pic': field(sel=probe.get('pic', ''), attr=PIC_ATTRS),
            'remarks': field(sel=probe.get('remarks', '')),
        },
        'category': {
            'url': '/index.php/vod/show/id/{id}/page/{pg}.html',
            'item': probe['item'],
            'id': field(attr='href', pattern='/(\\d+)\\.html'),
            'name': field(sel=probe.get('name', '')),
            'pic': field(sel=probe.get('pic', ''), attr=PIC_ATTRS),
            'remarks': field(sel=probe.get('remarks', '')),
        },
        'detail': {'url': '', 'item': '', 'id': field(), 'name': field(),
                   'pic': field(), 'remarks': field()},
        'search': {'url': '', 'item': '', 'id': field(), 'name': field(),
                   'pic': field(), 'remarks': field()},
        'play': {'url': '', 'item': ''},
    }
    return rule

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', default='docs/guard-rules-qist.json')
    args = ap.parse_args()
    results = []
    for cls, site in CANDIDATES.items():
        print('=== %s (%s) ===' % (cls, site))
        try:
            html = fetch(site + '/').text
        except Exception as e:
            print('  fetch ERR:', e)
            continue
        probe = probe_selectors(html)
        if not probe:
            print('  反推失败')
            continue
        print('  反推:', {k: v for k, v in probe.items() if k != 'count'})
        rule = build_rule(cls, site, probe)
        ok, reason = verify_css(rule)
        print('  验证:', 'PASS' if ok else 'FAIL', reason)
        if ok:
            results.append(rule)
    json.dump({'rules': results}, open(args.out, 'w'), ensure_ascii=False, indent=2)
    print('\n通过 %d/%d → %s' % (len(results), len(CANDIDATES), args.out))

if __name__ == '__main__':
    main()
