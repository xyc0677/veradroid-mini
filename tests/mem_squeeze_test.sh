#!/bin/sh
# 读书时把闲着的程序压进 zram（MEM_SQUEEZE，host/boot/lib/memkeep.sh mem_squeeze_*，#701）。用假的 cgroup / proc 目录跑：
#   - 只在 512 MB 档、前台是第三方应用、一轮里重读文件页够多、zram 还有余量时压；两次之间隔 MEM_SQUEEZE_GAP 秒
#   - 压的是桌面 / 输入法 / 缓存着的后台应用；前台应用、可感知的（正在放音乐、下载）、系统进程不碰
#   - 压完上限一定撤掉（-1）、进程一定挪回根组；中途被杀掉的下一轮补做；回桌面时马上撤上限
# 用法：sh tests/mem_squeeze_test.sh   全过输出 ok
cd "$(dirname "$0")/.." || exit 2
fail() { echo "FAIL: $*"; exit 1; }
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
grep -q '^    MEM_SQUEEZE=1 ' host/boot/lib/settings.sh || fail "settings.sh has no MEM_SQUEEZE default"
grep -q '"$_wd_wake_g" = 1 ] || mem_squeeze_tick' host/boot/lib/watchdog.sh || fail "watchdog does not call mem_squeeze_tick (outside the wake grace)"
grep -n '\[ -s [^]]*cgroup\.procs' host/boot/lib/memkeep.sh | grep -v '^[0-9]*: *#' && fail "a cgroup file always has size 0, [ -s ] never holds"
run() { # 脚本
    rm -rf "$T/w" "$T/cg" "$T/p"; mkdir -p "$T/w" "$T/cg/vdsq" "$T/p"
    echo 60 > "$T/cg/memory.swappiness"; : > "$T/cg/cgroup.procs"; : > "$T/log"; : > "$T/writes"
    echo $((60 * 1048576)) > "$T/cg/vdsq/memory.usage_in_bytes"; : > "$T/cg/vdsq/cgroup.procs"
    echo "workingset_refault 1000" > "$T/vmstat"; echo "1000.0 1" > "$T/uptime"
    printf 'Filename Type Size Used Priority\n/dev/zram0 partition 262140 1000 100\n/x/vdswap.img file 131068 0 10\n' > "$T/swaps"
    # 进程：10 桌面 11 输入法（pidof 给）；20 前台应用；21 缓存着的后台应用；22 可感知的后台；23 系统里 adj 高的 root 进程
    for p in 20:0:10050 21:900:10051 22:200:10052 23:906:0; do i=${p%%:*}; r=${p#*:}; mkdir -p "$T/p/$i"; echo "${r%%:*}" > "$T/p/$i/oom_score_adj"; echo "${r##*:}" > "$T/p/$i/uid"; done
    echo com.tencent.weread > "$T/w/memfg.cur"
    W=$T/w T=$T MEMSQ_CG=$T/cg/vdsq MEMSQ_PROC=$T/p MEMSQ_VMSTAT=$T/vmstat MEMSQ_SWAPS=$T/swaps WIFI_UPTIME=$T/uptime sh -c '
        t() { echo "$*"; }; rd() { read -r "$1" < "$2" 2>/dev/null || eval "$1="; }
        . host/boot/lib/memkeep.sh
        LOW=0; lowmem_ram() { return $LOW; }; mem_keep_on() { return 1; }
        pidof() { case "$*" in *home*) echo "10 11" ;; esac; }
        bg_pkg_pids() { echo 20; }
        stat() { case "$2" in %Y) command echo "${TOUCH:-0}" ;; *) cat "$3/uid" ;; esac; }; date() { command echo "${NOW:-5000}"; }
        # 假 cgroup 只是普通文件：记下每次挪进来的进程和上限（真的组里挪进去是“加”，这里也按加处理）
        echo() { command echo "$@"; }
        go() { mem_squeeze_tick; [ -f "$W/memsq.pid" ] && wait; :; }
        '"$1" >> "$T/log"
}
# 1 够多 -> 压；组的上限最后是 -1；重读少 -> 不压
run 'go; command echo "workingset_refault 9000" > $T/vmstat; go'
grep -q '^memsq: com.tencent.weread re-read 8000 file pages.*61440 KB' "$T/log" || fail "no squeeze after 8000 re-read pages: $(cat "$T/log")"
[ "$(cat "$T/cg/vdsq/memory.limit_in_bytes")" = -1 ] || fail "limit left at $(cat "$T/cg/vdsq/memory.limit_in_bytes")"
[ "$(cat "$T/cg/vdsq/memory.swappiness")" = 60 ] || fail "swappiness not put back"
run 'go; command echo "workingset_refault 2000" > $T/vmstat; go'; [ ! -s "$T/log" ] || fail "squeezed after 1000 pages: $(cat "$T/log")"
# 2 5.x 内核的名字
run 'command echo "workingset_refault_file 1000" > $T/vmstat; go; command echo "workingset_refault_file 9000" > $T/vmstat; go'; grep -q memsq "$T/log" || fail "5.x counter name not read"
# 3 压谁
run 'mem_squeeze_pids com.tencent.weread | sort -n | tr "\n" " " > $T/pids'
[ "$(cat "$T/pids")" = "10 11 21 " ] || fail "targets: got [$(cat "$T/pids")], want [10 11 21 ]"
# 4 不压的情形：1 GB 机型 / 关掉 / 在桌面 / zram 快满 / 间隔没到
for c in 'LOW=1' 'MEM_SQUEEZE=0' 'command echo home > $W/memfg.cur' 'command echo com.veradroid.mini > $W/memfg.cur' 'printf "h\n/dev/zram0 partition 262140 230000 100\n" > $T/swaps'; do
    run "$c"'; go; command echo "workingset_refault 9000" > $T/vmstat; go'; [ ! -s "$T/log" ] || fail "[$c] must not squeeze: $(cat "$T/log")"
