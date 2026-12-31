# SPDX-License-Identifier: GPL-3.0-or-later
# 内存：Kindle 没有 swap。运行期间用内核自带的 zram 做压缩 swap，停止时恢复 swappiness，zram 本身不撤
# （swapoff 要把换出去的页读回来，会拖很久）。zram 的大小只能在它空闲时改。
# 小内存机型（PW5/KT5/KT6，512 MB）：lab126 4.9 内核的启发式 overcommit 拒绝“大于当前可用内存”的单块私有可写映射，
# ART 的 256 MB 堆（memfd + MAP_PRIVATE）和 zygote fork 都会被拒 → zygote 无限崩溃。运行期间改为 1，停止时恢复。
# 957 MB 的 PW6（5.15 内核）不受影响，不改。
overcommit_on() {
    mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    # 4.x 及更老的内核一律开（同 host/k49 4609bda：Scribe 上 zram 满、shmem 高时启发式 overcommit 拒了 zygote 的 fork，
    # 微信读书开书时起 :seg 进程失败、整个包被 force-stop）。legacy 的 3.0 / 4.1 机型本来都在 700 MB 以下，这里只是把规则写全
    case "$(uname -r)" in [1-4].*) ;; *) [ -n "$mt" ] && [ "$mt" -lt 700000 ] || return 0 ;; esac
    [ -f $W/overcommit.state ] || cat /proc/sys/vm/overcommit_memory > $W/overcommit.state
    echo 1 > /proc/sys/vm/overcommit_memory && t "low ram ${mt}kB: overcommit_memory=1"
}
overcommit_restore() {
    [ -f $W/overcommit.state ] || return 0
    cat $W/overcommit.state > /proc/sys/vm/overcommit_memory
    rm -f $W/overcommit.state
}
# Kernel LMK (drivers/staging/android/lowmemorykiller.c) is what actually kills
# processes on lab126 4.9. The log "cache X is below limit Y for oom_adj Z"
# comes from the kernel module, NOT lmkd. vdlmk only talks to the lmkd socket;
# ActivityManager often logs "Error writing to lowmemorykiller socket", and the
# stock large-screen table stays (adj0=72MB, adj100=92MB, adj200=108MB).
# User 092A032524017 (Kindle 2022 / KT5, 485 MB): 8× foreground WeRead kills.
# 停止 / 返回 Kindle 时要把 Kindle 原来的那一套改回去（lmk_kernel_restore，zram_restore 调用）：以前只改不回，Android 停了以后
# Kindle 自己一直带着 8 MB 的门槛跑到下次重启——内存紧时内核 LMK 不再提前杀后台进程，Kindle 的界面 / 书库程序被拖进
# 反复回收、卡死，严重时看门狗整机重启（2026-11-21 社区“用完微信读书 Kindle 无限重启”排查时发现；不是重启循环的直接原因）。
LMK_SYS=${LMK_SYS:-/sys/module/lowmemorykiller/parameters}
lmk_kernel_tune() {
    # 看门狗每轮都调：没有内核 LMK 的机器（PW4 等 4.1 内核，只有 lmkd）先返回，不读 meminfo；值已经是我们的就不再写（GitHub #30）
    [ -f "$LMK_SYS/minfree" ] || return 0
    # 总内存只读一次：3.0 内核每读一次 /proc/meminfo 都要把全部内存页和进程数一遍（真机估计二十多毫秒）
    mt=
    if [ -z "$LMK_MEMINFO" ] && [ -n "$_LMK_MEMTOTAL" ]; then
        mt=$_LMK_MEMTOTAL
    elif [ -r "${LMK_MEMINFO:-/proc/meminfo}" ]; then
        while read -r lk_k lk_v _; do
            [ "$lk_k" = "MemTotal:" ] && { mt=$lk_v; break; }
        done < "${LMK_MEMINFO:-/proc/meminfo}"
        [ -z "$LMK_MEMINFO" ] && _LMK_MEMTOTAL=$mt
    fi
    [ -n "$mt" ] && [ "$mt" -lt 700000 ] 2>/dev/null || return 0
    mf=$LMK_SYS/minfree
    ad=$LMK_SYS/adj
    [ -f "$mf" ] || return 0
    # 第一次改之前记下 Kindle 原来的值（看门狗每一轮都会再调一次：已经记过就不再记，免得把我们自己的值当成原值）
    lk_new=; [ -f $W/lmk.state ] || { { cat "$mf"; [ -f "$ad" ] && cat "$ad"; } > $W/lmk.state.tmp 2>/dev/null && mv -f $W/lmk.state.tmp $W/lmk.state && lk_new=1; }
    lk_cur=; read -r lk_cur < "$mf" 2>/dev/null
    [ "$lk_cur" = 2048,3072,4096,8192,14336,16384 ] && [ -f $W/lmk.state ] && return 0
    echo 2048,3072,4096,8192,14336,16384 > "$mf" 2>/dev/null || return 1
    [ -f "$ad" ] && echo 0,100,200,300,900,906 > "$ad" 2>/dev/null || true
    [ -n "$lk_new" ] && t "lmk: kernel minfree 8/12/16/32/56/64MB (stock $(head -n 1 $W/lmk.state) saved, restored on stop)"
    return 0
}
lmk_kernel_restore() {
    [ -f $W/lmk.state ] || return 0
    { read lk_mf; read lk_ad; } < $W/lmk.state
    # 先 adj 后 minfree（内核按下标配对；两组数量一样，顺序无所谓，只要两个都写回）
    [ -n "$lk_ad" ] && [ -f $LMK_SYS/adj ] && echo "$lk_ad" > $LMK_SYS/adj 2>/dev/null
    [ -n "$lk_mf" ] && echo "$lk_mf" > $LMK_SYS/minfree 2>/dev/null && t "lmk: kernel minfree restored to the Kindle's $lk_mf"
    rm -f $W/lmk.state
    return 0
}

# 大屏、内存够的机型（Kindle Scribe 3：1986×2648，1.8 GB）把带 largeHeap 的应用的堆上限放到 768m：位图像素在 Java 堆里，那里一张整屏图 21 MB
# （PW6 约 8 MB），512m 只放得下 24 张。用户诊断：微信读书看书、手写层（FullScreenHandWritingView）再要一张 21 MB 时
# OutOfMemoryError 闪退，当时整机还有 440 MB 可用。只看实际内存和机型，两样都够才放宽；1 GB 的机型仍是 512m（放宽只会先把交换吃满）。
# 堆水位提醒（HEAP_TRIM）从 build.prop 读上限，跟着变。HEAP_BIG=0 退回 512m。
heap_big_ok() { # <MemTotal kB>
    [ "${HEAP_BIG:-1}" != 0 ] && [ "${1:-0}" -ge 1500000 ] 2>/dev/null || return 1
    case "$(cat "$SYS/model" 2>/dev/null)" in ks|ks[0-9]*|ksc*) return 0 ;; esac
    return 1
}

