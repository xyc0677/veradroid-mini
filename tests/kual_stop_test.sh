#!/bin/sh
# R62 / 反馈 #462：KUAL 菜单“完全退出 VeraDroid Mini”（installer/kual/extensions/VeraDroid-Mini/stop.sh）。
#  静态：menu.json 有这一项、指向的脚本在、sh -n；卸载时 KUAL 目录清理名单里有 stop.sh；打包脚本整目录拷（不用另外登记）
#  行为（假的 $VD/boot/stop.sh、假的 fbink / eips，状态目录 / 挂载表 / 锁目录都换到临时目录）：
#   1 没在运行：不跑 stop.sh，提示“没有在运行”
#   2 冻结中：跑 stop.sh（tmpfs 副本，VD / 原因带过去），提示“已完全退出，可以放心插电脑”；提示用的是拷进锁目录的 fbink
#   3 运行中（$W/pid 活着）：同上
#   4 只剩系统盘挂着（leftover）：也跑 stop.sh
#   5 stop 以后系统盘还挂着：提示“系统盘还没放开，先重启 Kindle”
#   6 连点两下：stop.sh 只跑一次，第二下记“already stopping”、提示“正在退出”
#   7 锁是上次留下的（pid 早没了）：接管，照常停
#   8 别处的 stop.sh 正在跑：等它做完；做完已经干净就不再跑，提示“已完全退出”
#   9 没有能用的 fbink：eips 英文提示
#  10 没装：退出码 1
# 用法：sh tests/kual_stop_test.sh [要测的 sh]   全过返回 0
cd "$(dirname "$0")/.." || exit 2
SH=${1:-sh}
fails=0
ok() { echo "  ok   $*"; }
bad() { echo "  FAIL $*"; fails=$((fails + 1)); }
K=installer/kual/extensions/VeraDroid-Mini
SYSM=/mnt/base-us/system/veradroid-mini

echo "== static"
if ! command -v python3 >/dev/null 2>&1; then grep -q '"params": "/mnt/us/extensions/VeraDroid-Mini/stop.sh"' "$K/menu.json" && ok "menu.json: stop item (no python3: grep only)" || bad "menu.json stop item"; else
python3 -c "import json,sys; m=json.load(open('$K/menu.json')); it=m['items'][0]['items']; s=[i for i in it if i['params'].endswith('/VeraDroid-Mini/stop.sh')]; sys.exit(0 if len(s)==1 and '完全退出' in s[0]['name'] and len(set(i['priority'] for i in it))==len(it) else 1)" \
    && ok "menu.json: one 完全退出 item -> stop.sh, priorities unique" || bad "menu.json stop item"; fi
[ -f "$K/stop.sh" ] && $SH -n "$K/stop.sh" && ok "stop.sh exists, sh -n" || bad "stop.sh missing / syntax"
grep -q '"$uK/stop.sh"' host/boot/uninstall.sh && ok "uninstall.sh removes the KUAL stop.sh" || bad "uninstall.sh KUAL cleanup list"
grep -q 'cp -a "$REPO_DIR/installer/kual/extensions/VeraDroid-Mini"' builder/pack-mini.sh && grep -q 'cp -R "$REPO_DIR/installer/kual/extensions/VeraDroid-Mini"' builder/pack-kual-zips.sh \
    && ok "package / KUAL zip copy the whole extension dir" || bad "packaging no longer copies the whole dir"
