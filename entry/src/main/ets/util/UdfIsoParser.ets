/**
 * UdfIsoParser — UDF/ISO 蓝光原盘解析（按 HTTP Range 按需读取，供 PanBoostProxy 使用）。
 *
 * 背景：夸克/UC 网盘中常见 `4KHQ..._webdl.iso` 蓝光原盘镜像，本质是 UDF 文件系统的
 * ISO（BEA01/NSR03/TEA01 + LBA256 AVDP），而非裸 MPEG-TS/MKV。mpv/FFmpeg 直接打开
 * 会把整盘当 MPEG-PS/TS 扫描，最终报 "Failed to initialize a decoder for codec ''"。
 *
 * 解析链（ECMA-167 / OSTA UDF，全小端）：
 *   AVDP(LBA256) -> Main Volume Descriptor Sequence -> Partition Descriptor / Logical Volume
 *   Descriptor -> 分区映射（含 UDF 2.50 元数据分区）-> File Set Descriptor -> Root ICB
 *   -> 目录 FID -> File Entry / Extended File Entry -> Allocation Descriptors -> 物理 Extent
 *
 * 关键兼容点：tsMuxer 生成的 `BDMV/STREAM/*.m2ts` 其 ICB FileType 为 0xF9(249)
 * （实现自定义值），并不等于标准 FILE_TYPE_FILE(5)，但其余字段与分配描述符完全合法。
 *
 * 本模块只读取元数据与极少量探测数据，不加载整盘；返回主视频轨道的物理 extent 列表，
 * 由 PanBoostProxy 做虚拟 TS 地址 <-> 物理 M2TS 地址的转换与 4 字节时间戳剥离。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0001;
const TAG: string = 'UdfIsoParser';
const SECTOR: number = 2048;
const MAX_SECTORS: number = 1024;
const MAX_DIRS: number = 256;
const MAX_FILES: number = 512;
const MAX_EXTS: number = 64;

const TAG_ANCHOR: number = 2;
const TAG_PARTITION: number = 5;
const TAG_LOGICAL_VOLUME: number = 6;
const TAG_TERMINATING: number = 8;
const TAG_FILE_SET: number = 256;
const TAG_FILE_IDENTIFIER: number = 257;
const TAG_FILE_ENTRY: number = 261;
const TAG_EXTENDED_FILE_ENTRY: number = 266;

const FILE_TYPE_DIRECTORY: number = 4;
const FILE_TYPE_FILE: number = 5;
const FILE_TYPE_TSMUXER: number = 249;
const FILE_TYPE_METADATA: number = 250;
const FILE_TYPE_METADATA_MIRROR: number = 251;

const FID_PARENT: number = 1 << 3;
const AD_SHORT: number = 0;
const AD_LONG: number = 1;
const AD_EXTENDED: number = 2;
const AD_IN_ICB: number = 3;
const EXTENT_CONTINUATION: number = 3;

export type RangeFetcher = (start: number, end: number) => Promise<Uint8Array>;

export interface UdfExtent {
  /** 镜像中的物理字节偏移 */
  offset: number;
  /** 字节长度 */
  length: number;
}

export interface UdfTrack {
  path: string;
  /** 轨道在 ISO 内的原始字节数 */
  size: number;
  /** 对外暴露的虚拟字节数（M2TS 去 4 字节时间戳后） */
  virtualSize: number;
  /** 192 = M2TS(4B 头 + 188B TS)，188 = 裸 TS，0 = 其他 */
  packetSize: number;
  /** 物理 extent 列表 */
  extents: UdfExtent[];
}

interface UdfMetaRun {
  vStart: number;
  length: number;
  phys: number;
}

interface UdfMap {
  kind: number; // 0=physical, 1=metadata, 2=unreadable
  start: number;
  number: number;
  runs: UdfMetaRun[];
}

interface UdfRecExtent {
  kind: number;
  length: number;
  lbn: number;
  part: number;
}

interface UdfLayout {
  runs: UdfExtent[];
  size: number;
}