# heap + low_ram props. Must run before the container starts (build.prop is read by zygote).
# Do NOT raise 512 MB devices to 256m/512m (that was a PW6-oriented fix and causes LMK kills).
heap_fix() {
    f=$R/system/build.prop
    [ -f "$f" ] || return 0
    mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    _prop() {
        k=$1; v=$2
        if grep -q "^$k=" "$f"; then
            prop_sed_inplace "s|^$k=.*|$k=$v|" "$f"
        else
            echo "$k=$v" >> "$f"
        fi
    }
    if [ -n "$mt" ] && [ "$mt" -lt 700000 ]; then
        set -- $(heap_values); hg=$1; hs=$2
        _prop dalvik.vm.heapstartsize ${HEAP_START:-8m}
        _prop dalvik.vm.heapgrowthlimit $hg
        _prop dalvik.vm.heapsize $hs
        _prop dalvik.vm.heapminfree 2m
        _prop dalvik.vm.heapmaxfree 8m
        _prop dalvik.vm.dex2oat-Xmx 128m
        _prop dalvik.vm.dex2oat-threads 1
        _prop dalvik.vm.image-dex2oat-threads 1
        _prop dalvik.vm.heaptargetutilization 0.80
        _prop ro.config.low_ram true
        _prop ro.config.max_starting_bg ${MAX_STARTING_BG:-2}
        _prop ro.sys.fw.bg_apps_limit 2
        # 系统镜像是 userdebug：系统应用（VeraHome）主线程的每次读写盘都被 StrictMode 记一次、经 binder 报给 ActivityManager 写 dropbox。
        # 慢机型开机时盘很忙，这些报告把桌面主线程卡住，HostService 启动超时 ANR（pw2-5122 模拟器的 traces：main 停在
        # handleApplicationStrictModeViolation）。关掉 StrictMode 的调试报告。
        _prop persist.sys.strictmode.disable true
        # 换了系统镜像后第一次开机 PackageManager 给所有应用重新 dexopt（pm.dexopt.first-boot，镜像里是 interpret-only）：装了番茄这类
        # 200 MB 以上 dex 的应用时要几百 MB，开机卡死。改成 verify-at-runtime，之后 compile.sh 空闲时再编（compile_low_big）。
        [ "${COMPILE_BIG_LOW:-on}" = off ] || _prop pm.dexopt.first-boot verify-at-runtime
        t "low ram ${mt}kB: heap ${HEAP_START:-8m}/$hg/$hs + ro.config.low_ram=true"
    else
        if grep -q '^dalvik.vm.heapgrowthlimit=128m$' "$f"; then
            prop_sed_inplace 's/^dalvik.vm.heapgrowthlimit=128m$/dalvik.vm.heapgrowthlimit=256m/; s/^dalvik.vm.heapsize=256m$/dalvik.vm.heapsize=512m/' "$f" \
                && t "heap limit raised to 256m/512m (was 128m)"
        fi
        if heap_big_ok "$mt"; then _prop dalvik.vm.heapsize 768m
        elif grep -q '^dalvik.vm.heapsize=768m$' "$f"; then _prop dalvik.vm.heapsize 512m; fi
    fi
    if type single_app_active >/dev/null 2>&1 && single_app_active; then
        _prop ro.logd.size 16K
        _prop debug.sf.nobootanimation 1
        if [ "${mt:-0}" -gt 0 ] && [ "${mt:-0}" -lt 350000 ] 2>/dev/null; then
            # 256MB single-app (KPW2/KT2): 64m/128m prevents back-to-back STW GC pauses when WeRead heap hits ~48MB
            _prop dalvik.vm.heapstartsize 6m
            _prop dalvik.vm.heapgrowthlimit 64m
            _prop dalvik.vm.heapsize 128m
            _prop dalvik.vm.heapminfree 2m
            _prop dalvik.vm.heapmaxfree 6m
            _prop ro.config.max_starting_bg 1
            _prop ro.sys.fw.bg_apps_limit 1
            t "single-app 256MB guardrail (${mt}kB): heap 6/64/128m"
        elif [ "${mt:-0}" -ge 350000 ] && [ "${mt:-0}" -lt 700000 ] 2>/dev/null; then
            # 512MB single-app: 24m initial heap eliminates 15+ cold-start STW GC pauses as WeRead ramps to ~30MB
            _prop dalvik.vm.heapstartsize 24m
            _prop dalvik.vm.heapmaxfree 12m
            _prop dalvik.vm.heaptargetutilization 0.75
            # 单核（PW3 / PW4 / KV / KO1 / KT3 / KT4）：真机诊断里微信读书阅读时每秒 0.7-1.8 次 GC、每次 300-800 ms，GC 后堆里只剩
            # 1-5 % 空闲，单核上 GC 吃掉三到五成 CPU（同机型谁装的书 / 微读版本占内存多谁就卡）。low_ram 让前台堆不再按 2 倍长，
            # 两次 GC 之间只有几 MB 余量。这里给前台应用更大的余量：GC 后至少留 6 MB、最多 24 MB、目标利用率 0.6，
            # 代价是微信读书多占约 10 MB（单应用模式下只有它一个大户，有 zram）。HEAP_GC_ROOM=0 关掉（机型文件 / settings.conf）。
            _hf_c1=${CPU_CORES:-$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)}
            if [ "${_hf_c1:-1}" -le 1 ] 2>/dev/null && [ "${HEAP_GC_ROOM:-1}" != 0 ]; then
                _prop dalvik.vm.heapminfree 6m
                _prop dalvik.vm.heapmaxfree 24m
                _prop dalvik.vm.heaptargetutilization 0.60
                t "single-app 512MB single-core: GC headroom heapminfree 6m / heapmaxfree 24m / target 0.60"
            fi
        fi
    fi
    _prop persist.sys.strictmode.disable true
    if [ -n "$mt" ] && [ "$mt" -lt 350000 ]; then
        _prop dalvik.vm.jitmaxsize 4m
        _prop dalvik.vm.jit.codecachesize 4m
        _prop ro.hwui.texture_cache_size 8
        _prop ro.hwui.layer_cache_size 4
        _prop ro.hwui.text_small_cache_width 1024
        _prop ro.hwui.text_small_cache_height 512
        _prop ro.hwui.text_large_cache_width 1024
        _prop ro.hwui.text_large_cache_height 512
        _prop ro.hwui.r_buffer_cache_size 1
        _prop ro.hwui.path_cache_size 2
        _prop ro.hwui.gradient_cache_size 0.5
        _prop ro.hwui.drop_shadow_cache_size 1
    elif [ -n "$mt" ] && [ "$mt" -lt 700000 ]; then
        _prop dalvik.vm.jitmaxsize 8m
        _prop dalvik.vm.jit.codecachesize 8m
        _prop ro.hwui.texture_cache_size 12
        _prop ro.hwui.layer_cache_size 8
        _prop ro.hwui.text_small_cache_width 2048
        _prop ro.hwui.text_small_cache_height 1024
        _prop ro.hwui.text_large_cache_width 1024
        _prop ro.hwui.text_large_cache_height 1024
        _prop ro.hwui.r_buffer_cache_size 2
        _prop ro.hwui.path_cache_size 4
        _prop ro.hwui.gradient_cache_size 1
        _prop ro.hwui.drop_shadow_cache_size 2
    else
        _prop dalvik.vm.jitmaxsize 8m
        _prop dalvik.vm.jit.codecachesize 8m
        _prop ro.hwui.texture_cache_size 24
        _prop ro.hwui.layer_cache_size 16
        _prop ro.hwui.text_small_cache_width 2048
        _prop ro.hwui.text_small_cache_height 2048
        _prop ro.hwui.text_large_cache_width 2048
        _prop ro.hwui.text_large_cache_height 1024
        _prop ro.hwui.r_buffer_cache_size 2
        _prop ro.hwui.path_cache_size 4
        _prop ro.hwui.gradient_cache_size 1
        _prop ro.hwui.drop_shadow_cache_size 2
    fi
    _prop dalvik.vm.usejit true
    _prop dalvik.vm.usejitprofiles true
    # Disable ART's stop-the-world moving HomogeneousSpaceCompact on background/OOM transitions (matches Mainline k49)
    _prop dalvik.vm.backgroundgctype CMS
    _prop dalvik.vm.extra-opts -XX:DisableHSpaceCompactForOOM
    # On <=512MB / single-core Kindles (KPW3/KT5/KT6/PW5/KO3), a low jitthreshold (800) triggers JIT storms
    # during bookshelf/menu navigation; raise to 3000 so UI main thread stays responsive while hot reading loops still JIT.
    _hf_nc=${CPU_CORES:-$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)}
    if [ "${_hf_nc:-1}" -le 1 ] 2>/dev/null || { [ -n "$mt" ] && [ "$mt" -lt 700000 ]; }; then
        _prop dalvik.vm.jitthreshold 3000
    else
        _prop dalvik.vm.jitthreshold 800
    fi
    _prop persist.sys.scrollingcache 3
    t "[turbo] ART JIT + slim HWUI props applied"
    model_prop_fix "$f"
}

