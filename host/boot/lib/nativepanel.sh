# SPDX-License-Identifier: GPL-3.0-or-later
# Opt-in pure-C / FBInk native quick control panel & status bar (Wave 3).
# Default OFF (NATIVE_PANEL=0): zero impact unless explicitly enabled in
# mini-config.conf or $SYS/settings.conf AND $VD/bin/vdminipanel is installed.

native_panel_enabled() {
    _np_v=
    [ -r "$X/native-panel" ] && read -r _np_v < "$X/native-panel" 2>/dev/null
    [ -n "$_np_v" ] || { [ -r "$SYS/native-panel" ] && read -r _np_v < "$SYS/native-panel" 2>/dev/null; }
    [ -n "$_np_v" ] || _np_v=${NATIVE_PANEL:-${MINI_NATIVE_PANEL:-0}}
    [ "$_np_v" = 1 ] || return 1
    [ -x "$VD/bin/vdminipanel" ]
}

native_statusbar_enabled() {
    [ "${NATIVE_STATUSBAR:-0}" = 1 ] || return 1
    [ -x "$VD/bin/vdminipanel" ]
}

native_panel_touch() {
    # #445：优先命中缓存的虚拟触摸设备（仅用 shell 内建 read 校验 sysfs 名称，0 fork / 0 awk）。
    # 解冻或 veradroid-input 重启导致节点变动时，sysfs 名称校验失败，自动回退到 /proc/bus/input/devices 重查。
    _np_dev=
    if [ -r "$W/minipanel.touch" ]; then
        read -r _np_dev < "$W/minipanel.touch" 2>/dev/null || _np_dev=
        if [ -n "$_np_dev" ] && [ -c "$_np_dev" ]; then
            _np_tn=
            [ -r "/sys/class/input/${_np_dev##*/}/device/name" ] && read -r _np_tn < "/sys/class/input/${_np_dev##*/}/device/name" 2>/dev/null || true
            if [ "$_np_tn" = veradroid-touch ]; then
                printf '%s\n' "$_np_dev"
                return 0
            fi
        fi
        rm -f "$W/minipanel.touch" 2>/dev/null
    fi
    # ALWAYS query live /proc/bus/input/devices for virtual veradroid-touch FIRST
    # (so thaw / watchdog restarts never reuse a stale $KFB_TOUCH or collide with
    # veradroid-input's EVIOCGRAB on the physical touchscreen).
    # #773：这一行是 "H: Handlers=event2"，字段连着 "Handlers="，要用 match 取末尾（以前按整个字段比，永远对不上）。冷启动有
    # KFB_TOUCH 兜底看不出来；从 Kindle 回来时命令监听是新起的、没有这个变量，就退到 veradroid-input 占着的真触摸屏，
    # 占不到触摸，每次下拉都变成完整面板，直到下次冷启动。
    _np_dev=$(awk '/^N: Name=/{m=($0 ~ /"veradroid-touch"/)} m && /^H: Handlers=/{for(i=1;i<=NF;i++) if(match($i,/event[0-9]+$/)){print "/dev/input/" substr($i,RSTART); exit}}' "${NP_INPUT_DEVICES:-/proc/bus/input/devices}" 2>/dev/null)
    if [ -n "$_np_dev" ] && [ -c "$_np_dev" ]; then
        printf '%s\n' "$_np_dev" > "$W/minipanel.touch" 2>/dev/null || true
        printf '%s\n' "$_np_dev"
        return 0
    fi
    if [ -n "${KFB_TOUCH:-}" ] && [ -c "$KFB_TOUCH" ]; then
        printf '%s\n' "$KFB_TOUCH"
        return 0
    fi
    if type input_find >/dev/null 2>&1; then
        _np_dev=$(input_find 'fts_ts|ft[0-9]|focal|touch|pt_mt|cyttsp|zforce|goodix|elan|synaptics|atmel|cypress|himax|novatek|ilitek|ili2|chipone|st16|melfas|zinitix|sec_touchscreen|touchscreen')
        [ -n "$_np_dev" ] && [ -c "$_np_dev" ] && { printf '%s\n' "$_np_dev"; return 0; }
    fi
    return 1
}

