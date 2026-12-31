#!/bin/bash
# ldfull.sh <machine> <tag> [bundle]: whole-system check of one kernel's vdloop.ko from the repo kmod tree.
# boot Android (default switches) -> right module really loaded -> write/verify -> return to Kindle -> re-enter -> verify -> stop -> fsck -> verify via plain loop
# bundle: the machine has no Mini yet; install the offline package first (inside this run's own overlay). Runs ON the build host, needs ld-hold.
# Put this script and test.tgz (a Mini boot package whose boot/kmod passes tests/boot_pkg_kmod_test.sh) in $LD_DIR.
# CAP=<MB> size of the write test; LK=0 vdloop off (control: "on-loopd" then fails by design); LIVEREBOOT=1 reboot the machine while
# Android runs, check the data, stop there; REBOOTCHK=1 also reboot with the image on vdloop at the end.
M=$1; T=$2; BUNDLE=$3
D=${LD_DIR:-$WORK/ld-build/r4}; QA=$WORK/qa; cd $D
VD=/mnt/base-us/veradroid-mini; SYS=/mnt/base-us/system/veradroid-mini; IMG=/mnt/base-us/veradroid-mini-sys.img; W=/dev/shm/veradroid-mini
nq() { pgrep -f '^[^ ]*qemu-system-' | wc -l; }
say() { echo "[$(date +%T)] $*"; }
res() { echo "RESULT $M $1: $2"; }
finish() { mkdir -p $QA/run-$T; touch $QA/run-$T/stop; wait $h 2>/dev/null; tail -1 $T.hold; say "END $M"; exit; }
while [ "$(nq)" -ge 5 ]; do sleep 300; done
say "START $M ($(nq) qemu running)"; rm -rf $QA/run-$T
EMU_MAX=5 EMU_WAIT_S=36000 bash $QA/../ld-build/ld-hold.sh $M $T 2 > $T.hold 2>&1 < /dev/null & h=$!
while [ ! -f $QA/run-$T/up ] && kill -0 $h 2>/dev/null; do sleep 3; done
grep -q SSH_READY $T.hold || { res start "NOT_REACHED no ssh"; cat $T.hold; tail -5 $QA/$T-qemu.log; finish; }
E=$(cat $QA/run-$T/ssh); F=0
# five ssh failures in a row = the machine is dead: report it, keep the serial tail, stop
r() { timeout ${RT:-300} $E -n "$*"; local c=$?; case $c in 255|124) echo x >> $T.sshfail;; *) rm -f $T.sshfail;; esac; return $c; }
dead() { [ "$(cat $T.sshfail 2>/dev/null | wc -l)" -ge 5 ] || return 1; res $1 "FAIL machine stopped answering ssh"; echo "--- serial"; tail -60 $QA/$T-qemu.log | cut -c1-240; cp $QA/$T-qemu.log $D/$T-dead-serial.log; finish; }
rm -f $T.sshfail
sleep 30; awake() { r 'lipc-set-prop com.lab126.powerd preventScreenSaver 1; rm -f /var/local/upstart/lab126_gui.restarts /var/run/upstart/lab126_gui.restarts' > /dev/null 2>&1; }   # and 3 failed starts of the emulated Kindle UI reboot the machine
( while sleep 45; do [ -f $QA/run-$T/stop ] && exit; RT=40 awake; done ) < /dev/null > /dev/null 2>&1 & awake   # an idle Kindle goes to suspend: ssh dies
say "kernel $(r 'uname -rv'); $(r 'df -k /mnt/base-us | tail -1')"
if [ -n "$BUNDLE" ]; then
    say "install offline package"; r "ls /mnt/base-us; du -sk /mnt/base-us/veradroid* /mnt/base-us/system/veradroid* 2>/dev/null; grep veradroid /proc/mounts"
    r "rm -rf $VD $SYS $IMG /mnt/base-us/veradroid-sys.img $W; df -k /mnt/base-us | tail -1"
    timeout 900 $E "tar -xzf - -C /mnt/base-us" < $BUNDLE || { res install "FAIL unpack"; r "df -k /mnt/base-us|tail -1"; finish; }
    r "set -e; dd if=/dev/zero of=$IMG bs=1048576 count=384 2>/dev/null; mkfs.ext3 -F -q -N 16384 $IMG || mke2fs -F -q -j $IMG; mkdir -p $SYS; mount -o loop $IMG $SYS; mkdir -p $SYS/rootfs $SYS/data $SYS/apks; tar -xzf $VD/veradroid-mini-rootfs.tar.gz -C $SYS/rootfs; sync; umount $SYS; for b in /sys/block/loop*/loop/backing_file; do grep -q mini-sys \$b 2>/dev/null || continue; n=\${b#/sys/block/loop}; n=\${n%%/*}; losetup -d /dev/loop\$n 2>/dev/null || losetup -d /dev/loop/\$n; done; echo STAGED_OK" | grep STAGED_OK || { res install "FAIL stage"; finish; }