interface UdfDirEntry {
  path: string;
  lbn: number;
  part: number;
  isDir: boolean;
}

interface UdfCandidate {
  path: string;
  size: number;
  extents: UdfExtent[];
}

interface UdfMetadataMap {
  idx: number;
  physNum: number;
  files: number[];
}

function u16(d: Uint8Array, o: number): number {
  if (o < 0 || o + 2 > d.length) return 0;
  return d[o] | (d[o + 1] << 8);
}

function u32(d: Uint8Array, o: number): number {
  if (o < 0 || o + 4 > d.length) return 0;
  return (d[o] | (d[o + 1] << 8) | (d[o + 2] << 16) | (d[o + 3] << 24)) >>> 0;
}

function u64(d: Uint8Array, o: number): number {
  if (o < 0 || o + 8 > d.length) return 0;
  return u32(d, o) + u32(d, o + 4) * 4294967296;
}

function decodeName(raw: Uint8Array): string {
  if (raw.length === 0) return '';
  let out: string = '';
  if (raw[0] === 8) {
    for (let i: number = 1; i < raw.length; i++) out += String.fromCharCode(raw[i]);
    return out;
  }
  if (raw[0] === 16) {
    for (let i: number = 1; i + 1 < raw.length; i += 2) {
      out += String.fromCharCode((raw[i] << 8) | raw[i + 1]);
    }
    return out;
  }
  for (let i: number = 0; i < raw.length; i++) out += String.fromCharCode(raw[i]);
  return out;
}

function matchAscii(d: Uint8Array, o: number, text: string): boolean {
  if (o < 0 || o + text.length > d.length) return false;
  for (let i: number = 0; i < text.length; i++) {
    if (d[o + i] !== text.charCodeAt(i)) return false;
  }
  return true;
}

/** 通过开头 64KiB 识别 UDF 桥/纯 UDF 镜像（BEA01/NSR03/TEA01 位于 LBA16/17/18） */
export function isUdfIsoHead(head: Uint8Array): boolean {
  const id = (lba: number, text: string): boolean =>
    matchAscii(head, lba * SECTOR, text) || matchAscii(head, lba * SECTOR + 1, text);
  return id(16, 'BEA01') && id(17, 'NSR03') && id(18, 'TEA01');
}

class SectorReader {
  private cache: Map<number, Uint8Array> = new Map<number, Uint8Array>();
  private fetch: RangeFetcher;
  private head: Uint8Array;

  constructor(fetch: RangeFetcher, head: Uint8Array) {
    this.fetch = fetch;
    this.head = head;
  }

  async read(off: number, len: number): Promise<Uint8Array> {
    if (len <= 0 || off < 0) return new Uint8Array(0);
    if (off + len <= this.head.length) return this.head.subarray(off, off + len);
    const out: Uint8Array = new Uint8Array(len);
    let pos: number = 0;
    while (pos < len) {
      const abs: number = off + pos;
      const lba: number = Math.floor(abs / SECTOR);
      const inSec: number = abs - lba * SECTOR;
      let sec: Uint8Array | undefined = this.cache.get(lba);
      if (sec === undefined) {
        const start: number = lba * SECTOR;
        sec = await this.fetch(start, start + SECTOR - 1);
        if (sec.length < SECTOR) {
          const padded: Uint8Array = new Uint8Array(SECTOR);
          padded.set(sec, 0);
          sec = padded;
        }
        if (this.cache.size < MAX_SECTORS) this.cache.set(lba, sec);
      }
      const take: number = Math.min(SECTOR - inSec, len - pos);
      out.set(sec.subarray(inSec, inSec + take), pos);
      pos += take;
    }
    return out;
  }
}

class UdfVolume {
  blockSize: number = SECTOR;
  maps: UdfMap[] = [];
  fsdLbn: number = 0;
  fsdPart: number = 0;
  private reader: SectorReader;
  private total: number;

  constructor(reader: SectorReader, total: number) {
    this.reader = reader;
    this.total = total;
  }