single_app_protect() {
    type single_app_active >/dev/null 2>&1 && single_app_active || return 0
    _sap_pids=$(pidof "$SINGLE_APP" "${SINGLE_APP}:seg" 2>/dev/null)
    [ -n "$_sap_pids" ] || return 0
    _sap_cg=${MEMKEEP_CG:-/sys/fs/cgroup/memory/vdkeep}
    _sap_r=${_sap_cg%/*}
    if [ -f "$_sap_r/memory.swappiness" ] && [ ! -d "$_sap_cg" ]; then
        mkdir "$_sap_cg" 2>/dev/null && {
            echo 0 > "$_sap_cg/memory.swappiness" 2>/dev/null || true
            echo 1 > "$_sap_cg/memory.move_charge_at_immigrate" 2>/dev/null || true
        }
    fi
    for _sap_id in $_sap_pids; do
        case "$_sap_id" in ''|*[!0-9]*) continue ;; esac
        [ -d "$_sap_cg" ] && { grep -qx "$_sap_id" "$_sap_cg/cgroup.procs" 2>/dev/null || echo "$_sap_id" > "$_sap_cg/cgroup.procs" 2>/dev/null || true; }
        if [ -w "/proc/$_sap_id/oom_score_adj" ]; then
            _sap_cur=; read -r _sap_cur < "/proc/$_sap_id/oom_score_adj" 2>/dev/null || true
            [ "$_sap_cur" = "-500" ] || echo -500 > "/proc/$_sap_id/oom_score_adj" 2>/dev/null || true
        fi
    done
    return 0
}

# 将 build.prop 中通用的 VeraDroid 机型名替换为准确的 Kindle 机型名，避免微信读书等应用将设备识别为 "other"。
# 仅在当前值为空或通用 VeraDroid/generic/AOSP 时写入，不覆盖用户自定义属性。
model_prop_fix() {
    mp_f=$1
    [ -f "$mp_f" ] || return 0
    mp_m=$(cat "$SYS/model" 2>/dev/null | tr -d '\r\n')
    case "$mp_m" in
        pw6) mp_name="Kindle Paperwhite 6" ;;
        pw7) mp_name="Kindle Paperwhite 7" ;;
        cs)  mp_name="Kindle Colorsoft" ;;
        pw5) mp_name="Kindle Paperwhite 5" ;;
        kt6) mp_name="Kindle 2024" ;;
        kt7) mp_name="Kindle 2025" ;;
        ks)  mp_name="Kindle Scribe" ;;
        ks2) mp_name="Kindle Scribe 2" ;;
        ks3) mp_name="Kindle Scribe 3" ;;
        ksc) mp_name="Kindle Scribe Colorsoft" ;;
        pw4) mp_name="Kindle Paperwhite 4" ;;
        pw3) mp_name="Kindle Paperwhite 3" ;;
        pw2) mp_name="Kindle Paperwhite 2" ;;
        ko3) mp_name="Kindle Oasis 3" ;;
        oa2) mp_name="Kindle Oasis 2" ;;
        oa1) mp_name="Kindle Oasis" ;;
        kv)  mp_name="Kindle Voyage" ;;
        kt2) mp_name="Kindle 7th Gen" ;;
        kt3) mp_name="Kindle 8th Gen" ;;
        kt4) mp_name="Kindle" ;;
        *)   mp_name="Kindle (VeraDroid)" ;;
    esac
    mp_cur=$(sed -n 's/^ro\.product\.model=//p' "$mp_f" | head -1)
    case "$mp_cur" in
        ""|VeraDroid*|generic*|AOSP*)
            if grep -q '^ro\.product\.model=' "$mp_f"; then
                prop_sed_inplace "s|^ro\.product\.model=.*|ro.product.model=$mp_name|" "$mp_f"
            else
                echo "ro.product.model=$mp_name" >> "$mp_f"
            fi ;;
    esac
    mp_br=$(sed -n 's/^ro\.product\.brand=//p' "$mp_f" | head -1)
    case "$mp_br" in
        ""|VeraDroid*|generic*|Android*)
            if grep -q '^ro\.product\.brand=' "$mp_f"; then
                prop_sed_inplace "s|^ro\.product\.brand=.*|ro.product.brand=Kindle|" "$mp_f"
            else
                echo "ro.product.brand=Kindle" >> "$mp_f"
            fi ;;
    esac
    mp_mf=$(sed -n 's/^ro\.product\.manufacturer=//p' "$mp_f" | head -1)
    case "$mp_mf" in
        ""|VeraDroid*|generic*|unknown*)
            if grep -q '^ro\.product\.manufacturer=' "$mp_f"; then
                prop_sed_inplace "s|^ro\.product\.manufacturer=.*|ro.product.manufacturer=Amazon|" "$mp_f"
            else
                echo "ro.product.manufacturer=Amazon" >> "$mp_f"
            fi ;;
    esac
}

# Java 堆上限（growthlimit / heapsize）：按内存给默认值，机型文件 / settings.conf 的 HEAP_GROWTH / HEAP_SIZE 可以改。
# heap_fix（build.prop）和 after_boot（setprop）都用它，两处必须一致。
heap_values() {
    _hm=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    _hg=128m; _hs=192m
    [ -n "$_hm" ] && [ "$_hm" -lt 400000 ] && { _hg=96m; _hs=160m; }     # 256 MB（PW2）：Android 全部加起来只有约 200 MB 实际内存 + 交换文件
    echo "${HEAP_GROWTH:-$_hg} ${HEAP_SIZE:-$_hs}"
}

zram_algo_lz4() {
    _za_f=${1:-/sys/block/zram0}/comp_algorithm
    [ -w "$_za_f" ] || return 0
    for _za_a in zstd lz4 lzo; do
        if grep -qw "$_za_a" "$_za_f" 2>/dev/null; then
            echo "$_za_a" > "$_za_f" 2>/dev/null && break
        fi
    done
}
swapon_prio() { # <prio> <dev_or_file>
    swapon -p "$1" "$2" 2>/dev/null || swapon "$2" 2>/dev/null
}
KSM_SYS=${KSM_SYS:-/sys/kernel/mm/ksm}
# KSM 默认关（和完整版 perf/ksm-eval 2026-12-18 一致，以前只改了完整版）：只有 3.0 内核的老机型（PW2/PW3/KV/KT2/OA1）内核带 KSM。
# 完整版 20 个诊断包实测：合并省下 1.6–7.9 MB（中位 3.8 MB），ksmd 却每醒着一小时吃 50–120 s CPU、每 0.5 s 唤醒一次。
# Mini 12-22 在 KV 模拟器上静置 3 分钟：ksmd 是常驻进程里第二耗 CPU 的。省的这点内存 zram 压一下就回来了，不值。
# auto = 关；settings.conf 里写 KSM=on 仍可手动开（参数不变）。
ksm_want() {
    case "${KSM:-auto}" in
        1|on) return 0 ;;
        *) return 1 ;;
    esac
}
ksm_on() {
    [ -w "$KSM_SYS/run" ] || return 0
    if ! ksm_want; then
        [ "$(cat "$KSM_SYS/run" 2>/dev/null)" = 1 ] && {
            [ -f "$W/ksm.state" ] || echo 1 > "$W/ksm.state" 2>/dev/null || true
            echo 0 > "$KSM_SYS/run" 2>/dev/null || true
        }
        t "ksm: off (KSM=${KSM:-auto})"
        return 0
    fi
    [ -f "$W/ksm.state" ] || cat "$KSM_SYS/run" > "$W/ksm.state" 2>/dev/null || true
    [ -w "$KSM_SYS/pages_to_scan" ] && echo 64 > "$KSM_SYS/pages_to_scan" 2>/dev/null || true
    [ -w "$KSM_SYS/sleep_millisecs" ] && echo 500 > "$KSM_SYS/sleep_millisecs" 2>/dev/null || true
    echo 1 > "$KSM_SYS/run" 2>/dev/null && t "ksm: on (pages_to_scan=64, sleep_millisecs=500)"
    return 0
}
ksm_restore() {
    [ -f "$W/ksm.state" ] || return 0
    [ -w "$KSM_SYS/run" ] && cat "$W/ksm.state" > "$KSM_SYS/run" 2>/dev/null || true
    rm -f "$W/ksm.state"
    return 0
}
vm_tune_on() {
    # compaction_proactiveness（只有 5.15 有）：内核每半秒醒一次主动整理内存，真机上它扫的页占全部整理的 99% 以上；0 = 只按需整理
    for _vt_kv in "page-cluster:0" "compaction_proactiveness:${VM_COMPACT_PROACTIVE:-0}" "vfs_cache_pressure:${VM_VFS_CACHE_PRESSURE:-60}" "dirty_background_ratio:${VM_DIRTY_BG_RATIO:-5}" "dirty_ratio:${VM_DIRTY_RATIO:-15}" "dirty_expire_centisecs:3000" "dirty_writeback_centisecs:1500" "stat_interval:10"; do
        _vt_k=${_vt_kv%%:*}; _vt_v=${_vt_kv#*:}; _vt_f=/proc/sys/vm/$_vt_k
        [ -w "$_vt_f" ] || continue
        [ -f "$W/vm.$_vt_k.orig" ] || cat "$_vt_f" > "$W/vm.$_vt_k.orig" 2>/dev/null || true
        echo "$_vt_v" > "$_vt_f" 2>/dev/null || true
    done
    # Linux CFS low-latency interactive preemption (saves .orig for clean restore)
    for _sk_kv in "sched_latency_ns:6000000" "sched_min_granularity_ns:1000000" "sched_wakeup_granularity_ns:1500000"; do
        _sk_k=${_sk_kv%%:*}; _sk_v=${_sk_kv#*:}; _sk_f=/proc/sys/kernel/$_sk_k
        [ -w "$_sk_f" ] || continue
        [ -f "$W/kern.$_sk_k.orig" ] || cat "$_sk_f" > "$W/kern.$_sk_k.orig" 2>/dev/null || true
        echo "$_sk_v" > "$_sk_f" 2>/dev/null || true
    done
    # Block I/O zero-overhead for eMMC & loop devices: noop/none scheduler, disable add_random & iostats
    for _bq in /sys/block/mmcblk*/queue /sys/block/loop*/queue; do
        [ -d "$_bq" ] || continue
        if [ -w "$_bq/scheduler" ]; then
            if grep -qw none "$_bq/scheduler" 2>/dev/null; then echo none > "$_bq/scheduler" 2>/dev/null || true
            elif grep -qw noop "$_bq/scheduler" 2>/dev/null; then echo noop > "$_bq/scheduler" 2>/dev/null || true; fi
        fi
        [ -w "$_bq/add_random" ] && echo 0 > "$_bq/add_random" 2>/dev/null || true
        [ -w "$_bq/iostats" ] && echo 0 > "$_bq/iostats" 2>/dev/null || true
    done
}
vm_tune_restore() {
    for _vt_k in page-cluster compaction_proactiveness vfs_cache_pressure dirty_background_ratio dirty_ratio dirty_expire_centisecs dirty_writeback_centisecs stat_interval; do
        [ -f "$W/vm.$_vt_k.orig" ] || continue
        [ -w "/proc/sys/vm/$_vt_k" ] && cat "$W/vm.$_vt_k.orig" > "/proc/sys/vm/$_vt_k" 2>/dev/null || true
        rm -f "$W/vm.$_vt_k.orig"
    done
    for _sk_k in sched_latency_ns sched_min_granularity_ns sched_wakeup_granularity_ns; do
        [ -f "$W/kern.$_sk_k.orig" ] || continue
        [ -w "/proc/sys/kernel/$_sk_k" ] && cat "$W/kern.$_sk_k.orig" > "/proc/sys/kernel/$_sk_k" 2>/dev/null || true
        rm -f "$W/kern.$_sk_k.orig"
    done
}

zram_grow() {
    mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    [ -n "$mt" ] && [ "$mt" -lt 700000 ] || return 0
    Z=/sys/block/zram0
    grep -q '^/dev/zram0 ' /proc/swaps || return 0
    # 256 MB 档（PW2 / KT2，内存不到 400 MB）不能照 512 MB 档扩到 256 MB：那等于全部物理内存，压满时光压缩后的数据就占约 85 MB，
    # Android 自己没地方待（性能数据 12-22：一台 PW2 的日志里确实扩成了 256 MB）。这一档最多 160 MB，机型文件给的更小就用更小的。
    want_mb=256
    if [ "$mt" -lt 400000 ]; then
        want_mb=160
        case "${ZRAM_MB:-}" in ''|*[!0-9]*) ;; *) [ "$ZRAM_MB" -gt 0 ] && [ "$ZRAM_MB" -lt 160 ] && want_mb=$ZRAM_MB ;; esac
    fi
    want=$((want_mb * 1024 * 1024))
    [ "$(cat $Z/disksize 2>/dev/null)" -lt $want ] 2>/dev/null || return 0
    used=$(awk '$1 == "/dev/zram0" {print $4}' /proc/swaps)               # KB
    avail=$(awk '/^MemAvailable:/{a=$2} /^MemFree:/{f=$2} /^Buffers:/{b=$2} /^Cached:/{c=$2} END{if (a) print a; else if (f+b+c > 0) print f+b+c}' /proc/meminfo)
    [ -n "$used" ] && [ -n "$avail" ] && [ "$avail" -gt $((used + 80000)) ] || { t "zram: not enough free memory to resize (used ${used}kB, avail ${avail}kB)"; return 0; }
    prio=$(awk '$1 == "/dev/zram0" {print $5}' /proc/swaps)
    case "$prio" in ""|-*) prio=100 ;; esac      # 内核自动分配的负优先级 swapon -p 不接受
    swapoff /dev/zram0 2>/dev/null || { t "zram: swapoff failed"; return 0; }
    echo 1 > $Z/reset
    zram_algo_lz4 "$Z"
    if echo $want > $Z/disksize && mkswap /dev/zram0 >/dev/null 2>&1 && swapon_prio "${prio:-100}" /dev/zram0; then
        t "zram0 resized to ${want_mb}MB"
    else
        # 扩不成就恢复成原来的 128 MB，不能让 Kindle 没有交换区
        echo 1 > $Z/reset; zram_algo_lz4 "$Z"; echo $((128 * 1024 * 1024)) > $Z/disksize && mkswap /dev/zram0 >/dev/null 2>&1 && swapon_prio "${prio:-100}" /dev/zram0
        t "zram: resize failed, restored 128MB"
    fi
}
zram_on() {
    overcommit_on
    heap_fix
    vm_tune_on
    tune_apply
    lmk_kernel_tune
    ksm_on
    Z=/sys/block/zram0
    case "${ZRAM_MB:-512}" in auto|default) ZRAM_MB=512 ;; esac
    if [ -e $Z/disksize ] && [ "${ZRAM_MB:-0}" -gt 0 ] 2>/dev/null; then
        # 3.0 内核（zram 是我们加载的模块，Kindle 自己没开）：按内存定大小，压缩后满载约占三分之一
        # 4.1 内核（zram 编进内核了）同样按内存封顶：默认的 512 在 512 MB 机型上压满要占约 170 MB 实际内存
        case "$(uname -r)" in 3.*|4.1.*) mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
            if [ "$mt" -lt 400000 ] 2>/dev/null; then
                [ "$ZRAM_MB" -gt 160 ] && ZRAM_MB=160
            else [ "$ZRAM_MB" -gt 256 ] && ZRAM_MB=256; fi ;; esac
        # 512 MB 机型上 Kindle 自己已经开了 128 MB 的 zram0，其中大半被 Kindle 的 Java 界面占着；系统一跑起来交换区就满，
        # 一直在回收内存（KT5 模拟器实测 SwapFree 0、kswapd 长期占 CPU），非常卡。Android 启动前内存还宽裕时把它扩到
        # 256 MB（压缩后满载约占 85 MB 实际内存）。swapoff 要把已经换出的页读回来：可用内存不够就不动。扩大后不改回去。
        zram_grow
        if ! grep -q '^/dev/zram0 ' /proc/swaps; then
            [ "$(cat $Z/disksize)" != 0 ] && echo 1 > $Z/reset
            if [ "$(cat $Z/disksize)" = 0 ]; then
                zram_algo_lz4 "$Z"
                echo $((ZRAM_MB * 1048576)) > $Z/disksize && mkswap /dev/zram0 >/dev/null && swapon_prio 100 /dev/zram0 || {
                    echo 1 > $Z/reset 2>/dev/null; t "zram failed"; }
            else
                t "zram0 busy, skipped"
            fi
        fi
        [ -f $W/zram.state ] || echo "$(cat /proc/sys/vm/swappiness) $(cat $W/vm.page-cluster.orig 2>/dev/null || cat /proc/sys/vm/page-cluster)" > $W/zram.state
        # swappiness：957 MB 的 PW6 用 40（100 会把正在用的应用页也换出去，再用时要从 zram 解压回来）。
        # 512 MB 机型用 100：内存紧的时候 40 让内核去扔文件页（应用的 odex / apk 代码），下一次用到就是一次读盘的主缺页；
        # 换成往 zram 里压匿名页更便宜（docs/slim-android.md 第 7 节）。设置里写 VM_SWAPPINESS 可覆盖。
        sw=40; lowmem_ram && sw=100
        echo ${VM_SWAPPINESS:-$sw} > /proc/sys/vm/swappiness
        echo 0 > /proc/sys/vm/page-cluster
        # 空闲页余量按屏幕大小定（同完整版 27751a1e；以前 Mini 只有手工指定 VM_WATERMARK 时才动）
        vm_headroom_apply
        type zram_extra >/dev/null 2>&1 && zram_extra     # zram0 被占着、比 ZRAM_MB 小：再加一块（memkeep.sh）
        t "zram ${ZRAM_MB}MB on"
    fi
    swapfile_on        # 256 MB 机型或显式 SWAPFILE_MB>0：在 zram 之后作为二层溢流运存（prio 10）
}
zram_restore() {
    type mem_keep_off >/dev/null 2>&1 && mem_keep_off
    overcommit_restore
    lmk_kernel_restore
    tune_restore
    _had_pc=0; [ -f $W/vm.page-cluster.orig ] && _had_pc=1
    vm_tune_restore
    ksm_restore
    swapfile_off
    [ -f $W/zram.state ] || return 0
    read sw pc < $W/zram.state
    echo $sw > /proc/sys/vm/swappiness
    [ "$_had_pc" = 0 ] && [ -n "$pc" ] && echo $pc > /proc/sys/vm/page-cluster
    rm -f $W/zram.state
    [ -f $W/wsf.state ] && cat $W/wsf.state > /proc/sys/vm/watermark_scale_factor 2>/dev/null; rm -f $W/wsf.state
    [ -f $W/efk.state ] && cat $W/efk.state > /proc/sys/vm/extra_free_kbytes 2>/dev/null; rm -f $W/efk.state
}
# ---- 空闲页余量按屏幕大小定（翻页卡顿，12-25）----
# 四份真机诊断包（#624 3.0.35、#614 4.1.15、#626 4.9、#623 5.15）里 low / high 水位都只比 min 高 1–2 MB（min 1040 页、low 1300、
# high 1560），而翻一页应用要一次申请至少一张整屏 32 位图（1072×1448 是 6.2 MB，彩屏 1272×1696 是 8.6 MB）：空闲页一下掉到 min
# 以下，回收落在应用自己的线程里（直接回收，vmstat 的 allocstall：四台分别 21438、4296、6720、195156 次）——就是“停一会儿再翻
# 页会卡、连着翻反而不卡”（#614：连着翻时刚放掉的那张图的页还在空闲链表里）。
# Android 自己的做法是按屏幕大小设 vm.extra_free_kbytes（ProcessList.updateOomLevels：三张整屏图），让 kswapd 提前在后台回收；
# 我们的容器里 /proc/sys 是只读的，它设不上，这里由宿主来设：
#   4.6 以上内核（4.9 / 5.15）：watermark_scale_factor，让 min→low、low→high 各差“余量”：小内存 1 张整屏图（且不低于原来的 100），
#       700 MB 以上 2 张（以前这一档不动，默认 10 = 只差约 1 MB）；上限 400（4%）。
#   没有它、但有 extra_free_kbytes 的内核（4.1.15）：小内存 1.5 张，700 MB 以上 2 张；上限是内存的 5%。
#   两样都没有的内核（3.0.35）：这里不动（min_free_kbytes 调大只会多占不能用的内存，换不来余量）。
# 代价：页缓存少这么多。VM_WATERMARK=数字 指定 / 0、off 不动；VM_EXTRA_FREE_KB=数字（kB）指定 / 0、off 不动。stop 时恢复原值。
vm_frame_kb() { # 一张整屏 32 位图有多少 kB：短边 × 长边（按 3:4 算）× 4 字节
    _vf=$(fb_short_side 2>/dev/null); case "$_vf" in ''|*[!0-9]*) _vf=1072 ;; esac
    { [ "$_vf" -ge 600 ] && [ "$_vf" -le 2400 ]; } || _vf=1072
    echo $(( _vf * (_vf * 4 / 3) * 4 / 1024 ))
}
vm_headroom_apply() {
    _vh_mt=$(awk '/^MemTotal:/{print $2; exit}' ${VM_PROC:-/proc}/meminfo 2>/dev/null); case "$_vh_mt" in ''|0|*[!0-9]*) return 0 ;; esac
    _vh_f=$(vm_frame_kb); _vh_low=0; [ "$_vh_mt" -lt 700000 ] && _vh_low=1
    _vh_sys=${VM_PROC:-/proc}/sys/vm
    if [ -e $_vh_sys/watermark_scale_factor ]; then
        _wsf=${VM_WATERMARK:-auto}
        case "$_wsf" in
            auto) if [ $_vh_low = 1 ]; then _vh_gap=$_vh_f; else _vh_gap=$((_vh_f * 2)); fi
                  _wsf=$(( (_vh_gap * 10000 + _vh_mt - 1) / _vh_mt ))
                  [ $_vh_low = 1 ] && [ "$_wsf" -lt 100 ] && _wsf=100
                  [ "$_wsf" -gt 400 ] && _wsf=400 ;;
            0|off|*[!0-9]*) _wsf= ;;
        esac
        if [ -n "$_wsf" ] && [ -w $_vh_sys/watermark_scale_factor ]; then
            [ -f $W/wsf.state ] || cat $_vh_sys/watermark_scale_factor > $W/wsf.state
            echo "$_wsf" > $_vh_sys/watermark_scale_factor 2>/dev/null && t "vm: watermark_scale_factor $(cat $W/wsf.state) -> $_wsf (screen frame $_vh_f kB, MemTotal $_vh_mt kB)"
        fi
    elif [ -e $_vh_sys/extra_free_kbytes ]; then
        _vh_e=${VM_EXTRA_FREE_KB:-auto}
        case "$_vh_e" in
            auto) if [ $_vh_low = 1 ]; then _vh_e=$((_vh_f * 3 / 2)); else _vh_e=$((_vh_f * 2)); fi
                  [ "$_vh_e" -gt $((_vh_mt / 20)) ] && _vh_e=$((_vh_mt / 20)) ;;
            0|off|*[!0-9]*) _vh_e= ;;
        esac
        if [ -n "$_vh_e" ] && [ -w $_vh_sys/extra_free_kbytes ]; then
            _vh_cur=$(cat $_vh_sys/extra_free_kbytes 2>/dev/null); case "$_vh_cur" in ''|*[!0-9]*) _vh_cur=0 ;; esac
            if [ "$_vh_cur" -lt "$_vh_e" ] || [ -n "${VM_EXTRA_FREE_KB:-}" ]; then
                [ -f $W/efk.state ] || echo "$_vh_cur" > $W/efk.state
                echo "$_vh_e" > $_vh_sys/extra_free_kbytes 2>/dev/null && t "vm: extra_free_kbytes $_vh_cur -> $_vh_e (screen frame $_vh_f kB, MemTotal $_vh_mt kB)"
            fi
        fi
    else
        t "vm: no watermark_scale_factor / extra_free_kbytes on this kernel, free-page headroom left as it is"
    fi
    return 0
}

