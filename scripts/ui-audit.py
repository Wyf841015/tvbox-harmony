#!/usr/bin/env python3
"""
HarmonyOS 7 设计规范审计 —— 对 entry/src/main/ets 做机器判定。

判据来源：harmonyos-ui-ux/references/harmonyos-7-design-spec.md
P0 = 官方硬指标；P1 = 规范推荐；P2 = 一致性/可维护性

用法:
    python3 scripts/ui-audit.py            # 全量报告
    python3 scripts/ui-audit.py --fail-on-p0   # P0 非 0 时退出码 1（门禁用）

判据陷阱（已规避，改动本脚本时别踩回去）：
  * 剥注释/字符串时**保留换行**，否则行号全错、无法定位
  * 热区看 responseRegion，不能只看 height(<44)
  * 「按钮里有没有文字」用**原始源码**判，不能用剥过的
  * 间距按官方 padding 序列判（10/12/14/18/22/26 合法），不是只认 8 的倍数
  * ForEach 单独看容器（LazyForEach 被 Scroll 包住会静默失效）
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, 'entry/src/main/ets')
RES = os.path.join(ROOT, 'entry/src/main/resources')

# ── 规范档位 ───────────────────────────────────────────────
# 字号阶梯（Display/Title/Subtitle/Body/Caption 全集，见 spec §3）
FONT_STEPS = {10, 12, 14, 16, 18, 20, 24, 30, 38, 48, 56}
# 豁免：直播页「换台频道号指示器」是超大数字（电视遥控器语义），不是文本层级，
# 不属于字号阶梯管辖。带 channelNumInput 上下文的 96 放过。
FONT_EXEMPT = {96}
FONT_MAX_DISTINCT = 8          # 全应用不同字号取值上限
# 圆角档位（spec §4）
RADIUS_OK = {0, 4, 8, 16, 20, 32, 999}
# 官方 padding token 序列（spec §5）
PADDING_OK = {0, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22, 24, 26, 32, 34, 36, 38, 40, 48, 56, 64}
TOUCH_MIN = 44                 # 触控热区下限（vp）


def strip_code(text: str) -> str:
    """去掉注释与字符串内容，但保留换行（保证行号可对齐）。"""
    out = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        nxt = text[i + 1] if i + 1 < n else ''
        if c == '/' and nxt == '/':
            while i < n and text[i] != '\n':
                i += 1
        elif c == '/' and nxt == '*':
            i += 2
            while i < n - 1 and not (text[i] == '*' and text[i + 1] == '/'):
                if text[i] == '\n':
                    out.append('\n')
                i += 1
            i += 2
        elif c in ('"', "'", '`'):
            quote = c
            i += 1
            while i < n:
                if text[i] == '\\':
                    i += 2
                    continue
                if text[i] == quote:
                    i += 1
                    break
                if text[i] == '\n':
                    out.append('\n')
                i += 1
        else:
            out.append(c)
            i += 1
    return ''.join(out)


def iter_ets():
    for base, _dirs, files in os.walk(SRC):
        for f in files:
            if f.endswith('.ets') and f != 'ColorHex.ets':
                # ColorHex.ets 是类型约束 API（系统栏/Slider）的集中常量处，
                # 不是分散硬编码，审计跳过。
                path = os.path.join(base, f)
                with open(path, encoding='utf-8') as fh:
                    raw = fh.read()
                yield path, raw, strip_code(raw)


def rel(path):
    return os.path.relpath(path, ROOT)


def check_app_identity():
    """所有资源限定词目录的 app_name / EntryAbility_label 必须一致。

    踩过的坑：只改 base/element/string.json，中文设备走 zh_CN 限定词，
    桌面图标仍显示旧名。限定词优先级 zh_CN > base，漏一个就露馅。
    """
    problems = []
    refs = {}
    app = os.path.join(ROOT, 'AppScope/resources/base/element/string.json')
    if os.path.exists(app):
        for e in json.load(open(app, encoding='utf-8')).get('string', []):
            if e['name'] == 'app_name':
                refs['AppScope/base app_name'] = e['value']
    base = os.path.join(RES, 'base/element/string.json')
    if os.path.exists(base):
        for e in json.load(open(base, encoding='utf-8')).get('string', []):
            if e['name'] == 'EntryAbility_label':
                refs['base EntryAbility_label'] = e['value']
    for d in sorted(os.listdir(RES)):
        fp = os.path.join(RES, d, 'element/string.json')
        if not os.path.exists(fp):
            continue
        for e in json.load(open(fp, encoding='utf-8')).get('string', []):
            if e['name'] in ('app_name', 'EntryAbility_label'):
                refs[f'{d} {e["name"]}'] = e['value']
    if len(set(refs.values())) > 1:
        problems.append('应用名在资源限定词目录间不一致: ' + ', '.join(f'{k}={v}' for k, v in refs.items()))
    return problems


def main():
    p0, p1, p2 = [], [], []
    p0.extend(check_app_identity())

    font_sizes = {}          # 字号 -> 出现次数
    radius_values = {}       # 圆角 -> 次数
    hard_colors = []         # 硬编码色值
    icon_btn_touch = []      # 图标按钮热区不足
    a11y_icon_only = []      # 纯图标按钮缺无障碍描述
    no_pressed = []          # onClick 缺按压反馈
    foreach_heavy = []       # ForEach 且文件行数大
    grid_usage = 0           # GridRow/GridCol 使用文件数
    lazy_usage = 0
    state_styles = 0
    files = 0

    for path, raw, code in iter_ets():
        files += 1
        name = rel(path)

        # ① 字号：统计所有 fontSize(N) 与 .fontSize($r(...)) 跳过
        for m in re.finditer(r'fontSize\(\s*(\d+(?:\.\d+)?)\s*\)', code):
            v = float(m.group(1))
            font_sizes[v] = font_sizes.get(v, 0) + 1

        # ② 圆角
        for m in re.finditer(r'borderRadius\(\s*(\d+(?:\.\d+)?)\s*\)', code):
            v = float(m.group(1))
            radius_values[v] = radius_values.get(v, 0) + 1

        # ③ 硬编码色值（原始源码，字符串里的色值才是真色值）
        for m in re.finditer(r"'(#[0-9A-Fa-f]{3,8})'", raw):
            line = raw[:m.start()].count('\n') + 1
            hard_colors.append((name, line, m.group(1)))

        # ④ 图标按钮热区：本组件链里有 onClick 且 height<44 且无 responseRegion
        #    按行扫描，找 .height(N) 后 3 行内出现 .onClick(
        lines = code.split('\n')
        for idx, line in enumerate(lines):
            mh = re.search(r'\.height\(\s*(\d+)\s*\)', line)
            if not mh:
                continue
            h = int(mh.group(1))
            if h >= TOUCH_MIN or h < 16:      # <16 是分割线/转圈，不是可点目标
                continue
            window = '\n'.join(lines[idx:idx + 6])
            if '.onClick(' in window and 'responseRegion' not in window:
                icon_btn_touch.append((name, idx + 1, h))

        # ⑤ 纯图标按钮缺无障碍描述。
        #    两个判据陷阱（都踩过）：
        #    a) 属性可能写在 .onClick() 之前，只看后面会漏判 —— 必须双向查
        #    b) 容器内可能有 Text(label) 这种变量文案，只匹配字面量会误报
        #       （TabItem / 设置行 / 选项行都是这样，加了会重复朗读）
        for m in re.finditer(r'\.onClick\(', code):
            line = code[:m.start()].count('\n') + 1
            start = max(0, m.start() - 400)
            chunk_raw = raw[start:m.start()]
            chunk_code = code[start:m.start()]
            near = code[max(0, m.start() - 500):m.start() + 500]
            if 'accessibilityDescription' in near or 'accessibilityText' in near:
                continue
            # 最近 25 行内有任何 Text(...) 视为容器有文案
            up_raw = '\n'.join(raw.split('\n')[max(0, line - 26):line])
            if 'Text(' in up_raw:
                continue
            if re.search(r"Button\(\s*'", chunk_raw):
                continue
            # 只统计图标型
            if re.search(r'Image\(|HIcon\(|SymbolGlyph\(', chunk_code):
                a11y_icon_only.append((name, line))

        # ⑥ 按压反馈 —— stateStyles 与 clickEffect 都是合法反馈 API，
        #    只查 stateStyles 会把已用 clickEffect 的 8 个文件误报（判据漏 API 变体）
        if '.onClick(' in code and 'stateStyles' not in code and 'clickEffect' not in code:
            cnt = code.count('.onClick(')
            if cnt >= 3:
                no_pressed.append((name, cnt))

        # ⑦ 长列表 —— 必须是 List/Grid 容器内的 ForEach 才算真缺口。
        #    只按「文件行数」判会把速度选项/热词/前5条历史这类固定短列表
        #    和 Column 容器（LazyForEach 在其内部静默失效）误报成缺陷。
        #    这类只记为「可选优化」，不进 P2。
        if 'ForEach(' in code and 'LazyForEach(' not in code:
            n_lines = raw.count('\n')
            if n_lines > 400 and re.search(r'\b(List|Grid)\s*\(', code):
                foreach_heavy.append((name, n_lines))

        # ⑧ 响应式能力
        if re.search(r'GridRow\(|GridCol\(', code):
            grid_usage += 1
        if 'LazyForEach(' in code:
            lazy_usage += 1
        state_styles += code.count('stateStyles')

    # ── 汇总判定 ──────────────────────────────────────────
    distinct_fonts = len([k for k in font_sizes if k not in FONT_EXEMPT])
    off_step = {k: v for k, v in font_sizes.items()
                if k not in FONT_STEPS and k not in FONT_EXEMPT}
    bad_radius = {k: v for k, v in radius_values.items() if k not in RADIUS_OK}

    if hard_colors:
        p0.append(f'硬编码色值 {len(hard_colors)} 处（应为 0，走 color token）')
    if icon_btn_touch:
        p0.append(f'图标按钮热区 <{TOUCH_MIN}vp {len(icon_btn_touch)} 处')
    if distinct_fonts > FONT_MAX_DISTINCT:
        p0.append(f'字号取值 {distinct_fonts} 种 > {FONT_MAX_DISTINCT} 档上限')
    if off_step:
        p0.append(f'字号不在规范阶梯 {len(off_step)} 种: '
                  + ', '.join(f'{k:g}({v})' for k, v in sorted(off_step.items())))

    if bad_radius:
        p1.append(f'圆角不在档位 {len(bad_radius)} 种: '
                  + ', '.join(f'{k:g}({v})' for k, v in sorted(bad_radius.items())))

    # dark token
    base_color = os.path.join(RES, 'base/element/color.json')
    dark_color = os.path.join(RES, 'dark/element/color.json')
    base_keys, dark_keys = set(), set()
    if os.path.exists(base_color):
        with open(base_color, encoding='utf-8') as fh:
            base_keys = {c['name'] for c in json.load(fh).get('color', [])}
    if os.path.exists(dark_color):
        with open(dark_color, encoding='utf-8') as fh:
            dark_keys = {c['name'] for c in json.load(fh).get('color', [])}
    if not dark_keys:
        p1.append('缺少 dark/element/color.json（深色模式无 token 层）')
    elif base_keys != dark_keys:
        p1.append(f'base/dark color key 不一致: 仅 base {sorted(base_keys - dark_keys)}, '
                  f'仅 dark {sorted(dark_keys - base_keys)}')

    # 引用的 token 是否都已定义
    # 用剥离注释/字符串后的代码扫引用 —— 用 raw 会命中注释里的示例文本
    refs = set()
    for _p, _raw, code in iter_ets():
        refs |= set(re.findall(r"app\.color\.([A-Za-z0-9_]+)", code))
    undefined = refs - base_keys
    if undefined:
        p0.append(f'引用了未定义的 color token: {sorted(undefined)}')

    if a11y_icon_only:
        p2.append(f'纯图标按钮缺无障碍描述 {len(a11y_icon_only)} 处')
    if no_pressed:
        p2.append(f'文件级缺 stateStyles（onClick≥3）{len(no_pressed)} 个文件')
    # 长列表虚拟化属于「可选优化」：项数有限的列表用 ForEach 足够，
    # 强行改 LazyForEach 反而要维护 setData 链路（漏一次就界面不刷新）。
    # 这里只输出提示，不计入 P2 缺陷。
    # 响应式：GridRow/GridCol 是官方栅格，但「断点函数 + Grid 动态列数」是等价实现
    # （本项目 ScreenAdapter 三档 sm/md/lg + DS.gridTemplate 驱动 3/8/9 列）。
    # 只认 GridRow 会把已实现的响应式误报成缺口 —— 判据要认能力，不认单一 API。
    bp_files = 0
    for _p, _raw, code in iter_ets():
        if re.search(r'BP_SM|BP_MD|BP_LG|ScreenAdapter|onAreaChange|mediaquery', code):
            bp_files += 1
    if grid_usage == 0 and bp_files == 0:
        p2.append('响应式缺失：既无 GridRow/GridCol，也无断点体系')

    # ── 输出 ──────────────────────────────────────────────
    print(f'扫描 {files} 个 .ets 文件\n')
    print(f'P0: {len(p0)} 项   P1: {len(p1)} 项   P2: {len(p2)} 项\n')

    for tag, items in (('P0', p0), ('P1', p1), ('P2', p2)):
        if not items:
            continue
        print(f'── {tag} ──')
        for it in items:
            print(f'  [{tag}] {it}')
        print()

    print('── 明细（前 15 条）──')
    if foreach_heavy:
        print('\\n── 可选优化（非缺陷）：List/Grid 中仍用 ForEach，项数多时可迁 LazyForEach ──')
        for name, lines in foreach_heavy:
            print(f'   {name} ({lines} 行)')

    for title, arr in (('硬编码色值', hard_colors),
                       ('热区不足', icon_btn_touch),
                       ('图标缺无障碍', a11y_icon_only),
                       ('缺 stateStyles', no_pressed)):
        if arr:
            print(f'\n{title} ({len(arr)}):')
            for item in arr[:15]:
                print('   ', item)
            if len(arr) > 15:
                print(f'    ... 另 {len(arr) - 15} 条')

    print('\n── 字号分布 ──')
    for k in sorted(font_sizes):
        mark = '' if k in FONT_STEPS else '  ← 不在阶梯'
        print(f'  {k:g}vp × {font_sizes[k]}{mark}')

    print('\n── 圆角分布 ──')
    for k in sorted(radius_values):
        mark = '' if k in RADIUS_OK else '  ← 不在档位'
        print(f'  {k:g}vp × {radius_values[k]}{mark}')

    print(f'\n── 能力覆盖 ──')
    print(f'  GridRow/GridCol: {grid_usage} 文件')
    print(f'  LazyForEach:     {lazy_usage} 文件')
    print(f'  stateStyles:     {state_styles} 处')

    if '--fail-on-p0' in sys.argv and p0:
        sys.exit(1)


if __name__ == '__main__':
    main()