done
run 'go; command echo "workingset_refault 9000" > $T/vmstat; go; command echo "workingset_refault 19000" > $T/vmstat; command echo "1030.0 1" > $T/uptime; go
     command echo "workingset_refault 29000" > $T/vmstat; command echo "1121.0 1" > $T/uptime; go'
[ "$(grep -c memsq "$T/log")" = 2 ] || fail "gap: squeezed $(grep -c memsq "$T/log") times, want 2"
# 5 中途被杀：记录里的进程没了 -> 下一轮撤上限、挪回去
run 'command echo 99999999 > $W/memsq.pid; command echo 8388608 > $MEMSQ_CG/memory.limit_in_bytes; command echo 10 > $MEMSQ_CG/cgroup.procs; mem_squeeze_tick'
[ "$(cat "$T/cg/vdsq/memory.limit_in_bytes")" = -1 ] && [ "$(cat "$T/cg/cgroup.procs")" = 10 ] || fail "a killed squeeze is not undone"
# 6 回桌面：马上撤上限
run 'MEMFG_CG=$T/cg/vdfg; command echo 8388608 > $MEMSQ_CG/memory.limit_in_bytes; mem_fg_protect home'
[ "$(cat "$T/cg/vdsq/memory.limit_in_bytes")" = -1 ] || fail "going home does not lift the limit"
# 7 闲着的腾不出多少：前台应用自己也压。分两步（#682）：先清“用过”标记，用户又翻了几页以后只压没碰过的。
#   tick 时间 重读页数；smaps 冷KB：100 MB 匿名、其中多少没碰过
fg='MEM_SQUEEZE_FG_S=${FGS:-60}; mkdir -p $T/cg/vdsf; command echo 184549376 > $T/cg/vdsf/memory.usage_in_bytes; X=$T/x; TOUCH=9000
    echo20() { command echo "$1.0 1" > $T/uptime; command printf "workingset_refault %s\npswpin %s\n" "$2" "${3:-0}" > $T/vmstat; go; }
    smaps() { command printf "Referenced: %s kB\nAnonymous: 102400 kB\nReferenced: 500 kB\nAnonymous: 0 kB\n" $((102400 - $1)) > $T/p/20/smaps; }; smaps 40960; '