# CPU governor (from rel-next-perf): powersave while frozen, restore on thaw. Fail-soft.
cpu_gov_set() {
    want=$1
    [ -n "$want" ] || return 0
    for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        [ -f "$g" ] || continue
        if [ ! -f $W/cpu_gov.state ]; then
            cat "$g" > $W/cpu_gov.state
        fi
        echo "$want" > "$g" 2>/dev/null || true
    done
    [ -f $W/cpu_gov.state ] && t "cpu_gov -> $want (was $(cat $W/cpu_gov.state))"
}
cpu_gov_restore() {
    [ -f $W/cpu_gov.state ] || return 0
    prev=$(cat $W/cpu_gov.state)
    for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        [ -f "$g" ] || continue
        echo "$prev" > "$g" 2>/dev/null || true
    done
    rm -f $W/cpu_gov.state
    t "cpu_gov restored -> $prev"
}
# Pillar 4: Responsive CPU Governor Boost (ondemand / interactive).
# Saves original values once to $W/cpu_gov_tune.orig and restores on stop.sh.
cpu_gov_tune_on() {
    _cgt_gov=""
    for _cgt_g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        [ -r "$_cgt_g" ] || continue
        read -r _cgt_gov < "$_cgt_g" 2>/dev/null || true
        [ -n "$_cgt_gov" ] && break
    done
    [ -n "$_cgt_gov" ] || return 0
    case "$_cgt_gov" in
        ondemand)
            _cgt_kvs="up_threshold:80 sampling_down_factor:1 io_is_busy:1" ;;
        interactive)
            _cgt_kvs="go_hispeed_load:85 min_sample_time:20000 timer_rate:40000" ;;
        *)
            return 0 ;;
    esac
    _cgt_dir=""
    for _cgt_d in "/sys/devices/system/cpu/cpufreq/$_cgt_gov" \
                  "/sys/devices/system/cpu/cpu0/cpufreq/$_cgt_gov" \
                  "/sys/devices/system/cpu/cpufreq/policy0/$_cgt_gov"; do
        [ -d "$_cgt_d" ] && { _cgt_dir=$_cgt_d; break; }
    done
    [ -n "$_cgt_dir" ] || return 0
    _cgt_save=0
    [ -f "$W/cpu_gov_tune.orig" ] || _cgt_save=1
    _cgt_applied=""
    for _cgt_kv in $_cgt_kvs; do
        _cgt_k=${_cgt_kv%%:*}; _cgt_v=${_cgt_kv#*:}
        _cgt_f="$_cgt_dir/$_cgt_k"
        [ -w "$_cgt_f" ] || continue
        if [ "$_cgt_save" = 1 ]; then
            _cgt_old=$(cat "$_cgt_f" 2>/dev/null | head -n 1)
            [ -n "$_cgt_old" ] && printf '%s %s\n' "$_cgt_f" "$_cgt_old" >> "$W/cpu_gov_tune.orig" 2>/dev/null || true
        fi
        if echo "$_cgt_v" > "$_cgt_f" 2>/dev/null; then
            _cgt_applied="${_cgt_applied:+$_cgt_applied }$_cgt_k=$_cgt_v"
        fi
    done
    [ -n "$_cgt_applied" ] && t "[turbo] cpu_gov_tune ($_cgt_gov): $_cgt_applied"
    return 0
}
cpu_gov_tune_restore() {
    [ -f "$W/cpu_gov_tune.orig" ] || return 0
    while read -r _cgt_f _cgt_old; do
        [ -n "$_cgt_f" ] && [ -n "$_cgt_old" ] && [ -w "$_cgt_f" ] && echo "$_cgt_old" > "$_cgt_f" 2>/dev/null || true
    done < "$W/cpu_gov_tune.orig"
    rm -f "$W/cpu_gov_tune.orig"
    t "[turbo] cpu_gov_tune restored"
    return 0
}

