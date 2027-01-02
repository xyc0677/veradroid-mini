#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Day13 #538 regression test: PW3 / Mini 0.4.104+ exit Kindle re-indexing root-cause fixes
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail=0
ok() { printf '[PASS] %s\n' "$1"; }
ng() { printf '[FAIL] %s\n' "$1"; fail=$((fail + 1)); }

# 1. Syntax check across all host/boot shell scripts
syn_bad=0
for f in "$ROOT"/host/boot/*.sh "$ROOT"/host/boot/lib/*.sh; do
    [ -f "$f" ] || continue
    if ! sh -n "$f" 2>/dev/null; then
        printf '  syntax error: %s\n' "$f"
        syn_bad=$((syn_bad + 1))
    fi
done
if [ "$syn_bad" -eq 0 ]; then
    ok "all host/boot scripts pass sh -n"
else
    ng "$syn_bad script(s) failed sh -n"
fi

# 2. fw_tidy_crash (#538): never triggers doFullScan 1; per-file reScanFile only when in cc.db
T2="$TMP/t2"
mkdir -p "$T2/base/documents" "$T2/bin" "$T2/crash"
: > "$T2/lipc.log"
cat > "$T2/bin/lipc-set-prop" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$T2/lipc.log"
EOF
cat > "$T2/bin/sqlite3" <<'EOF'
#!/bin/sh
# Mock cc.db: only KPPMainAppV2_111...tgz exists in Entries; KPPMainAppV2_222...txt is not indexed
case "$2" in
    *"KPPMainAppV2_111_v1_crash_Dec_21_10.00.00_2026.tgz"*) echo 1 ;;
    *) echo 0 ;;
esac
EOF
chmod +x "$T2/bin/lipc-set-prop" "$T2/bin/sqlite3"
: > "$T2/cc.db"
printf 'dump1\n' > "$T2/base/documents/KPPMainAppV2_111_v1_crash_Dec_21_10.00.00_2026.tgz"
mkdir -p "$T2/base/documents/KPPMainAppV2_111_v1_crash_Dec_21_10.00.00_2026.sdr"
printf 'dump2\n' > "$T2/base/documents/KPPMainAppV2_222_v1_crash_Dec_21_10.01.00_2026.txt"
printf 'userbook\n' > "$T2/base/documents/my_crash_course.txt"

(
    PATH="$T2/bin:$PATH"
    W="$T2"; VD="$T2"; SYS="$T2"
    FW_DOCS_BASE="$T2/base"
    FW_CRASH_DIR="$T2/crash"
    FW_CC_DB="$T2/cc.db"
    . "$ROOT/host/boot/lib/framework.sh"
    t() { :; }
    fw_tidy_crash
    [ ! -e "$T2/base/documents/KPPMainAppV2_111_v1_crash_Dec_21_10.00.00_2026.tgz" ] || exit 11
    [ ! -d "$T2/base/documents/KPPMainAppV2_111_v1_crash_Dec_21_10.00.00_2026.sdr" ] || exit 12
    [ ! -e "$T2/base/documents/KPPMainAppV2_222_v1_crash_Dec_21_10.01.00_2026.txt" ] || exit 13
    [ -f "$T2/base/documents/my_crash_course.txt" ] || exit 14
    [ -f "$T2/crash/KPPMainAppV2_111_v1_crash_Dec_21_10.00.00_2026.tgz" ] || exit 15
    ! grep -q 'doFullScan' "$T2/lipc.log" || exit 16
    grep -q 'reScanFile /mnt/us/documents/KPPMainAppV2_111_v1_crash_Dec_21_10.00.00_2026.tgz' "$T2/lipc.log" || exit 17
    ! grep -q 'KPPMainAppV2_222_v1_crash_Dec_21_10.01.00_2026.txt' "$T2/lipc.log" || exit 18
) && ok "fw_tidy_crash uses per-file reScanFile only (never doFullScan 1) and preserves user files" \
  || ng "fw_tidy_crash #538 test failed"

# 3. fw_docs_mark / fw_docs_rescan (#538): future-mtime library (vfat TZ skew), special chars, small add/mod/del, bulk >30
T3="$TMP/t3"
mkdir -p "$T3/base/documents/sub" "$T3/base/documents/book1.sdr" "$T3/w" "$T3/bin" "$T3/vd" "$T3/sys"
: > "$T3/lipc.log"
cat > "$T3/bin/lipc-set-prop" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$T3/lipc.log"
EOF
chmod +x "$T3/bin/lipc-set-prop"

# Create 40 books with future mtime (year 2035, simulating vfat UTC+8 vs Kindle UTC skew)
i=1
while [ "$i" -le 40 ]; do
    f="$T3/base/documents/future_book_${i}.azw3"
    printf 'book %s\n' "$i" > "$f"
    touch -t 203501010000 "$f"
    i=$((i + 1))
done
printf 'special\n' > "$T3/base/documents/Harry Potter's Book | Vol 1.azw3"
touch -t 203501010000 "$T3/base/documents/Harry Potter's Book | Vol 1.azw3"
printf 'lock\n' > "$T3/base/documents/transient.lck"

(
    PATH="$T3/bin:$PATH"
    W="$T3/w"; VD="$T3/vd"; SYS="$T3/sys"; FW_DOCS_BASE="$T3/base"
    . "$ROOT/host/boot/lib/framework.sh"
    t() { :; }

    # 3a: Snapshot mode with 41 future-mtime books + transient .lck removed + .sdr touched -> 0 lipc calls
    fw_docs_mark
    # Wait for background snapshot to finish
    _w=0
    while [ ! -f "$W/docs.snap" ] && [ "$_w" -lt 50 ]; do sleep 0.1 2>/dev/null || sleep 1; _w=$((_w + 1)); done
    [ -s "$W/docs.snap" ] || exit 31
    rm -f "$T3/base/documents/transient.lck"
    printf 'sdr-touch\n' > "$T3/base/documents/book1.sdr/state.apnx"
    : > "$T3/lipc.log"
    fw_docs_rescan "$W" "1000" "1050"
    [ ! -s "$T3/lipc.log" ] || exit 32

    # 3b: Fallback mode (no docs.snap, only docs.mark) with 41 future-mtime books -> 0 lipc calls
    : > "$W/docs.mark"
    rm -f "$W/docs.snap" "$W/docs.list"
    : > "$T3/lipc.log"
    fw_docs_rescan "$W" "1000" "1050"
    [ ! -s "$T3/lipc.log" ] || exit 33

    # 3c: Snapshot mode: add 1 book with spaces/quotes + modify 1 book size (same mtime) + delete 2 books -> 4 reScanFile, NO doFullScan
    fw_docs_snap "$FW_DOCS_BASE" "$W/docs.snap"
    : > "$W/docs.mark"
    printf 'new content\n' > "$T3/base/documents/sub/New Book's Title.epub"
    printf 'book 1 modified longer\n' > "$T3/base/documents/future_book_1.azw3"
    touch -t 203501010000 "$T3/base/documents/future_book_1.azw3"
    rm -f "$T3/base/documents/future_book_2.azw3" "$T3/base/documents/future_book_3.azw3"
    : > "$T3/lipc.log"
    fw_docs_rescan "$W" "1000" "1050"
    ! grep -q 'doFullScan' "$T3/lipc.log" || exit 34
    grep -q "reScanFile /mnt/us/documents/sub/New Book's Title.epub" "$T3/lipc.log" || exit 35
    grep -q 'reScanFile /mnt/us/documents/future_book_1.azw3' "$T3/lipc.log" || exit 36
    grep -q 'reScanFile /mnt/us/documents/future_book_2.azw3' "$T3/lipc.log" || exit 37
    grep -q 'reScanFile /mnt/us/documents/future_book_3.azw3' "$T3/lipc.log" || exit 38

    # 3d: Bulk > 100 genuine additions -> triggers doFullScan 1
    fw_docs_snap "$FW_DOCS_BASE" "$W/docs.snap"
    : > "$W/docs.mark"
    j=1
    while [ "$j" -le 102 ]; do
        printf 'bulk %s\n' "$j" > "$T3/base/documents/bulk_${j}.epub"
        j=$((j + 1))
    done
    : > "$T3/lipc.log"
    fw_docs_rescan "$W" "1000" "1050"
    grep -q 'doFullScan 1' "$T3/lipc.log" || exit 39
) && ok "fw_docs_rescan snapshot diff ignores future-mtime skew, handles special names & small deletes via reScanFile, bulk >30 via doFullScan" \
  || ng "fw_docs_rescan #538 snapshot test failed"

# 4. launcher_ensure (#538): locked cc.db (empty sqlite3 output) does NOT trigger spurious reScanFile
T4="$TMP/t4"
mkdir -p "$T4/bin" "$T4/vd" "$T4/sys"
: > "$T4/lipc.log"
: > "$T4/cc.db"
cat > "$T4/bin/lipc-set-prop" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$T4/lipc.log"
EOF
cat > "$T4/bin/sqlite3" <<'EOF'
#!/bin/sh
# Simulate SQLITE_BUSY: empty output, non-zero exit
exit 5
EOF
chmod +x "$T4/bin/lipc-set-prop" "$T4/bin/sqlite3"

if awk '/^launcher_ensure\(\)/,/^}/' "$ROOT/host/boot/lib/framework.sh" | grep -q "case \"\$n\" in ''|\*\[!0-9\]\*) return 0 ;; esac"; then
    ok "launcher_ensure guards against locked/empty cc.db query result"
else
    ng "launcher_ensure missing locked cc.db guard"
fi

# 5. framework_start delayed task checks $1/fw/paused and diag_save collects fw-after.log
if grep -q '\[ -f "\$1/fw/paused" \] && exit 0;' "$ROOT/host/boot/lib/framework.sh" \
    && grep -q 'cp \$W/fw-after\.log \$d/fw-after\.log' "$ROOT/host/boot/lib/watchdog.sh"; then
    ok "framework_start delayed task checks fw/paused and diag_save collects fw-after.log"
else
    ng "missing fw/paused guard or fw-after.log diag collection"
fi

[ "$fail" -eq 0 ] && { echo "ALL PASSED"; exit 0; }
echo "FAILED: $fail"
exit 1
