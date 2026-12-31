#!/bin/sh
# #490：Mini 极速面板背光 / 暖光调节步进幅度可设（PANEL_LIGHT_STEP=1|2|3，默认 2，零破坏兼容老配置）。
#  1. settings.sh：默认 2；settings_apply 允许 1/2/3/default，拒绝非法值（0/5/abc）；settings_publish 写出 PANEL_LIGHT_STEP；
#  2. nativepanel.sh：native_panel_light_step 按 $X/settings -> $SYS/settings.conf -> 默认 2 解析；fl_up/fl_down/wm_up/wm_down 按步进调节；
#  3. tools/minipanel：panelcfg_test + touchmap_test 本机编译通过（-Wall -Wextra -Werror）；vdminipanel.c 使用 light_step；
#  4. android/MiniStub：MiniPanelActivity 提供 PANEL_LIGHT_STEP 切换按钮。
# 用法：sh tests/panel_light_step_test.sh   全过返回 0
set -eu
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  [PASS] $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  [FAIL] $1" >&2; }

S=$REPO_DIR/host/boot/lib/settings.sh
N=$REPO_DIR/host/boot/lib/nativepanel.sh
C=$REPO_DIR/tools/minipanel/vdminipanel.c
J=$REPO_DIR/android/MiniStub/src/com/veradroid/mini/MiniPanelActivity.java

sh -n "$S" && sh -n "$N" && ok "sh -n settings.sh & nativepanel.sh" || bad "sh -n failed"

# 1. C 端单测（本机编译器 -Wall -Wextra -Werror，编到临时目录不污染工作树）
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

if cc -std=gnu99 -Wall -Wextra -Werror -o "$T/touchmap_test" "$REPO_DIR/tools/minipanel/touchmap_test.c" \
   && "$T/touchmap_test" >/dev/null 2>&1 \
   && cc -std=gnu99 -Wall -Wextra -Werror -o "$T/panelcfg_test" "$REPO_DIR/tools/minipanel/panelcfg_test.c" \
   && "$T/panelcfg_test" >/dev/null 2>&1; then
    ok "tools/minipanel C tests (touchmap_test + panelcfg_test) passed"
else
    bad "tools/minipanel C tests failed"
fi

grep -q 'pcfg_resolve_light_step(' "$C" && grep -q 'light_step : -light_step' "$C" \
    && ok "vdminipanel.c resolves PANEL_LIGHT_STEP and applies ±light_step" \
    || bad "vdminipanel.c missing light_step wiring"

grep -q 'KfbBridge.applySetting("PANEL_LIGHT_STEP"' "$J" \
    && grep -q 's.get("PANEL_LIGHT_STEP")' "$J" \
    && grep -q '极速面板背光步进：±' "$J" \
    && ok "MiniPanelActivity reads, shows, and applies PANEL_LIGHT_STEP" \
    || bad "MiniPanelActivity missing PANEL_LIGHT_STEP UI"

# 2. 宿主 nativepanel.sh 与 settings.sh 实跑
mkdir -p "$T/w" "$T/x/ctl" "$T/sys" "$T/bin"

cat > "$T/bin/lipc-get-prop" <<'EOF'
#!/bin/sh
case "$2" in
    flIntensity) cat "$TDIR/fl" ;;
    flMaxIntensity) echo 24 ;;
    currentAmberLevel) cat "$TDIR/wm" ;;
    maxAmberLevel) echo 24 ;;
esac
EOF
cat > "$T/bin/lipc-set-prop" <<'EOF'
#!/bin/sh
for a; do last=$a; done
case "$*" in
    *flIntensity*) echo "$last" > "$TDIR/fl" ;;
    *currentAmberLevel*) echo "$last" > "$TDIR/wm" ;;
esac
EOF
chmod +x "$T/bin/lipc-get-prop" "$T/bin/lipc-set-prop"

out=$(TDIR=$T W=$T/w X=$T/x SYS=$T/sys REPO_DIR=$REPO_DIR PATH="$T/bin:$PATH" sh -c '
    t() { :; }
    vd_timeout() { shift; "$@"; }
    numeric() { case "$1" in ""|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }
    . "$REPO_DIR/host/boot/lib/nativepanel.sh"

    # 老配置无 PANEL_LIGHT_STEP -> 默认 2
    echo "KFB_CONTRAST=1.3" > "$SYS/settings.conf"
    echo 10 > "$TDIR/fl"; echo 8 > "$TDIR/wm"
    s0=$(native_panel_light_step)
    native_panel_cmd fl_up; f0=$(cat "$TDIR/fl")
    native_panel_cmd wm_down; w0=$(cat "$TDIR/wm")

    # 设为 1（写进 $X/settings）
    echo "PANEL_LIGHT_STEP=1" > "$X/settings"
    s1=$(native_panel_light_step)
    native_panel_cmd fl_up; f1=$(cat "$TDIR/fl")
    native_panel_cmd wm_down; w1=$(cat "$TDIR/wm")

    # 设为 3
    echo "PANEL_LIGHT_STEP=3" > "$X/settings"
    s3=$(native_panel_light_step)
    native_panel_cmd fl_down; f3=$(cat "$TDIR/fl")
    native_panel_cmd wm_up; w3=$(cat "$TDIR/wm")

    # 非法值 -> 回退默认 2
    echo "PANEL_LIGHT_STEP=9" > "$X/settings"
    sbad=$(native_panel_light_step)

    echo "$s0:$f0:$w0 $s1:$f1:$w1 $s3:$f3:$w3 $sbad"
')
[ "$out" = "2:12:6 1:13:5 3:10:8 2" ] \
    && ok "nativepanel_cmd steps fl/wm by default 2, 1, 3 and falls back to 2 on invalid ($out)" \
    || bad "nativepanel_cmd step mismatch: got [$out]"

# 3. settings.sh settings_apply 白名单与持久化
out2=$(W=$T/w X=$T/x SYS=$T/sys VD=$T/vd REPO_DIR=$REPO_DIR sh -c '
    mkdir -p "$VD/models" "$X/ctl"
    t() { :; }
    alive() { return 1; }
    single_app_active() { return 1; }
    rot_deg() { echo 0; }
    . "$REPO_DIR/host/boot/lib/settings.sh"
    settings_defaults
    d0=$PANEL_LIGHT_STEP
    printf "PANEL_LIGHT_STEP=1\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1 || true
    v1=$(sed -n "s/^PANEL_LIGHT_STEP=//p" "$SYS/settings.conf" | tail -n 1)
    printf "PANEL_LIGHT_STEP=9\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1 || true
    v_after_bad=$(sed -n "s/^PANEL_LIGHT_STEP=//p" "$SYS/settings.conf" | tail -n 1)
    printf "PANEL_LIGHT_STEP=3\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1 || true
    v3=$(sed -n "s/^PANEL_LIGHT_STEP=//p" "$SYS/settings.conf" | tail -n 1)
    printf "PANEL_LIGHT_STEP=default\n" > "$X/ctl/settings.new"
    settings_apply >/dev/null 2>&1 || true
    vdef=$(sed -n "s/^PANEL_LIGHT_STEP=//p" "$SYS/settings.conf" | tail -n 1)
    echo "$d0:$v1:$v_after_bad:$v3:${vdef:-none}"
')
[ "$out2" = "2:1:1:3:none" ] \
    && ok "settings_apply persists 1/3, rejects 9, clears on default ($out2)" \
    || bad "settings_apply mismatch: got [$out2]"

echo "=== panel_light_step_test: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
