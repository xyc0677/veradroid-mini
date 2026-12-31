#!/bin/sh
# S20 更新防护（0.4.91：common.sh 在老 BusyBox 的 sh 上语法错误，启动和面板里的在线更新都跑不了，错误也看不到）：
#  1 veradroid.sh 加载库失败：错误写进 logs/start.log 和 Kindle 根目录的 veradroid-mini-start-error.log，普通启动在后台
#    跑一次在线更新（mini-update.sh 单独加载，MU_RESCUE=1）；--in-ns 之类的内部调用、autoupdate=0 时只记日志
#  2 库都正常：照常往下走，不写错误日志、不拉更新
#  3 mini-update.sh：新启动包解开以后、替换以前用本机 sh 把包里所有 .sh 解析一遍，不过就不替换、记 logs/update-check.log
#  4 bootstrap-mini.sh：同样的检查在替换程序目录以前
# 用法：sh tests/update_guard_test.sh [要测的 sh]   全过返回 0
# 默认用 busybox sh（Kindle 上就是它）：bash / dash 在 . 进来的文件语法错误时不执行 EXIT 陷阱，第 1 部分测不了
cd "$(dirname "$0")/.." || exit 2
SH=${1:-}; [ -n "$SH" ] || { busybox sh -c : 2>/dev/null && SH="busybox sh" || SH=sh; }
R=$(pwd)
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "  ok   $*"; }
bad() { echo "  FAIL $*"; fails=$((fails + 1)); }
V=host/boot/veradroid.sh
MU=host/boot/lib/mini-update.sh
for f in $V $MU installer/bootstrap-mini.sh; do $SH -n $f || bad "syntax $f"; done

mkvd() { # <目录> <common 内容> [坏掉的模块]
    v=$1; rm -rf "$v"; mkdir -p "$v/boot/lib" "$v/logs"
    cp "$R/$V" "$v/boot/veradroid.sh"
    printf '%s\n' "$2" > "$v/boot/lib/common.sh"
    mods=$(sed -n 's/^for m in \(.*\); do _vd_lname=\$m; \. "\$VD\/boot\/lib\/\$m\.sh".*/\1/p' "$v/boot/veradroid.sh")
    [ -n "$mods" ] || { bad "module loop not found in veradroid.sh"; return 1; }
    for m in $mods; do echo "$(echo "$m" | tr - _)_ok() { :; }" > "$v/boot/lib/$m.sh"; done
    printf 'settings_load() { echo loaded > "$VD/loaded"; exit 0; }\nsettings_sig() { :; }\nperf_mark() { :; }\n' > "$v/boot/lib/settings.sh"
    [ -n "${3:-}" ] && printf 'f() {\n  if then\n}\n' > "$v/boot/lib/$3.sh"
    printf 'mini_update_run() { echo "rescue MU_RESCUE=${MU_RESCUE:-} SYS=$SYS" > "$VD/rescued"; return 0; }\n' > "$v/boot/lib/mini-update.sh"
    echo 0.4.999 > "$v/version"
    return 0
}
run() { # <目录> [参数]
    v=$1; shift
    ( cd / && env -i PATH="$PATH" VERADROID_DETACHED=1 VD="$v" VD_START_ERRLOG="$v/err.log" $SH "$v/boot/veradroid.sh" "$@" ) </dev/null >"$v/out" 2>&1
    i=0; while [ $i -lt 30 ] && [ ! -f "$v/rescued" ]; do sleep 0.1 2>/dev/null || sleep 1; i=$((i + 1)); done
}
GOOD='SYS=$VD/sys; W=$VD/w; X=$W/kfb; LOG=$VD/log; t() { :; }'
echo "== veradroid.sh: libraries that do not load"
v=$T/vd
# 这一部分靠“. 进来的文件语法错误时 sh 当场退出、并且还执行 EXIT 陷阱”（BusyBox ash 这样；bash 报错后接着往下跑，dash 不执行陷阱）。先试一下这只 sh：
# 不会的就跳过并说明，不算失败（Mac 上没有 busybox，以前这里固定 7 项失败，真正的失败混在里面看不出来）
printf 'f() {\n  if then\n}\n' > "$T/probe-bad.sh"
if [ "$($SH -c 'trap "echo trap-ran" EXIT; . "$1"; echo went-on' sh "$T/probe-bad.sh" 2>/dev/null)" = trap-ran ] \
   && [ -w /dev/shm ] && command -v setsid >/dev/null 2>&1; then     # 错误原文记在 /dev/shm，后台更新用 setsid 起：Mac 上都没有
