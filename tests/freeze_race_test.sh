#!/bin/sh
# 用信号冻结的老机型：冻结正在进行时，看门狗不能把停住的 system_server 当成卡住、把整个容器又放开（freeze.sh ss_unstick）
cd "$(dirname "$0")/.." || exit 1
fail=0; is() { if eval "$2"; then echo "ok: $1"; else echo "FAIL: $1"; fail=1; fi; }
for r in host; do
    f=$r/boot/lib/freeze.sh; D=$(mktemp -d); W=$D; FZ=$D/fz; FU_PROC=$D/proc; mkdir -p $FZ $D/proc/77
    eval "$(sed -n '/^ss_unstick()/,/^}/p' $f)"
    t() { echo "$*" >> $D/log; }; ns_pids() { echo 77 78; }; kill() { echo "$*" >> $D/killed; }; freezer_state() { cat $FZ/state; }
    AGE=0; stat() { echo $(($(date +%s) - AGE)); }; NEXT=; sleep() { [ -z "$NEXT" ] || eval "$NEXT"; }
    st() { echo "77 (system_server) $1 1 1" > $D/proc/77/stat; }; reset() { rm -f $D/killed $D/frozen $D/saver_frozen $D/idlefz; NEXT=; AGE=0; echo THAWED > $FZ/state; st T; }
    reset; ss_unstick 77; is "$r 没冻结、一直停着：放开" '[ "$(cat $D/killed)" = "-CONT 77 78" ]'
    reset; st S; ss_unstick 77; is "$r 没停着：不动" '[ ! -f $D/killed ]'
    reset; echo FREEZING > $FZ/state; ss_unstick 77; is "$r 正在冻结：不动" '[ ! -f $D/killed ]'
    reset; NEXT='echo FROZEN > $FZ/state'; ss_unstick 77; is "$r 看的时候刚好冻住：不动" '[ ! -f $D/killed ]'
    reset; NEXT='st S'; ss_unstick 77; is "$r 一秒后自己好了：不动" '[ ! -f $D/killed ]'
    reset; : > $D/saver_frozen; ss_unstick 77; is "$r 屏保冻着：不动" '[ ! -f $D/killed ]'
    reset; echo FREEZING > $FZ/state; AGE=60; ss_unstick 77; is "$r 冻到一半被打断（记号留了 60 秒）：放开" '[ -f $D/killed ]'
    unset -f kill sleep stat
    is "$r 停住之前先记“正在冻结”" "sed -n '/^android_freeze()/,/^}/p' $f | awk '/echo FREEZING/{a=NR} /kill -STOP/&&!b{b=NR} END{exit !(a&&b&&a<b)}'"
    is "$r 看门狗用它" "grep -q 'ss_unstick \"\$ss\"' $r/boot/lib/watchdog.sh"
    rm -rf "$D"
done
exit $fail
