# SPDX-License-Identifier: GPL-3.0-or-later
# One-click diagnostic log collector & uploader for VeraDroid Mini.
# Triggered via `diag` command from MiniPanelActivity (cmd.sh).
# Writes result to $X/ctl/diag.res as:
#   OK:<uploaded-id>
#   ERR:<short-reason>

MINI_DIAG_URL="https://veradroid.wenjin.jp/api/diag/upload"

# 诊断上传只发匿名 ID：保留前 6 位（机型代码，用来认机型），其余换成加盐哈希。以前直接发完整序列号（2026-12-07 审计）
vd_diag_anon_id() {
    _va_r=$1
    case "$_va_r" in ''|unknown|mini-unknown) printf '%s\n' "$_va_r"; return 0 ;; esac
    [ "${#_va_r}" -le 8 ] && { printf '%s\n' "$_va_r"; return 0; }
    _va_h=$(printf 'veradroid-diag:%s' "$_va_r" | sha256sum 2>/dev/null | cut -c1-10)
    [ -n "$_va_h" ] || _va_h=$(printf 'veradroid-diag:%s' "$_va_r" | md5sum 2>/dev/null | cut -c1-10)
    [ -n "$_va_h" ] || _va_h=x
    printf '%s%s\n' "$(printf '%s' "$_va_r" | cut -c1-6)" "$_va_h"
}
mini_diag_write_res() {
    [ -n "${X:-}" ] && [ -d "$X/ctl" ] || return 0
    _md_tmp="$X/ctl/diag.res.tmp.$$"
    printf '%s\n' "$1" > "$_md_tmp" 2>/dev/null \
        && chmod 644 "$_md_tmp" 2>/dev/null \
        && mv -f "$_md_tmp" "$X/ctl/diag.res" 2>/dev/null \
        || rm -f "$_md_tmp" 2>/dev/null
}

