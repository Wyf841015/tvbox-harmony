/**
 * RuleProbe —— 站点探测：从 DEX 抽出的候选选择器里，自动推出字段映射
 *
 * 输入：候选选择器集合（来自 DexStrings）+ 站点首页 HTML
 * 输出：列表项 / 标题 / 封面 / 备注 / id 各自该用哪个选择器
 *
 * 这不是靠猜：对每个候选选择器实际跑一遍 querySelectorAll，
 * 看命中数量、是否含链接、是否取得到真封面、文本像标题还是像备注。
 *
 * 四个必须踩过的坑（都是实测踩出来的）：
 *   1. 条目自身可能就是 <a href>（MacCMS 常见），不能只找后代 <a>
 *   2. 导航栏也有链接和文本，会盖过视频列表 → 必须要求"有图"
 *   3. 列表前面常放隐藏/模板节点，只取前 N 个会全是空壳 → 必须均匀采样
 *   4. 备注比标题长，"取最长文本"会选错 → 用关键词区分
 */
import { HtmlNode, parseHtml, querySelector, querySelectorAll, getAttr, nodeText } from '../utils/HtmlDom';

/** 单个候选选择器的统计 */
interface ProbeStat {
  sel: string;
  count: number;
  withA: number;
  withImg: number;
  withPic: number;
  withText: number;
}

/** 条目内部字段的统计 */
interface InnerStat {
  sel: string;
  hit: number;
  pic: number;
  avgLen: number;
  hrefId: number;
  sample: string;
}

/** 探测结果 */
export interface ProbeResult {
  ok: boolean;
  /** 列表项容器选择器 */
  item: string;
  /** 标题选择器（空串表示用条目自身文本） */
  name: string;
  /** 封面选择器 */
  pic: string;
  /** 备注选择器 */
  remarks: string;
  /** id 选择器（空串表示用条目自身的 href） */
  id: string;
  /** id 是否取自条目自身的 href */
  idFromSelf: boolean;
  /** 理由说明，便于人工排查 */
  note: string;
}

function emptyProbe(note: string): ProbeResult {
  return { ok: false, item: '', name: '', pic: '', remarks: '', id: '', idFromSelf: false, note: note };
}

/** 均匀采样，避开列表开头的隐藏/模板节点 */
function sampleNodes(nodes: HtmlNode[], want: number): HtmlNode[] {
  const out: HtmlNode[] = [];
  if (nodes.length === 0) return out;
  const step = Math.max(1, Math.floor(nodes.length / want));
  for (let i = 0; i < nodes.length && out.length < want; i += step) {
    out.push(nodes[i]);
  }
  return out;
}

/** 取节点上的第一个有效图片地址 */
function nodePic(n: HtmlNode): string {
  for (const at of ['data-original', 'data-src', 'data-echo', 'src']) {
    const v = getAttr(n, at);
    if (v.length > 0 && (v.startsWith('http') || v.startsWith('//'))) return v;
  }
  return '';
}

/** 备注特征词 */
function looksLikeRemark(s: string): boolean {
  if (s.length === 0) return false;
  const pats: string[] = ['更新至', '全集', '完结', 'HD', 'TS', 'TC', 'BD', '4K', '国语', '粤语', '中字', '抢先'];
  for (const p of pats) {
    if (s.indexOf(p) >= 0) return true;
  }
  // "第12集/期/话"
  if (s.indexOf('第') >= 0 && (s.indexOf('集') >= 0 || s.indexOf('期') >= 0 || s.indexOf('话') >= 0)) return true;
  return false;
}

/** 选择器名里是否带备注语义 */
function selSuggestsRemark(sel: string): boolean {
  const low = sel.toLowerCase();
  return low.indexOf('note') >= 0 || low.indexOf('serial') >= 0 ||
    low.indexOf('pic-text') >= 0 || low.indexOf('remark') >= 0 || low.indexOf('status') >= 0;
}

/**
 * 主入口：给定首页 HTML 与候选选择器，推出字段映射。
 * candidates 通常来自 DexStrings 的 selectors + urlTemplates。
 */