# 存储预读：Kindle 把 eMMC 和 loop 设备的 read_ahead_kb 设成 4（每次缺页只读一页）。Android 的应用是几十到一百多 MB 的
# 预编译文件，靠缺页读进来，4 KB 预读时冷启动很慢。PW6 实测（清掉缓存后）：微信读书冷启动 3.6–4.1 s -> 2.5–2.8 s，
# 到界面可见 8.5–9.2 s -> 5.9–6.3 s；Android 开机 15.8 s -> 12.9 s。128 和 256/512/1024 没有差别，取最小的。
# 只调大、不调小；原值记在内存盘里，stop 时恢复。
readahead_on() {
    _ra_def=256; _ra_ldef=256
    if lowmem_ram 2>/dev/null; then
        _ra_nc=${CPU_CORES:-$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)}
        if [ "${_ra_nc:-1}" -le 1 ] 2>/dev/null; then
            _ra_def=64; _ra_ldef=32
        else
            _ra_def=128; _ra_ldef=128
        fi
    fi
    [ "${READAHEAD_KB:-$_ra_def}" -gt 0 ] 2>/dev/null || return 0
    : > $W/readahead.saved
    : > $W/iosched.saved
    # 4.1 内核（PW4 / 入门款 2019 / Oasis 2 / 3）的 eMMC 走 falcon_blk，叫 mmcblk1 / mmcblk2，不是 mmcblk0
    for b in /sys/block/mmcblk[0-9] /sys/block/loop[0-9]*; do
        [ -d "$b" ] || continue
        case "$b" in */loop*) [ -s "$b/loop/backing_file" ] || continue ;; esac
        f=$b/queue/read_ahead_kb
        if [ -w "$f" ]; then
            ra=${READAHEAD_KB:-$_ra_def}
            case "$b" in */loop*) ra=${LOOP_READAHEAD_KB:-$_ra_ldef} ;; esac
            old=$(cat "$f" 2>/dev/null)
            if [ -n "$old" ]; then
                case "$b" in
                    */loop*)
                        if [ "$old" != "$ra" ]; then
                            echo "$b $old" >> $W/readahead.saved
                            echo "$ra" > "$f" 2>/dev/null || true
                        fi ;;
                    *)
                        if [ "$old" -lt "$ra" ] 2>/dev/null; then
                            echo "$b $old" >> $W/readahead.saved
                            echo "$ra" > "$f" 2>/dev/null || true
                        fi ;;
                esac
            fi
        fi
        sf=$b/queue/scheduler
        if [ -w "$sf" ]; then
            sraw=$(cat "$sf" 2>/dev/null)
            scur=$(printf '%s' "$sraw" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
            for swant in noop none; do
                case " $sraw " in
                    *" $swant "*|*" [$swant] "*)
                        if [ -n "$scur" ] && [ "$scur" != "$swant" ]; then
                            if echo "$swant" > "$sf" 2>/dev/null; then
                                echo "$b $scur" >> $W/iosched.saved
                            fi
                        fi
                        break ;;
                esac
            done
        fi
    done
    return 0
}
readahead_restore() {
    if [ -f $W/readahead.saved ]; then
        while read b old; do [ -w "$b/queue/read_ahead_kb" ] && echo "$old" > "$b/queue/read_ahead_kb" 2>/dev/null; done < $W/readahead.saved
        rm -f $W/readahead.saved
    fi
    if [ -f $W/iosched.saved ]; then
        while read b old; do [ -w "$b/queue/scheduler" ] && echo "$old" > "$b/queue/scheduler" 2>/dev/null; done < $W/iosched.saved
        rm -f $W/iosched.saved
    fi
    return 0
}

