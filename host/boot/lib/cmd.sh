# SPDX-License-Identifier: GPL-3.0-or-later
# 桌面 / 面板发给宿主的命令：一个 FIFO（$X/ctl/cmd），宿主阻塞读，没有命令时一点 CPU 都不用。
# 一行一条：exit stop restart diag diag-upload feedback clear invert status apply | light N | warmth N | wifi 0|1
#   compile all|<包> | localupdate check|install（完整列表见 docs/host-settings.md）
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
# 截图（#753）：安卓的 screencap 在这个系统上只出 0 字节，Kindle 也没有能写 PNG 的程序。抓一帧原始画面交给 Mini 桌面组件压成 PNG
# （ShotEncoder.java），再放到 Kindle 盘的 screenshots 文件夹，USB 连电脑就能看到。Mini 没有传书网页，留在系统镜像里读者拿不到。
shot_frame() { # 文件：一行“fb 宽 高 行距”+ 像素（彩色屏 fb32，BGRA）
    _sf=${FB:-/sys/class/graphics/fb0}
    _sb=$(cat $_sf/bits_per_pixel 2>/dev/null); _ss=$(cat $_sf/stride 2>/dev/null); _sp=$(cut -d, -f2 $_sf/pan 2>/dev/null)
    set -- "$1" $(sed -n 's/^[^:]*:\([0-9]*\)x\([0-9]*\).*/\1 \2/p' $_sf/modes 2>/dev/null | head -1)
    case "$_sb" in 8) _sn=fb; _sw=$2 ;; 32) _sn=fb32; _sw=$((${2:-0} * 4)) ;; *) return 1 ;; esac
    [ -n "$_ss" ] && [ -n "$3" ] && [ "$_sw" -gt 0 ] && [ "$_sw" -le "$_ss" ] || return 1
    { echo "$_sn $2 $3 $_ss"; dd if=${FB_DEV:-/dev/fb0} bs=$_ss skip=${_sp:-0} count=$3 2>/dev/null; } > "$1"
}
shot_done() { rm -f $X/ctl/shot.raw $X/ctl/.shot.raw "$1/shot.png"; echo "$2" > $X/ctl/.shot.done; chmod 644 $X/ctl/.shot.done; mv -f $X/ctl/.shot.done $X/ctl/shot.done; }
shot_take() {
    sh_d=$SYS/data/data/com.veradroid.mini/files; sh_o=${SHOT_DIR:-/mnt/base-us/screenshots}
    mkdir $W/shot.lock 2>/dev/null || { [ $(( $(date +%s) - $(stat -c %Y $W/shot.lock 2>/dev/null || echo 0) )) -gt 60 ] || return 0; }   # 上一张还没存完
    sh_u=$(stat -c %u ${sh_d%/files} 2>/dev/null); rm -f "$sh_d/shot.png" $X/ctl/shot.done
    if [ -z "$sh_u" ] || ! ( umask 077; shot_frame $X/ctl/.shot.raw ); then t "screenshot failed (cannot read the screen)"; shot_done "$sh_d" fail; rmdir $W/shot.lock; return 0; fi
    chown "$sh_u" $X/ctl/.shot.raw; chmod 400 $X/ctl/.shot.raw; mv -f $X/ctl/.shot.raw $X/ctl/shot.raw      # 只给桌面组件看
    si=0; while [ $si -lt 75 ] && [ ! -f "$sh_d/shot.png" ]; do usleep 200000; si=$((si + 1)); done
    sh_f=screen-$(date +%Y%m%d-%H%M%S).png
    if [ ! -f "$sh_d/shot.png" ] || [ -L "$sh_d/shot.png" ]; then t "screenshot failed (the Mini app did not answer)"; shot_done "$sh_d" fail
    elif mkdir -p "$sh_o" 2>/dev/null && cp "$sh_d/shot.png" "$sh_o/$sh_f" 2>/dev/null; then t "screenshot saved: screenshots/$sh_f"; shot_done "$sh_d" ok
    else rm -f "$sh_o/$sh_f"; t "screenshot not saved: cannot write to the Kindle storage"; shot_done "$sh_d" full; fi
    rmdir $W/shot.lock 2>/dev/null
    return 0
}
numeric() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }
# Ensure /data/data/<pkg>/files (and /data/user/0/<pkg>/files if not symlinked) exists and is owned by the package's
# real UID from packages.list so statvfs64(context.getFilesDir()) can never fail with ENOENT/EACCES -> 0L.
app_files_dir_fix() { # pkg
    case "$1" in ''|*[!A-Za-z0-9._]*) return 0 ;; esac
    _afd_u=$(awk -v p="$1" '$1 == p { print $2; exit }' "$SYS/data/system/packages.list" 2>/dev/null)
    case "$_afd_u" in ''|*[!0-9]*) return 0 ;; esac
    for _afd_base in "$SYS/data/data/$1" "$SYS/data/user/0/$1"; do
        [ -L "$_afd_base" ] && continue
        [ -d "$_afd_base" ] || { mkdir -p "$_afd_base" 2>/dev/null && chown "$_afd_u:$_afd_u" "$_afd_base" 2>/dev/null && chmod 700 "$_afd_base" 2>/dev/null; }
        [ -d "$_afd_base" ] && [ ! -L "$_afd_base" ] || continue
        _afd_f="$_afd_base/files"
        [ -L "$_afd_f" ] && continue
        mkdir -p "$_afd_f" 2>/dev/null || continue
        chown "$_afd_u:$_afd_u" "$_afd_base" "$_afd_f" 2>/dev/null || true
        chmod 700 "$_afd_base" "$_afd_f" 2>/dev/null || true
    done
    return 0
}
# Clean WeRead external storage & stale DB/cache on uninstall/downgrade while STRICTLY preserving /sdcard/WeRead/Fonts
weread_clean_ext_data() {
    for _wcd in "$SYS/data/media/0/Android/data"/com.tencent.weread*; do
        [ -e "$_wcd" ] && [ ! -L "$_wcd" ] && rm -rf "$_wcd" 2>/dev/null || true
    done
    if [ -d "$SYS/data/media/0/WeRead" ] && [ ! -L "$SYS/data/media/0/WeRead" ]; then
        for _wce in "$SYS/data/media/0/WeRead"/* "$SYS/data/media/0/WeRead"/.[!.]* "$SYS/data/media/0/WeRead"/..?*; do
            [ -e "$_wce" ] || [ -L "$_wce" ] || continue
            case "${_wce##*/}" in Fonts) continue ;; esac
            rm -rf "$_wce" 2>/dev/null || true
        done
    fi
    t "weread: cleaned external data/cache (Fonts preserved)"
}
android_panel_open() {
    # Launch MiniPanelActivity immediately with zero synchronous pre-work; pin WeRead oom_score_adj=-500
    # asynchronously so AMS's VISIBLE_APP_ADJ(100) demotion cannot trigger lmkd kill without adding pull-down latency.
    # #510：先核对 panel.am.pid 对应的 cmdline，避免老内核 PID 回收复用后永久挡住完整面板打开
    if [ -f "$W/panel.am.pid" ]; then
        _ap_old=
        read -r _ap_old < "$W/panel.am.pid" 2>/dev/null || true
        case "$_ap_old" in ''|*[!0-9]*) rm -f "$W/panel.am.pid" ;;
        *)
            if [ -r "/proc/$_ap_old/cmdline" ]; then
                _ap_cmd=$(tr '\000' ' ' < "/proc/$_ap_old/cmdline" 2>/dev/null || true)
                case "$_ap_cmd" in
                    ""|*veradroid.sh*|*sh*|*timeout*|*chroot*|*nsenter*|*am*) ;;
                    *) rm -f "$W/panel.am.pid" ;;
                esac
            fi ;;
        esac
    fi
    # 上一次下拉的 am start 还没做完：不再起第二个（#91 KPW3：每次下拉都起一个 JVM，几个互相抢 CPU，谁都在 10 秒内起不来、全被杀）
    alive "$W/panel.am.pid" && return 0
    ( [ -d "$X/home" ] || { type kfb_home_chown >/dev/null 2>&1 && kfb_home_chown; }
      # #510：非冻结/屏保/退出态下清掉残留 ctl/sleep（例如刚从极速面板切来），确保显示桥立即放行完整面板
      _ap_sc=
      [ -r "$W/sleep.cur" ] && read -r _ap_sc < "$W/sleep.cur" 2>/dev/null || true
      if [ "$_ap_sc" != saver ] && [ ! -f "$W/saver_frozen" ] && [ ! -f "$W/saver_nofreeze" ] && [ ! -f "$W/frozen" ] && [ ! -d "$W/exiting" ]; then
          rm -f "$X/ctl/sleep" 2>/dev/null
      fi
      # 时限 60 秒：am 要先起一个 JVM，KV 模板上打开面板实测 25 秒，以前 10 秒到点就被杀、面板永远出不来（本来就在后台）
      panel_noanim
      (
          # 先试不起 am 的办法（#613：am 自己要先起一个 Java 进程，老机型上好几秒，下拉以后长时间没反应）：面板应用的进程活着时，
          # 往 ctl 里放一个 act.panel，它自己打开面板并回 “ctlack act.panel”（命令监听收到就删掉这个文件；MiniStub 41 的
          # PanelTrigger）。0.8 秒内文件没被删（进程刚被杀、旧版面板应用、监听不在）就照旧走下面的 am。
          # PANEL_FAST=0 关掉这条路；PANEL_COMPONENT 指定了别的界面时也不走（默认配置里它就写着 MiniPanelActivity：
          # 0.4.122 候选只在它为空时才走，默认配置下这条路从没生效，走查 12-25 量到仍是 am 的 6 秒）。
          _ap_fast=0
          case "${PANEL_COMPONENT:-com.veradroid.mini/.MiniPanelActivity}" in com.veradroid.mini/.MiniPanelActivity) [ "${PANEL_FAST:-1}" != 0 ] && _ap_fast=1 ;; esac
          if [ "$_ap_fast" = 1 ] && [ -d "$X/ctl" ] && pidof com.veradroid.mini >/dev/null 2>&1; then
              _ap_f="$X/ctl/act.panel"
              { : > "$X/ctl/.act.panel.$$" && chmod 644 "$X/ctl/.act.panel.$$" && mv -f "$X/ctl/.act.panel.$$" "$_ap_f"; } 2>/dev/null
              # 平时等 0.8 秒。刚从 Kindle 回来 / 刚开机（正在解冻，或命令监听这一批起了不到 30 秒，$W/helpers.up）：面板应用刚被
              # 解冻、0.8 秒内来不及回应，以前这时退回 am 要 10–21 秒才出面板（走查 0.4.122）。这段时间最多等 4 秒，am 反正更慢。
              _ap_i=0; _ap_max=8; _ap_hu=; _ap_nu=
              [ -r "$W/helpers.up" ] && { read -r _ap_hu < "$W/helpers.up"; } 2>/dev/null
              [ -r "${VD_PROC_UPTIME:-/proc/uptime}" ] && { read -r _ap_nu _ < "${VD_PROC_UPTIME:-/proc/uptime}"; } 2>/dev/null; _ap_nu=${_ap_nu%%.*}
              case "$_ap_hu$_ap_nu" in ''|*[!0-9]*) ;; *) [ $((_ap_nu - _ap_hu)) -ge 0 ] && [ $((_ap_nu - _ap_hu)) -lt 30 ] && _ap_max=40 ;; esac
              [ -d "$W/thawing" ] && _ap_max=40
              while [ -e "$_ap_f" ] && [ $_ap_i -lt $_ap_max ]; do usleep 100000 2>/dev/null || sleep 1; _ap_i=$((_ap_i + 1)); done
              if [ ! -e "$_ap_f" ]; then
                  type t >/dev/null 2>&1 && t "android_panel_open: opened by the panel app itself (no am, ${_ap_i}00 ms)"
                  exit 0
              fi
              rm -f "$_ap_f" 2>/dev/null
              type t >/dev/null 2>&1 && t "android_panel_open: the panel app did not answer in $((_ap_max / 10)).$((_ap_max % 10)) s, using am"
          fi
          _ap_rc=0; _ap_out=
          if type adb_sh_t >/dev/null 2>&1; then
              _ap_out=$(adb_sh_t 60 "am start -f 0x14000000 -n ${PANEL_COMPONENT:-com.veradroid.mini/.MiniPanelActivity}" 2>&1) || _ap_rc=$?
          elif type adb_sh >/dev/null 2>&1; then
              _ap_out=$(adb_sh "am start -f 0x14000000 -n ${PANEL_COMPONENT:-com.veradroid.mini/.MiniPanelActivity}" 2>&1) || _ap_rc=$?
          else
              _ap_rc=127; _ap_out="adb_sh_t/adb_sh missing"
          fi
          _ap_retry=0
          if [ "$_ap_rc" != 0 ]; then
              _ap_retry=1
          else
              case "$_ap_out" in
                  *"Can't find service"*|*"Broken pipe"*|*"DeadObjectException"*|*"Error"*|*"Exception"*|*"Failed"*) _ap_retry=1 ;;
              esac
          fi
          if [ "$_ap_retry" = 1 ]; then
              type t >/dev/null 2>&1 && t "android_panel_open: first attempt failed (rc=$_ap_rc: $(printf '%s' "$_ap_out" | tr '\n' ' ' | cut -c1-160)), retrying once"
              sleep 1
              _ap_rc=0; _ap_out=
              if type adb_sh_t >/dev/null 2>&1; then
                  _ap_out=$(adb_sh_t 60 "am start -f 0x14000000 -n ${PANEL_COMPONENT:-com.veradroid.mini/.MiniPanelActivity}" 2>&1) || _ap_rc=$?
              elif type adb_sh >/dev/null 2>&1; then
                  _ap_out=$(adb_sh "am start -f 0x14000000 -n ${PANEL_COMPONENT:-com.veradroid.mini/.MiniPanelActivity}" 2>&1) || _ap_rc=$?
              fi
              if [ "$_ap_rc" != 0 ]; then
                  type t >/dev/null 2>&1 && t "android_panel_open: retry failed (rc=$_ap_rc: $(printf '%s' "$_ap_out" | tr '\n' ' ' | cut -c1-160))"
              fi
          fi
      ) </dev/null >>"${LOG:-/dev/null}" 2>&1 & _ap=$!
      echo "$_ap" > "$W/panel.am.pid"
      ( type single_app_protect >/dev/null 2>&1 && single_app_protect; sleep 1; type single_app_protect >/dev/null 2>&1 && single_app_protect; sleep 2; type single_app_protect >/dev/null 2>&1 && single_app_protect ) </dev/null >/dev/null 2>&1 &
      ( type status_write >/dev/null 2>&1 && status_write ) </dev/null >/dev/null 2>&1 &
      wait "$_ap" 2>/dev/null
      rm -f "$W/panel.am.pid"
      # 以前极速档在这里整屏闪刷一次（面板底下的字透出来）：现在面板画好后自己报矩形（panelclean open），只刷面板那一块
      ) </dev/null >/dev/null 2>&1 3>&- &
}
# 面板出现 / 消失是一次大面积变化：开着“翻页动画”时 i.MX 的显示桥把它当翻页，分条滑出来（#137 / #132 的 PW3 日志：
# imx-swipe 1056x738+8+15 就是面板），按页数全刷也会把它数进去。面板起来之前先关动画、这一下不算翻页，
# 面板关掉、底下重画完以后（panel_clean close）再按设置恢复。
panel_noanim() {
    type epd_send >/dev/null 2>&1 || return 0
    epd_send "NOFLIP 2500" >/dev/null 2>&1
    [ "${KFB_ANIM_MODE:-0}" != 0 ] || return 0
    epd_send "ANIM 0 ${KFB_ANIM_DIR:-2} ${KFB_ANIM_STEPS:-12} ${KFB_ANIM_MIN:-45}" >/dev/null 2>&1 && : > "$W/panel.noanim"
    return 0
}
panel_anim_restore() {
    [ -f "$W/panel.noanim" ] || return 0
    rm -f "$W/panel.noanim"
    type settings_load >/dev/null 2>&1 && settings_load 2>/dev/null
    epd_send "ANIM ${KFB_ANIM_MODE:-0} ${KFB_ANIM_DIR:-2} ${KFB_ANIM_STEPS:-12} ${KFB_ANIM_MIN:-45}" >/dev/null 2>&1
    return 0
}
# panelclean open|layout|close [x y w h]（MiniPanelActivity 报的屏幕像素）：显示桥按局部快刷画面板，底下的书字会从面板里透出来、
# 关掉以后面板的框留着影子，全刷也只能在关掉面板以后做（#144 KPW3 0.4.58 的照片）。等显示桥把这一块画完（开 / 变大小 0.5 秒，
# 关 0.8 秒），用 FBInk 对这块做一次整块刷新（开 / 变大小用不闪的 GL16，关的时候非极速档用 GC16）。关的时候顺带恢复翻页动画。
# 屏幕转过（KFB_ROTATE 不是 0）时 Android 的坐标和帧缓冲对不上：整屏刷。屏保 / 冻结 / 面板又开了（close 之后马上 open）时不刷。
panel_clean() {
    pc_ph=$1; shift
    case "$pc_ph" in open|layout|close) ;; *) return 0 ;; esac
    pc_r=; [ $# -ge 4 ] && numeric "$1" && numeric "$2" && numeric "$3" && numeric "$4" && pc_r="$1 $2 $3 $4"
    if [ "$pc_ph" = close ]; then : > "$W/panel.closed"; else rm -f "$W/panel.closed"; fi
    (
        if [ "$pc_ph" = close ]; then usleep 800000 2>/dev/null || sleep 1; else usleep 500000 2>/dev/null || sleep 1; fi
        # 返回 Kindle / 退出时（面板里点的）显示桥已经停了、屏幕上是我们的进度画面：不刷
        if [ -n "$pc_r" ] && [ -x "$FBINK" ] && [ ! -f "$X/ctl/sleep" ] && [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] \
           && [ ! -e "$W/exiting" ] && alive "$W/epd.pid" \
           && { [ "$pc_ph" != close ] || [ -f "$W/panel.closed" ]; }; then
            set -- $pc_r
            # FBInk 要求矩形整个在屏幕里（否则 ioctl 失败）：按可见区裁一下
            eval "$("$FBINK" -e 2>/dev/null | tr ';' '\n' | grep -E '^(viewWidth|viewHeight)=[0-9]+$')"
            if [ -n "${viewWidth:-}" ] && [ -n "${viewHeight:-}" ]; then
                [ "$1" -lt "$viewWidth" ] && [ "$2" -lt "$viewHeight" ] || exit 0
                [ $(( $1 + $3 )) -gt "$viewWidth" ] && set -- "$1" "$2" $(( viewWidth - $1 )) "$4"
                [ $(( $2 + $4 )) -gt "$viewHeight" ] && set -- "$1" "$2" "$3" $(( viewHeight - $2 ))
            fi
            # 0.4.60 用的是 GC16 -f（强制闪屏）：开 / 变大小 / 关各闪一次，KPW3 极速档用户反馈“面板一直闪”。现在开和变大小用不闪的 GL16
            # （残影照样清掉），关的时候非极速档用 GC16（不加 -f），极速档也用 GL16
            pc_sm=$(sed -n 's/^KFB_SMOOTH=//p' "$SYS/settings.app" 2>/dev/null | tail -1); [ -n "$pc_sm" ] || pc_sm=$(sed -n 's/^KFB_SMOOTH=//p' "$SYS/settings.conf" 2>/dev/null | tail -1)
            pc_wf=GL16; [ "$pc_ph" = close ] && [ "${pc_sm:-${KFB_SMOOTH:-3}}" != 4 ] && pc_wf=GC16
            if [ "${KFB_ROTATE:-0}" != 0 ]; then "$FBINK" -q -s -W $pc_wf >/dev/null 2>&1
            else "$FBINK" -q -s "top=$2,left=$1,width=$3,height=$4" -W $pc_wf >/dev/null 2>&1; fi
            t "panel: $pc_wf clean of ${3}x${4}+${1}+${2} ($pc_ph)" >> "$LOG" 2>/dev/null
        fi
        [ "$pc_ph" = close ] && [ -f "$W/panel.closed" ] && panel_anim_restore
    ) </dev/null >/dev/null 2>&1 3>&- &
    return 0
}
[ -f "$VD/boot/lib/nativepanel.sh" ] && . "$VD/boot/lib/nativepanel.sh"
# 桌面看完的 $X/ctl/<名字>（目录属 root，桌面自己删不掉）。命令 FIFO 是 666、Android 里任何应用都能写：
# act.lock（锁屏请求）、lock.reset（密码重置）、usb.ask（USB 询问）被别的应用抢先删掉，就能躲过锁屏 / 吞掉提示。
# 这三个只认 wa 来的（VeraHome 私有目录里的请求，webadmin.sh 的 wa_request 核对属主是 VeraHome），FIFO 来的不删。
ctl_ack() { # 名字 来源（fifo | wa）
    case "$1" in
        act.lock|lock.reset|usb.ask)
            [ "$2" = wa ] || { t "ctlack $1 refused: only VeraHome (wa) may acknowledge it"; return 0; }
            rm -f "$X/ctl/$1" ;;
        app|storage.notice|usb.gone|saver.listed|storage.result|optimize.result)
            rm -f "$X/ctl/$1" ;;
        notice.*|act.*)
            case "$1" in */*|*..*) ;; *) rm -f "$X/ctl/$1" ;; esac ;;
    esac
    return 0
}
# 调亮度（桌面面板的亮度条、管理网页、优化建议都走这里；port of 066674db）。自动亮度开着（powerd flAuto=1，Oasis 2 / 3 有光线传感器）
# 时 powerd 隔一会儿就按传感器把亮度改回去，看起来就是“调了没反应”。手动调了就是要手动：先把自动关掉。设完读回来，对不上就记一行。
status_patch() {
    [ -n "${X:-}" ] && [ -f "$X/ctl/status" ] || return 0
    _sp=$$; [ -r /proc/self/stat ] && read -r _sp _ < /proc/self/stat 2>/dev/null || true
    sed "s/^$1=.*/$1=$2/" "$X/ctl/status" > "$X/ctl/status.tmp.$_sp" 2>/dev/null && mv -f "$X/ctl/status.tmp.$_sp" "$X/ctl/status"
}
# audit r108 #5: cmd_listen is one thread; a lipc call that hangs (powerd busy right after wake / long power press) used to stop every command for good, so each call is bounded (vd_timeout 5).
light_set() {
    ls_p=com.lab126.powerd; ls_a=
    if [ -z "${W:-}" -o ! -f "$W/fl.auto_off" ] && [ "$(vd_timeout 5 lipc-get-prop $ls_p flAuto 2>/dev/null)" = 1 ]; then
        vd_timeout 5 lipc-set-prop -i $ls_p flAuto 0 2>/dev/null && ls_a=1 && t "light: auto brightness was on (powerd flAuto=1), turned it off for the manual level $1"
    fi
    [ -n "${W:-}" ] && touch "$W/fl.auto_off" 2>/dev/null || true
    if ! vd_timeout 5 lipc-set-prop -i $ls_p flIntensity "$1" >/dev/null 2>&1; then
        usleep 80000
        vd_timeout 5 lipc-set-prop -i $ls_p flIntensity "$1" >/dev/null 2>&1 || t "light $1: lipc-set-prop flIntensity failed"
    fi
    ls_got=$(vd_timeout 5 lipc-get-prop $ls_p flIntensity 2>/dev/null)
    if [ -n "$ls_got" ] && [ "$ls_got" != "$1" ]; then
        ls_raw=$(vd_timeout 5 lipc-get-prop $ls_p flRawIntensity 2>/dev/null)
        t "light $1: powerd reads back '$ls_got' (raw ${ls_raw:-?})"
    fi
    type status_patch >/dev/null 2>&1 && status_patch light "${ls_got:-$1}"
    [ -z "$ls_a" ] || status_write
    return 0
}
# 管理网页的请求（SSH、截屏、日志、占用、自动更新）：先校验来源再做，见 webadmin.sh
[ -f "$VD/boot/lib/webadmin.sh" ] && . "$VD/boot/lib/webadmin.sh"
# 每个应用的显示设置（前台应用 → 显示参数，三个宿主共用一份，见 appprof.sh）
[ -f "$VD/boot/lib/appprof.sh" ] && . "$VD/boot/lib/appprof.sh"

