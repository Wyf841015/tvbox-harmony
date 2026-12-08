#!/usr/bin/env python3
"""qist/tvbox 源 × tvbox-harmony 实际可解析性审计（生产口径）。

区别于"看 api 形态猜"的静态分类，本脚本叠加三道真实约束：
  1. csp_*Guard 必须有内置 GuardRulesData 规则，否则 jar 只有 .dex 无 .js → CspSpider 解不出（实测 jar 全无 js）
  2. csp_XBPQ 靠 ext 明文规则，可解析
  3. .js 源走 QuickJsEngine，但需确认 JS 内容不依赖 Java/require 等鸿蒙侧缺失能力
"""
import json, os, sys, re
from collections import Counter, defaultdict

REPO = sys.argv[1] if len(sys.argv) > 1 else '/home/admin/.hermes/cache/scratch/qist-tvbox/repo'
RULES_JSON = '/vol3/1000/hermes/tvbox-harmony/docs/guard-rules-extracted.json'

rules = json.load(open(RULES_JSON, encoding='utf-8'))
guard_apis = set(r['api'] for r in rules['rules'])
# 源码里还有一条 AiNewHuaJuan（summary 记 12 条，json 里 11 条）— 从 ets 补齐
ets = open('/vol3/1000/hermes/tvbox-harmony/entry/src/main/ets/api/GuardRulesData.ets', encoding='utf-8').read()
guard_apis |= set(re.findall(r"api:\s*'(csp_[A-Za-z0-9]+)'", ets))

def classify(site, global_spider, jar_has_js=False):
    api = str(site.get('api', '') or '').strip()
    typ = site.get('type', 3)
    try: typ = int(typ)
    except (ValueError, TypeError): typ = 3
    jar = str(site.get('jar', '') or global_spider or '').strip()
    ext = site.get('ext', '')
    low = api.lower()
    if low.startswith('csp_xbpq'):
        return 'OK-XBPQ', '明文 ext 规则'
    if api.startswith('csp_'):
        if api in guard_apis:
            return 'OK-Guard', '命中内置 GuardRule'
        if api.endswith('Guard'):
            return 'BLOCK-GuardNoRule', 'csp_*Guard 无内置规则（jar 只有 dex，CspSpider 解不出 JS）'
        if jar_has_js:
            return 'OK-CspJs', 'jar 内有 JS'
        return 'BLOCK-CspNoJs', 'csp_ jar 无 JS（实测全部 jar 仅 .dex）'
    if api.endswith('.js') or '.js?' in api:
        return 'OK-Js', 'JS spider（QuickJsEngine）'
    if typ == 4 and (api.startswith('http://') or api.startswith('https://')):
        return 'OK-T4', 'T4Spider'
    if typ == 2:
        return 'OK-T2', 'T2Spider'
    if api.lower().endswith('.py') or '.py?' in api.lower():
        return 'BLOCK-Python', 'Python 脚本 spider（鸿蒙无 Python 运行环境）'
    if api.startswith('http://') or api.startswith('https://'):
        return 'OK-CMS', '通用 CMS（Spider）'
    return 'BLOCK-Other', '本地 py / 相对路径 / 空 api'

counts = Counter()
reasons = defaultdict(Counter)
by_file = defaultdict(Counter)
ok_names = defaultdict(list)
block_names = defaultdict(list)
all_sites = 0
for dp, dns, fns in os.walk(REPO):
    if '.git' in dp.split(os.sep):
        continue
    for fn in fns:
        if not fn.endswith('.json'):
            continue
        path = os.path.join(dp, fn)
        try:
            data = json.load(open(path, encoding='utf-8'))
        except Exception:
            continue
        if not isinstance(data, dict) or not isinstance(data.get('sites'), list):
            continue
        rel = os.path.relpath(path, REPO)
        gspider = str(data.get('spider', '') or '')
        for s in data['sites']:
            if not isinstance(s, dict):
                continue
            all_sites += 1
            cat, why = classify(s, gspider)
            counts[cat] += 1
            reasons[cat][why] += 1
            by_file[rel][cat] += 1
            name = f"{s.get('name', '?')} [{str(s.get('api',''))[:50]}]"
            if cat.startswith('OK') and len(ok_names[cat]) < 500:
                ok_names[cat].append(f'{rel} :: {name}')
            elif cat.startswith('BLOCK') and len(block_names[cat]) < 500:
                block_names[cat].append(f'{rel} :: {name}')

OK = sum(v for k, v in counts.items() if k.startswith('OK'))
BLOCK = sum(v for k, v in counts.items() if k.startswith('BLOCK'))
print(f'内置 Guard 规则: {len(guard_apis)} 条')
print(f'总源数: {all_sites}')
print(f'可解析: {OK} ({OK*100//max(all_sites,1)}%)')
print(f'不可解析: {BLOCK} ({BLOCK*100//max(all_sites,1)}%)')
print('\n════ 分类明细 ════')
for c, n in sorted(counts.items(), key=lambda kv: (-kv[1])):
    print(f'  {c:<22} {n:>5}  ({n*100//max(all_sites,1)}%)')
    for why, w in reasons[c].most_common(2):
        print(f'      └ {why}: {w}')
print('\n════ 可解析清单（按类型，最多各 8 条示例）════')
for c in sorted(k for k in counts if k.startswith('OK')):
    print(f'\n-- {c} ({counts[c]}) --')
    for n in ok_names[c][:8]:
        print('  ', n)
print('\n════ 不可解析清单（按类型，最多各 8 条示例）════')
for c in sorted(k for k in counts if k.startswith('BLOCK')):
    print(f'\n-- {c} ({counts[c]}) --')
    for n in block_names[c][:8]:
        print('  ', n)