fi
echo "image before the run: $(r "e2fsck -fn $IMG 2>&1 | tail -1")"
r "rm -rf $VD/boot $W; mkdir -p $VD/state; rm -f $VD/state/loop-kmod*; [ '${LK:-1}' = 1 ] || echo 0 > $VD/state/loop-kmod"
$E "tar -xzf - -C $VD" < test.tgz
r "echo before: mounts=\$(grep -c ' $SYS ' /proc/mounts) vdloop_loaded=\$(grep -c '^vdloop ' /proc/modules)"
say "matching module dirs:"
r "R=\$(uname -r); V=\$(uname -v); for d in $VD/boot/kmod/extra/\$R/*/; do s=\$(basename \$d); for u in $VD/boot/kmod/\$R/\$s/uname-v $VD/kmod/\$R/\$s/uname-v; do [ -f \$u ] && grep -qxF -- \"\$V\" \$u && echo \"  \$s via \${u#$VD/} \$(md5sum \$d/vdloop.ko | cut -c1-12)\"; done; done; [ -f $VD/boot/kmod/extra/\$R/vdloop.ko ] && echo \"  generic \$(md5sum $VD/boot/kmod/extra/\$R/vdloop.ko | cut -c1-12)\""
waitboot() { for i in $(seq 1 200); do [ "$(r "[ -f $W/booted ] && echo Y" 2>/dev/null)" = Y ] && return 0; dead boot; sleep 4; done; return 1; }
r "echo 8 > /proc/sys/kernel/printk; echo 1 > /proc/sys/kernel/sysrq 2>/dev/null; (while :; do echo \"<4>ldmon up=\$(cut -d' ' -f1 /proc/uptime) load=\$(cut -d' ' -f1-4 /proc/loadavg) \$(awk '/^(MemFree|Cached|Dirty|Writeback|SwapFree):/{printf \"%s%s \",\$1,\$2}' /proc/meminfo) D=\$(cat /proc/[0-9]*/status 2>/dev/null | awk '/^Name/{n=\$2} /^State/{if(\$2==\"D\")printf \"%s,\",n}')\" > /dev/kmsg; sleep 30; done) < /dev/null > /dev/null 2>&1 &"
r "nohup sh $VD/boot/veradroid.sh > /tmp/ld-mini.log 2>&1 < /dev/null &"
if waitboot; then res boot "PASS uptime=$(r 'cut -d" " -f1 /proc/uptime')"; else res boot "FAIL not completed in 800 s"; r "tail -40 $SYS/veradroid.log; tail -10 /tmp/ld-mini.log; dmesg | grep -i vdloop | tail; grep ' $SYS ' /proc/mounts"; finish; fi
sleep 15
r "grep -a 'vdloop\|storage: mounted' $SYS/veradroid.log | tail -6; dmesg | grep vdloop | tail -6; grep '^vdloop ' /proc/modules; grep ' $SYS ' /proc/mounts; for b in /sys/block/loopd*/loop; do m=\$(cat \$b/vd_mode); [ \$m = 0 ] || echo \"\$b mode=\$m dio=\$(cat \$b/dio) \$(cat \$b/backing_file)\"; done"
d=$(r "grep ' $SYS ' /proc/mounts | grep -c '^/dev/loopd'")
[ "${d:-0}" -ge 1 ] && res on-loopd PASS || res on-loopd "FAIL $d"
L=/var/local/ld.md5   # the checksum list: not on the user store, which the run can fill (ko3-5182 template: 135 MB free, list came out empty, every count 0)
r "rm -f $L"
ver() { RT=1200 r "sync; echo 3 > /proc/sys/vm/drop_caches; cd $1/data/ldtest && md5sum -c $L 2>/dev/null | grep -c ': OK\$'"; }
MB=$(r "df -k $SYS | tail -1 | awk '{a=int(\$4/1024/3); if(a>${CAP:-128})a=${CAP:-128}; print a}'")
N=$(RT=1800 r "mkdir -p $SYS/data/ldtest; cd $SYS/data/ldtest; i=0; t=0; while [ \$t -lt $MB ]; do dd if=/dev/urandom of=f\$i bs=1048576 count=8 2>/dev/null; i=\$((i+1)); t=\$((t+8)); done; sync; md5sum f* > $L; echo \$i")
# a failed count alone does not say whether the data or the checksum list is wrong: show both
why() { r "df -k /mnt/base-us $1 | tail -2; ls -la $L; wc -l < $L; ls -la $1/data/ldtest | head -5; cd $1/data/ldtest && md5sum -c $L 2>&1 | head -4; md5sum f0; head -1 $L"; }
v=$(ver $SYS); [ -n "$N" ] && [ "$N" -ge 1 ] && [ "$v" = "$N" ] && res readwrite "PASS $v/$N files, ${MB} MB" || { res readwrite "FAIL $v/$N files, ${MB} MB"; why $SYS; }
if [ "$LIVEREBOOT" = 1 ]; then
    say "whole-machine reboot while Android runs (vdloop ${LK:-1})"; r "sync; df -i $SYS | tail -1; grep ' $SYS ' /proc/mounts"
    b0=$(r "cat /proc/sys/kernel/random/boot_id"); r "(sleep 2; reboot) > /dev/null 2>&1 < /dev/null &"; b1=
    for i in $(seq 1 60); do sleep 10; b1=$(RT=20 r "cat /proc/sys/kernel/random/boot_id" 2>/dev/null); [ -n "$b1" ] && [ "$b1" != "$b0" ] && break; b1=; done; rm -f $T.sshfail; sleep 40
    echo "rebooted=${b1:+yes}"; r "ls -la $IMG; grep mini /proc/mounts; echo '-- fsck before replay'; e2fsck -fn $IMG 2>&1 | tail -4; echo '-- features'; dumpe2fs -h $IMG 2>&1 | grep -E 'features|state|Free blocks|Free inodes|Last write|Mount count'; mkdir -p /tmp/ro; echo '-- ro mount'; mount -t ext4 -o loop,ro $IMG /tmp/ro 2>&1 | head -2; dmesg | tail -3; umount /tmp/ro 2>/dev/null; echo '-- rw mount'; mount -t ext4 -o loop $IMG /tmp/ro; dmesg | tail -3; df -i /tmp/ro | tail -1"
    v=$(RT=1200 r "cd /tmp/ro/data/ldtest && md5sum -c $L 2>/dev/null | grep -c ': OK\$'"); f=$(r "cd /; umount /tmp/ro; e2fsck -fn $IMG > /tmp/f2 2>&1; echo rc=\$?"); r "tail -1 /tmp/f2"
    [ -n "$b1" ] && [ "$v" = "$N" ] && [ "$f" = "rc=0" ] && res live-reboot "PASS $v/$N after journal replay, fsck clean" || res live-reboot "FAIL rebooted=${b1:+yes} files=$v/$N fsck=$f"
    finish
