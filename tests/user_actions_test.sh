#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# 用户手势动作（host/boot/lib/user-actions.sh）的名字校验、脚本加载和隔离。
# 用法：sh tests/user_actions_test.sh
set -u

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
HELPER="$REPO_DIR/host/boot/lib/user-actions.sh"
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0

ok()   { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf '  [FAIL] %s\n' "$1" >&2; }
expect() { # 描述 条件结果
    if [ "$2" = 0 ]; then ok "$1"; else bad "$1"; fi
}
wait_for() { # 文件：后台脚本马上写文件；有限自旋等待，不依赖 sleep
    _wf_i=0
    while [ ! -s "$1" ] && [ "$_wf_i" -lt 200000 ]; do _wf_i=$((_wf_i + 1)); done
    [ -s "$1" ]
}

VD=$T/vd
OUT=$T/out
POS=bl
mkdir -p "$VD/actions.d" "$T/outside" "$OUT"
. "$HELPER"

badge() { printf 'badge:%s\n' "$*" >> "$OUT/context"; }

cat > "$VD/actions.d/hello_1-test.sh" <<'EOF'
printf 'arg=%s\n' "$1" > "$OUT/call"
printf 'pos=%s vd=%s\n' "$POS" "$VD" >> "$OUT/call"
badge hello "$POS" "HELLO|你好"
return 0
EOF

user_action_run "user.hello_1-test"
expect "合法名字 user.hello_1-test 返回成功" "$?"
wait_for "$OUT/call"; expect "后台 source 执行了对应脚本" "$?"
wait_for "$OUT/context"; expect "脚本可调用 action.sh 传入的 badge 辅助函数" "$?"
grep -q '^arg=user\.hello_1-test$' "$OUT/call" 2>/dev/null
expect "脚本的 \$1 是完整动作名" "$?"
grep -q "^pos=bl vd=$VD\$" "$OUT/call" 2>/dev/null
expect "脚本看得到 POS 和 VD" "$?"
grep -q '^badge:hello bl HELLO|你好$' "$OUT/context" 2>/dev/null
expect "辅助函数看到原 POS 和参数" "$?"

cat > "$VD/actions.d/exit7.sh" <<'EOF'
echo ran >> "$OUT/exit-ran"
exit 7
EOF
printf 'before\n' > "$OUT/caller"
user_action_run user.exit7
expect "脚本 exit 不影响 user_action_run 的返回" "$?"
printf 'after\n' >> "$OUT/caller"
wait_for "$OUT/exit-ran"; expect "会 exit 的脚本仍被后台执行" "$?"
grep -q '^after$' "$OUT/caller" 2>/dev/null
expect "脚本 exit 没有结束调用者 shell" "$?"

cat > "$T/outside/escape.sh" <<'EOF'
echo BAD > "$OUT/escape"
EOF
for n in user. user.bad.name user.bad/name user.bad\\name 'user.bad name' 'user.bad;id' 'user.../outside/escape'; do
    rm -f "$OUT/escape"
    user_action_run "$n"
    [ "$?" = 1 ] || bad "非法名字应返回 1：$n"
    [ ! -e "$OUT/escape" ] || bad "非法名字执行了目录外脚本：$n"
done
[ ! -e "$OUT/escape" ]
expect "空名/点/斜杠/反斜杠/空格/分号都不能逃出 actions.d" "$?"

user_action_run user.missing
_rc=$?; [ "$_rc" = 1 ]; expect "找不到脚本时返回 1" "$?"
user_action_run daynight
_rc=$?; [ "$_rc" = 1 ]; expect "非 user.* 名字不由扩展处理" "$?"
VD_ACTIONS_DIR=$T/outside user_action_run user.escape >/dev/null
wait_for "$OUT/escape"; expect "VD_ACTIONS_DIR 可指定另一目录" "$?"

VD_ACTIONS_DIR=$VD/actions.d
rm -f "$OUT/call" "$OUT/context"
user_action_run user.hello_1-test
wait_for "$OUT/call"; expect "显式 VD_ACTIONS_DIR 正常工作" "$?"

printf '=== user_actions_test: PASS=%s FAIL=%s ===\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
