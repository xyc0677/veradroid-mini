#!/bin/sh
# 面板改设置的宿主一侧（host/boot/lib/settings.sh settings_apply、appprof.sh appprof_fg）在电脑上跑一遍（setaudit3，2026-12-17）：
#  1. 用过极速面板的“模式”以后（微信读书多了 KFB_SMOOTH 用户行），完整面板的“清晰 / 均衡 / 极速”（全局 KFB_SMOOTH）照样生效
#  2. 看门狗 shell 里 PAGE_KEYS_SWAP 是旧值、碰巧等于新值时，“翻页键 / 蓝牙翻页器：对调”照样同步给蓝牙翻页器
#  3. 改显示项不再进容器同步时区 / 12-24 小时制；改了 TZ_OVERRIDE 才做
#  4. 显示参数（SET）在写发布文件（settings_publish）之前发给显示桥
#  5. 显示参数一次写给显示桥；换显示参数时 settings 只读一遍（perf/mini）
# 用法：sh tests/settings_apply_test.sh   全过返回 0
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
run_case() { # 名字
    T=$(mktemp -d); mkdir -p $T/w $T/x/ctl $T/x/home $T/sys $T/vd/boot $T/vd/models
    cp "$REPO_DIR/host/boot/appprofiles.conf" $T/vd/boot/
    CASE=$1 T=$T REPO_DIR=$REPO_DIR sh -c '
        W=$T/w X=$T/x SYS=$T/sys VD=$T/vd LOG=/dev/null
        . "$REPO_DIR/host/boot/lib/settings.sh"
        . "$REPO_DIR/host/boot/lib/appprof.sh"
        CALLS=$T/calls; : > $CALLS
        t() { :; }
        alive() { return 0; }
        epd_send() { echo "epd $*" >> $CALLS; }
        epd_send_lines() { echo epdwrite >> $CALLS; printf "%s\n" "$1" | sed "s/^/epd /" >> $CALLS; }
        epd_send_scroll() { :; }
        rotate_apply() { :; }; rot_deg() { echo 0; }
        dns_apply() { :; }
        tz_sync_live() { echo tz_sync >> $CALLS; }
        time_format_apply() { echo time_format >> $CALLS; }
        bt_cmd() { echo "bt_cmd $*" >> $CALLS; }
        page_keys_apply() { echo page_keys_apply >> $CALLS; }
        mem_fg() { :; }; appprof_density_fg() { :; }; appprof_ack() { :; }
        appprof_oec_publish() { :; }; appprof_oec_density() { return 1; }
        settings_publish() { echo publish >> $CALLS; }
        apply_lines() { printf "%s\n" "$@" > $X/home/settings.new; settings_apply >/dev/null 2>&1; wait; }
        eval "$(awk -v f=settings_load "index(\$0, f \"()\") == 1 { p = 1; sub(f, \"_orig_sl\") } p { print } p && index(\$0, \"}\") == 1 { exit }" "$REPO_DIR/host/boot/lib/settings.sh")"
        settings_load() { echo settings_load >> $CALLS; _orig_sl "$@"; }
        ok() { echo "PASS $CASE"; }; bad() { echo "FAIL $CASE: $*"; }
        case "$CASE" in
        smooth_user_line)
            # 极速面板选过“清晰”：全局 KFB_SMOOTH=3，微信读书一条用户行 KFB_SMOOTH=3
            printf "KFB_SMOOTH=3\n" > $SYS/settings.conf
            echo "com.tencent.weread.eink KFB_FLASH=10;KFB_SCROLLDU=250;KFB_SMOOTH=3" > $SYS/settings.apps
            echo com.tencent.weread.eink > $W/appprof.pkg
            appprof_publish
            # 完整面板点“极速”
            apply_lines KFB_SMOOTH=4
            got=$(sed -n "s/^KFB_SMOOTH=//p" $SYS/settings.app 2>/dev/null)
            settings_load >/dev/null 2>&1
            if [ -z "$got" ] && [ "$KFB_SMOOTH" = 4 ]; then ok; else bad "settings.app KFB_SMOOTH=$got effective=$KFB_SMOOTH"; fi ;;
        swap_stale_shell)
            : > $SYS/settings.conf
            settings_load >/dev/null 2>&1
            PAGE_KEYS_SWAP=1      # 这个 shell 记着的旧值（别的 shell 早先 apply 过 1，后来又改回 0，这里没看到）
            apply_lines PAGE_KEYS_SWAP=1
            if grep -q "^bt_cmd swap 1$" $CALLS && grep -q "^page_keys_apply$" $CALLS; then ok; else bad "$(tr "\n" ";" < $CALLS)"; fi ;;
        swap_no_repeat)
            printf "PAGE_KEYS_SWAP=1\nBT_PT_SWAP=1\n" > $SYS/settings.conf
            settings_load >/dev/null 2>&1
            apply_lines KFB_CONTRAST=1.5
            if grep -q "^bt_cmd" $CALLS; then bad "bt_cmd called for an unrelated key"; else ok; fi ;;
        no_tz_on_display)
            : > $SYS/settings.conf
            apply_lines KFB_CONTRAST=1.5
            if grep -q "tz_sync\|time_format" $CALLS; then bad "$(tr "\n" ";" < $CALLS)"; else ok; fi ;;
        tz_on_override)
            : > $SYS/settings.conf
            apply_lines TZ_OVERRIDE=Asia,Shanghai
            if grep -q "^tz_sync$" $CALLS && grep -q "^time_format$" $CALLS; then ok; else bad "$(tr "\n" ";" < $CALLS)"; fi ;;
        set_before_publish)
            : > $SYS/settings.conf
            apply_lines KFB_CONTRAST=1.6
            s=$(grep -n "^epd SET " $CALLS | head -1 | cut -d: -f1); p=$(grep -n "^publish$" $CALLS | head -1 | cut -d: -f1)
            if [ -n "$s" ] && [ -n "$p" ] && [ "$s" -lt "$p" ] && grep -q "^epd SET 1.6 " $CALLS; then ok; else bad "$(tr "\n" ";" < $CALLS)"; fi ;;
        one_write)
            # perf/mini：显示参数一次写进 FIFO（以前十几条 epd_send 各 fork 一次）
            : > $SYS/settings.conf
            apply_lines KFB_CONTRAST=1.4
            n=$(grep -c "^epdwrite$" $CALLS); e=$(grep -c "^epd " $CALLS)
            a=$(grep -n "^epd ANIM" $CALLS | cut -d: -f1); s=$(grep -n "^epd SET 1.4 " $CALLS | cut -d: -f1)
            if [ "$n" = 1 ] && [ "$e" -ge 4 ] && [ -n "$a" ] && [ -n "$s" ] && [ "$a" -lt "$s" ] && grep -q "^epd QPASS" $CALLS; then ok; else bad "$(tr "\n" ";" < $CALLS)"; fi ;;
        load_once)
            # 换刷新档位：appprof_send 读过一遍 settings，settings_apply 不再读第二遍；不换显示参数时照常读一遍
            printf "KFB_SMOOTH=3\n" > $SYS/settings.conf
            echo com.tencent.weread.eink > $W/appprof.pkg
            appprof_publish
            apply_lines KFB_SMOOTH=4
            n1=$(grep -c "^settings_load$" $CALLS); : > $CALLS
            apply_lines PAGE_KEYS_SWAP=1
            n2=$(grep -c "^settings_load$" $CALLS)
            settings_load >/dev/null 2>&1
            if [ "$n1" = 1 ] && [ "$n2" = 1 ] && [ "$KFB_SMOOTH" = 4 ]; then ok; else bad "smooth=$n1 swap=$n2 KFB_SMOOTH=$KFB_SMOOTH"; fi ;;
        esac
    ' > $T/res 2>&1
    grep -E "^(PASS|FAIL)" $T/res || { echo "FAIL $1 (no result)"; tail -5 $T/res; }
    grep -q "^PASS" $T/res && PASS=$((PASS + 1)) || FAIL=$((FAIL + 1))
    rm -rf "$T"
}
for c in smooth_user_line swap_stale_shell swap_no_repeat no_tz_on_display tz_on_override set_before_publish one_write load_once; do run_case $c; done
echo "=== settings_apply_test: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
