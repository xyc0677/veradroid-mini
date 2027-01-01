# SPDX-License-Identifier: GPL-3.0-or-later
# 休眠 / 屏保：电源键和闲置休眠仍归 Kindle 的 powerd（lab126_gui 没停）。powerd 进入 / 退出屏保时广播
# goingToScreenSaver / outOfScreenSaver：进入时让容器停止写屏（ctl/sleep），画屏保；退出时去掉标记并要求整屏重绘。
# 每次息屏实时从磁盘读取 KFB_SAVER_TRANS（sleep_watch 是开机时 fork 的独立子进程，绝不能依赖启动时的旧环境变量）
# 读小文件不起进程（看门狗一轮里七成的外部命令是 $(cat 小文件)，走查 12-25）。每个用到的文件自己带一份定义：有的库会被单独引用。
# fis <文件> <值>：文件第一行等于这个值（代替 [ "$(cat f 2>/dev/null)" = v ]）；rd <变量> <文件>：第一行读进变量，读不了时变量为空并返回 1。
fis() { _fi=; [ -r "$1" ] && { read -r _fi < "$1"; } 2>/dev/null; [ "$_fi" = "$2" ]; }
rd() { eval "$1="; [ -r "$2" ] || return 1; { read -r "$1" < "$2"; } 2>/dev/null; return 0; }
# 给“标准输出被丢掉的后台段”用的 t：直接写进日志文件。t 只写标准输出，在 ( … ) >/dev/null & 这样的段落里用它，一行都留不下
# （12-27 查 #691：真机日志里 53 次“待机关无线”，“醒来恢复无线”一次都没有——其实每次都做了，只是没记）。
type tl >/dev/null 2>&1 || tl() { t "$@" >> "${LOG:-/dev/null}" 2>/dev/null; return 0; }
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
    # 这一轮开机画封面卡住过一次（下面被强制停掉）：这次开机不再用封面，直接用别的屏保。
    [ -f "$W/wcover.stuck" ] && { t "screensaver: weread cover skipped (it hung earlier this boot)"; return 1; }
    # 在后台画、最多等 4 秒（#298 / #325 PW3 Mini：封面当屏保时常常醒不过来，电源键没反应、下拉也没用，换自己的图就没事）。
    # 以前靠 vd_timeout，可老固件的 busybox 没有 timeout 时它就是直接运行，没有上限；画封面一旦卡住，sleep_watch 就停在这里，
    # 之后的“醒来”事件没人处理，Android 一直冻着、显示桥一直挡着。现在不管有没有 timeout 都按时放手；进程停不掉（卡在内核里）
    # 也不等它，记下来，这次开机后面都不用封面。
    _wc_of=$W/wcover.out
    "$VD/bin/vdminipanel" cover --root "$_wc_root" --fallback-root "$SYS" --fb > "$_wc_of" 2>&1 </dev/null &
    _wc_p=$!
    _wc_k=0       # 已经等了多少个 0.1 秒（没有 usleep 时每次 sleep 1 记 10 个）
    _wc_rc=
    while kill -0 "$_wc_p" 2>/dev/null; do
        if [ "$_wc_k" -ge 40 ]; then
            kill -9 "$_wc_p" 2>/dev/null
            _wc_rc=124
            touch "$W/wcover.stuck"
            t "screensaver: weread cover took longer than 4 s, stopped it (no cover screensaver until the next start)"
            break
        fi
        if usleep 100000 2>/dev/null; then _wc_k=$((_wc_k + 1)); else sleep 1; _wc_k=$((_wc_k + 10)); fi
    done
    if [ -z "$_wc_rc" ]; then wait "$_wc_p" 2>/dev/null; _wc_rc=$?; fi
    _wc_out=$(head -c 300 "$_wc_of" 2>/dev/null | tr '\n' ' ')
    if [ "$_wc_rc" = 0 ]; then
        t "screensaver: drew WeRead book cover ($_wc_out)"
        return 0
    fi
    t "screensaver: weread cover skipped (rc=$_wc_rc ${_wc_out})"
    return 1
}
# 用户自己放的屏保图（和下面 screensaver_show 扫的目录一样）：有一张就算有
saver_has_user_img() {
    for _shu_d in "$VD/screensaver" /mnt/us/veradroid-mini/screensaver /mnt/us/screensaver /mnt/us/linkss/screensavers "$SYS/data/media/0/Screensaver"; do
        [ -d "$_shu_d" ] || continue
        for _shu_f in "$_shu_d"/*; do
            [ -f "$_shu_f" ] || continue
            case "$_shu_f" in */default.png|*/default.PNG) continue ;;
                *.[pP][nN][gG]|*.[jJ][pP][gG]|*.[jJ][pP][eE][gG]|*.[bB][mM][pP]) return 0 ;; esac
        done
    done
    return 1
}
# 透明息屏又没有自己的图时，锁屏画面就是那一页，看不出是不是锁着（#758）：最底下画一条黑栏写“已锁屏 日期 星期 几点”。
# 写的是锁屏那一刻（休眠中不为改字唤醒），所以带上“已锁屏”和钟点，过了零点也不会被当成今天。醒来整屏重绘时自然盖掉。
# settings.conf 里 KFB_SAVER_BAR=0 关掉。画不成（没有 fbink / 字体）就不画，别的照旧。
saver_bar_text() { # 月 日 星期(1-7) 时:分
    sb_l=; type vd_lang >/dev/null 2>&1 && sb_l=$(vd_lang)
    sb_m=${1#0}; sb_d=${2#0}
    case "$sb_l" in
    en) set -- $3 "$4" Mon Tue Wed Thu Fri Sat Sun; sb_t=$2; shift $(($1 + 1)); echo "Locked · $1 $sb_m/$sb_d $sb_t" ;;
    ja) set -- $3 "$4" 月 火 水 木 金 土 日; sb_t=$2; shift $(($1 + 1)); echo "ロック中 · ${sb_m}月${sb_d}日（$1）$sb_t" ;;
    *) set -- $3 "$4" 一 二 三 四 五 六 日; sb_t=$2; shift $(($1 + 1)); echo "已锁屏 · ${sb_m}月${sb_d}日 星期$1 $sb_t" ;;
    esac
}
saver_bar() {
    sb_on=$(sed -n 's/^KFB_SAVER_BAR=\([01]\)$/\1/p' "$SYS/settings.conf" 2>/dev/null | tail -1)
    [ "${sb_on:-1}" = 1 ] && [ -n "$FBINK" ] && [ -x "$FBINK" ] && [ -f "$KFONT" ] || return 0
    sb_h=$("$FBINK" -e 2>/dev/null | tr ';' '\n' | sed -n 's/^viewHeight=//p' | head -1)
    [ "${sb_h:-0}" -gt 0 ] 2>/dev/null || return 0
    sb_px=$((sb_h / 52)); sb_b=$((sb_px * 7 / 4))
    "$FBINK" -q -h -m -M -t "regular=$KFONT,px=$sb_px,top=$((sb_h - sb_b)),bottom=0,padding=BOTH" \
        "$(saver_bar_text $(date '+%m %d %u %H:%M'))" >/dev/null 2>&1 || t "screensaver: could not draw the lock bar"
    return 0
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
    # 没画成封面时记下原因（同一个原因一次启动只记一行）：以前“根本没去试”不留痕迹，诊断包里看不出为什么不显示封面（#547）
    _sh_why="trans=$_sh_tr mode=${smode:-auto} switch=${_sh_wcx:-unset} cover_on=$(saver_weread_cover_on && echo 1 || echo 0)"
    if [ "$(cat $W/wcover.why 2>/dev/null)" != "$_sh_why" ]; then
        echo "$_sh_why" > $W/wcover.why 2>/dev/null
        t "screensaver: no WeRead cover this time ($_sh_why); using the next choice"
    fi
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
        # 用户常放屏保图的别的文件夹（Kindle 盘根目录的 screensaver、linkss 的 screensavers）也读（#316 PW4 Mini 0.4.77：
        # “无论怎么解锁都是系统默认壁纸”——图放在了我们不读的地方）。和上面同一个文件夹（不分大小写的盘）不重复加。
        for _ssx in /mnt/us/screensaver /mnt/us/linkss/screensavers; do
            [ -d "$_ssx" ] || continue
            _ssdup=0; for _ssy in $_ss_dirs; do [ "$_ssx" -ef "$_ssy" ] 2>/dev/null && _ssdup=1; done
            [ "$_ssdup" = 1 ] || _ss_dirs="$_ss_dirs $_ssx"
        done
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
            saver_bar
            t "screensaver: transparent (keeping current page)"
            return 0
        fi
    fi
    if [ ! -s "$list" ]; then
        [ "$smode" = kindle ] || t "screensaver: no own images (looked in ${_ss_dirs:-$VD/screensaver} and Android Screensaver), using Kindle's own"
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
    [ "$strans" = 1 ] && { saver_bar; t "screensaver: transparent (keeping current page after draw skip)"; return 0; }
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
            # -f：整屏闪刷一次（清屏和图合成一次刷新）。以前这一条漏了 -f，只有后备那条带：屏保图是不闪的普通刷新，
            # 休眠前那一屏的字会透在图上（#616 PW3 自定义封面有残影）。完整版一直是 -c -f。
            { "$FBINK" -q -c -f -g "file=$1,w=-1,h=-1,halign=center,valign=center" >/dev/null 2>&1 \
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
    rd _rdc "$SYS/model"; case "$_rdc" in ks3|ksc) return 0 ;; esac
    _sfl=$(vd_timeout 3 lipc-get-prop com.lab126.powerd flIntensity 2>/dev/null | tr -dc '0-9')
    if [ -n "$_sfl" ] && [ "$_sfl" -gt 0 ] && [ "$_sfl" -le 24 ] 2>/dev/null; then
        echo "$_sfl" > "$W/saver.fl" 2>/dev/null || true
    else
        rm -f "$W/saver.fl" 2>/dev/null || true
    fi
}
# 进屏保 3 秒后背光还亮着就关掉（#261 KPW3 Mini 0.4.70：偶尔熄屏后背光还亮）。Kindle 自己的屏保都是关灯的；
# 醒来时 sleep_fl_restore 看到硬件背光是 0 会把亮度补回去。彩屏（ks3 / ksc）不动。
sleep_fl_guard() {
    rd _rdc "$SYS/model"; case "$_rdc" in ks3|ksc) return 0 ;; esac
    (
        sleep 3
        fis "$W/sleep.cur" saver || exit 0
        for _bld in /sys/class/backlight/*; do
            [ -w "$_bld/brightness" ] || continue
            case "$_bld" in *fp9967*) continue ;; esac
            _bv=$(cat "$_bld/brightness" 2>/dev/null | tr -dc '0-9')
            [ -n "$_bv" ] && [ "$_bv" -gt 0 ] 2>/dev/null || continue
            fis "$W/sleep.cur" saver || exit 0
            echo 0 > "$_bld/brightness" 2>/dev/null && tl "screensaver: frontlight was still on ($(basename "$_bld")=$_bv), turned it off"
        done
    ) </dev/null >/dev/null 2>&1 3>&- &
}
sleep_fl_restore() {
    rd _rdc "$SYS/model"; case "$_rdc" in ks3|ksc) return 0 ;; esac
    [ -r "$W/saver.fl" ] || return 0
    _sfl=; read -r _sfl < "$W/saver.fl" 2>/dev/null || true
    case "$_sfl" in ''|*[!0-9]*) return 0 ;; esac
    [ "$_sfl" -gt 0 ] && [ "$_sfl" -le 24 ] 2>/dev/null || return 0
    (
        usleep 500000 2>/dev/null || sleep 1
        [ ! -f "$W/saver_frozen" ] && [ ! -f "$W/frozen" ] && fis "$W/sleep.cur" active || exit 0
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
            # 上面几次 lipc 最多要几秒：这期间又锁屏了就别再开灯（#261 KPW3：熄屏后背光还亮着）
            fis "$W/sleep.cur" active || exit 0
            if [ "$_cfl" = "$_sfl" ]; then
                vd_timeout 3 lipc-set-prop -i com.lab126.powerd flIntensity 0 >/dev/null 2>&1 || true
                usleep 100000 2>/dev/null || true
            fi
            vd_timeout 3 lipc-set-prop -i com.lab126.powerd flIntensity "$_sfl" >/dev/null 2>&1 || true
            tl "screensaver off: restored frontlight ($_sfl; was prop=${_cfl:-?} hw_on=$_hw_on)"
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
                [ -f "$W/frozen" ] && exit 0
                [ -f "$W/wifi.useroff" ] && { rm -f "$W/wifi.sleepoff"; exit 0; }
                fis "$W/sleep.cur" saver && exit 0
                wifi_set 1
                vd_timeout 5 lipc-set-prop -i com.lab126.wifid enable 1 >/dev/null 2>&1 || true
                if type wifi_state >/dev/null 2>&1 && [ "$(wifi_state 2>/dev/null)" = 1 ]; then
                    rm -f "$W/wifi.sleepoff"
                    # 开 Wi-Fi 要几秒，这中间又锁屏了（连按电源键）：锁屏那边看到“已经关过”的记号就跳过，Wi-Fi 会开着睡一整觉。再关一次
                    if fis "$W/sleep.cur" saver && [ -f "$W/saver_frozen" ]; then
                        tl "screensaver: locked again while wifi was coming back, turning it off again"
                        sleep_wifi_off; exit 0
                    fi
                    tl "screensaver off: wifi restored"
                    exit 0
                fi
            done
            rm -f "$W/wifi.sleepoff"
            tl "screensaver off: wifi restore retries finished, wifi still not on (wifid enable=$(wifi_state 2>/dev/null) wlan0=$(cat /sys/class/net/wlan0/operstate 2>/dev/null))"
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
# 极速面板开着时息屏：让它马上退出，而且不把它存的底图贴回屏幕。以前面板要到 30 秒超时才退，退出时把底图贴在屏保上，
# 屏保正中间露出一块微信读书，一直留到唤醒（走查 12-24，PW5 2 次都有）。面板程序收到 TERM 会先恢复底图再退，所以用 KILL：
# 触摸的独占随进程结束由内核放掉，屏幕接下来整屏画屏保。minipanel.saver 告诉 nativepanel.sh“是息屏关的”，别退回完整面板。
sleep_np_cmdline() { tr '\000' ' ' < /proc/$1/cmdline 2>/dev/null; }     # 单独一个函数：测试里好替换
# 极速面板进程活着（minipanel.pid 里的 pid 还在）
sleep_np_alive() {
    [ -f $W/minipanel.pid ] || return 1
    sna_p=; read -r sna_p < $W/minipanel.pid 2>/dev/null
    case "$sna_p" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$sna_p" 2>/dev/null
}
sleep_np_close() {
    [ -f $W/minipanel.pid ] || return 0
    sn_l=$(pidof vdminipanel 2>/dev/null) || sn_l=
    [ -n "$sn_l" ] || sn_l=$(ps 2>/dev/null | awk '/[v]dminipanel panel /{print $1}')    # 没有 pidof 的固件
    for sn_p in $sn_l; do
        case "$sn_p" in ''|*[!0-9]*) continue ;; esac
        sn_c=$(sleep_np_cmdline "$sn_p")
        case "$sn_c" in
            *"vdminipanel panel "*)      # 只动交互面板；画封面 / 状态栏的 vdminipanel 不碰
                : > $W/minipanel.saver   # 先留记号再结束它：nativepanel.sh 一醒就能看到
                kill -KILL "$sn_p" 2>/dev/null && t "sleep: fast panel was open, closed it without restoring its backdrop (pid $sn_p)" ;;
        esac
    done
    return 0
}
sleep_apply_body() { # saver | active
    rd sa_cur "$W/sleep.cur"
    case "$1" in
    saver)
        echo saver > $W/sleep.cur
        [ "$sa_cur" = saver ] && return 0
        sleep_np_close
        sw0=$(cut -d' ' -f1 /proc/uptime)
        sleep_fl_save
        sleep_fl_guard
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
            case "$(kindle_ui_mode 2>/dev/null)" in freeze|park) _sa_fz=1 ;; *) _sa_fz= ;; esac
            if [ -n "$_sa_fz" ]; then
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
        type wake_boost_heal >/dev/null 2>&1 && wake_boost_heal force 2>/dev/null || true
        type cpu_gov_tune_restore >/dev/null 2>&1 && cpu_gov_tune_restore 2>/dev/null || true
        if [ "${WIFI_PS:-auto}" != off ] && [ "$dl_busy" != 1 ] && [ ! -f "$W/fwd.id" ] && type wifi_ps_set >/dev/null 2>&1; then
            wifi_ps_set on >/dev/null 2>&1 && rm -f $W/wifi.ps $W/wifi.quiet || true   # 同 idle.sh：开回省电就清掉“我们关的”标记
        fi
        if [ "${sv:-0}" != 1 ] && fis "$W/sleep.cur" saver && [ "$(sleep_state)" != active ]; then
            screensaver_show; sv=1
            t "screensaver: drawn $(awk -v a=$sw0 -v b=$(cut -d' ' -f1 /proc/uptime) 'BEGIN{printf "%.1f", b-a}') s after powerd went to screenSaver"
        fi
        ( sync ) </dev/null >/dev/null 2>&1 3>&- &
        date +%s > $W/saver.t0      # 墙上时间（深度休眠 /proc/uptime 停走；saver_exit_check 做范围保护防无 RTC/NTP 跳变误杀）
        rm -f $W/tm.pend 2>/dev/null   # 跨休眠不把休眠时长算进应用打开 / 切换耗时（timing.log）
        t "screensaver on, android $([ -f $W/saver_frozen ] && echo frozen || echo 'left running') ($(awk -v a=$sw0 -v b=$(cut -d' ' -f1 /proc/uptime) 'BEGIN{printf "%.1f", b-a}') s after powerd went to screenSaver)"
        sleep_plog "saver on ($([ -f $W/saver_frozen ] && echo frozen || echo running))"
        sleep_test_note sleep.ok ;;
    active)
        tm_now; _tm_wk=$TM_NOW   # 唤醒计时起点：休眠监视收到“出屏保”（timing.log，S9；不 fork）
        # 开机中（veradroid.sh 写的 $W/boot.boost，after_boot 拉起微信读书后删）：保持 performance（屏保冻结时换成了 powersave
        # 的也换回来），不还原调速器；文件里是写入时的 uptime，过了 10 分钟当作残留
        if [ -f $W/boot.boost ] && awk -v b="$(cat $W/boot.boost 2>/dev/null)" '{ exit !(b != "" && $1 - b < 600) }' "${VD_UPTIME:-/proc/uptime}" 2>/dev/null; then
            type cpu_gov_set >/dev/null 2>&1 && cpu_gov_set performance >/dev/null 2>&1 || true
        else
            rm -f $W/boot.boost
            type cpu_gov_restore >/dev/null 2>&1 && cpu_gov_restore 2>/dev/null || true
            type cpu_gov_tune_on >/dev/null 2>&1 && cpu_gov_tune_on 2>/dev/null || true
        fi
        echo active > $W/sleep.cur
        rm -f $W/saver.idle
        if [ "$sa_cur" != saver ] && [ ! -f $W/saver_frozen ] && [ ! -f $W/saver_nofreeze ] && [ ! -f $X/ctl/sleep ] && [ "$(freezer_state)" = THAWED ]; then
            return 0
        fi
        # 极速面板开着、而这次并不是从屏保出来（#625，走查 12-24 复现）：ctl/sleep 是面板自己建的。以前上面那条提前返回要求“锁不在”，
        # 面板开着时锁在，就一路走到下面删锁、整屏全刷——面板几秒后被页面盖掉，面板进程却还占着触摸，再下拉没有反应。
        # 会走到这里的情形：唤醒 / 解冻后 powerd 答得慢，用户先把面板拉了出来，迟到的那次 active 才到；面板开着时又收到一次
        # outOfScreenSaver / wakeupFromSuspend；看门狗重启了休眠监视（它开头会再执行一次 active）。
        if [ "$sa_cur" != saver ] && [ ! -f $W/saver_frozen ] && [ ! -f $W/saver_nofreeze ] && [ -f $X/ctl/sleep ] && [ ! -f $W/splash.on ] && sleep_np_alive && [ "$(freezer_state)" = THAWED ]; then
            t "sleep: active again while the fast panel is open (not coming out of the screensaver): leaving the panel and its screen lock alone"
            return 0
        fi
        type saver_exit_check >/dev/null 2>&1 && saver_exit_check
        # 唤醒护航（#521 / #483 / #367）：记唤醒代数与单调唤醒时刻，供网络断连自愈去重与黄金窗口使用
        rd _wk_gen "$W/wake.gen"
        case "$_wk_gen" in ''|*[!0-9]*) _wk_gen=0 ;; esac
        _wk_gen=$((_wk_gen + 1))
        echo "$_wk_gen" > "$W/wake.gen" 2>/dev/null || true
        if [ -r "${VD_UPTIME:-/proc/uptime}" ]; then read -r _sw_wu _ < "${VD_UPTIME:-/proc/uptime}" 2>/dev/null; echo "${_sw_wu%%.*}" > $W/sleep.wake_up; fi
        # 512MB 等机型唤醒解冻前先触发 wake_boost（拉满最低频 + 打唤醒黄金窗口标记），避免 ondemand 慢爬坡与后台争抢
        if [ ! -f $W/boot.boost ]; then
            type wake_boost >/dev/null 2>&1 && wake_boost 2>/dev/null || true
        else
            type wake_mark >/dev/null 2>&1 && wake_mark 2>/dev/null || true
        fi
        # 唤醒立即异步恢复休眠关闭的 Wi-Fi，与解冻 / 刷屏并行，缩短重连等待
        sleep_wifi_restore
        if [ -f $W/saver_frozen ] || [ "$(freezer_state)" != THAWED ]; then
            # park（框架留在 zram 里）和 freeze 一样：先放应用、system_server 晚几秒
            if case "$(kindle_ui_mode 2>/dev/null)" in freeze|park) true ;; *) false ;; esac; then android_thaw_staged ${THAW_SS_DELAY:-3} 2>/dev/null
            else android_thaw 2>/dev/null; fi
        fi
        rm -f $W/saver_frozen $W/saver_nofreeze $W/idlefz
        type mem_fg_protect >/dev/null 2>&1 && mem_fg_protect 2>/dev/null || true
        type lock_reset_check >/dev/null 2>&1 && { lock_reset_check; lock_request; }
        _wk_d=1; if type lowmem_ram >/dev/null 2>&1 && lowmem_ram; then _wk_d=4; fi
        ( if [ "$_wk_d" -gt 1 ]; then sleep "$_wk_d"; else usleep 500000 2>/dev/null || sleep 1; fi
          [ ! -f $W/saver_frozen ] && [ ! -f $W/frozen ] && fis "$W/sleep.cur" active || exit 0
          trust_unlock ) </dev/null >/dev/null 2>&1 3>&- &
        if [ -f $W/splash.on ]; then
            t "screensaver off during boot splash: keeping ctl/sleep until splash_end"
            return 0
        fi
        rm -f $X/ctl/sleep
        # KO2/KO3/OA1/Scribe: Kindle powerd/accel may flip fb0/rotate back to 2 during sleep,
        # causing 180-degree display vs touch inversion on wake. Only reset when = 2 (KPW4/Voyage use 3).
        if type fb_rot_fix >/dev/null 2>&1; then fb_rot_fix "screensaver off"
        elif [ -w /sys/class/graphics/fb0/rotate ] && [ "$(cat /sys/class/graphics/fb0/rotate 2>/dev/null | tr -dc '0-9')" = "2" ]; then
            echo 0 > /sys/class/graphics/fb0/rotate 2>/dev/null && t "screensaver off: reset fb0/rotate 2 -> 0"
        fi
        if [ -x "$VD/bin/veradroid-epd" ] && ! alive $W/epd.pid; then
            t "screensaver off: display bridge was gone, restarting it"
            display_start 3>&-
            type host_oom_protect >/dev/null 2>&1 && host_oom_protect 2>/dev/null || true
        fi
        epd_send FULL
        sleep_fl_restore
        type tz_mark_tick >/dev/null 2>&1 && tz_mark_tick      # 睡了很久记号会过期：醒来马上续上，不等下一轮（#645）
        t "screensaver off, android thawed"
        tm_log wake "$_tm_wk" "screensaver off -> thawed + FULL sent"
        date +%s > "$W/wake.t" 2>/dev/null || true
        sleep_plog "wake active (thawed, display restored)"
        # 休眠期间充电/耗电后 Android（healthd）刚解冻，不等 watchdog（最长 120s 轮询）：错峰触发电池 uevent 并更新 ctl/status
        ( sleep $((_wk_d + 1)); [ ! -f $W/saver_frozen ] && [ ! -f $W/frozen ] && fis "$W/sleep.cur" active && { type status_write >/dev/null 2>&1 && status_write || { type status_bat_poke >/dev/null 2>&1 && status_bat_poke; }; } ) </dev/null >/dev/null 2>&1 3>&- &
        # 休眠期间 Wi-Fi 断过、重连（可能换了地址 / DNS）：512MB 错峰等唤醒黄金窗口过后再查，避免与前台阅读争抢
        if type net_heal_kick >/dev/null 2>&1; then
            if [ "$_wk_d" -gt 1 ]; then
                ( sleep $((_wk_d + 2)); [ ! -f $W/saver_frozen ] && [ ! -f $W/frozen ] && fis "$W/sleep.cur" active && net_heal_kick resume ) </dev/null >/dev/null 2>&1 3>&- &
            else
                net_heal_kick resume 3>&-
            fi
        fi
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
# $1 = powerd 原始 state（可省）。没有 isScreenSaver 属性的机型（老固件 KO2 / KPW4、KS3）：powerd 明说 active 就信它；
# 只有含糊的 charging 才按上一次的状态猜（#64 KO2 / #83 KPW4：插着电按电源键一直停在屏保，拔掉线才醒——以前 active 也照“上次是屏保”猜成屏保）
sleep_charging_state() {
    _scs=$(vd_timeout 3 lipc-get-prop com.lab126.powerd isScreenSaver 2>/dev/null | tr -d ' \r\n')
    case "$_scs" in
        1) echo saver ;;
        0) echo active ;;
        *)
            case "$1" in active|Active) echo active; return 0 ;; esac
            if fis "$W/sleep.cur" saver; then
                # TOPIC #83：老固件无 isScreenSaver，插电时 powerd state=charging 与 sleep.cur=saver 死锁；
                # 前光已亮（flIntensity > 0）或进屏保后有新触摸（lasttouch 晚于 saver.t0）时判定已唤醒
                _scs_fl=$(vd_timeout 2 lipc-get-prop com.lab126.powerd flIntensity 2>/dev/null | tr -dc '0-9')
                if [ -n "$_scs_fl" ] && [ "$_scs_fl" -gt 0 ] 2>/dev/null; then
                    echo active; return 0
                fi
                _scs_s0=$(cat "$W/saver.t0" 2>/dev/null | tr -dc '0-9')
                _scs_lt=$(stat -c %Y "$X/lasttouch" 2>/dev/null | tr -dc '0-9')
                if [ -n "$_scs_s0" ] && [ -n "$_scs_lt" ] && [ "$_scs_lt" -gt "$_scs_s0" ] 2>/dev/null; then
                    echo active; return 0
                fi
                echo saver
            else
                echo active
            fi ;;
    esac
}
# 进屏保时因为下载 / 安装 / 编译 / 传输 / 开机没冻结的：忙完以后（连着两轮都不忙）补冻结。以前一直开到用户按亮，整晚都在耗电
# （12-28 看了 70 份诊断：24 台有这种情况，最多的一台 123 次屏保里有 23 次）。看门狗每轮调一次（watchdog.sh）
saver_tick_woke() { [ "$(sleep_state)" = active ] && fis "$W/sleep.cur" saver && sleep_apply active; return 0; }
saver_tick() {
    rd svt_c "$W/sleep.cur"
    [ "$svt_c" = saver ] || { rm -f $W/saver.idle; return 0; }
    [ ! -f $W/frozen ] && [ ! -f $W/restarting ] && [ -f $W/booted ] || return 0
    [ -f $W/saver_nofreeze ] || return 0
    svt_d=0
    [ -f $W/dl.active ] && [ $(($(date +%s) - $(stat -c %Y $W/dl.active 2>/dev/null || echo 0))) -lt 35 ] && svt_d=1
    if [ "$svt_d" = 1 ] || [ -f $W/splash.on ] || [ -f $W/fwd.id ] || pkg_busy; then rm -f $W/saver.idle; return 0; fi
    [ -f $W/saver.idle ] || { : > $W/saver.idle; return 0; }
    # 每分钟整点的 TIME_TICK 刚发出时别冻（同 sleep_apply：冻在半路，醒来就超时）：下一轮再冻
    svt_s=$(date +%S); [ "${svt_s#0}" -lt 12 ] && return 0
    [ "$(sleep_state)" = saver ] || return 0
    mkdir "$W/sleep.lock" 2>/dev/null || return 0
    if fis "$W/sleep.cur" saver && [ -f $W/saver_nofreeze ]; then
        rm -f $W/saver.idle
        type lock_wait >/dev/null 2>&1 && { lock_wait || true; }
        if android_freeze; then
            rm -f $W/saver_nofreeze; touch $W/saver_frozen
            t "screensaver: nothing is running any more, android frozen now"
            sleep_wifi_off
        fi
    fi
    rmdir "$W/sleep.lock" 2>/dev/null
    saver_tick_woke
}
sleep_state() { # powerd 现在的状态 -> saver / active（过渡态或读不到时不输出）
    # lipc 调用限时 8 秒：powerd 忙（刚唤醒、在等别的服务）时 lipc-get-prop 可以挂很久，而 sleep_watch / 看门狗都靠它，
    # 一挂住就没人处理醒来（诊断里那次一直停在屏保，直到长按重启）。限时到了什么都不输出 = 这一轮不动，下一轮再问
    case "$(sleep_raw_state)" in
    screenSaver|screenSaverOn|readyToSuspend|suspending|suspended|sleeping|t1|t2|preSuspend|readyForSuspend|deferSuspend|deferredSuspend|deepSleep|hibernating|userShutdown|*[Ss]creen*[Ss]aver*|*[Ss]uspend*|*[Ss]leep*|*[Hh]ibernat*) echo saver ;;
    active|Active)
        if type bat_charging >/dev/null 2>&1 && bat_charging; then sleep_charging_state active; else echo active; fi ;;
    charging|Charging) sleep_charging_state ;;
    esac
}
# powerd 的状态和 VeraDroid 记下的（$W/sleep.cur）对不上：漏了一个进 / 出屏保事件。隔 2 秒再看一次（KPW4 刚出屏保时 state
# 还会短暂停在 screenSaver），两次一样才按 powerd 的状态补做。漏掉 outOfScreenSaver 的后果最重：Android 冻着、显示桥挡着，
# 按电源键屏幕一直停在屏保上，用户只能长按重启（PW4 用户 0.8.57，2026-11-26）。
# 刚靠出屏保事件醒来（sleep_poll_saver 的事件守候，$W/sleep.evwake.t）：有的机型（KPW4 掀盖）事件发出后 state 还要停在 screenSaver
# 一阵子。SLEEP_EV_GRACE_S（180）秒内 state 说“屏保”不算数（返回 0 = 忽略），除非 isScreenSaver 明确答 1（真的又进了屏保会有
# goingToScreenSaver 事件，那条路不经过核对）。过了宽限就删掉标记。
sleep_evwake_grace() {
    [ -s $W/sleep.evwake.t ] || return 1
    sr_et=; read -r sr_et < $W/sleep.evwake.t 2>/dev/null; sw_now
    case "$sr_et" in ''|*[!0-9]*) sr_et=0 ;; esac
    if [ $((sw_n - sr_et)) -ge 0 ] && [ $((sw_n - sr_et)) -lt ${SLEEP_EV_GRACE_S:-180} ]; then
        [ "$(vd_timeout 3 lipc-get-prop com.lab126.powerd isScreenSaver 2>/dev/null | tr -d ' \r\n')" = 1 ] && return 1
        return 0
    fi
    rm -f $W/sleep.evwake.t
    return 1
}
sleep_reconcile() {
    sr_raw=$(sleep_raw_state)
    case "$sr_raw" in
    active|Active)
        rm -f $W/sleep.powerd_stuck
        if type bat_charging >/dev/null 2>&1 && bat_charging; then sr_s=$(sleep_charging_state active); else sr_s=active; fi ;;
    charging|Charging) rm -f $W/sleep.powerd_stuck; sr_s=$(sleep_charging_state) ;;
    screenSaver|screenSaverOn|*[Ss]creen*[Ss]aver*)
        rm -f $W/sleep.powerd_stuck
        sleep_evwake_grace && return 0
        sr_s=saver ;;
    suspended|suspending|sleeping|readyToSuspend|t1|t2|preSuspend|readyForSuspend|deferSuspend|deferredSuspend|deepSleep|hibernating|userShutdown|*[Ss]uspend*|*[Ss]leep*|*[Hh]ibernat*)
        # 刚从 powerd 卡死在 readyToSuspend 强制唤醒过：忽略滞留的 readyToSuspend，避免下一秒又把 Android 冻回去
        [ -f $W/sleep.powerd_stuck ] && return 0
        sleep_evwake_grace && return 0
        sr_s=saver ;;
    *) return 0 ;;
    esac
    sr_c=; read -r sr_c 2>/dev/null < $W/sleep.cur   # read：不为读一个词再 fork 一个 cat
    [ -n "$sr_s" ] || return 0
    # 开机画面期间 ctl/sleep 由 splash_begin 持有，绝不能当成屏保卡死删掉并 FULL 刷全黑共享帧缓冲
    if [ "$sr_s" = active ] && [ -f $W/splash.on ]; then
        echo active > $W/sleep.cur
        return 0
    fi
    # 正在返回 Kindle（do_exit 拿着 exiting 锁、还没冻好）：ctl/sleep 是它挡上的、冻结器正处在 FREEZING，不是屏保卡住。以前这里判成
    # “stuck”把 Android 解冻，冻结失败变成完全退出，再进来就是重新开机、回到桌面（#96；pw5-5192 模拟器复现）
    if [ -d $W/exiting ] && [ ! -f $W/frozen ]; then
        rd sr_ep "$W/exiting/pid"
        [ -n "$sr_ep" ] && kill -0 "$sr_ep" 2>/dev/null && return 0
    fi
    sr_stuck=0
    if [ "$sr_s" = active ] && [ ! -f $W/frozen ]; then
        # 极速面板开着（nativepanel.sh 建了 ctl/sleep 挡住显示桥，自己在屏幕上画）：这个 ctl/sleep 是它的，不算屏保卡住。
        # 以前开着面板等十几秒就被判成 stuck：删锁、整屏全刷，面板被盖掉露出微信读书，触摸却还被面板占到 30 秒超时
        # （走查 12-24，0.4.118 / 0.4.119 上共 3 次）。面板进程不在了（pid 文件是残留）照旧算。
        sr_np=0
        if [ -f $W/minipanel.pid ]; then
            sr_mp=; read -r sr_mp < $W/minipanel.pid 2>/dev/null
            case "$sr_mp" in ''|*[!0-9]*) ;; *) kill -0 "$sr_mp" 2>/dev/null && sr_np=1 ;; esac
        fi
        if [ -f $W/saver_frozen ] || [ -f $W/saver_nofreeze ] || { [ -f $X/ctl/sleep ] && [ "$sr_np" = 0 ]; } || { [ ! -f $W/idlefz ] && [ "$(freezer_state)" != THAWED ]; }; then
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
# 屏保中的“出屏保”事件守候（性能：唤醒到 Android 可用；完整版 perf/resume 移植）。以前屏保里只靠轮询：醒来时手里那一轮 sleep
# （最长 5 秒；深度休眠时单调时钟停走，醒来接着睡完剩下的）睡完才去问 powerd，刚醒的 powerd 还常常答得慢（lipc 超时 8 秒）——
# 真机系统日志 outOfScreenSaver 对照 screensaver off 要 4–5.5 秒。
# 现在进屏保后另起一个只等 outOfScreenSaver / exitingScreenSaver 的单次 lipc-wait-event（不等 wakeupFromSuspend：定时唤醒查电量时
# 也会发，不能当成醒来；上面说的“两个事件连着发、后一个漏掉”只影响这一次守候，漏了就退回轮询），事件一到就写 $W/sleep.evwake
# 并打断轮询手里那一轮 sleep，主循环马上按醒来处理。守候没起来 / 漏了事件都只是退回原来的轮询。SLEEP_SAVER_EV=0 关掉。
sleep_evw_alive() { sea_p=; [ -f $W/sleep.evw.pid ] && read -r sea_p < $W/sleep.evw.pid; [ -n "$sea_p" ] && kill -0 "$sea_p" 2>/dev/null; }
sleep_saver_evw_start() {
    [ "${SLEEP_SAVER_EV:-1}" = 1 ] || return 0
    sleep_evw_alive && return 0
    command -v lipc-wait-event >/dev/null 2>&1 || return 0
    rm -f $W/sleep.evwake $W/sleep.evw.out
    (
        # goingToPasswdDlg：Kindle 设了锁屏密码时，按电源键后先弹密码框，密码输对才发 outOfScreenSaver；密码框被我们挡着，那个事件
        # 等不到，只能靠最长 20 秒一次的轮询（KS3 5.20.2 模拟器实测事件顺序；这时 powerd 的 state 已经是 active）
        lipc-wait-event com.lab126.powerd outOfScreenSaver,exitingScreenSaver,goingToPasswdDlg </dev/null >$W/sleep.evw.out 2>/dev/null
        read -r sew_ev _ < $W/sleep.evw.out 2>/dev/null
        case "$sew_ev" in
        outOfScreenSaver|exitingScreenSaver|goingToPasswdDlg)
            echo "$sew_ev" > $W/sleep.evwake
            # 打断主循环正在睡的那一轮（只杀确实还是 sleep 的那个 pid，防 pid 被复用）
            sew_n=$(cat $W/sleep.nap 2>/dev/null)
            # 没有 /proc/<pid>/comm 的系统（测试机 macOS）用 ps 认进程名；这一步失败的话要等到下一轮轮询（守候活着时最长 20 秒）才醒
            if [ -n "$sew_n" ]; then
                sew_c=$(cat /proc/$sew_n/comm 2>/dev/null) || sew_c=$(ps -o comm= -p "$sew_n" 2>/dev/null)
                case "$sew_c" in sleep|*/sleep) kill "$sew_n" 2>/dev/null ;; esac
            fi ;;
        esac
        rm -f $W/sleep.evw.out
    ) </dev/null >/dev/null 2>&1 3>&- &
    echo $! > $W/sleep.evw.pid
}
sleep_saver_evw_stop() {
    rd sev_p "$W/sleep.evw.pid"; rm -f $W/sleep.evw.pid
    if [ -n "$sev_p" ] && kill -0 "$sev_p" 2>/dev/null; then
        for sev_c in $(pgrep -P "$sev_p" 2>/dev/null); do kill "$sev_c" 2>/dev/null; done
        kill "$sev_p" 2>/dev/null
    fi
    rm -f $W/sleep.evwake $W/sleep.nap
    return 0
}
# 息屏时还有没做完的安装 / 下载 / 开机（Android 没冻）：Kindle 约一分钟后照样整机休眠，这些就停在半路，要等下次按亮才接着做。
# powerd 进“准备休眠”（约 15 秒）时可以请它推迟，每次顺延 30 秒；别的状态设了不认。一次屏保最多推迟 SAVER_DEFER_S（900）秒，做完就不再推。
# 只管安装、下载、开机；编译和传书不推迟（时间长，费电）。
saver_defer_want() {
    [ "${SAVER_DEFER_S:-900}" != 0 ] && [ -f $W/saver_nofreeze ] && [ ! -f $W/saver_frozen ] || return 1
    [ -f $W/splash.on ] && return 0
    alive $W/installing && return 0
    [ -f $W/dl.active ] && [ $(($(date +%s) - $(stat -c %Y $W/dl.active 2>/dev/null || echo 0))) -lt 35 ]
}
saver_defer() { # powerd 的原始状态；sdf_t0 / sdf_n 每次屏保由 sleep_poll_saver_body 清
    [ "$1" = readyToSuspend ] || return 0
    saver_defer_want || return 0
    sw_now; [ -n "$sdf_t0" ] || sdf_t0=$sw_n
    [ $((sw_n - sdf_t0)) -lt ${SAVER_DEFER_S:-900} ] || return 0
    vd_timeout 3 lipc-set-prop -i com.lab126.powerd deferSuspend 30 >/dev/null 2>&1 || return 0
    sdf_n=$((sdf_n + 1)); [ $sdf_n = 1 ] && t "screensaver: an install / download / boot is still running, asked powerd to put off the suspend"
    return 0
}
# 醒来那几秒里又进了屏保（按电源键亮屏，两三秒内又按了一下）：sleep_apply active 要跑两到五秒，这段时间没人订阅 goingToScreenSaver，
# 第二次就漏掉了。结果 VeraDroid 以为亮着、屏上是书页，powerd 却在屏保里：触摸被关掉，一分钟后整机休眠，看上去就是死机，要再按
# 电源键才醒（#815：PW5 内核记录两次短按相隔 2.9 秒，之后屏上停着书页休眠了 7 分钟；核对又因为刚醒的 180 秒宽限不管它）。
# 做法：处理醒来之前先单独挂一个只等 goingToScreenSaver 的守候，主循环重新订阅 SLEEP_REGAP_S（4）秒后才撤，两边有重叠。SLEEP_REGAP=0 关掉。
sleep_regap_start() {
    [ "${SLEEP_REGAP:-1}" = 1 ] && command -v lipc-wait-event >/dev/null 2>&1 || return 0
    sleep_regap_stop
    (
        # 只订一个事件时 lipc-wait-event 只打印数值（“2”），不打印事件名（模拟器 5.16.2.1.1 实测）：有输出就是等到了
        lipc-wait-event com.lab126.powerd goingToScreenSaver </dev/null >$W/sleep.again.out 2>/dev/null && [ -s $W/sleep.again.out ] && : > $W/sleep.again
        rm -f $W/sleep.again.out
    ) </dev/null >/dev/null 2>&1 3>&- &
    echo $! > $W/sleep.again.pid
}
sleep_regap_stop() {
    if [ -f $W/sleep.again.pid ]; then
        rd srg_p "$W/sleep.again.pid"; rm -f $W/sleep.again.pid
        if [ -n "$srg_p" ] && kill -0 "$srg_p" 2>/dev/null; then
            for srg_c in $(pgrep -P "$srg_p" 2>/dev/null); do kill "$srg_c" 2>/dev/null; done
            kill "$srg_p" 2>/dev/null
        fi
    fi
    rm -f $W/sleep.again $W/sleep.again.out
    return 0
}
# 守候记下了“又进屏保”：补做。这时已经又醒了（按了第三下）就算了。返回 0 = 进了屏保
sleep_regap_check() {
    [ -f $W/sleep.again ] || return 1
    sleep_regap_stop
    [ "$(sleep_state)" = active ] && return 1
    sleep_plog "went back to the saver while waking up -> saver"
    t "sleep: the Kindle went back to the screen saver while Android was waking up, following it"
    rm -f $W/sleep.evwake.t
    sleep_apply saver
    return 0
}
sleep_wake_apply() { sleep_regap_start; sleep_apply active; }
sleep_poll_saver() {
    sleep_poll_saver_body; sps_rc=$?
    sleep_saver_evw_stop
    return $sps_rc
}
sleep_poll_saver_body() {
    sp_i=0; sp_stuck_t0=; sp_to_n=0; sp_unk_n=0; sp_last=; sp_act_t0=; sp_evw_n=0; sdf_t0=; sdf_n=0
    rm -f $W/sleep.evwake      # 新的一次屏保：上一次守候（被杀前）可能晚写的事件不算
    unset sp_usb_s; sleep_usb_track; sleep_ncpu; sp_ncpu=$sn_n
    while kill -0 "$me" 2>/dev/null && [ -f $W/sleep.pid ]; do
        sp_c=; read -r sp_c 2>/dev/null < $W/sleep.cur
        [ "$sp_c" = saver ] || [ -f $W/saver_frozen ] || return 0
        # 这一轮的起点（含下面的等待）：超时时用来判断这段时间里设备有没有真的挂起过
        sleep_cpu_tick; sp_tickP=$sct_t; sw_now; sp_upP=$sw_n
        # 守候自己退出了又没带回事件（这个固件的 lipc-wait-event 不认 / 起不来）：一次屏保里最多重起 3 次，免得屏保里反复 fork
        if ! sleep_evw_alive && [ ! -s $W/sleep.evwake ] && [ $sp_evw_n -lt 3 ]; then sp_evw_n=$((sp_evw_n + 1)); sleep_saver_evw_start; fi
        # 省电（perf/battery）：出屏保事件守候在等着时，醒来靠它（事件一到就打断这一轮 sleep），轮询只是兜底（漏事件、powerd 卡死），
        # 不必每 1–5 秒 fork 一次 sleep + lipc-get-prop：头 SLEEP_POLL_FAST_EVW_N（3）次每秒一次，之后每 SLEEP_POLL_SAVER_EVW_S（20）秒一次。
        # 模拟器屏保里（模拟器不休眠，相当于真机屏保里醒着的那几段）休眠监视 1.78 fork/s、1.4 次唤醒/s。守候没起来时照旧（前 15 次每秒、之后每 5 秒）。
        # SLEEP_POLL_SAVER_EVW_S=5 SLEEP_POLL_FAST_EVW_N=15 恢复原来的节奏。
        if sleep_evw_alive; then sp_fn=${SLEEP_POLL_FAST_EVW_N:-3}; sp_sn=${SLEEP_POLL_SAVER_EVW_S:-20}; else sp_fn=${SLEEP_POLL_FAST_N:-15}; sp_sn=${SLEEP_POLL_SAVER_S:-5}; fi
        if [ $sp_i -lt $sp_fn ]; then sp_nap=1; sp_i=$((sp_i + 1)); else sp_nap=$sp_sn; [ "$sp_nap" -gt 5 ] && saver_defer_want && sp_nap=5; fi
        if [ -s $W/sleep.evwake ]; then :
        elif sleep_evw_alive; then
            sleep $sp_nap & sp_np=$!; echo $sp_np > $W/sleep.nap
            [ -s $W/sleep.evwake ] && kill $sp_np 2>/dev/null     # 事件正好落在 sleep 起来和记下 pid 之间
            wait $sp_np 2>/dev/null; rm -f $W/sleep.nap
        else
            sleep $sp_nap
        fi
        sleep_usb_track
        [ -f $W/sleep.pid ] || return 1
        # 守候收到了出屏保事件：不再问 powerd（刚醒时它常常答得慢），直接按醒来处理（和亮屏时的事件处理一样）
        if [ -s $W/sleep.evwake ]; then
            sp_ev=; read -r sp_ev < $W/sleep.evwake 2>/dev/null; rm -f $W/sleep.evwake
            sp_c=; read -r sp_c 2>/dev/null < $W/sleep.cur
            if [ "$sp_c" = saver ] || [ -f $W/saver_frozen ]; then
                sp_stuck_t0=; sp_to_n=0; sp_unk_n=0; sp_act_t0=; rm -f $W/sleep.powerd_stuck
                sleep_plog "saver: ${sp_ev:-event} while polling -> wake"
                sw_now; echo "$sw_n" > $W/sleep.evwake.t
                sleep_wake_apply
                return 0
            fi
        fi
        sleep_cpu_tick; sp_tick0=$sct_t
        sp_raw=$(sleep_raw_state)
        saver_defer "$sp_raw"
        # powerd 的原始状态一变就记一笔（#239 KT4：开盖后停在锁屏，日志里这 8 分钟一片空白，分不清 powerd 报的是什么）
        [ "$sp_raw" != "$sp_last" ] && { sleep_plog "saver poll: powerd=$sp_raw"; sp_last=$sp_raw; }
        case "$sp_raw" in
        active|Active)
            sp_stuck_t0=; sp_to_n=0; sp_unk_n=0; rm -f $W/sleep.powerd_stuck
            # 插着电、isScreenSaver 还是 1：只有刚插拔过 USB（60 秒内）才可能是插线带出来的 active，这时先等 isScreenSaver 撤掉，
            # 但最多等 10 秒。插着电按电源键唤醒（线早就插着）就是真醒：马上撤屏保（GitHub mini PR #15：KPW2 插电唤醒要 30–38 秒）
            if type bat_charging >/dev/null 2>&1 && bat_charging && sleep_usb_recent && [ "$(sleep_charging_state active)" = saver ]; then
                sw_now; [ -n "$sp_act_t0" ] || sp_act_t0=$sw_n
                if [ $((sw_n - sp_act_t0)) -ge ${SLEEP_CHG_ACTIVE_S:-10} ]; then
                    sleep_plog "saver poll: powerd active for $((sw_n - sp_act_t0))s while charging (isScreenSaver=1): waking"
                    sp_act_t0=; sleep_wake_apply; return 0
                fi
            else
                sp_act_t0=; sleep_wake_apply
                return 0
            fi ;;
        charging|Charging)
            sp_stuck_t0=; sp_to_n=0; sp_unk_n=0; rm -f $W/sleep.powerd_stuck
            if [ "$(sleep_charging_state)" = active ]; then
                sleep_wake_apply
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
                            sleep_wake_apply
                            return 0
                        fi
                        # powerd 连 isScreenSaver 也答不上来（KS3 / KSC 根本没有这个属性 = 永远 err）、CPU 醒着、state 连续超时 >= SLEEP_STUCK_WAKE_N 次：
                        # powerd 卡死。恢复以前的兜底强制唤醒（12-05 改版删掉了，注释还在；PW4 0.8.57“卡在屏保只能长按重启”），并标记 powerd_stuck
                        # 让核对忽略滞留的 screenSaver。isScreenSaver 明确答 1 = powerd 还活着，不动。
                        # 强制唤醒的上限（性能数据 12-22：一台老机型的 powerd 一直不应答，强制唤醒了 534 次，屏保期间睡不下去）：
                        # 一小时内已经强制唤醒过 SLEEP_STUCK_WAKE_MAX（默认 3）次就不再唤醒，留在屏保；powerd 恢复应答或过一小时再重新计。
                        sw_now
                        sp_fw_n=0; sp_fw_t=0; [ -s $W/sleep.forcewake ] && read -r sp_fw_n sp_fw_t < $W/sleep.forcewake 2>/dev/null
                        case "$sp_fw_n$sp_fw_t" in ''|*[!0-9]*) sp_fw_n=0; sp_fw_t=0 ;; esac
                        [ $((sw_n - sp_fw_t)) -gt 3600 ] && sp_fw_n=0
                        if [ "$sp_ss" != 1 ] && [ "$sp_to_n" -ge ${SLEEP_STUCK_WAKE_N:-4} ] && [ "$sp_fw_n" -ge ${SLEEP_STUCK_WAKE_MAX:-3} ]; then
                            if [ ! -f $W/sleep.forcewake.capped ]; then
                                : > $W/sleep.forcewake.capped
                                t "sleep: powerd unresponsive again, but already forced awake ${sp_fw_n}x within the hour: staying in the screen saver so the Kindle can sleep"
                                sleep_plog "powerd stuck, forced wake capped (${sp_fw_n}x in the last hour) -> stay in saver"
                            fi
                        elif [ "$sp_ss" != 1 ] && [ "$sp_to_n" -ge ${SLEEP_STUCK_WAKE_N:-4} ]; then
                            echo "$((sp_fw_n + 1)) $sw_n" > $W/sleep.forcewake 2>/dev/null
                            t "sleep: powerd unresponsive (${sp_to_n}x lipc timeouts, CPU awake, isScreenSaver=${sp_ss:-err}); forcing wake"
                            sleep_plog "powerd stuck (${sp_to_n}x timeouts, isScreenSaver=${sp_ss:-err}) -> forced wake"
                            sp_stuck_t0=; sp_to_n=0; touch $W/sleep.powerd_stuck
                            sleep_wake_apply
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
                    sleep_wake_apply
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
            sw_cur=; read -r sw_cur 2>/dev/null < $W/sleep.cur
            if [ "$sw_cur" = saver ] || [ -f $W/saver_frozen ]; then
                sleep_poll_saver || break
                continue
            fi
            sleep_regap_check && continue
            sw_to=${SLEEP_RESUB:-60}
            sw_rg=0; [ -f $W/sleep.again.pid ] && { sw_rg=1; sw_to=${SLEEP_REGAP_S:-4}; }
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
                    if [ "$sw_rg" = 1 ]; then     # 上面的订阅早就生效了：看一眼醒来那几秒漏没漏，撤掉守候，这一轮接着等
                        sw_rg=0
                        # 守候起得慢、事件抢在它前面：直接问一次 powerd，隔半秒还在屏保就是漏了
                        if [ ! -f $W/sleep.again ] && [ "$(sleep_state)" = saver ]; then
                            usleep 500000 2>/dev/null || sleep 1
                            [ "$(sleep_state)" = saver ] && : > $W/sleep.again
                        fi
                        sleep_regap_check && { sw_got_ev=1; break; }
                        sleep_regap_stop
                        ( sleep ${SLEEP_RESUB:-60}; echo __TICK__ >&3 ) </dev/null >/dev/null 2>&1 &
                        sw_kp=$!
                        continue
                    fi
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
    fis "$W/sleep.cur" saver && return 0
    alive "$W/input.pid" || return 0   # TOPIC #83：触摸直通（无 veradroid-input）时无 lasttouch/lastinput，禁止误触发模拟电源键
    # 上一次算出“离闲置够久最早还要多少秒”，那之前不用再算（走查 12-25 按函数的表：充电时这个函数占看门狗进程的 27%，每轮都跑
    # pidof、lipc-get-prop 和六七个 stat，才发现离上次点屏只有几秒）。这期间再有人点屏只会把时间往后推，不会漏判；最多跳 300 秒，
    # 所以改短了屏保时间也最多晚 5 分钟生效。记在看门狗进程自己的变量里，不起进程。
    _ic_up=; [ -r "${ICI_UPTIME:-/proc/uptime}" ] && { read -r _ic_up _ < "${ICI_UPTIME:-/proc/uptime}"; } 2>/dev/null; _ic_up=${_ic_up%%.*}
    case "$_ic_up" in ''|*[!0-9]*) _ic_up= ;; esac
    case "${ICI_SKIP_UNTIL:-}" in ''|*[!0-9]*) ;; *)
        [ -n "$_ic_up" ] && [ "$_ic_up" -lt "$ICI_SKIP_UNTIL" ] && [ $((ICI_SKIP_UNTIL - _ic_up)) -le 300 ] && return 0 ;;
    esac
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
    # “屏幕在换内容”（自动翻页、听书跟读这类没人碰屏的活动）：看 $W/epd.big（翻页延迟统计每分钟看一次 epd.log，有新的大面积帧
    # 才碰它），不直接看 epd.log——角落时钟每分钟重画一小块也会刷新 epd.log，以前停在一页上充电永远到不了时限（走查 12-25）。
    # 统计关着（TURNLAT=0）时照旧看 epd.log。
    _ic_scr="$W/epd.big"; [ "${TURNLAT:-1}" = 1 ] || _ic_scr="$W/epd.log"
    for _icf in "$W/lastinput" "$X/lasttouch" "$_ic_scr" "$W/wake.t" "$W/booted"; do
        [ -e "$_icf" ] || continue
        _ict=$(stat -c %Y "$_icf" 2>/dev/null || echo 0)
        case "$_ict" in ''|*[!0-9]*) continue ;; esac
        [ "$_ict" -gt "$_ic_last" ] && _ic_last=$_ict
    done
    [ "$_ic_last" -gt 0 ] || { touch "$W/wake.t" 2>/dev/null; return 0; }
    _ic_idle=$((_ic_now - _ic_last))
    # 要触发之前把翻页延迟统计补到最新（它一分钟才看一次 epd.log）：最近一分钟里要是有大面积的帧，epd.big 现在才被碰到
    if [ "$_ic_idle" -ge "$_ics" ] && [ "${TURNLAT:-1}" = 1 ] && type turnlat_tick >/dev/null 2>&1; then
        TL_T=0; turnlat_tick
        _ict=$(stat -c %Y "$W/epd.big" 2>/dev/null || echo 0)
        case "$_ict" in ''|*[!0-9]*) _ict=0 ;; esac
        [ "$_ict" -gt "$_ic_last" ] && { _ic_last=$_ict; _ic_idle=$((_ic_now - _ic_last)); }
    fi
    if [ "$_ic_idle" -lt "$_ics" ]; then
        if [ -n "$_ic_up" ]; then _ic_w=$((_ics - _ic_idle)); [ "$_ic_w" -gt 300 ] && _ic_w=300; ICI_SKIP_UNTIL=$((_ic_up + _ic_w)); fi
        return 0
    fi
    ICI_SKIP_UNTIL=
    t "screensaver: charging idle ${_ic_idle}s >= ${_ics}s, triggering powerd sleep"
    sleep_plog "charging idle ${_ic_idle}s >= ${_ics}s -> powerButton"
    touch "$W/wake.t" 2>/dev/null || true
    vd_timeout 5 lipc-set-prop -i com.lab126.powerd powerButton 1 >/dev/null 2>&1 \
        || vd_timeout 5 powerd_test -p >/dev/null 2>&1 || true
    return 0
}
# 停掉休眠监视连同它的 lipc-wait-event（先删 sleep.pid 再杀父进程最后杀子进程，避免子进程先死触发 __EOF__ 跑一轮 sleep_reconcile）
sleep_watch_stop() {
    rd sp "$W/sleep.pid"
    rm -f $W/sleep.pid
    if [ -n "$sp" ]; then
        _sws_cs=$(pgrep -P "$sp" 2>/dev/null)
        _sws_gcs=
        for c in $_sws_cs; do
            _sws_gcs="$_sws_gcs $(pgrep -P "$c" 2>/dev/null)"
        done
        kill "$sp" 2>/dev/null
        for c in $_sws_cs $_sws_gcs; do kill "$c" 2>/dev/null; done
    fi
    sleep_regap_stop
    rm -f $W/sleep.ev.* $W/sleep.evw.pid $W/sleep.evw.out $W/sleep.evwake $W/sleep.evwake.t $W/sleep.nap
    return 0
}
