#!/bin/sh
# 两个版本都装着时互相照看书库入口（framework.sh launcher_sibling，#723）
cd "$(dirname "$0")/.." || exit 1
command -v sqlite3 >/dev/null 2>&1 || { echo "launcher_sibling_test: skipped (no sqlite3)"; exit 0; }
fail() { echo "launcher_sibling_test: FAIL ($h) $*"; exit 1; }
T=$(mktemp -d "${TMPDIR:-/tmp}/lsib.XXXXXX"); trap 'rm -rf "$T"' EXIT
for h in mini; do
    F=host/boot/lib/framework.sh
    grep -A3 '^launcher_ensure() {' $F | grep -q launcher_sibling || fail "launcher_ensure does not call it"
    sed -n '/^launcher_sibling() {/,/^}/p' $F > $T/f.sh; . $T/f.sh
    t() { echo "$*" >> $T/log; }; _fw_tmo() { echo "$5" >> $T/scan; }
    LS_ENTRY=$T/VeraDroid.sh; LS_DB=$T/cc.db; LS_PROG=$T/prog; mkdir -p $LS_PROG
    printf '#!/bin/sh\n# Name: VeraDroid Mini\nsh /mnt/base-us/veradroid/boot/veradroid.sh\n' > $LS_ENTRY
    q() { sqlite3 $LS_DB "$1"; }
    new() { rm -f $T/scan $T/log $LS_DB; q "create table Entries(p_location text,p_isVisibleInHome int,p_type text,p_lastAccess int)"; }
    scans() { [ -f $T/scan ] && wc -l < $T/scan | tr -d ' ' || echo 0; }
    me() { q "insert into Entries values('$LS_ENTRY',1,'Entry:Item',$1)"; }
    books() { i=0; while [ $i -lt $1 ]; do q "insert into Entries values('/b$i',1,'Entry:Item',200)"; i=$((i + 1)); done; }
    new; books 3; launcher_sibling; [ "$(scans)" = 1 ] || fail "missing from the index: not scanned"
    new; me 100; books 7; launcher_sibling; [ "$(scans)" = 0 ] || fail "7 newer books: touched"
    new; me 100; books 8; launcher_sibling; [ "$(scans)" = 1 ] || fail "8 newer books: not brought forward"
    new; me 300; books 20; launcher_sibling; [ "$(scans)" = 0 ] || fail "newest entry: touched"
    new; rmdir $LS_PROG; launcher_sibling; [ "$(scans)" = 0 ] || fail "other edition not installed: scanned"
    mkdir $LS_PROG; echo '# Name: VeraDroid installer' > $LS_ENTRY; new; launcher_sibling; [ "$(scans)" = 0 ] || fail "somebody else's file: scanned"
    echo broken > $LS_DB; printf 'sh /mnt/base-us/veradroid/boot/veradroid.sh\n' > $LS_ENTRY; rm -f $T/scan; launcher_sibling; [ "$(scans)" = 0 ] || fail "unreadable database: scanned"
done
echo "launcher_sibling_test: ok"
