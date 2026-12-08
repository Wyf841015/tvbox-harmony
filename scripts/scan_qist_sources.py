#!/usr/bin/env python3
"""扫描 qist/tvbox 的全部 JSON 源配置，按 tvbox-harmony 的 getSpider 分发口径分类。

分类对照 ApiConfig.ets:getSpider / isGuardRule / isXbpqApi / isUsableApi：
  XBPQ      -> csp_XBPQ 明文规则源（无需 jar）
  GuardRule -> csp_* 且内置规则命中（GuardRuleSpider）
  CspJs     -> csp_* 且有 jar（CspSpider → QuickJS）
  JsSpider  -> api 以 .js / .js? 结尾（JsSpider → QuickJS）
  T4        -> type=4 + http(s)（T4Spider）
  T2        -> type=2（T2Spider）
  CMS       -> 其余 http(s)（Spider 通用 CMS）
  Unusable  -> 其余（jar-only / 本地路径 / 无 jar 的 csp_）
"""
import json, os, sys, re
from collections import Counter, defaultdict

REPO = sys.argv[1] if len(sys.argv) > 1 else '/home/admin/.hermes/cache/scratch/qist-tvbox/repo'
RULES_JSON = '/vol3/1000/hermes/tvbox-harmony/docs/guard-rules-extracted.json'

try:
    rules = json.load(open(RULES_JSON, encoding='utf-8'))
    if isinstance(rules, dict):
        rules = rules.get('rules', rules.get('guards', []))
    guard_apis = {r.get('api') for r in rules if isinstance(r, dict)}
except Exception:
    guard_apis = set()

def classify(site, global_spider):
    api = str(site.get('api', '') or '').strip()
    typ = site.get('type', 3)
    try: typ = int(typ)
    except (ValueError, TypeError): typ = 3
    jar = str(site.get('jar', '') or global_spider or '').strip()
    low = api.lower()
    if low.startswith('csp_xbpq'):
        return 'XBPQ'
    if api.startswith('csp_') and api in guard_apis:
        return 'GuardRule'
    if api.startswith('csp_') and jar:
        return 'CspJs'
    if api.endswith('.js') or '.js?' in api:
        return 'JsSpider'
    if typ == 4 and (api.startswith('http://') or api.startswith('https://')):
        return 'T4'
    if typ == 2:
        return 'T2'
    if api.startswith('http://') or api.startswith('https://'):
        return 'CMS'
    return 'Unusable'

SUPPORTED = {'XBPQ', 'GuardRule', 'CspJs', 'JsSpider', 'T4', 'T2', 'CMS'}

def walk(root):
    for dp, dns, fns in os.walk(root):
        if '.git' in dp.split(os.sep):
            continue
        for fn in fns:
            if fn.endswith('.json'):
                yield os.path.join(dp, fn)

counts = Counter()
by_file = defaultdict(Counter)
examples = defaultdict(list)
all_sites = 0
files_with_sites = 0
for path in sorted(walk(REPO)):
    try:
        data = json.load(open(path, encoding='utf-8'))
    except Exception:
        continue
    if not isinstance(data, dict):
        continue
    sites = data.get('sites', [])
    if not isinstance(sites, list) or not sites:
        continue
    files_with_sites += 1
    rel = os.path.relpath(path, REPO)
    gspider = str(data.get('spider', '') or '')
    for s in sites:
        if not isinstance(s, dict):
            continue
        all_sites += 1
        c = classify(s, gspider)
        counts[c] += 1
        by_file[rel][c] += 1
        if len(examples[c]) < 4:
            examples[c].append(f"{rel}: {s.get('name', '?')} [{c}] api={str(s.get('api',''))[:60]}")

supported = sum(counts[c] for c in SUPPORTED)
print(f"配置文件（含 sites）: {files_with_sites}")
print(f"总源数: {all_sites}")
print(f"可分发到 Spider: {supported} ({supported*100//max(all_sites,1)}%)")
print(f"无法解析: {counts['Unusable']} ({counts['Unusable']*100//max(all_sites,1)}%)")
print("\n════ 分类明细 ════")
for c, n in counts.most_common():
    print(f"  {c:<12} {n:>5}  ({n*100//max(all_sites,1)}%)")
print("\n════ 各配置可解析率（前 20 大配置）════")
ranked = sorted(by_file.items(), key=lambda kv: -sum(kv[1].values()))[:20]
for rel, cc in ranked:
    tot = sum(cc.values())
    sup = sum(v for k, v in cc.items() if k in SUPPORTED)
    detail = ' '.join(f"{k}={v}" for k, v in cc.most_common() if v)
    print(f"  {rel:<38} {sup:>4}/{tot:<4} {sup*100//tot:>3}%  {detail}")
print("\n════ 样例 ════")
for c in counts:
    for ex in examples[c][:2]:
        print(' ', ex)
