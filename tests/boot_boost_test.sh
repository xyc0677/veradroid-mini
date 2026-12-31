#!/bin/sh
# Mini 开机提速（perf/mini）：
#  1. 开机中（$W/boot.boost 在）屏幕“亮着”的事件不把 CPU 调速器还原（sleep.sh），过了开机就照旧还原
#  2. after_boot：没有要装的 APK 时单应用（single_app_boot：显示档位 / 留白 / 预读）提到开机杂事前面，
#     原来的位置不再做第二遍；做完删 boot.boost、还原调速器
# 用法：sh tests/boot_boost_test.sh   全过返回 0
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
res() { if [ "$1" = ok ]; then PASS=$((PASS + 1)); echo "PASS $2"; else FAIL=$((FAIL + 1)); echo "FAIL $2: $3"; fi; }
sleep_case() { # 有没有 boot.boost(1/0) [boost 文件旧(old)]
    T=$(mktemp -d); mkdir -p $T/w $T/x/ctl
    echo active > $T/w/sleep.cur
    now=1000; echo "$now.50 900.00" > $T/uptime
    [ "$1" = 1 ] && echo "$now" > $T/w/boot.boost
    [ "$2" = old ] && awk -v n="$now" 'BEGIN { print n - 700 }' > $T/w/boot.boost
    T=$T REPO_DIR=$REPO_DIR sh -c '
        W=$T/w X=$T/x LOG=/dev/null VD_UPTIME=$T/uptime
        . "$REPO_DIR/host/boot/lib/sleep.sh"
        t() { :; }
        cpu_gov_set() { echo "set $1" >> $T/calls; }
        cpu_gov_restore() { echo restore >> $T/calls; }
        cpu_gov_tune_on() { echo tune >> $T/calls; }
        freezer_state() { echo THAWED; }
        sleep_apply_body active >/dev/null 2>&1
        echo "$(tr "\n" , < $T/calls 2>/dev/null)|$([ -f $T/w/boot.boost ] && echo boost || echo noboost)"'
    rm -rf "$T"
}
g=$(sleep_case 1); [ "$g" = "set performance,|boost" ] && res ok s1-boot-keeps-performance || res bad s1-boot-keeps-performance "$g"
g=$(sleep_case 0); [ "$g" = "restore,tune,|noboost" ] && res ok s2-normal-restores || res bad s2-normal-restores "$g"
g=$(sleep_case 1 old); [ "$g" = "restore,tune,|noboost" ] && res ok s3-stale-boost-ignored || res bad s3-stale-boost-ignored "$g"

# after_boot 里的顺序（静态）：SA_EARLY 那段在第一个开机杂事（unknown_sources_allow）前面，后面那次只在没提前时做
A=$REPO_DIR/host/boot/lib/afterboot.sh
body=$(awk '/^after_boot\(\) *\{/{f=1} f{print} f&&/^}/{exit}' "$A")
e=$(printf '%s\n' "$body" | grep -n 'single_app_boot || true' | head -1 | cut -d: -f1)
u=$(printf '%s\n' "$body" | grep -n '^ *unknown_sources_allow' | head -1 | cut -d: -f1)
l=$(printf '%s\n' "$body" | grep -n 'SA_EARLY" \] || { dns_apply; single_app_boot' | cut -d: -f1)
r=$(printf '%s\n' "$body" | awk -v l="$l" 'NR > l && /rm -f \$W\/boot.boost/ { print NR; exit }')
if [ -n "$e" ] && [ -n "$u" ] && [ "$e" -lt "$u" ] && [ -n "$l" ] && [ -n "$r" ]; then res ok a1-single-app-first
else res bad a1-single-app-first "early=$e unknown_sources=$u late=$l rm=$r"; fi
printf '%s\n' "$body" | grep -q 'mini_preinstall_apk_pending' && res ok a2-waits-for-installs || res bad a2-waits-for-installs "no APK check"
grep -q 'boot.boost' "$REPO_DIR/host/boot/stop.sh" && res ok a3-stop-cleans || res bad a3-stop-cleans "stop.sh"
for f in "$A" "$REPO_DIR/host/boot/lib/sleep.sh" "$REPO_DIR/host/boot/veradroid.sh" "$REPO_DIR/host/boot/stop.sh"; do
    sh -n "$f" || res bad syntax "$f"
done
echo "=== boot_boost_test: PASS=$PASS FAIL=$FAIL ==="
[ $FAIL = 0 ]
