#!/usr/bin/env python3
"""HTML 驱动反推选择器：用真实页面结构生成 item/name/pic/remarks

为什么需要：从 Java 源码静态猜选择器的准确率只有 9%（23 条里 2 条能跑）。
源码里的选择器分散在多个混淆方法里、还有组合/备用分支，光看代码挑不出
「当前站点当前模板」正确的那一个。而真实 HTML 里列表结构是唯一确定的。

做法：
  1) 抓首页 HTML，统计所有 class 的出现次数与「内部结构」
  2) 候选条目容器 = 出现 >=3 次、每个都含 a[href]、且不是导航/头部/侧栏
  3) 打分：容器内 有图 + 有非空文本链接 + 数量适中 分最高
  4) 在最佳容器内部确定 name（最长的 a 文本）/ pic（img）/ remarks（短的文本）
  5) 产出可直接写进规则的选择器

用法（被 probe_and_build.py 调用，也可单独测）：
  python3 scripts/html_probe.py --site https://www.wogg.net
"""
import re, argparse, sys
from collections import Counter, defaultdict

import requests
from lxml import etree

UA = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36')
TIMEOUT = 12
PIC_ATTRS = 'data-original|data-src|data-echo|src'

# 明显不是列表容器的 class 关键字
NOT_ITEM = re.compile(
    r'(nav|menu|header|footer|sidebar|breadcrumb|banner|swiper|carousel|slider|'
    r'pagination|page-|pager|copyright|comment|footer|logo|search|login|user|'
    r'logo|btn|button|tab-|tab$|modal|popup|toast|alert|advert|adsby)', re.I)


def fetch(url, headers=None):
    h = {'User-Agent': UA, 'Accept': 'text/html,application/json,*/*'}
    if headers:
        h.update(headers)
    return requests.get(url, headers=h, timeout=TIMEOUT, allow_redirects=True)


def classes_of(el):
    c = el.get('class')
    return c.split() if c else []


def text_of(el):
    try:
        return ''.join(el.itertext()).strip()
    except Exception:
        return ''


def xpath_class(cls):
    return ("//*[contains(concat(' ', normalize-space(@class), ' '), ' %s ')]" % cls)


def looks_like_list(el, siblings):
    """这个元素像不像列表条目"""
    links = el.xpath('.//a[@href]')
    if not links:
        return False
    has_img = bool(el.xpath('.//img')) or bool(el.get('data-src'))
    txt = text_of(el)
    if len(txt) < 4:
        return False
    return True