# ---- 交换文件（两级混合虚拟运存：存储转运存，挂在 zRAM 之后作为二层溢流运存）----
# 物理内存 < 400 MB（256 MB 机型，或用户显式设置 SWAPFILE_MB > 0）且 $SYS ext4 剩余空间 > 512 MB 时，
# 创建/复用 $SYS/vdswap.img（默认 256 MB，chmod 600，swapon -p 10）。停机时安全 swapoff 并保留文件供下次秒启。
swapfile_mb() {
    case "${SWAPFILE_MB:-auto}" in
        auto)
            _sm_mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)
            if type single_app_active >/dev/null 2>&1 && single_app_active; then
                if [ -n "$_sm_mt" ] && [ "$_sm_mt" -lt 350000 ] 2>/dev/null; then
                    echo 0    # 256 MB 单应用：GitHub #65 实测磁盘交换文件从来没用上（全在 zram），不再建
                elif [ -n "$_sm_mt" ] && [ "$_sm_mt" -le 614400 ] 2>/dev/null; then
                    echo 128
                else
                    echo 0
                fi
            elif [ -n "$_sm_mt" ] && [ "$_sm_mt" -lt 400000 ] 2>/dev/null; then
                echo 256
            else
                echo 0
            fi ;;
        *[!0-9]*|'') echo 0 ;;
        *)
            if [ "$SWAPFILE_MB" -gt 256 ] 2>/dev/null; then echo 256; else echo "$SWAPFILE_MB"; fi ;;
    esac
}
swapfile_on() {
    _sf_n=$(swapfile_mb)
    [ -n "$SYS" ] && [ -d "$SYS" ] || return 0
    _sf="$SYS/vdswap.img"
    if ! [ "$_sf_n" -gt 0 ] 2>/dev/null; then
        # 不用交换文件了（机型设置改成 0，或用户关掉）：以前建的、写了一半的都删掉，最多还回 256 MB。还开着的不动
        if [ -f "$_sf" ] && [ -r /proc/swaps ] && ! grep -q "vdswap\.img" /proc/swaps; then
            rm -f "$_sf" && t "swapfile: not used on this model, old file removed"
        fi
        return 0
    fi
    grep -q "^$_sf " /proc/swaps 2>/dev/null && { touch "$W/swapfile.on" 2>/dev/null || true; return 0; }
    command -v swapon >/dev/null 2>&1 && command -v mkswap >/dev/null 2>&1 || { t "swapfile: no swapon/mkswap"; return 0; }
    _sf_have=$(( $(stat -c %s "$_sf" 2>/dev/null || echo 0) / 1048576 ))
    if [ "$_sf_have" != "$_sf_n" ]; then
        # 第一次开机要新建：写 128 MB 真机上要 10–65 秒，全挡在 Android 前面。zram 已经开着就先不建（真机日志里第一次启动没有一台用到它），
        # 等微信读书出来以后在后台慢慢写（afterboot.sh → swapfile_late）；没有 zram 的机型照旧马上建
        if [ -z "${SWAPFILE_NOW:-}" ] && grep -q '^/dev/zram' /proc/swaps 2>/dev/null; then
            rm -f "$_sf"; : > "$W/swapfile.defer" 2>/dev/null
            t "swapfile: ${_sf_n} MB will be created after the app is up (zram is on)"
            return 0
        fi
        rm -f "$_sf"
        _sf_free=$(df -Pm "$SYS" 2>/dev/null | awk 'NR==2{print $4}')
        [ -n "$_sf_free" ] || _sf_free=$(df -m "$SYS" 2>/dev/null | awk 'NR==2{print $4}')
        if [ -z "$_sf_free" ] || [ "$_sf_free" -le 512 ] 2>/dev/null || [ "$_sf_free" -lt "$_sf_n" ] 2>/dev/null; then
            t "swapfile: not enough space on $SYS (${_sf_free:-?} MB free, need >512 MB)"
            return 0
        fi
        t "swapfile: creating ${_sf_n} MB $_sf"
        swapfile_fill "$_sf" "$_sf_n" \
            && chmod 600 "$_sf" \
            && mkswap "$_sf" >/dev/null 2>&1 \
            || { rm -f "$_sf"; t "swapfile: create failed"; return 0; }
    else
        chmod 600 "$_sf" 2>/dev/null || true
    fi
    swapon_prio 10 "$_sf" || { mkswap "$_sf" >/dev/null 2>&1 && swapon_prio 10 "$_sf"; } || { t "swapfile: swapon failed"; return 0; }
    if [ ! -f $W/zram.state ]; then
        echo "$(cat /proc/sys/vm/swappiness) $(cat $W/vm.page-cluster.orig 2>/dev/null || cat /proc/sys/vm/page-cluster)" > $W/zram.state
        echo ${VM_SWAPPINESS:-60} > /proc/sys/vm/swappiness
        echo 0 > /proc/sys/vm/page-cluster
    fi
    touch "$W/swapfile.on" 2>/dev/null || true
    t "swapfile: ${_sf_n} MB on ($_sf, prio 10)"
}
# 写满这么大的文件。SWAPFILE_SLOW=1：4 MB 一段、段与段之间歇 1 秒，翻页读盘不被它堵住；停止 / 返回时马上放弃（半截文件由调用者删）
swapfile_fill() {
    [ -n "${SWAPFILE_SLOW:-}" ] || { nice -n 10 dd if=/dev/zero of="$1" bs=1048576 count="$2" 2>/dev/null; return; }
    _sff_i=0
    while [ "$_sff_i" -lt "$2" ]; do
        type ab_stopping >/dev/null 2>&1 && ab_stopping && return 1
        nice -n 19 dd if=/dev/zero of="$1" bs=1048576 count=4 seek="$_sff_i" conv=notrunc 2>/dev/null || return 1
        _sff_i=$((_sff_i + 4)); sleep 1
    done
    return 0
}
swapfile_late() {
    rm -f "$W/swapfile.defer"
    SWAPFILE_NOW=1; SWAPFILE_SLOW=1
    swapfile_on
    SWAPFILE_NOW=; SWAPFILE_SLOW=
}
swapfile_off() {
    _sf="$SYS/vdswap.img"
    if [ -n "$SYS" ] && grep -q "^$_sf " /proc/swaps 2>/dev/null; then
        if swapoff "$_sf" 2>/dev/null; then
            rm -f "$W/swapfile.on"
            t "swapfile: off ($_sf kept)"
        else
            t "swapfile: swapoff failed"
            # 停止时（Android 已经在停）：确认停了再关几次（#448/#450），关不掉 stop.sh 就不延迟卸载系统盘
            type sys_swap_off_sure >/dev/null 2>&1 && sys_swap_off_sure
        fi
    else
        rm -f "$W/swapfile.on" 2>/dev/null || true
    fi
    return 0
}