grep -q 'VD_STOP_REASON=' "$K/stop.sh" && grep -q 'cp -f "$VD/boot/stop.sh" "$T/stop.sh"' "$K/stop.sh" && ok "runs a tmpfs copy of boot/stop.sh" || bad "tmpfs copy of stop.sh"

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export TLOG=$T/stop.calls FBLOG=$T/fb.log EIPSLOG=$T/eips.log
mkdir -p "$T/bin"
# 假 eips：记下参数
printf '#!/bin/sh\necho "$*" >> "$EIPSLOG"\n' > "$T/bin/eips"; chmod +x "$T/bin/eips"
# 假的 boot/stop.sh：记下谁调的，清掉冻结 / pid / 挂载（STUB_KEEP=1 时留着挂载）
mkvd() {
    rm -rf "$T/vd"; mkdir -p "$T/vd/boot" "$T/vd/bin"
    cat > "$T/vd/boot/stop.sh" <<'EOF'
#!/bin/sh
echo "called VD=$VD reason=$VD_STOP_REASON self=$0" >> "$TLOG"
sleep ${STUB_SLEEP:-0}
rm -f "$W_T/frozen" "$W_T/pid"
[ -n "$STUB_KEEP" ] || : > "$MNT_T"
EOF
    [ "$1" = nofb ] && return 0
    printf '#!/bin/sh\n[ "$1" = -e ] && exit 0\nfor a; do last=$a; done\necho "$0|$last" >> "$FBLOG"\n' > "$T/vd/bin/fbink"
    chmod +x "$T/vd/bin/fbink"
}
reset() {
    rm -rf "$T/w" "$T/lk" "$T/sb"; mkdir -p "$T/w" "$T/sb"
    : > "$TLOG"; : > "$FBLOG"; : > "$EIPSLOG"; : > "$T/mounts"; rm -f "$T/k.log" "$T/stop.pid"
    unset STUB_KEEP STUB_SLEEP
}
export W_T=$T/w MNT_T=$T/mounts
sed 's/"$(id -u 2>\/dev\/null)" != 0/"${FAKE_UID:-$(id -u)}" != 0/' "$K/stop.sh" > "$T/stop.sh"
tap() {
    FAKE_UID=0 VD=$T/vd VD_STOP_W=$T/w VD_STOP_T=$T/lk VD_STOP_MOUNTS=$T/mounts VD_STOP_SYSBLOCK=$T/sb VD_STOP_PIDF=$T/stop.pid \
        VD_STOP_NOTICE_S=0 VD_KUAL_LOG=$T/k.log PATH="$PATH:$T/bin" $SH "$T/stop.sh" </dev/null >/dev/null 2>&1
}
waitdone() { i=0; while [ -d "$T/lk" ] && [ $i -lt 100 ]; do sleep 0.2 2>/dev/null || sleep 1; i=$((i + 1)); done; [ ! -d "$T/lk" ]; }
calls() { grep -c '^called' "$TLOG" 2>/dev/null; }

echo "== 1 not running"
mkvd; reset; tap; waitdone || bad "1: worker did not finish"
[ "$(calls)" = 0 ] && ok "1: stop.sh not run" || bad "1: stop.sh ran $(calls)x"
grep -q '没有在运行' "$FBLOG" && ok "1: notice 没有在运行" || bad "1: notice: $(cat "$FBLOG")"
grep -q 'worker: not running' "$T/k.log" && ok "1: logged" || bad "1: log: $(cat "$T/k.log")"

echo "== 2 frozen"
mkvd; reset; touch "$T/w/frozen"; echo "/dev/loop1 $SYSM ext4 rw 0 0" > "$T/mounts"
tap; waitdone || bad "2: worker did not finish"
[ "$(calls)" = 1 ] && ok "2: stop.sh ran once" || bad "2: stop.sh ran $(calls)x"
grep -q "called VD=$T/vd reason=kual: full stop (frozen) self=$T/lk/stop.sh" "$TLOG" && ok "2: tmpfs copy, VD and reason passed" || bad "2: call: $(cat "$TLOG")"
grep -q '已完全退出' "$FBLOG" && grep -q '可以放心插电脑' "$FBLOG" && ok "2: notice 已完全退出 / 可以放心插电脑" || bad "2: notice: $(cat "$FBLOG")"
grep -q "^$T/lk/fbink|正在完全退出" "$FBLOG" && grep -q "^$T/lk/fbink|VeraDroid Mini 已完全退出" "$FBLOG" && ok "2: fbink copied to the lock dir and used" || bad "2: fbink used: $(cut -d'|' -f1 "$FBLOG" | sort -u)"
[ ! -d "$T/lk" ] && ok "2: lock dir removed" || bad "2: lock left"

echo "== 3 running"
mkvd; reset; sleep 30 & sp=$!; echo $sp > "$T/w/pid"; echo "/dev/loop1 $SYSM ext4 rw 0 0" > "$T/mounts"
tap; waitdone || bad "3: worker did not finish"; kill $sp 2>/dev/null
grep -q "reason=kual: full stop (running)" "$TLOG" && [ "$(calls)" = 1 ] && ok "3: stop.sh ran (running)" || bad "3: $(cat "$TLOG")"
grep -q '已完全退出' "$FBLOG" && ok "3: notice 已完全退出" || bad "3: notice"

