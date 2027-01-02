#!/bin/sh
# #851：停 Kindle 界面前等书库数据库就绪（DBOK），最多等到上限；查不了不等
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT; mkdir -p "$T/bin" "$T/w"; : > "$T/cc.db"
cat > "$T/bin/sqlite3" <<'X'
#!/bin/sh
case "$2" in *DBOK*) n=$(cat "$CT"); echo $((n+1)) > "$CT"; [ -n "$ERR" ] && exit 1; [ "$n" -ge "$OKAT" ] && echo 1 || echo 0 ;; *) echo "3 collections, 40 books in them" ;; esac
X
chmod 755 "$T/bin/sqlite3"; PATH=$T/bin:$PATH; export CT=$T/ct OKAT ERR
usleep() { :; }
for f in host/boot/lib/framework.sh; do
    . "$PWD/$f"; t() { echo "$*" >> "$T/log"; }; _fw_tmo() { shift; "$@"; }; FW_CC_DB=$T/cc.db; W=$T/w
    F() { echo "FAIL $f: $*"; exit 1; }
    echo 0 > "$CT"; OKAT=3; ERR=; : > "$T/log"; fw_ccdb_wait; [ "$(cat "$CT")" = 4 ] && grep -q 'waited for' "$T/log" || F "did not wait"
    grep -q 'before pausing: 3 collections' "$T/log" || F "no count"
    echo 0 > "$CT"; OKAT=999; : > "$T/log"; fw_ccdb_wait; grep -q 'still marked' "$T/log" || F "no limit"
    echo 0 > "$CT"; ERR=1; : > "$T/log"; fw_ccdb_wait; [ "$(cat "$CT")" = 1 ] || F "waits although it cannot be read"
    awk '/^    fw_ccdb_wait$/{w=NR} /^    fw_docs_mark /{m=NR} /stop \$s >/{s=NR} END{exit !(w && m>w && (!s || w<s))}' "$f" || F "order"
done
echo PASS
