#!/bin/sh
# 空闲页余量按屏幕大小定（memory.sh vm_headroom_apply；翻页卡顿，#614 等四份真机诊断包的 allocstall）。
# 假的 /proc 跑三条线：4.6 以上内核用 watermark_scale_factor（小内存 1 张整屏图且不低于 100，700 MB 以上 2 张，上限 400），
# 4.1.15 用 extra_free_kbytes（小内存 1.5 张），3.0.35 两样都没有就不动；设置能指定 / 关掉；原值记进状态文件供停止时恢复。
cd "$(dirname "$0")/.." || exit 1
fail=0
for l in mini; do
    run() { # MemTotal_kB 短边 有哪些节点(wsf|efk|none) [环境变量赋值...]
        T=$(mktemp -d); mkdir -p "$T/proc/sys/vm" "$T/w"
        echo "MemTotal:       $1 kB" > "$T/proc/meminfo"
        case "$3" in wsf) echo 10 > "$T/proc/sys/vm/watermark_scale_factor"; echo 0 > "$T/proc/sys/vm/extra_free_kbytes" ;; efk) echo 0 > "$T/proc/sys/vm/extra_free_kbytes" ;; esac
        _m=$1; _s=$2; shift 3
        env "$@" W="$T/w" VM_PROC="$T/proc" SHORT="$_s" sh -c '
            t() { echo "[t] $*"; }
            . "$1" 2>/dev/null
            fb_short_side() { echo "$SHORT"; }
            W=$2/w
            vm_headroom_apply' sh "host/boot/lib/memory.sh" "$T" > "$T/out" 2>&1
        RES="wsf=$(cat "$T/proc/sys/vm/watermark_scale_factor" 2>/dev/null) efk=$(cat "$T/proc/sys/vm/extra_free_kbytes" 2>/dev/null) wsf.state=$(cat "$T/w/wsf.state" 2>/dev/null) efk.state=$(cat "$T/w/efk.state" 2>/dev/null)"
        OUT=$(cat "$T/out"); rm -rf "$T"
    }
    chk() { [ "$RES" = "$2" ] || { echo "FAIL($l) $1: 得到 [$RES]，应为 [$2]；$OUT"; fail=1; }; }
    run 474000 1236 wsf;                     chk "PW5 474MB 4.9"        "wsf=168 efk=0 wsf.state=10 efk.state="
    run 993636 1072 wsf;                     chk "KT6 1GB 4.9"          "wsf=121 efk=0 wsf.state=10 efk.state="
    run 977804 1272 wsf;                     chk "彩屏 1GB 5.15"        "wsf=173 efk=0 wsf.state=10 efk.state="
    run 502000 758 wsf;                      chk "小屏小内存不低于 100" "wsf=100 efk=0 wsf.state=10 efk.state="
    run 200000 1680 wsf;                     chk "上限 400"             "wsf=400 efk=0 wsf.state=10 efk.state="
    run 993636 1072 wsf VM_WATERMARK=off;    chk "设置关掉"             "wsf=10 efk=0 wsf.state= efk.state="
    run 993636 1072 wsf VM_WATERMARK=250;    chk "设置指定"             "wsf=250 efk=0 wsf.state=10 efk.state="
    run 502388 1072 efk;                     chk "PW4 512MB 4.1.15"     "wsf= efk=8974 wsf.state= efk.state=0"
    run 1002000 1264 efk;                    chk "1GB 无 wsf"           "wsf= efk=16638 wsf.state= efk.state=0"
    run 502388 1072 efk VM_EXTRA_FREE_KB=0;  chk "extra 关掉"           "wsf= efk=0 wsf.state= efk.state="
    run 502388 1072 efk VM_EXTRA_FREE_KB=4096; chk "extra 指定"         "wsf= efk=4096 wsf.state= efk.state=0"
    run 60000 1072 efk;                      chk "extra 上限 5%"        "wsf= efk=3000 wsf.state= efk.state=0"
    run 514724 1072 none;                    chk "3.0.35 两样都没有"    "wsf= efk= wsf.state= efk.state="
    echo "$OUT" | grep -q 'free-page headroom left as it is' || { echo "FAIL($l): 3.0.35 上没有说明那一行"; fail=1; }
    grep -q 'cat \$W/efk.state > /proc/sys/vm/extra_free_kbytes' "host/boot/lib/memory.sh" || { echo "FAIL($l): 停止时不恢复 extra_free_kbytes"; fail=1; }
    [ "$(grep -c '^        vm_headroom_apply$' "host/boot/lib/memory.sh")" = 1 ] || { echo "FAIL($l): vm_headroom_apply 没有接在 zram 之后"; fail=1; }
    sh -n "host/boot/lib/memory.sh" || fail=1
done
[ "$fail" = 0 ] && echo "vm-headroom-test: PASS"
exit $fail