  async init(): Promise<boolean> {
    const sectors: number = Math.floor(this.total / SECTOR);
    let anchor: number = -1;
    for (const s of [256, sectors - 1, sectors - 257]) {
      if (s < 0) continue;
      const d: Uint8Array = await this.reader.read(s * SECTOR, 24);
      if (u16(d, 0) === TAG_ANCHOR) {
        anchor = s;
        break;
      }
    }
    if (anchor < 0) return false;
    const ad: Uint8Array = await this.reader.read(anchor * SECTOR, 24);
    const mvdsLen: number = u32(ad, 16);
    const mvdsLoc: number = u32(ad, 20);
    const partitions: Map<number, number> = new Map<number, number>();
    let lvdOff: number = -1;
    const limit: number = Math.min(Math.floor(mvdsLen / SECTOR), sectors, 64);
    for (let i: number = 0; i < limit; i++) {
      const o: number = (mvdsLoc + i) * SECTOR;
      const d: Uint8Array = await this.reader.read(o, 192);
      const tag: number = u16(d, 0);
      if (tag === TAG_PARTITION) {
        partitions.set(u16(d, 22), u32(d, 188));
      } else if (tag === TAG_LOGICAL_VOLUME) {
        lvdOff = o;
      } else if (tag === TAG_TERMINATING) {
        break;
      }
    }
    if (lvdOff < 0 || partitions.size === 0) return false;
    const d: Uint8Array = await this.reader.read(lvdOff, 440 + 64 * 256);
    this.blockSize = u32(d, 212);
    if (this.blockSize === 0 || this.blockSize > 65536) return false;
    this.fsdLbn = u32(d, 248 + 4);
    this.fsdPart = u16(d, 248 + 8);
    const mapCount: number = u32(d, 268);
    const metadata: UdfMetadataMap[] = [];
    let at: number = 440;
    for (let i: number = 0; i < Math.min(mapCount, 64); i++) {
      const kind: number = at < d.length ? d[at] : 0;
      const mlen: number = at + 1 < d.length ? d[at + 1] : 0;
      if (mlen === 0 || at + mlen > d.length) break;
      const m: Uint8Array = d.subarray(at, at + mlen);
      if (kind === 1) {
        const num: number = u16(m, 4);
        const start: number = partitions.get(num) ?? 0;
        this.maps.push({ kind: 0, start: start * SECTOR, number: num, runs: [] });
      } else if (kind === 2 && matchAscii(m, 5, '*UDF Metadata Partition')) {
        const md: UdfMetadataMap = {
          idx: this.maps.length,
          physNum: u16(m, 38),
          files: [u32(m, 40), u32(m, 44)]
        };
        metadata.push(md);
        this.maps.push({ kind: 2, start: 0, number: 0, runs: [] });
      } else {
        this.maps.push({ kind: 2, start: 0, number: 0, runs: [] });
      }
      at += mlen;
    }
    for (const item of metadata) {
      const physIdx: number = this.maps.findIndex(
        (mp: UdfMap): boolean => mp.kind === 0 && mp.number === item.physNum);
      if (physIdx >= 0) {
        const runs: UdfMetaRun[] = await this.metadataRuns(physIdx, item.files);
        this.maps[item.idx] = { kind: 1, start: 0, number: 0, runs: runs };
      }
    }
    return true;
  }

  async at(lbn: number, part: number): Promise<number> {
    const runs: UdfExtent[] = await this.locate(lbn, part, 1);
    return runs.length > 0 ? runs[0].offset : -1;
  }

  async locate(lbn: number, part: number, length: number): Promise<UdfExtent[]> {
    if (part < 0 || part >= this.maps.length) return [];
    const mp: UdfMap = this.maps[part];
    const off: number = lbn * this.blockSize;
    if (mp.kind === 0) return [{ offset: mp.start + off, length: length }];
    if (mp.kind === 1) {
      const out: UdfExtent[] = [];
      let pos: number = off;
      const end: number = off + length;
      for (const r of mp.runs) {
        if (r.vStart + r.length <= pos) continue;
        if (r.vStart >= end) break;
        const skip: number = Math.max(0, pos - r.vStart);
        const take: number = Math.min(r.length - skip, end - pos);
        out.push({ offset: r.phys + skip, length: take });
        pos += take;
        if (pos >= end) break;
      }
      return out;
    }
    return [];
  }

