/**
 * JsonProbe —— JSON API 型源的探测
 *
 * 与 RuleProbe（HTML/CSS）互补。适用于：
 *   Bili      → api.bilibili.com/x/web-interface/wixxxx
 *   NewDouBan → frodo.douban.com/api/v2/movie/recommend
 *   Emby*     → /emby/Users/.../Items?ParentId=
 * 这类源返回 JSON，没有 CSS 选择器可探，只能按响应结构推字段路径。
 *
 * 探测思路：给定一份真实响应，找出「条目数组」，再对每个字段名打分，
 * 选出 id / 标题 / 封面 / 备注 的点号路径（支持嵌套，如 pic.normal）。
 */

/** 单个字段候选 */
interface JsonFieldCand {
  path: string;
  hit: number;
  avgLen: number;
  sample: string;
}

/** JSON 探测结果 */
export interface JsonProbeResult {
  ok: boolean;
  /** 条目数组路径，如 items 或 data.list */
  itemPath: string;
  /** 各字段的点号路径 */
  id: string;
  name: string;
  pic: string;
  remarks: string;
  /** 条目总数 */
  count: number;
  note: string;
}

function emptyJsonProbe(note: string): JsonProbeResult {
  return { ok: false, itemPath: '', id: '', name: '', pic: '', remarks: '', count: 0, note: note };
}

/** 把一个对象的所有标量字段摊平成 点号路径 → 值 的列表（最多两层，够用） */
function flattenScalars(obj: Record<string, Object>, prefix: string, out: Map<string, string>): void {
  const keys = Object.keys(obj);
  for (const k of keys) {
    const v = obj[k];
    const path = prefix.length === 0 ? k : prefix + '.' + k;
    if (v === null || v === undefined) continue;
    if (typeof v === 'string' || typeof v === 'number' || typeof v === 'boolean') {
      out.set(path, String(v));
    } else if (typeof v === 'object' && !Array.isArray(v) && prefix.length === 0) {
      // 只下钻一层，避免路径爆炸（douban 的 pic.normal / rating.value 正好一层）
      flattenScalars(v as Record<string, Object>, path, out);
    }
  }
}

/** 找出响应里最像「条目数组」的那个 */
function findItemArray(root: Record<string, Object>): string {
  const cands: string[] = [];
  const keys = Object.keys(root);
  for (const k of keys) {
    const v = root[k];
    if (Array.isArray(v)) {
      const arr = v as Object[];
      if (arr.length >= 3 && arr.length <= 5000 && typeof arr[0] === 'object' && arr[0] !== null) {
        cands.push(k);
      }
    } else if (v !== null && typeof v === 'object' && !Array.isArray(v)) {
      const sub = v as Record<string, Object>;
      for (const k2 of Object.keys(sub)) {
        const v2 = sub[k2];
        if (Array.isArray(v2)) {
          const arr2 = v2 as Object[];
          if (arr2.length >= 3 && arr2.length <= 5000 && typeof arr2[0] === 'object' && arr2[0] !== null) {
            cands.push(k + '.' + k2);
          }
        }
      }
    }
  }
  if (cands.length === 0) return '';
  // 优先常见名字
  const prefer: string[] = ['items', 'list', 'data', 'result', 'results', 'videos', 'Items', 'Subjects'];
  for (const p of prefer) {
    if (cands.indexOf(p) >= 0) return p;
    for (const c of cands) {
      if (c.endsWith('.' + p) || c === p) return c;
    }
  }
  return cands[0];
}

/** 按路径从对象取值 */
function getByPath(obj: Record<string, Object>, path: string): Object | null {
  let cur: Object | null = obj;
  for (const seg of path.split('.')) {
    if (cur === null || cur === undefined) return null;
    const rec = cur as Record<string, Object>;
    const nxt = rec[seg];
    if (nxt === undefined) return null;
    cur = nxt;
  }
  return cur;
}

/** 字段名打分：判断它更像 id / 标题 / 封面 / 备注 */
function scoreName(path: string): number {
  const low = path.toLowerCase();
  let sc = 0;
  if (low === 'title' || low === 'name' || low === 'vod_name') sc += 10;
  if (low.endsWith('.title') || low.endsWith('.name')) sc += 6;
  if (low.indexOf('vod_name') >= 0) sc += 8;
  if (low.indexOf('remark') >= 0 || low.indexOf('serial') >= 0) sc -= 6;
  if (low.indexOf('pic') >= 0 || low.indexOf('img') >= 0 || low.indexOf('cover') >= 0) sc -= 8;
  if (low.indexOf('url') >= 0 || low.indexOf('link') >= 0) sc -= 6;
  if (low.indexOf('desc') >= 0 || low.indexOf('content') >= 0 || low.indexOf('summary') >= 0) sc -= 5;
  if (low.indexOf('subtitle') >= 0) sc -= 4;
  return sc;
}

