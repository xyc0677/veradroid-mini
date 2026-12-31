#!/bin/sh
# #485（KO3 默关 park -> stop）& #486（KT5 MT8110 4.9.77 翻页动画走 --swipe soft）：
#  1. KO3（models/ko3.conf + settings.sh）：493 MB 内存 + memory cgroup 存在时，KINDLE_UI=auto 解析为 stop（不再 park）；
#     其他 512 MB 机型（如 pw5）仍保持 park；用户显式在 settings.conf 设 KUI_PARK=1 时仍可覆盖；
#  2. KT5（models/kt5.conf + settings.sh + container.sh）：默认 KFB_SWIPE=soft，container.sh 传递 --swipe ${KFB_SWIPE:-1}。
# 用法：sh tests/ko3_kt5_model_test.sh   全过返回 0
set -eu
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  [PASS] $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  [FAIL] $1" >&2; }

S=$REPO_DIR/host/boot/lib/settings.sh
sh -n "$S" "$REPO_DIR/host/models/ko3.conf" "$REPO_DIR/host/models/kt5.conf" \
    && ok "sh -n settings.sh, ko3.conf, kt5.conf" || bad "sh -n failed"

grep -q '^KUI_PARK=0' "$REPO_DIR/host/models/ko3.conf" \
    && ok "#485 ko3.conf sets KUI_PARK=0" || bad "#485 ko3.conf missing KUI_PARK=0"
grep -q '^KFB_SWIPE=soft' "$REPO_DIR/host/models/kt5.conf" \
    && grep -q -- '--swipe ${KFB_SWIPE:-1}' "$REPO_DIR/host/boot/lib/container.sh" \
    && ok "#486 kt5.conf sets KFB_SWIPE=soft and container.sh passes --swipe" || bad "#486 kt5.conf/container.sh missing"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/cg" "$T/sys" "$T/w" "$T/vd/models" "$T/vd/boot"
echo 60 > "$T/cg/memory.swappiness"
printf 'MemTotal:       504832 kB\n' > "$T/meminfo"
cp "$REPO_DIR/host/models/ko3.conf" "$T/vd/models/"
cp "$REPO_DIR/host/models/kt5.conf" "$T/vd/models/"

run_model() { # $1=model $2=extra settings.conf
    rm -f "$T/sys/settings.conf" "$T/sys/kui-park.bad"
    echo "$1" > "$T/sys/model"
    [ -n "${2:-}" ] && printf '%s\n' "$2" > "$T/sys/settings.conf"
    SYS=$T/sys W=$T/w VD=$T/vd KUI_CG_ROOT=$T/cg VD_MEMINFO=$T/meminfo REPO_DIR=$REPO_DIR sh -c '
        t() { :; }
        . "$REPO_DIR/host/boot/lib/settings.sh"
        settings_defaults
        case "$(cat "$SYS/model")" in
            pw5|ks|ks2) KFB_DITHER=0; KFB_REAGL_MIN=50; KFB_CLEAN=600 ;;
            ko3) KUI_PARK=0 ;;
            kt5) KFB_SWIPE=soft ;;
        esac
        [ -f "$VD/models/$(cat "$SYS/model").conf" ] && . "$VD/models/$(cat "$SYS/model").conf"
        [ -f "$SYS/settings.conf" ] && . "$SYS/settings.conf"
        SINGLE_APP=com.tencent.weread.eink
        echo "$(kindle_ui_mode):${KUI_PARK}:${KFB_SWIPE:-unset}"
    '
}

out_ko3=$(run_model ko3 "")
[ "$out_ko3" = "stop:0:unset" ] \
    && ok "#485 KO3 default (493 MB + cgroup) resolves KINDLE_UI=auto -> stop ($out_ko3)" \
    || bad "#485 KO3 expected stop:0:unset, got [$out_ko3]"

out_ko3_ovr=$(run_model ko3 "KUI_PARK=1")
[ "$out_ko3_ovr" = "park:1:unset" ] \
    && ok "#485 KO3 user override KUI_PARK=1 still respected ($out_ko3_ovr)" \
    || bad "#485 KO3 override failed: [$out_ko3_ovr]"

out_pw5=$(run_model pw5 "")
[ "$out_pw5" = "park:1:unset" ] \
    && ok "#485 non-KO3 512 MB model (pw5) still defaults to park ($out_pw5)" \
    || bad "#485 pw5 unexpected: [$out_pw5]"

out_kt5=$(run_model kt5 "")
[ "$out_kt5" = "park:1:soft" ] \
    && ok "#486 KT5 sets KFB_SWIPE=soft ($out_kt5)" \
    || bad "#486 KT5 expected park:1:soft, got [$out_kt5]"

echo "=== ko3_kt5_model_test: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