fi
# which way "return to Kindle" will go on this machine (frozen or full exit) and why
r "export VD=$VD; . $VD/boot/lib/common.sh > /dev/null 2>&1; . $VD/boot/lib/settings.sh; settings_load > /dev/null 2>&1; echo \"return settings: RETURN_MODE=\$RETURN_MODE forced=\$RETURN_MODE_FORCED SINGLE_APP=\$SINGLE_APP kindle_ui=\$(kindle_ui_mode) lowmem=\$(lowmem && echo y || echo n) mini_freeze_ok=\$(mini_freeze_return_ok && echo y || echo n) submodel=\$(model_sub 2>/dev/null) memtotal=\$(awk '/^MemTotal/{print \$2}' /proc/meminfo) nspid=\$([ -e /proc/self/ns/pid ] && echo y || echo n) fzmode=\$(cat $W/fzmode 2>/dev/null)\"; grep '^RETURN_MODE\|^SINGLE_APP\|^KINDLE_UI\|^LOWMEM' $SYS/settings.conf 2>/dev/null"
awake; TH=$(r "grep -ac '\] thawed' $SYS/veradroid.log"); say "return to Kindle"; P=$(r "cat $W/pid")
for i in $(seq 1 60); do r "grep -aq 'after_boot: VeraIME\|time format' $SYS/veradroid.log" && break; dead settle; sleep 5; done
r "cd /; setsid sh $VD/boot/action.sh eb kindle < /dev/null > /dev/null 2>&1 &"; k=
for i in $(seq 1 60); do k=$(r "if [ -f $W/frozen ]; then echo frozen; elif ! kill -0 $P 2>/dev/null; then echo exited; fi" 2>/dev/null); [ -n "$k" ] && break; dead return; sleep 3; done
r "echo '-- how the return went:'; for f in $SYS/veradroid.log $SYS/veradroid.log.1 $SYS/veradroid.log.old; do [ -f \$f ] && grep -a 'return to kindle\|freeze\|frozen\|stopping Android\|usb' \$f | tail -8; done; tail -4 /dev/shm/veradroid-mini-actions.log 2>/dev/null" | cut -c1-260
sleep 25
[ -n "$k" ] && res return "PASS ($k after ~$((i*3)) s)" || { res return "FAIL still in Android after the wait"; r "tail -8 $SYS/veradroid.log; tail -5 /dev/shm/veradroid-mini-actions.log; ls -la $W/exit.ack $W/exiting $W/cmd.pid; cat $W/pid $W/cmd.pid; ps | grep '[v]eradroid.sh\|[a]ction.sh'; free; uptime"; finish; }
awake; say "re-enter"; r "nohup sh $VD/boot/veradroid.sh > /tmp/ld-mini2.log 2>&1 < /dev/null &"; ok=0
for i in $(seq 1 200); do
    g=$(r "p=\$(cat $W/pid 2>/dev/null); kill -0 \$p 2>/dev/null || exit 0; [ ! -f $W/frozen ] && [ ! -d $W/thawing ] || exit 0; [ \$(grep -ac '\] thawed' $SYS/veradroid.log) -gt ${TH:-0} ] || [ \$p != $P -a -f $W/booted ] || exit 0; chroot /proc/\$p/root /system/bin/sh -c 'export PATH=/system/bin ANDROID_ROOT=/system ANDROID_DATA=/data; getprop sys.boot_completed; service check package'" 2>&1)
    case "$g" in *1*found*) case "$g" in *"not found"*) ;; *) ok=1; break ;; esac ;; esac; [ $((i%15)) = 0 ] && { awake; echo "poll $i: $g"; }; dead reenter; sleep 4; done
