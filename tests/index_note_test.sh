#!/bin/sh
# #543 / #578：每次回 Kindle 记一行索引状态（只有数字），重扫日志不带文件名，两份记录进诊断包。
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
F=host/boot/lib/framework.sh; D=host/boot/lib/mini-diag.sh
T=$(mktemp -d); mkdir -p $T/w $T/vd
sed -n '/^fw_index_note() {/,/^}/p' $F > $T/f.sh
echo stop > $T/w/home.mode
i=0; while [ $i -lt 170 ]; do W=$T/w VD=$T/vd sh -c ". $T/f.sh; fw_index_note 2 1 ''" ; i=$((i + 1)); done
L=$T/vd/logs/index-history.log
n=$(wc -l < $L | tr -d ' ')
[ "$n" -le 160 ] && [ "$n" -ge 120 ] && ok "history is trimmed (now $n lines)" || bad "history not trimmed: $n lines"
tail -1 $L | grep -Eq '^[0-9-]+ [0-9:]+ mode=stop docs=[0-9?]+ idx_files=[0-9?]+ idx_kb=[0-9?]* cvm=[0-9-]+ cvm_cpu_s=[0-9-]+ rescan=\+2/-1 full=0$' && ok "one line per return, numbers only" || bad "line format: $(tail -1 $L)"
W=$T/w VD=$T/vd sh -c ". $T/f.sh; fw_index_note 40 3 1"; tail -1 $L | grep -q 'rescan=+40/-3 full=1$' && ok "a full rescan is marked" || bad "full rescan not marked"
rm -rf $T
# 重扫日志不带文件名
! grep -q 'fdr_sample:-none' $F && ok "rescan log lines carry counts only (no file names)" || bad "rescan log still prints file names"
grep -q 'fw_index_note "${fdr_n:-0}" "${fdr_gone_n:-0}" "${fdr_full:+1}"' $F && grep -q 'fw_index_note 0 0 ""' $F && ok "noted on both paths of fw_docs_rescan (nothing to compare / compared)" || bad "note not wired"
grep -q 'echo "$_hm_m" > $W/home.mode' $F && ok "the return mode is kept for the note" || bad "mode not kept"
grep -q '"$W/fw-after.log" > "$_md_stage/fw-after.log"' $D && grep -q 'index-history.log" > "$_md_stage/index-history.log"' $D && grep -q 'kui-fast.bad" "$_md_stage/kui-fast.bad.txt"' $D && ok "diagnostics bundle takes fw-after.log, index-history.log and kui-fast.bad" || bad "diag does not take the new files"
sh -n $F && sh -n $D || bad "syntax"
[ $fail = 0 ] && echo "index_note_test: PASS" || { echo "index_note_test: FAIL"; exit 1; }
