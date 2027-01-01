# SPDX-License-Identifier: GPL-3.0-or-later
# 容器：unshare 出 mount / UTS / IPC / net / PID 命名空间，在新命名空间里把 $R 变成根（pivot_root）并执行 /init。
# 实测见 docs/survey-analysis-pw6.md 第 9.2 节。net 命名空间里默认只有 lo（网络由 slirp4netns 另行接入，尚未实现）。

# 触摸屏（fts_ts）、翻页键（kindle-input-pt）的事件节点；名字认不出来就按多点触摸的 ABS 位图找
input_find() {   # $1 = 设备名（正则）
    awk -v pat="$1" '/^N: Name=/ { m = ($0 ~ pat) }
        m && /^H: Handlers=/ { for (i = 1; i <= NF; i++) if (match($i, /event[0-9]+$/)) { print "/dev/input/" substr($i, RSTART); exit } }' /proc/bus/input/devices
}
touch_setup() {
    KFB_KEYS=$(input_find '"kindle-input-pt"')
    # 老机型的实体翻页键（机型文件的 PAGE_KEYS：Voyage 的 PagePress = fsr_keypad，Oasis 2 / 3 = gpio-keys），键位表见 memory.sh
    [ -z "$KFB_KEYS" ] && [ -n "$PAGE_KEYS" ] && KFB_KEYS=$(input_find "\"($PAGE_KEYS)\"")
    [ -n "$KFB_KEYS" ] && chmod 666 $KFB_KEYS
    export KFB_KEYS
    t "pt keys=${KFB_KEYS:-none}"
}

# 回到 Android 前把 fb0/rotate 恢复成开 Android 时用的值（$W/fb0.rotate.run，display_start 记下）：Kindle 原系统横屏是 1 / 3、
# 自动旋转可能翻到 2，留着会让显示和触摸错位（#396 #397）。没有记录（旧版本开的）时只按老规矩处理 2 -> 0（KPW4 / Voyage 竖屏就是 3）
fb_rot_fix() {
    [ -w /sys/class/graphics/fb0/rotate ] || return 0
    _rc=$(tr -dc '0-9' < /sys/class/graphics/fb0/rotate 2>/dev/null)
    [ -n "$_rc" ] || return 0
    if [ -f $W/fb0.rotate.run ]; then _rw=$(tr -dc '0-9' < $W/fb0.rotate.run 2>/dev/null); else [ "$_rc" = 2 ] || return 0; _rw=0; fi
    _rw=${_rw:-0}
    [ "$_rc" = "$_rw" ] && return 0
    echo "$_rw" > /sys/class/graphics/fb0/rotate 2>/dev/null && t "${1:-display}: reset fb0/rotate $_rc -> $_rw"
    return 0
}
display_prepare() {
    rm -rf $X; mkdir -p $X/ctl
    # 面板里的开关存在系统盘上（nativepanel.sh），$X 每次启动都是新的：拷一份过来，否则 MiniStub 面板读不到、按默认显示成“开”
    # （#389 KPW3：关掉封面屏保后，每次启动 Mini 面板上又是“封面屏保：开”）
    for _dp_k in weread-cover native-panel; do
        [ -r "$SYS/$_dp_k" ] && cp "$SYS/$_dp_k" "$X/$_dp_k" 2>/dev/null && chmod 644 "$X/$_dp_k" 2>/dev/null
    done
    if [ -x "$FBINK" ]; then
        eval "$($FBINK -e 2>/dev/null)"
        # Kindle 原系统停在横屏（fb0/rotate 1 / 3，#396 #397 KT6）：算 $X/info 之前先转回竖屏，Android 不能按横屏尺寸开。
        # 竖屏是几因机型而异（KPW4 / Voyage 是 3），所以依次试 3、0，用 FBInk 重读尺寸确认真的竖了；都不行就放回原值
        if [ -n "${viewWidth:-}" ] && [ -n "${viewHeight:-}" ] && [ "$viewWidth" -gt "$viewHeight" ] 2>/dev/null && [ -w /sys/class/graphics/fb0/rotate ]; then
            _fbr_orig=$(cat /sys/class/graphics/fb0/rotate 2>/dev/null | tr -dc '0-9')
            [ -n "$_fbr_orig" ] && [ ! -f "$W/fb0.rotate.orig" ] && printf '%s\n' "$_fbr_orig" > "$W/fb0.rotate.orig"
            _fbr_ok=0
            for _fbr_try in 3 0 1; do
                [ "$_fbr_try" = "$_fbr_orig" ] && continue
                echo "$_fbr_try" > /sys/class/graphics/fb0/rotate 2>/dev/null || continue
                eval "$($FBINK -e 2>/dev/null)"
                if [ -n "${viewWidth:-}" ] && [ -n "${viewHeight:-}" ] && [ "$viewHeight" -gt "$viewWidth" ] 2>/dev/null; then
                    t "display: reset landscape fb0/rotate ${_fbr_orig:-?} -> $_fbr_try (${viewWidth}x${viewHeight})"
                    _fbr_ok=1
                    break
                fi
            done
            if [ "$_fbr_ok" != 1 ] && [ -n "$_fbr_orig" ]; then
                echo "$_fbr_orig" > /sys/class/graphics/fb0/rotate 2>/dev/null || true
                eval "$($FBINK -e 2>/dev/null)"
            fi
        fi
    else
        # No FBInk (some jailbreak packages omit it): read the real framebuffer.
        # PW5 reports virtual_size=1248 (stride) while visible modes=1236.
        # Use the hardware stride width: FBInk/fb0 write in 1248-byte rows.
        v=$(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null)
        vw=${v%%,*}; vh=${v#*,}
        # 竖屏那一项（3.0 内核的 i.MX EPDC 会同时列出 1072x1448 和 1448x1072）
        m=$(sed -n 's/.*U:\([0-9][0-9]*\)x\([0-9][0-9]*\)p.*/\1 \2/p' /sys/class/graphics/fb0/modes 2>/dev/null | awk '$2 >= $1 { print; exit }')
        mw=; mh=; [ -n "$m" ] && { set -- $m; mw=$1; mh=$2; }
        viewWidth=${vw:-$mw}
        viewHeight=${mh:-$vh}
        # 3.0 内核（PW2 / PW3，i.MX EPDC）：virtual_size 的宽是 32 对齐的行宽（PW3 1088），可见宽度是 modes 里的 1072。
        # 系统按共享缓冲的宽度排版，显示桥（FBInk）只画可见的 1072 列：用行宽的话右边 16 列画不出来，触摸换算也会差 1.5%。
        case "$(uname -r)" in 3.*) [ -n "$mw" ] && viewWidth=$mw ;; esac
        viewVisWidth=${mw:-$viewWidth}     # visible width (PW5: 1236 of the 1248-pixel rows); rotation turns inside it
        deviceName=$(cat /proc/device-tree/model 2>/dev/null | tr -d '\0')
        t "display: no fbink, fallback ${viewWidth:-1272}x${viewHeight:-1696}"
    fi
    # 旋转（docs/rotation.md）：90 / 270 时 Android 按横屏的逻辑尺寸（高 x 可见宽）开机，显示桥和触摸前端负责把它转到面板上
    case "$(rot_deg)" in
        90|270) echo "${viewHeight:-1696} ${viewVisWidth:-${viewWidth:-1272}} ${deviceName:-PaperWhite 6}" > $X/info ;;
        *)      echo "${viewWidth:-1272} ${viewHeight:-1696} ${deviceName:-PaperWhite 6}" > $X/info ;;
    esac
    # Hardware model detected by bootstrap; Android's ro.product.model is generic.
    m=$(cat $SYS/model 2>/dev/null | tr -d '\r\n')
    [ -n "$m" ] && echo "$m" > $X/model
    hwc_prepare
    vdshim_prepare
    chown 0:0 $X $X/ctl 2>/dev/null || true
    chmod 0755 $X $X/ctl
    : > $X/page
    chown 1000:1000 $X/page 2>/dev/null || true
    chmod 0644 $X/page 2>/dev/null || true
    : > $X/fb2
    chown 1000:1000 $X/fb2 2>/dev/null || true
    chmod 0660 $X/fb2 2>/dev/null || true
    if y8_enabled; then
        : > $X/fb.y8
        chown 1000:1000 $X/fb.y8 2>/dev/null || true
        chmod 0660 $X/fb.y8 2>/dev/null || true
    fi
    chmod 0644 $X/info $X/model $X/hwc.off $X/hz $X/hwc.dim $X/onepage $X/rgb565 $X/y8 $X/fastio 2>/dev/null || true
    kfb_home_chown
}
# 仅限 VeraHome（com.veradroid.home）写入的控制项：独立 0700 目录 $X/home（供 settings.new）与属主文件 $X/fg
kfb_home_chown() {
    kh_u=$(awk '$1 == "com.veradroid.mini" { print $2; exit }' $SYS/data/system/packages.list 2>/dev/null)
    case "$kh_u" in ''|*[!0-9]*) return 0 ;; esac
    mkdir -p $X/home 2>/dev/null || true
    chown "$kh_u:0" $X/home 2>/dev/null || true
    chmod 0700 $X/home 2>/dev/null || true
    [ -f $X/fg ] || : > $X/fg
    chown "$kh_u:0" $X/fg 2>/dev/null || true
    chmod 0644 $X/fg 2>/dev/null || true
    return 0
}
# ashmem 垫片（android/device/veradroid/kindle/shim/vdshim.c，init 给每个进程 LD_PRELOAD）也随宿主程序发（bin/libvdshim.so，
# 和 host/pw6、host/k49 同一个文件），开机前换掉镜像里的那份：镜像里的旧版对 ASHMEM_GET_PROT_MASK 一律回答 rwx，应用自带的
# Chromium 内核（番茄小说的 libwebviewbytedance.so）把共享内存设成只读后检查不过，每次启动 SIGTRAP，应用随后进自己的“安全模式”。
# 3.0 内核没有 memfd：区域是 /dev/vdshm 上已删除的文件（0600），掩码同样记在文件权限里。两种模式（命名空间 / chroot）都在
# display_prepare 里、容器起来之前装。先写 .new 再 mv：镜像里的文件和回退用的旧镜像（rootfs.bak）可能是硬链接，不能原地改。
vdshim_prepare() {
    case "${KFB_FASTIO:-1}" in 0) rm -f $X/fastio ;; 2) echo 2 > $X/fastio ;; *) echo 1 > $X/fastio ;; esac   # 1 = selective (databases keep real fsync), 2 = all no-op, 0 = off
    vs_dst=$R/system/lib/libvdshim.so
    [ -f "$VD/bin/libvdshim.so" ] && [ -f "$vs_dst" ] || return 0
    [ -f "$W/sqsh.mounted" ] && return 0
    cmp -s "$VD/bin/libvdshim.so" "$vs_dst" && return 0
    cp "$VD/bin/libvdshim.so" "$vs_dst.new" && chmod 644 "$vs_dst.new" && mv -f "$vs_dst.new" "$vs_dst" &&
        t "ashmem: libvdshim.so installed" || { rm -f "$vs_dst.new"; t "ashmem: libvdshim.so not installed, image copy kept"; }
    return 0
}
# 系统合成：hwcomposer.kindle.so（和 host/pw6、host/k49 同一个文件，android/hwcomposer）随宿主程序发（bin/），开机前装进系统的
# /system/lib/hw；KFB_HWC=0 时写 $X/hwc.off，模块拒绝加载，SurfaceFlinger 回到原来的软件 GLES（libagl）。
# 为什么 legacy 也要：libagl 把每个图层画成两个三角形，非全屏的窗口（对话框、弹出菜单、输入法）两个三角形的纹理坐标差 1–2 像素，
# 画面沿一条斜线错开一格（PW4 模拟器：首页右上角菜单，GLES 帧和 1:1 拷贝相比 x 946–987、y 861–1088 的 1021 个像素整体右移 1 像素；
# 输入法窗口同样）。这个模块把不缩放、不旋转的图层按行原样拷贝，错位没有了，也省掉了 libagl 每帧的合成时间。
hwc_prepare() {
    if [ ! -f "$W/sqsh.mounted" ] && [ -f "$VD/bin/hwcomposer.kindle.so" ] && [ -d "$R/system/lib/hw" ]; then
        if ! cmp -s "$VD/bin/hwcomposer.kindle.so" "$R/system/lib/hw/hwcomposer.kindle.so"; then
            cp "$VD/bin/hwcomposer.kindle.so" "$R/system/lib/hw/hwcomposer.kindle.so.new" && chmod 644 "$R/system/lib/hw/hwcomposer.kindle.so.new" \
                && mv -f "$R/system/lib/hw/hwcomposer.kindle.so.new" "$R/system/lib/hw/hwcomposer.kindle.so" && t "display: hwcomposer.kindle.so installed"
        fi
    fi
    if [ "${KFB_HWC:-1}" = 1 ] && [ -f "$R/system/lib/hw/hwcomposer.kindle.so" ]; then rm -f $X/hwc.off; else touch $X/hwc.off; fi
    case "$KFB_HZ" in 60|20|15|12) echo $KFB_HZ > $X/hz ;; *) echo 30 > $X/hz ;; esac
    case "${KFB_DIM:-20}" in off) echo -1 > $X/hwc.dim ;; ''|*[!0-9]*) echo 51 > $X/hwc.dim ;;
        *) d=${KFB_DIM}; [ "$d" -gt 100 ] && d=100; echo $((d * 255 / 100)) > $X/hwc.dim ;; esac
    # framework 项目：只有支持的镜像认这些开关文件，老镜像看不见它们；开启立省 16–30 MB 显存
    # 单页只在 hwcomposer.kindle 真的在用时开（没有 hwc.off）。Mini 的 SquashFS 系统镜像里没有这个模块（bin/ 里也没有），
    # 以前照样开单页：SurfaceFlinger 的软件 GLES 每一帧都直接画进显示桥正在读的那一页，libagl 一个矩形分两个三角形先后画，
    # 桥接在合并 / 暂缓窗口之后才去读（0.4.59 起微信读书默认“清晰”：HOLD 35 + SETTLE 45），读到画了一半的帧，
    # 屏幕上就是三角形 / 45 度斜线花屏（2026-12-10..12 群反馈：评论、键盘、切输入法、拉面板；KPW3/KPW4/KO2/KPW6/K8，
    # 模拟器 TEARCHECK 复现）。两页轮换时 SurfaceFlinger 画的是另一页。有 hwc 时由 fb.lock 同步（android/hwcomposer）。
    if [ "${KFB_HWC:-1}" = 1 ] && [ "${KFB_ONEPAGE:-0}" = 1 ] && [ ! -e $X/hwc.off ]; then touch $X/onepage; else rm -f $X/onepage; fi
    if [ "${KFB_RGB565:-0}" = 1 ]; then touch $X/rgb565; else rm -f $X/rgb565; fi
    if y8_enabled; then touch $X/y8; else rm -f $X/y8; fi
}
# 非彩屏 Y8 (1B/px) 灰度直通：32bpp 彩屏自动禁用，KFB_Y8=0 回退原路径
y8_enabled() {
    [ "${KFB_HWC:-1}" = 1 ] && [ "${KFB_Y8:-1}" = 1 ] || return 1
    [ "$(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null)" = 32 ] && return 1
    return 0
}
# 屏幕旋转 KFB_ROTATE=0|90|180|270（docs/rotation.md）：Android 永远正着画，显示桥（veradroid-epd）转画面，
# 触摸前端（veradroid-input）转坐标和边缘手势区。0 时两个程序的命令行和以前完全一样。
rot_deg() { case "$KFB_ROTATE" in 90|180|270) echo $KFB_ROTATE ;; *) echo 0 ;; esac; }
rot_args() {   # 给 veradroid-epd / veradroid-input 的额外参数（0 度时为空：命令行和以前一样）
    r=$(rot_deg); ra=
    if [ "$r" != 0 ]; then
        ra="--rotate $r"
        [ -n "$viewVisWidth" ] && [ "$viewVisWidth" != "${viewWidth:-1272}" ] && ra="$ra --vw $viewVisWidth"
    fi
    echo $ra
}
# 显示桥接：系统往共享缓冲 $X/fb 画、往 $X/epd.fifo 报“第几页”，桥接程序比较差异后局部刷新墨水屏
display_start() {
    [ -x "$VD/bin/veradroid-epd" ] || { t "display: veradroid-epd missing"; return 0; }
    # KO2/KO3/OA1 (i.MX EPDC, 3.*/4.1.*): Kindle rotates /sys/class/graphics/fb0/rotate
    # (0=UR, 2=UD) for left-handed users. veradroid-epd writes fb0 directly and
    # veradroid-input reads raw touch/accel assuming fb0/rotate=0; leaving fb0/rotate!=0
    # causes 180° inverted display vs touch & gravity. Save original once, reset to 0 on
    # i.MX/legacy, and start left-handed users (orig=2) in KFB_ROTATE=180 when auto-rotate is on.
    if [ -r /sys/class/graphics/fb0/rotate ]; then
        _fb_rot=$(cat /sys/class/graphics/fb0/rotate 2>/dev/null | tr -dc '0-9')
        if [ ! -f "$W/fb0.rotate.orig" ] && [ -n "$_fb_rot" ]; then
            printf '%s\n' "$_fb_rot" > "$W/fb0.rotate.orig" 2>/dev/null || true
        fi
        if [ "$_fb_rot" = "2" ]; then
            if echo 0 > /sys/class/graphics/fb0/rotate 2>/dev/null; then
                t "display: fb0/rotate reset 2 -> 0 (orig=$(cat "$W/fb0.rotate.orig" 2>/dev/null))"
            else
                t "display: failed to reset fb0/rotate=2 -> 0"
            fi
            if [ "${KFB_AUTO_ROTATE:-1}" = "1" ] && [ "$(rot_deg)" = "0" ]; then
                KFB_ROTATE=180
                t "display: fb0/rotate=2 with KFB_AUTO_ROTATE=1 -> initial KFB_ROTATE=180"
            fi
        fi
    fi
    [ -r /sys/class/graphics/fb0/rotate ] && tr -dc '0-9' < /sys/class/graphics/fb0/rotate > $W/fb0.rotate.run 2>/dev/null || true
    : > $W/epd.log   # 追加方式打开：watchdog 的 log_cap 截短它时，显示桥接着写在新的末尾（不会留下空洞）
    case "${KFB_SCROLLWFM:-0}" in 1|a2) _sa2=1 ;; *) _sa2=0 ;; esac
    # #413 老机型刷新兼容模式（设置键 EPD_IMX_WAITLOCK）：显示桥只看这个变量在不在（getenv，值是 0 也算开），关着时一定不能留在环境里
    if [ "${EPD_IMX_WAITLOCK:-0}" = 1 ]; then export VD_EPD_IMX_WAITLOCK=1; else unset VD_EPD_IMX_WAITLOCK; fi
    case "$(uname -r 2>/dev/null)" in
        3.*|4.1.*)
            $VD/bin/veradroid-epd run $X/fb $X/epd.fifo $X/ctl --w ${viewWidth:-1272} --h ${viewHeight:-1696} --contrast ${KFB_CONTRAST:-1.3} --dither ${KFB_DITHER:-3} --flash ${KFB_FLASH:-0} --invert ${KFB_INVERT:-0} --lightf ${KFB_LIGHTF:-0} --darken ${KFB_DARKEN:-0} --y8 $(y8_enabled && echo 1 || echo 0) --mode ${KFB_MODE:-0} --settle ${KFB_SETTLE:-120} --hold ${KFB_HOLD:-70} --qpass ${KFB_QPASS:-0} --flip-input ${KFB_FLIPINPUT:-3000} --anim-mode ${KFB_ANIM_MODE:-0} --anim-dir ${KFB_ANIM_DIR:-2} --anim-steps ${KFB_ANIM_STEPS:-12} --anim-min ${KFB_ANIM_MIN:-60} --scroll-delay ${KFB_SCROLLDELAY:-500} --scroll-style ${KFB_SCROLLSTYLE:-1} --scroll-a2 $_sa2 $(rot_args) >>$W/epd.log 2>&1 &
            ;;
        *)
            _epd_pd=-1; case "${KFB_PWRDOWN:-1000}" in ""|*[!0-9]*) ;; *) _epd_pd=$KFB_PWRDOWN ;; esac
            _epd_color=
            case "$(uname -r 2>/dev/null)" in 5.*|6.*) _epd_color="--color ${KFB_COLOR:-1}" ;; esac
            $VD/bin/veradroid-epd run $X/fb $X/epd.fifo $X/ctl --w ${viewWidth:-1272} --h ${viewHeight:-1696} --contrast ${KFB_CONTRAST:-1.3} --dither ${KFB_DITHER:-3} --flash ${KFB_FLASH:-0} --invert ${KFB_INVERT:-0} --lightf ${KFB_LIGHTF:-0} --darken ${KFB_DARKEN:-0} $_epd_color --y8 $(y8_enabled && echo 1 || echo 0) --mode ${KFB_MODE:-0} --settle ${KFB_SETTLE:-40} --hold ${KFB_HOLD:-0} --qpass ${KFB_QPASS:-0} --pace ${KFB_PACE:-0} --clean ${KFB_CLEAN:-0} --scroll-delay ${KFB_SCROLLDELAY:-240} --scroll-style ${KFB_SCROLLSTYLE:-1} --scroll-a2 $_sa2 --scroll-du ${KFB_SCROLLDU:-0} --img-gray ${KFB_IMG:-0} --gcn ${KFB_GCN:-0} --mono ${KFB_MONO:-0} --max-defer ${KFB_MAXDEFER:-1200} --flip-input ${KFB_FLIPINPUT:-2000} --reagl-min ${KFB_REAGL_MIN:-35} --anim-mode ${KFB_ANIM_MODE:-0} --anim-dir ${KFB_ANIM_DIR:-2} --anim-steps ${KFB_ANIM_STEPS:-12} --anim-min ${KFB_ANIM_MIN:-60} --swipe ${KFB_SWIPE:-1} --pwrdown $_epd_pd $(rot_args) >>$W/epd.log 2>&1 &
            ;;
    esac
    echo $! > $W/epd.pid
    [ -n "${KFB_EPD_NICE:--8}" ] && renice -n "${KFB_EPD_NICE:--8}" "$!" >/dev/null 2>&1 || true
    rot_deg > $W/rotate
    # 以后能不能当场转 180：0 度启动时没传 --vw，可见宽 != 行宽（PW5 无 FBInk）的机器转了会偏 12 像素，只能重启
    if [ "$(rot_deg)" != 0 ] || [ -z "$viewVisWidth" ] || [ "$viewVisWidth" = "${viewWidth:-1272}" ]; then touch $W/rotate.live; else rm -f $W/rotate.live; fi
    # 等桥接建好共享缓冲和 FIFO（它打开 FIFO 时这两样都好了），最多 0.5 秒。以前固定睡 0.5 秒（同完整版 e489754d / perf/boot-path-x10）
    ds_p=$(cat $W/epd.pid); ds_i=0
    while [ $ds_i -lt 25 ] && kill -0 "$ds_p" 2>/dev/null && ! ls -l /proc/$ds_p/fd 2>/dev/null | grep -q 'epd\.fifo'; do usleep 20000; ds_i=$((ds_i + 1)); done
    t "display: bridge pid $ds_p (ready after $((ds_i * 20)) ms)"
}
display_stop() { alive $W/epd.pid && kill "$(cat $W/epd.pid)" 2>/dev/null; rm -f $W/epd.pid $W/rotate $W/rotate.live; }