# 传书：把 Wi-Fi 上的端口转进 Android（slirp4netns 的 add_hostfwd）。只在传书开着的时候开；关了就撤掉。
fwd_off() {
    # slirp 模式下另外放行过的 Kindle 防火墙端口（fwd_on）
    if [ -f $W/fwd.ipt ]; then iptables -D INPUT -i "$(cut -d: -f2 $W/fwd.ipt)" -p tcp --dport "$(cut -d: -f1 $W/fwd.ipt)" -j ACCEPT 2>/dev/null; rm -f $W/fwd.ipt; fi
    rm -f $W/fwd.port
    [ -f $W/fwd.id ] || return 0
    case "$(cat $W/fwd.id)" in ipt:*)
        iptables -D INPUT -i "$(cut -d: -f3 $W/fwd.id)" -p tcp --dport "$(cut -d: -f2 $W/fwd.id)" -j ACCEPT 2>/dev/null
        rm -f $W/fwd.id; return 0 ;;
    esac
    $VD/bin/slirpctl $W/slirp.sock "{\"execute\":\"remove_hostfwd\",\"arguments\":{\"id\":$(cat $W/fwd.id)}}" >/dev/null 2>&1
    rm -f $W/fwd.id
}
fwd_on() {
    fwd_off
    upload_dir_fix 2>/dev/null     # 打开传书：暂存目录现在就要能写（common.sh）
    # 共用 Kindle 网络（chroot / hostnet：KT6 5.17、老机型）时没有 slirp，传书网页的端口就在 Kindle 自己的 wlan0 上，
    # 但 Kindle 的防火墙默认拦掉进来的连接：临时放行这一个端口（关传书时撤掉）。以前这里只记一句 "no slirp control"，
    # 传书网页打不开（用户诊断 连开了 5 次）。
    if [ "$(cat $W/mode 2>/dev/null)" = chroot ] || hostns; then
        fdev=$(sed -n 's/^iface=\([A-Za-z0-9_.-]*\)$/\1/p' $X/hostnet 2>/dev/null | head -1); [ -n "$fdev" ] || fdev=wlan0
        iptables -C INPUT -i $fdev -p tcp --dport $1 -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -i $fdev -p tcp --dport $1 -j ACCEPT 2>/dev/null
        if iptables -C INPUT -i $fdev -p tcp --dport $1 -j ACCEPT 2>/dev/null; then echo "ipt:$1:$fdev" > $W/fwd.id; echo "$1" > $W/fwd.port; t "fwd: port $1 open on the Kindle firewall ($fdev, host network)"
        else t "fwd: could not open port $1 on the Kindle firewall"; fi
        return 0
    fi
    [ -x $VD/bin/slirpctl ] && [ -S $W/slirp.sock ] || { t "fwd: no slirp control"; return 1; }
    r=$($VD/bin/slirpctl $W/slirp.sock "{\"execute\":\"add_hostfwd\",\"arguments\":{\"proto\":\"tcp\",\"host_addr\":\"0.0.0.0\",\"host_port\":$1,\"guest_addr\":\"$NET.15\",\"guest_port\":$1}}" 2>&1)
    id=$(echo "$r" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
    if [ -n "$id" ]; then echo $id > $W/fwd.id; echo "$1" > $W/fwd.port; t "fwd: port $1 open (id $id)"; else t "fwd failed: $r"; return 1; fi
    # slirp4netns 在 Kindle 这边监听 0.0.0.0:<端口>，但 Kindle 的防火墙（INPUT 默认 DROP，wlan0 只放行已建立的连接）
    # 把手机 / 电脑从局域网发来的新连接全丢掉：临时放行这一个端口，关传书 / 停 Android 时撤掉。
    fdev=$(type wifi_dev >/dev/null 2>&1 && wifi_dev); [ -n "$fdev" ] || fdev=wlan0
    iptables -C INPUT -i $fdev -p tcp --dport $1 -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -i $fdev -p tcp --dport $1 -j ACCEPT 2>/dev/null
    if iptables -C INPUT -i $fdev -p tcp --dport $1 -j ACCEPT 2>/dev/null; then echo "$1:$fdev" > $W/fwd.ipt; t "fwd: port $1 open on the Kindle firewall ($fdev)"
    else t "fwd: could not open port $1 on the Kindle firewall ($fdev)"; fi
}

# 旋转（docs/rotation.md）：0 <-> 180、90 <-> 270 逻辑尺寸不变，显示桥（ROT）和触摸前端（gestures 里的 ROTATE）当场切换；
# 横竖变化要让 Android 按新尺寸重新开机（do_restart）。触摸屏没经过 veradroid-input（PW5 goodix 竖屏直通）时也只能重启。
rotate_apply() {
    [ -f $W/rotate ] || return 0          # 显示桥还没起来（开机前）：下次启动自然按新设置
    rnew=$(rot_deg); rold=$(cat $W/rotate 2>/dev/null); [ -n "$rold" ] || rold=0
    [ "$rnew" = "$rold" ] && return 0
    if [ $((rnew % 180)) = $((rold % 180)) ] && [ -f $W/rotate.live ] && alive $W/input.pid && alive $W/epd.pid; then
        gestures_write
        epd_send ROT $rnew
        echo $rnew > $W/rotate
        [ -n "$PAGE_KEYS" ] && type page_keys_apply >/dev/null 2>&1 && page_keys_apply
        t "rotate $rold -> $rnew (live)"
    else
        t "rotate $rold -> $rnew: restarting Android with the new size"
        do_restart
    fi
}

# 保存诊断并上传。结果写到 $X/ctl/diag.upload.result（ok=0|1、id=服务器上的文件名、error=原因），桌面据此告诉用户。
# $1 = note：把桌面写好的 $X/ctl/feedback.txt 放进归档（feedback.txt）。内容只当数据拷贝，绝不解释；
# 最多 4000 字节；是符号链接就不要（ctl 目录别的应用也能写，不能让它借此把 root 才读得到的文件带出去）。
DIAG_URL=https://veradroid.wenjin.jp/api/diag/upload
diag_result() {
    printf '%s\n' "$@" > $X/ctl/diag.upload.tmp && chmod 644 $X/ctl/diag.upload.tmp 2>/dev/null && mv -f $X/ctl/diag.upload.tmp $X/ctl/diag.upload.result
    touch $X/ctl/diag.upload.done; chmod 644 $X/ctl/diag.upload.done 2>/dev/null
}
diag_upload() {
    rm -f $X/ctl/diag.upload.result
    fb=$X/home/feedback.txt
    [ -f "$fb" ] && [ ! -L "$fb" ] || fb=$X/ctl/feedback.txt
    note=
    if [ "$1" = note ]; then
        # 先拿走：诊断要跑一两分钟，这期间别的上传（桌面崩溃时自动触发的）不该把这段话带走
        if [ -f "$fb" ] && [ ! -L "$fb" ]; then note=$W/feedback.$$; head -c 4000 "$fb" > "$note" 2>/dev/null || note=; fi
        rm -f "$X/home/feedback.txt" "$X/ctl/feedback.txt"
        [ -n "$note" ] || { diag_result ok=0 "error=no feedback text"; return 1; }
    fi
    DIAG_LAST_DIR=
    diag_save
    d=${DIAG_LAST_DIR:-}
    if [ -z "$d" ] || [ ! -d "$d" ]; then
        d=$(ls -dt "$SYS/data/media/0/Diagnostics"/*/ 2>/dev/null | head -1)
        d=${d%/}
    fi
    [ -n "$d" ] && [ -d "$d" ] || { rm -f "$note"; diag_result ok=0 "error=diagnostics not saved"; return 1; }
    [ -n "$note" ] && { mv -f "$note" "$d/feedback.txt" 2>/dev/null || { cp "$note" "$d/feedback.txt"; rm -f "$note"; }; }
    tgz="${d%/*}/.${d##*/}.tgz"          # 放在诊断目录旁边（不在 $d 里：tar 不该把自己正在写的归档也打进去；也不放 tmpfs，几十 MB）
    rm -rf "$tgz" 2>/dev/null
    tar -czf "$tgz" -C "$d" . 2>/dev/null || { rm -rf "$tgz"; diag_result ok=0 "error=archive failed (disk full?)"; return 1; }
    [ -f "$tgz" ] && [ -s "$tgz" ] || { rm -rf "$tgz"; diag_result ok=0 "error=empty archive (disk full?)"; return 1; }
    sz=$(stat -c %s "$tgz" 2>/dev/null || echo 0)
    id=$(cat "$SYS/device-id" 2>/dev/null | tr -cd '0-9A-Za-z' | cut -c1-40)
    [ -n "$id" ] || id=unknown
    id=$(vd_diag_anon_id "$id")
    hwmodel=$(cat "$SYS/model" 2>/dev/null | tr -cd '0-9A-Za-z_.-' | cut -c1-32)
    ver=$(cat "$VD/build" 2>/dev/null || cat "$SYS/version" 2>/dev/null)   # build（0.4.x）优先；version 一直是 0.1.0
    ver=$(printf '%s' "$ver" | tr -cd '0-9A-Za-z_.-' | cut -c1-32)
    _co=; _dp=; _di=; _dd=
    _nc=/mnt/base-us/veradroid-mini/network.conf
    if [ -f "$_nc" ] && [ ! -L "$_nc" ]; then
        while IFS= read -r _l || [ -n "$_l" ]; do
            _l=$(printf '%s' "$_l" | tr -d '\r')
            case "$_l" in
                VD_PROXY=*) _v=$(printf '%s' "${_l#VD_PROXY=}" | sed 's/^[" ]*//; s/[" ]*$//'); case "$_v" in ''|*[!A-Za-z0-9._:/@-]*) ;; *) _dp=$_v ;; esac ;;
                VD_IP=*)    _v=$(printf '%s' "${_l#VD_IP=}"    | sed 's/^[" ]*//; s/[" ]*$//'); case "$_v" in ''|*[!0-9.]*) ;; *) _di=$_v ;; esac ;;
                VD_DNS=*)   _v=$(printf '%s' "${_l#VD_DNS=}"   | sed 's/^[" ]*//; s/[" ]*$//'); case "$_v" in ''|*[!0-9.,]*) ;; *) _dd=$_v ;; esac ;;
            esac
        done < "$_nc"
    fi
    [ -n "$_dp" ] && _co="$_co -x $_dp"
    [ -n "$_di" ] && _co="$_co --resolve veradroid.wenjin.jp:443:$_di --resolve veradroid.wenjin.jp:80:$_di"
    [ -n "$_dd" ] && _co="$_co --dns-servers $_dd"
    rc=0; r=; file=; _try=0; _insec=
    while [ $_try -lt 2 ]; do
        _try=$((_try + 1))
        rc=0
        r=$(curl $_co $_insec -sS --connect-timeout 20 --max-time 180 -H "Expect:" -w '\nhttp=%{http_code}' -F "device_id=$id" -F "model=$hwmodel" -F "version=$ver" -F "file=@$tgz" "$DIAG_URL" 2>&1) || rc=$?
        file=$(printf '%s' "$r" | sed -n 's/.*"file" *: *"\([A-Za-z0-9._-]\{1,80\}\)".*/\1/p' | head -1)
        [ -n "$file" ] && break
        if { [ "$rc" = 60 ] || [ "$rc" = 77 ]; } && [ -z "$_insec" ]; then
            t "diag upload: TLS CA verify failed (rc=$rc), retrying with -k"
            _insec=-k
            continue
        fi
        [ $_try -lt 2 ] && sleep 3
    done
    rm -f "$tgz"
    echo "$r" > "$d/upload-result.txt"
    if [ -n "$file" ]; then
        diag_result ok=1 "id=$file"; t "diag upload ok: $file (${sz}B${_insec:+, tls-fallback})"
    else
        # 原因只留普通字符（会显示在桌面上），最多 120 个
        e=$(printf '%s' "$r" | tr '\n' ' ' | tr -cd 'A-Za-z0-9 .:=,_/()-' | cut -c1-120)
        [ -n "$e" ] || e="curl rc=$rc"
        diag_result ok=0 "error=$e"; t "diag upload failed (rc=$rc, ${sz}B): $e"
    fi
}