# #385（KS2 横屏）：面板是 FBInk 按墨水屏本身的方向（竖）画的，可 veradroid-touch 在屏幕转过时报的是 Android 的逻辑坐标
# （横屏时 x / y 对调），以前按竖屏直接缩放，点哪都对不上。把当前实际的旋转（显示桥写的 $W/rotate，含 0<->180 自动旋转）
# 交给 vdminipanel，它把触摸转回面板坐标。只对虚拟触摸屏这样做：退回到原始触摸屏时坐标本来就是面板方向。0 度时不加参数（命令行同以前）。
native_panel_rot() { # $1 = touch device -> "--rotate N" or nothing
    _np_n=
    [ -r "/sys/class/input/${1##*/}/device/name" ] && read -r _np_n < "/sys/class/input/${1##*/}/device/name" 2>/dev/null || true
    [ "$_np_n" = veradroid-touch ] || return 0
    _np_r=
    [ -r "$W/rotate" ] && read -r _np_r < "$W/rotate" 2>/dev/null || true
    [ -n "$_np_r" ] || _np_r=${KFB_ROTATE:-0}
    case "$_np_r" in 90|180|270) echo "--rotate $_np_r" ;; esac
    return 0
}

# #490 + #445：纯 shell 解析 PANEL_LIGHT_STEP=1|2|3（0 fork，替代 sed | tail 管道），结果写入 _NP_LS
_native_panel_light_step_get() {
    _NP_LS=
    for _np_cf in "$X/settings" "$SYS/settings.conf"; do
        [ -r "$_np_cf" ] || continue
        while IFS= read -r _np_ln || [ -n "$_np_ln" ]; do
            case "$_np_ln" in
                PANEL_LIGHT_STEP=*) _NP_LS=${_np_ln#PANEL_LIGHT_STEP=} ;;
            esac
        done < "$_np_cf"
        [ -n "$_NP_LS" ] && break
    done
    [ -n "$_NP_LS" ] || _NP_LS=${PANEL_LIGHT_STEP:-2}
    case "$_NP_LS" in 1|2|3) ;; *) _NP_LS=2 ;; esac
    return 0
}

# #490：极速面板前光 / 暖光单次点击步进幅度（PANEL_LIGHT_STEP=1|2|3，默认 2，兼容老配置缺失/非法值）
native_panel_light_step() {
    _native_panel_light_step_get
    printf '%s\n' "$_NP_LS"
}

# #445：命令监听启动时异步预热极速面板缓存（暖光支持、触摸节点、最大亮度常量），
# 消除首次下拉时的同步 lipc-get-prop / awk 阻塞。
native_panel_prewarm() {
    native_panel_enabled || return 0
    (
        native_panel_touch >/dev/null 2>&1 || true
        native_panel_has_warm >/dev/null 2>&1 || true
        if [ ! -f "$W/fl.max" ] && command -v lipc-get-prop >/dev/null 2>&1; then
            _np_fm=$(vd_timeout 3 lipc-get-prop com.lab126.powerd flMaxIntensity 2>/dev/null)
            type numeric >/dev/null 2>&1 && numeric "$_np_fm" && printf '%s\n' "$_np_fm" > "$W/fl.max" 2>/dev/null || true
        fi
        if [ -r "$W/warm.ok" ]; then
            read -r _np_wk < "$W/warm.ok" 2>/dev/null || _np_wk=
            if [ "$_np_wk" = 1 ] && [ ! -f "$W/wm.max" ] && command -v lipc-get-prop >/dev/null 2>&1; then
                _np_wm=$(vd_timeout 3 lipc-get-prop com.lab126.powerd maxAmberLevel 2>/dev/null)
                type numeric >/dev/null 2>&1 && numeric "$_np_wm" && printf '%s\n' "$_np_wm" > "$W/wm.max" 2>/dev/null || true
            fi
        fi
    ) </dev/null >/dev/null 2>&1 3>&- &
    return 0
}