# 宿主命名空间（chroot）模式：3.0 内核（PW2 / PW3 / Oasis 1/2 / Voyage / 入门款 2014、2016）没有任何命名空间。
# Android 直接 chroot 进 $R，和 Kindle 共用进程、挂载和网络。保护 Kindle 的手段：
#  - /dev/vdchroot 标记：系统里的 android_reboot 看到它就不调用 reboot() / remount_ro（small-patches.py）；
#  - /proc/sys 整个只读（包括 net：这里的 net 就是 Kindle 的）；没有 slirp，Android 暂时没有网络；
#  - 容器的进程按“根目录是 $R”识别（冻结 / 停止都用它），挂载在 stop.sh 里由深到浅逐个卸掉。
# 4.1.15（PW4 / 入门款 2019 / Oasis 3）有命名空间，但没有 tun：slirp4netns 给不了容器网络，单独的 net 命名空间就是断网。
# 这时也走这条路（挂载命名空间 + hostnet，和 3.0 同一套，模拟器里 PW3 / PW4 都验证过），不开 PID 命名空间。
# Oasis 2（4.1.15，固件 5.16）连 PID 命名空间都没有。kmod_load 在这之前，tun 模块要是加载了 /dev/net/tun 就在。
hostns() { [ ! -e /proc/self/ns/pid ] || [ ! -e /dev/net/tun ]; }
# legacy（3.0.35：PW2 / PW3 / Voyage / Oasis 1/2 …）：没有 PID / UTS / IPC / net 命名空间，但挂载命名空间（CLONE_NEWNS）有，
# 而且默认私有传播。所以 unshare -m 开私有挂载命名空间，在里面 pivot_root（和有命名空间的机型同一套），挂载不会漏到
# Kindle 上；直接 chroot 时系统里读到的文件路径带着宿主前缀，zygote 的描述符检查全部失败（PW3 模拟器实测）。
# pivot_root 之后宿主读容器进程的 /proc/PID/root 只显示 “/”，不能按路径比：改比根目录的 设备号:inode。
root_id() { stat -L -c %d:%i "$1/." 2>/dev/null; }
chroot_root() { ip=$(cat $W/pid 2>/dev/null); [ -n "$ip" ] && root_id /proc/$ip/root; }
chroot_pids() { # 容器的进程：根目录和容器 init 一样；$1 = 事先记下的容器根（init 已经被杀时用）
    # 只认 init 的根不够：init 先死了（崩溃、上一次 stop 杀了一半）又没记下根时，剩下的 zygote / 应用一个也认不出来，
    # 一直占着系统盘的 loop 设备，返回 Kindle 后 USB 导不出用户分区（k49 chroot 模式同样的问题，见 host/k49 的 chroot_pids）。
    # 所以再加一条：根目录所在的设备就是系统盘镜像的 loop 设备（宿主自己的进程根在 Kindle 的根分区上，不会误认）。
    r=${1:-$(chroot_root)}
    [ "$r" = "$(root_id /)" ] && r=
    cp_devs=" "
    for cp_l in $(img_loops); do
        cp_d=$(cat /sys/block/$cp_l/dev 2>/dev/null)
        [ -n "$cp_d" ] && cp_devs="$cp_devs$(( ${cp_d%%:*} * 256 + ${cp_d##*:} )) "
    done
    [ -n "$r" ] || [ "$cp_devs" != " " ] || return 0
    stat -L -c '%d %i %n' /proc/[0-9]*/root 2>/dev/null | awk -v devs="$cp_devs" -v r="$r" '
        { split($3, a, "/"); if (index(devs, " " $1 " ") > 0 || (r != "" && ($1 ":" $2) == r)) print a[3] }' | sort -un
}
# VeraHome / VeraIME 自己的数据目录主人不是 packages.list 里的 uid（系统重装后应用 uid 变了、或目录被 root 动过）：
# installd 的 create_app_data 用 fs_prepare_dir_strict，主人 / 权限不对就直接失败（日志里 “Failed to prepare /data/data/com.veradroid.home: No data available”，
# errno 是上一个调用残留的），PackageManager 再试一次还是失败 → 这个应用没有数据目录，写不了偏好、请求文件和设置
# （用户反馈：备份关不掉、上传日志“系统服务未响应”、设置不保存；logcat 里 ContextImpl “Failed to ensure …/files: EACCES”）。
# 开机前按 packages.list 把它们交还给当前的 uid（只改这两个自己的目录，不跟随软链）。
appdata_owner_fix() {
    for ad_p in com.veradroid.mini com.veradroid.ime; do
        ad_u=$(awk -v p="$ad_p" '$1 == p { print $2; exit }' $SYS/data/system/packages.list 2>/dev/null)
        case "$ad_u" in ''|*[!0-9]*) continue ;; esac
        for ad_d in $SYS/data/data/$ad_p $SYS/data/user/0/$ad_p $SYS/data/user_de/0/$ad_p; do
            [ ! -L "$ad_d" ] && [ -d "$ad_d" ] || continue
            # installd（这版系统）要求目录、cache、code_cache 都是 uid:uid，且 files/hostreq 与 shared_prefs 归该 uid 且可写
            ad_bad=
            for ad_x in "$ad_d" "$ad_d/cache" "$ad_d/code_cache" "$ad_d/files" "$ad_d/files/hostreq" "$ad_d/shared_prefs"; do
                [ ! -L "$ad_x" ] && [ -d "$ad_x" ] || continue
                ad_o=$(stat -c '%u:%g' "$ad_x" 2>/dev/null)
                [ "$ad_o" = "$ad_u:$ad_u" ] || ad_bad="$ad_bad $ad_x(${ad_o:-?})"
                ad_m=$(stat -c '%a' "$ad_x" 2>/dev/null)
                case "$ad_m" in 7??|[0-7]7??) ;; *) ad_bad="$ad_bad $ad_x(mode=${ad_m:-?})" ;; esac
            done
            if [ "$ad_p" = com.veradroid.mini ] && { [ -L "$ad_d/files/hostreq" ] || [ ! -d "$ad_d/files/hostreq" ]; }; then
                ad_bad="$ad_bad $ad_d/files/hostreq(missing)"
            fi
            [ -n "$ad_bad" ] || continue
            [ "$ad_p" = com.veradroid.mini ] && mkdir -p "$ad_d/files/hostreq" 2>/dev/null
            find "$ad_d" -exec chown -h "$ad_u:$ad_u" {} + 2>/dev/null
            chmod 0700 "$ad_d" "$ad_d/files" "$ad_d/files/hostreq" 2>/dev/null
            for ad_x in "$ad_d/cache" "$ad_d/code_cache" "$ad_d/shared_prefs"; do
                [ ! -L "$ad_x" ] && [ -d "$ad_x" ] && chmod u+rwx "$ad_x" 2>/dev/null
            done
            t "app data: $ad_d repaired:$ad_bad -> $ad_u:$ad_u"
        done
    done
    return 0
}
# vold 的 fstrim 在没有 fstab 的容器里必然段错误（TrimTask::addFromFstab 解引用空指针），vold 重启的那几秒里
# PackageManager 准备用户 0 的存储失败，就会删掉用户 0 的全部数据（2026-11-13 事故：/data/data 全没了，documents 也被清空）。
# PackageManager 开机时“距上次 fstrim 超过 3 天”就强制跑一次（last-fstrim 的修改时间）：每次开机前把它摸新，这条路就不会走到。
fstrim_defuse() {
    [ -d $SYS/data/system ] || return 0
    touch $SYS/data/system/last-fstrim 2>/dev/null && chown 1000:1000 $SYS/data/system/last-fstrim 2>/dev/null
    return 0
}
# 系统字体（SYSTEM_FONT，桌面“系统字体 → 应用到所有应用”写）：让所有应用的默认字体（微信读书的“系统默认字体”、设置、浏览器……）都换成它。
# 做法：开机前按镜像里的 /system/etc/fonts.xml 生成一份改过的放在 $W/sysfont，容器里绑在 /system/etc/fonts.xml 上；字体文件绑到
# /dev/vdfont/system.ttf（容器自己的 tmpfs）。fonts.xml 里的文件名是相对 /system/fonts/ 的（FontListParser、WebView 的 Skia 都是），
# 所以写成 ../../dev/vdfont/system.ttf。改动三处：
#   1. sans-serif（第一个家族 = 默认字体）只留这一个字体（400 常规；粗体 / 斜体由 Minikin 合成）——第一个家族有的字一律用它；
#   2. 原来的 Roboto 挪成紧跟着的无名回退家族：选的字体缺的西文字母还用 Roboto；
#   3. 加 zh-Hans / zh-Hant / ja 三个家族指向它，放在所有回退字体前面：serif、monospace 之类别的家族里的中文也用它（语言匹配分更高）。
# 系统镜像本身一个字节都不改；没设、文件不在 / 读不了 / 太小 / 不是字体，就什么都不绑（原样字体）。
# 换字体要重启 Android 才生效（zygote 开机时预载 Typeface）。
# 补字模式（SYSTEM_FONT_MODE=fallback，默认，#424 R54）：上面三处都不做，只在 fonts.xml 最后（所有回退字体后面）加一个无名家族指向它：
# 默认字体和原有回退字体一个都不换，外观不变；只有它们都没有的字（特殊符号、生僻字）才用这个字体。replace = 上面的整体替换。
# 保险：带着这个字体连续两次没开机完成（$SYS/sysfont.try 计数，after_boot 开机完成时删掉），以后就不再用它（$SYS/sysfont.bad），
# 直到用户重新选一次字体（settings_apply 清掉）。
SYSFONT_REF=../../dev/vdfont/system.ttf
sysfont_host() {   # Android 里的路径 -> 宿主上的文件。只认这几个字体目录里的文件，不认子目录和 ..
    sf_n=${1##*/}
    case "$sf_n" in ''|.*|*..*) return 1 ;; esac
    case "${1%/*}" in
        /data/media/0/Fonts|/sdcard/Fonts|/storage/emulated/0/Fonts) echo "$VD/fonts/$sf_n" ;;
        /data/media/0/KindleFonts|/sdcard/KindleFonts|/storage/emulated/0/KindleFonts) echo "/usr/java/lib/fonts/$sf_n" ;;
        /data/media/0/KindleUserFonts|/sdcard/KindleUserFonts|/storage/emulated/0/KindleUserFonts)
            if [ -f "/mnt/base-us/fonts/$sf_n" ] || [ ! -f "/mnt/base-us/font/$sf_n" ]; then echo "/mnt/base-us/fonts/$sf_n"
            else echo "/mnt/base-us/font/$sf_n"; fi ;;   # Kindle 存储里的 fonts / font 文件夹（#424 / FB #325）
        /data/media/0/KindleUserFont|/sdcard/KindleUserFont|/storage/emulated/0/KindleUserFont) echo "/mnt/base-us/font/$sf_n" ;;
        /system/fonts) echo "$R/system/fonts/$sf_n" ;;
        *) return 1 ;;
    esac
}
sysfont_ok() {     # 能读、至少 16 KB、文件头是 TrueType / OpenType / 字体集，拒绝 Android 7.1 不支持的可变字体（fvar）/ CFF2
    [ -f "$1" ] && [ -r "$1" ] || return 1
    [ "$(stat -Lc %s "$1" 2>/dev/null || wc -c < "$1" 2>/dev/null || echo 0)" -ge 16384 ] || return 1
    case "$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" in
        00010000|4f54544f|74727565|74746366) ;;
        *) return 1 ;;
    esac
    if head -c 4096 "$1" 2>/dev/null | LC_ALL=C tr -c 'A-Za-z0-9' '\n' | grep -Eq 'fvar|CFF2'; then
        return 1
    fi
    return 0
}
sysfont_xml_fallback() {   # 补字：$1 原 fonts.xml，$2 字体引用，$3 index 属性。输出 = 原文件，只在 </familyset> 前多一个无名家族（回退链最后一个）
    awk -v ref="$2" -v idx="$3" '
        !done && /<\/familyset>/ {
            sub(/<\/familyset>.*/, "")
            if ($0 ~ /[^ \t]/) print
            print "    <!-- VeraDroid Mini：补字字体（SYSTEM_FONT_MODE=fallback） -->"
            print "    <family>"
            print "        <font weight=\"400\" style=\"normal\"" idx ">" ref "</font>"
            print "    </family>"
            print "</familyset>"
            done = 1; next
        }
        { print }
        END { if (!done) exit 1 }' "$1"
}
# 面板“系统字体”的候选列表（cmd.sh 的 fontlist）：$X/ctl/fonts，每行“Android 路径|字节数”。只列顶层 ttf/otf/ttc、至少 16 KB、
# 文件头是 TrueType / OpenType / 字体集、不是可变字体（同 sysfont_ok）；路径里有引号、$、`、\、| 的跳过（settings_apply 也不收）。最多 120 个。
# 每个文件只 ls 一次（stat）+ 读 4 KB 文件头：模拟器上 Kindle 自带 88 个字体约 7 秒（用 sysfont_ok 要 46 秒：它的 wc -c 会读整个文件）。
# Kindle 自带字体只是在本机列出来引用，不打包、不复制
sysfont_hdr_ok() {
    sh_h=$(head -c 4096 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')
    case "$sh_h" in 00010000*|4f54544f*|74727565*|74746366*) ;; *) return 1 ;; esac
    case "$sh_h" in *66766172*|*43464632*) return 1 ;; esac      # fvar / CFF2
    return 0
}
sysfont_list() {
    mkdir -p "$VD/fonts" 2>/dev/null
    sl_t="$X/ctl/fonts.tmp.$$"
    : > "$sl_t" 2>/dev/null || return 0
    for sl_pair in "$VD/fonts|/data/media/0/Fonts" "/mnt/base-us/fonts|/data/media/0/KindleUserFonts" "/mnt/base-us/font|/data/media/0/KindleUserFonts" "/usr/java/lib/fonts|/data/media/0/KindleFonts"; do
        sl_dir=${sl_pair%%|*}; sl_and=${sl_pair#*|}
        [ -d "$sl_dir" ] && [ ! -L "$sl_dir" ] || continue
        for sl_f in "$sl_dir"/*.[Tt][Tt][Ff] "$sl_dir"/*.[Oo][Tt][Ff] "$sl_dir"/*.[Tt][Tt][Cc]; do
            [ -f "$sl_f" ] && [ -r "$sl_f" ] || continue
            sl_b=${sl_f#"$sl_dir"/}
            [ "$sl_dir" = "/mnt/base-us/font" ] && [ -f "/mnt/base-us/fonts/$sl_b" ] && continue   # 同名时 /mnt/base-us/fonts 优先
            case "$sl_b" in .*|*/*|*[\'\"\$\`\\\|]*) continue ;; esac
            # 大小用 ls（只 stat）：busybox 的 wc -c 会把整个文件读一遍（模拟器上 Kindle 自带字体一个要 1 秒）
            set -- $(ls -lnL "$sl_f" 2>/dev/null)
            sl_sz=${5:-}
            case "$sl_sz" in ''|*[!0-9]*) continue ;; esac
            [ "$sl_sz" -ge 16384 ] || continue
            sysfont_hdr_ok "$sl_f" || continue
            sl_line="$sl_and/$sl_b|$sl_sz"
            printf '%s\n' "$sl_line"
        done >> "$sl_t"
    done
    head -n 120 "$sl_t" > "$sl_t.n" 2>/dev/null && mv -f "$sl_t.n" "$sl_t"
    chmod 644 "$sl_t" 2>/dev/null; mv -f "$sl_t" "$X/ctl/fonts" 2>/dev/null || rm -f "$sl_t" "$sl_t.n"
    return 0
}
# 是不是中文 / 日文字体（#433）：读 OS/2 表的 ulUnicodeRange 第 59 位（CJK 统一汉字）。ulCodePageRange 不可靠（Kindle 自带的 Palatino
# 也标了 GB2312 / Big5 / JIS），只在四个 ulUnicodeRange 全是 0（没填）的字体上才看它的 GB2312 / Big5 位。
# 只读文件头的表目录和 OS/2 表的几十个字节（dd 按偏移跳过去，不读整个文件；模拟器上一个字体约 0.3 秒）。字体集（ttc）看第 0 个字体
# （sysfont_prepare 用的也是它）。
sysfont_be() {   # $1 文件 $2 偏移 $3 字节数 -> 大端无符号整数
    dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null | od -An -tu1 -v | awk '{ for (i = 1; i <= NF; i++) v = v * 256 + $i } END { printf "%.0f\n", v + 0 }'
}
sysfont_cjk() {
    sc_o=0
    [ "$(head -c 4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = 74746366 ] && sc_o=$(sysfont_be "$1" 12 4)
    sc_n=$(sysfont_be "$1" $((sc_o + 4)) 2)
    case "$sc_n" in ''|*[!0-9]*) return 1 ;; esac
    [ "$sc_n" -gt 0 ] && [ "$sc_n" -le 64 ] || return 1
    sc_t=$(dd if="$1" bs=1 skip=$((sc_o + 12)) count=$((sc_n * 16)) 2>/dev/null | od -An -tx1 -v | tr -d ' \n' |
        awk -v n="$sc_n" '{ for (i = 0; i < n; i++) if (substr($0, i * 32 + 1, 8) == "4f532f32") { print substr($0, i * 32 + 17, 8); exit } }')
    [ -n "$sc_t" ] || return 1
    sc_os2=$(printf '%d' "0x$sc_t" 2>/dev/null)
    case "$sc_os2" in ''|*[!0-9]*) return 1 ;; esac
    # 从 OS/2 偏移 42 读 40 个字节：第 1–16 个 = ulUnicodeRange1..4（第 5 个 = ulUnicodeRange2 的最高字节，第 59 位 = 0x08）；
    # 第 38 个 = 偏移 79 = ulCodePageRange1 的第 16–23 位（18 GB2312 = 0x04、20 Big5 = 0x10）
    sc_b=$(dd if="$1" bs=1 skip=$((sc_os2 + 42)) count=40 2>/dev/null | od -An -tu1 -v | tr -s ' \n' ' ')
    set -- $sc_b
    [ $# -ge 38 ] || return 1
    [ $(($5 & 8)) -ne 0 ] && return 0
    sc_sum=0; for sc_i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do eval "sc_sum=\$((sc_sum + \${$sc_i}))"; done
    shift 37
    [ "$sc_sum" = 0 ] && [ $(($1 & 20)) -ne 0 ]
}
sysfont_prepare() {   # 宿主侧，container_start 里、启动容器之前
    rm -rf $W/sysfont
    case "$SYSTEM_FONT" in ''|default|none) rm -f $SYS/sysfont.try; return 0 ;; esac
    sf_src=$(sysfont_host "$SYSTEM_FONT") || { t "sysfont: ignored (not in a font folder): $SYSTEM_FONT"; return 0; }
    if [ "$(cat $SYS/sysfont.bad 2>/dev/null)" = "$SYSTEM_FONT" ]; then t "sysfont: $SYSTEM_FONT failed to boot twice before, using stock fonts (pick it again to retry)"; return 0; fi
    sf_try=0
    if [ -f $SYS/sysfont.try ] && [ "$(sed -n 2p $SYS/sysfont.try)" = "$SYSTEM_FONT" ]; then sf_try=$(sed -n 1p $SYS/sysfont.try); fi
    case "$sf_try" in ''|*[!0-9]*) sf_try=0 ;; esac
    if [ "$sf_try" -ge 2 ]; then
        printf '%s\n' "$SYSTEM_FONT" > $SYS/sysfont.bad; rm -f $SYS/sysfont.try
        t "sysfont: Android did not finish booting twice with $SYSTEM_FONT, using stock fonts"; return 0
    fi
    sysfont_ok "$sf_src" || { t "sysfont: $sf_src missing, unreadable or unsupported font: stock fonts"; return 0; }
    sf_xml=$R/system/etc/fonts.xml
    [ -f "$sf_xml" ] || { t "sysfont: no $sf_xml"; return 0; }
    case "$sf_src" in
        *.[Oo][Tt][Ff]) sf_ext=otf; sf_idx= ;;
        *.[Tt][Tt][Cc]) sf_ext=ttc; sf_idx=' index="0"' ;;
        *)              sf_ext=ttf; sf_idx= ;;
    esac
    sf_name="system.$sf_ext"
    sf_ref="../../dev/vdfont/$sf_name"
    mkdir -p $W/sysfont || return 0
    sf_mode=${SYSTEM_FONT_MODE:-fallback}
    [ "$sf_mode" = replace ] || sf_mode=fallback
    sf_cjk=
    if [ "$sf_mode" = fallback ]; then
        sysfont_xml_fallback "$sf_xml" "$sf_ref" "$sf_idx" > $W/sysfont/fonts.xml 2>/dev/null
    elif sysfont_cjk "$sf_src"; then
        # 整体替换 + 中文字体（#433 KPW3：换成 Kindle 自带宋体 / 黑体后，微信读书里引号和字叠在一起）：中文字体的“ ” ‘ ’ 是全角字形
        # （占一个字宽、笔画贴一边），Android 7 第一个家族有的字一律用它（Minikin kFirstFontScore），引号就从 Roboto 的窄引号变成了
        # 全角引号，阅读器按原来的窄引号排版就叠上了。所以 sans-serif 不动（西文字母、数字、弯引号照旧是 Roboto），只在它后面、所有回退
        # 字体前面加 zh-Hans / zh-Hant / ja 三个家族指向所选字体：汉字和中文标点（，。：「」…）全用它，语言匹配分比原来的中文回退字体高。
        sf_cjk=1
        awk -v ref="$sf_ref" -v idx="$sf_idx" '
            function fam(attr) { return "    <family" attr ">\n        <font weight=\"400\" style=\"normal\"" idx ">" ref "</font>\n    </family>" }
            st == 0 && /<family[^>]*name="sans-serif"[ >\/]/ && !/<\/family>/ { st = 1 }
            { print }
            st == 1 && /<\/family>/ { st = 2; print fam(" lang=\"zh-Hans\""); print fam(" lang=\"zh-Hant\""); print fam(" lang=\"ja\"") }
            END { if (st != 2) exit 1 }' "$sf_xml" > $W/sysfont/fonts.xml 2>/dev/null
    else
    awk -v ref="$sf_ref" -v idx="$sf_idx" '
        function fam(attr) { return "    <family" attr ">\n        <font weight=\"400\" style=\"normal\"" idx ">" ref "</font>\n    </family>" }
        st == 0 && /<family[^>]*name="sans-serif"[ >\/]/ && !/<\/family>/ {
            st = 1
            print "    <family name=\"sans-serif\">"
            print "        <font weight=\"400\" style=\"normal\"" idx ">" ref "</font>"
            print "        <font weight=\"400\" style=\"normal\">Roboto-Regular.ttf</font>"
            print "    </family>"
            print "    <family>"; next
        }
        st == 1 { print; if (/<\/family>/) { st = 2; print fam(" lang=\"zh-Hans\""); print fam(" lang=\"zh-Hant\""); print fam(" lang=\"ja\"") } next }
        { print }
        END { if (st != 2) exit 1 }' "$sf_xml" > $W/sysfont/fonts.xml 2>/dev/null
    fi
    if [ $? -ne 0 ] || ! grep -q '</familyset>' $W/sysfont/fonts.xml; then
        rm -rf $W/sysfont; t "sysfont: could not rewrite fonts.xml (no sans-serif family?): stock fonts"; return 0
    fi
    chmod 644 $W/sysfont/fonts.xml
    printf '%s\n' "$sf_src" > $W/sysfont/src
    printf '%s\n' "$sf_name" > $W/sysfont/name
    printf '%s\n' "$SYSTEM_FONT" > $W/sysfont/android
    printf '%s\n' "$sf_mode" > $W/sysfont/mode
    printf '%s\n%s\n' $((sf_try + 1)) "$SYSTEM_FONT" > $SYS/sysfont.try
    t "sysfont: $SYSTEM_FONT -> all apps, mode $sf_mode${sf_cjk:+ (CJK font: Latin letters and curly quotes stay Roboto)} ($sf_name, try $((sf_try + 1)))"
}
sysfont_mount() {     # 容器里（run_in_ns），/dev 的 tmpfs 建好之后、换根之前
    [ -s $W/sysfont/fonts.xml ] && [ -s $W/sysfont/src ] || return 0
    sf_src=$(cat $W/sysfont/src)
    sf_name=$(cat $W/sysfont/name 2>/dev/null)
    case "$sf_name" in system.ttf|system.otf|system.ttc) ;; *) sf_name=system.ttf ;; esac
    sf_dst="$R/dev/vdfont/$sf_name"
    mkdir -p $R/dev/vdfont && chmod 755 $R/dev/vdfont || return 0
    sf_sz=$(stat -Lc %s "$sf_src" 2>/dev/null || wc -c < "$sf_src" 2>/dev/null)
    sf_mounted=0
    chmod a+r "$sf_src" 2>/dev/null || true
    if [ -r "$sf_src" ] && touch "$sf_dst" && mount --bind "$sf_src" "$sf_dst" 2>/dev/null; then
        mount -o remount,ro,bind "$sf_dst" 2>/dev/null || true
        if [ "$(stat -Lc %s "$sf_dst" 2>/dev/null || wc -c < "$sf_dst" 2>/dev/null)" = "$sf_sz" ]; then   # 真的绑上了（不是那个空占位文件）
            sf_mode=$(stat -c '%a' "$sf_dst" 2>/dev/null)
            if [ -n "$sf_mode" ]; then
                case "$sf_mode" in *[4567]) sf_mounted=1 ;; esac
            else
                case "$(ls -ld "$sf_dst" 2>/dev/null | awk '{print $1}')" in ???????r*) sf_mounted=1 ;; esac
            fi
        fi
        [ "$sf_mounted" = 1 ] || umount "$sf_dst" 2>/dev/null || true
    fi
    if [ "$sf_mounted" != 1 ]; then
        rm -f "$sf_dst" 2>/dev/null || true
        if cp "$sf_src" "$sf_dst" 2>/dev/null && chmod 644 "$sf_dst" 2>/dev/null &&
           [ "$(stat -Lc %s "$sf_dst" 2>/dev/null || wc -c < "$sf_dst" 2>/dev/null)" = "$sf_sz" ]; then
            sf_mounted=1
        else
            rm -f "$sf_dst" 2>/dev/null || true
        fi
    fi
    if [ "$sf_mounted" = 1 ]; then
        mount --bind $W/sysfont/fonts.xml $R/system/etc/fonts.xml && return 0
        umount "$sf_dst" 2>/dev/null || true
        rm -f "$sf_dst" 2>/dev/null || true
    fi
    echo "veradroid: system font $sf_src not mounted, stock fonts" >&2
    return 0
}
hosts_prepare() {     # 屏蔽微信读书 RDelivery/RConfig 热更新域名（不动 weread.qq.com / i.weread.qq.com）
    _hs=$R/system/etc/hosts
    [ -f "$_hs" ] || return 0
    cp "$_hs" "$W/hosts" 2>/dev/null || return 0
    for _hd in rdelivery.qq.com p.rdelivery.qq.com t.rdelivery.qq.com content.rconfig.qq.com t.rconfig.qq.com; do
        grep -q "[[:space:]]$_hd\$" "$W/hosts" 2>/dev/null || echo "0.0.0.0 $_hd" >> "$W/hosts"
    done
    chmod 644 "$W/hosts" 2>/dev/null || true
}
hosts_mount() {
    [ -s "$W/hosts" ] && [ -f "$R/system/etc/hosts" ] || return 0
    mount --bind "$W/hosts" "$R/system/etc/hosts" 2>/dev/null || true
}
sysbin_wrap_mount() {   # 容器里（run_in_ns），/dev 的 tmpfs 建好之后、换根之前
    # 两个系统程序换成 boot/ 里的小脚本（原因写在脚本里）：
    #   dex2oat：应用自己（DexClassLoader / 插件框架）编 /data 下的代码时只做 verify-at-runtime，不用 speed；
    #   cmd：应用自己跑的 "cmd package compile ..."（自己给自己强制重编）不执行。
    # 真的程序复制到 /dev/vdbin（不能 bind：Android init 把根设成 shared，后面绑在 /system/bin/dex2oat 上的包装会传播到
    # 同一个 peer 的 bind 上，包装 exec 自己死循环；测试机 实测）。SYSBIN_WRAP=off 关掉。
    [ "${SYSBIN_WRAP:-on}" = off ] && return 0
    for sw_n in dex2oat cmd; do
        [ -f $VD/boot/$sw_n-wrap.sh ] && [ -x $R/system/bin/$sw_n ] || continue
        mkdir -p $R/dev/vdbin || return 0
        if cp $R/system/bin/$sw_n $R/dev/vdbin/$sw_n && cp $VD/boot/$sw_n-wrap.sh $R/dev/vdbin/$sw_n-wrap &&
            chmod 755 $R/dev/vdbin/$sw_n $R/dev/vdbin/$sw_n-wrap &&
            mount --bind $R/dev/vdbin/$sw_n-wrap $R/system/bin/$sw_n; then :
        else
            rm -f $R/dev/vdbin/$sw_n $R/dev/vdbin/$sw_n-wrap
            echo "veradroid: $sw_n wrapper not mounted" >&2
        fi
    done
    return 0
}
# AlarmManager 的定时器（docs/host-settings.md 第 5 节“时钟”）：Android 7.1 的 libandroid_servers.so 建 5 个 timerfd，其中两个用
# CLOCK_REALTIME_ALARM / CLOCK_BOOTTIME_ALARM，要 CAP_WAKE_ALARM；7.1 的 zygote 不给 system_server 这个权限（8.0 才加），
# timerfd_create 返回 EPERM，AlarmManager 退回“Falling back to a handler”：所有闹钟改用一个按 uptime 计时的 Handler 消息，
# 非唤醒和唤醒闹钟共用一条消息、后排的把前面的顶掉，休眠的时间也不算。结果：TIME_TICK 晚几分钟到几小时才到
# （测试机：TIME_TICK 过期 22 分钟还没发，下一条唤醒闹钟在 10 小时后），状态栏和应用里的时钟停着（1.00 用户反馈“时间还是不对”），
# 应用的定时任务也一样。镜像修好之前（android/small-patches.py），开机前把这个库的副本改两处再绑上去：
#   1. 时钟表 {REALTIME_ALARM, REALTIME, BOOTTIME_ALARM, BOOTTIME, MONOTONIC, REALTIME} 里的两个 *_ALARM 换成不要权限的
#      REALTIME / BOOTTIME（休眠时不叫醒 Kindle：休眠归 Kindle 的 powerd；醒来后照样马上到期）；
#   2. epoll 的 EPOLLWAKEUP 去掉（movt r5,#0x2000 换成 nop.w）：Android 冻结时到期的定时器不在内核里挂着唤醒源、挡住休眠。
# 只在两处的原字节完全对上时才改（1.00 的 pw6 / 32 位镜像都在同一个偏移），对不上（已修好的镜像、别的版本）就什么都不做。
# ALARM_FIX=0 关掉。
ALARMFIX_LIB=system/lib/libandroid_servers.so
ALARMFIX_TAB=154856; ALARMFIX_TAB_OLD=080000000000000009000000070000000100000000000000; ALARMFIX_TAB_NEW=000000000000000007000000070000000100000000000000
ALARMFIX_EPW=52736;  ALARMFIX_EPW_OLD=c2f20005; ALARMFIX_EPW_NEW=aff30080
alarmfix_hex() { dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null | od -An -v -tx1 | tr -d ' \n'; }
alarmfix_put() { printf "$(awk -v s="$3" 'BEGIN{h="0123456789abcdef";s=tolower(s);for(i=1;i<=length(s);i+=2){v=(index(h,substr(s,i,1))-1)*16+index(h,substr(s,i+1,1))-1;printf "\\%03o",v}}')" | dd of="$1" bs=1 seek="$2" conv=notrunc 2>/dev/null; }
alarmfix_prepare() {   # 宿主侧，container_start 里、启动容器之前：$W/alarmfix/lib.so = 改好的副本（不改镜像里的文件：它和回退用的旧镜像是硬链接）
    rm -rf $W/alarmfix
    [ "${ALARM_FIX:-1}" = 0 ] && return 0
    af_src=$R/$ALARMFIX_LIB; [ -f "$af_src" ] || return 0
    [ "$(alarmfix_hex "$af_src" $ALARMFIX_TAB 24)" = $ALARMFIX_TAB_OLD ] && [ "$(alarmfix_hex "$af_src" $ALARMFIX_EPW 4)" = $ALARMFIX_EPW_OLD ] || return 0
    mkdir -p $W/alarmfix && cp "$af_src" $W/alarmfix/lib.so || { rm -rf $W/alarmfix; return 0; }
    alarmfix_put $W/alarmfix/lib.so $ALARMFIX_TAB $ALARMFIX_TAB_NEW; alarmfix_put $W/alarmfix/lib.so $ALARMFIX_EPW $ALARMFIX_EPW_NEW
    if [ "$(alarmfix_hex $W/alarmfix/lib.so $ALARMFIX_TAB 24)" = $ALARMFIX_TAB_NEW ] && [ "$(alarmfix_hex $W/alarmfix/lib.so $ALARMFIX_EPW 4)" = $ALARMFIX_EPW_NEW ] &&
       [ "$(wc -c < $W/alarmfix/lib.so)" = "$(wc -c < "$af_src")" ]; then
        chmod 644 $W/alarmfix/lib.so; t "alarmfix: AlarmManager timerfd clocks without CAP_WAKE_ALARM"
    else
        rm -rf $W/alarmfix; t "alarmfix: patching the copy failed, AlarmManager left as is"
    fi
    return 0
}
alarmfix_mount() {     # 容器里（run_in_ns），/dev 的 tmpfs 建好之后、换根之前。副本放进 /dev（不和别的绑定共用文件）
    [ -s $W/alarmfix/lib.so ] || return 0
    mkdir -p $R/dev/vdlib && cp $W/alarmfix/lib.so $R/dev/vdlib/libandroid_servers.so && chmod 644 $R/dev/vdlib/libandroid_servers.so &&
        mount --bind $R/dev/vdlib/libandroid_servers.so $R/$ALARMFIX_LIB && mount -o remount,ro,bind $R/$ALARMFIX_LIB 2>/dev/null
    [ "$(alarmfix_hex $R/$ALARMFIX_LIB $ALARMFIX_TAB 24)" = $ALARMFIX_TAB_NEW ] && return 0
    umount $R/$ALARMFIX_LIB 2>/dev/null; rm -f $R/dev/vdlib/libandroid_servers.so
    echo "veradroid: AlarmManager fix not mounted" >&2
    return 0
}
# 输入设备的唤醒源（perf/battery，#427 PW7“19.6 小时掉 56 %、约一半时间处理器醒着”）：Android 7.1 的 EventHub（system_server 的
# InputReader）在 3.5 以上内核给每个输入设备的 fd 加 EPOLLWAKEUP。冻结（屏保、返回 Kindle）以后只要有一个事件进了这些设备
# （veradroid-touch / veradroid-keys、直接绑进去的 gpio-keys 音量 / 翻页键……），内核里以设备节点命名的唤醒源（event3 之类）就一直
# active 到解冻，powerd 进不了休眠。模拟器（pw6-5186）实测：屏保冻结后往 veradroid-keys 写一个按键，event4 唤醒源 22 秒后仍 active；
# PW6 / PW7 诊断包里 wakeup_sources 的 deleted（Android 重启时关掉的这些设备的唤醒源）累计几万到十几万秒，单次最长 10.5 小时。
# system_server 不能去掉 CAP_BLOCK_SUSPEND（zygote capset 失败会中止，见 nocap_mount），改法同 alarmfix：开机前把 libinputflinger.so
# 的副本里 EventHub::openDeviceLocked 的 movt r1,#0x2000（EPOLLIN | EPOLLWAKEUP 的高半字）换成 nop.w，设备 fd 只剩 EPOLLIN。
# 休眠归 Kindle 的 powerd，Android 用不着自己挡休眠。已知的两种镜像（kindle / kindle32，Mini 三种 rootfs 也是这两种）各一个偏移，
# 20 字节上下文完全对上才改；镜像已在源码里修好（android/small-patches.py）或别的版本就什么都不做。EPW_FIX=0 关掉。
EPWFIX_LIB=system/lib/libinputflinger.so
EPWFIX_OFFS="125594 125738"; EPWFIX_OLD=01214246c2f2000143f9cf0a96f86101002808bf; EPWFIX_NEW=01214246aff3008043f9cf0a96f86101002808bf
epwfix_prepare() {     # 宿主侧，container_start 里、启动容器之前：$W/epwfix/lib.so = 改好的副本（不改镜像里的文件）
    rm -rf $W/epwfix
    [ "${EPW_FIX:-1}" = 0 ] && return 0
    ew_src=$R/$EPWFIX_LIB; [ -f "$ew_src" ] || return 0
    ew_off=
    for ew_o in $EPWFIX_OFFS; do [ "$(alarmfix_hex "$ew_src" $ew_o 20)" = $EPWFIX_OLD ] && { ew_off=$ew_o; break; }; done
    [ -n "$ew_off" ] || return 0
    mkdir -p $W/epwfix && cp "$ew_src" $W/epwfix/lib.so || { rm -rf $W/epwfix; return 0; }
    alarmfix_put $W/epwfix/lib.so $ew_off $EPWFIX_NEW
    if [ "$(alarmfix_hex $W/epwfix/lib.so $ew_off 20)" = $EPWFIX_NEW ] && [ "$(wc -c < $W/epwfix/lib.so)" = "$(wc -c < "$ew_src")" ]; then
        chmod 644 $W/epwfix/lib.so; echo $ew_off > $W/epwfix/off; t "epwfix: input devices without EPOLLWAKEUP (frozen Android cannot block suspend)"
    else
        rm -rf $W/epwfix; t "epwfix: patching the copy failed, EventHub left as is"
    fi
    return 0
}
epwfix_mount() {       # 容器里（run_in_ns），/dev 的 tmpfs 建好之后、换根之前
    [ -s $W/epwfix/lib.so ] && [ -s $W/epwfix/off ] || return 0
    ew_off=$(cat $W/epwfix/off)
    mkdir -p $R/dev/vdlib && cp $W/epwfix/lib.so $R/dev/vdlib/libinputflinger.so && chmod 644 $R/dev/vdlib/libinputflinger.so &&
        mount --bind $R/dev/vdlib/libinputflinger.so $R/$EPWFIX_LIB && mount -o remount,ro,bind $R/$EPWFIX_LIB 2>/dev/null
    [ "$(alarmfix_hex $R/$EPWFIX_LIB $ew_off 20)" = $EPWFIX_NEW ] && return 0
    umount $R/$EPWFIX_LIB 2>/dev/null; rm -f $R/dev/vdlib/libinputflinger.so
    echo "veradroid: EventHub EPOLLWAKEUP fix not mounted" >&2
    return 0
}
# ANR 不立刻杀进程（完整版 S1 + S13，android/small-patches.py 的 vdDeferAnr / vdRecentAnr；#421 #389 #384 #391）：镜像设了
# hide_error_dialogs=1，7.1 在“弹不了框”时对任何 ANR 都直接杀进程；512 MB 机型上微信读书冷启动主线程换页卡 10 秒以上，碰上整分钟的
# TIME_TICK 广播超时就被杀（闪退回 Kindle / 面板）。改过的 AppErrors：广播 / 服务超时只记日志（traces、dropbox 照写）不杀，主线程
# 连续 120 秒不处理消息才按原逻辑处理；输入分发超时先等 10 秒看主线程还卡不卡，还卡才按原逻辑；同一进程 10 分钟内再次 ANR 只记一行
# logcat，不再整套抓 traces / 写 dropbox。都不弹框。Android 里 settings put global vd_anr_grace 0 临时退回原行为（不用重启）。
# Mini 的三套系统镜像（pw6 / k49 / legacy）是同一份 services.jar（带 dex），odex 各自按自己的 boot 镜像编。不重编镜像：
#   services.jar = classes.dex（AppErrors 三个类、SystemService、VdWifi）+ classes2.dex（原 dex，改“清缓存”级别判断的 1 个字节，和让 Mini 也启动 TrustManager 的 2 个字节：没有它，应用读剪贴板 / 长按输入框粘贴会闪退），同名类按顺序先找到补丁里的；
#   services.odex = 镜像自己的 boot 镜像、和镜像里那份完全相同的 dex2oat 命令行编的（同样的命令编原 jar 与镜像里那份逐字节相同）。
# 启动包只带差分（bin/anrfix-*.vdp.gz，bsdiff 算法，约 0.8 MB）和应用差分的 bin/vdpatch（2 KB）；第一次开机从镜像里的原文件
# 拼出来放到 $SYS/anrfix/（约 25 MB，md5 逐个核对），之后每次开机只看镜像文件的大小 / 时间没变就直接用。
# 系统盘是只读的 SquashFS：不改镜像，开机前把两个文件绑到 /system/framework 上（宿主上绑，容器的挂载命名空间照抄；stop 时
# sqsh_umount 卸掉）。只认这几个 md5（别的镜像 / 以后重编过的镜像什么都不做），生成失败或空间不够就照旧用镜像里的。
# ANR_FIX=0（settings.conf）：不绑、删掉 $SYS/anrfix，完全回到镜像原样。生成 / 重编工具：tools/anrfix/。
ANRFIX_JAR_ORIG=e54049aa6b2b7e3f4f207448e244728a; ANRFIX_JAR_NEW=0cbd79af0a45ff774676b8761e77f826
# 家族:镜像里 services.odex 的 md5:换上的 md5
ANRFIX_ODEX="pw6:9b162d134b2be0765809f40b8ddd3b23:d6ae1c6ee8282e3e8b161131ec1c8c9a k49:13eff92241cb75f0d44bb732ff121104:5a513e23d3c593a51961248cab8f5226 legacy:fe6d9bfe87544fb86b18832aa768899c:e68ab5a2762143ceadcdc8e64600514e"
ANRFIX_J=system/framework/services.jar; ANRFIX_O=system/framework/oat/arm/services.odex
anrfix_md5() { md5sum < "$1" 2>/dev/null | cut -c1-32; }
anrfix_unbind() {
    for af_m in "$R/$ANRFIX_O" "$R/$ANRFIX_J"; do
        grep -q " $af_m " "${VD_MOUNTS:-/proc/mounts}" 2>/dev/null && { umount "$af_m" 2>/dev/null || umount -l "$af_m" 2>/dev/null; }
    done
    return 0
}
anrfix_build() {   # $1 = 家族  $2 = 换上的 odex 的 md5。生成 $SYS/anrfix/{services.jar,services.odex,ready}
    af_d=$SYS/anrfix
    rm -rf $af_d $af_d.new
    _af_free=$(df -k "$SYS" 2>/dev/null | awk 'NR == 2 {print $4}')
    case "$_af_free" in ''|*[!0-9]*) _af_free=0 ;; esac
    if [ "$_af_free" -lt "${ANRFIX_RESERVE_KB:-65536}" ]; then t "anrfix: not enough room on the system disk (${_af_free} KB free), image services kept"; return 1; fi
    mkdir -p $af_d.new || return 1
    if gunzip -c $VD/bin/anrfix-jar.vdp.gz | $VD/bin/vdpatch "$R/$ANRFIX_J" $af_d.new/services.jar &&
       gunzip -c $VD/bin/anrfix-$1.vdp.gz | $VD/bin/vdpatch "$R/$ANRFIX_O" $af_d.new/services.odex &&
       [ "$(anrfix_md5 $af_d.new/services.jar)" = $ANRFIX_JAR_NEW ] && [ "$(anrfix_md5 $af_d.new/services.odex)" = "$2" ] &&
       chmod 644 $af_d.new/services.jar $af_d.new/services.odex && sync && mv $af_d.new $af_d; then
        return 0
    fi
    rm -rf $af_d.new $af_d; t "anrfix: building the patched services failed, image services kept"
    return 1
}
anrfix_prepare() {   # 宿主侧，container_start 里、启动容器之前（系统镜像已经挂好）
    af_d=$SYS/anrfix
    if [ "${ANR_FIX:-1}" = 0 ]; then
        anrfix_unbind
        [ -d $af_d ] && { rm -rf $af_d $af_d.new; t "anrfix: ANR_FIX=0, image services.jar / services.odex used as is"; }
        return 0
    fi
    [ -f "$R/$ANRFIX_J" ] && [ -f "$R/$ANRFIX_O" ] || return 0
    grep -q " $R/$ANRFIX_O " "${VD_MOUNTS:-/proc/mounts}" 2>/dev/null && return 0     # 已经绑着（重启 Android、没卸系统镜像）
    # 签名里带上补丁版本：启动包换了新补丁（ANRFIX_JAR_NEW 变了）以后，旧补丁拼出来的那份要重拼，不能接着用
    af_sig="$(stat -c %s.%Y "$R/$ANRFIX_J" "$R/$ANRFIX_O" 2>/dev/null | tr '\n' ' ')$ANRFIX_JAR_NEW"
    if [ -s $af_d/services.jar ] && [ -s $af_d/services.odex ] && [ "$(cat $af_d/ready 2>/dev/null)" = "$af_sig" ]; then :
    else
        [ -x $VD/bin/vdpatch ] && [ -f $VD/bin/anrfix-jar.vdp.gz ] || return 0
        if [ "$(anrfix_md5 "$R/$ANRFIX_J")" != $ANRFIX_JAR_ORIG ]; then
            # 多半是 2026-12-06 换 SquashFS 以前装的老底包（启动包更新换不掉它）：重新运行一次安装脚本就换成新底包，数据保留
            [ -f "$SYS/system.sqsh" ] || : > "$W/base.old"     # 核心进程真的重启过才提示用户（watchdog.sh 记、stop.sh 说）
            rm -rf $af_d; t "anrfix: image services.jar is not the expected version, left as is (jar $(anrfix_md5 "$R/$ANRFIX_J"), $([ -f "$SYS/system.sqsh" ] && echo squashfs || echo "old unpacked base: re-run the installer to refresh it"))"; return 0
        fi
        af_om=$(anrfix_md5 "$R/$ANRFIX_O"); af_fam=; af_new=
        for af_e in $ANRFIX_ODEX; do case "$af_e" in *:$af_om:*) af_fam=${af_e%%:*}; af_new=${af_e##*:} ;; esac; done
        if [ -z "$af_fam" ] || [ ! -f $VD/bin/anrfix-$af_fam.vdp.gz ]; then
            rm -rf $af_d; t "anrfix: image services.odex is not a known version, left as is"; return 0
        fi
        _af_t0=$(cut -d' ' -f1 /proc/uptime 2>/dev/null)
        anrfix_build $af_fam $af_new || return 0
        echo "$af_sig" > $af_d/ready
        t "anrfix: patched services.jar / services.odex ($af_fam) built in $(awk -v a="$_af_t0" '{printf "%.1f", $1 - a}' /proc/uptime 2>/dev/null) s"
    fi
    if mount --bind $af_d/services.jar "$R/$ANRFIX_J" && mount --bind $af_d/services.odex "$R/$ANRFIX_O"; then
        mount -o remount,ro,bind "$R/$ANRFIX_J" 2>/dev/null; mount -o remount,ro,bind "$R/$ANRFIX_O" 2>/dev/null
        t "anrfix: ANRs no longer kill apps right away (patched services bound)"
    else
        anrfix_unbind; t "anrfix: binding the patched services failed, image services kept"
    fi
    return 0
}
# 待机耗电（fix/standby-drain，2026-11-20 PW6 用户“关 Wi-Fi/蓝牙停在微信读书，夜里 10 小时掉 30 %”）：Android 的 healthd 把电池 uevent
# 的 netlink 和周期 timerfd（CLOCK_BOOTTIME_ALARM）用 EPOLLWAKEUP 挂在 epoll 上。Android 冻结（屏保、返回 Kindle）后下一条
# 电池 uevent / 定时器到期就把内核唤醒源（[timerfd] / NETLINK / eventpoll）激活，只有 healthd 下一次 epoll_wait 才放开，
# 冻着就一直挂着：powerd 每次进休眠都在 1 ms 内被打回（"System out of suspend"、"Repeated_unknown_wakeup"），整夜不休眠
# （用户诊断：uptime 和墙上时间一样走，电流 41-56 mA）。测试机 实测冻结 1 秒后 [timerfd] 唤醒源就一直 active 到解冻。
# 修法：bin/vdnocap（tools/vdnocap）绑到 /sbin/healthd 上，去掉 CAP_BLOCK_SUSPEND / CAP_WAKE_ALARM 再 exec 原来的 healthd
# （原文件绑到 /dev/vdlib/healthd.real）：内核对没有 CAP_BLOCK_SUSPEND 的进程悄悄去掉 EPOLLWAKEUP，ALARM 定时器建不起来，
# healthd 只靠 uevent 更新电量。不能对整个容器去掉：zygote 给 system_server capset CAP_BLOCK_SUSPEND，失败就中止。
# 休眠归 Kindle 的 powerd（同 alarmfix）。NOCAP_FIX=0 关掉；文件不全就什么都不做（照旧启动）。
nocap_mount() {        # 容器里（run_in_ns），/dev 的 tmpfs 建好之后、换根之前
    [ "${NOCAP_FIX:-1}" = 0 ] && return 0
    [ -f $VD/bin/vdnocap ] && [ -f $R/sbin/healthd ] && [ ! -L $R/sbin/healthd ] || return 0
    mkdir -p $R/dev/vdlib && cp $VD/bin/vdnocap $R/dev/vdlib/vdnocap && chmod 755 $R/dev/vdlib/vdnocap &&
        : > $R/dev/vdlib/healthd.real && mount --bind $R/sbin/healthd $R/dev/vdlib/healthd.real || {
        umount $R/dev/vdlib/healthd.real 2>/dev/null; rm -f $R/dev/vdlib/vdnocap $R/dev/vdlib/healthd.real; return 0; }
    # 先确认包装能跑起来（静态 ARM 程序；跑不起来时 healthd 是 critical 服务，起不来 init 会重启容器）
    if $R/dev/vdlib/vdnocap /bin/sh -c 'exit 0' 2>/dev/null; then
        mount --bind $R/dev/vdlib/vdnocap $R/sbin/healthd && return 0
    fi
    umount $R/dev/vdlib/healthd.real 2>/dev/null; rm -f $R/dev/vdlib/vdnocap $R/dev/vdlib/healthd.real
    echo "veradroid: healthd capability wrapper not mounted" >&2
    return 0
}
# 网络类型（#837–#840 “正在下载”一直不动）：PW6 的系统镜像比 k49 / legacy 早两天编，里面的以太网服务还对应用报“以太网”。微信读书的
# 自动下载、京东读书等只认 Wi-Fi，就一直排队或当成没网。不重编镜像：镜像里那份是认得的版本时，绑上带补丁的一份
# （字节码和 k49 / legacy 镜像里的相同，按 PW6 自己的 boot 镜像编；做法见 android/small-patches.py 的 TYPE_WIFI 一段）。
# ETH_WIFI=0（settings.conf）：不绑，回到镜像原样。别的镜像 md5 对不上，什么都不做。
ETHWIFI_O=system/framework/oat/arm/ethernet-service.odex
ETHWIFI_ORIG=7f7ebed7143876963ece87f7429034f6; ETHWIFI_NEW=171482c27b6d033cc0649bdeee54c8b2
ethwifi_md5() { [ -f "$1" ] && md5sum < "$1" 2>/dev/null | cut -c1-32; }
ethwifi_prepare() {
    ew_f=$SYS/ethwifi.odex
    if [ "${ETH_WIFI:-1}" = 0 ]; then
        grep -q " $R/$ETHWIFI_O " "${VD_MOUNTS:-/proc/mounts}" 2>/dev/null && umount "$R/$ETHWIFI_O" 2>/dev/null
        rm -f "$ew_f"; return 0
    fi
    [ -f "$R/$ETHWIFI_O" ] && [ "$(ethwifi_md5 "$R/$ETHWIFI_O")" = $ETHWIFI_ORIG ] || return 0    # 已经绑着、或者是别的镜像
    if [ "$(ethwifi_md5 "$ew_f")" != $ETHWIFI_NEW ]; then
        [ -f $VD/bin/ethernet-service-wifi.odex.gz ] || return 0
        gunzip -c $VD/bin/ethernet-service-wifi.odex.gz > "$ew_f.new" 2>/dev/null && [ "$(ethwifi_md5 "$ew_f.new")" = $ETHWIFI_NEW ] &&
            chmod 644 "$ew_f.new" && mv -f "$ew_f.new" "$ew_f" || { rm -f "$ew_f.new"; t "net type: unpacking the patched ethernet service failed, image copy kept"; return 0; }
    fi
    if mount --bind "$ew_f" "$R/$ETHWIFI_O"; then
        mount -o remount,ro,bind "$R/$ETHWIFI_O" 2>/dev/null; t "net type: apps see Wi-Fi (patched ethernet service bound)"
    else t "net type: binding the patched ethernet service failed, image copy kept"; fi
    return 0
}
container_start() {
    # Android 本身按原来的 0 起：重启可能是从命令监听 / 看门狗里发起的，它们已经是 -800（host_oom_protect），
    # 不能让 Android 的原生进程（installd 起的 dex2oat 等）也继承成“不能杀”
    echo 0 > /proc/self/oom_score_adj 2>/dev/null
    alarmfix_prepare      # AlarmManager 的 timerfd（run_in_ns 绑进去）
    epwfix_prepare        # EventHub 的输入设备不挂唤醒源（run_in_ns 绑进去）
    anrfix_prepare        # ANR 不立刻杀进程：补丁版 services.jar / services.odex 绑到系统镜像上（宿主上绑，容器照抄）
    ethwifi_prepare       # PW6 镜像：对应用报 Wi-Fi，不报以太网（同上，绑在系统镜像上）
    sysfont_prepare       # 系统字体：生成 $W/sysfont（run_in_ns 绑进去）
    hosts_prepare         # 屏蔽微信读书 RDelivery/RConfig 热更新域名（run_in_ns 绑进去）
    fstrim_defuse
    appdata_owner_fix      # VeraHome 的数据目录所有者要和 packages.list 一致，否则 installd 不让它有数据目录
    type saver_tree_fix >/dev/null 2>&1 && saver_tree_fix     # 屏保文件夹 / 转换缓存的主人（桌面 uid 变了、被 root 动过），saver.sh
    docs_snapshot         # 开机完成后 after_boot 拿它核对 Kindle 书库（docs_verify）
    type media_snapshot >/dev/null 2>&1 && media_snapshot   # 同样记下 VeraDroid-Media 各目录的文件个数（media_verify）
    if [ -f $SYS/data/system/uiderrors.txt ]; then wc -l < $SYS/data/system/uiderrors.txt | tr -d ' ' > $W/uiderr.lines; else echo 0 > $W/uiderr.lines; fi
    if hostns; then
        # 先进 freezer 组再 fork（port of c1f3b033）：以前只 freezer_setup，内核有 cgroup freezer 时“冻结”的是一个空组、Android 在屏保里
        # 照跑。现在的老机型内核（3.0 没有 cgroup、4.1 没有 freezer）都是信号模式（按 chroot_pids 发 SIGSTOP），freezer_enter 不做事；
        # 以后哪个固件的内核带了 freezer，这里就不会再漏。
        freezer_setup && freezer_enter
        setsid unshare -m sh $VD/boot/veradroid.sh --in-chroot "$KFB_TOUCH" "$KFB_KEYS_VIRT" "$KFB_KEYS" </dev/null >>$LOG 2>&1 &
        P=$!                                      # exec 链（unshare -> sh -> pivot_init -> /init）保持同一个 PID
        [ -d $FZ ] && freezer_leave
        _hc_i=0
        while [ $_hc_i -lt 5 ]; do
            kill -0 "$P" 2>/dev/null || { t "container exited early in hostns (pid $P)"; return 1; }
            usleep 200000 2>/dev/null || break
            _hc_i=$((_hc_i + 1))
        done
        echo $P > $W/pid
        echo chroot > $W/mode
        t "container started (mount namespace only, no pid namespace): init=$P"
        return 0
    fi
    # 本进程先进 freezer 组再 fork，容器的进程都在组里；fork 完回到根组
    freezer_setup && freezer_enter
    unshare -m -u -i -n -p -f -- sh $VD/boot/veradroid.sh --in-ns "$KFB_TOUCH" "$KFB_KEYS_VIRT" "$KFB_KEYS" </dev/null >>$LOG 2>&1 &
    UPID=$!
    [ -d $FZ ] && freezer_leave
    P=
    # 每 50 毫秒看一次（以前 200 毫秒），最多仍是 2 秒（同完整版）
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
        read -r P _ < /proc/$UPID/task/$UPID/children 2>/dev/null
        [ -n "$P" ] && break
        usleep 50000
    done
    [ -n "$P" ] || { t "container did not start"; return 1; }
    echo $P > $W/pid
    echo $UPID > $W/unshare.pid
    t "container started: unshare=$UPID init=$P"
}


