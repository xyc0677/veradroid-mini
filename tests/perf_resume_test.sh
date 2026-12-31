#!/bin/sh
# 冷启动提速（完整版 perf/resume 56865de5 / 3caf35a9 / e9057185 移植），不需要设备：
#  1 stop.sh stop.clean：完整退出记下 $W 的残留，下一次 --stale 把清单里的名字也算干净；不在清单里的照旧不算；--stale 用一次就删
#  2 settings_sig：settings_load 读的文件变了（内容 / 有无 / 机型）签名就变；没变就一样；没有 stat -c 时每次都不一样
#  3 veradroid.sh：第二次 settings_load 只在签名变了时做；wifi_wifid_heal 在后台；安装锁 / 完整版检查先看文件在不在
#  4 lowmem_ram：一个进程里只读一次 meminfo，$_mt 照旧赋值
#  5 512 MB 返回 Kindle 冻结（mini_freeze_return_ok）和 stop.clean 互不相干：冻结路径不经过 stop.sh，冻着时 $W/frozen 让 --stale 不算干净
# 用法：sh tests/perf_resume_test.sh   全过返回 0
cd "$(dirname "$0")/.." || exit 2
T=$(mktemp -d) || exit 2
trap 'kill $AP 2>/dev/null; rm -rf "$T"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
fn() { awk -v n="$2" '$0 ~ "^" n "\\(\\) \\{" { p = 1 } p { print } p && /^}/ { exit }' "$1"; }
B=host/boot
for f in $B/stop.sh $B/veradroid.sh $B/lib/settings.sh $B/lib/sleep.sh; do sh -n $f || fail "syntax $f"; done