mkvd "$v" 'x() {
  case $1 in a) ;;
}'
run "$v"
grep -q 'start failed (default.*boot/lib/common.sh did not load' "$v/logs/start.log" 2>/dev/null && ok "common.sh broken: start.log says so" || bad "common.sh broken: start.log ($(cat "$v/logs/start.log" 2>/dev/null))"
grep -q 'common.sh 在这台 Kindle 的 sh 上加载出错（版本 0.4.999）' "$v/err.log" 2>/dev/null && grep -qi 'syntax\|unexpected\|expected' "$v/err.log" \
    && ok "veradroid-mini-start-error.log has the shell's own error" || bad "error log ($(cat "$v/err.log" 2>/dev/null))"
grep -q 'rescue MU_RESCUE=1 SYS=/mnt/base-us/system/veradroid-mini' "$v/rescued" 2>/dev/null && ok "online update started on its own (mini_update_run, MU_RESCUE=1)" || bad "rescue ($(cat "$v/rescued" 2>/dev/null))"
[ ! -f "$v/loaded" ] && ok "nothing ran after the failed load" || bad "went on after the failed load"
mkvd "$v" "$GOOD" watchdog
run "$v" home
grep -q 'boot/lib/watchdog.sh did not load' "$v/logs/start.log" 2>/dev/null && ok "watchdog.sh broken: the log names it" || bad "watchdog.sh broken ($(cat "$v/logs/start.log" 2>/dev/null))"
mkvd "$v" 'x() {'
run "$v" --in-ns a b c
grep -q 'start failed (--in-ns' "$v/logs/start.log" 2>/dev/null && [ ! -f "$v/rescued" ] && ok "--in-ns: logged, no update" || bad "--in-ns"
mkvd "$v" 'x() {'
echo 0 > "$v/autoupdate"
run "$v"
grep -q 'update rescue skipped: updates turned off' "$v/logs/start.log" 2>/dev/null && [ ! -f "$v/rescued" ] && ok "autoupdate=0: logged, no update" || bad "autoupdate=0 ($(cat "$v/logs/start.log"))"
else
    echo "  SKIP 7 checks: '$SH' does not stop with its EXIT trap on a syntax error in a sourced file, or there is no /dev/shm / setsid here (use busybox sh on Linux)"
fi
mkvd "$v" "$GOOD"
run "$v"
[ -f "$v/loaded" ] && [ ! -s "$v/logs/start.log" ] && [ ! -f "$v/err.log" ] && [ ! -f "$v/rescued" ] \
    && ok "libraries fine: goes on, no error log, no rescue" || bad "libraries fine ($(cat "$v/out"))"