native_panel_open() {
    native_panel_enabled || return 1
    # 两条 panel 命令挨着处理（监听正忙时连拉两次）：面板在后台子进程里才写 minipanel.pid，第二条看不到它又起一个；第二个占不到
    # 触摸、退回完整面板，顺手把第一个的锁和 pid 文件删掉，第一个却还占着触摸约 30 秒（走查 12-24，B）。fork 之前先占位，
    # 子进程写好 pid、占好屏锁才撤；占位超过 5 秒当作残留。
    # 一定先看占位再看 pid：反过来的话，两次检查之间子进程写好 pid 撤掉占位，两边都看不到它，还是会起第二个。
    _np_up=; [ -r /proc/uptime ] && read -r _np_up _ < /proc/uptime 2>/dev/null || true; _np_up=${_np_up%%.*}
    if [ -f "$W/minipanel.starting" ]; then
        _np_st=; read -r _np_st < "$W/minipanel.starting" 2>/dev/null || true
        case "$_np_up$_np_st" in ''|*[!0-9]*) ;; *)
            if [ $((_np_up - _np_st)) -ge 0 ] && [ $((_np_up - _np_st)) -lt 5 ]; then
                type t >/dev/null 2>&1 && t "nativepanel: pull-down ignored, a panel is just starting"
                return 0
            fi ;;
        esac
    fi
    # Avoid overlapping panel instances if the user pulls down twice quickly.
    # Verify the pid still belongs to veradroid.sh / vdminipanel so a recycled pid never permanently blocks pull-down.
    if [ -f "$W/minipanel.pid" ]; then
        _np_pid=
        read -r _np_pid < "$W/minipanel.pid" 2>/dev/null || true
        case "$_np_pid" in ''|*[!0-9]*) _np_pid= ;; esac
        if [ -n "$_np_pid" ] && kill -0 "$_np_pid" 2>/dev/null; then
            _np_cmd=$(tr '\000' ' ' < "/proc/$_np_pid/cmdline" 2>/dev/null || true)
            # 空的 cmdline 是僵尸进程 / 内核线程（pid 被回收了），不算开着：以前这样的 pid 会让下拉从此没有反应
            case "$_np_cmd" in
                *veradroid.sh*|*vdminipanel*)
                    if [ -f "$X/ctl/sleep" ]; then
                        type t >/dev/null 2>&1 && t "nativepanel: pull-down ignored, the panel is already open (pid $_np_pid)"
                        return 0
                    fi
                    # 面板进程还在、占屏锁却没了：它已经被页面盖掉、用户看不见（#625）。结束它，下面照常开一个新的
                    type t >/dev/null 2>&1 && t "nativepanel: the open panel (pid $_np_pid) has lost its screen lock, closing it and opening a new one"
                    : > "$W/minipanel.lost"
                    native_panel_kill
                    # 等旧面板的子进程收完尾再往下走（它退出前会看 minipanel.lost、可能补一次整屏刷新）：不等的话它的收尾会和
                    # 新面板抢 ctl/sleep。最多等 2 秒，还没退就放弃这一次下拉
                    _np_w=0
                    while kill -0 "$_np_pid" 2>/dev/null && [ "$_np_w" -lt 20 ]; do
                        usleep 100000 2>/dev/null || sleep 1
                        _np_w=$((_np_w + 1))
                    done
                    if kill -0 "$_np_pid" 2>/dev/null; then
                        type t >/dev/null 2>&1 && t "nativepanel: the old panel is still closing, pull-down ignored"
                        return 0
                    fi ;;
            esac
        fi
        rm -f "$W/minipanel.pid"
    fi
    echo "${_np_up:-0}" > "$W/minipanel.starting" 2>/dev/null || true
    # #445：热路径直接从缓存读虚拟触摸节点（0 fork），未命中再走 native_panel_touch（保留单测 stub 兼容）
    _np_touch=
    _np_is_virt=0
    if [ -r "$W/minipanel.touch" ]; then
        read -r _np_touch < "$W/minipanel.touch" 2>/dev/null || _np_touch=
        if [ -n "$_np_touch" ] && [ -c "$_np_touch" ]; then
            _np_tn=
            [ -r "/sys/class/input/${_np_touch##*/}/device/name" ] && read -r _np_tn < "/sys/class/input/${_np_touch##*/}/device/name" 2>/dev/null || true
            if [ "$_np_tn" = veradroid-touch ]; then
                _np_is_virt=1
            else
                _np_touch=
            fi
        else
            _np_touch=
        fi
    fi
    [ -n "$_np_touch" ] || _np_touch=$(native_panel_touch) || _np_touch=""
    if [ -z "$_np_touch" ]; then
        rm -f "$W/minipanel.starting" 2>/dev/null
        type t >/dev/null 2>&1 && t "nativepanel: no touch device found, falling back to MiniPanelActivity"
        type android_panel_open >/dev/null 2>&1 && android_panel_open
        return 0
    fi
    _np_to=${NATIVE_PANEL_TIMEOUT:-15}
    case "$_np_to" in ''|*[!0-9]*) _np_to=15 ;; esac
    # #510：vdminipanel 内部把 --timeout 15 映射成 DEFAULT_TIMEOUT_SEC(30)，硬超时必须大于实际超时，避免用户停留或连续调光时被误杀
    _np_eff_to=$_np_to
    [ "$_np_eff_to" -eq 15 ] && _np_eff_to=30
    _np_hard_to=$((_np_eff_to + 15))
    (
        _np_me=$$
        [ -r /proc/self/stat ] && read -r _np_me _ < /proc/self/stat 2>/dev/null || true
        printf '%s\n' "$_np_me" > "$W/minipanel.pid"
        _np_had_sleep=0
        [ -f "$X/ctl/sleep" ] && _np_had_sleep=1
        _np_cleanup() {
            # 面板开着时按了电源键或点了返回 Kindle：屏保/冻结那边已经接管 ctl/sleep，不能删（否则显示桥把 Android 画到屏保或 Kindle 上）
            _np_sc=
            [ -r "$W/sleep.cur" ] && read -r _np_sc < "$W/sleep.cur" 2>/dev/null || true
            if [ "$_np_had_sleep" = 0 ] && [ "$_np_sc" != saver ] && [ ! -f "$W/saver_frozen" ] && [ ! -f "$W/saver_nofreeze" ] && [ ! -f "$W/frozen" ] && [ ! -d "$W/exiting" ]; then
                rm -f "$X/ctl/sleep" 2>/dev/null
            fi
            _np_mp=
            [ -r "$W/minipanel.pid" ] && read -r _np_mp < "$W/minipanel.pid" 2>/dev/null || true
            [ "$_np_mp" = "$_np_me" ] && rm -f "$W/minipanel.pid"
        }
        trap '_np_cleanup' EXIT
        rm -f "$W/minipanel.saver" "$W/minipanel.lost" "$W/minipanel.toandroid" 2>/dev/null     # 上一次留下的记号（面板当时其实已经不在了）
        # 面板程序在 $X/status 找 Wi-Fi 开关，宿主写的是 $X/ctl/status：找不到就只看网卡通没通，Wi-Fi 开着没连上时会显示“关”、点了也关不掉
        [ -e "$X/status" ] || ln -s ctl/status "$X/status" 2>/dev/null || true
        : > "$X/ctl/sleep" 2>/dev/null
        rm -f "$W/minipanel.starting" 2>/dev/null     # 锁建好才撤：早撤的话第二条命令看到“有 pid、没有锁”，会把刚开的面板当成丢了锁结束掉
        _np_t0=; [ -r /proc/uptime ] && read -r _np_t0 _ < /proc/uptime 2>/dev/null || true; _np_t0=${_np_t0%%.*}
        type t >/dev/null 2>&1 && t "nativepanel: open (touch $_np_touch, closes after ${_np_eff_to}s without a tap)"
        # 守着占屏锁（#625 KPW3：面板开了几秒就被微信读书的画面盖掉，之后下拉没有反应——面板进程其实还在、还占着触摸）。
        # 面板在屏上靠的是 ctl/sleep 挡住显示桥；面板还开着锁却没了，说明别处把它删了，显示桥已经把页面画回来。这时
        # 记一行（哪一秒、当时的休眠状态，诊断包里能看出是谁）并马上结束面板进程（KILL：不让它退出时把存的旧底图贴回去），
        # 触摸立刻还给微信读书，再下拉能重新开。息屏（minipanel.saver）和点“完整面板”（minipanel.toandroid）是正常交接，不算。
        (
            trap - EXIT
            _ng_i=0
            while [ "$_ng_i" -lt "$_np_hard_to" ]; do
                sleep 1; _ng_i=$((_ng_i + 1))
                _ng_p=; [ -r "$W/minipanel.pid" ] && read -r _ng_p < "$W/minipanel.pid" 2>/dev/null || true
                [ "$_ng_p" = "$_np_me" ] || exit 0
                [ -f "$X/ctl/sleep" ] && continue
                [ -f "$W/minipanel.saver" ] || [ -f "$W/minipanel.toandroid" ] && exit 0
                : > "$W/minipanel.lost"
                _ng_sc=; [ -r "$W/sleep.cur" ] && read -r _ng_sc < "$W/sleep.cur" 2>/dev/null || true
                type t >/dev/null 2>&1 && t "nativepanel: ctl/sleep was removed ${_ng_i}s after the panel opened (sleep.cur=${_ng_sc:-none} frozen=$([ -f "$W/frozen" ] && echo 1 || echo 0) saver_frozen=$([ -f "$W/saver_frozen" ] && echo 1 || echo 0) splash=$([ -f "$W/splash.on" ] && echo 1 || echo 0)): the page was drawn over the panel, closing the panel so it does not keep the touch"
                native_panel_kill
                exit 0
            done
        ) </dev/null >>"${LOG:-/dev/null}" 2>&1 3>&- &
        _np_rc=0
        # 有暖光（能读到 currentAmberLevel）的机型多一排“暖光 - / 暖光 +”（QQ 群：极速面板只能调亮度、不能调冷暖）
        _np_warm=; native_panel_has_warm && _np_warm=--warm
        if [ "$_np_is_virt" = 1 ]; then
            _np_r=
            [ -r "$W/rotate" ] && read -r _np_r < "$W/rotate" 2>/dev/null || true
            [ -n "$_np_r" ] || _np_r=${KFB_ROTATE:-0}
            case "$_np_r" in 90|180|270) _np_rot="--rotate $_np_r" ;; *) _np_rot= ;; esac
        else
            _np_rot=$(native_panel_rot "$_np_touch")
        fi
        _native_panel_light_step_get
        # 显式 export，避免老 BusyBox 1.28 ash 对函数前缀赋值的环境传递差异
        PANEL_LIGHT_STEP="$_NP_LS"; export PANEL_LIGHT_STEP
        _np_out="$W/minipanel.out.$_np_me"
        if type vd_timeout >/dev/null 2>&1; then
            vd_timeout "$_np_hard_to" "$VD/bin/vdminipanel" panel --touch "$_np_touch" --require-grab --cmd-fifo "$X/ctl/cmd" --timeout "$_np_to" $_np_warm $_np_rot >"$_np_out" 2>&1 || _np_rc=$?
        else
            "$VD/bin/vdminipanel" panel --touch "$_np_touch" --require-grab --cmd-fifo "$X/ctl/cmd" --timeout "$_np_to" $_np_warm $_np_rot >"$_np_out" 2>&1 || _np_rc=$?
        fi
        _np_msg=
        if [ -r "$_np_out" ]; then
            _np_msg=$(cat "$_np_out" 2>/dev/null)
            rm -f "$_np_out" 2>/dev/null
        fi
        _np_cleanup
        trap - EXIT
        _np_t1=; [ -r /proc/uptime ] && read -r _np_t1 _ < /proc/uptime 2>/dev/null || true; _np_t1=${_np_t1%%.*}
        case "$_np_t0$_np_t1" in ''|*[!0-9]*) _np_dur= ;; *) _np_dur=" after $((_np_t1 - _np_t0))s" ;; esac
        [ -n "$_np_msg" ] && type t >/dev/null 2>&1 && t "nativepanel: $_np_msg (rc=$_np_rc)$_np_dur"
        if [ -f "$W/minipanel.lost" ]; then
            # 占屏锁被别处删了、上面的守护把面板结束了：页面已经画回来，不退回完整面板；补一次整屏刷新把面板的残影清掉
            rm -f "$W/minipanel.lost"
            type t >/dev/null 2>&1 && t "nativepanel: closed because its screen lock was lost (rc=$_np_rc)$_np_dur"
            if [ ! -f "$X/ctl/sleep" ] && [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] && type epd_send >/dev/null 2>&1; then
                epd_send FULL >/dev/null 2>&1 || true
            fi
        elif [ -f "$W/minipanel.saver" ]; then
            # 息屏时被 sleep_np_close 关掉的：不退回完整面板、不补全刷（屏幕这时归屏保）
            rm -f "$W/minipanel.saver"
            type t >/dev/null 2>&1 && t "nativepanel: closed for the screensaver (rc=$_np_rc)"
        elif [ "$_np_rc" != 0 ] && case "$_np_msg" in *EVIOCGRAB*) [ -n "$(pidof vdminipanel 2>/dev/null)" ] ;; *) false ;; esac; then
            # 占不到触摸是因为另一个面板正开着：什么都不做。退回完整面板会把那个面板的锁删掉（走查 12-24，B）
            type t >/dev/null 2>&1 && t "nativepanel: another panel holds the touch, not falling back (rc=$_np_rc)"
        elif [ "$_np_rc" != 0 ]; then
            # Grab, fb open, or timeout failed: fall back immediately to Android panel so user is never trapped!
            type t >/dev/null 2>&1 && [ -z "$_np_msg" ] && t "nativepanel: vdminipanel exited rc=$_np_rc, falling back to MiniPanelActivity"
            type android_panel_open >/dev/null 2>&1 && android_panel_open
        else
            # #510：点了“完整面板”（panel_android）时 MiniPanelActivity 正在拉起并用 panelclean 局部清刷，
            # 不额外补发 FULL 避免打断完整面板绘制
            case "$_np_msg" in
                *"cmd=panel_android"*) ;;
                *)
                    if [ ! -f "$X/ctl/sleep" ] && [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] && type epd_send >/dev/null 2>&1; then
                        # Trigger a clean full refresh after the 0ms native panel closes so zero ghosting remains on the reading page
                        epd_send FULL >/dev/null 2>&1 || true
                    fi ;;
            esac
        fi
    ) </dev/null >>"${LOG:-/dev/null}" 2>&1 3>&- &
    return 0
}

