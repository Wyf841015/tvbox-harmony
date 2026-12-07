#!/usr/bin/env python3
"""联网验证 Guard 规则：只有真能从站点抓到数据的规则才算有效

对每条规则：
  css 模式：GET site + home.url，用 lxml 检查
              item 选择器的 class 是否命中 >= MIN_ITEMS 个元素
              name/pic 选择器的 class 是否在页面里存在
  json 模式：按 category.url 构造请求（占位符填测试值），检查
              返回是 JSON、能按 item 路径取到数组、id/name 字段能取出非空

用法：
  python3 scripts/verify_guard_rules.py --file F.json            # 验证整个规则文件
  python3 scripts/verify_guard_rules.py --file F.json --out OK.json  # 只保留通过的
"""
import re, json, sys, argparse, time
from concurrent.futures import ThreadPoolExecutor, as_completed

import requests
from lxml import etree

UA = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36')
TIMEOUT = 12
MIN_ITEMS = 2


def class_names(sel: str):
    """从一个选择器里抠出所有 class 名（支持逗号多候选、后代、属性）"""
    return re.findall(r'\.([a-zA-Z_][\w-]*)', sel or '')


def fetch(url: str, headers=None):
    h = {'User-Agent': UA, 'Accept': '*/*'}
    if headers:
        h.update(headers)
    r = requests.get(url, headers=h, timeout=TIMEOUT, allow_redirects=True)
    return r


def classes_of(el):
    c = el.get('class')
    return c.split() if c else []


def count_class(root, cls: str) -> int:
    try:
        return len(root.xpath(
            "//*[contains(concat(' ', normalize-space(@class), ' '), ' %s ')]" % cls))
    except Exception:
        return 0


NAV_WORDS = re.compile(
    r'^(首页|主页|更多|全部|登录|注册|搜索|排行|榜单|电影|电视剧|综艺|动漫|'
    r'纪录片|解说|最近更新|我的|设置|下载|APP|客户端|关于|联系|版权|'
    r'home|login|search|more|all|movie|tv|anime|rank|about|contact)$', re.I)


def looks_like_video_items(root, cls: str):
    """检查这个 class 对应的元素是否真像「视频/内容条目列表」：
    每个条目要有链接，过半要有图片，链接要像详情页，标题要像片名。
    返回 (ok, hits, detail)"""
    try:
        els = [e for e in root.iter() if isinstance(e.tag, str) and cls in classes_of(e)]
    except Exception:
        return False, 0, '遍历失败'
    if len(els) < MIN_ITEMS:
        return False, len(els), f'只有 {len(els)} 个'
    with_link, with_img, good_title, detail_href = 0, 0, 0, 0
    for e in els:
        # 条目自身的 href 也要算（很多站点条目元素就是 <a href>）
        links = []
        if e.tag == 'a' and e.get('href'):
            links = [e]
        else:
            links = e.xpath('.//a[@href]')
        if links:
            with_link += 1
            href = links[0].get('href') or ''
            if re.search(r'(\d{2,}|/detail|/vod|/mv/|/video|/watch|/play)', href, re.I):
                detail_href += 1
        if e.xpath('.//img') or (e.get('data-src') or e.get('data-original')):
            with_img += 1
        # 标题候选：条目自身 title 属性 / 自身是 a 的文本 / 内层最长链接文本
        best = (e.get('title') or '').strip()
        if not best and e.tag == 'a':
            best = ''.join(e.itertext()).strip()
        for a in links:
            t = ''.join(a.itertext()).strip()
            if len(t) > len(best):
                best = t
        if 2 <= len(best) <= 60 and not NAV_WORDS.match(best.strip()):
            good_title += 1
    n = len(els)
    detail = f'{n} 条目: 链接 {with_link}, 图 {with_img}, 像片名 {good_title}, 详情链接 {detail_href}'
    if with_link < n * 0.8:
        return False, n, detail + ' → 链接覆盖不足'
    if with_img < n * 0.5:
        return False, n, detail + ' → 缺封面图（多半不是视频列表）'
    if good_title < n * 0.5:
        return False, n, detail + ' → 标题不像片名'
    if detail_href < n * 0.5:
        return False, n, detail + ' → 链接不像详情页'
    return True, n, detail