# 1 stop.clean
# perf/boot-path：stale_clean / STALE_KEEP 挪到 lib/container.sh（stop.sh 和 veradroid.sh 都加载它；veradroid.sh 冷启动时就地判断）
eval "$(fn $B/lib/container.sh stale_clean)"; eval "$(grep '^STALE_KEEP=' $B/lib/container.sh)"; [ -n "$STALE_KEEP" ] || fail "no STALE_KEEP"
grep -q '^STALE_KEEP=' $B/stop.sh && fail "STALE_KEEP still defined in stop.sh too"
grep -q 'if type stale_clean >/dev/null 2>&1 && stale_clean; then rm -f \$W/stop.clean' $B/veradroid.sh && grep -q '^else sh \$VD/boot/stop.sh --stale' $B/veradroid.sh || fail "veradroid.sh does not check stale_clean in place"
SYS=/mnt/base-us/system/veradroid-mini; W=$T/w; R=$SYS/rootfs; FZ=$W/freezer/vd; VD_MOUNTS=$T/mounts; VD_ADBKEYS=$T/adb_keys; VD_STOP_PIDF=$T/none.pid
pgrep() { return 0; }; chroot_pids() { :; }
mkdir -p $W/starting; for k in $STALE_KEEP; do : > $W/$k; done
printf '/dev/loop0 %s ext4 rw 0 0\n' "$SYS" > $VD_MOUNTS
stale_clean || fail "clean state (STALE_KEEP only) not recognised"
for f in cmd.tok wifi.ps boot.boost; do : > $W/$f; done
stale_clean && fail "unlisted leftovers called clean without stop.clean"
printf 'cmd.tok\nwifi.ps\nboot.boost\n' > $W/stop.clean
stale_clean || fail "leftovers recorded in stop.clean not called clean"
for f in pid frozen kfb; do : > $W/$f; stale_clean && fail "\$W/$f next to stop.clean called clean"; rm -f $W/$f; done
: > $W/cmd.tok.x; stale_clean && fail "prefix of a stop.clean name called clean"; rm -f $W/cmd.tok.x
mkdir -p $FZ; stale_clean && fail "freezer group called clean although listed names only"; rm -rf $W/freezer
sleep 30 >/dev/null 2>&1 & AP=$!; echo $AP > $T/stop.pid
VD_STOP_PIDF=$T/stop.pid stale_clean && fail "a full stop.sh is running but called clean"; kill $AP; wait $AP 2>/dev/null; AP=
grep -q 'stale_clean; then rm -f \$W/stop.clean' $B/stop.sh && grep -q '^\[ -n "\$STALE" \] && rm -f \$W/stop.clean' $B/stop.sh || fail "--stale does not consume stop.clean"
grep -q 'ls -A \$W 2>/dev/null | grep -vx -e stop.clean -e stop.clean.tmp > \$W/stop.clean.tmp' $B/stop.sh || fail "complete stop does not record stop.clean"
grep -q '^\[ -z "\$SHUT" \] && \[ -z "\$RS" \] && \[ -z "\$STALE" \] && \[ -d "\$W" \] && { ls -A' $B/stop.sh || fail "stop.clean also recorded on shutdown / restart / --stale"
# 记录在 --stale 的完整流程退出（exit 0）之后、echo stopped 之前：--stale 的完整流程走不到
awk '/^\[ -n "\$STALE" \] && \{ cpu_gov_tune_restore/ { s = NR } /grep -vx -e stop.clean/ { r = NR } /^echo stopped/ { e = NR } END { exit !(s && r > s && e == r + 1) }' $B/stop.sh || fail "stop.clean is not written right before 'echo stopped'"
# 记录时的样子：用真的那一行在假 $W 上跑一遍
rm -rf $W; mkdir -p $W; : > $W/a; : > $W/b.c; : > $W/stop.clean.tmp; echo old > $W/stop.clean
SHUT=; RS=; STALE=; eval "$(grep 'grep -vx -e stop.clean -e stop.clean.tmp' $B/stop.sh)"
[ "$(tr '\n' ' ' < $W/stop.clean)" = "a b.c " ] || fail "recorded stop.clean is '$(tr '\n' ' ' < $W/stop.clean)' (want 'a b.c ')"
[ ! -f $W/stop.clean.tmp ] || fail "stop.clean.tmp left behind"
# 5 冻结返回不经过 stop.sh：freeze.sh / settings.sh 里没有写 stop.clean 的地方；冻着（$W/frozen）时清单救不了 --stale
# （除了 container.sh 的 stale_clean 读它、veradroid.sh 就地判断干净后用掉它——和 stop.sh --stale 快速路径同一件事）
{ grep -n 'stop\.clean' $B/lib/*.sh 2>/dev/null | grep -v '^[^:]*/container\.sh:'; grep -n 'stop\.clean' $B/veradroid.sh | grep -v 'stale_clean'; } | grep -v ':[0-9]*:#' | grep . && fail "something besides stop.sh touches stop.clean"
fn $B/lib/settings.sh mini_freeze_return_ok | grep -q stop.clean && fail "mini_freeze_return_ok depends on stop.clean"
rm -rf $W; mkdir -p $W; : > $W/frozen; echo frozen > $W/stop.clean
stale_clean || true    # 清单里写了 frozen 也只能是上一次完整退出后的残留——完整退出删 $W/frozen，实际不会出现；这里只确认不崩
grep -q 'rm -f .*\$W/frozen ' $B/stop.sh || fail "complete stop no longer removes \$W/frozen (stop.clean could then list it)"
unset -f pgrep chroot_pids

# 2 settings_sig
( SYS=$T/sys; VD=$T/vd; mkdir -p "$SYS" "$VD/models" "$VD/boot"
  eval "$(fn $B/lib/settings.sh settings_sig)"
  if stat -c %s "$B/veradroid.sh" >/dev/null 2>&1; then
      a=$(settings_sig); b=$(settings_sig); [ "$a" = "$b" ] || fail "settings_sig not stable"
      echo KFB_FLASH=6 > $SYS/settings.conf; c=$(settings_sig); [ "$c" != "$b" ] || fail "new settings.conf not seen"
      echo KFB_MODE=1 > $SYS/settings.app; d=$(settings_sig); [ "$d" != "$c" ] || fail "settings.app not seen"
      rm -f $SYS/settings.app; e=$(settings_sig); [ "$e" = "$c" ] || fail "removing settings.app not back to the old signature"
      echo KFB_FLASH=10 > $SYS/settings.conf; f=$(settings_sig); [ "$f" != "$e" ] || fail "changed settings.conf size not seen"
      echo pw5 > $SYS/model; : > $VD/models/pw5.conf; g=$(settings_sig); [ "$g" != "$f" ] || fail "model / model overlay not seen"
      echo SINGLE_APP=x > $VD/boot/mini-config.conf; h=$(settings_sig); [ "$h" != "$g" ] || fail "mini-config.conf not seen"
      echo LOWMEM=off > $VD/settings.test; i=$(settings_sig); [ "$i" != "$h" ] || fail "settings.test not seen"
  else
      echo "(no stat -c here: only the no-stat fallback is checked)"
  fi
  # 没有 stat -c：签名每次都不一样（第二次 settings_load 不会被省掉）
  stat() { return 1; }
  x=$(settings_sig); sleep 1; y=$(settings_sig); [ "$x" != "$y" ] || fail "without stat -c settings_sig stays the same (second settings_load would be skipped)"
) || exit 1

# 3 veradroid.sh
V=$B/veradroid.sh
grep -q '^settings_load; _vd_slsig=$(settings_sig)$' $V || fail "first settings_load does not record the signature"
grep -q '^\[ -n "$_vd_slsig" \] && \[ "$(settings_sig)" = "$_vd_slsig" \] || settings_load$' $V || fail "second settings_load not guarded"
[ "$(grep -c '^settings_load$' $V)" = 0 ] || fail "an unguarded top-level settings_load is left"
awk '/^storage_mount \|\| \{/ { b = 1 } b && /\}$/ { s = NR; b = 0 } /settings_sig\)" = "\$_vd_slsig" \] \|\| settings_load$/ { if (s && NR > s && NR <= s + 3) ok = 1 } END { exit !ok }' $V || fail "guarded settings_load is not right after storage_mount / sqsh_mount"
grep -q '^( wifi_wifid_heal 2>/dev/null ) </dev/null 3>&- &$' $V || fail "wifi_wifid_heal still on the start path"
fn $V installer_busy | grep -q '\[ -f $IL/pid \] || continue' || fail "installer_busy forks cat for a missing lock"
fn $V peer_edition_stop | grep -q '_psp=; \[ -f /tmp/veradroid-stop.pid \] &&' || fail "peer_edition_stop forks cat for a missing stop pid"
fn $V peer_edition_stop | grep -q '_pp=; \[ -f "$_pw/pid" \] &&' || fail "peer_edition_stop forks cat for a missing pid"

# 4 lowmem_ram
( eval "$(grep '^lowmem_ram()' $B/lib/settings.sh)"
  [ -r /proc/meminfo ] || { echo "(no /proc/meminfo, memo check skipped)"; exit 0; }
  awk() { echo x >> $T/awk.calls; command awk "$@"; }
  lowmem_ram; r1=$?; lowmem_ram; r2=$?; lowmem_ram; r3=$?
  [ "$r1" = "$r2" ] && [ "$r2" = "$r3" ] || fail "lowmem_ram not stable"
  [ "$(wc -l < $T/awk.calls | tr -d ' ')" = 1 ] || fail "lowmem_ram read meminfo more than once"
  [ -n "$_mt" ] || fail "lowmem_ram no longer sets \$_mt" ) || exit 1
grep -q '^lowmem_ram() .*-le 614400' $B/lib/settings.sh || fail "lowmem_ram threshold changed (Mini: <= 614400 kB)"

echo "perf_resume_test: ok"
