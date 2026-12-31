#!/bin/sh
# 开机流程和编译流程同时写预编译代码：只写一次、两边都不报失败、不留临时文件；拿锁的被杀也能接管。不需要设备。
# SLIM=<slim.sh> 可以指定别的文件来测（验证旧代码会失败）
cd "$(dirname "$0")/.." || exit 2
T=$(mktemp -d) || exit 2; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"; command -v sha256sum >/dev/null 2>&1 || { printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$T/bin/sha256sum"; chmod +x "$T/bin/sha256sum"; }
# 真机上拷 40 MB 要好几秒：拷完再等一下（不用函数：macOS 的 sh 在后台任务里执行 command cp 会把整个进程换掉）
RCP=$(command -v cp); printf '#!/bin/sh\n"%s" "$@"; r=$?; sleep 0.3; exit $r\n' "$RCP" > "$T/bin/cp"; chmod +x "$T/bin/cp"
PATH="$T/bin:$PATH"; P=com.tencent.weread.eink; rc=0
[ -n "${SLIM:-}" ] || SLIM=$(ls host/boot/lib/slim.sh host/pw6/boot/lib/slim.sh host/k49/boot/lib/slim.sh host/legacy/boot/lib/slim.sh 2>/dev/null)
n=0
for L in $SLIM; do
    n=$((n+1)); B=$T/$n; R=$B/r; SYS=$B/s; W=$B/w; LOGF=$B/log
    A=$R/system/etc/veradroid/aot/$P; D=$SYS/data/app/$P-1
    mkdir -p "$R/system/framework/arm" "$A" "$D" "$W"
    echo boot > "$R/system/framework/arm/boot.art"; echo apk > "$D/base.apk"
    printf 'h\0compiler-filter\0speed-profile\0t' > "$A/base.odex"; echo art > "$A/base.art"
    printf 'apk_sha256=%s\nboot_art_sha256=%s\n' "$(sha256sum "$D/base.apk" | awk '{print $1}')" "$(sha256sum "$R/system/framework/arm/boot.art" | awk '{print $1}')" > "$A/meta.txt"
    (
        t() { echo "$*" >> "$LOGF"; }; chown() { :; }
        . "$L"
        slim_seed_aot & slim_seed_aot & wait
    )
    ok=$(grep -c "seeded pre-AOT\|seeded offline AOT" "$LOGF"); bad=$(grep -c "seed failed\|failed to copy" "$LOGF"); left=$(ls "$D/oat/arm" | grep -c tmp)
    if [ "$ok" = 1 ] && [ "$bad" = 0 ] && [ "$left" = 0 ] && cmp -s "$A/base.odex" "$D/oat/arm/base.odex" && [ ! -e "$W/aotseed.lock" ]; then echo "ok   $L: 两边同时来只写一次"
    else echo "FAIL $L: 成功 $ok 次、失败 $bad 次、残留 $left"; rc=1; fi
    rm -rf "$D/oat"; : > "$LOGF"; mkdir -p "$W/aotseed.lock"
    ( t() { echo "$*" >> "$LOGF"; }; chown() { :; }; . "$L"; sleep() { :; }; slim_seed_aot )
    if grep -q "seeded pre-AOT\|seeded offline AOT" "$LOGF" && [ ! -e "$W/aotseed.lock" ]; then echo "ok   $L: 锁没人放也能接管"; else echo "FAIL $L: 旧锁把写入挡死了"; rc=1; fi
done
[ $rc = 0 ] && echo "PASS aot-seed-race"; exit $rc