def probe_selectors(html: str, verbose=False):
    """从 HTML 反推 (item, name, pic, remarks) 选择器；失败返回 None"""
    try:
        root = etree.HTML(html)
    except Exception:
        return None
    if root is None:
        return None

    # 1) 收集所有 class 的出现次数
    counts = Counter()
    for el in root.iter():
        if not isinstance(el.tag, str):
            continue
        for c in classes_of(el):
            counts[c] += 1

    cands = []
    for cls, cnt in counts.most_common(120):
        if cnt < 3 or cnt > 400:
            continue
        if NOT_ITEM.search(cls):
            continue
        els = [e for e in root.iter() if isinstance(e.tag, str) and cls in classes_of(e)]
        if len(els) < 3:
            continue
        # 每个元素都要像条目
        ok_els = [e for e in els if looks_like_list(e, els)]
        if len(ok_els) < max(3, int(len(els) * 0.6)):
            continue
        # 打分
        sample = ok_els[:6]
        with_img = sum(1 for e in sample if e.xpath('.//img') or e.get('data-src'))
        with_link = sum(1 for e in sample if e.xpath('.//a[@href]'))
        texts = [len(text_of(e)) for e in sample]
        avg_len = sum(texts) / max(1, len(texts))
        score = with_img * 3 + with_link * 2
        if 8 <= avg_len <= 400:
            score += 3
        if 4 <= cnt <= 80:
            score += 2
        cands.append((score, cls, len(ok_els), with_img, avg_len))

    if not cands:
        return None
    cands.sort(key=lambda x: -x[0])
    if verbose:
        print('  条目容器候选:')
        for s, c, n, im, al in cands[:6]:
            print(f'    score={s:3d} .{c:28s} n={n:3d} img={im} avgText={al:.0f}')
    _score, item_cls, _n, _im, _al = cands[0]

    els = [e for e in root.iter() if isinstance(e.tag, str) and item_cls in classes_of(e)]
    sample = els[:8]

    # 2) name：优先取条目内部 class 名带 title/name/subject 且文本像片名的那个，
    #    没有再用「最长的 a 文本」——后者常命中简介或容器，把整块内容当标题。
    name_cls = ''
    for e in sample:
        for el in e.iter():
            if el is e or not isinstance(el.tag, str):
                continue
            cs = [c for c in classes_of(el) if c != item_cls]
            if not cs:
                continue
            if not re.search(r'(title|name|subject|vod-title|video-title)',
                             ' '.join(cs), re.I):
                continue
            t = text_of(el)
            if 2 <= len(t) <= 40:
                name_cls = cs[0]
                break
        if name_cls:
            break
    if not name_cls:
        best_len = 0
        for e in sample:
            cands = []
            if e.tag == 'a' and e.get('href'):
                cands = [e]
            else:
                cands = e.xpath('.//a[@href]')
            for a in cands:
                t = text_of(a)
                if 2 <= len(t) <= 40 and len(t) > best_len:
                    best_len = len(t)
                    acs = classes_of(a)
                    if acs:
                        name_cls = acs[0]
                    else:
                        for p in a.iterancestors():
                            if p is e:
                                break
                            pcs = [c for c in classes_of(p) if c != item_cls]
                            if pcs:
                                name_cls = pcs[0]
                                break
            if name_cls:
                break

    # 3) pic：条目内第一个 img 的 class（或所在 div 的 class）
    pic_cls = ''
    for e in sample:
        imgs = e.xpath('.//img')
        if imgs:
            im = imgs[0]
            ics = classes_of(im)
            if ics:
                pic_cls = ics[0]
                break
            for p in im.iterancestors():
                if not isinstance(p.tag, str):
                    continue
                if p is e:
                    break
                pcs = [c for c in classes_of(p) if c != item_cls]
                if pcs:
                    pic_cls = pcs[0]
                    break
            if pic_cls:
                break

    # 4) remarks：条目内除 name 外较短的文本 class
    rem_cls = ''
    for e in sample:
        for el in e.iter():
            if not isinstance(el.tag, str):
                continue
            cs = [c for c in classes_of(el) if c not in (item_cls, name_cls, pic_cls)]
            if not cs:
                continue
            t = text_of(el)
            if 2 <= len(t) <= 24 and not re.search(r'(title|name)', ' '.join(cs), re.I):
                if re.search(r'(note|text|serial|remark|tag|badge|score|status|ep|update)',
                             ' '.join(cs), re.I):
                    rem_cls = cs[0]
                    break
        if rem_cls:
            break

    return {
        'item': '.' + item_cls,
        'name': ('.' + name_cls) if name_cls else 'a',
        'pic': ('.' + pic_cls) if pic_cls else 'img',
        'remarks': ('.' + rem_cls) if rem_cls else '',
        'count': len(els),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--site', required=True)
    ap.add_argument('--verbose', action='store_true')
    a = ap.parse_args()
    url = a.site.rstrip('/') + '/'
    r = fetch(url)
    print(f'HTTP {r.status_code}, {len(r.text)} 字节')
    s = probe_selectors(r.text, verbose=a.verbose)
    if not s:
        print('反推失败：找不到列表结构')
        return 1
    print(f"item    = {s['item']}  (命中 {s['count']} 个)")
    print(f"name    = {s['name']}")
    print(f"pic     = {s['pic']}")
    print(f"remarks = {s['remarks'] or '(无)'}")
    return 0


if __name__ == '__main__':
    sys.exit(main())