# 结束交互面板进程（KILL：不恢复它存的底图）。只动 "vdminipanel panel ..."，画封面 / 状态栏的不碰
native_panel_kill() {
    _nk_l=$(pidof vdminipanel 2>/dev/null) || _nk_l=
    [ -n "$_nk_l" ] || _nk_l=$(ps 2>/dev/null | awk '/[v]dminipanel panel /{print $1}')    # 没有 pidof 的固件
    for _nk_p in $_nk_l; do
        case "$_nk_p" in ''|*[!0-9]*) continue ;; esac
        _nk_c=$(tr '\000' ' ' < "/proc/$_nk_p/cmdline" 2>/dev/null || true)
        case "$_nk_c" in *"vdminipanel panel "*) kill -KILL "$_nk_p" 2>/dev/null ;; esac
    done
    return 0
}

native_statusbar_draw() {
    [ -x "$VD/bin/vdminipanel" ] || return 0
    ( "$VD/bin/vdminipanel" statusbar ) </dev/null >/dev/null 2>&1 3>&- &
    return 0
}

# 这台有没有可调的暖光：机型文件里的 HAS_WARMTH 不全（PW3 / PW4 / KV 都没写，默认算有），直接问 powerd，结果记一次
native_panel_has_warm() {
    [ "${HAS_WARMTH:-1}" = 0 ] && return 1
    if [ ! -f "$W/warm.ok" ]; then
        _np_w=$(vd_timeout 3 lipc-get-prop com.lab126.powerd currentAmberLevel 2>/dev/null)
        if numeric "$_np_w"; then echo 1 > "$W/warm.ok"; else echo 0 > "$W/warm.ok"; fi
    fi
    _np_wk=
    read -r _np_wk < "$W/warm.ok" 2>/dev/null || true
    [ "$_np_wk" = 1 ]
}
native_panel_wm_step() { # $1 = +2 or -2
    _np_p=com.lab126.powerd
    _np_cur=$(vd_timeout 5 lipc-get-prop "$_np_p" currentAmberLevel 2>/dev/null)
    numeric "$_np_cur" || return 0
    _np_max=
    [ -r "$W/wm.max" ] && read -r _np_max < "$W/wm.max" 2>/dev/null || true
    if ! numeric "$_np_max"; then
        _np_max=$(vd_timeout 5 lipc-get-prop "$_np_p" maxAmberLevel 2>/dev/null)
        numeric "$_np_max" || _np_max=$(vd_timeout 5 lipc-get-prop "$_np_p" flMaxIntensity 2>/dev/null)
        numeric "$_np_max" && printf '%s\n' "$_np_max" > "$W/wm.max" 2>/dev/null || _np_max=24
    fi
    _np_n=$((_np_cur + $1))
    [ "$_np_n" -lt 0 ] && _np_n=0
    [ "$_np_n" -gt "$_np_max" ] && _np_n=$_np_max
    vd_timeout 5 lipc-set-prop -i "$_np_p" currentAmberLevel "$_np_n" >/dev/null 2>&1
    type t >/dev/null 2>&1 && t "nativepanel: warmth $_np_cur -> $_np_n"
    return 0
}
native_panel_fl_step() { # $1 = +2 or -2
    _np_p=com.lab126.powerd
    _np_cur=$(vd_timeout 5 lipc-get-prop "$_np_p" flIntensity 2>/dev/null)
    numeric "$_np_cur" || return 0
    _np_max=
    [ -r "$W/fl.max" ] && read -r _np_max < "$W/fl.max" 2>/dev/null || true
    if ! numeric "$_np_max"; then
        _np_max=$(vd_timeout 5 lipc-get-prop "$_np_p" flMaxIntensity 2>/dev/null)
        numeric "$_np_max" && printf '%s\n' "$_np_max" > "$W/fl.max" 2>/dev/null || _np_max=24
    fi
    _np_n=$((_np_cur + $1))
    [ "$_np_n" -lt 0 ] && _np_n=0
    [ "$_np_n" -gt "$_np_max" ] && _np_n=$_np_max
    if type light_set >/dev/null 2>&1; then
        light_set "$_np_n"
        [ "$_np_n" = 0 ] && type fl_off_sysfs >/dev/null 2>&1 && fl_off_sysfs
    else
        vd_timeout 5 lipc-set-prop -i "$_np_p" flIntensity "$_np_n" >/dev/null 2>&1
    fi
    return 0
}