  private async metadataRuns(physIdx: number, files: number[]): Promise<UdfMetaRun[]> {
    const wantTypes: number[] = [FILE_TYPE_METADATA, FILE_TYPE_METADATA_MIRROR];
    for (let i: number = 0; i < files.length; i++) {
      const fe: number = await this.at(files[i], physIdx);
      if (fe < 0) continue;
      const head: Uint8Array = await this.reader.read(fe, 216);
      if (head[27] !== wantTypes[i]) continue;
      const lay: UdfLayout | null = await this.layout(fe, physIdx, head, wantTypes[i]);
      if (lay === null || lay.runs.length === 0) continue;
      const out: UdfMetaRun[] = [];
      let start: number = 0;
      for (const r of lay.runs) {
        if (r.offset < 0) continue;
        out.push({ vStart: start, length: r.length, phys: r.offset });
        start += r.length;
      }
      return out;
    }
    return [];
  }

  private async extentsOf(part: number, adKind: number,
    adArea: number, adLen: number): Promise<UdfRecExtent[]> {
    const size: number = adKind === AD_SHORT ? 8 : (adKind === AD_LONG ? 16 : 0);
    if (size === 0 || adArea < 0 || adLen <= 0) return [];
    const out: UdfRecExtent[] = [];
    let area: number = adArea;
    let length: number = Math.min(adLen, MAX_EXTS * size * 4);
    const seen: Set<number> = new Set<number>();
    while (length > 0 && !seen.has(area)) {
      seen.add(area);
      const span: number = Math.min(length, 64 * 1024);
      const ads: Uint8Array = await this.reader.read(area, span);
      let consumed: number = 0;
      let nxt: UdfRecExtent | null = null;
      while (consumed + size <= ads.length) {
        const rawLen: number = u32(ads, consumed);
        const kind: number = rawLen >>> 30;
        const len: number = rawLen & 0x3FFFFFFF;
        const lbn: number = u32(ads, consumed + 4);
        const p: number = adKind === AD_LONG ? u16(ads, consumed + 8) : part;
        consumed += size;
        if (kind === EXTENT_CONTINUATION) {
          nxt = { kind: kind, length: len, lbn: lbn, part: p };
          break;
        }
        if (len > 0) out.push({ kind: kind, length: len, lbn: lbn, part: p });
      }
      if (nxt === null) break;
      const off: number = await this.at(nxt.lbn, nxt.part);
      if (off < 0) break;
      area = off + 24;
      length = nxt.length - 24;
    }
    return out;
  }

  private async layout(fe: number, part: number, head: Uint8Array,
    wantType: number): Promise<UdfLayout | null> {
    const tag: number = u16(head, 0);
    if (tag !== TAG_FILE_ENTRY && tag !== TAG_EXTENDED_FILE_ENTRY) return null;
    if (head[27] !== wantType && !(wantType === FILE_TYPE_FILE && head[27] === FILE_TYPE_TSMUXER)) {
      return null;
    }
    const infoLen: number = u64(head, 56);
    const adKind: number = u16(head, 16 + 18) & 7;
    if (adKind === AD_EXTENDED) return null;
    const extended: boolean = tag === TAG_EXTENDED_FILE_ENTRY;
    const base: number = extended ? 208 : 168;
    const eaLen: number = u32(head, base);
    const adLen: number = u32(head, base + 4);
    const adArea: number = fe + base + 8 + eaLen;
    if (adKind === AD_IN_ICB) {
      const n: number = Math.min(adLen, infoLen);
      return { runs: [{ offset: adArea, length: n }], size: n };
    }
    const exts: UdfRecExtent[] = await this.extentsOf(part, adKind, adArea, adLen);
    const runs: UdfExtent[] = [];
    let size: number = 0;
    for (const e of exts) {
      if (size >= infoLen) break;
      const want: number = Math.min(e.length, infoLen - size);
      if (e.kind === 0) {
        const pieces: UdfExtent[] = await this.locate(e.lbn, e.part, want);
        if (pieces.length === 0) return null;
        for (const r of pieces) {
          runs.push(r);
          size += r.length;
        }
      } else {
        runs.push({ offset: -1, length: want });
        size += want;
      }
    }
    return { runs: runs, size: size };
  }