function scoreId(path: string): number {
  const low = path.toLowerCase();
  let sc = 0;
  if (low === 'id') sc += 10;
  if (low === 'aid' || low === 'bvid' || low === 'vod_id' || low === 'subject_id') sc += 9;
  if (low.endsWith('.id')) sc += 5;
  if (low.indexOf('id') >= 0) sc += 2;
  if (low.indexOf('name') >= 0 || low.indexOf('title') >= 0) sc -= 8;
  return sc;
}

function scorePic(path: string, sample: string): number {
  const low = path.toLowerCase();
  let sc = 0;
  if (low.indexOf('pic') >= 0 || low.indexOf('img') >= 0 || low.indexOf('cover') >= 0 ||
    low.indexOf('poster') >= 0 || low.indexOf('thumb') >= 0) sc += 8;
  if (sample.startsWith('http') && /\.(jpg|jpeg|png|webp|gif)/i.test(sample)) sc += 6;
  if (sample.startsWith('http://') || sample.startsWith('https://')) sc += 1;
  return sc;
}

function scoreRemark(path: string): number {
  const low = path.toLowerCase();
  let sc = 0;
  if (low.indexOf('remark') >= 0 || low.indexOf('serial') >= 0 || low.indexOf('note') >= 0) sc += 8;
  if (low.indexOf('subtitle') >= 0) sc += 6;
  if (low.indexOf('rating') >= 0) sc += 3;
  if (low.indexOf('episode') >= 0 || low.indexOf('update') >= 0) sc += 5;
  return sc;
}

/**
 * 主入口：给一份真实 JSON 响应文本，推出列表与字段路径。
 */
export function probeJson(body: string): JsonProbeResult {
  if (body.length < 20) return emptyJsonProbe('响应过短');
  let root: Object | null = null;
  try {
    root = JSON.parse(body) as Object;
  } catch (_e) {
    return emptyJsonProbe('不是合法 JSON');
  }
  if (root === null || Array.isArray(root)) return emptyJsonProbe('顶层不是对象');
  const rec = root as Record<string, Object>;
  const itemPath = findItemArray(rec);
  if (itemPath.length === 0) return emptyJsonProbe('没找到条目数组');

  const arr = getByPath(rec, itemPath);
  if (arr === null || !Array.isArray(arr)) return emptyJsonProbe('条目路径取不到数组');
  const items = arr as Object[];

  // 摊平每个条目的字段，累计统计
  const stat = new Map<string, JsonFieldCand>();
  let samples = 0;
  for (const it of items) {
    if (it === null || typeof it !== 'object') continue;
    if (samples >= 12) break;
    samples++;
    const flat = new Map<string, string>();
    flattenScalars(it as Record<string, Object>, '', flat);
    flat.forEach((v: string, k: string) => {
      const cur = stat.get(k);
      if (cur === undefined) {
        stat.set(k, { path: k, hit: 1, avgLen: v.length, sample: v.substring(0, 40) });
      } else {
        cur.hit++;
        cur.avgLen += v.length;
      }
    });
  }
  if (stat.size === 0) return emptyJsonProbe('条目里没有标量字段');

  const list: JsonFieldCand[] = [];
  stat.forEach((v: JsonFieldCand) => {
    // 至少在 60% 的样本里出现
    if (v.hit / samples < 0.6) return;
    v.avgLen = v.avgLen / v.hit;
    list.push(v);
  });
  if (list.length === 0) return emptyJsonProbe('没有稳定出现的字段');

  // 逐字段打分选最优
  let idPath = '';
  let idScore = -1e9;
  let namePath = '';
  let nameScore = -1e9;
  let picPath = '';
  let picScore = -1e9;
  let remPath = '';
  let remScore = -1e9;
  for (const c of list) {
    const si = scoreId(c.path);
    if (si > idScore) { idScore = si; idPath = c.path; }
    const sn = scoreName(c.path);
    if (sn > nameScore) { nameScore = sn; namePath = c.path; }
    const sp = scorePic(c.path, c.sample);
    if (sp > picScore) { picScore = sp; picPath = c.path; }
    const sr = scoreRemark(c.path);
    if (sr > remScore) { remScore = sr; remPath = c.path; }
  }
  // 打分太低就不要，避免瞎填
  if (idScore < 0) idPath = '';
  if (nameScore <= 0) namePath = '';
  if (picScore <= 0) picPath = '';
  if (remScore <= 0) remPath = '';

  return {
    ok: namePath.length > 0,
    itemPath: itemPath,
    id: idPath,
    name: namePath,
    pic: picPath,
    remarks: remPath,
    count: items.length,
    note: `${itemPath} / ${items.length} 条 / 字段 ${list.length} 个`
  };
}