# 确保容器根下的 /dev/binder 是可打开的字符设备。init 偶发把 tmpfs 盖在节点上，
# 或 bind 失败时只剩普通文件 → 早期服务 SIGABRT（Binder driver could not be opened）。

# 触摸 / 按键节点在容器自己的 /dev 里新建，不再把宿主的节点绑进来：没有 devtmpfs 的老内核（3.0）上，宿主那个节点归 udev 管，
# udev 慢一拍时会把权限改回 0640 root，绑进来的是同一个节点、跟着变，Android（system 用户）打不开，整次启动点哪里都没反应
# （PW2 模拟器上验证过 udev 会改掉；三台 256 MB 机器的日志里有整次启动面板都收不到触摸的）。建不了再退回绑定。
ci_node() { # 容器里的名字  宿主的节点
    _cn=$(cat /sys/class/input/${2##*/}/dev 2>/dev/null)
    case "$_cn" in
        [0-9]*:[0-9]*)
            rm -f "$R/dev/input/$1" 2>/dev/null
            mknod -m 666 "$R/dev/input/$1" c ${_cn%%:*} ${_cn#*:} 2>/dev/null && [ -c "$R/dev/input/$1" ] && return 0 ;;
    esac
    touch "$R/dev/input/$1" && mount --bind "$2" "$R/dev/input/$1"
}
binder_repair() {
    # Prefer repairing inside the live container mount namespace. Doing
    # mount --bind on the host path $R/dev/binder leaves a nested mount under
    # $SYS that stop/storage_umount must clear, or Kindle userstore unmount fails.
    p=$(cat $W/pid 2>/dev/null)
    if [ -n "$p" ] && kill -0 "$p" 2>/dev/null && [ -d /proc/$p/ns/mnt ]; then
        nsenter -t "$p" -m -- /bin/sh -c '
            target=/dev/binder
            if [ -d "$target" ]; then umount "$target" 2>/dev/null; rmdir "$target" 2>/dev/null; fi
            if [ -c "$target" ] && [ -e /dev/vndbinder ]; then chmod 666 "$target" 2>/dev/null; exit 0; fi
            # Inside the container ns, /dev/vndbinder is the host bind (or missing).
            if [ -e /dev/vndbinder ]; then
                chmod 666 /dev/vndbinder 2>/dev/null
                rm -f "$target" 2>/dev/null
                touch "$target"
                mount --bind /dev/vndbinder "$target" || exit 1
                chmod 666 "$target" 2>/dev/null
                [ -c "$target" ] || exit 1
                exit 0
            fi
            exit 1
        ' && return 0
        # fall through to host-path repair if nsenter path failed
    fi
    target=$R/dev/binder
    mkdir -p $R/dev
    if [ -d "$target" ]; then
        umount "$target" 2>/dev/null || true
        rmdir "$target" 2>/dev/null || true
    fi
    if [ -c "$target" ] && [ -e /dev/vndbinder ]; then
        chmod 666 "$target" 2>/dev/null || true
        return 0
    fi
    rm -f "$target" 2>/dev/null || true
    if [ -e /dev/vndbinder ]; then
        chmod 666 /dev/vndbinder
        touch "$target"
        mount --bind /dev/vndbinder "$target" || return 1
        chmod 666 "$target" 2>/dev/null || true
        [ -c "$target" ] || return 1
        return 0
    fi
    return 1
}

# 在新命名空间里执行（由 veradroid.sh --in-ns 调用）
weread_font_mounted() {
    awk -v p="$1" '{ m = $2; gsub(/\\040/, " ", m); if (m == p) { f = 1; exit } } END { exit !f }' "${VD_MOUNTS:-/proc/mounts}" 2>/dev/null
}
weread_sysfont_exclude() {
    case "$1" in
        ''|.*) return 0 ;;
        *[Bb]old*|*[Ii]talic*|*[Oo]blique*|*_[Bb]d*|*_[Ii]t*|*_[Bb][Ii]*|*-[Bb]d*|*-[Ii]t*|*_[Ll]t*|*-[Ll]t*|*[Hh]eavy*|*[Ll]ight*|*[Cc]ond*|*[Dd]isplay*) return 0 ;;
    esac
    return 1
}
weread_sysfont_cjk() {
    weread_sysfont_exclude "$1" && return 1
    case "$1" in
        [Ss][Tt][Ss]ong*|[Ss][Tt][Hh]eiti*|[Ss][Tt][Kk]ai*|[Ss][Tt][Yy]uan*|[Ss][Tt][Ff]angsong*|[Mm][Yy]ing[Hh]ei*|[Mm][Hh]ei*|[Kk]ai[Tt]i*|[Ss]ong[Tt]i*|[Yy]uan[Tt]i*|[Ff]ang[Ss]ong*|[Ww]en[Kk]ai*|[Nn]oto[Ss]erif[Cc][Jj][Kk]*|[Nn]oto[Ss]ans[Cc][Jj][Kk]*) return 0 ;;
    esac
    return 1
}
weread_sysfont_latin() {
    weread_sysfont_exclude "$1" && return 1
    case "$1" in
        [Bb]ookerly*|[Bb]askerville*|[Pp]alatino*|*[Cc]aecilia*|[Aa]mazon*[Ee]mber*|[Gg]eorgia*|[Ff]utura*|[Hh]elvetica*|[Oo]pen[Dd]yslexic*) return 0 ;;
    esac
    return 1
}
weread_font_bind_one() {
    _kf=$1; _wtd=$2
    [ -f "$_kf" ] && [ -r "$_kf" ] && [ -s "$_kf" ] || return 1
    _kfn=${_kf##*/}
    case "$_kfn" in
        ''|.*) return 1 ;;
        *.ttf|*.TTF|*.otf|*.OTF|*.ttc|*.TTC) ;;
        *) return 1 ;;
    esac
    _wt="$_wtd/$_kfn"
    [ -L "$_wt" ] && rm -f "$_wt" 2>/dev/null || true
    if [ -s "$_wt" ] || { [ -e "$_wt" ] && weread_font_mounted "$_wt"; }; then     # 还没有这个文件就不用查挂载表（字体多时省几十次 awk）
        return 1
    fi
    : > "$_wt" 2>/dev/null || return 1
    if mount --bind "$_kf" "$_wt" 2>/dev/null; then
        mount -o remount,ro,bind "$_wt" 2>/dev/null || true
        return 0
    fi
    rm -f "$_wt" 2>/dev/null || true
    return 1
}
weread_fonts_bind() {   # 把用户字体（/mnt/base-us/fonts 优先，兼容单数 /mnt/base-us/font，FB #325）和 Kindle 系统原生字体（/usr/java/lib/fonts）按文件只读 bind 到 WeRead/Fonts（#487）
    # 默认不做（12-31 查 1.9.7 / 2.0.4 / 2.1.2 三个安装包）：微信读书的字体列表是写死的加服务器下发的，根本不读这个目录，挂了也不会出现在
    # 列表里，还在开机路上一个个挂几十个文件。想用自己的字体走“系统字体”（sysfont_*），微信读书里选“系统默认”。以后哪个版本真读了再打开。
    [ "${WEREAD_FONTS_BIND:-0}" = 1 ] || return 0
    _wuser=${VD_USER_FONTS_DIR:-/mnt/base-us/fonts}
    _wuser2=${VD_USER_FONT_ALT_DIR:-/mnt/base-us/font}
    _wsys=${VD_SYS_FONTS_DIR:-/usr/java/lib/fonts}
    _wtd=$R/data/media/0/WeRead/Fonts
    if { [ ! -d "$_wuser" ] || [ -L "$_wuser" ]; } && { [ ! -d "$_wuser2" ] || [ -L "$_wuser2" ]; } && [ ! -d "$_wsys" ] &&
       [ ! -d "${VD_STORE_FONTS_DIR:-$R/data/media/0/Fonts}" ]; then
        return 0
    fi
    mkdir -p "$_wtd" 2>/dev/null || return 0
    chmod 777 "$R/data/media/0/WeRead" "$_wtd" 2>/dev/null || true
    for _wf in "$_wtd"/*; do
        [ -L "$_wf" ] && rm -f "$_wf" 2>/dev/null || true
        if [ -f "$_wf" ] && [ ! -s "$_wf" ] && ! weread_font_mounted "$_wf"; then
            rm -f "$_wf" 2>/dev/null || true
        fi
    done
    _wf_n=0
    # 用户自己的字体：字体商店下载的（Android 的 Fonts）、Kindle 的 fonts/ 和 font/，再加它们下面一层子文件夹（很多人按类分开放）。
    # 以前最多 16 个、不看商店目录和子文件夹：#810 #811 的用户有十几个字体，按名字排在后面的（正在用的那个）接不进去，也没有任何提示。
    _wf_max=${WEREAD_FONT_MAX:-64}; case "$_wf_max" in ''|*[!0-9]*) _wf_max=64 ;; esac
    _wf_more=0
    for _wud in "${VD_STORE_FONTS_DIR:-$R/data/media/0/Fonts}" "$_wuser" "$_wuser2"; do
        [ -d "$_wud" ] && [ ! -L "$_wud" ] || continue
        for _kf in "$_wud"/* "$_wud"/*/*; do
            case "$_kf" in *.ttf|*.TTF|*.otf|*.OTF|*.ttc|*.TTC) ;; *) continue ;; esac
            if [ "$_wf_n" -ge "$_wf_max" ]; then _wf_more=1; break; fi
            weread_font_bind_one "$_kf" "$_wtd" && _wf_n=$((_wf_n + 1))
        done
    done
    [ "$_wf_more" = 0 ] || t "weread fonts: more than $_wf_max user fonts, the rest is not offered to WeRead"
    _wf_s=0
    if [ -d "$_wsys" ]; then
        for _kf in "$_wsys"/*; do
            [ "$_wf_s" -ge 24 ] && break
            weread_sysfont_cjk "${_kf##*/}" || continue
            weread_font_bind_one "$_kf" "$_wtd" && _wf_s=$((_wf_s + 1))
        done
    fi
    # #666：Kindle 的圆体、楷体不在系统字体目录（那里中文只有黑体和宋体），是在 Kindle 里另外下载的字体包：镜像挂在
    # /var/local/font/mnt/<语言>_font/，字体在它的 fonts/ 里（STYuanMedium / STKaiMedium 等）。用户下载过才有；
    # 文件名规则和上面一样（只接中日韩那几种，粗体不接），和系统字体合计仍不超过 24 个。
    # 位置是走查读固件脚本和清单得出的，模拟器里没有下载过的字体包，没有实测。
    for _wdd in "${VD_DL_FONTS_DIR:-/var/local/font/mnt}"/*/fonts; do
        [ -d "$_wdd" ] && [ ! -L "$_wdd" ] && [ ! -L "${_wdd%/fonts}" ] || continue     # 挂载点那一层和 fonts 本身都不能是软链
        for _kf in "$_wdd"/*; do
            [ "$_wf_s" -ge 24 ] && break
            weread_sysfont_cjk "${_kf##*/}" || continue
            weread_font_bind_one "$_kf" "$_wtd" && _wf_s=$((_wf_s + 1))
        done
    done
    if [ -d "$_wsys" ]; then
        for _kf in "$_wsys"/*; do
            [ "$_wf_s" -ge 24 ] && break
            weread_sysfont_latin "${_kf##*/}" || continue
            weread_font_bind_one "$_kf" "$_wtd" && _wf_s=$((_wf_s + 1))
        done
    fi
}
run_in_ns() {
    TOUCH=$1 KEYS=$2 PTKEYS=$3
    # HOSTNS=1：由 veradroid.sh --in-chroot 调用（没有命名空间，挂载直接做在宿主上，stop.sh 负责卸掉）
    # legacy：HOSTNS 也在私有挂载命名空间里（unshare -m）。老固件的 mount 不认 --make-rprivate，3.0 内核默认就是私有传播，失败没关系。
    mount --make-rprivate / 2>/dev/null
    # Kindle 书库的挂载点在根下（见 common.sh 的 KLIB_MP）：根马上要变只读，先建好
    [ -f $R/.demo ] || mkdir -p $R$KLIB_MP 2>/dev/null
    [ -f $R/.demo ] || { type media_mkmp >/dev/null 2>&1 && media_mkmp; }   # 书和媒体放在 Kindle 空间：容器根下的挂载点（media.sh）
    mount --rbind $R $R || mount --bind $R $R || exit 1   # pivot_root 要求新根是挂载点；--rbind 保留 $R/system（SquashFS）及子挂载
    DEMO=; [ -f $R/.demo ] && DEMO=1
    [ -z "$DEMO" ] && mount -o remount,ro,bind $R
    # Defense-in-depth: if $R/system was shadowed (e.g. non-recursive bind fallback), re-mount SquashFS inside the container ns
    if [ -z "$DEMO" ] && [ ! -e "$R/system/bin/app_process32" ] && [ ! -e "$R/system/bin/app_process" ] && type sqsh_mount >/dev/null 2>&1; then
        sqsh_mount --in-ns || exit 1
    fi
    [ -d $R/acct ] && mount -t tmpfs -o rw,size=64k tmpfs $R/acct 2>/dev/null || true
    mount -t tmpfs -o nosuid,mode=755 tmpfs $R/dev || exit 1
    for n in null zero full tty random urandom kmsg fuse; do
        [ -e /dev/$n ] && touch $R/dev/$n && mount --bind /dev/$n $R/dev/$n
    done
    # Kindle 自己用 /dev/binder，系统借没人用的 /dev/vndbinder。
    # 没有可用 binder 时 Android 会在开机前几秒连环 SIGABRT（Abort: Binder driver could not be opened）
    # ——用户日志 PW5/KT5 低内存机；必须保证容器里真有可打开的 /dev/binder，否则直接失败。
    binder_ok=
    if [ -e /dev/vndbinder ]; then
        chmod 666 /dev/vndbinder
        # 绑一次不成不马上放弃（k49 模拟器 2026-12-23：touch 刚建好，mount --bind 却报“挂载点不存在”，Android 直接起不来）：
        # 最多试 3 次，每次重建挂载点；还不成就把两头的现状记下来再走后面的退路
        _bd_i=0
        while [ $_bd_i -lt 3 ]; do
            touch $R/dev/binder 2>/dev/null
            if mount --bind /dev/vndbinder $R/dev/binder 2>/dev/null; then binder_ok=1; break; fi
            _bd_i=$((_bd_i + 1))
            usleep 300000 2>/dev/null || sleep 1
        done
        if [ -z "$binder_ok" ]; then
            echo "veradroid: binding /dev/vndbinder failed 3 times: src=$(ls -l /dev/vndbinder 2>&1 | head -1) dst=$(ls -l $R/dev/binder 2>&1 | head -1) dev=$(grep -c " $R/dev " /proc/mounts 2>/dev/null) mount(s)" >&2
        elif [ $_bd_i -gt 0 ]; then
            echo "veradroid: /dev/vndbinder bound on try $((_bd_i + 1))" >&2
        fi
    fi
    # binderfs 回退（部分 5.x 内核）：单独实例，不跟 Kindle 的 /dev/binder 抢。
    if [ -z "$binder_ok" ] && grep -qw binder /proc/filesystems 2>/dev/null; then
        mkdir -p $R/dev/binderfs
        if mount -t binder binder $R/dev/binderfs 2>/dev/null; then
            # binderfs 默认节点名 binder、hwbinder、vndbinder
            if [ -e $R/dev/binderfs/binder ]; then
                ln -sf binderfs/binder $R/dev/binder
                binder_ok=1
            fi
        fi
    fi
    if [ -z "$binder_ok" ] || [ ! -e $R/dev/binder ]; then
        echo "veradroid: no binder device for Android (need /dev/vndbinder or binderfs)" >&2
        exit 1
    fi
    chmod 666 $R/dev/binder 2>/dev/null || true
    # Final: must be a char device, not a plain file/dir covered by tmpfs.
    if [ ! -c $R/dev/binder ]; then
        binder_repair || { echo "veradroid: binder node is not a char device" >&2; exit 1; }
    fi
    [ -z "$HOSTNS" ] && [ -e /dev/net/tun ] && { touch $R/dev/tun; mount --bind /dev/net/tun $R/dev/tun; }
    [ -n "$HOSTNS" ] && touch $R/dev/vdchroot      # 系统里的 android_reboot 看到它就不碰 Kindle（见上面 hostns 的说明）
    mkdir -p $R/dev/socket $R/dev/input $R/dev/kfb $R/dev/pts $R/dev/__properties__
    # 内核 < 3.17 没有 memfd：ashmem 退回到这块 tmpfs 上的已删除文件（libcutils/ashmem-dev.c、vdshim.c）
    mkdir -p $R/dev/vdshm && chmod 1777 $R/dev/vdshm
    # udev（PW3 5.16 上有）在 uinput 设备出现后异步建节点、用 0640 root：可能在 input.sh 的 chmod 666 之后才建好，
    # Android 的 InputReader（system 用户）就打不开触摸屏，点哪里都没反应（pw3-5162 模拟器，0.5 实测）。绑进容器前再改一次。
    for d in "$TOUCH" "$KEYS" "$PTKEYS"; do [ -c "$d" ] && chmod 666 "$d" 2>/dev/null; done
    [ -n "$TOUCH" ] && ci_node event0 "$TOUCH"
    [ -n "$KEYS" ]  && ci_node event1 "$KEYS"
    if [ -n "$PTKEYS" ]; then                                                                        # Kindle 的翻页键 kindle-input-pt（用 mknod 建字符节点，避免 bind-mount 在热重载键位表时 EBUSY / 3.0 chroot 无法 umount）
        _ptd=$(cat /sys/class/input/${PTKEYS##*/}/dev 2>/dev/null)
        case "$_ptd" in
            [0-9]*:[0-9]*) mknod -m 666 $R/dev/input/event2 c ${_ptd%%:*} ${_ptd#*:} ;;
            *) touch $R/dev/input/event2; mount --bind "$PTKEYS" $R/dev/input/event2 ;;
        esac
    fi
    [ -n "$KFB_BTKEYS" ] && [ -c "$KFB_BTKEYS" ] && ci_node event3 "$KFB_BTKEYS"   # 蓝牙翻页器桥 veradroid-btkeys（bt.sh）
    [ -n "$KFB_STYLUS" ] && [ -c "$KFB_STYLUS" ] && ci_node event4 "$KFB_STYLUS"   # Wacom / EMR 手写笔（KS3 / Scribe，input.sh，#286）
    mount --bind $X $R/dev/kfb
    # 墨水屏：系统里的显示后端直接写 Kindle 的帧缓冲、发刷新
    [ -e /dev/fb0 ] && { touch $R/dev/fb0; mount --bind /dev/fb0 $R/dev/fb0; }
    mount -t devpts -o mode=620,ptmxmode=666,newinstance devpts $R/dev/pts && ln -s pts/ptmx $R/dev/ptmx

    mount -t proc proc $R/proc || exit 1
    [ -f $W/cmdline ] && mount --bind $W/cmdline $R/proc/cmdline
    # /proc/sys 是整个内核的，不是命名空间的：Android 的 init 会往里写一大批参数（调度、内存、pid_max……），不能让它改 Kindle。
    # 整个只读；net 是 net 命名空间自己的，放开；init 开机必须写 mmap 随机化位数（写不了它就停），只放开这一个。
    if [ -z "$DEMO" ]; then
        [ -z "$HOSTNS" ] && mount --bind $R/proc/sys/net $R/proc/sys/net    # chroot 模式下 net 就是 Kindle 的：一起只读
        mount --rbind $R/proc/sys $R/proc/sys && mount -o remount,ro,bind $R/proc/sys
        f=vm/mmap_rnd_compat_bits; [ -e /proc/sys/$f ] || f=vm/mmap_rnd_bits
        # 4.5 以前的内核（PW4 / Oasis 3 / 3.0 机型）没有这个设置；系统的 init 已打补丁，文件不存在时跳过
        if [ -e /proc/sys/$f ]; then
            mount --bind /proc/sys/$f $R/proc/sys/$f && mount -o remount,rw,bind $R/proc/sys/$f || { echo "cannot open $f"; exit 1; }
        fi
        for f in sysrq-trigger cpu/alignment; do
            [ -e "$R/proc/$f" ] && mount --bind "$R/proc/$f" "$R/proc/$f" && mount -o remount,ro,bind "$R/proc/$f"
        done
    fi
    mount -t sysfs -o ro sysfs $R/sys || exit 1
    # 内核编进了 SELinux 但没加载策略：系统绝不能碰宿主的 SELinux，盖一层只读空目录
    for d in sys/fs/selinux sys/fs/bpf sys/fs/pstore sys/kernel/tracing; do
        [ -d $R/$d ] && mount -t tmpfs -o ro,size=4k tmpfs $R/$d
    done
    # 过滤假 Battery 设备（如 KT7 的 battery_info 把额定容量 1040 mAh 填在 capacity 且无 status），
    # 避免 Android healthd 误用它覆盖真实电量计（如 bd71827_bat）。完整版同一段的移植
    _psy_has_st=
    for _bp in $R/sys/class/power_supply/*; do
        [ "$(cat "$_bp/type" 2>/dev/null)" = Battery ] && [ -r "$_bp/status" ] && { _psy_has_st=1; break; }
    done
    for _bp in $R/sys/class/power_supply/*; do
        [ "$(cat "$_bp/type" 2>/dev/null)" = Battery ] || continue
        _bcap=$(cat "$_bp/capacity" 2>/dev/null)
        case "$_bcap" in ''|*[!0-9]*) _bcap= ;; esac
        if { [ -n "$_bcap" ] && [ "$_bcap" -gt 100 ] 2>/dev/null; } || { [ -n "$_psy_has_st" ] && [ ! -r "$_bp/status" ]; }; then
            mount -t tmpfs -o ro,size=4k tmpfs "$_bp" 2>/dev/null || true
        fi
    done
    # 电量镜像：安卓看到的电量 / 充电和 Kindle 桌面一样（status.sh batmirror_setup，#409）
    type batmirror_setup >/dev/null 2>&1 && batmirror_setup "$R"
    # BatteryStatsService 的 KernelWakelockReader 每隔几分钟读 /proc/wakelocks 或 /d/wakeup_sources（/d -> /sys/kernel/debug）；
    # 文件不存在会触发 KernelWakelockReader Slog.wtf，0 字节空文件又会触发 BatteryStatsImpl "All kernel wakelocks had time of zero / were set stale"
    # Slog.wtf（用户诊断 实证：dropbox 积压百余份 wtf）。先 rw 挂载 tmpfs 写入表头+1 条静态占位记录再 remount ro（busybox mount 不支持 ro->remount,rw），双路彻底静音且保持宿主 debugfs 隔离。
    if [ -d $R/sys/kernel/debug ]; then
        if mount -t tmpfs -o rw,size=4k tmpfs $R/sys/kernel/debug; then
            if [ ! -e /proc/wakelocks ]; then
                printf 'name\tactive_count\tevent_count\twakeup_count\texpire_count\tactive_since\ttotal_time\tmax_time\tlast_change\tprevent_suspend_time\nveradroid\t1\t0\t0\t0\t0\t1\t0\t0\t0\n' > $R/sys/kernel/debug/wakeup_sources 2>/dev/null && \
                    chmod 444 $R/sys/kernel/debug/wakeup_sources 2>/dev/null || true
            fi
            mount -t tmpfs -o remount,ro,size=4k tmpfs $R/sys/kernel/debug 2>/dev/null || mount -o remount,ro $R/sys/kernel/debug 2>/dev/null || true
        fi
    fi

    if [ -n "$DEMO" ]; then
        # 演示根：借宿主的 busybox、库、FBInk 和字体（只读）
        for d in bin lib usr/lib; do mkdir -p $R/$d; mount --bind /$d $R/$d; mount -o remount,ro,bind $R/$d; done
        mkdir -p $R/opt $R/fonts $R/tmp
        touch $R/opt/fbink; mount --bind "$FBINK" $R/opt/fbink
        mount --bind /usr/java/lib/fonts $R/fonts
    else
        mkdir -p $SYS/data && mount --bind $SYS/data $R/data && mount -o remount,bind,nosuid,nodev,noatime $R/data
        # WeRead tmpfs xlog inside container mount ns (keep cache on real ext4 so StatFs(getCacheDir()) reports full free space and cache/dataImage persists)
        if [ "${SINGLE_APP:-}" = "com.tencent.weread.eink" ] && [ -d "$R/data/data/com.tencent.weread.eink" ] && [ ! -L "$R/data/data/com.tencent.weread.eink" ]; then
            _wx_ug=$(stat -c '%u:%g' "$R/data/data/com.tencent.weread.eink" 2>/dev/null)
            _wx_u=${_wx_ug%%:*}; _wx_g=${_wx_ug#*:}
            case "$_wx_u:$_wx_g" in
                [0-9]*:[0-9]*)
                    case "$_wx_u$_wx_g" in *[!0-9]*) ;; *)
                        if [ ! -L "$R/data/data/com.tencent.weread.eink/files" ] && [ ! -L "$R/data/data/com.tencent.weread.eink/files/xlog" ]; then
                            mkdir -p "$R/data/data/com.tencent.weread.eink/files/xlog" 2>/dev/null || true
                            chown "$_wx_u:$_wx_g" "$R/data/data/com.tencent.weread.eink/files" "$R/data/data/com.tencent.weread.eink/files/xlog" 2>/dev/null || true
                            chmod 0700 "$R/data/data/com.tencent.weread.eink/files" "$R/data/data/com.tencent.weread.eink/files/xlog" 2>/dev/null || true
                            if ! grep -q " $R/data/data/com.tencent.weread.eink/files/xlog tmpfs " /proc/mounts 2>/dev/null; then
                                mount -t tmpfs -o "size=8m,mode=0700,uid=$_wx_u,gid=$_wx_g" tmpfs "$R/data/data/com.tencent.weread.eink/files/xlog" 2>/dev/null || true
                            fi
                        fi ;;
                    esac ;;
            esac
        fi
        mkdir -p $R/data/cache                       # 根里的 /cache 是指向 /data/cache 的符号链接
        # 存储：Android 里的 /sdcard 和 /storage/emulated/0 都指向 data/media/0（没有 sdcard 守护进程，直接绑）；
        # Kindle 自己的书库（documents）也绑进来，传书网页上传到“Kindle 书库”就直接出现在 Kindle 里。
        mkdir -p $R/data/media/0/Books $R/data/local/tmp
        chmod 777 $R/data/media $R/data/media/0 $R/data/media/0/Books $R/data/local/tmp 2>/dev/null
        swgl="$R/data/local/tmp/vd_swgl.list"
        if [ ! -f "$swgl" ] && [ -f "$R/system/etc/vd_swgl.list" ]; then cp "$R/system/etc/vd_swgl.list" "$swgl" 2>/dev/null || true; fi
        if [ -f "$swgl" ]; then
            for _pkg in com.jd.app.reader.pro com.jingdong.app.reader; do
                grep -qx "$_pkg" "$swgl" 2>/dev/null || printf '%s\n' "$_pkg" >> "$swgl"
            done
            if grep -qx "app.reeden.eink" "$swgl" 2>/dev/null; then
                sed -i '/^app\.reeden\.eink$/d' "$swgl" 2>/dev/null || true
            fi
            chmod 644 "$swgl" 2>/dev/null || true
        fi
        upload_dir_fix 2>/dev/null     # 安装包暂存目录：Android 开机前就准备好（common.sh）
        # Kindle 的 documents 属于它自己的框架用户、权限 755：Android 应用（传书网页）写不进去，“传到 Kindle 书库”报 Permission denied。
        # 给其他用户加上写权限（FUSE 那一侧的 /mnt/us/documents 本来就是 777）。
        [ -d /mnt/base-us/documents ] && chmod o+rwx /mnt/base-us/documents 2>/dev/null
        # 绑在 /data 外面（$R$KLIB_MP），/data/media/0/KindleLibrary 是指过去的符号链接（common.sh 的 klib_link，2026-11-13 事故：
        # Android 的 installd 递归删 /data/media/0 时穿过了以前直接绑在那里的 documents）。链接弄不好就不绑：宁可 Android 里看不到书库。
        # legacy：这个 bind 在 unshare -m 的私有挂载命名空间里，容器的进程全死后随命名空间消失；stop.sh 再按 $R 下的挂载兜底卸一遍。
        # 只在模拟器上验证过的机型（$VD/tested = emulator-only）：默认不把 Kindle 书库绑进 Android——这些机型没有真机验证，
        # Android 里的任何意外都碰不到用户的书（设置里 KLIB_BIND=ro 可只读挂载、KLIB_BIND=1 可读写挂载）。KindleLibrary 链接照建，默认指向空目录。
        KLIB_SKIP=; [ "$(cat $VD/tested 2>/dev/null)" = emulator-only ] && [ "${KLIB_BIND:-0}" != 1 ] && [ "${KLIB_BIND:-0}" != ro ] && KLIB_SKIP=1
        [ -n "$KLIB_SKIP" ] && echo "veradroid: emulator-only model: Kindle library not bound into Android" >&2
        if [ -z "$KLIB_SKIP" ] && [ -d /mnt/base-us/documents ] && [ -d $R$KLIB_MP ]; then
            if klib_link $R/data; then
                mount --bind /mnt/base-us/documents $R$KLIB_MP
                # Kindle 买的书的侧边数据（Downloads）和词典在 Android 里只读（common.sh 的 klib_protect，同完整版 2.0.80；#183）
                [ "${KLIB_BIND:-0}" != ro ] && type klib_protect >/dev/null 2>&1 && klib_protect $R$KLIB_MP
                if [ "${KLIB_BIND:-0}" = ro ]; then
                    mount -o remount,ro,bind $R$KLIB_MP 2>/dev/null || { umount $R$KLIB_MP 2>/dev/null; echo "veradroid: ro bind failed, Kindle library NOT bound" >&2; }
                fi
            else echo "veradroid: KindleLibrary link not in place, Kindle library NOT bound into Android" >&2; fi
        fi
        type media_mount >/dev/null 2>&1 && media_mount   # 用户开启的书 / 媒体目录（VeraDroid-Media）：vfat 在才绑，不在就盖一层只读空目录（media.sh）
        # Kindle 自带字体（宋体/黑体/Bookerly 等）只读绑进 Android，阅读器可以直接选，不复制、不打包
        mkdir -p $R/data/media/0/KindleFonts $R/data/media/0/Fonts
        [ -d /usr/java/lib/fonts ] && mount --bind /usr/java/lib/fonts $R/data/media/0/KindleFonts
        mkdir -p $VD/fonts 2>/dev/null   # 用户放字体的文件夹（Kindle 存储 veradroid-mini/fonts，#424 面板“系统字体”会列出来）
        [ -d $VD/fonts ] && mount --bind $VD/fonts $R/data/media/0/Fonts
        # 挂载 Kindle 原生用户字体目录（/mnt/base-us/fonts，如京华老宋体），只读绑进 Android 防止写脏或干扰 Kindle 字体索引（社区 #37）
        # 微信读书目录只挂到子目录 /sdcard/WeRead/Fonts/KindleFonts，保证 /sdcard/WeRead/Fonts 本身可写（否则微信读书在线下载字体报 EROFS 失败）；
        # Android FUSE sdcard 守护进程会屏蔽 S_IFLNK 符号链接，因此改用按文件只读 bind-mount（最多 16 个 .ttf/.otf/.ttc）：
        # 0 字节额外磁盘占用，在 FUSE 下以普通文件呈现，且保持 /sdcard/WeRead/Fonts 100% 可写。
        _kuf_dir=
        if [ -d /mnt/base-us/fonts ] && [ ! -L /mnt/base-us/fonts ]; then _kuf_dir=/mnt/base-us/fonts
        elif [ -d /mnt/base-us/font ] && [ ! -L /mnt/base-us/font ]; then _kuf_dir=/mnt/base-us/font
        fi
        if [ -n "$_kuf_dir" ]; then
            mkdir -p $R/data/media/0/KindleUserFonts $R/data/media/0/WeRead/Fonts/KindleFonts 2>/dev/null
            chmod 777 $R/data/media/0/WeRead $R/data/media/0/WeRead/Fonts 2>/dev/null || true
            mount --bind "$_kuf_dir" $R/data/media/0/KindleUserFonts 2>/dev/null && mount -o remount,ro,bind $R/data/media/0/KindleUserFonts 2>/dev/null || true
            mount --bind "$_kuf_dir" $R/data/media/0/WeRead/Fonts/KindleFonts 2>/dev/null && mount -o remount,ro,bind $R/data/media/0/WeRead/Fonts/KindleFonts 2>/dev/null || true
        fi
        if [ "$_kuf_dir" = /mnt/base-us/fonts ] && [ -d /mnt/base-us/font ] && [ ! -L /mnt/base-us/font ]; then
            mkdir -p $R/data/media/0/KindleUserFont 2>/dev/null
            mount --bind /mnt/base-us/font $R/data/media/0/KindleUserFont 2>/dev/null && mount -o remount,ro,bind $R/data/media/0/KindleUserFont 2>/dev/null || true
        fi
        weread_fonts_bind
        chmod 777 $R/data/media/0/Fonts 2>/dev/null
        sysfont_mount        # 系统字体（SYSTEM_FONT）：上面 sysfont_prepare 准备好的才绑
        hosts_mount          # 容器 /etc/hosts（屏蔽微信读书 RDelivery/RConfig 热更新域名）
        sysbin_wrap_mount    # dex2oat / cmd 的包装（boot/*-wrap.sh）
        alarmfix_mount       # AlarmManager 的 timerfd（alarmfix_prepare 改好的副本）
        nocap_mount          # healthd 不带 CAP_BLOCK_SUSPEND / CAP_WAKE_ALARM（冻结时不挂唤醒源，待机能休眠；4.1 内核，3.0 内核没有 EPOLLWAKEUP）
        epwfix_mount         # EventHub 不给输入设备加 EPOLLWAKEUP（epwfix_prepare 改好的副本）
        # /sdcard -> /storage/self/primary -> /storage/emulated/0. vold/FUSE
        # replaces /storage/emulated and filters by sdcard_rw group; KOReader
        # then gets EACCES on books. Drop that FUSE view and bind the ext4
        # media directory directly, so normal app permissions apply.
        umount -l $R/storage/emulated 2>/dev/null
        mkdir -p $R/storage/emulated/0
        mount --bind $R/data/media/0 $R/storage/emulated/0
    fi
    # 新根是只读的，put_old 必须是根里已有的目录：Android 的根里有个空的 /mnt，旧根临时挂在那儿，由 pivot_init（静态）卸掉。
    # Android 的 init 第一阶段会加载 SELinux 策略（对宿主内核的操作！）并重新挂 /dev。必须直接走第二阶段：
    # 它不加载策略，用我们准备好的 /dev。演示系统的 init 是普通脚本。
    if [ -n "$DEMO" ]; then
        mkdir -p $R/old
        cd $R && pivot_root . old && cd / && umount -l /old && rmdir /old 2>/dev/null
        exec /init
    fi
    # 启动镜像（boot.art / boot*.oat，约 70 MB）编在 0x70000000 起。老机型的内核是 2G/2G 分割（CONFIG_VMSPLIT_2G，用户空间到
    # 0x7f000000），默认的自顶向下 mmap 把 libart.so 这些库放在 0x73xxxxxx–0x77xxxxxx，正好压在启动镜像要的地址上：
    # zygote 开机时 patchoat 重定位崩溃（SIGSEGV），之后每个进程都 "Attempting to fall back to imageless running"
    # （整个框架没有启动镜像，每个进程自己加载初始化所有类），dex2oat 也起不来（"Only the zygote can create the global boot image"），
    # 所有应用都没有 odex、从 apk 边校验边解释（PW4 5.18.1 模拟器：微信读书每次冷启动都 ANR）。
    # 栈不限大小时内核改用自底向上的老布局（库从 TASK_SIZE/3 ≈ 0x2a000000 往上放），0x70000000 一带空出来，重定位和编译都正常。
    # 只影响容器里的进程（Android 的 init 及其子进程继承），不碰 Kindle。docs/legacy-perf.md。
    # 0.8.7 起的镜像把启动镜像编在 0x30000000（ro.vd.artbase）：用默认的自顶向下布局，不改栈限制（vd_art_stack，lib/common.sh）
    if [ ! -e "$R/system/bin/app_process32" ] && [ ! -e "$R/system/bin/app_process" ]; then
        echo "veradroid: FATAL /system is empty (missing app_process; squashfs mount shadowed or failed)" >&2
        exit 1
    fi
    vd_art_stack $R/system/build.prop
    # legacy：HOSTNS 也走 pivot_root（在 unshare -m 的私有挂载命名空间里），不直接 chroot
    exec $VD/bin/pivot_init $R mnt /init --second-stage
}
# stop.sh --stale 的快速路径判断（以前在 stop.sh 里）：上一次退出得干干净净时返回 0。放在这里，veradroid.sh 冷启动时
# 不用再起一个 sh 把 stop.sh 和它的库读一遍就能判断；不干净时照旧调 stop.sh --stale（同完整版 perf/boot-path-x10）。
STALE_KEEP="appprof.pkg auto-update.sh autoupdate.pid bat.logt bat.start bgnice boot.retry docs.before docs.missing gestures inject input.log input-taps.txt poem shutw.log splash.cells splash.last splash.t0 splash.txt ss.pid stop-shutdown.sh submodel tester-watch.sh testwatch.pid tz.android uiderr.lines vdkaf.log"
stale_clean() {
    sc_p=$(cat "${VD_STOP_PIDF:-/tmp/veradroid-mini-stop.pid}" 2>/dev/null); [ -n "$sc_p" ] && kill -0 "$sc_p" 2>/dev/null && return 1
    # 上一次完整退出时 $W 里还留着的文件（stop.clean，本脚本最后记下）：完整停止都不收拾它们，--stale 的完整流程也一样不会去碰，
    # 照样算干净。只认上面那张手写的表时，表跟不上新加的状态文件，冷启动常常白走一遍完整的 --stale（完整版 perf/resume 移植）。
    # 512 MB 机型返回 Kindle 时冻结（settings.sh mini_freeze_return_ok）不经过本脚本，不记清单；冻着时 $W/frozen 在，也走不到这里的快速路径。
    sc_list=; [ -f $W/stop.clean ] && sc_list=" $(tr '\n' ' ' < $W/stop.clean) "
    for sc_f in $(ls -A $W 2>/dev/null); do
        for sc_k in starting stop.clean $STALE_KEEP; do case "$sc_f" in $sc_k) continue 2 ;; esac; done
        case "$sc_list" in *" $sc_f "*) continue ;; esac
        return 1
    done
    awk -v r="$R" -v s="$SYS/" '$2 == r || index($2, r "/") == 1 || index($2, s) == 1 { f = 1 } END { exit f }' "${VD_MOUNTS:-/proc/mounts}" || return 1
    [ -d $FZ ] && return 1
    [ -e "${VD_ADBKEYS:-$SYS/data/misc/adb/adb_keys}" ] && return 1
    [ -z "$(pgrep -f "^unshare -m -u -i -n -p -f -- sh .*--in-ns" 2>/dev/null)" ] || return 1
    [ -z "$(pgrep -f "^[^ ]*slirp4netns .*--api-socket $W/slirp.sock" 2>/dev/null)" ] || return 1
    [ -z "$(chroot_pids)" ] || return 1
    return 0
}
