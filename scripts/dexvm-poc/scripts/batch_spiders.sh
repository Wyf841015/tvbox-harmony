#!/bin/bash
# 逐类独立进程跑 payload spider，统计 <init> / homeContent 的成败
# 用法: bash scripts/batch_spiders.sh
BIN=./target/release/spidertest
DEX=/tmp/tvsrc/payload/classes.dex
LIST=/tmp/spider_classes.txt
OUT=/tmp/batch_result.txt
: > "$OUT"

n=0
ok=0
while read -r cls; do
  [ -z "$cls" ] && continue
  n=$((n+1))
  # 每类独立进程 + 45s 超时，避免单类网络卡死拖住整批
  res=$(DEXVM_AUTO_STUB=1 DEXVM_DEX="$DEX" timeout 45 "$BIN" "$cls" 2>&1 | grep -E "^<init>|<init> ok|homeContent" | head -3 | tr '\n' ' | ')
  echo -e "$cls\t$res" >> "$OUT"
  if echo "$res" | grep -q "<init> ok"; then ok=$((ok+1)); fi
  echo "[$n] $cls -> $res" >&2
done < "$LIST"

echo "════════ 汇总 ════════" | tee -a "$OUT"
echo "总数=$n  init_ok=$ok" | tee -a "$OUT"