# ---- 机型调优（models/<机型>.conf 的键，都可以在 settings.conf 里改；空 = 不动，和以前一样）----------------------------
#   VM_VFS_CACHE_PRESSURE  VM_MIN_FREE_KB   运行期间的 vm 参数，停止时恢复（VM_SWAPPINESS 在 zram_on 里）
#   LCD_DENSITY            ro.sf.lcd_density（系统镜像里是 300，按 PW6 的 300 ppi；PW2 212 ppi、入门款 2019 167 ppi 要改）
#   CPU_GOV                Android 运行期间的 CPU 调速器（空 = 用 Kindle 的），停止时恢复
#   PAGE_KEYS              翻页键的输入设备名（Voyage fsr_keypad、Oasis 2/3 gpio-keys），绑进 Android（container.sh）
#   PAGE_KEYS_SWAP=1       两个键对调；PAGE_KEYS_MAP=volume|page|dpad  翻页键给 Android 的键码（VOLUME / PAGE_UP/DOWN / DPAD_LEFT/RIGHT，用户可在设置里改）
#   PAGE_KEYS_ENABLE       deviced 的属性名（空格分隔），Android 运行期间设成 1（Voyage：fsrkeypadEnable fsrkeypadPrevEnable fsrkeypadNextEnable）
#   FL_COLD / FL_WARM      前光：/sys/class/backlight/ 下冷光的名字；暖光 none | lipc（powerd currentAmberLevel）。桌面从 ctl/status 读
#   FL_LIPC0_DIM=1         powerd 的 flIntensity=0 不是关灯（PW1/PW2/Voyage/PW3，KOReader canTurnFrontlightOff=false）：关灯时再写 sysfs 0
#   PROC_LIMIT             ActivityManager 后台进程上限（开机后设；空 = 系统默认）。这些内核都没有 lowmemorykiller，
#                          系统自己的上限是唯一提前收掉后台应用的手段（docs/model-tuning.md）
# 块设备 I/O 调度器调优（优先 deadline 防止慢速 eMMC 写放大饿死前台翻页读，其次 noop 降低单核调度开销，退出自动恢复）
iosched_tune_on() {
    [ "${IOSCHED_TUNE:-1}" = 1 ] || return 0
    _ios_ok=0
    for _ios_f in /sys/block/mmcblk*/queue/scheduler; do
        [ -w "$_ios_f" ] || continue
        _ios_raw=$(cat "$_ios_f" 2>/dev/null) || continue
        _ios_cur=$(printf '%s\n' "$_ios_raw" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')
        _ios_tgt=
        case " $_ios_raw " in
            *" deadline "*|*" [deadline] "*) _ios_tgt=deadline ;;
            *" mq-deadline "*|*" [mq-deadline] "*) _ios_tgt=mq-deadline ;;
            *" noop "*|*" [noop] "*) _ios_tgt=noop ;;
            *" none "*|*" [none] "*) _ios_tgt=none ;;
        esac
        [ -n "$_ios_tgt" ] && [ "$_ios_tgt" != "$_ios_cur" ] || continue
        _ios_dev=${_ios_f#/sys/block/}; _ios_dev=${_ios_dev%%/queue/scheduler}
        [ -f "$W/iosched.$_ios_dev.state" ] || printf '%s\n' "$_ios_cur" > "$W/iosched.$_ios_dev.state" 2>/dev/null
        echo "$_ios_tgt" > "$_ios_f" 2>/dev/null && _ios_ok=1
    done
    [ "$_ios_ok" = 1 ] && t "iosched: tuned eMMC scheduler -> ${_ios_tgt:-deadline/noop}"
}
iosched_tune_restore() {
    for _ios_st in "$W"/iosched.*.state; do
        [ -f "$_ios_st" ] || continue
        _ios_dev=${_ios_st##*/iosched.}; _ios_dev=${_ios_dev%.state}
        _ios_f="/sys/block/$_ios_dev/queue/scheduler"
        [ -w "$_ios_f" ] && cat "$_ios_st" > "$_ios_f" 2>/dev/null
        rm -f "$_ios_st"
    done
}
# 单核 CFS 调度延迟调优（参考 @shisandudetaipingyang / veradroid-mini-kpw4）：缩短单核机型前台线程调度切片，退出时自动恢复
cfs_tune_on() {
    _sc_c=${CPU_CORES:-$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)}
    [ "${_sc_c:-2}" -le 1 ] 2>/dev/null || return 0
    [ "${CFS_TUNE:-1}" = 1 ] || return 0
    _cfs_ok=0
    for _cfs_kv in "sched_latency_ns:${SCHED_LATENCY_NS:-6000000}" \
                   "sched_min_granularity_ns:${SCHED_MIN_GRANULARITY:-750000}" \
                   "sched_wakeup_granularity_ns:${SCHED_WAKEUP_GRANULARITY:-1000000}"; do
        _cfs_k=${_cfs_kv%%:*}; _cfs_v=${_cfs_kv#*:}
        _cfs_f=/proc/sys/kernel/$_cfs_k
        [ -w "$_cfs_f" ] || continue
        [ -f "$W/cfs.$_cfs_k.state" ] || cat "$_cfs_f" > "$W/cfs.$_cfs_k.state" 2>/dev/null || continue
        echo "$_cfs_v" > "$_cfs_f" 2>/dev/null && _cfs_ok=1
    done
    [ "$_cfs_ok" = 1 ] && t "cfs: single-core tuned (latency=${SCHED_LATENCY_NS:-6000000} min=${SCHED_MIN_GRANULARITY:-750000} wakeup=${SCHED_WAKEUP_GRANULARITY:-1000000})"
}
cfs_tune_restore() {
    for _cfs_k in sched_latency_ns sched_min_granularity_ns sched_wakeup_granularity_ns; do
        [ -f "$W/cfs.$_cfs_k.state" ] || continue
        [ -w "/proc/sys/kernel/$_cfs_k" ] && cat "$W/cfs.$_cfs_k.state" > "/proc/sys/kernel/$_cfs_k" 2>/dev/null && rm -f "$W/cfs.$_cfs_k.state"
    done
}
TUNE_VM="vfs_cache_pressure:VM_VFS_CACHE_PRESSURE min_free_kbytes:VM_MIN_FREE_KB"
tune_apply() {
    t "model profile: ${MODEL_SUB:-none} ($(uname -r), board $(cut -c1-3 /proc/board_id 2>/dev/null), fb $(fb_short_side), MemTotal $(awk '/^MemTotal:/{print $2}' /proc/meminfo) kB)"
    for kv in $TUNE_VM; do
        k=${kv%%:*}; eval "v=\$${kv#*:}"
        f=/proc/sys/vm/$k
        case "$v" in ''|*[!0-9]*) continue ;; esac
        [ -w "$f" ] || continue
        # min_free_kbytes 只往上调：PW3 的 3.0 内核默认已经是 4160（模拟器实测），比按公式估的大
        [ $k = min_free_kbytes ] && [ "$(cat $f)" -ge "$v" ] 2>/dev/null && [ ! -f $W/vm.$k.state ] && { t "vm: $k stays $(cat $f) (>= $v)"; continue; }
        [ -f $W/vm.$k.state ] || cat $f > $W/vm.$k.state
        echo "$v" > $f 2>/dev/null && t "vm: $k=$v (was $(cat $W/vm.$k.state))"
    done
    if [ -n "$CPU_GOV" ]; then
        for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
            [ -f "$g" ] || continue
            grep -qw "$CPU_GOV" ${g%/*}/scaling_available_governors 2>/dev/null || { t "cpu: governor $CPU_GOV not available"; break; }
            [ -f $W/cpu_gov_run.state ] || cat "$g" > $W/cpu_gov_run.state
            echo "$CPU_GOV" > "$g" 2>/dev/null
        done
        [ -f $W/cpu_gov_run.state ] && t "cpu: governor $CPU_GOV (was $(cat $W/cpu_gov_run.state))"
    fi
    cpu_gov_tune_on 2>/dev/null || true
    cfs_tune_on 2>/dev/null || true
    iosched_tune_on 2>/dev/null || true
    f=$R/system/build.prop
    case "$LCD_DENSITY" in
        ''|*[!0-9]*) ;;
        *) if [ -f "$f" ] && ! grep -q "^ro.sf.lcd_density=$LCD_DENSITY\$" "$f"; then
               if grep -q '^ro.sf.lcd_density=' "$f"; then prop_sed_inplace "s|^ro.sf.lcd_density=.*|ro.sf.lcd_density=$LCD_DENSITY|" "$f"; else echo "ro.sf.lcd_density=$LCD_DENSITY" >> "$f"; fi
               t "display: ro.sf.lcd_density=$LCD_DENSITY"
           fi ;;
    esac
    page_keys_layout
    # 前光的机型参数给 action.sh（手势进程不读 settings.sh，只读这个小文件）
    { echo "FL_COLD=$FL_COLD"; echo "FL_WARM=$FL_WARM"; echo "FL_LIPC0_DIM=${FL_LIPC0_DIM:-0}"; } > $W/fl.conf 2>/dev/null
    # Voyage 的 PagePress：deviced 的 fsrkeypad*Enable 决定压感键发不发事件（Kindle 只在阅读界面打开）。Android 运行期间打开，停止时恢复
    : > $W/pk.state
    for k in $PAGE_KEYS_ENABLE; do
        case "$k" in *[!A-Za-z]*) continue ;; esac
        v=$(lipc-get-prop com.lab126.deviced $k 2>/dev/null) || continue
        echo "$k $v" >> $W/pk.state
        lipc-set-prop -i com.lab126.deviced $k 1 2>/dev/null && t "keys: deviced $k=1 (was $v)"
    done
    return 0
}
tune_restore() {
    if [ -s $W/pk.state ]; then
        while read k v; do lipc-set-prop -i com.lab126.deviced $k "$v" 2>/dev/null; done < $W/pk.state
    fi
    rm -f $W/pk.state $W/fl.conf
    for kv in $TUNE_VM; do
        k=${kv%%:*}
        [ -f $W/vm.$k.state ] || continue
        cat $W/vm.$k.state > /proc/sys/vm/$k 2>/dev/null
        rm -f $W/vm.$k.state
    done
    cpu_gov_tune_restore 2>/dev/null || true
    cfs_tune_restore 2>/dev/null || true
    iosched_tune_restore 2>/dev/null || true
    if [ -f $W/cpu_gov_run.state ]; then
        prev=$(cat $W/cpu_gov_run.state)
        for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do [ -f "$g" ] && echo "$prev" > "$g" 2>/dev/null; done
        rm -f $W/cpu_gov_run.state $W/cpu_gov.state
    else
        cpu_gov_restore 2>/dev/null || true
    fi
    return 0
}
# 翻页键的键位表（Android 先按设备名找 /system/usr/keylayout/<名字>.kl，找不到才用 Generic.kl）。只写两个翻页键：
# 同一个设备上别的键（万一有电源键）在 Android 里就没有映射，不会让 Android 自己去睡眠。
# PAGE_KEYS_MAP（设置 → 手势 → 实体翻页键，和蓝牙翻页器的 BT_PT_MAP 同一套值）：
#   volume（默认）下一页 = VOLUME_DOWN、上一页 = VOLUME_UP：掌阅 / 微信读书 / 起点 / QQ 阅读 / 多看 / 阅读（Legado）都认音量键，
#          认 PAGE_UP / PAGE_DOWN 的少（社区 Oasis 3：掌阅精选按翻页键没反应）；蓝牙翻页器、机身双击也默认发音量键
#   page   PAGE_DOWN / PAGE_UP（0.8.13 以前的默认）
#   dpad   DPAD_RIGHT / DPAD_LEFT
# 改了 PK_CHANGED=1。
page_keys_name() {
    [ -n "$PAGE_KEYS" ] || return 0
    case "$PAGE_KEYS" in *[!A-Za-z0-9_.\|-]*) return 0 ;; esac
    _pkm=$(awk -v pat="\"($PAGE_KEYS)\"" '/^N: Name=/ { if ($0 ~ pat) { s=$0; sub(/^N: Name="/, "", s); sub(/"$/, "", s); print s; exit } }' /proc/bus/input/devices 2>/dev/null)
    case "$_pkm" in
        ''|*[!A-Za-z0-9_.-]*)
            case "$PAGE_KEYS" in
                *\|*) printf '%s\n' "${PAGE_KEYS%%|*}" ;;
                *)    printf '%s\n' "$PAGE_KEYS" ;;
            esac ;;
        *) printf '%s\n' "$_pkm" ;;
    esac
}
page_keys_layout() {
    PK_CHANGED=
    [ -n "$PAGE_KEYS" ] && [ -d "$R/system/usr/keylayout" ] || return 0
    _pkname=$(page_keys_name)
    [ -n "$_pkname" ] || return 0
    case "$PAGE_KEYS_MAP" in
        page) up=PAGE_UP; dn=PAGE_DOWN ;;
        dpad) up=DPAD_LEFT; dn=DPAD_RIGHT ;;
        *)    up=VOLUME_UP; dn=VOLUME_DOWN ;;
    esac
    _sw=0; [ "$PAGE_KEYS_SWAP" = 1 ] && _sw=1
    _r180=0; type rot_deg >/dev/null 2>&1 && [ "$(rot_deg)" = 180 ] && _r180=1
    if [ "$_sw" != "$_r180" ]; then k104=$dn; k109=$up; else k104=$up; k109=$dn; fi
    f=$R/system/usr/keylayout/$_pkname.kl
    # On read-only SquashFS /system, ensure /system/usr/keylayout is bind-mounted writable in $W/keylayout
    if type sqsh_active >/dev/null 2>&1 && sqsh_active && [ -d "$R/system/usr/keylayout" ] && ! grep -q " $R/system/usr/keylayout " /proc/mounts 2>/dev/null; then
        mkdir -p "$W/keylayout" 2>/dev/null \
            && cp -a "$R/system/usr/keylayout"/. "$W/keylayout/" 2>/dev/null \
            && mount --bind "$W/keylayout" "$R/system/usr/keylayout" 2>/dev/null || true
    fi
    printf '# generated by VeraDroid (boot/lib/memory.sh page_keys_layout)\nkey 104   %s\nkey 109   %s\n' $k104 $k109 > $W/kl.new
    if ! cmp -s $W/kl.new "$f"; then
        if cp $W/kl.new "$f" && chmod 644 "$f"; then PK_CHANGED=1; t "keys: $_pkname.kl 104=$k104 109=$k109"
        else t "keys: cannot write $_pkname.kl (applies at the next Android start)"; fi
    fi
    rm -f $W/kl.new
    return 0
}
# 设置里改了 PAGE_KEYS_MAP（settings.sh settings_apply）：Android 运行中时让它重新打开翻页键设备。键位表只在打开设备时读
# （EventHub 盯着 /dev/input 的 IN_CREATE / IN_DELETE），所以在容器里把那个节点（container.sh 绑在 event2）换成同一个
# 设备号的字符设备：删掉 = 关设备，mknod = 用新键位表重新打开。不重启 Android；做不了就下次启动生效。
page_keys_apply() {
    page_keys_layout
    [ -n "$PK_CHANGED" ] && [ -n "$PAGE_KEYS" ] && alive $W/pid || return 0
    _pkn=$(awk -v pat="\"($PAGE_KEYS)\"" '/^N: Name=/ { m = ($0 ~ pat) }
        m && /^H: Handlers=/ { for (i = 1; i <= NF; i++) if (match($i, /event[0-9]+$/)) { print substr($i, RSTART); exit } }' /proc/bus/input/devices)
    _pkd=$(cat /sys/class/input/$_pkn/dev 2>/dev/null)
    case "$_pkd" in [0-9]*:[0-9]*) ;; *) t "keys: $PAGE_KEYS not found, new layout at the next Android start"; return 0 ;; esac
    _ci=/proc/$(cat $W/pid 2>/dev/null)/root/dev/input
    adb_sh "umount -l /dev/input/event2 2>/dev/null || umount /dev/input/event2 2>/dev/null" >/dev/null 2>&1
    if { [ -d "$_ci" ] && rm -f "$_ci/event2" 2>/dev/null && mknod -m 666 "$_ci/event2" c ${_pkd%%:*} ${_pkd#*:} 2>/dev/null; } \
        || adb_sh "rm -f /dev/input/event2 && mknod -m 666 /dev/input/event2 c ${_pkd%%:*} ${_pkd#*:}" >/dev/null 2>&1; then
        t "keys: $PAGE_KEYS reopened in Android ($PAGE_KEYS_MAP)"
    else
        t "keys: reopen failed, new layout at the next Android start"
    fi
    return 0
}
# 关灯：powerd 写 0 之后，在 0 档还亮的机型上把 sysfs 的亮度也写 0（下一次 powerd 设亮度时会自己写回去）
fl_off_sysfs() {
    [ "${FL_LIPC0_DIM:-0}" = 1 ] && [ -n "$FL_COLD" ] || return 0
    case "$FL_COLD" in *[!A-Za-z0-9_.-]*) return 0 ;; esac
    [ -w /sys/class/backlight/$FL_COLD/brightness ] && echo 0 > /sys/class/backlight/$FL_COLD/brightness 2>/dev/null
    return 0
}
# 开机后：后台进程上限（after_boot 调；不持久，每次开机都要设）
proc_limit_apply() {
    case "$PROC_LIMIT" in ''|*[!0-9]*) return 0 ;; esac
    # IActivityManager.SET_PROCESS_LIMIT_TRANSACTION = FIRST_CALL_TRANSACTION + 50（7.1.1 源码），即开发者选项里的“后台进程限制”
    r=$(adb_sh "service call activity 51 i32 $PROC_LIMIT" 2>/dev/null | tr -d '\r\n')
    t "am: background process limit $PROC_LIMIT (${r:-no reply})"
}

# 回环设备直读写（LOOP_DIO，默认 1）：内核支持 LOOP_SET_DIRECT_IO（>=4.4）时立即生效，3.0.35 / 4.1.15 不支持时优雅降级由 dedup_start 兜底。
loopdio_set() { # loopN 0|1
    f=/sys/block/$1/loop/dio
    [ -r "$f" ] || return 1
    [ "$(cat "$f")" = "$2" ] && return 0
    "$VD/bin/vdloopdio" "$(loop_dev $1)" $2 2>>$LOG
}
loopdio_on() {
    [ "${LOOP_DIO:-1}" = 1 ] && [ -x "$VD/bin/vdloopdio" ] || return 0
    d=$(awk '$2 == "/mnt/base-us" {print $1}' /proc/mounts | tail -1)
    n=$(echo "${d##*/}" | sed 's/^loop//')
    case "$d" in /dev/loop*)
        if [ -n "$n" ] && [ "$(cat /sys/block/loop$n/loop/dio 2>/dev/null)" = 0 ] && loopdio_set loop$n 1; then
            echo loop$n > $W/loopdio.base; t "loop dio: /mnt/base-us (loop$n) direct"
        fi ;;
    esac
    # loopdN 是 vdloop（common.sh vdloop_mount）：本来就不经过镜像的页缓存，没有 LOOP_SET_DIRECT_IO，不用设
    for l in $(img_loops); do case $l in loopd*) continue ;; esac; loopdio_set $l 1 && t "loop dio: system image ($l) direct"; done
    return 0
}
loopdio_restore() {
    [ -f $W/loopdio.base ] || return 0
    l=$(cat $W/loopdio.base); rm -f $W/loopdio.base
    [ -x "$VD/bin/vdloopdio" ] && loopdio_set $l 0 && t "loop dio: /mnt/base-us ($l) back to buffered"
    return 0
}