def verify_css(rule):
    """css 模式：抓真实页面，检查 item/name/pic 是否命中。首页无列表则改试分类页"""
    site = rule['site'].rstrip('/')
    home = rule.get('home') or {}
    # 列表页优先（条目结构在列表页最标准），首页兜底
    urls = []
    cat = (rule.get('category') or {}).get('url') or ''
    if cat:
        c = cat if cat.startswith('/') else '/' + cat
        c = c.replace('{id}', '1').replace('{pg}', '1').replace('{cateId}', '1')
        urls.append(site + c)
    urls.append(site + (home.get('url') or '/'))
    last = ''
    for url in urls:
        ok, msg = _verify_css_at(rule, url)
        if ok:
            return True, msg
        if not last:
            # 首页的结果最能代表规则本身（分类页 404 往往只是 URL 模板不对）
            last = msg
    return False, last


def _verify_css_at(rule, url):
    home = rule.get('home') or {}
    try:
        r = fetch(url)
    except requests.exceptions.RequestException as e:
        return False, f'网络错误 {type(e).__name__}'
    except Exception as e:
        return False, f'{type(e).__name__}'
    if r.status_code >= 400:
        return False, f'HTTP {r.status_code}'
    body = r.text or ''
    if len(body) < 1000:
        return False, f'内容过短({len(body)}B)'
    low = body.lower()
    if any(m in low for m in ('just a moment', 'cf-browser-verification',
                              'attention required', '访问验证', '人机验证')):
        return False, '站点有反爬验证'
    try:
        root = etree.HTML(body)
    except Exception as e:
        return False, f'HTML 解析失败 {e}'
    if root is None:
        return False, 'HTML 解析为空'

    item_sel = home.get('item') or ''
    item_cls = class_names(item_sel)
    if not item_cls:
        return False, 'item 选择器里没有 class'
    best = None
    for c in item_cls[:4]:
        ok, hits, detail = looks_like_video_items(root, c)
        if ok:
            best = (c, hits, detail)
            break
        if best is None or hits > best[1]:
            best = (c, hits, detail)
    if not best or not looks_like_video_items(root, best[0])[0]:
        return False, best[2] if best else 'item 无命中'

    name_cls = class_names((home.get('name') or {}).get('sel') or '')
    if not name_cls:
        return False, 'name 选择器里没有 class'
    name_hit = any(count_class(root, c) > 0 for c in name_cls[:4])
    if not name_hit:
        return False, f'name class {name_cls[:2]} 在页面里不存在'

    pic_cls = class_names((home.get('pic') or {}).get('sel') or '')
    pic_ok = True
    if pic_cls:
        pic_ok = any(count_class(root, c) > 0 for c in pic_cls[:3])
    return (True, best[2] if pic_ok else best[2] + ', pic 未命中')


def json_get(node, path: str):
    cur = node
    for part in [p for p in (path or '').split('.') if p]:
        m = re.match(r'^(\w+)\[\]$', part)
        if m:
            cur = cur.get(m.group(1)) if isinstance(cur, dict) else None
        elif isinstance(cur, dict):
            cur = cur.get(part)
        else:
            return None
        if cur is None:
            return None
    return cur