run "$fg"'echo20 1000 1000; echo20 1020 9000'; [ -e "$T/p/20/clear_refs" ] && fail "marked the foreground app 20 s after it came up"
run "$fg"'echo20 1000 1000; echo20 1061 9000'; [ "$(cat "$T/p/20/clear_refs" 2>/dev/null)" = 1 ] || fail "foreground app not marked (must write 1: the Java heap is a file mapping)"
grep -q itself "$T/log" && fail "squeezed before anything was measured"
run "$fg"'echo20 1000 1000; echo20 1061 9000; echo20 1101 19000'
grep -q '^memsq: com.tencent.weread itself 180224 KB.*(40960 KB untouched)' "$T/log" || fail "foreground app not squeezed after the mark: $(cat "$T/log")"
[ "$(cat "$T/cg/vdsf/memory.limit_in_bytes")" = -1 ] && [ "$(cat "$T/cg/vdsf/memory.swappiness")" = 60 ] || fail "foreground group left with a limit"
[ -e "$T/w/memsf.mark" ] && fail "the mark must be used once"
# 标记以后用户没再操作：什么都像冷的，不能压；冷的不多：不压；应用太小：不压；关得掉
run "$fg"'TOUCH=5010; echo20 1000 1000; echo20 1061 9000; echo20 1101 19000; echo20 1141 29000'; grep -q itself "$T/log" && fail "squeezed although nobody turned a page since the mark"
run "$fg"'smaps 9000; echo20 1000 1000; echo20 1061 9000; echo20 1101 19000'; grep -q 'only 9000 KB untouched' "$T/log" && ! grep -q 'KB resident (' "$T/log" || fail "squeezed a hot app: $(cat "$T/log")"
run "$fg"'command echo 83886080 > $T/cg/vdsf/memory.usage_in_bytes; echo20 1000 1000; echo20 1061 9000; echo20 1101 19000'; grep -q 'itself.*resident' "$T/log" && fail "squeezed an 80 MB foreground app"
run "$fg"'MEM_SQUEEZE_FG=0; echo20 1000 1000; echo20 1061 9000; echo20 1101 19000'; [ -e "$T/p/20/clear_refs" ] && fail "MEM_SQUEEZE_FG=0 ignored"
# 换了应用：以前的标记作废；同一个应用最多 3 回
run "$fg"'echo20 1000 1000; echo20 1061 9000; command echo a.b > $W/memfg.cur; echo20 1081 9001; command echo com.tencent.weread > $W/memfg.cur; echo20 1085 9002; echo20 1150 19000'; grep -q itself "$T/log" && fail "used a mark from before the app switch"
run "$fg"'echo20 1000 1000; n=1; while [ $n -le 30 ]; do echo20 $((1000 + n * 61)) $((n * 9000)); n=$((n + 1)); done'
[ "$(grep -c 'itself.*resident' "$T/log")" = 3 ] || fail "foreground squeezed $(grep -c 'itself.*resident' "$T/log") times, want 3"
# 压完看账：换回来超过一半 -> 这个应用不再压；没多少 -> 照常；已经切走 -> 不算
out='command echo "com.tencent.weread 1000 100 9000" > $W/memsf.out; '
run "$fg$out"'echo20 1020 1000 8000; [ -f $W/memsf.out ] || echo EARLY; echo20 1065 1001 8000; echo20 1130 19000 8000; echo20 1171 29000 8000'
grep -q 'EARLY' "$T/log" && fail "judged too early"; grep -q '7900 of 9000 pages came back within 65 s, not' "$T/log" && [ ! -e "$T/p/20/clear_refs" ] || fail "an app whose pages all came back is squeezed again: $(cat "$T/log")"
run "$fg$out"'echo20 1065 1001 600; echo20 1130 19000 600'; grep -q '500 of 9000 pages came back within 65 s$' "$T/log" && [ -e "$T/p/20/clear_refs" ] || fail "a good squeeze stops later ones: $(cat "$T/log")"
run "$fg$out"'command echo home > $W/memfg.cur; echo20 1065 1001 8000'; grep -q 'came back' "$T/log" && fail "judged after leaving the app"
# 默认要在前台满 600 秒才压它自己（刚启动时压掉的很快又全换回来，翻页卡几秒）：461 秒时连标记都不清，601 秒才清
run "FGS=600; $fg"'echo20 1000 1000; echo20 1461 9000'; [ -e "$T/p/20/clear_refs" ] && fail "foreground app marked 461 s after it came to the front"
run "FGS=600; $fg"'echo20 1000 1000; echo20 1601 9000'; [ -e "$T/p/20/clear_refs" ] || fail "foreground app never marked after 600 s"
echo "mem_squeeze_test: ok"