# 页缓存去重（CACHE_DEDUP，默认 1；docs/legacy-perf.md）。系统盘是 vfat 上的 ext4 镜像（loop1），vfat 本身又挂在 eMMC 分区上的 loop0：
# 缓冲方式的 loop 让 Android 读过的每一页在页缓存里存三份（ext4 文件、vfat 上的镜像文件、loop0 下的块设备）。4.9 以后的机型用
# loop 直读写（loopdio_on）；4.1 / 3.0 内核没有这个功能，只能定期把后两份丢掉：bin/vdloopdio --drop 对镜像文件和 loop0 的
# 后端做 posix_fadvise(DONTNEED)，只丢干净、没映射的页，脏页照常写回。PW4 5.18.1 模拟器，微信读书从桌面冷启动（150 秒窗口）：
# 显示出来 44.5 s -> 13.6 s，读盘 0.80 GB -> 0.13 GB，workingset_refault 20 万 -> 1 万页，整机 CPU（不含微信读书）23.7 % -> 6.9 %。
# Android 冻着（返回 Kindle / 屏保）时不丢，30 秒才看一次。
dedup_start() {
    [ "${CACHE_DEDUP:-1}" = 1 ] && [ -x "$VD/bin/vdloopdio" ] && [ -f "$SYSTEM_IMG" ] || return 0
    # 若内核支持并已对系统盘开启 LOOP_SET_DIRECT_IO，无需轮询 --drop
    _dd_dio=1; _dd_any=0
    for _dd_l in $(img_loops); do
        _dd_any=1
        [ "$(cat /sys/block/$_dd_l/loop/dio 2>/dev/null)" = 1 ] || { _dd_dio=0; break; }
    done
    [ "$_dd_any" = 1 ] && [ "$_dd_dio" = 1 ] && return 0
    d=$(awk '$2 == "/mnt/base-us" {print $1}' /proc/mounts | tail -1)
    n=$(echo "${d##*/}" | sed 's/^loop//'); bk=
    case "$d" in /dev/loop*) bk=$(cat /sys/block/loop$n/loop/backing_file 2>/dev/null) ;; esac
    case "$bk" in /dev/*) [ -b "$bk" ] || bk= ;; *) bk= ;; esac
    alive $W/dedup.pid && return 0
    _dd_sig=
    (
        while [ -f $W/pid ]; do
            if [ -f $W/frozen ] || [ -f $W/saver_frozen ]; then sleep 60; continue; fi
            # 这一轮全机没有读盘也没有写盘（/proc/vmstat 的 pgpgin、pgpgout 减掉换页以后都没变）：没有新的重复页，这一次什么都不做
            # （走查 12-25：静读时这个循环每 3 秒照样起进程、对整个镜像文件做一遍 fadvise；用这个判断后静置 180 秒从约 60 次降到 23 次，
            # 冷启动微信读书没有变慢）。前两版判断都被走查拦下：回环设备的计数老内核不记；实体存储的计数被我们自己开机时关掉的 iostats
            # 冻住。pgpgin / pgpgout 不受 iostats 影响，走查在 3.0.35、3.10.53、4.1.15 上都确认在走。
            # 没有阈值：两个数只要有一个变了就照旧丢；读不到、不是数字也照旧丢。pgpg* 的单位是 KB，pswp* 是页（4 KB），所以乘 4；
            # 换页进出 zram 不算系统盘的读写。别的盘的读写也会让它多丢一次，只会多丢、不会漏丢。
            _dd_now=; _dd_in=; _dd_out=; _dd_si=0; _dd_so=0
            if [ -r "${DEDUP_VMSTAT:-/proc/vmstat}" ]; then
                while read -r _dd_a _dd_b; do
                    case "$_dd_a" in pgpgin) _dd_in=$_dd_b ;; pgpgout) _dd_out=$_dd_b ;; pswpin) _dd_si=$_dd_b ;; pswpout) _dd_so=$_dd_b ;; esac
                done < "${DEDUP_VMSTAT:-/proc/vmstat}"
            fi
            case "$_dd_si" in ''|*[!0-9]*) _dd_si=0 ;; esac
            case "$_dd_so" in ''|*[!0-9]*) _dd_so=0 ;; esac
            case "$_dd_in$_dd_out" in ''|*[!0-9]*) ;; *)
                [ -n "$_dd_in" ] && [ -n "$_dd_out" ] && _dd_now="$((_dd_in - 4 * _dd_si)) $((_dd_out - 4 * _dd_so))" ;;
            esac
            if [ -n "$_dd_now" ] && [ "$_dd_now" = "$_dd_sig" ]; then sleep ${CACHE_DEDUP_S:-3}; continue; fi
            # CACHE_DEDUP_MIN_AVAIL_KB：可用内存低于它才丢（0 = 每次都丢）。0.4.1 起是“低于 80 MB 才丢、30 秒一次”，
            # 但多数机器可用内存在 100 MB 以上，于是几乎从不去重，页缓存一直存三份、ext4 那一份被挤出去反复读盘。
            # “这一轮看过了”的记号（_dd_sig）只在真的丢了以后才记：设了这个门槛、内存还够时这一轮没丢，记号不能动，
            # 否则之后内存降到门槛下、又没有新读写，就再也不丢了（走查 261bfeb）。门槛是 0（默认）时不用起 awk 查可用内存。
            _dd_min=${CACHE_DEDUP_MIN_AVAIL_KB:-0}; _dd_av=0
            [ "${_dd_min:-0}" = 0 ] || _dd_av=$(awk '/^MemAvailable:/{a=$2} /^MemFree:/{f=$2} /^Buffers:/{b=$2} /^Cached:/{c=$2} END{print (a>0 ? a : f+b+c)+0}' ${DEDUP_MEMINFO:-/proc/meminfo} 2>/dev/null)
            if [ "${_dd_min:-0}" = 0 ] || { [ "${_dd_av:-0}" -gt 0 ] && [ "$_dd_av" -lt "$_dd_min" ] 2>/dev/null; }; then
                "$VD/bin/vdloopdio" --drop "$SYSTEM_IMG" $bk 2>/dev/null
                _dd_sig=$_dd_now
            fi
            sleep ${CACHE_DEDUP_S:-3}
        done
    ) </dev/null >/dev/null 2>&1 &
    echo $! > $W/dedup.pid
    t "cache dedup: dropping duplicate pages of $SYSTEM_IMG${bk:+ and $bk} every ${CACHE_DEDUP_S:-3}s (min avail ${CACHE_DEDUP_MIN_AVAIL_KB:-0} KB, 0 = always)"
}
dedup_stop() {
    p=$(cat $W/dedup.pid 2>/dev/null); rm -f $W/dedup.pid
    [ -n "$p" ] && kill "$p" 2>/dev/null
    return 0
}
