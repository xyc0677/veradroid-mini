#!/bin/sh
# 专项回归测试：
#   #510：KPW3 极速控制面板点击“完整面板”（panel_android）可靠拉起 MiniPanelActivity（清 ctl/sleep、瞬态重试、陈旧锁清理、硬超时对齐）
#   #496：Kindle Scribe 返回 Kindle 时先恢复 fb0/rotate、按实时 yoffset 写回、几何/旋转不匹配时跳过错位刷屏
#   #445：极速控制面板呼出与调光零多余 fork / 缓存预热（fl.max / wm.max / warm.ok / 纯 shell light_step）
set -eu
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  [PASS] $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  [FAIL] $1" >&2; }

for f in "$REPO_DIR"/host/boot/*.sh "$REPO_DIR"/host/boot/lib/*.sh; do
    sh -n "$f" || { bad "sh -n failed: $f"; exit 1; }
done
ok "all host/boot/*.sh and host/boot/lib/*.sh pass sh -n"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# ==============================================================================
# 1. #510: panel_android 清 ctl/sleep、不误删屏保态、跳过冗余 FULL、硬超时对齐 30+15=45s
# ==============================================================================
out510a=$(TDIR=$T REPO_DIR=$REPO_DIR sh -c '
    VD="$TDIR/vd"; SYS="$TDIR/sys"; W="$TDIR/w"; X="$W/kfb"; LOG="$TDIR/vd.log"
    mkdir -p "$VD/bin" "$SYS" "$X/ctl"
    : > "$LOG"
    cat > "$VD/bin/vdminipanel" <<\EOF
#!/bin/sh
echo "vdminipanel: panel touch=/dev/null grabbed=1 view=1072x1448 rot=0 tap=(200,900) hit=6 cmd=panel_android" >&2
exit 0
EOF
    chmod +x "$VD/bin/vdminipanel"
    . "$REPO_DIR/host/boot/lib/nativepanel.sh"
    t() { echo "$*" >> "$LOG"; }
    native_panel_touch() { echo "/dev/null"; }
    native_panel_has_warm() { return 1; }
    native_panel_rot() { :; }
    epd_send() { echo "$*" >> "$TDIR/epd.log"; }
    android_panel_open() { echo "open:sleep=$([ -f "$X/ctl/sleep" ] && echo 1 || echo 0)" >> "$TDIR/panel.log"; }
    vd_timeout() { echo "$1" >> "$TDIR/tmo.log"; shift; "$@"; }

    # 1a: panel_android 在非冻结态清 ctl/sleep 并拉起 android_panel_open
    : > "$X/ctl/sleep"
    native_panel_cmd panel_android
    s1=$(cat "$TDIR/panel.log")

    # 1b: 屏保态下绝不误删 ctl/sleep
    : > "$TDIR/panel.log"
    : > "$X/ctl/sleep"
    echo saver > "$W/sleep.cur"
    native_panel_cmd panel_android
    s2=$(cat "$TDIR/panel.log")
    rm -f "$W/sleep.cur" "$X/ctl/sleep"

    # 1c: native_panel_open 收到 cmd=panel_android 时不补发 FULL，且 timeout=15 -> hard_to=45
    : > "$TDIR/epd.log"; : > "$TDIR/tmo.log"
    echo 1 > "$X/native-panel"
    NATIVE_PANEL_TIMEOUT=15
    native_panel_open
    sleep 1
    has_full=0; grep -qx "FULL" "$TDIR/epd.log" 2>/dev/null && has_full=1
    tmo=$(cat "$TDIR/tmo.log" 2>/dev/null | head -n 1)
    echo "$s1|$s2|full=$has_full|tmo=$tmo"
')
[ "$out510a" = "open:sleep=0|open:sleep=1|full=0|tmo=45" ] \
    && ok "#510a: panel_android clears ctl/sleep (guards saver), skips redundant FULL, hard timeout=45s ($out510a)" \
    || bad "#510a mismatch: got [$out510a]"

# ==============================================================================
# 2. #510: android_panel_open 首次瞬态失败自动重试 + 清理 ctl/sleep + 锁释放
# ==============================================================================
out510b=$(TDIR=$T REPO_DIR=$REPO_DIR sh -c '
    VD="$TDIR/vd2"; SYS="$TDIR/sys2"; W="$TDIR/w2"; X="$W/kfb"; LOG="$TDIR/vd2.log"
    mkdir -p "$VD/boot/lib" "$SYS" "$X/ctl" "$X/home"
    : > "$LOG"; echo 0 > "$TDIR/am.cnt"
    t() { echo "$*" >> "$LOG"; }
    alive() { [ -f "$1" ] && kill -0 "$(cat "$1" 2>/dev/null)" 2>/dev/null; }
    panel_noanim() { :; }
    status_write() { sleep 2; echo sw >> "$TDIR/sw.log"; }
    adb_sh_t() {
        c=$(cat "$TDIR/am.cnt"); c=$((c + 1)); echo "$c" > "$TDIR/am.cnt"
        if [ "$c" -eq 1 ]; then
            echo "Error: Can'\''t find service: activity"
            return 1
        fi
        echo "Starting: Intent { cmp=com.veradroid.mini/.MiniPanelActivity }"
        return 0
    }
    . "$REPO_DIR/host/boot/lib/cmd.sh"
    : > "$X/ctl/sleep"
    android_panel_open
    i=0
    while [ $i -lt 30 ]; do
        [ "$(cat "$TDIR/am.cnt")" -ge 2 ] && [ ! -f "$W/panel.am.pid" ] && break
        sleep 1; i=$((i + 1))
    done
    cnt=$(cat "$TDIR/am.cnt")
    slp=$([ -f "$X/ctl/sleep" ] && echo 1 || echo 0)
    pidleft=$([ -f "$W/panel.am.pid" ] && echo 1 || echo 0)
    retried=0; grep -q "retrying once" "$LOG" && retried=1
    echo "cnt=$cnt|sleep=$slp|pidleft=$pidleft|retried=$retried"
')
[ "$out510b" = "cnt=2|sleep=0|pidleft=0|retried=1" ] \
    && ok "#510b: android_panel_open clears ctl/sleep, retries transient am start failure, releases lock cleanly ($out510b)" \
    || bad "#510b mismatch: got [$out510b]"

# ==============================================================================
# 3. #496: Kindle Scribe 返回 Kindle 时 fb0/rotate 恢复 + 实时 yoffset 写回 + 几何不匹配保护
# ==============================================================================
out496=$(TDIR=$T REPO_DIR=$REPO_DIR sh -c '
    VD="$TDIR/vd3"; SYS="$TDIR/sys3"; W="$TDIR/w3"; X="$W/kfb"; FWD="$W/fw"; LOG="$TDIR/vd3.log"
    FB="$TDIR/fb0"; FB_DEV="$TDIR/fb0.dev"; FBINK="$TDIR/fbink"
    mkdir -p "$SYS" "$W" "$FWD" "$FB"
    : > "$LOG"
    cat > "$FBINK" <<\EOF
#!/bin/sh
echo "fbink $*" >> "$TDIR/fbink.log"
EOF
    chmod +x "$FBINK"
    t() { echo "$*" >> "$LOG"; }
    . "$REPO_DIR/host/boot/lib/framework.sh"

    # 3a: 暂停时 stride=4, yoffset=0, rows=2, rotate=2；进入 Android 后 rotate 被归 0 且 yoffset 变成 2
    echo 4 > "$FB/stride"
    echo "0,0" > "$FB/pan"
    echo "U:4x2p-0" > "$FB/modes"
    echo 2 > "$FB/rotate"
    fb_geom
    echo "$FB_STRIDE $FB_PANY $FB_ROWS $FB_ROT" > "$FWD/geom"
    printf "ABCDEFGH" > "$SYS/kindle-screen.raw"
    # 模拟进入 Android 后 rotate 改 0，fb0 有 4 行（16 字节），当前 pan 变为 0,2
    echo 2 > "$W/fb0.rotate.orig"
    echo 0 > "$FB/rotate"
    echo "0,2" > "$FB/pan"
    printf "0000000000000000" > "$FB_DEV"
    : > "$TDIR/fbink.log"
    fw_fb_restore
    rot_after=$(cat "$FB/rotate")
    orig_kept=$([ -f "$W/fb0.rotate.orig" ] && echo 1 || echo 0)
    fb_content=$(cat "$FB_DEV")
    fbink_cnt=$(wc -l < "$TDIR/fbink.log" | tr -d " ")

    # 3b: 旋转/几何不匹配（保存 4x2@2，实时变成 8x1@1，且无 fb0.rotate.orig 恢复）-> 跳过 dd 和 fbink，不闪错位帧
    rm -f "$W/fb0.rotate.orig"
    echo 8 > "$FB/stride"
    echo "0,0" > "$FB/pan"
    echo "U:8x1p-0" > "$FB/modes"
    echo 1 > "$FB/rotate"
    printf "ZZZZZZZZZZZZZZZZ" > "$FB_DEV"
    : > "$TDIR/fbink.log"
    fw_fb_restore
    fb_mismatch=$(cat "$FB_DEV")
    fbink_cnt2=$(wc -l < "$TDIR/fbink.log" | tr -d " ")

    # 3c: pan 文件缺失时 fb_geom 归一化 FB_PANY=0
    rm -f "$FB/pan"
    fb_geom
    echo "rot=$rot_after|kept=$orig_kept|fb=$fb_content|fbi=$fbink_cnt|mis=$fb_mismatch|fbi2=$fbink_cnt2|pany=$FB_PANY"
')
[ "$out496" = "rot=2|kept=1|fb=00000000ABCDEFGH|fbi=1|mis=ZZZZZZZZZZZZZZZZ|fbi2=0|pany=0" ] \
    && ok "#496: fw_fb_restore restores fb0/rotate first, writes at live yoffset, skips mismatched geom, normalizes empty pan ($out496)" \
    || bad "#496 mismatch: got [$out496]"

# ==============================================================================
# 4. #445: 下拉弹窗与调光缓存优化（fl.max / wm.max / warm.ok 预热 & 纯 shell light_step）
# ==============================================================================
out445=$(TDIR=$T REPO_DIR=$REPO_DIR sh -c '
    VD="$TDIR/vd4"; SYS="$TDIR/sys4"; W="$TDIR/w4"; X="$W/kfb"; LOG="$TDIR/vd4.log"
    mkdir -p "$VD/bin" "$SYS" "$X/ctl" "$TDIR/bin4"
    : > "$LOG"
    printf "#!/bin/sh\nexit 0\n" > "$VD/bin/vdminipanel"
    chmod +x "$VD/bin/vdminipanel"
    echo 10 > "$TDIR/fl4"; echo 6 > "$TDIR/wm4"
    : > "$TDIR/lipc.calls"
    cat > "$TDIR/bin4/lipc-get-prop" <<\EOF
#!/bin/sh
echo "$2" >> "$TDIR/lipc.calls"
case "$2" in
    flIntensity) cat "$TDIR/fl4" ;;
    flMaxIntensity) echo 24 ;;
    currentAmberLevel) cat "$TDIR/wm4" ;;
    maxAmberLevel) echo 24 ;;
esac
EOF
    cat > "$TDIR/bin4/lipc-set-prop" <<\EOF
#!/bin/sh
for a; do last=$a; done
case "$*" in
    *flIntensity*) echo "$last" > "$TDIR/fl4" ;;
    *currentAmberLevel*) echo "$last" > "$TDIR/wm4" ;;
esac
EOF
    chmod +x "$TDIR/bin4/lipc-get-prop" "$TDIR/bin4/lipc-set-prop"
    PATH="$TDIR/bin4:$PATH"; export PATH
    t() { :; }
    vd_timeout() { shift; "$@"; }
    numeric() { case "$1" in ""|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }
    . "$REPO_DIR/host/boot/lib/nativepanel.sh"
    echo 1 > "$X/native-panel"

    # 预热一次
    native_panel_prewarm
    sleep 1
    warm_file=$(cat "$W/warm.ok" 2>/dev/null || echo none)
    flmax_file=$(cat "$W/fl.max" 2>/dev/null || echo none)

    # 预热后清空 lipc 计数，连续 3 次 fl_up + 2 次 native_panel_has_warm
    : > "$TDIR/lipc.calls"
    native_panel_has_warm && hw=1 || hw=0
    native_panel_has_warm && hw2=1 || hw2=0
    native_panel_cmd fl_up
    native_panel_cmd fl_up
    native_panel_cmd fl_up
    c_warm=$(grep -c "^currentAmberLevel$" "$TDIR/lipc.calls" 2>/dev/null || true)
    c_flmax=$(grep -c "^flMaxIntensity$" "$TDIR/lipc.calls" 2>/dev/null || true)
    fl_end=$(cat "$TDIR/fl4")

    # 纯 shell light_step 解析（多行重复键取最后一行）
    printf "KFB_CONTRAST=1.3\nPANEL_LIGHT_STEP=1\nPANEL_LIGHT_STEP=3\n" > "$X/settings"
    ls_val=$(native_panel_light_step)

    echo "w=$warm_file|fm=$flmax_file|hw=$hw,$hw2|cw=$c_warm|cfm=$c_flmax|fl=$fl_end|ls=$ls_val"
')
[ "$out445" = "w=1|fm=24|hw=1,1|cw=0|cfm=0|fl=16|ls=3" ] \
    && ok "#445: prewarm + cached warm.ok/fl.max eliminate repeated lipc-get-prop and pure-shell light_step works ($out445)" \
    || bad "#445 mismatch: got [$out445]"

grep -q 'native_panel_prewarm' "$REPO_DIR/host/boot/lib/cmd.sh" \
    && grep -q 'minipanel\.touch' "$REPO_DIR/host/boot/stop.sh" \
    && ok "cmd.sh prewarms native panel cache and stop.sh cleans cache files" \
    || bad "missing prewarm wiring in cmd.sh or cleanup in stop.sh"

echo "=== day10_panel_fb_test: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