export function probeRule(html: string, candidates: string[]): ProbeResult {
  if (html.length < 200) return emptyProbe('HTML 过短');
  if (candidates.length === 0) return emptyProbe('无候选选择器');
  const root = parseHtml(html);

  // ── 第一轮：找出所有"像列表容器"的候选 ──
  const stats: ProbeStat[] = [];
  for (const sel of candidates) {
    let nodes: HtmlNode[] = [];
    try {
      nodes = querySelectorAll(root, sel);
    } catch (_e) {
      continue;
    }
    if (nodes.length < 5 || nodes.length > 2000) continue;
    const pick = sampleNodes(nodes, 16);
    if (pick.length === 0) continue;
    let withA = 0;
    let withImg = 0;
    let withPic = 0;
    let withText = 0;
    for (const n of pick) {
      // 条目自身可能就是 <a href>
      const selfIsA: boolean = n.tag === 'a' && getAttr(n, 'href').length > 0;
      const a: HtmlNode | null = selfIsA ? n : querySelector(n, 'a[href]');
      const img: HtmlNode | null = querySelector(n, 'img');
      if (a !== null) withA++;
      if (img !== null) {
        withImg++;
        if (nodePic(img).length > 0) withPic++;
      }
      if (nodeText(n).trim().length > 0) withText++;
    }
    const scale = nodes.length / pick.length;
    stats.push({
      sel: sel,
      count: nodes.length,
      withA: withA * scale,
      withImg: withImg * scale,
      withPic: withPic * scale,
      withText: withText * scale
    });
  }

  // 列表容器：数量适中 + 每个条目都有链接或图
  // 注意不能要求 withText 高（纯图卡片没有文本），也不能只看 withA（导航栏会胜出）
  const listCand: ProbeStat[] = [];
  for (const s of stats) {
    if ((s.withA + s.withImg) / s.count > 0.8) listCand.push(s);
  }
  if (listCand.length === 0) return emptyProbe('没有候选能作为列表容器');

  listCand.sort((a: ProbeStat, b: ProbeStat) => {
    const pa = a.withPic / a.count;
    const pb = b.withPic / b.count;
    if (Math.abs(pb - pa) > 0.2) return pb > pa ? 1 : -1;
    return b.count - a.count;
  });
  const itemStat = listCand[0];
  const allItems = querySelectorAll(root, itemStat.sel);
  const items = sampleNodes(allItems, 10);
  if (items.length === 0) return emptyProbe('列表容器无条目');

  // ── 第二轮：在条目内部推断各字段 ──
  const inner: InnerStat[] = [];
  for (const sel of candidates) {
    if (sel === itemStat.sel) continue;
    let hit = 0;
    let pic = 0;
    let lenSum = 0;
    let hrefId = 0;
    let sample = '';
    for (const it of items) {
      let n: HtmlNode | null = null;
      try {
        n = querySelector(it, sel);
      } catch (_e) {
        n = null;
      }
      if (n === null) continue;
      hit++;
      const p = nodePic(n);
      if (p.length > 0) pic++;
      const t = nodeText(n).trim();
      lenSum += t.length;
      if (sample.length === 0 && t.length > 0) sample = t.substring(0, 40);
      const h = getAttr(n, 'href');
      if (h.length > 0 && /\/\d+/.test(h)) hrefId++;
    }
    if (hit / items.length < 0.6) continue;
    inner.push({ sel: sel, hit: hit, pic: pic, avgLen: lenSum / Math.max(hit, 1), hrefId: hrefId, sample: sample });
  }
  if (inner.length === 0) return emptyProbe('条目内部未匹配到任何字段候选');

  // 封面：取到真图片比例最高的
  const picCand: InnerStat[] = [];
  for (const x of inner) {
    if (x.pic / x.hit > 0.6) picCand.push(x);
  }
  picCand.sort((a: InnerStat, b: InnerStat) => b.pic - a.pic);
  const picSel = picCand.length > 0 ? picCand[0].sel : '';

  // 文本类候选（排除封面）
  const textCand: InnerStat[] = [];
  for (const x of inner) {
    if (x.sel === picSel) continue;
    if (x.avgLen > 0.5 && x.avgLen < 80) textCand.push(x);
  }

  // 备注：选择器名带 note/serial，或样本文本像备注，或偏长
  let remarkSel = '';
  let bestRemarkScore = -1;
  for (const x of textCand) {
    let sc = 0;
    if (selSuggestsRemark(x.sel)) sc += 3;
    if (looksLikeRemark(x.sample)) sc += 2;
    if (x.avgLen > 12) sc += 1;
    if (sc > bestRemarkScore) {
      bestRemarkScore = sc;
      remarkSel = x.sel;
    }
  }

  // 标题：排除备注，优先"干净"的（不含数字串、较短）
  let nameSel = '';
  let bestNameScore = -1e9;
  for (const x of textCand) {
    if (x.sel === remarkSel) continue;
    if (selSuggestsRemark(x.sel) && !looksLikeRemark(x.sample)) {
      // 名字里带 note 但内容不像备注，降权
    }
    let sc = 0;
    if (looksLikeRemark(x.sample)) sc -= 5;
    if (selSuggestsRemark(x.sel)) sc -= 3;
    // 标题一般不含很多数字
    let digits = 0;
    for (let i = 0; i < x.sample.length; i++) {
      const c = x.sample.charCodeAt(i);
      if (c >= 48 && c <= 57) digits++;
    }
    if (x.sample.length > 0) sc -= (digits / x.sample.length) * 10;
    sc -= x.avgLen * 0.05; // 同样条件下取短的
    if (sc > bestNameScore) {
      bestNameScore = sc;
      nameSel = x.sel;
    }
  }

  // id：条目自身是 <a href> 时用自身，否则找内部带数字链接的
  let idFromSelf = false;
  let idSel = '';
  let allSelfLink = items.length > 0;
  for (const it of items) {
    if (!(it.tag === 'a' && getAttr(it, 'href').length > 0)) {
      allSelfLink = false;
      break;
    }
  }
  if (allSelfLink) {
    idFromSelf = true;
  } else {
    let bestHref = -1;
    for (const x of inner) {
      if (x.hrefId / x.hit > 0.8 && x.hrefId > bestHref) {
        bestHref = x.hrefId;
        idSel = x.sel;
      }
    }
  }

  const note = `容器 ${itemStat.count} 条 / 内部候选 ${inner.length} 个 / 封面 ${picSel === '' ? '无' : picSel}`;
  return {
    ok: true,
    item: itemStat.sel,
    name: nameSel,
    pic: picSel,
    remarks: remarkSel,
    id: idSel,
    idFromSelf: idFromSelf,
    note: note
  };
}