# 一键开关背光（#191 #193，代替极速面板里容易误触的“返回 Kindle”）：亮着就记下当前亮度再关掉，关着就恢复记下的亮度
native_panel_fl_toggle() {
    _np_p=com.lab126.powerd
    _np_cur=$(vd_timeout 5 lipc-get-prop "$_np_p" flIntensity 2>/dev/null)
    numeric "$_np_cur" || return 0
    if [ "$_np_cur" -gt 0 ]; then
        echo "$_np_cur" > "$SYS/fl.last" 2>/dev/null
        _np_n=0
    else
        _np_n=
        [ -r "$SYS/fl.last" ] && read -r _np_n < "$SYS/fl.last" 2>/dev/null || true
        numeric "$_np_n" && [ "$_np_n" -gt 0 ] || _np_n=8
    fi
    if type light_set >/dev/null 2>&1; then
        light_set "$_np_n"
        [ "$_np_n" = 0 ] && type fl_off_sysfs >/dev/null 2>&1 && fl_off_sysfs
    else
        vd_timeout 5 lipc-set-prop -i "$_np_p" flIntensity "$_np_n" >/dev/null 2>&1
    fi
    type t >/dev/null 2>&1 && t "nativepanel: light toggle $_np_cur -> $_np_n"
    return 0
}