echo "== mini-update.sh: new boot bundle parsed with this sh before it replaces anything"
mu_case() { # good|bad
    c=$1; d=$T/mu-$c; rm -rf "$d"; mkdir -p "$d/srv/b/boot/lib" "$d/vd/boot/lib" "$d/vd/logs" "$d/sys/rootfs/system/priv-app"
    echo 'echo old' > "$d/vd/boot/veradroid.sh"; echo old > "$d/vd/build"
    echo 'echo new' > "$d/srv/b/boot/veradroid.sh"; echo 'a() { :; }' > "$d/srv/b/boot/lib/common.sh"
    [ $c = bad ] && printf 'a() {\n  if then\n}\n' > "$d/srv/b/boot/lib/common.sh"
    ( cd "$d/srv/b" && tar czf ../boot.tgz boot ); echo apk > "$d/srv/MiniStub.apk"
    bs=$(sha256sum "$d/srv/boot.tgz" | cut -d' ' -f1); as=$(sha256sum "$d/srv/MiniStub.apk" | cut -d' ' -f1)
    printf '{"version":"0.4.999","build":"new1","boot_url":"https://veradroid.wenjin.jp/static/boot.tgz","boot_sha256":"%s","ministub_url":"https://veradroid.wenjin.jp/static/MiniStub.apk","ministub_sha256":"%s"}\n' "$bs" "$as" > "$d/srv/mini-latest.json"
    mkdir -p "$d/w/kfb/ctl"
    ( cd / && VD=$d/vd SYS=$d/sys W=$d/w X=$d/w/kfb MU_RESCUE=1 D=$d $SH -c '
        . "'"$R/$MU"'"
        t() { echo "T $*" >> "$D/t.log"; }
        _mu_fetch() { cp "$D/srv/${1##*/}" "$2"; }
        mini_update_run; echo "rc=$?" > "$D/rc"' ) </dev/null >"$d/out" 2>&1
}
mu_case good
d=$T/mu-good
[ "$(cat $d/vd/boot/veradroid.sh)" = "echo new" ] && grep -q '^OK|updated|new1' $d/w/kfb/ctl/mini-update.result 2>/dev/null && [ ! -f $d/vd/logs/update-check.log ] \
    && ok "good bundle: installed" || bad "good bundle ($(cat $d/out $d/t.log $d/w/kfb/ctl/mini-update.result 2>/dev/null))"
mu_case bad
d=$T/mu-bad
[ "$(cat $d/vd/boot/veradroid.sh)" = "echo old" ] && [ "$(cat $d/vd/build)" = old ] && grep -q 'rc=1' $d/rc \
    && grep -q '^ERR|新版本的启动脚本在本机校验没通过，未安装' $d/w/kfb/ctl/mini-update.result 2>/dev/null \
    && ok "broken common.sh in the bundle: nothing replaced, panel says why" || bad "bad bundle ($(cat $d/out $d/t.log $d/w/kfb/ctl/mini-update.result 2>/dev/null))"
grep -q 'new1: scripts in the new boot bundle do not parse' $d/vd/logs/update-check.log 2>/dev/null && grep -q '^boot/lib/common.sh: ' $d/vd/logs/update-check.log \
    && ok "update-check.log names the file and the error" || bad "update-check.log ($(cat $d/vd/logs/update-check.log 2>/dev/null))"
cl=$(grep -n '_mu_shbad=$(_mu_shcheck "$_mu_stage")' $MU | cut -d: -f1)
sl=$(grep -n 'if ! mv "\$VD/boot" "\$VD/boot.old"' $MU | cut -d: -f1)
[ -n "$cl" ] && [ -n "$sl" ] && [ "$cl" -lt "$sl" ] && ok "check ($cl) before the boot swap ($sl)" || bad "order $cl $sl"

echo "== bootstrap-mini.sh"
B=installer/bootstrap-mini.sh
blk=$(awk '/^# 更新防护（S20/ { p = 1 } p { print } p && /^fi$/ { exit }' $B)
gl=$(grep -n '^# 更新防护（S20' $B | cut -d: -f1)
rl=$(grep -n '^for _d in boot bin models entries' $B | cut -d: -f1)
[ -n "$blk" ] && [ -n "$gl" ] && [ -n "$rl" ] && [ "$gl" -lt "$rl" ] && ok "check ($gl) before the program directory is replaced ($rl)" || bad "bootstrap-mini order $gl $rl"
for c in good bad; do
    S=$T/bm-$c; rm -rf "$S"; mkdir -p "$S/veradroid-mini/boot/lib"
    echo 'echo hi' > "$S/veradroid-mini/boot/veradroid.sh"; echo 'a() { :; }' > "$S/veradroid-mini/boot/lib/common.sh"
    [ $c = bad ] && printf 'a() {\n  if then\n}\n' > "$S/veradroid-mini/boot/lib/common.sh"
    out=$(SRC=$S/veradroid-mini STAGE=$S LOG=$T/bm-$c.log $SH -c 'die() { echo "DIE $1"; exit 1; }
'"$blk"'
echo PASSED' 2>&1)
    if [ $c = good ]; then echo "$out" | grep -q '^PASSED$' && ok "bootstrap-mini: good package passes" || bad "bootstrap-mini good: $out"
    else echo "$out" | grep -q '^DIE 新版本的启动脚本在这台 Kindle 上校验没通过，没有安装' && grep -q "^boot/lib/common.sh: " $T/bm-$c.log 2>/dev/null && [ ! -d $S/veradroid-mini ] \
            && ok "bootstrap-mini: broken common.sh: not installed, logged" || bad "bootstrap-mini bad: $out $(cat $T/bm-$c.log 2>/dev/null)"; fi
done
[ $fails = 0 ] && echo "all passed" || echo "FAILED: $fails"
exit $fails