# ---- 已保存的无线网络（Kindle 的 com.lab126.wifid 里存的配置）----
# 列表写到 $X/ctl/wifi.list：一行一个，第一个字符是 * 表示当前连着的，空格表示没连；后面是网络名。
# 只取网络名：profileData 里还有明文密码（psk），一个字也不能写出去。
# 读不到（没有 lipc-hash-prop、属性不存在、Wi-Fi 服务没起）就是空列表。
wifi_saved() {
    command -v lipc-hash-prop >/dev/null 2>&1 || return 0
    lipc-hash-prop -n com.lab126.wifid profileData 2>/dev/null | sed -n 's/^[[:space:]]*essid = "\(.*\)"[[:space:]]*$/\1/p' | grep -v '^$' | head -50
}
wifi_current() {
    command -v lipc-hash-prop >/dev/null 2>&1 || return 0
    if type wifi_state >/dev/null 2>&1 && [ "$(wifi_state 2>/dev/null)" = 0 ]; then return 0; fi
    if type net_host_up >/dev/null 2>&1 && ! net_host_up; then return 0; fi
    lipc-hash-prop -n com.lab126.wifid currentEssid 2>/dev/null | grep -q 'connected = "yes"' || return 0
    lipc-hash-prop -n com.lab126.wifid currentEssid 2>/dev/null | sed -n 's/^[[:space:]]*essid = "\(.*\)"[[:space:]]*$/\1/p' | head -1
}
wifi_cm() { lipc-get-prop -s com.lab126.wifid cmState 2>/dev/null; }
wifi_netid() { # 网络名 -> 已保存配置的 netid（没有就空）
    lipc-hash-prop -n com.lab126.wifid profileData 2>/dev/null | awk -v want="$1" '
        /^[[:space:]]*netid = \(/ { v = $0; sub(/.*\(/, "", v); sub(/\).*/, "", v); id = v }
        /^[[:space:]]*essid = "/ { v = $0; sub(/^[[:space:]]*essid = "/, "", v); sub(/"[[:space:]]*$/, "", v); if (v == want) { print id; exit } }'
}
wifi_list() {
    _wp=$$; read -r _wp _ < /proc/self/stat 2>/dev/null || true
    cur=$(wifi_current)
    wifi_saved | while IFS= read -r n; do
        if [ -n "$cur" ] && [ "$n" = "$cur" ]; then printf '*%s\n' "$n"; else printf ' %s\n' "$n"; fi
    done > "$X/ctl/wifi.list.tmp.$_wp"
    chmod 644 "$X/ctl/wifi.list.tmp.$_wp" 2>/dev/null
    mv -f "$X/ctl/wifi.list.tmp.$_wp" $X/ctl/wifi.list
}
wifi_scanlist() {
    lipc-hash-prop -n com.lab126.wifid scanList 2>/dev/null | awk '
        function out() { if (e != "" && !(e in seen)) { seen[e] = 1; printf "%s\t%s\t%s\t%s\t%s\n", (k == "yes" ? "y" : "n"), (s == "yes" ? "y" : "n"), g, m, e } e = ""; k = ""; s = ""; g = 0; m = "" }
        /^Hash Index/ { out() }
        /^[[:space:]]*essid = "/ { v = $0; sub(/^[[:space:]]*essid = "/, "", v); sub(/"[[:space:]]*$/, "", v); e = v }
        /^[[:space:]]*known = "/ { k = ($0 ~ /"yes"/) ? "yes" : "no" }
        /^[[:space:]]*secured = "/ { s = ($0 ~ /"yes"/) ? "yes" : "no" }
        /^[[:space:]]*signal = \(/ { v = $0; sub(/.*\(/, "", v); sub(/\).*/, "", v); g = v + 0 }
        /^[[:space:]]*key_mgmt = "/ { v = $0; sub(/^[[:space:]]*key_mgmt = "/, "", v); sub(/"[[:space:]]*$/, "", v); m = v }
        END { out() }' | sort -t "$(printf '\t')" -k3,3nr | awk -F '\t' '!($5 in s) { s[$5] = 1; print }' | head -40
}
wifi_scan() {
    rm -f $X/ctl/wifi.scan
    command -v lipc-hash-prop >/dev/null 2>&1 || { : > $X/ctl/wifi.scan; chmod 644 $X/ctl/wifi.scan 2>/dev/null; return 0; }
    _ws=$$; read -r _ws _ < /proc/self/stat 2>/dev/null || true
    [ "$(wifi_state)" = 1 ] || { wifi_scanlist > "$X/ctl/wifi.scan.tmp.$_ws"; chmod 644 "$X/ctl/wifi.scan.tmp.$_ws" 2>/dev/null; mv -f "$X/ctl/wifi.scan.tmp.$_ws" $X/ctl/wifi.scan; return 0; }
    lipc-set-prop com.lab126.wifid scan "" 2>/dev/null
    i=0
    while [ $i -lt 8 ]; do
        sleep 1; i=$((i + 1))
        [ "$(lipc-get-prop -s com.lab126.wifid scanState 2>/dev/null)" = idle ] && [ $i -ge 2 ] && break
    done
    wifi_scanlist > "$X/ctl/wifi.scan.tmp.$_ws"
    chmod 644 "$X/ctl/wifi.scan.tmp.$_ws" 2>/dev/null
    mv -f "$X/ctl/wifi.scan.tmp.$_ws" $X/ctl/wifi.scan
}
wifi_unhex() {
    case "$1" in ''|*[!0-9a-f]*) return 1 ;; esac
    [ $((${#1} % 2)) -eq 0 ] && [ ${#1} -le "${2:-64}" ] || return 1
    printf '%s' "$1" | sed 's/../&\n/g' | grep -qE '^(0[0-9a-f]|1[0-9a-f]|7f)$' && return 1
    printf '%b' "$(printf '%s' "$1" | sed 's/../\\x&/g')"
}
wifi_psk_put() { # 网络名十六进制 密码十六进制
    wifi_unhex "$1" >/dev/null || { echo "error=bad name"; return 0; }
    case "$2" in ''|*[!0-9a-f]*) echo "error=bad password"; return 0 ;; esac
    [ $((${#2} % 2)) -eq 0 ] && [ ${#2} -le 128 ] || { echo "error=bad password"; return 0; }
    ( umask 077; printf '%s\n%s\n' "$1" "$2" > $W/wifi.psk.tmp && mv -f $W/wifi.psk.tmp $W/wifi.psk ) && echo "ok=1" || echo "error=store"
}
wifi_result() { _wr=$$; read -r _wr _ < /proc/self/stat 2>/dev/null || true; printf '%s\n' "$@" > "$X/ctl/wifi.result.tmp.$_wr" && chmod 644 "$X/ctl/wifi.result.tmp.$_wr" 2>/dev/null && mv -f "$X/ctl/wifi.result.tmp.$_wr" $X/ctl/wifi.result; }
wifi_essid_any() { # currentEssid 里的网络名（不管 connected 字段）
    lipc-hash-prop -n com.lab126.wifid currentEssid 2>/dev/null | sed -n 's/^[[:space:]]*essid = "\(.*\)"[[:space:]]*$/\1/p' | head -1
}
wifi_connect() {
    rm -f $X/ctl/wifi.result
    hex=$1
    want=$(wifi_unhex "$hex") || { t "wificonnect: rejected (bad name)"; rm -f $W/wifi.psk; wifi_result ok=0 "error=bad name"; return 1; }
    psk=
    if [ -f $W/wifi.psk ]; then
        if [ "$(sed -n 1p $W/wifi.psk)" = "$hex" ] && [ $(( $(date +%s) - $(stat -c %Y $W/wifi.psk 2>/dev/null || echo 0) )) -lt 180 ]; then
            psk=$(wifi_unhex "$(sed -n 2p $W/wifi.psk)" 128) || psk=BAD
        fi
        rm -f $W/wifi.psk
    fi
    orig=$(wifi_current)
    if [ "$(wifi_state)" != 1 ]; then
        wifi_set 1
        i=0; while [ $i -lt 15 ] && [ "$(lipc-get-prop com.lab126.wifid enable 2>/dev/null)" != 1 ]; do sleep 1; i=$((i + 1)); done
        [ "$(wifi_state)" = 1 ] || { t "wificonnect: wifi did not come on"; wifi_result ok=0 "error=wifioff" "essid=$hex"; return 1; }
        i=0; while [ $i -lt 12 ]; do sleep 1; i=$((i + 1)); case "$(wifi_cm)" in CONNECTED|NA|DISCONNECTED|'') [ $i -ge 3 ] && break ;; esac; done
        orig=$(wifi_current)
    fi
    if [ -n "$orig" ] && [ "$orig" = "$want" ]; then wifi_result ok=1 "essid=$hex"; wifi_list; status_write; return 0; fi
    created=
    # 已经保存过、这次又带了密码：路由器改过密码，或者用户手动输入。以前新密码被直接丢掉，怎么输都说密码不对（12-28 走查）
    oldid=$(wifi_netid "$want")
    if [ -z "$oldid" ] || [ -n "$psk" ]; then
        case "$want" in *'"'*|*'\'*) t "wificonnect: name has quote/backslash"; rm -f $W/wifi.psk; wifi_result ok=0 "error=bad name" "essid=$hex"; return 1 ;; esac
        sec=$(wifi_scanlist | awk -F '\t' -v w="$want" '$5 == w { print $2; exit }')
        if [ "$psk" = BAD ]; then wifi_result ok=0 "error=badpsk" "essid=$hex"; return 1; fi
        if [ -n "$psk" ]; then
            plen=$(printf '%s' "$psk" | wc -c)
            case "$psk" in *'"'*|*'\'*) t "wificonnect: password has quote/backslash"; wifi_result ok=0 "error=badpsk" "essid=$hex"; return 1 ;; esac
            if [ "$plen" -lt 8 ] || [ "$plen" -gt 64 ]; then wifi_result ok=0 "error=badpsk" "essid=$hex"; return 1; fi
            if [ -n "$oldid" ]; then
                lipc-set-prop -i com.lab126.wifid deleteProfile "$oldid"
                i=0; while [ $i -lt 5 ] && [ -n "$(wifi_netid "$want")" ]; do sleep 1; i=$((i + 1)); done
            fi
            printf '{ essid = "%s", secured = "yes", psk = "%s", store_nw_user_pref = (0) }\n' "$want" "$psk" | lipc-hash-prop com.lab126.wifid createProfile >/dev/null 2>&1
        elif [ "$sec" = n ]; then
            printf '{ essid = "%s", secured = "no", store_nw_user_pref = (0) }\n' "$want" | lipc-hash-prop com.lab126.wifid createProfile >/dev/null 2>&1
        else
            t "wificonnect: new network needs a password"; wifi_result ok=0 "error=needpsk" "essid=$hex"; return 1
        fi
        psk=
        i=0; while [ $i -lt 8 ] && [ -z "$(wifi_netid "$want")" ]; do sleep 1; i=$((i + 1)); done
        [ -n "$(wifi_netid "$want")" ] || { t "wificonnect: createProfile failed"; wifi_result ok=0 "error=create" "essid=$hex"; return 1; }
        created=1
    fi
    if [ -z "$created" ] && ! grep -qxF "$hex" $SYS/wifi.hidden 2>/dev/null; then
        wifi_scan
        if [ -s $X/ctl/wifi.scan ] && ! awk -F '\t' -v w="$want" '$5 == w { f = 1 } END { exit !f }' $X/ctl/wifi.scan; then
            t "wificonnect: not in range"
            back=; [ -n "$orig" ] && back=$(printf '%s' "$orig" | od -An -tx1 | tr -d ' \n')
            wifi_result ok=0 "error=notfound" "essid=$hex" ${back:+"kept=$back"}
            wifi_list; status_write; return 1
        fi
    fi
    t "wificonnect: switching networks${created:+ (new profile)}"
    m0=$(wc -l < /var/log/messages 2>/dev/null || echo 0)
    lipc-set-prop com.lab126.wifid cmConnect "$want"
    i=0; ok=
    while [ $i -lt 40 ]; do
        sleep 1; i=$((i + 1))
        if [ "$(wifi_current)" = "$want" ] && [ "$(wifi_cm)" = CONNECTED ]; then ok=1; break; fi
        # KPW5（#950）：wifid 已经 conn-done，但上面的判断 40 秒都没成立，超时后又切回了原网络。退一步：
        # 系统日志里 cmConnect 之后出现了 conn-done，并且 currentEssid 里的名字就是要连的那个（不看 connected 字段）
        if [ $i -ge 3 ] && wifi_essid_any | grep -qxF -- "$want" \
            && tail -n +$((m0 + 1)) /var/log/messages 2>/dev/null | grep -q 'spectator:conn-done'; then ok=1; break; fi
        # 路由器明确说密码不对：不用等满 40 秒（前 6 秒不看，免得把上一个网络收尾的日志算进来）
        [ $i -ge 6 ] && tail -n +$((m0 + 1)) /var/log/messages 2>/dev/null | grep -qE 'WRONG_KEY|pre-shared key may be incorrect' && break
    done
    if [ -n "$ok" ]; then
        t "wificonnect: connected after ${i}s"
        # 新连上的网络不在搜索结果里 = 隐藏网络：记下来，以后连它不再先查搜索结果
        if [ -n "$created" ] && [ "${sec:-}" = "" ] && ! grep -qxF "$hex" $SYS/wifi.hidden 2>/dev/null; then echo "$hex" >> $SYS/wifi.hidden; fi
        wifi_result ok=1 "essid=$hex"
    else
        why=timeout
        tail -n +$((m0 + 1)) /var/log/messages 2>/dev/null | grep -qiE 'WRONG_KEY|auth_failures|4-Way Handshake|pre-shared key may be incorrect|reason=15|AuthFail' && why=auth
        [ "$why" = timeout ] && ! wifi_scanlist | awk -F '\t' -v w="$want" '$5 == w { f = 1 } END { exit !f }' && why=notfound
        t "wificonnect: failed ($why)"
        # 换过密码的旧网络只在密码确实不对时删；超时、不在附近就留着新密码
        if [ -n "$created" ] && { [ -z "$oldid" ] || [ "$why" = auth ]; }; then id=$(wifi_netid "$want"); [ -n "$id" ] && lipc-set-prop -i com.lab126.wifid deleteProfile "$id"; fi
        back=; key=kept
        if [ -n "$orig" ] && [ "$(wifi_current)" != "$orig" ]; then
            key=restored
            lipc-set-prop com.lab126.wifid cmConnect "$orig"
            i=0; while [ $i -lt 25 ]; do sleep 1; i=$((i + 1)); [ "$(wifi_current)" = "$orig" ] && [ "$(wifi_cm)" = CONNECTED ] && break; done
        fi
        [ -n "$orig" ] && [ "$(wifi_current)" = "$orig" ] && back=$(printf '%s' "$orig" | od -An -tx1 | tr -d ' \n')
        wifi_result ok=0 "error=$why" "essid=$hex" ${back:+"$key=$back"}
    fi
    wifi_list; status_write
}

# 下拉面板的“优化机器状态”（桌面发 optimize）：只做无害的事——整理内存碎片（不丢页缓存，避免驱逐预读热页）、报 zram 的用量和预编译队列；
# 有应用等着预编译又在充电时尝试触发；Wi-Fi 省电按自动规则恢复（WIFI_PS=off 是用户自己选的，不动；传书或下载中也不动）。
# 不杀 Kindle 的进程，不改任何用户设置。结果写 ctl/optimize.result（KEY=value），桌面据此写结果卡片。
opt_run() {
    r=$X/ctl/optimize.result
    _op=$$; read -r _op _ < /proc/self/stat 2>/dev/null || true
    b=$(awk '/^MemAvailable:/{a=$2} /^MemFree:/{f=$2} /^Buffers:/{u=$2} /^Cached:/{c=$2} END{print int((a ? a : f + u + c) / 1024)}' /proc/meminfo)
    sync
    [ -w /proc/sys/vm/compact_memory ] && echo 1 > /proc/sys/vm/compact_memory 2>/dev/null
    a=$(awk '/^MemAvailable:/{a=$2} /^MemFree:/{f=$2} /^Buffers:/{u=$2} /^Cached:/{c=$2} END{print int((a ? a : f + u + c) / 1024)}' /proc/meminfo)
    zo=; zc=
    if [ -r /sys/block/zram0/mm_stat ]; then set -- $(cat /sys/block/zram0/mm_stat); zo=$(( ${1:-0} / 1048576 )); zc=$(( ${2:-0} / 1048576 )); fi
    cp=0; [ -s $W/compile.queue ] && cp=$(wc -l < $W/compile.queue | tr -d ' ')
    ck=0
    if [ "$cp" -gt 0 ] && [ "$(lipc-get-prop com.lab126.powerd isCharging 2>/dev/null)" = 1 ] && type compile_kick >/dev/null 2>&1; then
        _ca=0; alive $W/compile.pid && _ca=1
        compile_kick
        usleep 200000 2>/dev/null || sleep 1
        if grep -q '^state=running$' $X/ctl/compile.status 2>/dev/null || { [ "$_ca" = 0 ] && alive $W/compile.pid && ! grep -q '^state=\(waiting\|paused\)$' $X/ctl/compile.status 2>/dev/null; }; then
            ck=1
        fi
    fi
    ps=
    if type wifi_ps_state >/dev/null 2>&1; then
        case "${WIFI_PS:-auto}" in
            off) ps=user-off ;;
            *) if [ -f $W/fwd.id ] || [ -f $W/wifi.busy ] || { type wifi_ps_active >/dev/null 2>&1 && wifi_ps_active; }; then
                   ps=busy
               else
                   type wifi_ps_restore >/dev/null 2>&1 && wifi_ps_restore
                   ps=$(wifi_ps_state)
               fi ;;
        esac
    fi
    { echo "before=$b"; echo "after=$a"; echo "zram_orig_mb=$zo"; echo "zram_compr_mb=$zc"
      echo "compile_pending=$cp"; echo "compile_kicked=$ck"; echo "wifips=$ps"; } > "$r.tmp.$_op" && chmod 644 "$r.tmp.$_op" 2>/dev/null && mv -f "$r.tmp.$_op" $r
    t "optimize: MemAvailable $b -> $a MB, zram ${zo:-?}/${zc:-?} MB, compile pending $cp (started $ck), wifi ps ${ps:-?}"
}
# 切后台瞬时主动瘦身：新前台接管后异步通知刚退到后台的第三方 App 释放 Bitmap/Skia 缓存（15 秒同包冷却防抖）
bg_trim_pkg() {
    [ "${BG_TRIM:-1}" = 0 ] && return 0
    _bt_prev=$1; _bt_new=$2
    [ -n "$_bt_prev" ] && [ "$_bt_prev" != "$_bt_new" ] || return 0
    case "$_bt_prev" in
        ''|*[!A-Za-z0-9._]*|home|com.veradroid.mini|com.veradroid.ime|android|com.android.systemui) return 0 ;;
    esac
    [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ] || [ -f "$W/idlefz" ] && return 0
    _bt_now=$(date +%s)
    mkdir -p "$W/bgtrim" 2>/dev/null
    _bt_last=$(cat "$W/bgtrim/$_bt_prev" 2>/dev/null)
    if numeric "$_bt_last" && [ $((_bt_now - _bt_last)) -lt "${BG_TRIM_COOLDOWN:-15}" ]; then
        return 0
    fi
    echo "$_bt_now" > "$W/bgtrim/$_bt_prev" 2>/dev/null || true
    type adb_sh >/dev/null 2>&1 || return 0
    (
        _bt_d=${BG_TRIM_DELAY:-1}
        [ "$_bt_d" -gt 0 ] 2>/dev/null && sleep "$_bt_d"
        [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ] || [ -f "$W/idlefz" ] && exit 0
        [ "$(cat "$W/appprof.pkg" 2>/dev/null)" = "$_bt_prev" ] && exit 0
        if type adb_sh_t >/dev/null 2>&1; then
            adb_sh_t 10 "am send-trim-memory $_bt_prev COMPLETE" >/dev/null 2>&1
        else
            adb_sh "am send-trim-memory $_bt_prev COMPLETE" >/dev/null 2>&1
        fi
    ) </dev/null >/dev/null 2>&1 3>&- &
}
# legacy 整包更新：后台脱离 cmd/watchdog 进程；优先直连主站 static/bootstrap-legacy.sh，仅在 network.conf 显式配置 VD_DIRECT 时先试直链；白名单解析 network.conf
do_fullupdate() {
    ( setsid sh -c 'm=$(cat /mnt/base-us/system/veradroid-mini/model 2>/dev/null || cat /mnt/base-us/veradroid-mini/model 2>/dev/null); case "$m" in ""|pw6) ;; *) export VD_MODEL="$m" VD_EXPERIMENTAL=1 ;; esac; case "$(uname -r)" in 3.*|4.1.*) export VD_EXPERIMENTAL=1 VD_EMUONLY_OK=1 ;; esac; [ "$(cat /mnt/base-us/veradroid-mini/tested 2>/dev/null)" = emulator-only ] && export VD_EMUONLY_OK=1; _ch=$(cat /mnt/base-us/veradroid-mini/channel 2>/dev/null | tr -d "\r\n"); [ -n "$_ch" ] || _ch=$(sed -n "s/^UPDATE_CHANNEL=//p" /mnt/base-us/system/veradroid-mini/settings.conf 2>/dev/null | tail -1 | tr -d "\r\n"); [ "$_ch" = beta ] && export VD_CHANNEL=beta; export VD_FROM_HOME=1; B=/tmp/vd-fullupdate-bootstrap.sh; cd /; U=/dev/shm/veradroid-mini/kfb/ctl/update.status; VD_PROXY=; VD_IP=; VD_DNS=; VD_DIRECT=; _nc=/mnt/base-us/veradroid-mini/network.conf; if [ -f "$_nc" ] && [ ! -L "$_nc" ]; then while IFS= read -r _l || [ -n "$_l" ]; do _l=$(printf "%s" "$_l" | tr -d "\r"); case "$_l" in VD_PROXY=*) _v=$(printf "%s" "${_l#VD_PROXY=}" | sed "s/^[\" ]*//; s/[\" ]*$//"); case "$_v" in ""|*[!A-Za-z0-9._:/@-]*) ;; *) VD_PROXY=$_v ;; esac ;; VD_IP=*) _v=$(printf "%s" "${_l#VD_IP=}" | sed "s/^[\" ]*//; s/[\" ]*$//"); case "$_v" in ""|*[!0-9.]*) ;; *) VD_IP=$_v ;; esac ;; VD_DNS=*) _v=$(printf "%s" "${_l#VD_DNS=}" | sed "s/^[\" ]*//; s/[\" ]*$//"); case "$_v" in ""|*[!0-9.,]*) ;; *) VD_DNS=$_v ;; esac ;; VD_DIRECT=*) _v=$(printf "%s" "${_l#VD_DIRECT=}" | sed "s/^[\" ]*//; s/[\" ]*$//"); case "$_v" in http://*|https://*) case "$_v" in *[!A-Za-z0-9._:/-]*) ;; *) VD_DIRECT=$_v ;; esac ;; esac ;; esac; done < "$_nc"; fi; CO=; [ -n "$VD_PROXY" ] && CO="$CO -x $VD_PROXY"; [ -n "$VD_IP" ] && CO="$CO --resolve veradroid.wenjin.jp:443:$VD_IP --resolve veradroid.wenjin.jp:80:$VD_IP"; [ -n "$VD_DNS" ] && CO="$CO --dns-servers $VD_DNS"; printf "state=checking\nstep=net\nlabel=正在连接更新服务器\nmode=manual\ntime=%s\n" "$(date +%s)" > $U.tmp && chmod 644 $U.tmp && mv -f $U.tmp $U; brc=1; if { [ -n "$VD_DIRECT" ] && curl $CO -fsSL --connect-timeout 8 --max-time 90 "${VD_DIRECT%/}/static/bootstrap-legacy.sh" -o "$B" && [ -s "$B" ] && sh -n "$B"; } || { curl $CO -fsSL --retry 3 --connect-timeout 20 --max-time 180 https://veradroid.wenjin.jp/static/bootstrap-legacy.sh -o "$B" && [ -s "$B" ] && sh -n "$B"; }; then sh "$B"; brc=$?; [ "$brc" = 0 ] || { grep -q "^state=error" $U 2>/dev/null || { printf "state=error\ncode=14\nlabel=更新没有装上\nline2=日志在 USB 里的 veradroid/logs/install-detail.log\ntime=%s\n" "$(date +%s)" > $U.tmp && chmod 644 $U.tmp && mv -f $U.tmp $U; }; }; else printf "state=error\ncode=13\nlabel=连不上 VeraDroid 服务器（下载安装器失败）\nline2=可能被墙或服务器在维护，不是机器的问题。可以在 存储与连接 → 网络诊断 里看看是哪一步不通。\ntime=%s\n" "$(date +%s)" > $U.tmp && chmod 644 $U.tmp && mv -f $U.tmp $U; fi; rm -f "$B"; if [ "$brc" = 0 ] && [ ! -f /mnt/base-us/veradroid-mini/state/install.incomplete ]; then i=0; while [ $i -lt 3 ]; do sleep 2; P=$(cat /dev/shm/veradroid-mini/pid 2>/dev/null); if [ -n "$P" ] && kill -0 "$P" 2>/dev/null; then break; fi; sh /mnt/base-us/veradroid-mini/boot/veradroid.sh home; i=$((i+1)); done; fi; exit "$brc"' > /tmp/veradroid-mini-fullupdate.log 2>&1; echo $? > /tmp/veradroid-mini-fullupdate.rc ) </dev/null >/dev/null 2>&1 3>&- &
}
# Pillar 5: One-tap safe cache clean for WeRead (image/http/okhttp/fresco/glide + code_cache).
# NEVER touches databases/, shared_prefs/, files/books*, or login tokens!
mini_clean_cache() {
    _mc_pkg=${SINGLE_APP:-com.tencent.weread.eink}
    case "$_mc_pkg" in ''|none|default|*[!A-Za-z0-9._]*) _mc_pkg=com.tencent.weread.eink ;; esac
    _mc_base="$SYS/data/data/$_mc_pkg"
    _mc_before=0
    _mc_after=0
    if [ -d "$_mc_base" ] && [ ! -L "$_mc_base" ]; then
        for _mc_d in "$_mc_base/cache/image_cache" "$_mc_base/cache/http_cache" \
                     "$_mc_base/cache"/okhttp* "$_mc_base/cache"/fresco* \
                     "$_mc_base/cache"/glide* "$_mc_base/code_cache"; do
            [ -d "$_mc_d" ] && [ ! -L "$_mc_d" ] || continue
            _mc_k=$(du -sk "$_mc_d" 2>/dev/null | awk '{print $1}')
            case "$_mc_k" in ''|*[!0-9]*) _mc_k=0 ;; esac
            _mc_before=$((_mc_before + _mc_k))
            find "$_mc_d" -type f ! -type l -exec rm -f {} + 2>/dev/null || true
            _mc_k2=$(du -sk "$_mc_d" 2>/dev/null | awk '{print $1}')
            case "$_mc_k2" in ''|*[!0-9]*) _mc_k2=0 ;; esac
            _mc_after=$((_mc_after + _mc_k2))
        done
    fi
    _mc_freed_kb=$((_mc_before - _mc_after))
    [ "$_mc_freed_kb" -gt 0 ] || _mc_freed_kb=0
    if [ "$_mc_freed_kb" -gt 0 ]; then
        _mc_freed_mb=$(( (_mc_freed_kb + 512) / 1024 ))
    else
        _mc_freed_mb=0
    fi
    _mc_p=$$; [ -r /proc/self/stat ] && read -r _mc_p _ < /proc/self/stat 2>/dev/null || true
    # #675：清完顺便看看系统盘有没有多占的能还给 Kindle（面板看到大于 0 才弹框问）。先写这个再写结果，面板读结果时它已经是新的
    if type st_back >/dev/null 2>&1; then
        _mc_b=$(st_back 2>/dev/null); _mc_b=${_mc_b%% *}; case "$_mc_b" in ''|*[!0-9]*) _mc_b=0 ;; esac
        printf '%s\n' "$_mc_b" > "$X/ctl/mini-back.tmp.$_mc_p" 2>/dev/null && chmod 644 "$X/ctl/mini-back.tmp.$_mc_p" 2>/dev/null \
            && mv -f "$X/ctl/mini-back.tmp.$_mc_p" "$X/ctl/mini-back" 2>/dev/null
    fi
    printf 'OK|%s\n' "$_mc_freed_mb" > "$X/ctl/mini-clean.result.tmp.$_mc_p" 2>/dev/null \
        && chmod 644 "$X/ctl/mini-clean.result.tmp.$_mc_p" 2>/dev/null \
        && mv -f "$X/ctl/mini-clean.result.tmp.$_mc_p" "$X/ctl/mini-clean.result" 2>/dev/null \
        || rm -f "$X/ctl/mini-clean.result.tmp.$_mc_p" 2>/dev/null
    type status_write >/dev/null 2>&1 && status_write >/dev/null 2>&1 || true
    t "[turbo] mini-clean-cache ($_mc_pkg): freed ${_mc_freed_mb}MB (${_mc_freed_kb}KB)"
    return 0
}
cmd_listen() {
    mkdir -p $X/ctl
    cmdfifo=$X/ctl/cmd
    # 已经是 FIFO 就沿用，不要先删再建：解冻时桌面马上会发命令（appdisp / status），删掉的那一瞬间
    # Java 的 FileOutputStream 会在原地建一个普通文件，mkfifo 随之失败（"File exists"），命令通道从此没了，
    # 返回 Kindle / 设置全都没反应（用户诊断：解冻后只能重启 Kindle）。不是 FIFO 就删掉重建，重试几次。
    i=0
    while [ ! -p $cmdfifo ] && [ $i -lt 20 ]; do
        rm -f $cmdfifo; mkfifo $cmdfifo 2>/dev/null; i=$((i + 1))
        [ -p $cmdfifo ] || usleep 100000
    done
    [ -p $cmdfifo ] || { t "cmd: cannot create $cmdfifo"; return 1; }
    chmod 622 $cmdfifo
    # 读写方式打开一次，一直留着：这样同时来的几条命令（比如“开传书”紧跟着“查状态”）不会因为读端反复开关而丢掉
    exec 3<>$cmdfifo
    trap 'exec 3>&- 3<&- 2>/dev/null; exit 0' TERM INT
    # The FIFO is 0666: any Android app can write to it. Commands with root-level effects (install / uninstall / fullupdate /
    # uninstallapp / diag-upload / feedback) only count when they carry this per-run secret, which only the wa request path
    # (webadmin.sh: request file in VeraHome's private dir, owner-checked) knows. Not exported; the only copy on disk is $W/cmd.tok (0600, host side only).
    CMD_TOK=$(tr -d '-' < /proc/sys/kernel/random/uuid 2>/dev/null)
    [ ${#CMD_TOK} -ge 16 ] || CMD_TOK=$(head -c 16 /dev/urandom 2>/dev/null | od -An -tx1 | tr -d ' \n')
    [ ${#CMD_TOK} -ge 16 ] || CMD_TOK=
    # Host-side senders (action.sh gestures, test harness) read the secret from here. $W is not bound into the container, so no app sees it.
    echo "thaw $(ls -ln "$VD/boot/veradroid.sh" "$VD/boot/lib" 2>/dev/null | cksum | cut -d' ' -f1)" > $W/cmd.caps 2>/dev/null   # 这个监听认 thaw（书库入口的快速恢复看它，老监听没有这个文件就走原路）
    if [ -n "$CMD_TOK" ]; then ( umask 077; printf '%s\n' "$CMD_TOK" > $W/cmd.tok.$$ ) 2>/dev/null && mv -f $W/cmd.tok.$$ $W/cmd.tok 2>/dev/null; chmod 600 $W/cmd.tok 2>/dev/null; else rm -f $W/cmd.tok; fi
    # #445：极速面板开启时异步预热缓存（warm.ok / fl.max / minipanel.touch），首次下拉 0ms 无 lipc 阻塞
    type native_panel_prewarm >/dev/null 2>&1 && native_panel_prewarm
    while :; do
        if ! read -r c a <&3; then
            usleep 300000
            if [ ! -p "$cmdfifo" ]; then
                rm -f "$cmdfifo" 2>/dev/null; mkfifo "$cmdfifo" 2>/dev/null && chmod 622 "$cmdfifo" 2>/dev/null
            fi
            [ -p "$cmdfifo" ] && exec 3<>$cmdfifo 2>/dev/null || true
            continue
        fi
        trusted=0
        if [ -n "$CMD_TOK" ] && [ "$c" = "$CMD_TOK" ]; then trusted=1; c=${a%% *}; case "$a" in *" "*) a=${a#* } ;; *) a= ;; esac; fi
        # media：只有 info（只读）谁都能问；set / cancel / dismiss 会改用户文件的位置，和上面一样只认 VeraHome 经 wa 发来的
        case "$c" in media) case "$a" in info) ;; *) [ $trusted = 1 ] || { t "cmd: 'media $a' refused from the FIFO (only VeraHome through wa may change it)"; continue; } ;; esac ;; esac
        case "$c" in install|uninstall|fullupdate|uninstallapp|diag-upload|feedback)
            [ $trusted = 1 ] || { t "cmd: '$c' refused from the FIFO (writable by every app; only VeraHome through wa may send it)"; continue; } ;;
        esac
        # audit r108 #3: the verbs below disturb or destroy the user's data (offline shrink of the system disk, cleanup, wipe the per-app
        # display settings, offline update, recompile, DNS): same secret as above. VeraHome sends them as wa "fifo" requests, the
        # Kindle-side scripts (action.sh, test harness) read the secret from $W/cmd.tok (host-only, not visible in the container).
        # Left open on purpose: exit / fg / status / light / warmth / poke ..., "storage info", and stop / restart: Android's own
        # android_reboot (small-patches.py) writes those two into the FIFO and cannot carry the secret.
        case "$c" in reclaim|appset|compile|dns|localupdate|storage|thaw)
            _need=1; [ "$c" = storage ] && case "$a" in info|"info "*) _need=0 ;; esac
            [ $trusted = 1 ] || [ $_need = 0 ] || { t "cmd: '$c' refused from the FIFO (writable by every app; needs the host secret)"; continue; } ;;
        esac
        case "$c" in
        thaw)    # 书库入口发现 Android 冻着（veradroid.sh 开头的快速路径，同完整版）：在这里接着恢复。本监听早就加载了全部库，fork 一个子 shell
                 # 直接调 vd_resume，省掉新起 sh 读库的那一段。子 shell 里关掉 FIFO（新监听由 start_helpers 再起）。
                 # APP 照 veradroid.sh 开头的规则（只有默认入口走这里；单应用模式下默认入口就是那个应用）
                 if [ -f $W/frozen ] && type vd_resume >/dev/null 2>&1; then
                     ( trap - TERM INT; exec 3>&- 3<&-; VD_SELF=$(sh -c 'echo $PPID'); VD_T0=; VD_THK=fast; case "$a" in [0-9]*.[0-9][0-9]) VD_T0=$a ;; esac; THAW_STAY=; settings_load
                       APP=$SYSTEM_APP; [ -n "${SINGLE_APP:-}" ] && [ "$SINGLE_APP" != none ] && APP=$SINGLE_APP
                       t "fast thaw: resuming from the command listener"
                       vd_resume
                       t "fast thaw: android was not frozen after all, starting the normal way"
                       cd / && exec setsid sh "$VD/boot/veradroid.sh" ) </dev/null >>$LOG 2>&1 &
                 else t "cmd: thaw ignored (android is not frozen)"; fi ;;
        exit)    # 锁屏编译中用户自己回 Kindle（锁屏上的按钮 / 手势）：记一条正常结束，下次进来照常锁屏接着编（compile.sh compile_lock_failed_before）
                 _ce_p=$(sed -n 's/^pkg=//p' "$X/ctl/compile.lockui" 2>/dev/null)
                 [ -n "$_ce_p" ] && t "compile: unlocked the screen after $_ce_p (user went back to Kindle, will continue next time)"
                 # 在子 shell 里做（同完整版）：do_exit 冻结完以 exit 0 收尾，以前直接在监听里调，监听跟着退出，冻结期间就没有监听了，
                 # 书库入口的快速恢复（thaw）用不上。冻结成功：监听留着等下次 thaw；停掉 Android 的分支（stop.sh）照旧连监听一起清掉。
                 # 监听自己的输出（继承自 veradroid.sh，是系统盘上的 $LOG）先挪开（反馈 #437，KPW5）：do_exit 在子 shell 里跑 stop.sh，
                 # 监听是它的祖先、stop.sh 不杀，开着 $LOG 系统盘就卸不掉（umount busy、loop1 留着），插 USB 时 volumd 卸不掉 /mnt/base-us，
                 # 只能强制重启。537c29ee 把 do_exit 挪进子 shell 以后才有：子 shell 里的 log_release 只挪了子 shell 自己的输出。
                 # 冻结返回（监听留着）以后再接回 $LOG。
                 cd / 2>/dev/null || true
                 exec >>/tmp/veradroid-mini-stop.log 2>&1
                 ( trap - TERM INT; do_exit ) </dev/null
                 [ -f $W/frozen ] || exit 0
                 ( : >>"$LOG" ) 2>/dev/null && exec >>"$LOG" 2>&1 ;;
        usbswitch) type usb_switch >/dev/null 2>&1 && usb_switch ;;   # 插线提示里点了“切换”：回到 Kindle 进 USB 传输（usb.sh）
        usbnoask)  type usb_noask >/dev/null 2>&1 && usb_noask ;;     # 插线提示里点了“不再询问”
        stop)    do_stop ;;
        quit_full)
                 t "quit_full requested (forcing full container stop)"
                 VD_FORCE_STOP=1 VD_STOP_REASON="panel: quit_full" do_stop ;;
        restart) do_restart ;;
        diag)    rm -f "$X/ctl/diag.res"; ( if type mini_diag_upload >/dev/null 2>&1; then mini_diag_upload; else diag_save; touch "$X/ctl/diag.done"; fi ) </dev/null >/dev/null 2>&1 3>&- & ;;
        mini-update) printf 'RUN|正在连接更新服务器...\n' > "$X/ctl/mini-update.result.tmp.$$" 2>/dev/null && chmod 644 "$X/ctl/mini-update.result.tmp.$$" 2>/dev/null && mv -f "$X/ctl/mini-update.result.tmp.$$" "$X/ctl/mini-update.result" 2>/dev/null || rm -f "$X/ctl/mini-update.result"; ( if type mini_update_run >/dev/null 2>&1; then mini_update_run; else printf '%s\n' "ERR|当前版本不支持在线更新" > "$X/ctl/mini-update.result.tmp.$$" && chmod 644 "$X/ctl/mini-update.result.tmp.$$" 2>/dev/null && mv -f "$X/ctl/mini-update.result.tmp.$$" "$X/ctl/mini-update.result"; fi ) </dev/null >/dev/null 2>&1 3>&- & ;;
        # #675：把系统盘多占的地方还给 Kindle（离线缩小，会重启 Android）。不收参数：谁都能写这个 FIFO，缩到多大由宿主自己算（st_back），没得还就什么都不做
        mini-give-back) _gb=$(st_back 2>/dev/null); _gb=${_gb#* }
                 if [ "${_gb:-0}" -gt 0 ] 2>/dev/null; then t "storage: giving the unused part of the system disk back to the kindle: shrinking to $_gb MB"; ( st_cmd resize "$_gb" ) 3>&- &
                 else t "storage: nothing to give back"; fi ;;
        mini-clean-cache) rm -f "$X/ctl/mini-clean.result"; ( mini_clean_cache ) </dev/null >/dev/null 2>&1 3>&- & ;;
        diag-upload) ( diag_upload ) 3>&- & ;;        # 保存诊断并把归档上传到服务器 data/diagnostics
        feedback)    ( diag_upload note ) 3>&- & ;;   # 同上，另把用户在“问题反馈”里写的话（ctl/feedback.txt）放进归档
        clear)   epd_send FULL ;;
        panelclean) panel_clean $a ;;
        appdpi)  type appdpi_apply >/dev/null 2>&1 && appdpi_apply ;;     # 面板关上：“显示大小”改过就重开微信读书（appprof.sh）     # 面板（MiniPanelActivity）开 / 关 / 变大小后的那一块：GC16 刷一次（#144）
        screenshot) ( shot_take ) </dev/null 3>&- & ;;
        fg)      type tm_fg_mark >/dev/null 2>&1 && tm_fg_mark "$a"     # 打开 / 切换应用的计时起点（common.sh，S9）
                 _fg_prev=$(cat $W/appprof.pkg 2>/dev/null)
                 type appprof_fg >/dev/null 2>&1 && appprof_fg "$a"
                 bg_trim_pkg "$_fg_prev" "$(cat $W/appprof.pkg 2>/dev/null)"
                 # 后台应用降优先级：ActivityManager 改完各进程的 adj 再看（bgnice.sh）
                 type bgnice_tick >/dev/null 2>&1 && ( sleep 2; bgnice_tick ) </dev/null >/dev/null 2>&1 3>&- & ;;       # 前台应用变了（VeraHome 的任务栈监听），见 appprof.sh
        appset)  type appprof_set >/dev/null 2>&1 && appprof_set "$a" ;;     # 存某个应用的显示设置：appset <pkg>|<spec>
        appdisp)
            # appdisp <pkg>|<KEY=value;...>   or appdisp home
            # 新桌面不再发 appdisp <pkg>|...（改发 fg）；"appdisp home" 和老桌面照旧能用
            _fg_prev=$(cat $W/appprof.pkg 2>/dev/null)
            if [ "$a" = home ] && type appprof_fg >/dev/null 2>&1; then appprof_fg home; bg_trim_pkg "$_fg_prev" "$(cat $W/appprof.pkg 2>/dev/null)"; continue; fi
            # 每个应用的显示参数单独放在 settings.app 里（settings_load 最后读它），只接受显示相关的键和数字值。
            # 以前是把原文追加进 settings.conf：那是 root 会 source 的文件，任何应用都能借这条命令在宿主上执行代码；
            # 而且每次切换应用都用旧副本盖掉 settings.conf，面板里刚改的设置会被还原。
            apkg=${a%%|*}; aspec=${a#*|}
            [ -f $SYS/settings.global ] && mv -f $SYS/settings.global $SYS/settings.conf    # 旧版留下的全局副本：恢复一次
            rm -f $SYS/settings.app
            # 0.23.28 及更早的桌面在打开微信读书时硬塞这一组参数（关翻页动画、刷新合并 25 ms）：用户没有给它单独设置过，
            # 却把全局的翻页动画和刷新合并关掉了（滑动时闪）。不认这组写死的值，按全局设置来。
            [ "$aspec" = "KFB_ANIM_MODE=0;KFB_SETTLE=25;KFB_MODE=0;KFB_CONTRAST=1.3" ] && aspec=
            if [ "$apkg" != home ] && [ -n "$aspec" ] && [ "$aspec" != "$a" ]; then
                printf '%s\n' "$aspec" | tr ';' '\n' | grep -E '^KFB_(CONTRAST|DITHER|FLASH|INVERT|LIGHTF|DARKEN|MODE|SETTLE|HOLD|SMOOTH|PACE|CLEAN|REAGL_MIN|SCROLLWFM|SCROLLDELAY|SCROLLSTYLE|ANIM_MODE|ANIM_DIR|ANIM_STEPS|ANIM_MIN)=[0-9.]{1,6}$' > $SYS/settings.app.tmp
                [ -s $SYS/settings.app.tmp ] && mv -f $SYS/settings.app.tmp $SYS/settings.app || rm -f $SYS/settings.app.tmp
            fi
            settings_load 2>/dev/null || true
            settings_publish
            epd_send ANIM $KFB_ANIM_MODE $KFB_ANIM_DIR $KFB_ANIM_STEPS $KFB_ANIM_MIN
            epd_send SET $KFB_CONTRAST $KFB_DITHER $KFB_FLASH $KFB_INVERT $KFB_MODE $KFB_SETTLE ${KFB_LIGHTF:-0} ${KFB_DARKEN:-0}
            epd_send HOLD ${KFB_HOLD:-70}
            type epd_send_smooth >/dev/null 2>&1 && epd_send_smooth   # legacy 的显示桥没有 PACE/CLEAN/REAGL 时不定义
            type epd_send_scroll >/dev/null 2>&1 && epd_send_scroll   # 触摸滚动（legacy settings.sh）
            echo "$apkg" > $W/appprof.pkg
            bg_trim_pkg "$_fg_prev" "$apkg"
            t "app display $apkg: $(cat $SYS/settings.app 2>/dev/null | tr '\n' ';')" ;;   # 文件不存在时 "< 文件 2>/dev/null" 的报错照样进日志（重定向从左往右）
        status)  ( status_write ) </dev/null >/dev/null 2>&1 3>&- & ;;
        wa)      type wa_request >/dev/null 2>&1 && wa_request "$a" ;;   # 管理网页：参数只是一个编号，真正的请求在 VeraHome 的私有目录里
        apply)   settings_apply ;;
        fontlist) type sysfont_list >/dev/null 2>&1 && ( sysfont_list ) </dev/null >/dev/null 2>&1 3>&- & ;;   # 面板“系统字体”的候选列表 → ctl/fonts（container.sh，#424）
        ctlack)  ctl_ack "$a" fifo ;;
        rotate)  # rotate 0|90|180|270
            case "$a" in 0|90|180|270)
                vd_conf_set $SYS/settings.conf KFB_ROTATE "$a" || t "settings: could not save KFB_ROTATE (disk full?), settings.conf left as it was"
                settings_load; settings_publish; rotate_apply ;;
            esac ;;
        invert)
            cur=$(sed -n 's/^KFB_INVERT=//p' $X/settings 2>/dev/null); [ "$cur" = 1 ] && n=0 || n=1
            # 极速面板“反色”按钮 / 手势（G_*_ACT=invert）都走这里；记一行，用户报“背景突然变黑”（#408）时分得清是不是点到了它
            t "invert: ${cur:-0} -> $n (invert command: native panel button or a gesture, fg $(cat $W/appprof.pkg 2>/dev/null))"
            echo "KFB_INVERT=$n" > $X/ctl/settings.new; settings_apply ;;
        light)   numeric "$a" && light_set "$a" && { [ "$a" = 0 ] && fl_off_sysfs; true; } ;;
        lightauto) case "$a" in 0|1) [ "$a" = 1 ] && rm -f $W/fl.auto_off; vd_timeout 5 lipc-set-prop -i com.lab126.powerd flAuto "$a" 2>/dev/null; status_write ;; esac ;;   # 自动调整亮度（有光线传感器的机型）
        warmth)  numeric "$a" && { vd_timeout 5 lipc-set-prop -i com.lab126.powerd currentAmberLevel "$a" >/dev/null 2>&1 || { usleep 80000; vd_timeout 5 lipc-set-prop -i com.lab126.powerd currentAmberLevel "$a" >/dev/null 2>&1; }; status_patch warmth "$a"; } ;;
        sleeptime) numeric "$a" && [ "$a" -ge 60 ] && vd_timeout 5 lipc-set-prop -i com.lab126.powerd screenSaverTimeout "$a" ;;
        sleepnow) vd_timeout 5 lipc-set-prop -i com.lab126.powerd powerButton 1 >/dev/null 2>&1 || vd_timeout 5 powerd_test -p >/dev/null 2>&1 ;;
        # 命令 FIFO 是 666（Android 里任何应用都能写）：端口要限在 1024–65535，否则一个应用就能让 Kindle 的防火墙放行 22 等宿主自己的端口
        fwd)     numeric "$a" && [ ${#a} -le 5 ] && [ "$a" -ge 1024 ] && [ "$a" -le 65535 ] && fwd_on "$a" ;;
        fwdoff)  fwd_off ;;
        fullupdate) do_fullupdate ;;
        uninstall) # 卸载 VeraDroid：交给 uninstall.sh（先拷到 tmpfs 再跑，因为它会删掉 $VD）。
            # 这里以前内联着旧流程：先 stop.sh（卸载 loop 系统盘）再 mv data/media，PW5 / KT5 / KT6 上 Android 里的书会被一起删掉。
            if [ -f "$VD/boot/uninstall.sh" ]; then
                if cp -f "$VD/boot/uninstall.sh" /tmp/vd-uninstall.sh && chmod 755 /tmp/vd-uninstall.sh; then
                    # “uninstall purge”（面板选“全部删除”）= 书库卸载入口的 VD_PURGE=1：微信读书的数据也删，不留 backup/media-keep
                    _un_purge=0; [ "$a" = purge ] && _un_purge=1
                    t "uninstall: requested from the panel (purge=$_un_purge)"
                    # 两次 fork：卸载脚本归 init 收养，不再是命令监听的子进程（它一开头要停掉 veradroid.sh 及其子进程，
                    # 以前就在监听进程底下原地 exec，会连自己一起停掉）；老固件没有 setsid 时不用它（以前直接失败，界面却说“正在卸载”）
                    if command -v setsid >/dev/null 2>&1; then
                        ( ( cd / && VD_PURGE=$_un_purge exec setsid sh /tmp/vd-uninstall.sh ) & ) </dev/null >/dev/null 2>&1 3>&-
                    else
                        ( ( cd / && trap '' HUP && VD_PURGE=$_un_purge exec sh /tmp/vd-uninstall.sh ) & ) </dev/null >/dev/null 2>&1 3>&-
                    fi
                else
                    t "uninstall: failed to copy uninstall.sh"
                fi
            else
                t "uninstall: $VD/boot/uninstall.sh missing, nothing done"
            fi ;;
        appdirs) # create/repair per-app download dirs (WeRead writes /sdcard/WeRead)
            case "$a" in ''|*[!A-Za-z0-9._]*) ;; *)
                tm_now; _tm_ad="$TM_NOW $a"   # 点图标打开（tm_fg_mark 据此算 open）；不 fork
                mkdir -p $SYS/data/media/0/WeRead $SYS/data/media/0/Download 2>/dev/null
                chmod 777 $SYS/data/media/0 $SYS/data/media/0/WeRead $SYS/data/media/0/Download 2>/dev/null
                mkdir -p "$SYS/data/media/0/Android/data/$a" 2>/dev/null
                chmod 777 "$SYS/data/media/0/Android/data/$a" 2>/dev/null
                app_files_dir_fix "$a"
                t "appdirs $a: WeRead/Android/data writable" ;;
            esac ;;
        uninstallapp) # 卸载普通应用：宿主 root 跑 pm uninstall，避免 deletePackage 需要 observer
            case "$a" in ''|*[!A-Za-z0-9._]*) ;; *)
                rm -f $X/ctl/uninst.$a
                ( type compile_hold >/dev/null 2>&1 && compile_hold
                  _pu=0
                  while [ $_pu -lt 10 ]; do
                      adb_sh "cmd package path android" >/dev/null 2>&1 && break
                      sleep 1; _pu=$((_pu + 1))
                  done
                  r=$(adb_sh "cmd package uninstall --user 0 $a" 2>&1 | tr '\n' ' ')
                  case "$r" in
                      *"Can't find service"*|*"Broken pipe"*|*"Timed out"*|*"DeadObjectException"*)
                          t "uninstallapp: $a transient error ($r), retrying in 2s"
                          sleep 2
                          r=$(adb_sh "cmd package uninstall --user 0 $a" 2>&1 | tr '\n' ' ') ;;
                  esac
                  case "$r" in
                      *Success*) ;;
                      *)
                          t "uninstallapp: $a --user 0 failed ($r), retrying without --user 0"
                          r2=$(adb_sh "cmd package uninstall $a" 2>&1 | tr '\n' ' ')
                          case "$r2" in
                              *"Can't find service"*|*"Broken pipe"*|*"Timed out"*|*"DeadObjectException"*)
                                  sleep 2
                                  r2=$(adb_sh "cmd package uninstall $a" 2>&1 | tr '\n' ' ') ;;
                          esac
                          case "$r2" in *Success*) r=$r2 ;; *) [ -n "$r2" ] && r=$r2 ;; esac ;;
                  esac
                  case "$r" in
                      *Success*)
                          case "$a" in com.tencent.weread*) weread_clean_ext_data ;; esac ;;
                  esac
                  type compile_release >/dev/null 2>&1 && compile_release
                  echo "$r" > $X/ctl/uninst.$a.tmp && chmod 644 $X/ctl/uninst.$a.tmp && mv -f $X/ctl/uninst.$a.tmp $X/ctl/uninst.$a ) 3>&- & ;;
            esac ;;
        install) # 传书网页 / 商店 / OTA 的 apk：root 身份 pm install；接受 .upload 或 /data/local/tmp 绝对路径
            case "$a" in
              # 第三种：VeraHome 自己的数据目录（共享存储写不进去时的退路，Transfer.tmpDir）
              /data/vd-stage/*|/data/local/tmp/*|/data/media/0/.upload/*|/data/data/com.veradroid.mini/files/upload/*|/data/user/0/com.veradroid.mini/files/upload/*) ipath=$a ;;
              ''|*[!A-Za-z0-9._]*) ipath= ;;
              *) ipath=/data/media/0/.upload/$a ;;
            esac
            case "$ipath" in *[!A-Za-z0-9._/-]*|*..*) ipath= ;; esac     # 路径会进 root 的命令行：只允许普通文件名字符
            if [ -n "$ipath" ]; then
                _hpath=$SYS$ipath
                case "$ipath" in
                    /data/user/0/com.veradroid.mini/files/upload/*|/data/data/com.veradroid.mini/files/upload/*)
                        _rel=${ipath#*/com.veradroid.mini/files/upload/}
                        for _cand in "$SYS/data/user/0/com.veradroid.mini/files/upload/$_rel" "$SYS/data/data/com.veradroid.mini/files/upload/$_rel"; do
                            if [ -f "$_cand" ] && [ ! -L "$_cand" ]; then _hpath=$_cand; break; fi
                        done ;;
                esac
                iname=${ipath##*/}
                case "$ipath" in /data/vd-stage/*) _stg=$SYS$ipath ;; *) _stg= ;; esac   # root-owned verified copy (wa_install): gone when this install ends
                rm -f $X/ctl/inst.$iname
                (
                  # 装的时候屏保不冻结 Android（sleep.sh 看 $W/installing，和 after_boot 同一个标记）：大应用在 512 MB 机型上
                  # 刚升级完要装十几分钟（系统自己的 dexopt 拿着安装锁），冻在中间会让安装卡住、PackageManager 被 Watchdog 杀
                  # 标记从检查安装包之前就写：以前等检查完才写，点了安装马上息屏时 Android 正好在这几秒里被冻住，亮屏才接着装
                  read -r ipid _ < /proc/self/stat; alive $W/installing || echo "$ipid" > $W/installing
                  upload_dir_fix 2>/dev/null; chmod 777 $SYS/data/local/tmp 2>/dev/null
                  if type wa_apkinst_status >/dev/null 2>&1; then wa_apkinst_status installing "$iname" "start=$(date +%s)"
                  elif type vp_kvw >/dev/null 2>&1; then vp_kvw $X/ctl/apkinst.status state=installing "name=$iname" "start=$(date +%s)"; fi
                  t "install: start $iname (ipath=$ipath)"
                  # 不是 APK、32 位库不全（apk_precheck / apk_abi_check，afterboot.sh）：不装，直接把原因给传书网页 / 商店
                  if type apk_precheck >/dev/null 2>&1 && bad=$(apk_precheck "$_hpath"); then
                      echo "$bad" > $X/ctl/inst.$iname.tmp && chmod 644 $X/ctl/inst.$iname.tmp && mv -f $X/ctl/inst.$iname.tmp $X/ctl/inst.$iname
                      if type wa_apkinst_status >/dev/null 2>&1; then wa_apkinst_status error "$iname" "result=$bad"
                      elif type vp_kvw >/dev/null 2>&1; then vp_kvw $X/ctl/apkinst.status state=error "name=$iname" "result=$bad"; fi
                      t "install: $iname refused before pm: $bad"
                      [ "$(cat $W/installing 2>/dev/null)" = "$ipid" ] && rm -f $W/installing
                      [ -n "$_stg" ] && rm -f "$_stg"
                      exit 0
                  fi
                  type compile_hold >/dev/null 2>&1 && compile_hold      # 后台编译拿着 PackageManager 的锁：先让开（compile.sh）
                  # pm/app_process crashes in libjavacore on this rootfs; cmd package
                  # shares PackageManager but initializes cleanly. It reads the APK
                  # from stdin with -S <size>.
                  sz=$(stat -c%s "$_hpath" 2>/dev/null)
                  _pi=0
                  while [ $_pi -lt 15 ]; do
                      adb_sh "cmd package path android" >/dev/null 2>&1 && break
                      sleep 1; _pi=$((_pi + 1))
                  done
                  r=$(adb_sh "cmd package install -r -d -g -S $sz < $ipath" 2>&1 | tr '\n' ' ')
                  case "$r" in
                      *"Unknown option"*"-g"*|*"Unknown argument"*"-g"*|*"Bad option"*"-g"*)
                          t "install: $iname retrying without -g"
                          r=$(adb_sh "cmd package install -r -d -S $sz < $ipath" 2>&1 | tr '\n' ' ') ;;
                  esac
                  case "$r" in
                      *"Can't find service"*|*"Broken pipe"*|*"Timed out"*|*"DeadObjectException"*|*INSTALL_PARSE_FAILED_NO_CERTIFICATES*)
                          t "install: $iname transient error ($r), retrying in 3s"
                          sleep 3
                          r=$(adb_sh "cmd package install -r -d -g -S $sz < $ipath" 2>&1 | tr '\n' ' ')
                          case "$r" in
                              *"Unknown option"*"-g"*|*"Unknown argument"*"-g"*|*"Bad option"*"-g"*)
                                  r=$(adb_sh "cmd package install -r -d -S $sz < $ipath" 2>&1 | tr '\n' ' ') ;;
                          esac ;;
                  esac
                  [ "$(cat $W/installing 2>/dev/null)" = "$ipid" ] && rm -f $W/installing
                  # 失败时把 PackageManager 的代码换成看得懂的原因放在前面（传书网页显示“安装失败：”加这一行）
                  case "$r" in *Success*) ;; *) type apk_fail_reason >/dev/null 2>&1 && r="$(apk_fail_reason "$r" "$_hpath")（$r）" ;; esac
                  # 有的阅读应用把自己也注册成桌面（稻壳阅读器）：装上以后按主页键会弹“选择主屏幕应用”。每次装完都把桌面固定回 VeraHome。
                  adb_sh 'cmd package set-home-activity com.veradroid.mini/.KioskActivity' >/dev/null 2>&1
                  echo "$r" > $X/ctl/inst.$iname.tmp && chmod 644 $X/ctl/inst.$iname.tmp && mv -f $X/ctl/inst.$iname.tmp $X/ctl/inst.$iname
                  [ -n "$_stg" ] && rm -f "$_stg"      # the verified copy is not needed any more (not at the end: compile_watch / shizuku_start can run long)
                  case "$r" in *Success*) ist=done ;; *) ist=error ;; esac
                  if type wa_apkinst_status >/dev/null 2>&1; then wa_apkinst_status "$ist" "$iname" "result=$r"
                  elif type vp_kvw >/dev/null 2>&1; then vp_kvw $X/ctl/apkinst.status "state=$ist" "name=$iname" "result=$r"; fi
                  # 失败时日志带上 PackageManager 的代码（以前只有一个 error，用户传来的诊断看不出为什么）。只写代码，不写应用名
                  _icode=; [ $ist = error ] && { _icode=$(printf '%s' "$r" | sed -n 's/.*\(INSTALL_[A-Z_]*\).*/\1/p' | head -n 1); [ -n "$_icode" ] || _icode="no code, ${#r} bytes of output"; }
                  t "install: done $iname -> $ist${_icode:+ ($_icode)}"
                  # 装好了：后台低优先级预编译（compile.sh；packages.list 变了，扫描会找到新装的包）
                  type compile_release >/dev/null 2>&1 && compile_release
                  case "$r" in *Success*)
                      _inst_d=$(ls -td "$SYS"/data/app/*-[0-9]* 2>/dev/null | head -n 1)
                      if [ -n "$_inst_d" ]; then
                          _inst_p=${_inst_d##*/}; _inst_p=${_inst_p%-*}
                          app_files_dir_fix "$_inst_p"
                          type slim_seed_aot >/dev/null 2>&1 && slim_seed_aot || true
                          type aot_fetch_pkg >/dev/null 2>&1 && aot_fetch_pkg "$_inst_p" >/dev/null 2>&1 || true
                      fi
                      type compile_watch >/dev/null 2>&1 && compile_watch
                      type shizuku_start >/dev/null 2>&1 && shizuku_start ;; esac
                  case "$r" in *Success*) type appslim_all >/dev/null 2>&1 && appslim_all install ;; esac ) 3>&- &
            fi ;;
        appslim) type appslim_cmd >/dev/null 2>&1 && ( appslim_cmd "$a" ) 3>&- & ;;   # appslim <包> | all | restore（appslim.sh，后台瘦身）
        saver)   type saver_cmd >/dev/null 2>&1 && ( saver_cmd "$a" ) </dev/null >/dev/null 2>&1 3>&- & ;;   # saver list | done（saver.sh）：屏保挑选页要看 veradroid/screensaver 里的图
        netdiag) # 桌面“网络诊断”（progress.sh 的 vp_netdiag），结果写 ctl/netdiag.status
            type vp_netdiag >/dev/null 2>&1 && ( vp_netdiag $X/ctl/netdiag.status ) </dev/null >/dev/null 2>&1 3>&- & ;;
        compile) type compile_cmd >/dev/null 2>&1 && ( compile_cmd "$a" ) </dev/null >/dev/null 2>&1 3>&- & ;;   # compile all | compile <包>（compile.sh）；进度 ctl/compile.status
        localupdate) # 离线更新文件夹（localupdate.sh）：check = 只看文件名，结果写 ctl/update.local；install = 校验并安装
            case "$a" in
                check) ( VD=$VD sh $VD/boot/lib/localupdate.sh check > $X/ctl/update.local.tmp 2>/dev/null; mv -f $X/ctl/update.local.tmp $X/ctl/update.local ) 3>&- & ;;
                install) cp $VD/boot/lib/localupdate.sh $W/localupdate.sh && ( cd / && setsid sh $W/localupdate.sh install --start ) </dev/null >/dev/null 2>&1 3>&- & ;;
            esac ;;
        reclaim) # 清理残留空间（boot/lib/reclaim.sh）：只清 VeraDroid 自己留下的没用的东西，不动书和备份。结果：ctl/reclaim.result（mb= free= time=）
            if [ -f "$VD/boot/lib/reclaim.sh" ]; then
                ( . "$VD/boot/lib/reclaim.sh"; vd_reclaim full >/dev/null 2>&1
                  { echo "mb=$VDR_FREED_MB"; echo "free=$(( $(vdr_free_kb) / 1024 ))"; echo "time=$(date +%s)"; } > "$X/ctl/reclaim.result.tmp" 2>/dev/null \
                      && mv -f "$X/ctl/reclaim.result.tmp" "$X/ctl/reclaim.result" ) 3>&- &
            else
                t "reclaim: $VD/boot/lib/reclaim.sh missing"
            fi ;;
        storage) # storage info | resize <MB> | auto on|off（storage.sh）。结果：ctl/storage、ctl/storage.result
            type st_cmd >/dev/null 2>&1 && case "$a" in
                info) ( st_cmd info ) 3>&- & ;;
                "resize "*) sa=${a#resize }; st_num "$sa" && ( st_cmd resize "$sa" ) 3>&- & ;;
                "auto on"|"auto off") st_cmd auto "${a#auto }" ;;
            esac ;;
        media)   type media_cmd >/dev/null 2>&1 && ( media_cmd "$a" ) 3>&- & ;;   # media info | set <目录> on|off | cancel <目录>|all | dismiss（media.sh；真正搬文件在下次启动 Android 之前）
        bt)      type bt_cmd >/dev/null 2>&1 && bt_cmd "$a" 3>&- ;;   # bt list|scan|enable|disable|bond|connect|disconnect|unbond|map|swap|bridge（bt.sh）
        optimize) ( opt_run ) 3>&- & ;;   # 面板的“优化机器状态”（opt_run）
        poke|dl.active) touch $W/dl.active 2>/dev/null; [ -f "$X/ctl/sleep" ] || [ -f "$W/saver_frozen" ] || vd_timeout 5 lipc-set-prop -i com.lab126.powerd touchScreenSaverTimeout 1 2>/dev/null ;;
        # status_write 放后台（和 status 命令一样）：它要问十几次 lipc，老机型上同步跑要几秒，这期间面板上紧接着点的设置（apply）
        # 都排在后面等着，用户看到的就是“改了要好几秒才生效”
        wifi)    case "$a" in
                     0) touch "$W/wifi.useroff" 2>/dev/null; rm -f "$W/wifi.sleepoff" "$W/wifi.idleoff"; wifi_set 0; ( status_write ) </dev/null >/dev/null 2>&1 3>&- & ;;
                     1) rm -f "$W/wifi.useroff"; wifi_set 1; ( status_write ) </dev/null >/dev/null 2>&1 3>&- & ;;
                 esac ;;
        weread_fetch)   # 提示页的“联网下载”
                 type weread_fetch >/dev/null 2>&1 && ( weread_fetch ) </dev/null >>"$LOG" 2>&1 3>&- & ;;
        rescan_apks)
                 type mini_rescan_apks >/dev/null 2>&1 && ( mini_rescan_apks ) </dev/null >>"$LOG" 2>&1 3>&- & ;;
        directboot)
            case "$a" in
                1) ( [ -f "$VD/boot/direct-boot/enable-direct-boot.sh" ] && VD="$VD" sh "$VD/boot/direct-boot/enable-direct-boot.sh" >>"$LOG" 2>&1 && t "directboot: enabled" >>"$LOG" 2>/dev/null; status_write ) </dev/null >/dev/null 2>&1 3>&- & ;;
                0) ( [ -f "$VD/boot/direct-boot/disable-direct-boot.sh" ] && VD="$VD" sh "$VD/boot/direct-boot/disable-direct-boot.sh" >>"$LOG" 2>&1 && t "directboot: disabled" >>"$LOG" 2>/dev/null; status_write ) </dev/null >/dev/null 2>&1 3>&- & ;;
            esac ;;
        wifilist)    ( wifi_list ) 3>&- & ;;
        wifiscan)    ( wifi_scan ) 3>&- & ;;
        wificonnect) ( wifi_connect "$a" ) 3>&- & ;;
        panel)   if type native_panel_enabled >/dev/null 2>&1 && native_panel_enabled; then
                     native_panel_open
                 else
                     android_panel_open
                 fi ;;
        full|fl_up|fl_down|fl_toggle|wm_up|wm_down|mode_fast|mode_clear|statusbar|wereadcover|nativepanel|panel_android)
                 type native_panel_cmd >/dev/null 2>&1 && native_panel_cmd "$c" "$a" ;;
        savertrans)
                 case "$a" in
                     0|1)
                         printf '%s\n' "$a" > "$SYS/saver-trans" 2>/dev/null
                         printf '%s\n' "$a" > "$X/saver-trans" 2>/dev/null && chmod 644 "$X/saver-trans" 2>/dev/null || true
                         vd_conf_set "$SYS/settings.conf" KFB_SAVER_TRANS "$a" 2>/dev/null || true
                         KFB_SAVER_TRANS="$a"
                         settings_publish
                         t "screensaver: transparent mode set to $a" ;;
                 esac ;;
        dns)     case "$a" in ali) a=aliyun ;; dnspod) a=tencent ;; esac
                 case "$a" in
                     auto|aliyun|tencent|google)
                         vd_conf_set $SYS/settings.conf DNS_MODE "$a" || t "settings: could not save DNS_MODE (disk full?), settings.conf left as it was"
                         settings_load; settings_publish; dns_apply ;;
                 esac ;;
        esac
    done
}
