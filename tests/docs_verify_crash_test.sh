#!/bin/sh
# 更新后核对 Kindle 书库（common.sh docs_verify）：Kindle 自己的崩溃记录和索引给它建的 .sdr 被 fw_tidy_crash 挪走不算丢
# （走查 2.0.205：PW5 更新后报 “DOCUMENTS LOSS: 24 of 63”，其实用户的书一本没少）。用户自己的文件少了照旧要报，
# 名字里带 _crash_ 但不是 Kindle 命名的（my_crash_course.txt）也照旧算用户的文件。
cd "$(dirname "$0")/.." || exit 1
fail=0
C1='KPPMainAppV2_25595_058-juno_1905_sangria_bellatrix4-479431_crash_Nov_15_19.22.27_2026'
for l in mini; do
    T=$(mktemp -d); mkdir -p "$T/us/documents" "$T/w" "$T/vd"
    : > "$T/us/documents/book.azw3"; : > "$T/us/documents/my_crash_course.txt"
    printf '%s\n' "documents/book.azw3" "documents/my_crash_course.txt" "documents/$C1.tgz" "documents/$C1.txt" "documents/$C1.sdr/index.db" > "$T/list"
    run() { TW="$T/w" TVD="$T/vd" DD="$T/us/documents" sh -c '
        . "$1" 2>/dev/null; . "$2" 2>/dev/null
        t() { echo "[t] $*"; }
        W=$TW; VD=$TVD; DOCS_DIR=$DD        # common.sh 自己会设 W / VD / DOCS_DIR，加载之后再指到沙箱
        docs_verify "$3" test; echo "rc=$?"' sh "host/boot/lib/common.sh" "host/boot/lib/framework.sh" "$T/list" 2>/dev/null; }
    out=$(run)
    echo "$out" | grep -q '^rc=0$' || { echo "FAIL($l): 只少了 Kindle 的崩溃记录却报了丢失：$(echo "$out" | head -3)"; fail=1; }
    echo "$out" | grep -q 'DOCUMENTS LOSS' && { echo "FAIL($l): 报了 DOCUMENTS LOSS"; fail=1; }
    # 用户的文件少了：照旧报，而且只算用户的那些
    rm -f "$T/us/documents/book.azw3" "$T/us/documents/my_crash_course.txt"
    out=$(run)
    echo "$out" | grep -q 'DOCUMENTS LOSS: 2 of 5' || { echo "FAIL($l): 用户的两个文件少了没有按 2 个报：$(echo "$out" | head -3)"; fail=1; }
    echo "$out" | grep -q '^rc=1$' || { echo "FAIL($l): 用户文件少了返回值不是 1"; fail=1; }
    grep -q "my_crash_course.txt" "$T/w/docs.missing" 2>/dev/null || { echo "FAIL($l): 名字里带 _crash_ 的用户文件被当成崩溃记录跳过了"; fail=1; }
    grep -q "$C1" "$T/w/docs.missing" 2>/dev/null && { echo "FAIL($l): 崩溃记录进了丢失清单"; fail=1; }
    rm -rf "$T"
done
[ "$fail" = 0 ] && echo "docs-verify-crash-test: PASS"
exit $fail