sleep 10; [ $ok = 1 ] && res reenter "PASS same_init=$([ "$P" = "$(r "cat $W/pid")" ] && echo yes || echo no)" || { res reenter "FAIL"; r "tail -30 $SYS/veradroid.log; tail -5 /tmp/ld-mini2.log"; }
r "dd if=/dev/urandom of=$SYS/data/ldtest/g0 bs=1048576 count=8 2>/dev/null; cd $SYS/data/ldtest; md5sum g0 >> $L; sync"
v=$(ver $SYS); [ "$v" = "$((N+1))" ] && res verify-after-reenter "PASS $v/$((N+1))" || res verify-after-reenter "FAIL $v/$((N+1))"
awake; say "stop, fsck, plain loop"
r "sh $VD/boot/stop.sh > /tmp/ld-stop.log 2>&1; echo stop rc=\$?; sleep 3; echo mounts=\$(grep -c ' $SYS' /proc/mounts); for l in /sys/block/loop*/loop/backing_file; do grep -H mini-sys \$l 2>/dev/null; done"
r "cd /; for i in 1 2 3 4 5; do for m in \$(awk '\$2 ~ \"^$SYS\" {print \$2}' /proc/mounts | sort -r); do umount \$m 2>/dev/null; done; grep -q ' $SYS' /proc/mounts || break; sleep 2; done; for b in /sys/block/loop*/loop/backing_file; do grep -q 'mini-sys\|system.sqsh' \$b 2>/dev/null || continue; n=\${b#/sys/block/}; n=\${n%%/*}; losetup -d /dev/\$n 2>/dev/null || losetup -d /dev/loop/\${n#loop}; done; echo left mounts=\$(grep -c ' $SYS' /proc/mounts) loops=\$(cat /sys/block/loop*/loop/backing_file 2>/dev/null | grep -c mini-sys)"
r "for x in /sys/block/loopd*/loop; do echo \$x mode=\$(cat \$x/vd_mode); done"
n=$(r "for x in /sys/block/loopd*/loop; do [ \$(cat \$x/vd_mode) = 0 ] && { echo /mnt/base-us/no-such.img > \$x/vd_attach; break; }; done 2>/dev/null; dmesg | grep -c 'vdloop: cannot open /mnt/base-us/no-such.img'")
[ "${n:-0}" -ge 1 ] && res module "PASS the loaded module is the repo build" || res module "FAIL no repo-build message ($n)"
f=$(r "e2fsck -fn $IMG > /tmp/ld-fsck.log 2>&1; echo rc=\$?"); r "tail -2 /tmp/ld-fsck.log"; [ "$f" = "rc=0" ] && res fsck "PASS" || res fsck "FAIL $f"
v=$(r "mkdir -p /tmp/ro; mount -o loop,ro $IMG /tmp/ro && cd /tmp/ro/data/ldtest && md5sum -c $L 2>/dev/null | grep -c ': OK\$'"); [ "$v" = "$((N+1))" ] && res plain-loop "PASS $v/$((N+1))" || res plain-loop "FAIL $v/$((N+1))"
if [ "$REBOOTCHK" = 1 ]; then
    say "whole-machine reboot with the system image on vdloop"
    r "umount /tmp/ro; cd /; for b in /sys/block/loop*/loop/backing_file; do grep -q mini-sys \$b 2>/dev/null || continue; n=\${b#/sys/block/loop}; n=\${n%%/*}; losetup -d /dev/loop\$n 2>/dev/null || losetup -d /dev/loop/\$n; done; rm -rf /tmp/ro"
    RT=1200 r "export VD=$VD; . $VD/boot/lib/common.sh > /tmp/ld-src.log 2>&1; cd $SYS/data/ldtest && for i in 0 1 2 3 4 5; do dd if=/dev/urandom of=r\$i bs=1048576 count=8 2>/dev/null; done; md5sum r? >> $L; sync; grep ' $SYS ' /proc/mounts"
    b0=$(r "cat /proc/sys/kernel/random/boot_id"); r "(sleep 2; reboot) > /dev/null 2>&1 < /dev/null &"; b1=
    for i in $(seq 1 60); do sleep 10; b1=$(RT=20 r "cat /proc/sys/kernel/random/boot_id" 2>/dev/null); [ -n "$b1" ] && [ "$b1" != "$b0" ] && break; b1=; done; rm -f $T.sshfail; sleep 30
    v=$(RT=1200 r "e2fsck -fn $IMG > /tmp/f1 2>&1; echo before-replay rc=\$? >&2; tail -2 /tmp/f1 >&2; mkdir -p /tmp/ro; mount -t ext4 -o loop $IMG /tmp/ro >&2 && cd /tmp/ro/data/ldtest && md5sum -c $L 2>/dev/null | grep -c ': OK\$'"); w=$((N+7))
    f=$(r "cd /; umount /tmp/ro; e2fsck -fn $IMG > /tmp/f2 2>&1; echo rc=\$?")
    [ -n "$b1" ] && [ "$v" = "$w" ] && [ "$f" = "rc=0" ] && res reboot-on-vdloop "PASS $v/$w after journal replay, fsck clean" || res reboot-on-vdloop "FAIL rebooted=${b1:+yes} files=$v/$w fsck=$f"
fi
e=$(r "dmesg | grep -E 'Oops|BUG:|Internal error|Unable to handle kernel|I/O error|EXT[34]-fs error|EXT[34]-fs \(loopd[0-9]+\): (error|unable)|blocked for more than|Kernel panic' | head -5; echo DMESG_READ")
[ "$e" = DMESG_READ ] && res dmesg "PASS clean" || { res dmesg "CHECK"; echo "$e"; }
finish