  async readDirLayout(icbLbn: number, icbPart: number): Promise<Uint8Array | null> {
    const fe: number = await this.at(icbLbn, icbPart);
    if (fe < 0) return null;
    const head: Uint8Array = await this.reader.read(fe, 216);
    const lay: UdfLayout | null = await this.layout(fe, icbPart, head, FILE_TYPE_DIRECTORY);
    if (lay === null) return null;
    const parts: Uint8Array[] = [];
    let total: number = 0;
    for (const r of lay.runs) {
      if (r.offset < 0 || total + r.length > 8 * 1024 * 1024) return null;
      parts.push(await this.reader.read(r.offset, r.length));
      total += r.length;
    }
    const out: Uint8Array = new Uint8Array(total);
    let pos: number = 0;
    for (const p of parts) {
      out.set(p, pos);
      pos += p.length;
    }
    return out;
  }

  async fileLayout(lbn: number, part: number): Promise<UdfLayout | null> {
    const fe: number = await this.at(lbn, part);
    if (fe < 0) return null;
    const head: Uint8Array = await this.reader.read(fe, 216);
    return this.layout(fe, part, head, FILE_TYPE_FILE);
  }
}

function readFids(body: Uint8Array, parent: string): UdfDirEntry[] {
  const out: UdfDirEntry[] = [];
  let p: number = 0;
  while (p + 38 <= body.length) {
    if (u16(body, p) !== TAG_FILE_IDENTIFIER) break;
    const chars: number = body[p + 18];
    const nameLen: number = body[p + 19];
    const lbn: number = u32(body, p + 24);
    const part: number = u16(body, p + 28);
    const implLen: number = u16(body, p + 36);
    const nameAt: number = p + 38 + implLen;
    const total: number = implLen + 38 + nameLen;
    if ((chars & FID_PARENT) === 0 && nameLen > 0 && nameAt + nameLen <= body.length) {
      const name: string = decodeName(body.subarray(nameAt, nameAt + nameLen));
      const path: string = parent.length > 0 ? parent + '/' + name : name;
      out.push({ path: path, lbn: lbn, part: part, isDir: (chars & 2) !== 0 });
    }
    const step: number = Math.ceil(total / 4) * 4;
    if (step <= 0) break;
    p += step;
  }
  return out;
}

function isVideoCandidate(path: string, size: number): boolean {
  const lower: string = path.toLowerCase();
  if (lower.endsWith('.m2ts') || lower.endsWith('.mts') || lower.endsWith('.mkv')
    || lower.endsWith('.mp4') || lower.endsWith('.ts') || lower.endsWith('.vob')
    || lower.endsWith('.avi') || lower.endsWith('.iso')) return true;
  return size > 100 * 1024 * 1024;
}

/**
 * 解析 ISO 并挑选体积最大的视频轨道，返回物理 extent 与对外虚拟大小。
 * head 需至少包含前 1MiB（元数据分区、FSD、根目录与目录 FID 均在此范围内）。
 */