native_panel_mode_apply() { # $1 = fast | clear
    # 只写 KFB_SMOOTH：档位自己会展开 MODE/HOLD/SETTLE（smooth_apply）。以前顺手写的 KFB_MODE/HOLD/SETTLE 原值留在
    # settings.conf 里，之后切回“自定义”会带着这组旧值。
    if [ "$1" = fast ]; then _np_sm=4; else _np_sm=3; fi
    printf 'KFB_SMOOTH=%s\n' "$_np_sm" > "$X/ctl/settings.new"
    type settings_apply >/dev/null 2>&1 && settings_apply
    # Wave 33（2群 黯淡星）：Mini 前台固定是微信读书，它的内置档位（appprofiles.conf: KFB_SMOOTH=2）在 settings_load
    # 里盖住全局值，面板只改全局 = 用户看不到任何变化。前台应用自己带了刷新档位 / 刷新方式时，把这一档存成该应用的
    # 用户设置（appset，保留它其余的键），appprof_set 会立即对前台重新生效。
    _np_pkg=
    [ -r "$W/appprof.pkg" ] && read -r _np_pkg < "$W/appprof.pkg" 2>/dev/null || true
    if [ -n "$_np_pkg" ] && [ "$_np_pkg" != home ] && type appprof_spec >/dev/null 2>&1 && type appprof_set >/dev/null 2>&1; then
        _np_spec=$(appprof_spec "$_np_pkg")
        case ";$_np_spec;" in
            *";KFB_SMOOTH="*|*";KFB_MODE="*)
                _np_rest=$(printf '%s\n' "$_np_spec" | tr ';' '\n' | grep -v '^KFB_SMOOTH=\|^KFB_MODE=\|^KFB_HOLD=\|^KFB_SETTLE=\|^$' | tr '\n' ';')
                appprof_set "$_np_pkg|${_np_rest}KFB_SMOOTH=$_np_sm"
                type t >/dev/null 2>&1 && t "nativepanel: mode $1 -> $_np_pkg KFB_SMOOTH=$_np_sm" ;;
        esac
    fi
    type settings_publish >/dev/null 2>&1 && settings_publish
    return 0
}

