#!/usr/bin/env python3
"""qist/tvbox 源审计报告生成器（生产口径）。

在 audit_qist_sources.py 分类基础上，再叠加 JS 相对路径约束：
  - api 为相对路径 ./js/xxx.js 且非 drpy → httpGet 无法解析相对 URL → BLOCK
  - api 为 ./lib/drpy2.min.js 且 ext 为 ./js/xxx.js → 引擎与站点脚本都是相对路径 → BLOCK
  - api 为 http(s) URL → 代码层可加载（站点是否存活另算）
"""
import json, os, sys, re
from collections import Counter, defaultdict

REPO = sys.argv[1] if len(sys.argv) > 1 else '/home/admin/.hermes/cache/scratch/qist-tvbox/repo'
# 模拟 loadConfig 的 fixContentPath：配置 URL 的目录作为 base
BASE = sys.argv[2] if len(sys.argv) > 2 else 'https://raw.githubusercontent.com/qist/tvbox/main/'
FIX_RELATIVE = '--raw' not in sys.argv   # 默认模拟修复；--raw 看原始 API 形态
GUARD_ETS = '/vol3/1000/hermes/tvbox-harmony/entry/src/main/ets/api/GuardRulesData.ets'
guard_apis = set()
try:
    gr = json.load(open('/vol3/1000/hermes/tvbox-harmony/docs/guard-rules-extracted.json', encoding='utf-8'))
    guard_apis |= set(r['api'] for r in gr['rules'])
except Exception:
    pass
# ETS 里是转义 JSON 字符串，正则兼容单引号/双引号
guard_apis |= set(re.findall(r'api[\"\':\s]+(csp_[A-Za-z0-9]+)', open(GUARD_ETS, encoding='utf-8').read()))

def classify(site, global_spider):
    api = str(site.get('api', '') or '').strip()
    ext = str(site.get('ext', '') or '').strip()
    if FIX_RELATIVE:
        if api.startswith('./'): api = BASE + api[2:]
        elif api.startswith('../'): api = BASE + api[3:]
        if ext.startswith('./'): ext = BASE + ext[2:]
        elif ext.startswith('../'): ext = BASE + ext[3:]
        if global_spider.startswith('./'): global_spider = BASE + global_spider[2:]
        elif global_spider.startswith('../'): global_spider = BASE + global_spider[3:]
    typ = site.get('type', 3)
    try: typ = int(typ)
    except (ValueError, TypeError): typ = 3
    jar = str(site.get('jar', '') or global_spider or '').strip()
    low = api.lower()
    if low.startswith('csp_xbpq'):
        return 'OK-XBPQ', '明文 ext 规则'
    if api.startswith('csp_'):
        if api in guard_apis: return 'OK-Guard', '命中内置 Guard 规则'
        if api.endswith('Guard'): return 'BLOCK-GuardNoRule', 'csp_*Guard 无规则（jar 只有 dex）'
        return 'BLOCK-CspNoJs', 'csp_ jar 无 JS'
    if 'drpy' in low:
        if ext.lower().endswith('.js') and ext.startswith('.'):
            return 'BLOCK-DrpyRelative', 'drpy 站点脚本 ext=./js/*.js 相对路径，httpGet 无法解析'
        if ext.lower().endswith('.js'):
            return 'OK-Drpy', 'drpy 引擎 + 远程 ext 脚本'
        return 'BLOCK-DrpyNoScript', 'drpy ext 非脚本'
    if api.endswith('.js') or '.js?' in api:
        if api.startswith('.'):
            return 'BLOCK-JsRelative', 'JS api=./js/*.js 相对路径，httpGet 无法解析'
        return 'OK-Js', '远程 JS spider'
    if api.lower().endswith('.py') or '.py?' in api.lower():
        return 'BLOCK-Python', 'Python spider，鸿蒙无运行环境'
    if typ == 4 and (api.startswith('http://') or api.startswith('https://')):
        return 'OK-T4', 'T4Spider'
    if typ == 2:
        return 'OK-T2', 'T2Spider'
    if api.startswith('http://') or api.startswith('https://'):
        return 'OK-CMS', '通用 CMS'
    return 'BLOCK-Other', '其它（空 api / 本地路径）'

counts = Counter(); examples = defaultdict(list); by_file = defaultdict(Counter)
for dp, dns, fns in os.walk(REPO):
    if '.git' in dp.split(os.sep): continue
    for fn in fns:
        if not fn.endswith('.json'): continue
        try: d = json.load(open(os.path.join(dp, fn), encoding='utf-8'))
        except Exception: continue
        if not isinstance(d, dict) or not isinstance(d.get('sites'), list): continue
        rel = os.path.relpath(os.path.join(dp, fn), REPO)
        gspider = str(d.get('spider', ''))
        for s in d['sites']:
            if not isinstance(s, dict): continue
            c, why = classify(s, gspider)
            counts[c] += 1; by_file[rel][c] += 1
            if len(examples[c]) < 8:
                examples[c].append(f"{rel} :: {s.get('name','?')} api={str(s.get('api',''))[:45]} ext={str(s.get('ext',''))[:25]}")

OK = sum(v for k,v in counts.items() if k.startswith('OK'))
BLOCK = sum(v for k,v in counts.items() if k.startswith('BLOCK'))
total = OK + BLOCK
print(f'模式: {"含 fixContentPath 修复" if FIX_RELATIVE else "原始 API"}  base={BASE if FIX_RELATIVE else "-"}  Guard 规则={len(guard_apis)}')
print(f'总源数: {total}')
print(f'代码层可分发: {OK} ({OK*100//total}%)')
print(f'阻塞: {BLOCK} ({BLOCK*100//total}%)')
print('\n分类:')
for c, n in sorted(counts.items(), key=lambda kv: -kv[1]):
    print(f'  {c:<22} {n:>5}')
print('\n可解析示例:')
for c in sorted(k for k in counts if k.startswith('OK')):
    print(f'\n-- {c} ({counts[c]}) --')
    for e in examples[c][:3]: print('  ', e)
print('\n阻塞示例:')
for c in sorted(k for k in counts if k.startswith('BLOCK')):
    print(f'\n-- {c} ({counts[c]}) --')
    for e in examples[c][:3]: print('  ', e)
print('\n各配置文件（前 15）:')
for rel, cc in sorted(by_file.items(), key=lambda kv: -sum(kv[1].values()))[:15]:
    tot=sum(cc.values()); ok=sum(v for k,v in cc.items() if k.startswith('OK'))
    print(f'  {rel:<34} {ok:>4}/{tot:<4} {ok*100//tot:>3}%')