export async function parseUdfIsoTrack(fetch: RangeFetcher, total: number,
  head: Uint8Array): Promise<UdfTrack | null> {
  if (!isUdfIsoHead(head)) return null;
  const reader: SectorReader = new SectorReader(fetch, head);
  const vol: UdfVolume = new UdfVolume(reader, total);
  try {
    if (!(await vol.init())) {
      hilog.warn(DOMAIN, TAG, 'volume init failed');
      return null;
    }
    const fsdOff: number = await vol.at(vol.fsdLbn, vol.fsdPart);
    if (fsdOff < 0) return null;
    const fsd: Uint8Array = await reader.read(fsdOff, 410);
    if (u16(fsd, 0) !== TAG_FILE_SET) {
      hilog.warn(DOMAIN, TAG, 'bad file set descriptor tag=%{public}d', u16(fsd, 0));
      return null;
    }
    const queue: UdfDirEntry[] = [{
      path: '', lbn: u32(fsd, 400 + 4), part: u16(fsd, 400 + 8), isDir: true
    }];
    const seen: Set<string> = new Set<string>();
    const candidates: UdfCandidate[] = [];
    let dirs: number = 0;
    while (queue.length > 0 && dirs < MAX_DIRS && candidates.length < MAX_FILES) {
      const dir: UdfDirEntry = queue.pop() as UdfDirEntry;
      const key: string = String(dir.lbn) + ':' + String(dir.part);
      if (seen.has(key)) continue;
      seen.add(key);
      dirs++;
      const body: Uint8Array | null = await vol.readDirLayout(dir.lbn, dir.part);
      if (body === null) continue;
      for (const child of readFids(body, dir.path)) {
        if (child.isDir) {
          queue.push(child);
          continue;
        }
        const lay: UdfLayout | null = await vol.fileLayout(child.lbn, child.part);
        if (lay === null || lay.size <= 0) continue;
        if (!isVideoCandidate(child.path, lay.size)) continue;
        candidates.push({ path: child.path, size: lay.size, extents: lay.runs });
      }
    }
    if (candidates.length === 0) {
      hilog.warn(DOMAIN, TAG, 'no video track found in UDF iso');
      return null;
    }
    candidates.sort((a: UdfCandidate, b: UdfCandidate): number => b.size - a.size);
    const best: UdfCandidate = candidates[0];
    let packetSize: number = 0;
    const first: UdfExtent | undefined = best.extents.find(
      (r: UdfExtent): boolean => r.offset >= 0 && r.length >= 192 * 4);
    if (first !== undefined) {
      const probe: Uint8Array = await fetch(first.offset, first.offset + 192 * 4 - 1);
      if (probe.length >= 192 * 4 && probe[4] === 0x47 && probe[196] === 0x47
        && probe[388] === 0x47 && probe[580] === 0x47) {
        packetSize = 192;
      } else if (probe.length >= 188 * 3 && probe[0] === 0x47
        && probe[188] === 0x47 && probe[376] === 0x47) {
        packetSize = 188;
      }
    }
    const virtualSize: number = packetSize === 192
      ? Math.floor(best.size / 192) * 188 : best.size;
    hilog.info(DOMAIN, TAG,
      'UDF track found path=%{public}s size=%{public}d virtual=%{public}d packet=%{public}d extents=%{public}d',
      best.path, best.size, virtualSize, packetSize, best.extents.length);
    return {
      path: best.path,
      size: best.size,
      virtualSize: virtualSize,
      packetSize: packetSize,
      extents: best.extents
    };
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'parse failed: %{public}s', String(e));
    return null;
  }
}

/** 把文件逻辑区间映射到物理镜像区间（支持多段 extent） */
export function mapUdfLogicalRange(extents: UdfExtent[], off: number,
  len: number): UdfExtent[] {
  const out: UdfExtent[] = [];
  if (len <= 0 || off < 0) return out;
  let logical: number = 0;
  const end: number = off + len;
  for (const e of extents) {
    if (e.offset < 0 || e.length <= 0) continue;
    const segStart: number = logical;
    const segEnd: number = logical + e.length;
    logical = segEnd;
    if (segEnd <= off) continue;
    if (segStart >= end) break;
    const skip: number = Math.max(0, off - segStart);
    const take: number = Math.min(e.length - skip, end - Math.max(off, segStart));
    out.push({ offset: e.offset + skip, length: take });
    if (off + take >= end) break;
  }
  return out;
}