def verify_json(rule):
    site = rule['site'].rstrip('/')
    cat = (rule.get('category') or {}).get('url') or ''
    if not cat:
        return False, 'category.url 为空'
    url = (site + cat if cat.startswith('/') else cat)
    url = url.replace('{id}', '1').replace('{pg}', '1').replace('{wd}', '测试')
    try:
        r = fetch(url)
    except Exception as e:
        return False, f'请求失败 {type(e).__name__}'
    if r.status_code >= 400:
        return False, f'HTTP {r.status_code}'
    try:
        root = r.json()
    except Exception:
        return False, f'返回不是 JSON（{r.text[:40]!r}）'
    if not isinstance(root, (dict, list)):
        return False, 'JSON 根类型异常'
    home = rule.get('home') or {}
    item_path = home.get('item') or ''
    arr = json_get(root, item_path) if item_path else root
    if isinstance(arr, dict):
        for key in ('list', 'data', 'result', 'videos'):
            if isinstance(arr.get(key), list):
                arr = arr[key]
                break
    if not isinstance(arr, list) or len(arr) == 0:
        return False, f'取不到列表（item={item_path!r}）'
    first = arr[0]
    if not isinstance(first, dict):
        return False, '列表元素不是对象'
    id_sel = (home.get('id') or {}).get('sel') or ''
    name_sel = (home.get('name') or {}).get('sel') or ''
    got_id = json_get(first, id_sel)
    got_name = json_get(first, name_sel)
    if got_id is None:
        return False, f'id 字段 {id_sel!r} 取不到'
    if got_name is None:
        return False, f'name 字段 {name_sel!r} 取不到'
    return True, f'列表 {len(arr)} 条, id={str(got_id)[:16]!r}, name={str(got_name)[:20]!r}'


def verify(rule, retries: int = 2):
    """验证一条规则；网络类失败会重试（站点限流会让结果随机波动）"""
    mode = rule.get('mode') or 'css'
    last = ''
    for attempt in range(retries + 1):
        try:
            if mode == 'json':
                ok, msg = verify_json(rule)
            else:
                ok, msg = verify_css(rule)
        except requests.exceptions.Timeout:
            ok, msg = False, '超时'
        except requests.exceptions.RequestException as e:
            ok, msg = False, f'网络错误 {type(e).__name__}'
        except Exception as e:
            ok, msg = False, f'{type(e).__name__}: {e}'
        if ok:
            return True, msg
        last = msg
        # 只有网络/HTTP 类失败才重试；结构类失败（选择器不对）重试没意义
        if not re.search(r'(超时|网络错误|HTTP 4|HTTP 5|内容过短|ConnectionError|'
                         r'SSLError|Timeout|ChunkedEncoding)', msg):
            break
        if attempt < retries:
            time.sleep(1.0 + attempt)
    return False, last


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--file', required=True)
    ap.add_argument('--out', default='')
    ap.add_argument('--workers', type=int, default=6)
    args = ap.parse_args()

    env = json.load(open(args.file, encoding='utf-8'))
    rules = env.get('rules') or env.get('rules') or []
    if isinstance(env, list):
        rules = env
    print(f'验证 {len(rules)} 条规则（并发 {args.workers}）…\n')

    results = []
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        futs = {pool.submit(verify, r): r for r in rules}
        for f in as_completed(futs):
            r = futs[f]
            ok, msg = f.result()
            results.append((r, ok, msg))

    results.sort(key=lambda x: (not x[1], x[0]['key']))
    passed = [r for r, ok, _ in results if ok]
    for r, ok, msg in results:
        flag = '✅' if ok else '❌'
        mode = r.get('mode') or 'css'
        print(f"  {flag} [{mode:4s}] {r['key']:22s} {r['site'][:40]:42s} {msg}")

    print(f'\n通过 {len(passed)} / {len(results)}')
    if args.out:
        env2 = dict(env) if isinstance(env, dict) else {'version': 1, 'rules': rules}
        env2['rules'] = passed
        env2['name'] = (env2.get('name') or '') + '（联网验证通过）'
        with open(args.out, 'w', encoding='utf-8') as fp:
            json.dump(env2, fp, ensure_ascii=False, indent=2)
            fp.write('\n')
        print(f'已写出 {args.out}（{len(passed)} 条）')


if __name__ == '__main__':
    main()
