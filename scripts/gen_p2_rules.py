#!/usr/bin/env python3
"""P2 csp_ 非 Guard 源规则生成。

对 ext 里有公开站点域名的 csp_ 源，用真实 HTML 反推选择器（技能文档 §3c 路径 2/3），
过 verify_css 验证闸门，只保留真能抓到视频条目的规则。

私有服务（moyuer.top / 127.0.0.1 / IP 直连 / 需 key 的 app 接口）不在此列。

用法：python3 scripts/gen_p2_rules.py --out docs/guard-rules-p2.json
"""
import argparse, json, os, re, sys
from collections import Counter
sys.path.insert(0, 'scripts')
from html_probe import probe_selectors, fetch
from verify_guard_rules import verify_css
from gen_qist_rules import build_rule

REPO = '/home/admin/.hermes/cache/scratch/qist-tvbox/repo'

# 私有服务/非公开 CMS 站点特征 —— 这些不是公开影视站，规则无意义
SKIP_HOST = re.compile(
    r'(我不是\.摸鱼儿|xn--|127\.0\.0\.1|localhost|'
    r'^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$|'  # 裸 IP
    r'myqcloud|servicewechat|aliyundrive|quark\.cn|baidu\.com|'
    r'cs4k\.top|freehd\.vip|dsx\.ac|rbotv\.cn)' , re.I)

def collect():
    """扫配置，提取 csp_ 非 Guard 源的 api → (site, ext, 实例数)"""
    info = {}
    cnt = Counter()
    for dp, dn, fns in os.walk(REPO):
        if '.git' in dp: continue
        for fn in fns:
            if not fn.endswith('.json'): continue
            try: d = json.load(open(os.path.join(dp, fn), encoding='utf-8'))
            except Exception: continue
            if not isinstance(d, dict): continue
            for s in d.get('sites', []):
                if not isinstance(s, dict): continue
                a = str(s.get('api', ''))
                if not (a.startswith('csp_') and not a.endswith('Guard')): continue
                cnt[a] += 1
                if a in info: continue
                ext = str(s.get('ext', ''))
                # $$$ 是 Java spider 的参数分隔符（token路径$$$数据路径$$$开关），
                # 必须先截掉，否则会把 "site$$$null$$$1" 整个当域名
                ext = ext.split('$$$')[0]
                # 从 ext 提站点（优先 site 列表 / url / host 字段，再裸 URL）
                site = None
                for m in re.findall(r'[\'"](?:site|url|host)[\'"]\s*:\s*[\'"]([^\'"]+)', ext):
                    for u in re.findall(r'https?://[^\s,"\']+', m):
                        h = re.match(r'https?://([^/:?#]+)', u)
                        if h and not SKIP_HOST.search(h.group(1)):
                            site = u.rstrip('/'); break
                    if site: break
                if not site:
                    for m in re.findall(r'https?://[^\s\'"}{,]+', ext):
                        h = re.match(r'https?://([^/:?#]+)', m)
                        if h and not SKIP_HOST.search(h.group(1)):
                            site = m.rstrip('/'); break
                if site:
                    info[a] = {'site': site, 'ext': ext[:80]}
    return info, cnt

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', default='docs/guard-rules-p2.json')
    args = ap.parse_args()
    info, cnt = collect()
    print('候选（ext 有公开站点）: %d api' % len(info))
    results = []
    for a, meta in sorted(info.items(), key=lambda x: -cnt[x[0]]):
        site = meta['site']
        print('\n=== %s (%d×) %s ===' % (a, cnt[a], site))
        try:
            html = fetch(site + '/').text
        except Exception as e:
            print('  fetch ERR:', e); continue
        if len(html) < 2000:
            print('  内容过短 %dB' % len(html)); continue
        probe = probe_selectors(html)
        if not probe:
            print('  反推失败'); continue
        cls = a[4:]
        rule = build_rule(cls, site, probe)
        ok, reason = verify_css(rule)
        print('  验证:', 'PASS' if ok else 'FAIL', reason[:70])
        if ok:
            results.append(rule)
    json.dump({'rules': results}, open(args.out, 'w'), ensure_ascii=False, indent=2)
    print('\n通过 %d/%d → %s' % (len(results), len(info), args.out))

if __name__ == '__main__':
    main()