native_panel_cmd() { # $1 = command from vdminipanel FIFO, $2 = optional arg
    case "$1" in
        full)        type epd_send >/dev/null 2>&1 && epd_send FULL ;;
        fl_up)       native_panel_fl_step "$(native_panel_light_step)" ;;
        fl_down)     native_panel_fl_step "-$(native_panel_light_step)" ;;
        fl_toggle)   native_panel_fl_toggle ;;
        wm_up)       native_panel_wm_step "$(native_panel_light_step)" ;;
        wm_down)     native_panel_wm_step "-$(native_panel_light_step)" ;;
        mode_fast)   native_panel_mode_apply fast ;;
        mode_clear)  native_panel_mode_apply clear ;;
        statusbar)   native_statusbar_draw ;;
        wereadcover)
            case "$2" in 0|1)
                printf '%s\n' "$2" > "$SYS/weread-cover" 2>/dev/null
                printf '%s\n' "$2" > "$X/weread-cover" 2>/dev/null && chmod 644 "$X/weread-cover" 2>/dev/null || true ;;
            esac ;;
        nativepanel)
            case "$2" in 0|1)
                printf '%s\n' "$2" > "$SYS/native-panel" 2>/dev/null
                printf '%s\n' "$2" > "$X/native-panel" 2>/dev/null && chmod 644 "$X/native-panel" 2>/dev/null || true
                type vd_conf_set >/dev/null 2>&1 && vd_conf_set "$SYS/settings.conf" NATIVE_PANEL "$2" 2>/dev/null || true
                NATIVE_PANEL="$2"
                type t >/dev/null 2>&1 && t "nativepanel: set to $2" ;;
            esac ;;
        panel_android)
            # #510：vdminipanel 在写完 panel_android 后才退出进程，此时 native_panel_open 的 _np_cleanup 可能还没删 $X/ctl/sleep。
            # 非冻结/屏保/退出态下立刻清掉 $X/ctl/sleep，确保显示桥放行 MiniPanelActivity，并给慢机（KPW3）即时提示。
            _np_sc=
            [ -r "$W/sleep.cur" ] && read -r _np_sc < "$W/sleep.cur" 2>/dev/null || true
            if [ "$_np_sc" != saver ] && [ ! -f "$W/saver_frozen" ] && [ ! -f "$W/saver_nofreeze" ] && [ ! -f "$W/frozen" ] && [ ! -d "$W/exiting" ]; then
                : > "$W/minipanel.toandroid" 2>/dev/null     # 给 native_panel_open 里守锁的那一段看：这次删锁是交接给完整面板
                rm -f "$X/ctl/sleep" 2>/dev/null
                type epd_send >/dev/null 2>&1 && epd_send "BADGE 2500 t panel PANEL|正在打开完整面板" >/dev/null 2>&1 || true
            fi
            type t >/dev/null 2>&1 && t "nativepanel: opening full panel (panel_android)"
            # 原生面板上的「完整面板」：只打开这一次完整面板。以前顺手把极速面板永久关掉（写 NATIVE_PANEL=0），按钮名上看不出来，
            # 用户以为是“这次看完整面板”（2026-12-07 审计）。要长期改用完整面板，完整面板里有「极速面板(0ms)：开 / 关」开关
            type android_panel_open >/dev/null 2>&1 && android_panel_open ;;
    esac
    return 0
}
