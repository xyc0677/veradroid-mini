# SPDX-License-Identifier: GPL-3.0-or-later
# 休眠 / 屏保：电源键和闲置休眠仍归 Kindle 的 powerd（lab126_gui 没停）。powerd 进入 / 退出屏保时广播
# goingToScreenSaver / outOfScreenSaver：进入时让容器停止写屏（ctl/sleep），画屏保；退出时去掉标记并要求整屏重绘。
# 每次息屏实时从磁盘读取 KFB_SAVER_TRANS（sleep_watch 是开机时 fork 的独立子进程，绝不能依赖启动时的旧环境变量）
saver_trans_on() {
    _st=
    [ -r "$X/saver-trans" ] && read -r _st < "$X/saver-trans" 2>/dev/null
    [ -n "$_st" ] || { [ -r "$SYS/saver-trans" ] && read -r _st < "$SYS/saver-trans" 2>/dev/null; }
    [ -n "$_st" ] || { [ -r "$X/settings" ] && _st=$(sed -n 's/^KFB_SAVER_TRANS=\([01]\)$/\1/p' "$X/settings" 2>/dev/null | tail -1); }
    [ -n "$_st" ] || { [ -r "$SYS/settings.conf" ] && _st=$(sed -n 's/^KFB_SAVER_TRANS=\([01]\)$/\1/p' "$SYS/settings.conf" 2>/dev/null | tail -1); }
    [ "$_st" = 1 ]
}
# 透明息屏时把息屏前最后一帧 Android 画面重绘回 fb0，盖掉 Kindle 原生 powerd/blanket 画的不透明原生屏保
saver_restore_page() {
    [ -p "$X/epd.fifo" ] && alive "$W/epd.pid" || return 0
    rm -f "$X/ctl/sleep"
    epd_send REDRAW >/dev/null 2>&1
    usleep 250000 2>/dev/null || sleep 1
    touch "$X/ctl/sleep"
}
# 可选外部屏保渲染钩子（GitHub #54，默认关闭零开销）
saver_try_hook() {
    _sh_bin="${KFB_SAVER_HOOK:-}"
    [ -n "$_sh_bin" ] || { [ -x "$VD/screensaver/hook.sh" ] && _sh_bin="$VD/screensaver/hook.sh"; }
    [ -n "$_sh_bin" ] && [ -x "$_sh_bin" ] || return 1
    _sh_out="$W/saver-hook.png"
    rm -f "$_sh_out"
    if command -v vd_timeout >/dev/null 2>&1; then
        vd_timeout 5 "$_sh_bin" "$_sh_out" "${1:-0}" >/dev/null 2>&1 || { rm -f "$_sh_out"; return 1; }
    else
        "$_sh_bin" "$_sh_out" "${1:-0}" >/dev/null 2>&1 || { rm -f "$_sh_out"; return 1; }
    fi
    [ -s "$_sh_out" ] || return 1
    _sh_sig=$(dd if="$_sh_out" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')
    [ "$_sh_sig" = "89504e47" ] || { rm -f "$_sh_out"; return 1; }
    saver_draw "$_sh_out" "$_sh_bin" "${1:-0}" && return 0
    return 1
}
saver_weread_cover_on() {
    _wc_v=
    [ -r "$SYS/weread-cover" ] && read -r _wc_v < "$SYS/weread-cover" 2>/dev/null
    [ -n "$_wc_v" ] || { [ -r "$SYS/settings.conf" ] && _wc_v=$(sed -n 's/^KFB_SAVER_WEREAD_COVER=\([01]\)$/\1/p' "$SYS/settings.conf" 2>/dev/null | tail -1); }
    [ -n "$_wc_v" ] || _wc_v=${KFB_SAVER_WEREAD_COVER:-1}
    [ "$_wc_v" = 1 ]
}
saver_try_weread_cover() {
    saver_weread_cover_on || return 1
    if [ ! -x "$VD/bin/vdminipanel" ]; then
        t "screensaver: weread cover skipped (missing/non-exec $VD/bin/vdminipanel)"
        return 1
    fi
    _wc_root="$SYS"
    _wc_pid=
    [ -r "$W/pid" ] && read -r _wc_pid < "$W/pid" 2>/dev/null
    [ -n "$_wc_pid" ] && [ -d "/proc/$_wc_pid/root/data" ] && _wc_root="/proc/$_wc_pid/root"
    _wc_out=
    _wc_rc=0
    if command -v vd_timeout >/dev/null 2>&1; then
        _wc_out=$(vd_timeout 4 "$VD/bin/vdminipanel" cover --root "$_wc_root" --fallback-root "$SYS" --fb 2>&1) || _wc_rc=$?
    else
        _wc_out=$("$VD/bin/vdminipanel" cover --root "$_wc_root" --fallback-root "$SYS" --fb 2>&1) || _wc_rc=$?
    fi
    if [ "$_wc_rc" = 0 ]; then
        t "screensaver: drew WeRead book cover ($_wc_out)"
        return 0
    fi
    t "screensaver: weread cover skipped (rc=$_wc_rc ${_wc_out})"
    return 1
}
# 用户自己放的屏保图（和下面 screensaver_show 扫的目录一样）：有一张就算有
saver_has_user_img() {
    for _shu_d in "$VD/screensaver" /mnt/us/veradroid-mini/screensaver "$SYS/data/media/0/Screensaver"; do
        [ -d "$_shu_d" ] || continue
        for _shu_f in "$_shu_d"/*; do
            [ -f "$_shu_f" ] || continue
            case "$_shu_f" in */default.png|*/default.PNG) continue ;;
                *.[pP][nN][gG]|*.[jJ][pP][gG]|*.[jJ][pP][eE][gG]|*.[bB][mM][pP]) return 0 ;; esac
        done
    done
    return 1
}
screensaver_show() {
    if saver_trans_on; then _sh_tr=1; else _sh_tr=0; fi
    if saver_try_hook "$_sh_tr"; then return 0; fi
    # 微信读书封面屏保只在用户没有自己的选择时用：屏保页选了 kindle / one，或放了自己的图，就按用户的来
    # （以前封面排在最前，注释说的“用户自己放的图优先”从来不成立；2026-12-07 审计）
    smode=; sone=
    type saver_choice >/dev/null 2>&1 && saver_choice
    # 面板里明确打开了“微信读书封面”（weread-cover 文件是 1）：封面优先，即使屏保文件夹里有自己的图；关掉就回到自己的图。
    # 以前只要放了自己的图，打开封面开关也没用，两者只能靠删图来切换（KPW3 Mini 0.4.53 群反馈 / 诊断 G090G16 12-09）。
    _sh_wcx=; [ -r "$SYS/weread-cover" ] && read -r _sh_wcx < "$SYS/weread-cover" 2>/dev/null
    if [ "$_sh_tr" != 1 ] && [ "$smode" != kindle ] && [ "$smode" != one ] && { [ "$_sh_wcx" = 1 ] || ! saver_has_user_img; } && saver_try_weread_cover; then return 0; fi
    # 每次休眠轮换一张。用户自己放的图优先（有就只用它们）：
    #   Kindle 上的 veradroid/screensaver/（USB 可见），或 Android 里的 Screensaver 文件夹（传书网页可传）。
    # 没有用户图时用 Kindle 自带的屏保图；固件里找不到才用封面缓存 / 包里的 default.png。
    # 开启“透明息屏”（KFB_SAVER_TRANS=1）时：先重绘息屏前画面压掉原生屏保；无自定义图时直接保留当前页；有自定义透明 PNG 时不清屏直接叠加。
    list=$W/saver.list
    : > "$list"
    suser=0
    # 桌面“屏保”页的选择（saver.sh）：kindle = 跳过用户图；one = 只用那一张；rotate / 没选过 = 下面原来的做法
    smode=; sone=
    type saver_choice >/dev/null 2>&1 && saver_choice
    [ "$smode" = one ] && [ -n "$sone" ] && { echo "$sone" >> "$list"; suser=1; }
    # 用户图：veradroid-mini/screensaver/ 和 Android Screensaver/ 里的 png / jpg / jpeg / bmp ……
    if [ "$smode" != kindle ] && [ ! -s "$list" ]; then
        _ss_dirs="$VD/screensaver"
        if [ -d /mnt/us/veradroid-mini/screensaver ] && ! [ /mnt/us/veradroid-mini/screensaver -ef "$VD/screensaver" ] 2>/dev/null; then
            _ss_dirs="$_ss_dirs /mnt/us/veradroid-mini/screensaver"
        fi
        for _ssd in $_ss_dirs "$SYS/data/media/0/Screensaver"; do
            [ -d "$_ssd" ] || continue
            for f in "$_ssd"/*; do
                [ -f "$f" ] || continue
                case "$f" in */default.png|*/default.PNG) continue ;; esac
                if type saver_is_img >/dev/null 2>&1; then saver_is_img "$f" || continue
                else case "$f" in *.[pP][nN][gG]|*.[jJ][pP][gG]|*.[jJ][pP][eE][gG]|*.[bB][mM][pP]) ;; *) continue ;; esac; fi
                echo "$f" >> "$list"
                suser=1
            done
        done
    fi
    if saver_trans_on; then strans=1; else strans=0; fi
    if [ "$strans" = 1 ]; then
        saver_restore_page
        if [ "$suser" != 1 ]; then
            t "screensaver: transparent (keeping current page)"
            return 0
        fi
    fi
    if [ ! -s "$list" ]; then
        # 用户没放图：用 Kindle 自带的屏保图（和原系统休眠时看到的一样）
        # 只要 bg_ss*（成人版的那组）：同一目录里还有儿童模式的 bg_kids_ss* 和一张纯黑的 bg_kcblackbackground.png
        # （PW6 5.19.5 实测），全收进来会轮到儿童图和整屏黑。固件没有 bg_ss* 时才退到这个目录里别的图（仍跳过 kids / 黑底）。
        for f in /usr/share/blanket/screensaver/bg_ss*.png; do
            [ -f "$f" ] && echo "$f" >> "$list"
        done
        if [ ! -s "$list" ]; then
            for f in /usr/share/blanket/screensaver/*.png; do
                case "${f##*/}" in *kids*|*black*) continue ;; esac
                [ -f "$f" ] && echo "$f" >> "$list"
            done
        fi
    fi
    if [ ! -s "$list" ]; then
        # 这个固件上没找到自带屏保图：退回最近的书封面缓存，再不行用包里的 default.png
        for f in $(ls -t /mnt/us/system/thumbnails/thumbnail_* /mnt/base-us/system/thumbnails/thumbnail_* 2>/dev/null | head -10); do
            [ -f "$f" ] && echo "$f" >> "$list"
        done
        [ -f "$VD/screensaver/default.png" ] && echo "$VD/screensaver/default.png" >> "$list"
    fi
    n=$(wc -l < "$list" 2>/dev/null | tr -d ' ')
    [ "${n:-0}" -gt 0 ] || return 0
    i=$(cat "$W/saver.index" 2>/dev/null || echo 0)
    case "$i" in ''|*[!0-9]*) i=0 ;; esac
    if [ "$strans" = 1 ] && [ "$suser" = 1 ]; then sv_trans=1; else sv_trans=0; fi
    # 轮到的这张用不了（格式不认识、坏图、fbink 画不出来）就试下一张，最多试 8 张；都不行用 Kindle 自带的
    k=0
    while [ $k -lt "$n" ] && [ $k -lt 8 ]; do
        k=$((k + 1))
        i=$(( (i % n) + 1 ))
        img=$(sed -n "${i}p" "$list")
        [ -n "$img" ] || continue
        sdraw=$img
        type saver_resolve >/dev/null 2>&1 && saver_resolve "$img"
        [ -n "$sdraw" ] || continue
        saver_draw "$sdraw" "$img" "$sv_trans" && { echo "$i" > "$W/saver.index"; return 0; }
    done
    echo "$i" > "$W/saver.index"
    [ "$strans" = 1 ] && { t "screensaver: transparent (keeping current page after draw skip)"; return 0; }
    for f in /usr/share/blanket/screensaver/bg_ss*.png "$VD/screensaver/default.png"; do
        [ -f "$f" ] && [ "$f" != "$img" ] || continue
        saver_draw "$f" "$f" 0 && return 0
    done
    return 0
}
# 画一张屏保：$1 = 要画的文件（可能是桌面转好的灰度 PNG），$2 = 原图（写日志用），$3 = 是否允许透明叠加（1 = 开启透明息屏且为用户图）。画上了返回 0。
saver_draw() {
    sv_note=; [ "$1" != "$2" ] && sv_note=" (converted copy)"
    sv_trans=${3:-0}
    if [ -x "$FBINK" ]; then
        # PNG 文件头第 26 个字节是颜色类型：4 / 6 带透明通道；3（调色板）含 tRNS 块也带透明
        ct=$(dd if="$1" bs=1 skip=25 count=1 2>/dev/null | od -An -tu1 2>/dev/null | tr -d ' ')
        case "$(dd if="$1" bs=1 skip=1 count=3 2>/dev/null)" in PNG) ;; *) ct= ;; esac
        sv_alpha=0
        if [ "$ct" = 4 ] || [ "$ct" = 6 ]; then
            sv_alpha=1
        elif [ "$ct" = 3 ] && dd if="$1" bs=4096 count=1 2>/dev/null | grep -q tRNS; then
            sv_alpha=1
        fi
        if [ "$sv_trans" = 1 ] && [ "$sv_alpha" = 1 ]; then
            { "$FBINK" -q -g "file=$1,w=-1,h=-1,halign=center,valign=center" >/dev/null 2>&1 \
                || "$FBINK" -q -i "$1" -g w=-2,h=-2,halign=CENTER,valign=CENTER >/dev/null 2>&1; } \
                && { t "screensaver: $2$sv_note (transparent, over the page)"; return 0; }
        else
            { "$FBINK" -q -c -g "file=$1,w=-1,h=-1,halign=center,valign=center" >/dev/null 2>&1 \
                || "$FBINK" -q -c -f -i "$1" -g w=-2,h=-2,halign=CENTER,valign=CENTER >/dev/null 2>&1; } \
                && { t "screensaver: $2$sv_note"; return 0; }
        fi
        t "screensaver: fbink could not draw $2$sv_note"
    fi
    # 没有带图片支持的 fbink 时退回 Kindle 自带的 eips（PW6 上只认 PNG：看文件头，不看扩展名）
    case "$(dd if="$1" bs=1 skip=1 count=3 2>/dev/null)" in
    PNG) /usr/sbin/eips -g "$1" >/dev/null 2>&1 && { t "screensaver: $2$sv_note (eips)"; return 0; } ;;
    esac
    return 1
}
# 锁屏超过 N 小时后自动退出 Android（SAVER_EXIT_H，默认 0 = 不退出）。不为此定时唤醒：只在醒来的那一刻看冻了多久
# （进屏保时记下的墙上时间），够了就不解冻，直接停掉 Android、回到 Kindle 界面。正在装应用（没冻结）时不退。
saver_exit_check() {
    [ -f "$W/saver_frozen" ] || return 0
    h=
    [ -r "$X/settings" ] && h=$(sed -n 's/^SAVER_EXIT_H=\([0-9][0-9]*\)$/\1/p' "$X/settings" 2>/dev/null | tail -1)
    [ -n "$h" ] || { [ -r "$SYS/settings.conf" ] && h=$(sed -n 's/^SAVER_EXIT_H=\([0-9][0-9]*\)$/\1/p' "$SYS/settings.conf" 2>/dev/null | tail -1); }
    [ -n "$h" ] || h=${SAVER_EXIT_H:-0}
    case "$h" in ''|*[!0-9]*) return 0 ;; esac
    [ "$h" -gt 0 ] || return 0
    # “直接进入”模式（开机直接进 Android，Kindle 框架停着）：用户就是要一直留在 Android 里。以前照样按 SAVER_EXIT_H 退出，
    # 醒来时 Android 被停掉、Kindle 框架整个重新拉起，看上去像“待机久了杀安卓、重启进 Kindle”（2026-12-07 P0，feedback #74；
    # 诊断 0000604240E8：SAVER_EXIT_H=8 冻结 523 / 579 分钟后两次退出）。直接进入模式下不退出。
    if [ "${VD_DIRECT_BOOT:-0}" = 1 ] || [ -f "$W/direct-boot.active" ]; then
        type t >/dev/null 2>&1 && t "screensaver: SAVER_EXIT_H=$h ignored in direct-boot mode (thawing normally)"
        return 0
    fi
    s0=$(cat $W/saver.t0 2>/dev/null); now=$(date +%s 2>/dev/null)
    case "$s0" in ''|*[!0-9]*) return 0 ;; esac
    case "$now" in ''|*[!0-9]*) return 0 ;; esac
    [ "$s0" -ge 1700000000 ] && [ "$now" -gt "$s0" ] && [ $((now - s0)) -lt 2592000 ] && [ $((now - s0)) -ge $((h * 3600)) ] || return 0
    t "screensaver: android was frozen for $(((now - s0) / 60)) min (SAVER_EXIT_H=$h): exiting android instead of thawing"
    rm -f $W/saver.t0
    rmdir "$W/sleep.lock" 2>/dev/null
    type log_release >/dev/null 2>&1 && log_release
    VD_STOP_REASON=saver-exit sh $VD/boot/stop.sh >/dev/null 2>&1
    exit 0
}
# 只在模拟器上验证过的机型（老机型都是）每次进 / 出屏保要写一下测试状态、醒来时重写 TEST-RESULT.txt：tset 在用户分区（vfat）上
# 加锁改写文件，test_report 要逐个检查安装前书库清单里的文件（几千本书 = 几千次 vfat 上的 stat）、数崩溃文件，最后还有一个全局 sync。
# 以前这些直接在 sleep_watch / 看门狗里同步做：醒来之后 sleep_watch 要卡几十秒（书多的机器更久），这段时间里下一次进 / 出屏保的事件没人处理
# （按电源键“假死”：指示灯亮、屏幕停在屏保；PW4 5.16.2.1 反馈，诊断里每次唤醒都比正常慢十几到三十秒）。
# 现在放到脱离的后台进程里，低优先级、同一时间只跑一个，关键路径上一点 IO 都不碰。
sleep_test_note() { # sleep.ok | wake.ok
    type tset >/dev/null 2>&1 && type test_on >/dev/null 2>&1 && test_on || return 0
    case "$1" in
    sleep.ok) [ -f $W/saver_frozen ] || return 0 ;;
    wake.ok) [ -n "$(tget sleep.ok)" ] || return 0 ;;
    esac
    stn_k=$1; stn_v=$(date +%H:%M:%S)
    (
        # 同一时间只跑一个（被杀留下的锁 10 分钟后作废）
        if ! mkdir $W/test.note.lock 2>/dev/null; then
            stn_m=$(stat -c %Y $W/test.note.lock 2>/dev/null); stn_n=$(date +%s)
            case "$stn_m" in ''|*[!0-9]*) exit 0 ;; esac
            [ $((stn_n - stn_m)) -gt 600 ] || exit 0
            rmdir $W/test.note.lock 2>/dev/null; mkdir $W/test.note.lock 2>/dev/null || exit 0
        fi
        trap 'rmdir $W/test.note.lock 2>/dev/null' EXIT
        tset "$stn_k" "$stn_v"
        # 醒来后先让桌面和网络恢复，再写报告
        [ "$stn_k" = wake.ok ] && { sleep 20; type test_report >/dev/null 2>&1 && test_report; }
        exit 0
    ) </dev/null >/dev/null 2>&1 &
    return 0
}
# 持久化休眠 / 唤醒日志（强制重启后仍保留在用户分区，单文件上限 32 KB，轮转保留 .1）
sleep_plog() {
    spl_dir=${VD:-/mnt/base-us/veradroid-mini}/logs
    spl_f=$spl_dir/sleep.log
    mkdir -p "$spl_dir" 2>/dev/null || return 0
    if [ -f "$spl_f" ]; then
        spl_sz=$(wc -c < "$spl_f" 2>/dev/null | tr -d ' ')
        case "$spl_sz" in ''|*[!0-9]*) spl_sz=0 ;; esac
        [ "$spl_sz" -ge 32768 ] && mv -f "$spl_f" "$spl_f.1" 2>/dev/null
    fi
    read -r spl_up _ < /proc/uptime 2>/dev/null
    printf '[%s up=%s] %s\n' "$(date '+%F %T' 2>/dev/null)" "${spl_up:-?}" "$*" >> "$spl_f" 2>/dev/null
}
# 休眠前记录前光亮度，唤醒后若 KO3 等机型 powerd 未恢复硬件背光（flIntensity=0 或 sysfs brightness=0）则主动补恢复
sleep_fl_save() {
    case "$(cat "$SYS/model" 2>/dev/null)" in ks3|ksc) return 0 ;; esac
    _sfl=$(vd_timeout 3 lipc-get-prop com.lab126.powerd flIntensity 2>/dev/null | tr -dc '0-9')
    if [ -n "$_sfl" ] && [ "$_sfl" -gt 0 ] && [ "$_sfl" -le 24 ] 2>/dev/null; then
        echo "$_sfl" > "$W/saver.fl" 2>/dev/null || true
    else
        rm -f "$W/saver.fl" 2>/dev/null || true
    fi
}
sleep_fl_restore() {
    case "$(cat "$SYS/model" 2>/dev/null)" in ks3|ksc) return 0 ;; esac
    [ -r "$W/saver.fl" ] || return 0
    _sfl=; read -r _sfl < "$W/saver.fl" 2>/dev/null || true
    case "$_sfl" in ''|*[!0-9]*) return 0 ;; esac
    [ "$_sfl" -gt 0 ] && [ "$_sfl" -le 24 ] 2>/dev/null || return 0
    (
        usleep 500000 2>/dev/null || sleep 1
        [ ! -f "$W/saver_frozen" ] && [ ! -f "$W/frozen" ] && [ "$(cat "$W/sleep.cur" 2>/dev/null)" = active ] || exit 0
        _cfl=$(vd_timeout 3 lipc-get-prop com.lab126.powerd flIntensity 2>/dev/null | tr -dc '0-9')
        _hw_seen=0; _hw_on=0
        for _bld in /sys/class/backlight/*; do
            [ -r "$_bld/brightness" ] || continue
            case "$_bld" in *fp9967*) continue ;; esac
            _bv=$(cat "$_bld/brightness" 2>/dev/null | tr -dc '0-9')
            [ -n "$_bv" ] || continue
            _hw_seen=1
            [ "$_bv" -gt 0 ] 2>/dev/null && _hw_on=1
        done
        if [ "${_cfl:-0}" = 0 ] || { [ "$_hw_seen" = 1 ] && [ "$_hw_on" = 0 ]; }; then
            if [ "$_cfl" = "$_sfl" ]; then
                vd_timeout 3 lipc-set-prop -i com.lab126.powerd flIntensity 0 >/dev/null 2>&1 || true
                usleep 100000 2>/dev/null || true
            fi
            vd_timeout 3 lipc-set-prop -i com.lab126.powerd flIntensity "$_sfl" >/dev/null 2>&1 || true
            t "screensaver off: restored frontlight ($_sfl; was prop=${_cfl:-?} hw_on=$_hw_on)"
        fi
    ) </dev/null >/dev/null 2>&1 3>&- &
}
# 息屏省电：默认 0（Kindle 原生 powerd 休眠即自动进入 Wi-Fi 低功耗；主动调用 wifi_set 0 关闭 wifid/disableInterfaces
# 在 KPW6 5.10 / KT6 等机型唤醒慢或休眠中重启时容易导致 Wi-Fi 保持关闭）。需要强制息屏断网可在 settings.conf 显式设 SLEEP_WIFI_OFF=1
sleep_wifi_off() {
    [ "${SLEEP_WIFI_OFF:-0}" = 1 ] || return 0
    # 用户在面板里关过 Wi-Fi：若现在其实开着（在 Kindle 那边又打开了），标记作废；还关着就不用息屏代关
    if [ -f "$W/wifi.useroff" ]; then
        if type wifi_state >/dev/null 2>&1 && [ "$(wifi_state 2>/dev/null)" = 1 ]; then rm -f "$W/wifi.useroff"; else return 0; fi
    fi
    [ -f "$W/saver_frozen" ] || return 0
    [ ! -f "$W/wifi.sleepoff" ] || return 0
    if type bat_charging >/dev/null 2>&1 && bat_charging; then return 0; fi
    if type wifi_state >/dev/null 2>&1 && [ "$(wifi_state 2>/dev/null)" = 1 ] && type wifi_set >/dev/null 2>&1; then
        wifi_set 0 && touch "$W/wifi.sleepoff" && t "screensaver: wifi turned off for standby (SLEEP_WIFI_OFF=1)"
    fi
    return 0
}
sleep_wifi_restore() {
    [ -f "$W/wifi.sleepoff" ] || return 0
    if type wifi_set >/dev/null 2>&1; then
        (
            for _swr_try in 0 3 3; do
                [ "$_swr_try" -gt 0 ] && sleep "$_swr_try"
                [ -f "$W/wifi.useroff" ] && { rm -f "$W/wifi.sleepoff"; exit 0; }
                wifi_set 1
                vd_timeout 5 lipc-set-prop -i com.lab126.wifid enable 1 >/dev/null 2>&1 || true
                if type wifi_state >/dev/null 2>&1 && [ "$(wifi_state 2>/dev/null)" = 1 ]; then
                    rm -f "$W/wifi.sleepoff"
                    t "screensaver off: wifi restored"
                    exit 0
                fi
            done
            rm -f "$W/wifi.sleepoff"
            t "screensaver off: wifi restore retries finished"
        ) </dev/null >/dev/null 2>&1 3>&- &
    else
        rm -f "$W/wifi.sleepoff"
    fi
    return 0
}
sleep_apply() { # saver | active
    if ! mkdir "$W/sleep.lock" 2>/dev/null; then
        _sl_m=$(stat -c %Y "$W/sleep.lock" 2>/dev/null)
        _sl_n=$(date +%s 2>/dev/null)
        case "$_sl_m:$_sl_n" in
            ''|*[!0-9:]*) return 0 ;;
        esac
        if [ -n "$_sl_m" ] && [ -n "$_sl_n" ] && [ $((_sl_n - _sl_m)) -gt 15 ]; then
            rmdir "$W/sleep.lock" 2>/dev/null
            mkdir "$W/sleep.lock" 2>/dev/null || return 0
        else
            return 0
        fi
    fi
    sleep_apply_body "$1"
    _sa_rc=$?
    rmdir "$W/sleep.lock" 2>/dev/null
    return $_sa_rc
}
sleep_apply_body() { # saver | active
    sa_cur=$(cat $W/sleep.cur 2>/dev/null)
    case "$1" in
    saver)
        echo saver > $W/sleep.cur
        [ "$sa_cur" = saver ] && return 0
        sw0=$(cut -d' ' -f1 /proc/uptime)
        sleep_fl_save
        touch $X/ctl/sleep
        # 设了锁屏密码：冻结前先让桌面把锁屏盖上（显示桥已被 ctl/sleep 挡住，看不到），醒来时第一帧就是锁屏
        type lock_request >/dev/null 2>&1 && lock_request
        usleep 300000
        # 先画屏保，再冻结（用户报告 PW4 0.8.8：按电源键“要等 1 分钟左右才有反应”）。以前是先冻结：android_freeze 里的 sync
        # 在真机上要把 vfat 上镜像文件的脏页写完（刚装完应用 / 在编译 / 在换页时可以是几十秒），逐个进程发 SIGSTOP 也要
        # 扫一遍 /proc，这段时间屏幕一直停在原来的画面上。显示桥已经被 ctl/sleep 挡住（上面等的 0.3 秒让在途的那一帧
        # 落完），Android 的帧盖不到屏保上。
        # 透明息屏（saver_trans_on）延后到冻结后只画一次，避免 pre/post 两次调用 screensaver_show 导致双闪（先画第 1 张 -> 跳回页面 -> 再画第 2 张）和轮换跳过一张
        sv=0
        if ! saver_trans_on; then
            screensaver_show; sv=1
            t "screensaver: drawn $(awk -v a=$sw0 -v b=$(cut -d' ' -f1 /proc/uptime) 'BEGIN{printf "%.1f", b-a}') s after powerd went to screenSaver"
        fi
        rm -f $W/idlefz
        dl_busy=0
        if [ -f $W/dl.active ]; then
            dl_age=$(( $(date +%s) - $(stat -c %Y $W/dl.active 2>/dev/null || echo 0) ))
            [ "$dl_age" -lt 35 ] && dl_busy=1
        fi
        # 开机画面还在（Android 还没开完机）：不冻。诊断 #782（oa1）：启动后 5 秒 powerd 进屏保，冻在半路，boot watch 把冻住的
        # 7 分钟当成“卡在 45%”，连续两次退回 Kindle
        if [ -f $W/splash.on ]; then
            [ "$(freezer_state)" != THAWED ] && android_thaw 2>/dev/null
            rm -f $W/saver_frozen; touch $W/saver_nofreeze
            t "screensaver: android still booting (splash on), android left running"
        elif pkg_busy || [ -f $W/fwd.id ] || [ "$dl_busy" = 1 ]; then
            [ "$(freezer_state)" != THAWED ] && android_thaw 2>/dev/null
            rm -f $W/saver_frozen; touch $W/saver_nofreeze
            t "screensaver: install/compile/transfer/download active, android left running"
        else
            # KINDLE_UI=freeze：每分钟整点的 TIME_TICK 刚发出时别冻（应用在换页时处理得慢，冻在半路醒来就超时）：
            # 显示桥已经挡住，先画屏保，等到这一分钟的第 12 秒再冻；等待期间若用户立刻掀盖唤醒则中止等待，不冻结
            sa_aborted=0
            if [ "$(kindle_ui_mode 2>/dev/null)" = freeze ]; then
                sec=$(date +%S); sec=${sec#0}
                while [ "${sec:-0}" -lt 12 ]; do
                    [ "$(sleep_state)" = active ] && { sa_aborted=1; break; }
                    sleep 1
                    sec=$(date +%S); sec=${sec#0}
                done
            fi
            if [ "$sa_aborted" = 1 ]; then
                echo active > $W/sleep.cur
                rm -f $W/saver_frozen $W/saver_nofreeze $X/ctl/sleep
                [ "$(freezer_state)" != THAWED ] && android_thaw 2>/dev/null
                epd_send FULL
                t "screensaver: woke before freeze delay ended, aborted saver"
                sleep_plog "saver aborted (woke before freeze)"
                return 0
            else
                # 冻不住（android_freeze 已经解冻回来）：当作没冻，醒来时不用解冻
                if android_freeze; then rm -f $W/saver_nofreeze; touch $W/saver_frozen; else rm -f $W/saver_frozen; touch $W/saver_nofreeze; fi
            fi
        fi
        type wifi_ps_restore >/dev/null 2>&1 && wifi_ps_restore
        # 记下进屏保前 Kindle 的 Wi-Fi 是不是开着（醒来后 Kindle 自己没开回去时，net_heal / wifi_wake_heal 据此开回去）
        if type wifi_state >/dev/null 2>&1 && [ "$(wifi_state 2>/dev/null)" = 1 ]; then touch $W/wifi.wason; else rm -f $W/wifi.wason; fi
        sleep_wifi_off
        type cpu_gov_tune_restore >/dev/null 2>&1 && cpu_gov_tune_restore 2>/dev/null || true
        if [ "${WIFI_PS:-auto}" != off ] && [ "$dl_busy" != 1 ] && [ ! -f "$W/fwd.id" ] && type wifi_ps_set >/dev/null 2>&1; then
            wifi_ps_set on >/dev/null 2>&1 || true
        fi
        if [ "${sv:-0}" != 1 ] && [ "$(cat $W/sleep.cur 2>/dev/null)" = saver ] && [ "$(sleep_state)" != active ]; then
            screensaver_show; sv=1
            t "screensaver: drawn $(awk -v a=$sw0 -v b=$(cut -d' ' -f1 /proc/uptime) 'BEGIN{printf "%.1f", b-a}') s after powerd went to screenSaver"
        fi
        ( sync ) </dev/null >/dev/null 2>&1 3>&- &
        date +%s > $W/saver.t0      # 墙上时间（深度休眠 /proc/uptime 停走；saver_exit_check 做范围保护防无 RTC/NTP 跳变误杀）
        t "screensaver on, android $([ -f $W/saver_frozen ] && echo frozen || echo 'left running') ($(awk -v a=$sw0 -v b=$(cut -d' ' -f1 /proc/uptime) 'BEGIN{printf "%.1f", b-a}') s after powerd went to screenSaver)"
        sleep_plog "saver on ($([ -f $W/saver_frozen ] && echo frozen || echo running))"
        sleep_test_note sleep.ok ;;
    active)
        type cpu_gov_restore >/dev/null 2>&1 && cpu_gov_restore 2>/dev/null || true
        type cpu_gov_tune_on >/dev/null 2>&1 && cpu_gov_tune_on 2>/dev/null || true
        echo active > $W/sleep.cur
        if [ "$sa_cur" != saver ] && [ ! -f $W/saver_frozen ] && [ ! -f $W/saver_nofreeze ] && [ ! -f $X/ctl/sleep ] && [ "$(freezer_state)" = THAWED ]; then
            return 0
        fi
        type saver_exit_check >/dev/null 2>&1 && saver_exit_check
        if [ -f $W/saver_frozen ] || [ "$(freezer_state)" != THAWED ]; then
            if [ "$(kindle_ui_mode 2>/dev/null)" = freeze ]; then android_thaw_staged ${THAW_SS_DELAY:-3} 2>/dev/null
            else android_thaw 2>/dev/null; fi
        fi
        rm -f $W/saver_frozen $W/saver_nofreeze $W/idlefz
        type lock_reset_check >/dev/null 2>&1 && { lock_reset_check; lock_request; }
        ( usleep 500000; trust_unlock ) </dev/null >/dev/null 2>&1 3>&- &
        if [ -f $W/splash.on ]; then
            t "screensaver off during boot splash: keeping ctl/sleep until splash_end"
            return 0
        fi
        rm -f $X/ctl/sleep
        # KO2/KO3/OA1/Scribe: Kindle powerd/accel may flip fb0/rotate back to 2 during sleep,
        # causing 180-degree display vs touch inversion on wake. Only reset when = 2 (KPW4/Voyage use 3).
        if [ -w /sys/class/graphics/fb0/rotate ] && [ "$(cat /sys/class/graphics/fb0/rotate 2>/dev/null | tr -dc '0-9')" = "2" ]; then
            echo 0 > /sys/class/graphics/fb0/rotate 2>/dev/null && t "screensaver off: reset fb0/rotate 2 -> 0"
        fi
        if [ -x "$VD/bin/veradroid-epd" ] && ! alive $W/epd.pid; then
            t "screensaver off: display bridge was gone, restarting it"
            display_start 3>&-
        fi
        epd_send FULL
        sleep_fl_restore
        t "screensaver off, android thawed"
        date +%s > "$W/wake.t" 2>/dev/null || true
        sleep_plog "wake active (thawed, display restored)"
        # 休眠期间充电/耗电后 Android（healthd）刚解冻，不等 watchdog（最长 120s 轮询）：立即触发电池 uevent 并更新 ctl/status
        ( sleep 1; [ ! -f $W/saver_frozen ] && [ ! -f $W/frozen ] && { type status_write >/dev/null 2>&1 && status_write || { type status_bat_poke >/dev/null 2>&1 && status_bat_poke; }; } ) </dev/null >/dev/null 2>&1 3>&- &
        # 休眠期间 Wi-Fi 断过、重连（可能换了地址 / DNS）：等 Kindle 连上后从 Android 里查一次，不通就修（network.sh）
        sleep_wifi_restore
        type net_heal_kick >/dev/null 2>&1 && net_heal_kick resume 3>&-
        sleep_test_note wake.ok ;;
    esac
}
sleep_raw_state() { # powerd 原始状态；超时 / 调用失败时输出 __TIMEOUT__
    srs_out=$(vd_timeout 8 lipc-get-prop -s com.lab126.powerd state 2>/dev/null)
    srs_rc=$?
    if [ -n "$srs_out" ]; then
        printf '%s\n' "$srs_out"
    elif [ "$srs_rc" -ne 0 ]; then
        echo __TIMEOUT__
    fi
}
# KO3 等机型插电进入屏保时 powerd state 可能上报 charging 但 isScreenSaver=1：区分插电屏保 vs 插电亮屏，避免误唤醒
sleep_charging_state() {
    _scs=$(vd_timeout 3 lipc-get-prop com.lab126.powerd isScreenSaver 2>/dev/null | tr -d ' \r\n')
    case "$_scs" in
        1) echo saver ;;
        0) echo active ;;
        *) [ "$(cat "$W/sleep.cur" 2>/dev/null)" = saver ] && echo saver || echo active ;;
    esac
}
sleep_state() { # powerd 现在的状态 -> saver / active（过渡态或读不到时不输出）
    # lipc 调用限时 8 秒：powerd 忙（刚唤醒、在等别的服务）时 lipc-get-prop 可以挂很久，而 sleep_watch / 看门狗都靠它，
    # 一挂住就没人处理醒来（诊断里那次一直停在屏保，直到长按重启）。限时到了什么都不输出 = 这一轮不动，下一轮再问
    case "$(sleep_raw_state)" in
    screenSaver|screenSaverOn|readyToSuspend|suspending|suspended|sleeping|t1|t2|preSuspend|readyForSuspend|deferSuspend|deferredSuspend|deepSleep|hibernating|userShutdown|*[Ss]creen*[Ss]aver*|*[Ss]uspend*|*[Ss]leep*|*[Hh]ibernat*) echo saver ;;
    active|Active)
        if type bat_charging >/dev/null 2>&1 && bat_charging; then sleep_charging_state; else echo active; fi ;;
    charging|Charging) sleep_charging_state ;;
    esac
}
# powerd 的状态和 VeraDroid 记下的（$W/sleep.cur）对不上：漏了一个进 / 出屏保事件。隔 2 秒再看一次（KPW4 刚出屏保时 state
# 还会短暂停在 screenSaver），两次一样才按 powerd 的状态补做。漏掉 outOfScreenSaver 的后果最重：Android 冻着、显示桥挡着，
# 按电源键屏幕一直停在屏保上，用户只能长按重启（PW4 用户 0.8.57，2026-11-26）。
sleep_reconcile() {
    sr_raw=$(sleep_raw_state)
    case "$sr_raw" in
    active|Active)
        rm -f $W/sleep.powerd_stuck
        if type bat_charging >/dev/null 2>&1 && bat_charging; then sr_s=$(sleep_charging_state); else sr_s=active; fi ;;
    charging|Charging) rm -f $W/sleep.powerd_stuck; sr_s=$(sleep_charging_state) ;;
    screenSaver|screenSaverOn|*[Ss]creen*[Ss]aver*) rm -f $W/sleep.powerd_stuck; sr_s=saver ;;
    suspended|suspending|sleeping|readyToSuspend|t1|t2|preSuspend|readyForSuspend|deferSuspend|deferredSuspend|deepSleep|hibernating|userShutdown|*[Ss]uspend*|*[Ss]leep*|*[Hh]ibernat*)
        # 刚从 powerd 卡死在 readyToSuspend 强制唤醒过：忽略滞留的 readyToSuspend，避免下一秒又把 Android 冻回去
        [ -f $W/sleep.powerd_stuck ] && return 0
        sr_s=saver ;;
    *) return 0 ;;
    esac
    sr_c=; read -r sr_c < $W/sleep.cur 2>/dev/null   # read：不为读一个词再 fork 一个 cat
    [ -n "$sr_s" ] || return 0
    # 开机画面期间 ctl/sleep 由 splash_begin 持有，绝不能当成屏保卡死删掉并 FULL 刷全黑共享帧缓冲
    if [ "$sr_s" = active ] && [ -f $W/splash.on ]; then
        echo active > $W/sleep.cur
        return 0
    fi
    # 正在返回 Kindle（do_exit 拿着 exiting 锁、还没冻好）：ctl/sleep 是它挡上的、冻结器正处在 FREEZING，不是屏保卡住。以前这里判成
    # “stuck”把 Android 解冻，冻结失败变成完全退出，再进来就是重新开机、回到桌面（#96；pw5-5192 模拟器复现）
    if [ -d $W/exiting ] && [ ! -f $W/frozen ]; then
        sr_ep=$(cat $W/exiting/pid 2>/dev/null)
        [ -n "$sr_ep" ] && kill -0 "$sr_ep" 2>/dev/null && return 0
    fi
    sr_stuck=0
    if [ "$sr_s" = active ] && [ ! -f $W/frozen ]; then
        if [ -f $W/saver_frozen ] || [ -f $W/saver_nofreeze ] || [ -f $X/ctl/sleep ] || { [ ! -f $W/idlefz ] && [ "$(freezer_state)" != THAWED ]; }; then
            sr_stuck=1
        fi
    fi
    [ "$sr_s" != "$sr_c" ] || [ "$sr_stuck" = 1 ] || return 0
    if [ "$sr_s" = active ]; then usleep 300000 2>/dev/null || sleep 1; else sleep 2; fi
    [ "$(sleep_state)" = "$sr_s" ] || return 0
    # sr_stuck 总是 0 或 1，${sr_stuck:+...} 永远成立：以前每条核对都带 "stuck"，统计被夸大（耗电排查 12-08）
    sr_tag=; [ "$sr_stuck" = 1 ] && sr_tag=" (stuck saver/frozen state)"
    t "sleep: powerd is ${sr_s} (${sr_raw}) but VeraDroid had ${sr_c:-nothing}${sr_tag}: applying ${sr_s}"
    sleep_plog "reconcile pstate=${sr_raw} cur=${sr_c:-none}${sr_tag:+ stuck} -> ${sr_s}"
    sleep_apply "$sr_s"
}
# 屏保中（Android 冻着、显示桥被 ctl/sleep 挡着）：不再订阅事件，隔一小段时间问一次 powerd 的 state，醒来了就立刻处理。
# 为什么不用事件：lipc-wait-event 单次等待收到一个事件就退出，重新订阅要一两秒（PW4 上 fork + 连 lipc），powerd 唤醒时 wakeupFromSuspend
# 和 outOfScreenSaver 几乎连着发，后一个正好落在两次订阅之间被漏掉（PW4 5.16.2.1 的诊断：一半以上的唤醒是靠核对补上的，晚几秒到几十秒）。
# 轮询不依赖事件：前 SLEEP_POLL_FAST_N（15）次每秒一次，之后每 SLEEP_POLL_SAVER_S（5）秒一次；深度休眠时内核停着，计时也停，不耗电，
# 醒来后第一次轮询就会发现。返回 0 = 已离开屏保（回主循环），1 = 监视该退出了。
# 同时兜底 powerd 彻底无响应（lipc-get-prop 连续 3 次 8s 超时，共 >=24s，且 CPU 保持清醒）：
# 正常休眠态（readyToSuspend / suspending / suspended / sleeping）一律视为正常屏保，绝不误唤醒。
# 开机以来的秒数 -> $sw_n（读 /proc/uptime，不 fork）
# /proc/stat CPU tick 合计：深度休眠时 CPU 停走无 tick 增长，避免把正常休眠误判成 powerd 卡死强制唤醒（GitHub #55）
sleep_cpu_tick() {
    read -r sct_c sct_u sct_n sct_s sct_i sct_w sct_q sct_si sct_st _ < /proc/stat 2>/dev/null
    case "$sct_u$sct_n$sct_s$sct_i$sct_w$sct_q$sct_si" in ''|*[!0-9]*) sct_t=0 ;;
    *) sct_t=$((sct_u + sct_n + sct_s + sct_i + sct_w + sct_q + sct_si)) ;; esac
}
sw_now() { sw_n=; read -r sw_n _ < /proc/uptime 2>/dev/null; sw_n=${sw_n%%.*}; case "$sw_n" in ''|*[!0-9]*) sw_n=$(date +%s) ;; esac; }
# CPU 个数（/proc/stat 的 cpu 汇总行是所有核的 tick 之和）
sleep_ncpu() { sn_n=0; while read -r sn_l _; do case "$sn_l" in cpu[0-9]*) sn_n=$((sn_n + 1)) ;; esac; done < /proc/stat 2>/dev/null; [ "$sn_n" -gt 0 ] || sn_n=1; }
# 供电口状态（各 power_supply 的 online 拼起来，不 fork、不经 powerd）：变了就记下时间。
# 插拔 USB 时 powerd 忙着处理，lipc 连着超时很正常（12-08 oa1 0.4.50 拔线 9 秒后被误判卡死、强制亮屏）
sleep_usb_track() {
    su_s=
    for su_f in /sys/class/power_supply/*/online; do [ -r "$su_f" ] && { read -r su_v < "$su_f"; su_s="$su_s$su_v"; } 2>/dev/null; done
    if [ "$su_s" != "${sp_usb_s-}" ]; then
        [ -n "${sp_usb_s+x}" ] && { sw_now; echo "$sw_n" > $W/usb.evt; }
        sp_usb_s=$su_s
    fi
}
# 最近 60 秒内插拔过 USB（usb.sh 的 usbPlugIn / usbPlugOut 事件，或上面的 sysfs 变化）
sleep_usb_recent() {
    su_t=; [ -r $W/usb.evt ] || return 1; { read -r su_t < $W/usb.evt; } 2>/dev/null
    case "$su_t" in ''|*[!0-9]*) return 1 ;; esac
    sw_now; [ $((sw_n - su_t)) -lt ${SLEEP_USB_GRACE_S:-60} ]
}
sleep_poll_saver() {
    sp_i=0; sp_stuck_t0=; sp_to_n=0; sp_unk_n=0
    unset sp_usb_s; sleep_usb_track; sleep_ncpu; sp_ncpu=$sn_n
    while kill -0 "$me" 2>/dev/null && [ -f $W/sleep.pid ]; do
        sp_c=; read -r sp_c < $W/sleep.cur 2>/dev/null
        [ "$sp_c" = saver ] || [ -f $W/saver_frozen ] || return 0
        # 这一轮的起点（含下面的等待）：超时时用来判断这段时间里设备有没有真的挂起过
        sleep_cpu_tick; sp_tickP=$sct_t; sw_now; sp_upP=$sw_n
        if [ $sp_i -lt ${SLEEP_POLL_FAST_N:-15} ]; then sleep 1; sp_i=$((sp_i + 1)); else sleep ${SLEEP_POLL_SAVER_S:-5}; fi
        sleep_usb_track
        [ -f $W/sleep.pid ] || return 1
        sleep_cpu_tick; sp_tick0=$sct_t
        sp_raw=$(sleep_raw_state)
        case "$sp_raw" in
        active|Active)
            sp_stuck_t0=; sp_to_n=0; sp_unk_n=0; rm -f $W/sleep.powerd_stuck
            sleep_apply active
            return 0 ;;
        charging|Charging)
            sp_stuck_t0=; sp_to_n=0; sp_unk_n=0; rm -f $W/sleep.powerd_stuck
            if [ "$(sleep_charging_state)" = active ]; then
                sleep_apply active
                return 0
            fi ;;
        screenSaver|screenSaverOn|readyToSuspend|suspending|suspended|sleeping|t1|t2|preSuspend|readyForSuspend|deferSuspend|deferredSuspend|deepSleep|hibernating|userShutdown|*[Ss]creen*[Ss]aver*|*[Ss]uspend*|*[Ss]leep*|*[Hh]ibernat*)
            sp_stuck_t0=; sp_to_n=0; sp_unk_n=0; rm -f $W/sleep.powerd_stuck ;;
        __TIMEOUT__)
            if [ -f $W/saver_frozen ] || [ -f $X/ctl/sleep ]; then
                sleep_cpu_tick; sp_tick1=$sct_t; sw_now; sp_up1=$sw_n
                # 从这一轮起点到现在：CPU 醒着的时间（tick / 100 / 核数）不到经过时间（含挂起）的一半 = 中间真的挂起过，
                # 刚醒来 powerd 还在忙，这次超时不算（12-08 耗电统计：强制唤醒误触发）
                sp_dup=$((sp_up1 - sp_upP)); sp_dtk=$((sp_tick1 - sp_tickP))
                sp_susp=0; [ "$sp_dup" -ge 3 ] && [ $((sp_dtk * 2)) -lt $((sp_dup * 100 * sp_ncpu)) ] && sp_susp=1
                if [ $((sp_tick1 - sp_tick0)) -lt ${SLEEP_STUCK_MIN_TICK:-50} ]; then
                    # CPU 基本没走 tick：设备在深度休眠，绝不误触发强制唤醒（解决 KO3/KPW4 整晚 12%/h 掉电）
                    sp_to_n=0; sp_unk_n=0
                elif [ "$sp_susp" = 1 ]; then
                    sleep_plog "lipc timeout right after a suspend (awake ${sp_dtk} ticks in ${sp_dup}s x${sp_ncpu} cpu): not counted"
                    sp_to_n=0; sp_unk_n=0
                elif sleep_usb_recent; then
                    sleep_plog "lipc timeout within ${SLEEP_USB_GRACE_S:-60}s of a USB plug/unplug: not counted"
                    sp_to_n=0; sp_unk_n=0
                else
                    sp_to_n=$((sp_to_n + 1)); sp_unk_n=0
                    if [ "$sp_to_n" -ge 2 ]; then
                        sp_ss=$(vd_timeout 5 lipc-get-prop com.lab126.powerd isScreenSaver 2>/dev/null | tr -d ' \r\n')
                        if [ "$sp_ss" = 0 ]; then
                            t "sleep: lipc-get-prop timed out (${sp_to_n}x) but isScreenSaver=0; waking"
                            sleep_plog "lipc timeout (${sp_to_n}x) + isScreenSaver=0 -> wake"
                            sp_stuck_t0=; sp_to_n=0; rm -f $W/sleep.powerd_stuck
                            sleep_apply active
                            return 0
                        fi
                        # powerd 连 isScreenSaver 也答不上来（KS3 / KSC 根本没有这个属性 = 永远 err）、CPU 醒着、state 连续超时 >= SLEEP_STUCK_WAKE_N 次：
                        # powerd 卡死。恢复以前的兜底强制唤醒（12-05 改版删掉了，注释还在；PW4 0.8.57“卡在屏保只能长按重启”），并标记 powerd_stuck
                        # 让核对忽略滞留的 screenSaver。isScreenSaver 明确答 1 = powerd 还活着，不动。
                        if [ "$sp_ss" != 1 ] && [ "$sp_to_n" -ge ${SLEEP_STUCK_WAKE_N:-4} ]; then
                            t "sleep: powerd unresponsive (${sp_to_n}x lipc timeouts, CPU awake, isScreenSaver=${sp_ss:-err}); forcing wake"
                            sleep_plog "powerd stuck (${sp_to_n}x timeouts, isScreenSaver=${sp_ss:-err}) -> forced wake"
                            sp_stuck_t0=; sp_to_n=0; touch $W/sleep.powerd_stuck
                            sleep_apply active
                            return 0
                        fi
                        if [ "$sp_to_n" -eq 2 ] || [ $((sp_to_n % 10)) -eq 0 ]; then
                            t "sleep: lipc-get-prop timed out (${sp_to_n}x) while in saver (isScreenSaver=${sp_ss:-err}); staying in saver"
                            sleep_plog "lipc timeout (${sp_to_n}x) in saver (isScreenSaver=${sp_ss:-err})"
                        fi
                    fi
                fi
            fi ;;
        *)
            sp_unk_n=$((sp_unk_n + 1)); sp_to_n=0
            sp_ss=$(vd_timeout 5 lipc-get-prop com.lab126.powerd isScreenSaver 2>/dev/null | tr -d ' \r\n')
            if [ -n "$sp_raw" ] && [ "$sp_unk_n" -ge 2 ] && [ "$sp_ss" = 0 ]; then
                usleep 500000 2>/dev/null || sleep 1
                sp_ss2=$(vd_timeout 5 lipc-get-prop com.lab126.powerd isScreenSaver 2>/dev/null | tr -d ' \r\n')
                if [ "$sp_ss2" = 0 ] && [ "$(sleep_state)" != saver ]; then
                    t "sleep: unrecognized powerd state '${sp_raw}' (${sp_unk_n}x) and isScreenSaver=0; waking"
                    sleep_plog "unrecognized state '${sp_raw}' (${sp_unk_n}x) + isScreenSaver=0 -> wake"
                    sp_stuck_t0=; sp_unk_n=0; rm -f $W/sleep.powerd_stuck
                    sleep_apply active
                    return 0
                fi
            fi
            if [ "$sp_unk_n" -eq 1 ] || [ $((sp_unk_n % 10)) -eq 0 ]; then
                t "sleep: unrecognized powerd state '${sp_raw:-empty}' (${sp_unk_n}x, isScreenSaver=${sp_ss:-err}); staying in saver"
                sleep_plog "unrecognized state '${sp_raw:-empty}' (${sp_unk_n}x, isScreenSaver=${sp_ss:-err})"
            fi ;;
        esac
    done
    return 1
}
sleep_watch() {
    # 订阅 powerd 进 / 出屏保事件，按事件名立刻处理（KPW4 掀盖发出 outOfScreenSaver 的瞬间 state 还在 screenSaver，只看 state 会晚 60-120 秒）。
    # 单次等待模式（不加 -m）：收到首个事件后 lipc-wait-event 立即退出并 flush stdout，彻底避免管道/FIFO 全缓冲把事件卡在缓冲区里导致按电源键等 1 分钟。
    # 同时订阅 wakeupFromSuspend / exitingScreenSaver 兼容 4.1 内核；屏保中每 SLEEP_RESUB_SAVER（默认 5 秒，深度休眠时内核停走不耗电）核对一次兜底。
    rm -f $W/sleep.cur
    me=$(exec sh -c 'echo $PPID')
    s=$(sleep_state); [ -n "$s" ] && sleep_apply "$s"
    sw_fifo=$W/sleep.ev.$me     # 每个 sleep_watch 自己一条（解冻时新起的那个不会和没退干净的旧的抢同一条）
    if [ "${SLEEP_POLL:-0}" != 1 ] && command -v lipc-wait-event >/dev/null 2>&1 && { rm -f $sw_fifo; mkfifo $sw_fifo 2>/dev/null; }; then
        while kill -0 "$me" 2>/dev/null; do
            sw_cur=; read -r sw_cur < $W/sleep.cur 2>/dev/null
            if [ "$sw_cur" = saver ] || [ -f $W/saver_frozen ]; then
                sleep_poll_saver || break
                continue
            fi
            sw_to=${SLEEP_RESUB:-60}
            rm -f $sw_fifo; mkfifo $sw_fifo 2>/dev/null || break
            exec 3<>$sw_fifo
            sw_now; sw_t0=$sw_n
            ( lipc-wait-event com.lab126.powerd goingToScreenSaver,outOfScreenSaver,wakeupFromSuspend,exitingScreenSaver </dev/null >&3 2>/dev/null; echo __EOF__ >&3 ) </dev/null >/dev/null 2>&1 &
            sw_lw=$!
            ( sleep $sw_to; echo __TICK__ >&3 ) </dev/null >/dev/null 2>&1 &
            sw_kp=$!
            sw_got_ev=0; sw_eof=0; sw_wake=0
            while read -r ev _ <&3; do
                kill -0 "$me" 2>/dev/null || break
                case "$ev" in
                goingToScreenSaver)
                    sw_got_ev=1
                    rm -f $W/sleep.powerd_stuck
                    sleep_apply saver
                    break ;;
                outOfScreenSaver|exitingScreenSaver)
                    sw_got_ev=1
                    rm -f $W/sleep.powerd_stuck
                    sleep_apply active
                    break ;;
                wakeupFromSuspend)
                    sw_got_ev=1; sw_wake=1
                    for _wi in 1 2 3; do
                        [ "$(sleep_state)" = active ] && { sleep_apply active; sw_wake=0; break; }
                        usleep 300000 2>/dev/null || sleep 1
                    done
                    break ;;
                __TICK__)
                    break ;;
                __EOF__)
                    sw_eof=1
                    break ;;
                esac
            done
            for _sw_c in $(pgrep -P $sw_kp 2>/dev/null) $(pgrep -P $sw_lw 2>/dev/null); do kill -9 $_sw_c 2>/dev/null; done
            kill -9 $sw_kp $sw_lw 2>/dev/null
            wait $sw_kp $sw_lw 2>/dev/null
            exec 3>&-
            [ -f $W/sleep.pid ] || break
            # 仅当本轮未收到有效事件且订阅立即异常退出（__EOF__ 且 <2s）时指数退避 2..60s；深度休眠 uptime 停走超时不退避
            sw_now; sw_t1=$sw_n
            if [ "$sw_got_ev" = 1 ] || [ "$sw_eof" != 1 ] || [ $(( sw_t1 - sw_t0 )) -ge 2 ]; then
                sw_back=2
            else
                sleep ${sw_back:-2}; sw_back=$(( ${sw_back:-2} * 2 )); [ $sw_back -le 60 ] || sw_back=60
            fi
            [ -f $W/sleep.pid ] || break
            # 刚处理完明确事件（goingToScreenSaver / outOfScreenSaver）时跳过即时核对，避免 KPW4 刚唤醒时 state 短暂停在 screenSaver 被误拉回屏保
            if [ "$sw_got_ev" != 1 ] || [ "$sw_wake" = 1 ]; then
                sleep_reconcile
            fi
        done
        rm -f $sw_fifo
        return 0
    fi
    while :; do
        s=$(sleep_state); [ -n "$s" ] && sleep_apply "$s"
        sleep 1
        [ -f $W/sleep.pid ] || break
    done
}
# 插电空闲自动进屏保（feedback #69，KO3 等机型插 USB 充电时原生 powerd 不触发自动休眠）：
# 当 IDLE_CHARGE_SLEEP_S != 0（默认 auto = 跟随 powerd screenSaverTimeout，兜底 600 秒）且正在充电、
# 无传书/下载/编译活跃、触摸空闲超过阈值时，主动模拟电源键请求 powerd 进入屏保。
sleep_charge_idle_tick() {
    [ -f "$W/saver_frozen" ] || [ -f "$W/frozen" ] || [ -f "$W/splash.on" ] && return 0
    [ "$(cat "$W/sleep.cur" 2>/dev/null)" = saver ] && return 0
    _ics=${IDLE_CHARGE_SLEEP_S:-auto}
    [ "$_ics" = 0 ] && return 0
    type bat_charging >/dev/null 2>&1 && bat_charging || return 0
    [ -f "$W/fwd.id" ] || [ -f "$W/adbfwd.id" ] && return 0
    if [ -f "$W/dl.active" ]; then
        _icd=$(stat -c %Y "$W/dl.active" 2>/dev/null || echo 0)
        [ $(( $(date +%s) - _icd )) -lt 35 ] && return 0
    fi
    pidof dex2oat >/dev/null 2>&1 && return 0
    if [ "$_ics" = auto ]; then
        _ics=$(vd_timeout 3 lipc-get-prop com.lab126.powerd screenSaverTimeout 2>/dev/null | tr -d ' \r\n')
    fi
    case "$_ics" in ''|*[!0-9]*) _ics=600 ;; esac
    [ "$_ics" -ge 60 ] 2>/dev/null || _ics=600
    _ic_now=$(date +%s 2>/dev/null || echo 0)
    case "$_ic_now" in ''|0|*[!0-9]*) return 0 ;; esac
    _ic_last=0
    for _icf in "$W/lastinput" "$X/lasttouch" "$W/wake.t" "$W/booted"; do
        [ -e "$_icf" ] || continue
        _ict=$(stat -c %Y "$_icf" 2>/dev/null || echo 0)
        case "$_ict" in ''|*[!0-9]*) continue ;; esac
        [ "$_ict" -gt "$_ic_last" ] && _ic_last=$_ict
    done
    [ "$_ic_last" -gt 0 ] || { touch "$W/wake.t" 2>/dev/null; return 0; }
    _ic_idle=$((_ic_now - _ic_last))
    [ "$_ic_idle" -ge "$_ics" ] || return 0
    t "screensaver: charging idle ${_ic_idle}s >= ${_ics}s, triggering powerd sleep"
    sleep_plog "charging idle ${_ic_idle}s >= ${_ics}s -> powerButton"
    touch "$W/wake.t" 2>/dev/null || true
    vd_timeout 5 lipc-set-prop -i com.lab126.powerd powerButton 1 >/dev/null 2>&1 \
        || vd_timeout 5 powerd_test -p >/dev/null 2>&1 || true
    return 0
}
# 停掉休眠监视连同它的 lipc-wait-event（只杀父进程的话，订阅和管道另一头会留下来）
sleep_watch_stop() {
    sp=$(cat $W/sleep.pid 2>/dev/null); [ -n "$sp" ] || return 0
    for c in $(pgrep -P "$sp" 2>/dev/null); do
        for gc in $(pgrep -P "$c" 2>/dev/null); do kill $gc 2>/dev/null; done
        kill $c 2>/dev/null
    done
    kill "$sp" 2>/dev/null
    rm -f $W/sleep.pid $W/sleep.ev.*
    return 0
}
