#!/bin/sh
# 页缓存去重循环（老内核没有回环直读写的机型，memory.sh dedup_start）：这一轮全机没有读盘写盘就不丢、不起 vdloopdio。
# 判断看 /proc/vmstat 的 pgpgin / pgpgout（减掉换页）。前两版看回环设备的计数、实体存储的计数，在老内核上都不走，被走查拦下；
# 这一版的写法是走查在 kv 上试过、并在 3.0.35 / 3.10.53 / 4.1.15 上确认计数在走的。用假的 vmstat、vdloopdio 和 sleep 跑 8 轮。
cd "$(dirname "$0")/.." || exit 1
F=${DEDUP_TEST_FILE:-host/boot/lib/memory.sh}
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
vs() { # vs <pgpgin> <pgpgout> <pswpin> <pswpout>
    printf 'nr_free_pages 1234\npgpgin %s\npgpgout %s\npswpin %s\npswpout %s\npgfault 99\n' "$1" "$2" "$3" "$4" > $T/vmstat; }
run() { # run <情形> -> 每一轮有没有丢，如 "1 0 0 1 0 0 0 0"
    rm -rf $T/w $T/vd; mkdir -p $T/w $T/vd/bin; : > $T/drops; echo 0 > $T/iter; rm -f $T/vmstat $T/perround
    printf '#!/bin/sh\necho drop >> %s/drops\n' "$T" > $T/vd/bin/vdloopdio; chmod 755 $T/vd/bin/vdloopdio
    : > $T/sysimg; echo 1 > $T/w/pid
    case "$1" in
        nofile) ;;
        nocount) printf 'nr_free_pages 1234\npgfault 99\n' > $T/vmstat ;;
        garbage) printf 'pgpgin abc\npgpgout 12\n' > $T/vmstat ;;
        *) vs 500000 80000 100 200 ;;
    esac
    ( CASE=$1; W=$T/w; VD=$T/vd; SYSTEM_IMG=$T/sysimg; LOG=/dev/null; DEDUP_VMSTAT=$T/vmstat; CACHE_DEDUP=1
      eval "$(grep -E '^(fis|rd)\(\) \{' "$F")"
      eval "$(awk '/^dedup_start\(\)/,/^}/' "$F")"
      t() { :; }; alive() { return 1; }; awk() { echo ""; }; img_loops() { echo loop1; }   # 真的 awk 上面取函数时用过了
      sleep() {   # 每“睡”一次算一轮：记下这一轮丢没丢；第 3 轮后按情形改计数；8 轮后结束
          i=$(cat $T/iter); i=$((i + 1)); echo $i > $T/iter
          n=$(wc -l < $T/drops | tr -d ' '); echo "$n" >> $T/perround
          if [ $i = 3 ]; then case "$CASE" in
              read)  vs 500040 80000 100 200 ;;      # 读了 40 KB
              write) vs 500000 80016 100 200 ;;      # 写了 16 KB
              swap)  vs 500040 80080 110 220 ;;      # 只是换页：换入 10 页 = 40 KB，换出 20 页 = 80 KB
          esac; fi
          [ $i -ge 8 ] && rm -f $T/w/pid
          return 0; }
      dedup_start; wait )
    prev=0; out=
    while read -r n; do out="$out $((n - prev))"; prev=$n; done < $T/perround
    echo "${out# }"
}
o=$(run quiet);   [ "$o" = "1 0 0 0 0 0 0 0" ] || { echo "FAIL 一直没有读写：只丢第一次：$o"; fail=1; }
o=$(run read);    [ "$o" = "1 0 0 1 0 0 0 0" ] || { echo "FAIL 第 3 轮后读了盘，下一轮要丢：$o"; fail=1; }
o=$(run write);   [ "$o" = "1 0 0 1 0 0 0 0" ] || { echo "FAIL 第 3 轮后写了盘，下一轮要丢：$o"; fail=1; }
o=$(run swap);    [ "$o" = "1 0 0 0 0 0 0 0" ] || { echo "FAIL 只有换页进出不算读写盘：$o"; fail=1; }
o=$(run nofile);  [ "$o" = "1 1 1 1 1 1 1 1" ] || { echo "FAIL 读不到 vmstat 时应当照旧每轮都丢：$o"; fail=1; }
o=$(run nocount); [ "$o" = "1 1 1 1 1 1 1 1" ] || { echo "FAIL vmstat 里没有 pgpgin / pgpgout 时应当照旧每轮都丢：$o"; fail=1; }
o=$(run garbage); [ "$o" = "1 1 1 1 1 1 1 1" ] || { echo "FAIL 计数不是数字时应当照旧每轮都丢（也不能算术出错）：$o"; fail=1; }
# Mini 有“可用内存低于门槛才丢”的开关（默认 0 = 每次都丢）：内存够的那几轮没丢，不能把这一轮记成“看过了”——
# 第 3 轮后内存降到门槛下（没有新读写），下一轮必须丢（走查 261bfeb 指出的：以前这种情形再也不丢）
if grep -q 'CACHE_DEDUP_MIN_AVAIL_KB' "$F"; then
    rm -rf $T/w $T/vd; mkdir -p $T/w $T/vd/bin; : > $T/drops; echo 0 > $T/iter; rm -f $T/perround
    printf '#!/bin/sh\necho drop >> %s/drops\n' "$T" > $T/vd/bin/vdloopdio; chmod 755 $T/vd/bin/vdloopdio
    : > $T/sysimg; echo 1 > $T/w/pid; vs 500000 80000 100 200; echo "MemAvailable: 200000 kB" > $T/meminfo
    ( W=$T/w; VD=$T/vd; SYSTEM_IMG=$T/sysimg; LOG=/dev/null; DEDUP_VMSTAT=$T/vmstat; DEDUP_MEMINFO=$T/meminfo; CACHE_DEDUP=1; CACHE_DEDUP_MIN_AVAIL_KB=80000
      eval "$(grep -E '^(fis|rd)\(\) \{' "$F")"
      eval "$(awk '/^dedup_start\(\)/,/^}/' "$F")"
      REAL_AWK=$(command -v awk)
      t() { :; }; alive() { return 1; }; img_loops() { echo loop1; }
      awk() { case "$1" in *MemAvailable*) "$REAL_AWK" "$@" ;; *) echo "" ;; esac; }
      sleep() { i=$(cat $T/iter); i=$((i + 1)); echo $i > $T/iter
          n=$(wc -l < $T/drops | tr -d ' '); echo "$n" >> $T/perround
          [ $i = 3 ] && echo "MemAvailable: 50000 kB" > $T/meminfo
          [ $i -ge 6 ] && rm -f $T/w/pid; return 0; }
      dedup_start; wait )
    prev=0; o=; while read -r n; do o="$o $((n - prev))"; prev=$n; done < $T/perround
    [ "${o# }" = "0 0 0 1 0 0" ] || { echo "FAIL 内存够时没丢、之后内存降到门槛下应当补丢一次：${o# }"; fail=1; }
fi
grep -q 'DEDUP_SYS\|DEDUP_DISKSTATS\|/loop/stat\|/proc/diskstats' "$F" && { echo "FAIL 还留着前两版被拦下的判断"; fail=1; }
[ $fail = 0 ] && echo "dedup_skip_test: PASS" || exit 1
