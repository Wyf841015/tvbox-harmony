#!/usr/bin/env python3
"""从解密后的 payload DEX 里批量提取所有 spider 的站点/URL 模板/选择器。

用法: python3 extract_guard_spiders.py <payload/classes.dex> <输出JSON>
"""
import sys, re, json
from loguru import logger
logger.remove()
from androguard.core.dex import DEX

SPIDER = 'Lcom/github/catvod/crawler/Spider;'
URL_RE = re.compile(r'https?://[a-zA-Z0-9\.\-_/:%?=&~\[\]@!$()+,;*]+')
TMPL_RE = re.compile(r'^/[\w\./\-{}]*$')


def main():
    dex_path, out_path = sys.argv[1], sys.argv[2]
    d = DEX(open(dex_path, 'rb').read())
    classes = {c.get_name(): c for c in d.get_classes()}

    # 解析父类链，找 Spider 的子类
    def is_spider(name, depth=0):
        c = classes.get(name)
        if c is None or depth > 12:
            return False
        sup = c.get_superclassname()
        if sup == SPIDER:
            return True
        return is_spider(sup, depth + 1)

    result = []
    for name, c in classes.items():
        if not is_spider(name):
            continue
        sites, tmpls, selectors, other = set(), set(), set(), set()
        for m in c.get_methods():
            code = m.get_code()
            if code is None:
                continue
            try:
                bf = code.get_bc()
            except Exception:
                continue
            for ins in bf.get_instructions():
                if not ins.get_name().startswith('const-string'):
                    continue
                out = ins.get_output()
                q = re.search(r'"([^"]*)"', out)
                if not q:
                    continue
                s = q.group(1)
                if not s:
                    continue
                if s.startswith('http'):
                    m2 = URL_RE.match(s)
                    sites.add(m2.group(0) if m2 else s)
                elif TMPL_RE.match(s) and len(s) > 2:
                    tmpls.add(s)
                elif s.startswith('.') or s.startswith('#') or '[href' in s or ' a' in s:
                    selectors.add(s)
                else:
                    other.add(s)
        # 站点域名归并
        domains = set()
        for u in sites:
            m3 = re.match(r'(https?://[^/]+)', u)
            if m3:
                domains.add(m3.group(1))
        result.append({
            'class': name[1:-1].replace('/', '.'),
            'domains': sorted(domains),
            'urls': sorted(sites),
            'templates': sorted(tmpls),
            'selectors': sorted(selectors),
            'strings': sorted(other)[:80],
        })

    result.sort(key=lambda x: x['class'])
    with open(out_path, 'w', encoding='utf-8') as f:
        json.dump(result, f, ensure_ascii=False, indent=2)

    print(f'spider 类数: {len(result)}')
    maccms = sum(1 for r in result if any('index.php/vod' in t or 'index.php/ajax' in t for t in r['templates']))
    print(f'其中 MacCMS 风格: {maccms}')
    with_site = sum(1 for r in result if r['domains'])
    print(f'能提取到站点域名的: {with_site}')
    print('\n--- 前 25 个 ---')
    for r in result[:25]:
        print(f"  {r['class'].split('.')[-1]:30s} {','.join(r['domains'])[:60]}")


if __name__ == '__main__':
    main()