mini_diag_upload() {
    _md_stage=$(mktemp -d /tmp/mini-diag.XXXXXX 2>/dev/null) || {
        mini_diag_write_res "ERR:mktemp failed"
        return 1
    }
    _md_tgz="/tmp/mini-diag-$$.tgz"
    rm -f "$_md_tgz" 2>/dev/null || true

    # 0. 显示桥的刷新计数（STATS：发了几次、闪了几次、哪些帧被压着没画等）先写进 epd.log，下面再拷。
    # #422 / #423（KPW4 微信读书看完“想法”返回后页面不刷新）：诊断里只有画出去的那些区域，看不出显示桥是没收到帧、
    # 还是收到了但没画；有了计数和下面 hwcomposer 的帧数就能分开
    if type epd_send >/dev/null 2>&1 && epd_send STATS 2>/dev/null; then sleep 1; fi

    # 1. Host logs
    for _md_lf in "$SYS/veradroid.log" "$VD/logs/veradroid.log"; do
        if [ -r "$_md_lf" ]; then
            tail -c 524288 "$_md_lf" > "$_md_stage/veradroid.log" 2>/dev/null || true
            break
        fi
    done
    for _md_ll in "$SYS/veradroid-last.log" "$VD/logs/veradroid-last.log" "$TDIR/veradroid-last.log"; do
        if [ -n "$_md_ll" ] && [ -r "$_md_ll" ]; then
            tail -c 307200 "$_md_ll" > "$_md_stage/veradroid-last.log" 2>/dev/null || true
            break
        fi
    done
    [ -r "$VD/logs/start.log" ] && tail -c 131072 "$VD/logs/start.log" > "$_md_stage/start.log" 2>/dev/null || true
    [ -r "$W/input.log" ] && tail -c 131072 "$W/input.log" > "$_md_stage/input.log" 2>/dev/null || true
    [ -r "$W/input-taps.txt" ] && cp "$W/input-taps.txt" "$_md_stage/input-taps.txt" 2>/dev/null || true   # 最近 64 次点按的轨迹和判定（S19 #440）
    [ -r "$W/uistall.txt" ] && cp "$W/uistall.txt" "$_md_stage/ui-stall.txt" 2>/dev/null || true   # 画面整体停住时的现场（memkeep.sh ui_stall_watch）
    [ -r "$W/compile-restart.txt" ] && cp "$W/compile-restart.txt" "$_md_stage/compile-restart.txt" 2>/dev/null || true   # 锁屏编译时应用又起来的来由（compile.sh compile_restart_why）
    [ -r "$W/input.err" ] && tail -c 65536 "$W/input.err" > "$_md_stage/input.err" 2>/dev/null || true
    [ -r "$W/epd.log" ] && tail -c 262144 "$W/epd.log" > "$_md_stage/epd.log" 2>/dev/null || true
    # 翻页延迟统计（watchdog.sh turnlat_tick）：这次启动以来各档的次数和最近的慢操作
    type turnlat_report >/dev/null 2>&1 && turnlat_report > "$_md_stage/turn-latency.txt" 2>/dev/null; [ -s "$_md_stage/turn-latency.txt" ] || rm -f "$_md_stage/turn-latency.txt"
    # 关键耗时（S9）：logd 停着，logcat 里量不到打开 / 切换应用、回 Kindle、再进入、唤醒要多久；宿主自己记的（common.sh tm_*）
    type tm_save >/dev/null 2>&1 && tm_save
    [ -r "$W/timing.log" ] && tail -c 32768 "$W/timing.log" > "$_md_stage/timing.log" 2>/dev/null || true
    [ -r "$VD/logs/timing.log" ] && tail -c 32768 "$VD/logs/timing.log" > "$_md_stage/timing-saved.log" 2>/dev/null || true
    [ -r "$VD/logs/timing.prev.log" ] && tail -c 32768 "$VD/logs/timing.prev.log" > "$_md_stage/timing-prev-boot.log" 2>/dev/null || true   # 上一次开机（闪退 / 重启前）存下的
    [ -r "$VD/state/boot-fail.log" ] && tail -c 65536 "$VD/state/boot-fail.log" > "$_md_stage/boot-fail.log" 2>/dev/null || true
    for _md_bs in $(ls -t "$VD/state"/boot-stall-*.txt 2>/dev/null | head -n 3); do
        [ -r "$_md_bs" ] && tail -c 131072 "$_md_bs" > "$_md_stage/$(basename "$_md_bs")" 2>/dev/null || true
    done
    for _md_ls in "$VD/last-stop.log" "$VD/logs/last-stop.log" /tmp/veradroid-mini-stop.log; do
        if [ -r "$_md_ls" ]; then
            tail -c 65536 "$_md_ls" > "$_md_stage/last-stop.log" 2>/dev/null || true
            break
        fi
    done
    # 回到 Kindle 的过程：stop.sh 自己的日志（/tmp，重启就没了）和冷启动那几步（USB 存储里，长按重启后还在；#116）
    if [ -r /tmp/veradroid-mini-stop.log ]; then tail -c 131072 /tmp/veradroid-mini-stop.log > "$_md_stage/stop-run.log" 2>/dev/null || true
    elif [ -r "$VD/logs/stop-run.log" ]; then cp "$VD/logs/stop-run.log" "$_md_stage/stop-run.log" 2>/dev/null || true; fi   # 重启过：stop.sh 存下的那份（S22）
    [ -r "$VD/logs/kindle-return.log" ] && tail -c 32768 "$VD/logs/kindle-return.log" > "$_md_stage/kindle-return.log" 2>/dev/null || true
    # 进出屏保的详细记录（锁屏后解不开时看它：powerd 每次轮询到的状态、核对补做；#192）
    for _sl in sleep.log.1 sleep.log; do [ -r "$VD/logs/$_sl" ] && tail -c 32768 "$VD/logs/$_sl" > "$_md_stage/$_sl" 2>/dev/null || true; done
    [ -r /proc/last_kmsg ] && tail -c 262144 /proc/last_kmsg > "$_md_stage/last_kmsg.txt" 2>/dev/null || true
    # 重启前的系统日志：/var/log/messages 在内存盘里，重启就没了；Kindle 自己轮转存进 /var/local/log 的几份还在。
    # 只取最近八份里和崩溃有关的行，不带整份日志（#654 / #659：KPW3 更新后宿主命令成片段错误、微信读书连死三次、机器重启，
    # 重启后提交的诊断里看不到当时内核说了什么）。目录或文件不在就什么都不做。
    # 开头带一段目录列表：以后的诊断里能看到这台机器上轮转日志叫什么名字。MD_KLOG 只给测试用。
    _md_kl=${MD_KLOG:-/var/local/log}
    if [ -d "$_md_kl" ]; then
        {
            echo "=== ls $_md_kl"
            ls -la "$_md_kl" 2>/dev/null | tail -n 15
            # 只取带编号的轮转日志（messages_00000017_20261225171504.gz）：messages_oldest / messages_youngest 是 8 字节的编号文件，
            # 以前也占名额。每份只有 9–27 分钟，取最近 8 份（走查：3 份里只剩 2 份真日志，重启后过半小时再传就看不到重启前了）
            # 12-26（#683 / #676 / #687：老机型“死机”“自己重启”，重启后才提交的诊断）：
            # 1. 这几份按时间从旧到新连着读，内核时间回到 0 的地方就是重启过：把重启前最后 20 条内核日志原样带上
            #    （只带内核行，和诊断里本来就有的 dmesg 是同一类内容；别的行可能有书名之类，不带）。以前只留匹配关键字的行，
            #    机器死机重启那一刻前后内核说了什么正好看不到。
            # 2. Kindle 自己的 Java 进程成片的 segfault（同一个线程池、同一个地址，是它正常的空指针检查）以前能占满名额：
            #    同名（不看数字）同地址的只留前 2 条，其余只报个数。
            # 每份仍然最多 150 行匹配的。
            # 最后接上还没轮转的那一份（/var/log/messages）：刚重启完马上提交时，内核时间回到 0 的那一下还只在这一份里（走查 12-27）。MD_KCUR 只给测试用。
            for _md_pm in $(ls -tr "$_md_kl"/messages_[0-9]* 2>/dev/null | tail -n 8) "${MD_KCUR:-/var/log/messages}"; do
                [ -f "$_md_pm" ] || continue
                echo "=== $_md_pm"
                case "$_md_pm" in *.gz) zcat "$_md_pm" 2>/dev/null || gunzip -c "$_md_pm" 2>/dev/null ;; *) cat "$_md_pm" 2>/dev/null ;; esac
            done | awk '
                /^=== / { if (dup > 0) { print "（上面这一份里另有 " dup " 行重复的 segfault 没有列出）"; dup = 0 } print; nf = 0; next }
                {
                    isk = ($0 ~ /^[0-9]+:[0-9]+ \[ *[0-9]+\.[0-9]+\] /)
                    if (isk) {
                        t = $0; sub(/^[^[]*\[ */, "", t); sub(/\].*$/, "", t); t += 0
                        if (t < 1 && lastk > 30) {
                            print "--- 这里重启过：重启前最后的内核日志 ---"
                            for (i = (kn > 20 ? kn - 20 : 0); i < kn; i++) if (!ks[i % 20]) print kb[i % 20]
                            print "--- 重启后 ---"
                            kn = 0
                        }
                        lastk = t
                    }
                    out = 0
                    if (nf < 150 && tolower($0) ~ /segfault|out of memory|oom[-_ ]|killed process|panic|oops|bug:|i\/o error|ext[34]-fs|fat-fs|vdloop|lowmem|restarts=|rebooting|shutdown:|restarting system|watchdog/) {
                        keep = 1
                        if ($0 ~ /segfault/) {
                            k = $0; sub(/^[0-9]+:[0-9]+ \[[^]]*\] */, "", k); sub(/ addr:.*$/, "", k)
                            pc = k; sub(/^.* pc: */, "", pc); nm = k; sub(/ \(.*$/, "", nm); gsub(/[0-9]+/, "", nm)
                            if (++seg[nm "@" pc] > 2) { dup++; keep = 0 }
                        }
                        if (keep) { print; nf++; out = 1 }
                    }
                    if (isk) { kb[kn % 20] = $0; ks[kn % 20] = out; kn++ }
                }
                END { if (dup > 0) print "（上面这一份里另有 " dup " 行重复的 segfault 没有列出）" }' 2>/dev/null |
                { if type bt_redact >/dev/null 2>&1; then bt_redact; else cat; fi; }
        } > "$_md_stage/kindle-prev-messages.txt" 2>/dev/null || true
        [ -s "$_md_stage/kindle-prev-messages.txt" ] || rm -f "$_md_stage/kindle-prev-messages.txt"
    fi
    if [ -d /sys/fs/pstore ]; then
        for _md_ps in /sys/fs/pstore/*; do
            [ -f "$_md_ps" ] && [ -r "$_md_ps" ] && [ -s "$_md_ps" ] || continue
            mkdir -p "$_md_stage/pstore" 2>/dev/null || true
            tail -c 131072 "$_md_ps" > "$_md_stage/pstore/$(basename "$_md_ps")" 2>/dev/null || true
        done
    fi

    # 2. Kernel & host system snapshot
    dmesg 2>&1 | tail -n 500 > "$_md_stage/dmesg.txt" 2>/dev/null || true
    {
        echo "=== free -m ==="
        free -m 2>&1 || true
        echo ""
        echo "=== /proc/swaps ==="
        cat /proc/swaps 2>&1 || true
        echo ""
        echo "=== /proc/meminfo ==="
        cat /proc/meminfo 2>&1 || true
    } > "$_md_stage/meminfo.txt" 2>/dev/null || true
    # 性能数据（12-22：Mini 的诊断包里没有耗电和换页的数据，256 MB 档完全没法分析）：换页 / 回收计数、压缩内存的用量、电量记录。
    # 都是小文本，只读 /proc 和 /sys，不进容器。
    {
        echo "=== /proc/vmstat (swap / reclaim) ==="
        grep -E '^(pswpin|pswpout|pgfault|pgmajfault|pgscan|pgsteal|allocstall|kswapd|oom_kill|compact_stall)' /proc/vmstat 2>/dev/null || true
        echo ""
        echo "=== zram ==="
        for _md_z in /sys/block/zram*; do
            [ -d "$_md_z" ] || continue
            echo "$_md_z: disksize=$(cat $_md_z/disksize 2>/dev/null) algo=$(cat $_md_z/comp_algorithm 2>/dev/null)"
            if [ -r "$_md_z/mm_stat" ]; then echo "  mm_stat: $(cat $_md_z/mm_stat 2>/dev/null)"
            else echo "  orig=$(cat $_md_z/orig_data_size 2>/dev/null) compr=$(cat $_md_z/compr_data_size 2>/dev/null) mem_used=$(cat $_md_z/mem_used_total 2>/dev/null)"; fi
        done
        echo ""
        echo "=== /proc/loadavg ==="
        cat /proc/loadavg 2>/dev/null || true
    } > "$_md_stage/vmstat.txt" 2>/dev/null || true
    [ -s "$SYS/battery.log" ] && tail -c 32768 "$SYS/battery.log" > "$_md_stage/battery.log" 2>/dev/null || true
    # Kindle 自己的索引 / 书库扫描状态（#543：回 Kindle 后一直在重建索引、耗电）：系统日志里索引和扫描服务的最近 300 行，
    # 书的路径、书名抹掉；外加文档数、索引目录大小。只读，不碰 Kindle 的任何状态
    {
        echo "== documents: $(ls /mnt/us/documents 2>/dev/null | wc -l) entries; search index: $(du -sk '/mnt/us/system/Search Indexes' 2>/dev/null | awk '{print $1}') KB"
        echo "== framework mode now: $(cat "$W/fw/mode" 2>/dev/null)  KINDLE_UI=${KINDLE_UI:-auto}"
        if [ -r /var/log/messages ]; then
            grep -i -E 'index|scanner\[|udx|cc\.db' /var/log/messages 2>/dev/null | tail -n 300 |
                sed -e 's#/mnt/us/documents/.*#/mnt/us/documents/...#' -e 's#[Tt]itle=.*#title=...#'
        fi
    } > "$_md_stage/kindle-index.txt" 2>/dev/null || true
    # 回 Kindle 之后那段后台任务的日志（重扫了几个文件、书库检查做了什么）和每次回 Kindle 记的索引状态：以前不进诊断，
    # “我们到底发没发过重扫”核实不了（调研第 53 轮）。两份都只有数字和状态，没有书名。
    [ -r "$W/fw-after.log" ] && tail -c 65536 "$W/fw-after.log" > "$_md_stage/fw-after.log" 2>/dev/null || true
    [ -r "$VD/logs/index-history.log" ] && tail -n 120 "$VD/logs/index-history.log" > "$_md_stage/index-history.log" 2>/dev/null || true
    [ -r "$SYS/kui-fast.bad" ] && cp "$SYS/kui-fast.bad" "$_md_stage/kui-fast.bad.txt" 2>/dev/null || true
    (ps -w 2>/dev/null || ps 2>/dev/null) > "$_md_stage/ps.txt" 2>/dev/null || true
    {
        echo "=== uname -a ==="
        uname -a 2>&1 || true
        echo "=== prettyversion ==="
        cat /etc/prettyversion.txt 2>&1 || true
        echo "=== model / submodel / version ==="
        printf 'model=%s submodel=%s version=%s\n' \
            "$(cat "$SYS/model" 2>/dev/null || echo unknown)" \
            "$(type model_sub >/dev/null 2>&1 && model_sub 2>/dev/null || echo unknown)" \
            "$(cat "$VD/build" 2>/dev/null || cat "$SYS/version" 2>/dev/null || cat "$VD/version" 2>/dev/null || echo 0.1.0)"
        # 实际装的版本和启动包里的辅助程序（2026-12-10：KT5 诊断看不出 bin/vdminipanel 为什么不在、是哪个版本）
        echo "=== build / bin ==="
        echo "build=$(cat "$VD/build" 2>/dev/null) ministub=$(ls -la "$SYS/apks/MiniStub.apk" 2>/dev/null | awk '{print $5}')"
        ls -la "$VD/bin" 2>&1 || true
        echo "=== df -h ==="
        df -h /mnt/base-us "$SYS" 2>&1 || true
        # 系统盘被谁占了（反馈“每次升级后剩余空间变小”时要看）：顶层、data 下、应用和 dalvik-cache 各取最大的几项，单位 KB
        echo "=== du \$SYS (KB) ==="
        if [ -d "$SYS/data" ]; then
            { du -sk "$SYS"/* "$SYS"/.[!.]* 2>/dev/null | sort -rn | head -12
              echo "--- data"; du -sk "$SYS"/data/* "$SYS"/data/.[!.]* 2>/dev/null | sort -rn | head -12
              echo "--- data/app + dalvik-cache"; du -sk "$SYS"/data/app/* "$SYS"/data/dalvik-cache/* 2>/dev/null | sort -rn | head -10
              echo "--- data/data"; du -sk "$SYS"/data/data/* 2>/dev/null | sort -rn | head -8
              echo "--- data/media/0"; du -sk "$SYS"/data/media/0/* "$SYS"/data/media/0/.[!.]* 2>/dev/null | sort -rn | head -8
            } 2>&1 | head -60
        fi
        echo "=== settings ==="
        [ -r "$X/settings" ] && cat "$X/settings" 2>/dev/null || true
        # #408（看书时背景变黑）：反色是全局的（settings.conf）、这个应用自己的（settings.apps / 当前生效的 settings.app），
        # 还是都没开（那就是应用自己的夜间模式或 Kindle 的深色模式）。epd.log 里每条 "epd: set ... invert=" 是显示桥实际收到的
        echo "=== display overrides (#408) ==="
        echo "fg=$(cat "$W/appprof.pkg" 2>/dev/null)"
        echo "conf: $(grep -E '^KFB_(INVERT|SMOOTH|FLASH|CONTRAST)=' "$SYS/settings.conf" 2>/dev/null | tr '\n' ' ')"
        echo "--- settings.app"; cat "$SYS/settings.app" 2>/dev/null
        echo "--- settings.apps"; head -n 40 "$SYS/settings.apps" 2>/dev/null
        echo "--- invert log"; grep -E 'invert' "$LOG" 2>/dev/null | tail -n 20
        # #409（电量和 Kindle 不一致）：powerd 的、驱动原始的、安卓看到的（电量镜像）、状态文件里的
        echo "=== battery (#409) ==="
        echo "powerd battLevel=$(vd_timeout 5 lipc-get-prop com.lab126.powerd battLevel 2>/dev/null) isCharging=$(vd_timeout 5 lipc-get-prop com.lab126.powerd isCharging 2>/dev/null)"
        for _md_b in /sys/class/power_supply/*; do
            echo "${_md_b##*/}: type=$(cat "$_md_b/type" 2>/dev/null) capacity=$(cat "$_md_b/capacity" 2>/dev/null) status=$(cat "$_md_b/status" 2>/dev/null) online=$(cat "$_md_b/online" 2>/dev/null)"
        done
        echo "--- mirror"; cat "$W/psy/list" 2>/dev/null; for _md_b in "$W"/psy/*/*; do [ -f "$_md_b" ] && echo "$_md_b=$(cat "$_md_b" 2>/dev/null)"; done
        echo "--- status: $(grep -E '^(battery|charging)=' "$X/ctl/status" 2>/dev/null | tr '\n' ' ')"
    } > "$_md_stage/sysinfo.txt" 2>/dev/null || true

    # 2b. 崩溃 / 无响应记录：Mini 开机后为了省电把 logd 停了（afterboot.sh [energy]），诊断里的 logcat 一直是 "logcat read failure"，
    # 用户报“微信读书闪退 / 进不去”时什么证据都没有（2026-12-10 KPW3 / KPW4 / K7 多人）。system_server 把每次应用崩溃 / ANR 写进
    # /data/system/dropbox，原生崩溃写 tombstone，都不靠 logd：宿主直接从系统盘上拷最近的几份（Android 冻着也能拷）
    if [ -d "$SYS/data/system/dropbox" ]; then
        mkdir -p "$_md_stage/dropbox" 2>/dev/null
        for _md_f in $(ls -t "$SYS/data/system/dropbox" 2>/dev/null | grep -E '^((data_app|system_app)_(crash|anr|native_crash)|system_server_(crash|anr|watchdog|wtf)|SYSTEM_TOMBSTONE)@' | head -n 12); do
            cp "$SYS/data/system/dropbox/$_md_f" "$_md_stage/dropbox/" 2>/dev/null || true
        done
        ls -lt "$SYS/data/system/dropbox" 2>/dev/null | head -n 40 > "$_md_stage/dropbox/index.txt"
    fi
    [ -f "$SYS/data/anr/traces.txt" ] && tail -n 600 "$SYS/data/anr/traces.txt" > "$_md_stage/anr-traces.txt" 2>/dev/null
    if [ -d "$SYS/data/tombstones" ]; then
        mkdir -p "$_md_stage/tombstones" 2>/dev/null
        for _md_f in $(ls -t "$SYS/data/tombstones" 2>/dev/null | head -n 3); do
            head -c 65536 "$SYS/data/tombstones/$_md_f" > "$_md_stage/tombstones/$_md_f" 2>/dev/null || true
        done
    fi

    # 3. Android container snapshot (best-effort, bounded timeout)
    _md_pid=$(cat "$W/pid" 2>/dev/null || true)
    if [ -n "$_md_pid" ] && kill -0 "$_md_pid" 2>/dev/null && [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ]; then
        P=$_md_pid
        if type vd_in >/dev/null 2>&1 && type vd_timeout >/dev/null 2>&1; then
            vd_timeout 15 $(vd_in) /system/bin/logcat -d -t 400 > "$_md_stage/logcat.txt" 2>&1 || true
            vd_timeout 15 $(vd_in) /system/bin/dumpsys meminfo > "$_md_stage/dumpsys-meminfo.txt" 2>&1 || true
            # 屏幕不刷新类反馈（#422 / #423）：logd 停着，logcat 是空的，只能看当时的窗口和图层。
            # SurfaceFlinger 的 dump 里有每个图层（哪个窗口、可见区、是不是走 GLES）和 hwcomposer.kindle 自己的计数
            # （写了几帧、没变几帧、GLES 几帧、Y8 几帧、fb.lock 等待 / 超时）；窗口列表看“想法”这类页面是独立窗口还是同一窗口
            vd_timeout 15 $(vd_in) /system/bin/dumpsys SurfaceFlinger 2>&1 | head -c 196608 > "$_md_stage/dumpsys-sf.txt" 2>/dev/null || true
            vd_timeout 15 $(vd_in) /system/bin/dumpsys window windows 2>&1 \
                | grep -E 'Window #|mCurrentFocus|mFocusedApp|mAttrs=|mHasSurface|isReadyForDisplay|mViewVisibility|Frames: |mShownPosition|mAnimating' \
                | head -n 400 > "$_md_stage/dumpsys-window.txt" 2>/dev/null || true
            # 安卓收到了哪些输入设备、焦点窗口、最近的触摸（“整次启动点不动”要看这个）；加上节点权限和谁开着
            { vd_timeout 10 $(vd_in) /system/bin/dumpsys input 2>&1 | head -c 49152; echo "== nodes"; ls -l /dev/input "/proc/$_md_pid/root/dev/input"; _md_ss=$(pidof system_server); ls -l "/proc/${_md_ss%% *}/fd" | grep /dev/input; } > "$_md_stage/dumpsys-input.txt" 2>/dev/null || true
            # Android 进程列表（调度组 fg / bg、优先级）：7.1 的 toolbox ps 只认这种写法，不认 -A / -o
            vd_timeout 10 $(vd_in) /system/bin/ps -P -p > "$_md_stage/android-ps.txt" 2>&1 || true
        fi
    fi

    # 4. Pack tarball
    if ! tar -czf "$_md_tgz" -C "$_md_stage" . 2>/dev/null || [ ! -s "$_md_tgz" ]; then
        rm -rf "$_md_stage" "$_md_tgz" 2>/dev/null || true
        mini_diag_write_res "ERR:pack failed"
        type t >/dev/null 2>&1 && t "mini-diag: tar pack failed"
        return 1
    fi
    rm -rf "$_md_stage" 2>/dev/null || true

    # 5. Metadata (strictly matches /api/diag/upload validation)
    _md_subm=""
    type model_sub >/dev/null 2>&1 && _md_subm=$(model_sub 2>/dev/null || true)
    [ -n "$_md_subm" ] || _md_subm=$(cat "$SYS/model" 2>/dev/null || cat "$VD/state/model" 2>/dev/null || echo unknown)
    _md_model=$(printf 'mini-%s' "$_md_subm" | tr -cd 'A-Za-z0-9_.-' | cut -c1-32)
    [ -n "$_md_model" ] || _md_model="mini-unknown"

    _md_ver=$(cat "$VD/build" 2>/dev/null || cat "$SYS/version" 2>/dev/null || cat "$VD/version" 2>/dev/null || echo "0.1.0")   # build（0.4.x）优先
    _md_ver=$(printf '%s' "$_md_ver" | tr -cd 'A-Za-z0-9_.-' | cut -c1-32)
    [ -n "$_md_ver" ] || _md_ver="0.1.0"

    _md_did=""
    [ -r "$SYS/device-id" ] && _md_did=$(cat "$SYS/device-id" 2>/dev/null | tr -cd 'A-Za-z0-9._-' | cut -c1-40)
    if [ -z "$_md_did" ] && [ -r /proc/usid ]; then
        _md_did=$(cut -c1-16 /proc/usid 2>/dev/null | tr -cd 'A-Za-z0-9._-')
    fi
    [ -n "$_md_did" ] || _md_did="mini-unknown"
    _md_did=$(vd_diag_anon_id "$_md_did")

    # Optional network.conf overrides
    _md_co=""
    _md_nc="/mnt/base-us/veradroid-mini/network.conf"
    if [ -f "$_md_nc" ] && [ ! -L "$_md_nc" ]; then
        while IFS= read -r _md_l || [ -n "$_md_l" ]; do
            _md_l=$(printf '%s' "$_md_l" | tr -d '\r')
            case "$_md_l" in
                VD_PROXY=*) _md_v=$(printf '%s' "${_md_l#VD_PROXY=}" | sed 's/^[" ]*//; s/[" ]*$//'); case "$_md_v" in ''|*[!A-Za-z0-9._:/@-]*) ;; *) _md_co="$_md_co -x $_md_v" ;; esac ;;
                VD_IP=*)    _md_v=$(printf '%s' "${_md_l#VD_IP=}"    | sed 's/^[" ]*//; s/[" ]*$//'); case "$_md_v" in ''|*[!0-9.]*) ;; *) _md_co="$_md_co --resolve veradroid.wenjin.jp:443:$_md_v --resolve veradroid.wenjin.jp:80:$_md_v" ;; esac ;;
                VD_DNS=*)   _md_v=$(printf '%s' "${_md_l#VD_DNS=}"   | sed 's/^[" ]*//; s/[" ]*$//'); case "$_md_v" in ''|*[!0-9.,]*) ;; *) _md_co="$_md_co --dns-servers $_md_v" ;; esac ;;
            esac
        done < "$_md_nc"
    fi

    _md_sz=$(stat -c %s "$_md_tgz" 2>/dev/null || wc -c < "$_md_tgz" 2>/dev/null | tr -d ' ')
    _md_rc=0; _md_resp=""; _md_file=""; _md_try=0; _md_insec=""
    while [ $_md_try -lt 2 ]; do
        _md_try=$((_md_try + 1))
        _md_rc=0
        _md_resp=$(curl $_md_co $_md_insec -sS --connect-timeout 15 --max-time 60 -H "Expect:" \
            -w '\nhttp=%{http_code}' \
            -F "file=@$_md_tgz" \
            -F "model=$_md_model" \
            -F "version=$_md_ver" \
            -F "device_id=$_md_did" \
            "$MINI_DIAG_URL" 2>&1) || _md_rc=$?
        _md_file=$(printf '%s' "$_md_resp" | sed -n 's/.*"file" *: *"\([A-Za-z0-9._-]\{1,80\}\)".*/\1/p' | head -n 1)
        [ -n "$_md_file" ] && break
        if { [ "$_md_rc" = 60 ] || [ "$_md_rc" = 77 ]; } && [ -z "$_md_insec" ]; then
            _md_insec="-k"
            continue
        fi
        [ $_md_try -lt 2 ] && sleep 2
    done
    rm -f "$_md_tgz" 2>/dev/null || true

    if [ -n "$_md_file" ]; then
        mini_diag_write_res "OK:$_md_file"
        type t >/dev/null 2>&1 && t "mini-diag: uploaded $_md_file (${_md_sz:-0}B, model=$_md_model${_md_insec:+, tls-fallback})"
        return 0
    fi

    _md_err=$(printf '%s' "$_md_resp" | tr '\r\n' ' ' | tr -cd 'A-Za-z0-9 .:=,_/()-' | cut -c1-100)
    [ -n "$_md_err" ] || _md_err="curl rc=$_md_rc"
    mini_diag_write_res "ERR:$_md_err"
    type t >/dev/null 2>&1 && t "mini-diag: upload failed (rc=$_md_rc, ${_md_sz:-0}B): $_md_err"
    return 1
}