echo "== 4 leftover mount only"
mkvd; reset; echo "/dev/loop1 $SYSM ext4 rw 0 0" > "$T/mounts"
tap; waitdone
grep -q "reason=kual: full stop (leftover)" "$TLOG" && ok "4: stop.sh ran (leftover)" || bad "4: $(cat "$TLOG")"
mkvd; reset; mkdir -p "$T/sb/loop3/loop"; echo /mnt/base-us/veradroid-mini-sys.img > "$T/sb/loop3/loop/backing_file"
tap; waitdone
grep -q "reason=kual: full stop (leftover)" "$TLOG" && ok "4: stop.sh ran (image still on a loop)" || bad "4b: $(cat "$TLOG")"

echo "== 5 still held after stop"
mkvd; reset; export STUB_KEEP=1; touch "$T/w/frozen"; echo "/dev/loop1 $SYSM ext4 rw 0 0" > "$T/mounts"
tap; waitdone; unset STUB_KEEP
grep -q '系统盘还没放开' "$FBLOG" && grep -q '重启 Kindle' "$FBLOG" && ok "5: notice: restart before USB" || bad "5: notice: $(cat "$FBLOG")"
grep -q '已完全退出' "$FBLOG" && bad "5: must not say fully stopped" || ok "5: no 已完全退出"

echo "== 6 double tap"
mkvd; reset; export STUB_SLEEP=3; touch "$T/w/frozen"; echo "/dev/loop1 $SYSM ext4 rw 0 0" > "$T/mounts"
tap; sleep 1; tap; waitdone || bad "6: worker did not finish"; unset STUB_SLEEP
[ "$(calls)" = 1 ] && ok "6: stop.sh ran once" || bad "6: stop.sh ran $(calls)x"
grep -q 'already stopping' "$T/k.log" && ok "6: second tap ignored" || bad "6: log: $(cat "$T/k.log")"
grep -q '正在退出，请稍候' "$FBLOG" && ok "6: notice 正在退出" || bad "6: notice: $(cat "$FBLOG")"

echo "== 7 stale lock"
mkvd; reset; mkdir -p "$T/lk"; echo "999999 1" > "$T/lk/pid"; touch "$T/w/frozen"
tap; waitdone
grep -q 'stale lock' "$T/k.log" && [ "$(calls)" = 1 ] && ok "7: stale lock taken over, stopped" || bad "7: $(cat "$T/k.log") / $(calls)"

echo "== 8 another stop.sh running"
mkvd; reset; touch "$T/w/frozen"; echo "/dev/loop1 $SYSM ext4 rw 0 0" > "$T/mounts"
( sleep 2; rm -f "$T/w/frozen"; : > "$T/mounts" ) & echo $! > "$T/stop.pid"
tap; waitdone || bad "8: worker did not finish"
grep -q 'waited for a running stop.sh' "$T/k.log" && ok "8: waited for it" || bad "8: log: $(cat "$T/k.log")"
[ "$(calls)" = 0 ] && ok "8: nothing left, stop.sh not run again" || bad "8: stop.sh ran $(calls)x"
grep -q '已完全退出' "$FBLOG" && ok "8: notice 已完全退出" || bad "8: notice: $(cat "$FBLOG")"

echo "== 9 no fbink -> eips"
mkvd nofb; reset; touch "$T/w/frozen"
if command -v fbink >/dev/null 2>&1 || command -v eips >/dev/null 2>&1 || [ -x /mnt/us/koreader/fbink ]; then ok "9: skipped (a real fbink / eips is on this machine)"; else
tap; waitdone
grep -q 'has stopped completely' "$EIPSLOG" && grep -q 'Safe to connect' "$EIPSLOG" && ok "9: eips English notice" || bad "9: eips: $(cat "$EIPSLOG")"
fi

echo "== 10 not installed"
rm -rf "$T/vd"; reset
FAKE_UID=0 VD=$T/vd VD_STOP_T=$T/lk VD_KUAL_LOG=$T/k.log PATH="$PATH:$T/bin" $SH -c "sed 's/sleep 5/:/' '$T/stop.sh' > '$T/stop2.sh'; sh '$T/stop2.sh'" </dev/null >/dev/null 2>&1; rc=$?
if [ -f /mnt/us/veradroid-mini/boot/stop.sh ]; then ok "10: skipped (installed here)"; else
[ "$rc" = 1 ] && grep -q 'not installed' "$T/k.log" && [ ! -d "$T/lk" ] && ok "10: rc 1, not installed" || bad "10: rc=$rc $(cat "$T/k.log")"
fi

echo "kual_stop_test: $([ $fails = 0 ] && echo PASS || echo "$fails FAILED")"
exit $fails
