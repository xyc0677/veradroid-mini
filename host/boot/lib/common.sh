# SPDX-License-Identifier: GPL-3.0-or-later
# 公共定义。所有模块都 source 这个文件。
# 读小文件不起进程（看门狗一轮里七成的外部命令是 $(cat 小文件)，走查 12-25）。每个用到的文件自己带一份定义：有的库会被单独引用。
# fis <文件> <值>：文件第一行等于这个值（代替 [ "$(cat f 2>/dev/null)" = v ]）；rd <变量> <文件>：第一行读进变量，读不了时变量为空并返回 1。
fis() { _fi=; [ -r "$1" ] && { read -r _fi < "$1"; } 2>/dev/null; [ "$_fi" = "$2" ]; }
rd() { eval "$1="; [ -r "$2" ] || return 1; { read -r "$1" < "$2"; } 2>/dev/null; return 0; }
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH; export PATH   # 系统自带的 curl/tar 优先：越狱工具或插件装的 curl 可能没有根证书（HTTPS 全部失败）
# 老机型内核是 2G/2G 分割：默认的自顶向下 mmap 把 libart.so 放在 0x73xxxxxx，压在启动镜像和 ART 堆要的地址上。容器里的进程
# 由 container.sh 用 ulimit -s unlimited 换成自底向上的布局；宿主进容器跑的 am / pm / settings / input / monkey（app_process）
# 也得一样，否则启动镜像重定位以后它们全部 "non_moving_space_mem_map ... overlaps with existing map (libart.so)" 中止
# （PW4 模拟器：一次开机 10 个 tombstone）。宿主脚本都 source 这个文件，在这里设一次，子进程继承；Kindle 自己的服务由 upstart 起，不受影响。
# 0.8.7 起的镜像（ro.vd.artbase=0x30000000，启动镜像编在 0x30000000）不用改：自顶向下的库够不着那里，反而自底向上的布局
# （库从 0x2a000000 往上放）会压上去。所以按镜像选：带 ro.vd.artbase 的用默认 8 MB 栈（自顶向下），老镜像照旧 unlimited。
# 镜像没挂上（还没启动）时按老镜像处理；容器 init（container.sh）、adb_sh、ashell.sh 在真正起 Android 进程前按当时的镜像再定一次。
vd_art_stack() {   # [build.prop]
    case "$(uname -r)" in 3.*|4.1.*) ;; *) return 0 ;; esac
    if grep -q '^ro.vd.artbase=' "${1:-/mnt/base-us/system/veradroid-mini/rootfs/system/build.prop}" 2>/dev/null; then ulimit -s 8192 2>/dev/null
    else ulimit -s unlimited 2>/dev/null; fi
}
vd_art_stack
VD=${VD:-/mnt/base-us/veradroid-mini}          # 程序目录（一律走 ext4 的 /mnt/base-us，不走 /mnt/us 的 FUSE）
SYS=/mnt/base-us/system/veradroid-mini          # 数据：rootfs、data、日志、设置（书库不扫 system/）
SYSTEM_IMG=/mnt/base-us/veradroid-mini-sys.img   # vfat /mnt/base-us 上的 ext4 系统盘（PW5 等）
# 日志 / 标记 / 备份的位置（veradroid/logs、state、backup）和根目录旧文件的搬迁：tidy.sh
[ -f "$VD/boot/lib/tidy.sh" ] && . "$VD/boot/lib/tidy.sh"
# 更新前备份的设置和“已备份的数据”（列出 / 删除）：backup.sh
[ -f "$VD/boot/lib/backup.sh" ] && . "$VD/boot/lib/backup.sh"
# 书和媒体放在 Kindle 的大空间里（VeraDroid-Media，用户自己开关；docs/media-on-kindle.md）：media.sh
VM_NEEDS_NS=1   # 3.0 内核（hostns）上 Android 在宿主进不去的私有挂载命名空间里：开机后叠不了可写层，那种机型不提供这个功能（media.sh vm_ns_ok）
VM_STYLE=bind   # legacy 也用挂载点（和 pw6 / k49 一样）：data/media/0/<目录> 是挂载点。符号链接那种做法（link）在老机型上用不了：Android 的 /sdcard 走 sdcard 守护进程（FUSE），它不认符号链接（读链接直接 ENOSYS），应用在 /sdcard/Books 里什么都看不到（r110 门测在 3.0 / 4.1 模拟器上实测）
[ -f "$VD/boot/lib/media.sh" ] && . "$VD/boot/lib/media.sh"
# 有的机型（KT6，eink-emulator 实测）loop 节点只有 /dev/loop/N，没有 /dev/loopN，`mount -o loop` 找不到空闲设备。
# 先试 mount -o loop，不行就自己挑一个空闲节点用 busybox losetup 绑定。
# 3.0 内核：ext3 的用户扩展属性（user.*）只有带 user_xattr 挂载才有；PW2 5.12 固件的 mkfs.ext3 不把它写进超级块的默认挂载选项
# （PW3 5.16 的会）。没有它时 Android 的 PackageManager 每次开机给 /data/user_de/0 打 user.serial 失败（getxattr ENOTSUP），
# 当成“用户目录坏了”整个删掉——而 user_de/0 是指向 /data/data 的链接，于是所有应用的数据都被删光
# （pw2-5122 模拟器实测：DownloadProvider 打不开数据库、android.process.media 反复崩溃、错误对话框挡住返回键）。
# 2026-12-07：去掉 barrier=0（12-05 加的）。loop-on-vfat 关了写屏障，强制重启（长按电源键很常见）时 ext4 日志会乱序落盘，
# 微信读书 / PackageManager 数据库可能损坏、e2fsck 修不回来；noatime + commit=60 保留。
LOOPOPT_TURBO=rw,noatime,nodiratime,commit=60
LOOPOPT=rw,noatime,nodiratime
LOOPOPT_BASE=rw,noatime
case "$(uname -r)" in 3.*)
    LOOPOPT_TURBO=rw,noatime,nodiratime,commit=60,user_xattr
    LOOPOPT=rw,noatime,nodiratime,user_xattr
    LOOPOPT_BASE=rw,noatime,user_xattr ;;
esac
# 2026-12-08 站长决定：老机型（3.x / 4.1 内核，loop-on-vfat + 老 eMMC）恢复 barrier=0。12-07 去掉后老机型普遍反馈“更新后卡出翔”
# （KPW3 / KO3 / KPW2，巡检 #9）：写屏障让每次 fsync 都强制刷盘。代价：长按电源键强制重启时有小概率写坏数据。新机型（4.9+）保持写屏障。
case "$(uname -r)" in 3.*|4.1.*) LOOPOPT_TURBO="$LOOPOPT_TURBO,barrier=0" ;; esac
_lm_log() { type t >/dev/null 2>&1 && t "storage: mounted $1 ($2)" || true; }
_vd_log() { type t >/dev/null 2>&1 && t "vdloop: $*" >&2 || true; }   # stderr: vdloop_attach 的 stdout 是设备名
# 系统盘走 vdloop 模块（tools/kmod/vdloop/README.md）。3.0 / 3.10 / 4.1 内核的 loop 没有直读写：缓冲方式的 loop 让系统盘的每一页在
# 页缓存里存三份（ext4、vfat 上的镜像文件、loop0 下的 eMMC 分区）。vdloop 挂载时向 vfat 要来镜像的块位置，Android 的读写直接发到
# 这些扇区：模式 1 发给 loop0（少镜像文件那一份），模式 2 核对过数据后直接发给 eMMC 分区（三份只剩 ext4 自己那一份，也不再经过
# loop0 的工作线程）。挂着时镜像对别人只读、删不掉、截不短（块位置不会变）；卸下时把 vfat 和分区上镜像那段的旧缓存都丢掉。
# 开关在系统盘外面（要在挂载之前知道）：$VD/state/loop-kmod 写 0 关掉（环境变量 LOOP_KMOD 优先），默认开（0.4.58 起）。
# 4.4 以后的内核用自带的 LOOP_SET_DIRECT_IO（memory.sh loopdio_on），不走这里。
# 挂了 vdloop 却连续两次没开到 boot completed（afterboot 清 loop-kmod.pending）：自动关掉开关，退回普通 loop。
vdloop_ko() {
    _vk_r=$(uname -r); _vk_v=$(uname -v)
    # extra/<uname -r>/<套件>/vdloop.ko：套件目录里的 uname-v 有这台内核的 `uname -v`（整行相同）才用（kmod.sh 同样的规则；
    # 这时 kmod.sh 还没 source）
    for _vk_d in $VD/boot/kmod/extra/$_vk_r/*/; do
        [ -f "${_vk_d}vdloop.ko" ] || continue
        # 套件的 uname-v 在 OTA 的 boot/kmod 里，或者只在离线包的 $VD/kmod 里（5.16 / 5.17 固件的 7 个套件，kmod.sh 也从这两处找 binder）
        for _vk_s in $VD/boot/kmod/$_vk_r/$(basename "$_vk_d")/uname-v $VD/kmod/$_vk_r/$(basename "$_vk_d")/uname-v; do
            [ -f "$_vk_s" ] && grep -qxF -- "$_vk_v" "$_vk_s" 2>/dev/null && { echo "${_vk_d}vdloop.ko"; return 0; }
        done
    done
    # 3.0.35 的通用套件（PW3 配置，离线包 $VD/kmod/3.0.35-lab126/ 下没有 uname-v）：只靠 vermagic，insmod 自己核对
    [ -f "$VD/boot/kmod/extra/$_vk_r/vdloop.ko" ] && { echo "$VD/boot/kmod/extra/$_vk_r/vdloop.ko"; return 0; }
    return 1
}
# 开关打开、内核是 3.0 / 3.10 / 4.1、模块在（或能加载）
vdloop_on() {
    # 默认开（3.0 / 4.1 从 0.4.58，3.10 / KT3 从 0.4.59：06ddb86 修好了 3.10 开机时的写回挂起）：state/loop-kmod 没写过就当 1；
    # 写 0（或 LOOP_KMOD=0）关掉
    _vm_def=1
    _vm_on=${LOOP_KMOD:-$(cat "$VD/state/loop-kmod" 2>/dev/null)}
    [ "${_vm_on:-$_vm_def}" = 1 ] || return 1
    case "$(uname -r)" in 3.0.*|3.10.*|4.1.*) ;; *) return 1 ;; esac
    grep -q '^vdloop ' /proc/modules && return 0
    _vm_k=$(vdloop_ko) || { _vd_log "no module for $(uname -r) $(uname -v)"; return 1; }
    insmod "$_vm_k" 2>/dev/null || { _vd_log "insmod ${_vm_k#$VD/} failed"; return 1; }
}
# vdloop_attach 文件：挂到一个空闲的 loopdN，成功时输出设备节点。文件在 /mnt/base-us 的 vfat 上（不在系统盘里）时
# 试模式 2：/mnt/base-us 所在 loop 的后端分区和偏移（模块自己核对数据，对不上就留在模式 1）
vdloop_attach() {
    _va_s=
    for _va_x in /sys/block/loopd[0-9]*; do fis "$_va_x/loop/vd_mode" 0 && { _va_s=$_va_x; break; }; done
    [ -n "$_va_s" ] || { _vd_log "no free device for $1"; return 1; }
    _va_d=/dev/${_va_s##*/}
    [ -b "$_va_d" ] || { _va_mm=$(cat $_va_s/dev); mknod "$_va_d" b ${_va_mm%%:*} ${_va_mm##*:} 2>/dev/null; }
    [ -b "$_va_d" ] || return 1
    _va_lo=
    case "$1" in "$SYS"/*) ;; /mnt/base-us/*)
        if [ "${LOOP_KMOD_DIRECT:-1}" = 1 ]; then
            _va_b=$(awk '$2 == "/mnt/base-us" {print $1}' /proc/mounts | tail -1)
            case "$_va_b" in /dev/loop/[0-9]*) _va_b=loop${_va_b##*/} ;; /dev/loop[0-9]*) _va_b=${_va_b##*/} ;; *) _va_b= ;; esac
            if [ -n "$_va_b" ]; then
                _va_bk=$(cat /sys/block/$_va_b/loop/backing_file 2>/dev/null); _va_of=$(cat /sys/block/$_va_b/loop/offset 2>/dev/null)
                [ -b "$_va_bk" ] && [ -n "$_va_of" ] && _va_lo="$_va_bk $_va_of"
            fi
        fi ;;
    esac
    echo "$1${_va_lo:+ $_va_lo}" > $_va_s/loop/vd_attach 2>/dev/null || { _vd_log "attach $1 failed: $(dmesg | grep vdloop | tail -1)"; return 1; }
    echo "$_va_d"
}
vdloop_mount() { # img dir
    [ "$1" = "$SYSTEM_IMG" ] || return 1
    _vm_p=$(tr -cd '0-9' < "$VD/state/loop-kmod.pending" 2>/dev/null); _vm_p=${_vm_p:-0}
    # 默认开以后 state/loop-kmod 常常不存在：只要没被关掉（不是 0）就算开着，连续两次开不到 boot completed 照样自动关
    if [ "$_vm_p" -ge 2 ] 2>/dev/null && [ "$(cat "$VD/state/loop-kmod" 2>/dev/null || echo 1)" != 0 ]; then
        echo 0 > "$VD/state/loop-kmod" 2>/dev/null; rm -f "$VD/state/loop-kmod.pending"
        _vd_log "$_vm_p starts in a row did not finish booting, switched off (state/loop-kmod=0)"; return 1
    fi
    vdloop_on || return 1
    _vm_d=$(vdloop_attach "$1") || return 1
    _vm_s=/sys/block/${_vm_d##*/}
    for _vm_fs in ext4 ext3; do
        for _vm_o in "$LOOPOPT_TURBO" "$LOOPOPT" "$LOOPOPT_BASE"; do
            if mount -t $_vm_fs -o "$_vm_o" "$_vm_d" "$2" 2>/dev/null; then
                [ "$ST_START" = 1 ] && echo $((_vm_p + 1)) > "$VD/state/loop-kmod.pending" 2>/dev/null
                _lm_log "$2" "vdloop mode $(cat $_vm_s/loop/vd_mode) ${_vm_d##*/}, $(cut -d' ' -f1 $_vm_s/loop/vd_extents) extents: $_vm_fs $_vm_o"
                return 0
            fi
        done
    done
    losetup -d "$_vm_d" 2>/dev/null
    _vd_log "mount of $1 failed, back to the normal loop"
    return 1
}
loop_mount() { # img dir
    vdloop_mount "$1" "$2" && return 0
    if mount -o "loop,$LOOPOPT_TURBO" "$1" "$2" 2>/dev/null; then
        _lm_log "$2" "turbo: $LOOPOPT_TURBO"; return 0
    elif mount -o "loop,$LOOPOPT" "$1" "$2" 2>/dev/null; then
        _lm_log "$2" "noatime: $LOOPOPT"; return 0
    elif mount -o "loop,$LOOPOPT_BASE" "$1" "$2" 2>/dev/null; then
        _lm_log "$2" "base: $LOOPOPT_BASE"; return 0
    elif mount -o loop "$1" "$2" 2>/dev/null; then
        _lm_log "$2" "plain"; return 0
    fi
    for d in /dev/loop/[0-9]* /dev/loop[0-9]*; do
        [ -b "$d" ] || continue
        losetup "$d" >/dev/null 2>&1 && continue      # 已占用
        losetup "$d" "$1" 2>/dev/null || continue
        if mount -t ext4 -o "$LOOPOPT_TURBO" "$d" "$2" 2>/dev/null; then
            _lm_log "$2" "ext4 turbo: $LOOPOPT_TURBO ($d)"; return 0
        elif mount -t ext4 -o "$LOOPOPT" "$d" "$2" 2>/dev/null; then
            _lm_log "$2" "ext4 noatime: $LOOPOPT ($d)"; return 0
        elif mount -t ext4 -o "$LOOPOPT_BASE" "$d" "$2" 2>/dev/null; then
            _lm_log "$2" "ext4 base: $LOOPOPT_BASE ($d)"; return 0
        elif mount -t ext4 "$d" "$2" 2>/dev/null; then
            _lm_log "$2" "ext4 plain ($d)"; return 0
        elif mount -t ext3 -o "$LOOPOPT_TURBO" "$d" "$2" 2>/dev/null; then
            _lm_log "$2" "ext3 turbo: $LOOPOPT_TURBO ($d)"; return 0
        elif mount -t ext3 -o "$LOOPOPT" "$d" "$2" 2>/dev/null; then
            _lm_log "$2" "ext3 noatime: $LOOPOPT ($d)"; return 0
        elif mount -t ext3 -o "$LOOPOPT_BASE" "$d" "$2" 2>/dev/null; then
            _lm_log "$2" "ext3 base: $LOOPOPT_BASE ($d)"; return 0
        elif mount -t ext3 "$d" "$2" 2>/dev/null; then
            _lm_log "$2" "ext3 plain ($d)"; return 0
        fi
        losetup -d "$d" 2>/dev/null
    done
    return 1
}
# 系统盘镜像当前挂在哪些 loop 设备上（/sys/block/loopN/loop/backing_file）
img_loops() {
    for b in /sys/block/loop*/loop/backing_file; do
        case "$(cat "$b" 2>/dev/null)" in *veradroid-mini-sys.img) d=${b%/loop/backing_file}; echo "${d##*/}" ;; esac
    done
}
loop_dev() { # loopN -> 设备节点（有的机型只有 /dev/loop/N）
    n=${1#loop}
    [ -b /dev/loop$n ] && echo /dev/loop$n || echo /dev/loop/$n
}
# 占着系统盘镜像（这些 loop 上的文件系统）的进程：打开的文件、当前目录、根目录、映射的程序 / 库。一行一个 pid（不含自己和祖先）。
img_holders() { # loopN...
    ih_maps=; ih_devs=
    for l in "$@"; do
        d=$(cat /sys/block/$l/dev 2>/dev/null) || continue
        ma=${d%%:*}; mi=${d##*:}
        ih_maps="$ih_maps $(printf '%02x:%02x' $ma $mi)"
        ih_devs="$ih_devs $(printf '%x' $(( (ma << 8) | (mi & 255) | ((mi & ~255) << 12) )))"
    done
    [ -n "$ih_maps" ] || return 0
    ih_anc=" $$ "; a=$$
    while [ -n "$a" ] && [ "$a" -gt 1 ] 2>/dev/null; do a=$(awk '/^PPid:/ {print $2}' /proc/$a/status 2>/dev/null); ih_anc="$ih_anc$a "; done
    for d in /proc/[0-9]*; do
        n=${d#/proc/}
        case "$ih_anc" in *" $n "*) continue ;; esac
        h=
        for x in $ih_maps; do grep -q " $x " $d/maps 2>/dev/null && { h=1; break; }; done
        if [ -z "$h" ]; then
            for f in $d/cwd $d/root $d/fd/*; do
                fd=$(stat -L -c %D "$f" 2>/dev/null) || continue
                case " $ih_devs " in *" $fd "*) h=1; break ;; esac
            done
        fi
        [ -n "$h" ] && echo "$n"
    done
}
# BEGIN vd_swap_orphan
# 系统盘被延迟卸载（umount -l）时它上面的交换文件还开着：/proc/swaps 里只剩盘内的相对路径（如 /vdswap.img），按这个路径
# swapoff 找不到文件，没有任何进程占着盘，loop 却一直摘不掉，下次安装 / 启动报“无法挂载系统镜像”（#448/#450，KPW4 491 MB）。
# 办法同安装器的 vd_sys_reclaim（S21）：把同一个 loop 再挂到临时目录（内核给的是同一个文件系统），从那里 swapoff，再卸掉临时目录。
# vd_swap_orphan_off <镜像文件名> [日志命令]：只处理“路径已不存在”的交换文件、只看后备文件名是这个镜像的 loop；
# 返回 0 = 没有剩下这样的交换文件。独立的一段（不依赖 common.sh），stop / 修复脚本里各有一份一样的（tests 里核对一致）
vd_swap_orphan_off() {
    so_img=$1; so_lg=${2:-:}
    # 同一棵摘下来的树上还有嵌套 loop（S24 / #456：插 USB 时 Kindle 把整个 /mnt/base-us 摘走，system.sqsh 的 loopd1 只剩盘内相对路径
    # /system.sqsh）：它开着系统盘里的文件（vdloop 模式 1 还直接用着系统盘的块设备），系统盘的 loop 就一直摘不掉、也没有任何进程占着。
    # 只摘“路径已不存在”的 *.sqsh、上面没挂文件系统的（Kindle 自己的 sqsh 路径都在）。
    for so_b in /sys/block/loop*/loop/backing_file; do
        so_f=; read -r so_f < "$so_b" 2>/dev/null || continue
        case "$so_f" in /*.sqsh|/*.sqsh.new) [ -e "$so_f" ] && continue ;; *) continue ;; esac
        so_x=${so_b%/loop/backing_file}; so_x=${so_x##*/}
        so_dv=/dev/$so_x; [ -b "$so_dv" ] || so_dv=/dev/loop/${so_x#loop}
        grep -q "^$so_dv " /proc/mounts 2>/dev/null && continue
        losetup -d "$so_dv" 2>/dev/null && $so_lg "swap orphan: detached nested loop $so_x ($so_f: its disk is no longer mounted)"
    done
    so_gone=
    for so_s in $(awk 'NR > 1 && $2 == "file" { print $1 }' /proc/swaps 2>/dev/null); do
        case "$so_s" in /*) [ -e "$so_s" ] || so_gone="$so_gone $so_s" ;; esac
    done
    [ -n "$so_gone" ] || return 0
    $so_lg "swap orphan: swap files whose disk is no longer mounted:$so_gone"
    so_tm=/tmp/vd-swap-orphan.$$
    for so_b in /sys/block/loop*/loop/backing_file; do
        [ -n "$so_gone" ] || break
        so_f=; read -r so_f < "$so_b" 2>/dev/null || continue
        case "$so_f" in */"$so_img") ;; *) continue ;; esac
        so_x=${so_b%/loop/backing_file}; so_x=${so_x##*/}
        so_dv=/dev/$so_x; [ -b "$so_dv" ] || so_dv=/dev/loop/${so_x#loop}
        mkdir -p "$so_tm" 2>/dev/null || break
        if ! mount "$so_dv" "$so_tm" 2>/dev/null; then rmdir "$so_tm" 2>/dev/null; $so_lg "swap orphan: cannot mount $so_dv again"; continue; fi
        so_left=
        for so_s in $so_gone; do
            if [ -e "$so_tm$so_s" ] && swapoff "$so_tm$so_s" 2>/dev/null; then $so_lg "swap orphan: $so_s on $so_x ($so_f) off"
            else so_left="$so_left $so_s"; fi
        done
        so_gone=$so_left
        umount "$so_tm" 2>/dev/null || umount -l "$so_tm" 2>/dev/null || true
        rmdir "$so_tm" 2>/dev/null || true
    done
    [ -z "$so_gone" ] && return 0
    $so_lg "swap orphan: still on:$so_gone"
    return 1
}
# END vd_swap_orphan
# 系统盘上的交换文件（$SYS/vdswap.img）还开着吗
sys_swap_active() { [ -n "$SYS" ] && awk -v s="$SYS/" 'NR > 1 && index($1, s) == 1 { f = 1 } END { exit !f }' /proc/swaps 2>/dev/null; }
# Android 还在吗：容器 init 还活着，或者还有根目录在系统盘上的进程
android_alive() {
    rd aa_p "$W/pid"; [ -n "$aa_p" ] && kill -0 "$aa_p" 2>/dev/null && return 0
    for aa_d in /proc/[0-9]*; do
        case "$(readlink $aa_d/root 2>/dev/null)" in "$SYS"|"$SYS"/*) return 0 ;; esac
    done
    return 1
}
# 系统盘上的交换文件一次关不掉（#448/#450）：以前接着就延迟卸载系统盘，交换文件就成了只剩相对路径、谁也关不掉的残留，
# loop 一直摘不掉，下次安装 / 启动报“无法挂载系统镜像”。现在先确认 Android 已经停了（最多等 15 秒），放掉页缓存再关，试 3 次。
# 返回 0 = 已经没有开着的；1 = 还开着（调用者不要延迟卸载系统盘：挂着的盘下次启动 / 安装还能正常关掉它）
sys_swap_off_sure() {
    sys_swap_active || return 0
    # 这次停止已经认真试过一轮还关不掉：后面的调用只再试一次，不再等、不再重复记日志（停止流程里会调到两三次）
    if [ -n "${SO_GAVE_UP:-}" ]; then
        for so_s in $(awk -v s="$SYS/" 'NR > 1 && index($1, s) == 1 { print $1 }' /proc/swaps 2>/dev/null); do swapoff "$so_s" 2>/dev/null; done
        sys_swap_active && return 1
        vx_log "swapfile: off on a later try"; rm -f "$W/swapfile.on" 2>/dev/null; return 0
    fi
    so_i=0
    while android_alive && [ $so_i -lt 30 ]; do usleep 500000 2>/dev/null || sleep 1; so_i=$((so_i + 1)); done
    android_alive && vx_log "swapfile: android still running after 15 s, swap file on $SYS left on" && SO_GAVE_UP=1 && return 1
    for so_try in 1 2 3; do
        sync 2>/dev/null; echo 3 > /proc/sys/vm/drop_caches 2>/dev/null
        for so_s in $(awk -v s="$SYS/" 'NR > 1 && index($1, s) == 1 { print $1 }' /proc/swaps 2>/dev/null); do
            if swapoff "$so_s" 2>/dev/null; then vx_log "swapfile: $so_s off (try $so_try, android stopped)"; rm -f "$W/swapfile.on" 2>/dev/null; fi
        done
        sys_swap_active || return 0
        sleep 1
    done
    vx_log "swapfile: still on after 3 tries: $(awk 'NR > 1 { printf "%s(%s used) ", $1, $4 }' /proc/swaps) MemFree=$(awk '/^MemFree/ { print $2 }' /proc/meminfo) kB"
    SO_GAVE_UP=1
    return 1
}
# 停止日志在 /tmp（veradroid.sh 停止前把输出改到 /tmp/veradroid-mini-stop.log：系统盘上的日志会让盘卸不掉）：重启就没了，
# 诊断包里看不到。stop.sh 结束时复制一份尾巴到用户存储 $VD/logs/stop-run.log（诊断包和修复脚本在 /tmp 那份没有时取它）
stoplog_keep() {
    [ -s /tmp/veradroid-mini-stop.log ] && [ -d "$VD/logs" ] || return 0
    tail -c 65536 /tmp/veradroid-mini-stop.log > "$VD/logs/stop-run.log.tmp" 2>/dev/null && mv -f "$VD/logs/stop-run.log.tmp" "$VD/logs/stop-run.log" 2>/dev/null
    return 0
}
# 释放挂在系统盘内部文件的内核级引用（嵌套 loop 如 $SYS/system.sqsh、以及 /proc/swaps 里的 $SYS/vdswap.img）：
# 这些引用都在内核里，不会出现在任何用户进程的 /proc/*/fd 或 maps 中，导致 img_holders 为空却 losetup -d EBUSY（诊断 #619/#620）
img_release_nested() {
    # Unmount any leftover per-file RO font bind-mounts under WeRead/Fonts before detaching loops
    awk '/\/data\/media\/0\/WeRead\/Fonts\// { m=$2; gsub(/\\040/, " ", m); print length(m), m }' /proc/mounts 2>/dev/null | sort -rn | while read -r _ _ir_fm; do
        umount "$_ir_fm" 2>/dev/null || umount -l "$_ir_fm" 2>/dev/null || true
    done
    if [ -n "$SYS" ] && [ -r /proc/swaps ]; then
        awk -v s="$SYS/" 'NR>1 && index($1, s) == 1 {print $1}' /proc/swaps 2>/dev/null | while read -r _ir_sw; do
            [ -n "$_ir_sw" ] || continue
            swapoff "$_ir_sw" 2>/dev/null && t "storage: disabled leftover swapfile $_ir_sw"
        done
    fi
    # 盘已经延迟卸载、交换文件只剩相对路径的（#448/#450）
    vd_swap_orphan_off "${SYSTEM_IMG##*/}" t
    for _ir_bf in /sys/block/loop*/loop/backing_file; do
        [ -r "$_ir_bf" ] || continue
        _ir_f=
        read -r _ir_f < "$_ir_bf" 2>/dev/null || continue
        case "$_ir_f" in
            "$SYS"/*)
                _ir_d=${_ir_bf%/loop/backing_file}; _ir_l=${_ir_d##*/}
                _ir_dev=$(loop_dev "$_ir_l")
                awk -v d="$_ir_dev" -v e="/dev/$_ir_l" '$1 == d || $1 == e {print length($2), $2}' /proc/mounts 2>/dev/null | sort -rn | while read -r _ _ir_m; do
                    umount "$_ir_m" 2>/dev/null || umount -l "$_ir_m" 2>/dev/null || true
                done
                losetup -d "$_ir_dev" 2>/dev/null || losetup -d "/dev/$_ir_l" 2>/dev/null || true
                t "storage: detached nested loop $_ir_l ($_ir_f)" ;;
        esac
    done
    return 0
}
# 用户存储（vfat）上我们自己的 loop：$VD/system.sqsh（旧布局，vdloop 模式 2 或普通 loop）、系统盘镜像。stop.sh 刚卸完挂载那一下
# loop 还忙、摘不掉（kv-5136 模拟器：停止后 loopd0 还挂着 $VD/system.sqsh，过一会儿手动 losetup -d 就好了）。它开着 vfat 上的文件，
# 插 USB 时 Kindle 卸不下 /mnt/base-us（S24 / #456）。没挂文件系统的就摘，最多再试 2 秒。返回 1 = 还有摘不掉的（记进日志）
vd_userstore_loops_release() {
    ul_i=0; ul_left=
    while [ $ul_i -lt 10 ]; do
        ul_left=
        for ul_b in /sys/block/loop*/loop/backing_file; do
            ul_f=; read -r ul_f < "$ul_b" 2>/dev/null || continue
            case "$ul_f" in "$VD"/*|"$SYSTEM_IMG") ;; *) continue ;; esac
            ul_x=${ul_b%/loop/backing_file}; ul_x=${ul_x##*/}; ul_dv=$(loop_dev $ul_x)
            awk -v d="$ul_dv" -v e="/dev/$ul_x" '$1 == d || $1 == e { f = 1 } END { exit !f }' /proc/mounts 2>/dev/null && { ul_left="$ul_left $ul_x(mounted)"; continue; }
            losetup -d "$ul_dv" 2>/dev/null
            [ -n "$(cat "$ul_b" 2>/dev/null)" ] && ul_left="$ul_left $ul_x($ul_f)"
        done
        [ -n "$ul_left" ] || return 0
        ul_i=$((ul_i + 1)); usleep 200000 2>/dev/null || sleep 1
    done
    t "storage: loops on the user store still attached after 2 s:$ul_left"
    return 1
}
# 结束占着系统盘的残留进程、卸掉这些 loop 的残留挂载（只在 Android 没在运行时）。storage_mount 摘 loop 摘不掉时调用。
img_release() { # loopN...
    [ $# -gt 0 ] || return 0
    rd rp "$W/pid"
    if [ -n "$rp" ] && kill -0 "$rp" 2>/dev/null; then t "storage: image still attached and android (pid $rp) is running: not touching it"; return 0; fi
    hl=$(img_holders "$@")
    # 书库启动时这一段还在第一阶段，输出接的是启动器的管道：同时记进系统盘外面的 start.log
    mkdir -p /mnt/base-us/veradroid-mini/logs 2>/dev/null
    { echo "[$(date '+%Y-%m-%d %H:%M:%S')] storage: system image still attached to $*; holders: $(for p in $hl; do printf '%s(%s) ' $p "$(tr '\000' ' ' < /proc/$p/cmdline 2>/dev/null | cut -c1-60)"; done)"; } >> "${VD_START_LOG:-/mnt/base-us/veradroid-mini/logs/start.log}" 2>/dev/null
    for p in $hl; do t "storage: pid $p still holds the system image: $(tr '\000' ' ' < /proc/$p/cmdline 2>/dev/null | cut -c1-120), ending it"; kill -CONT $p 2>/dev/null; kill $p 2>/dev/null; done
    if [ -n "$hl" ]; then
        k=0; while [ $k -lt 20 ]; do a=; for p in $hl; do kill -0 $p 2>/dev/null && a=1; done; [ -n "$a" ] || break; usleep 100000; k=$((k + 1)); done
        for p in $hl; do kill -9 $p 2>/dev/null; done
    fi
    img_release_nested
    for l in "$@"; do
        awk -v d="$(loop_dev $l)" -v e="/dev/$l" '$1 == d || $1 == e {print length($2), $2}' /proc/mounts | sort -rn | while read -r _ m; do
            umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null; t "storage: dropped a leftover mount of the system image at $m"
        done
    done
    [ -n "$hl" ] || t "storage: system image still attached to $* but no process holds it"
    return 0
}
# 系统盘的文件系统自己记着“有错误”（超级块 s_state 的第 2 位，内核发现元数据对不上时写的）
sm_err_flag() {
    _se_b=$(dd if="${1:-$SYSTEM_IMG}" bs=1 skip=1082 count=1 2>/dev/null | od -An -tu1 2>/dev/null | tr -d ' \n')
    case "$_se_b" in ''|*[!0-9]*) return 1 ;; esac
    [ $((_se_b & 2)) != 0 ]
}
# 系统盘还挂着（上次退出没卸掉、更新完直接启动），而它已经记了错误：以前看到挂着就直接用，挂载前的检查修复一直跳过，带着坏的元数据
# 越写越坏（#819 PW5：内核一直报“Data will be lost”，微信读书扫了码也存不下登录，重启 VeraDroid 也好不了）。
# 只在真正启动 Android、没有别的流程在用时：卸下来，让后面照常检查修复再挂。卸不掉就算了，不硬卸。
sm_err_remount() {
    [ -n "$ST_START" ] && [ -z "$ST_OWNER" ] && grep -q " $SYS " /proc/mounts || return 0
    [ -d $W/starting ] && return 0
    _sr_p=$(cat $W/pid 2>/dev/null); [ -n "$_sr_p" ] && kill -0 "$_sr_p" 2>/dev/null && return 0
    _sr_d=$(awk -v m="$SYS" '$2 == m { print $1 }' /proc/mounts | tail -1)
    [ -b "$_sr_d" ] || _sr_d=$SYSTEM_IMG
    sm_err_flag "$_sr_d" || return 0
    [ -n "$(awk -v d="$SYS" 'index($2, d "/") == 1' /proc/mounts)" ] && { t "storage: the system disk has file system errors but is still in use, not repaired this time"; return 0; }
    sync
    for _sr_s in $(awk -v s="$SYS/" 'NR > 1 && index($1, s) == 1 { print $1 }' /proc/swaps 2>/dev/null); do swapoff "$_sr_s" 2>/dev/null; done
    if umount "$SYS" 2>/dev/null; then
        for l in $(img_loops); do losetup -d "$(loop_dev $l)" 2>/dev/null; done
        t "storage: the system disk has file system errors, unmounted to check and repair it"
    else t "storage: the system disk has file system errors but is busy, not repaired this time"; fi
    return 0
}
storage_mount() {
    SM_ERR=; SM_NEED=
    [ -f "$SYSTEM_IMG" ] || return 0
    sm_err_remount
    type sg_premount >/dev/null 2>&1 && sg_premount     # sysgrow.sh：更新后还挂着、又该扩容时先卸下来（只在启动 Android 时）
    if grep -q " $SYS " /proc/mounts; then
        # 安装器（旧版）挂的可能没带 user_xattr：补上（remount 不影响正在用的文件）
        case "$LOOPOPT" in *user_xattr*) grep " $SYS " /proc/mounts | grep -q user_xattr || mount -o remount,user_xattr "$SYS" 2>/dev/null ;; esac
        return 0
    fi
    mkdir -p "$SYS" 2>/dev/null || true
    # 绝不能把同一个镜像挂两次：上次停止时延迟卸载（umount -l）的挂载树如果还被没退干净的进程引用着，
    # 镜像的文件系统实例和它的 loop 设备都还活着，只是 $SYS 上看不到了。这时再挂一次（新的 loop 设备）
    # 就是两个 ext4/ext3 实例同时写一个文件，元数据必坏（PW3 模拟器实测：loop1 和 loop9 同时指向镜像），
    # e2fsck 去修一个还在用的镜像也一样会弄坏它。所以先把残留的 loop 摘掉；摘不掉就不启动。
    i=0
    while [ -n "$(img_loops)" ]; do
        for l in $(img_loops); do losetup -d "$(loop_dev $l)" 2>/dev/null; done
        [ -z "$(img_loops)" ] && break
        # 摘不掉 = 还有进程占着镜像里的文件（上次退出没收干净的子进程、没死透的 Android 进程）。以前只是等 5 秒然后不启动，
        # 而这时 Kindle 界面在前台、提示被书库重画盖掉：用户看到的是“正在打开”之后什么都没有，只有重启 Kindle 才好
        # （pw5-5192 模拟器用一个占着镜像的 loop 复现）。Android 没在运行时，占着我们自己系统盘的只可能是 VeraDroid 的残留：结束它们再摘。
        [ $i = 3 ] && img_release $(img_loops)
        [ $i = 10 ] && img_release_nested
        i=$((i + 1)); [ $i -ge 25 ] && { t "storage: system image still attached to $(img_loops | tr '\n' ' ')(previous run not finished; holders: $(img_holders $(img_loops) | tr '\n' ' '))"; SM_ERR=busy; return 1; }
        usleep 200000
    done
    # 上次调整大小没做完（断电 / 被杀）、或者留了“下次启动时扩容”：先收尾（storage.sh）。别的进程正在调整就不挂。
    if type st_recover >/dev/null 2>&1; then
        st_recover || { t "storage: a resize is in progress, not mounting"; SM_ERR=resize; return 1; }
    fi
    # 系统盘是 vfat 上的一个镜像文件：没电关机、死机、强制重启都可能让它的 ext4/ext3 元数据不一致
    # （KT5 模拟器实测：“block bitmap corrupt … Data will be lost”，日志都写坏了）。挂载前先自动修：
    # -p 只修安全的问题；它说需要人工（退出码 ≥4）时用 -y 全部按默认修，总比带着坏的元数据继续写好。
    # 结果记在 /mnt/base-us/veradroid/logs/fsck.log（系统盘外面，盘坏了也看得到）。
    if command -v e2fsck >/dev/null 2>&1; then
        mkdir -p /mnt/base-us/veradroid-mini/logs 2>/dev/null
        e2fsck -p "$SYSTEM_IMG" >/mnt/base-us/veradroid-mini/logs/fsck.log 2>&1; rc=$?
        if [ $rc -ge 4 ] && type st_short >/dev/null 2>&1 && st_short; then
            echo "-- e2fsck -p rc=$rc, image file shorter than its filesystem" >>/mnt/base-us/veradroid-mini/logs/fsck.log
            st_unshort || return 1
            rc=0
        fi
        if [ $rc -ge 4 ]; then
            echo "-- e2fsck -p rc=$rc, retry with -y" >>/mnt/base-us/veradroid-mini/logs/fsck.log
            e2fsck -y "$SYSTEM_IMG" >>/mnt/base-us/veradroid-mini/logs/fsck.log 2>&1; rc=$?
        fi
        echo "-- $(date) e2fsck rc=$rc" >>/mnt/base-us/veradroid-mini/logs/fsck.log
    fi
    _sm_ok=0
    for _sm_try in 1 2 3; do
        if loop_mount "$SYSTEM_IMG" "$SYS"; then _sm_ok=1; break; fi
        img_release_nested
        for l in $(img_loops); do losetup -d "$(loop_dev $l)" 2>/dev/null || true; done
        usleep 300000 2>/dev/null || sleep 1
    done
    [ "$_sm_ok" = 1 ] || { SM_ERR=${SM_ERR:-mount}; t "storage: could not mount the system image: $(dmesg 2>/dev/null | grep -E 'EXT4-fs|EXT3-fs|loop' | grep -v "as ext3" | tail -2 | tr '\n' ' ')"; return 1; }
    for l in $(img_loops); do
        [ -w "/sys/block/$l/queue/read_ahead_kb" ] && echo "${LOOP_READAHEAD_KB:-64}" > "/sys/block/$l/queue/read_ahead_kb" 2>/dev/null || true
    done
}
# 停完 Android 以后还开着系统盘里东西（工作目录 / 根目录 / 打开的文件，比如继承来的写 $LOG 的输出）的 VeraDroid 宿主进程：
# 预编译工作进程留下的 sleep、看守循环等。不杀掉系统盘就卸不掉（rl-pw4：返回 Kindle 后系统盘一直挂着）。
# 只动 VeraDroid 自己的：命令行里有 $VD/boot/ 的 shell（后台函数的子 shell 命令行和父进程一样），以及 sleep / usleep；
# 不动本脚本和它的祖先（看门狗 / 安装器调 stop.sh 时它们在等我们）。
# ls -l 的输出里有指向 $SYS 本身或 $SYS/ 下面的链接（cwd / root / fd）。双引号里的 \$ 交给 grep 的是 $（行尾锚点），
# 所以“正好等于 $SYS”也算（社区报告以为是字面的美元符：他的复现用的是单引号；tests/legacy-robust-1120-test.sh 按原样核对三种情况）
sys_link_hit() { grep -q -- "-> $SYS\(/\|\$\)"; }
# 这台机器的 grep 能不能在 /proc/*/cmdline（参数之间是 NUL）里找到后面参数里的字符串。结果记在 SK_GREP_NUL
sk_grep_nul() {
    if [ -z "${SK_GREP_NUL:-}" ]; then
        SK_GREP_NUL=no; _vd_uniq sk_u; sk_t=/tmp/.vd-nulprobe.$sk_u
        printf 'sh\000%s/boot/x.sh\000' "$VD" > "$sk_t" 2>/dev/null && grep -q -e "$VD/boot/" "$sk_t" 2>/dev/null && SK_GREP_NUL=yes
        rm -f "$sk_t"
    fi
    [ "$SK_GREP_NUL" = yes ]
}
# 是 VeraDroid 自己的进程（命令行里有 $VD/boot/ 的 shell，或 sleep / usleep）。$1 = NUL 换成空格的命令行
sk_ours() { case "$1" in *"$VD/boot/"*|sleep\ *|usleep\ *|/bin/sleep\ *) return 0 ;; esac; return 1; }
# 候选：sk_ours 可能成立的 cmdline 文件（条件比 sk_ours 宽：^sleep 也收 “sleepX”，只多不少）
sk_cands() { grep -l -e "$VD/boot/" -e '^sleep' -e '^usleep' -e '^/bin/sleep' "$@" 2>/dev/null; }
sys_holders_kill() {
    sk_anc=" $$ "; sk_p=$$
    while [ -n "$sk_p" ] && [ "$sk_p" -gt 1 ] 2>/dev/null; do
        read -r sk_l < /proc/$sk_p/stat 2>/dev/null || break
        sk_l=${sk_l##*) }; set -- $sk_l; sk_p=$2; sk_anc="$sk_anc$sk_p "
    done
    sk_k=
    # 先用一次 grep -l 挑候选，不再对每个进程起一次 tr（单核老机器上一次 fork 约 10 ms，一百多个进程就是一两秒，
    # 社区报告的 PW4 模拟器上整段 20 多秒）。预筛的条件比下面的 case 宽，杀不杀仍按原来的 case + ls 判断，判据不变。
    # grep 要能越过 cmdline 里的 NUL（路径在第二个参数里）：sk_grep_nul 先拿样本试一次，不行就照旧逐个看。
    if sk_grep_nul; then sk_ds=$(sk_cands /proc/[0-9]*/cmdline)
    else sk_ds=$(echo /proc/[0-9]*); fi
    for sk_d in $sk_ds; do
        sk_d=${sk_d%/cmdline}; sk_p=${sk_d#/proc/}
        case "$sk_anc" in *" $sk_p "*) continue ;; esac
        sk_c=$(tr '\000' ' ' 2>/dev/null < $sk_d/cmdline) || continue   # 2>/dev/null 写在 < 前面：进程刚退出时不往日志里刷 can't open
        sk_ours "$sk_c" || continue
        ls -l $sk_d/cwd $sk_d/root $sk_d/fd 2>/dev/null | sys_link_hit || continue
        kill -9 "$sk_p" 2>/dev/null && sk_k="$sk_k $sk_p:$(echo "$sk_c" | cut -c1-60)"
    done
    [ -n "$sk_k" ] && t "stop: killed leftover VeraDroid processes holding the system image:$sk_k"
    return 0
}
storage_umount() {
    sync 2>/dev/null || true
    # 先释放在系统盘内部文件上建立的 swapfile 和嵌套 loop（如 $SYS/system.sqsh），否则 umount $SYS 或 losetup -d 报 EBUSY
    img_release_nested
    # Host-ns leftovers under $SYS (notably after_boot binder_repair bind on
    # $R/dev/binder, or binderfs) keep umount(SYS) busy → Kindle cannot drop
    # userstore (/mnt/us) at shutdown (mntus EBUSY/32) and loop0 needs journal
    # recovery next boot. Drop nested mounts deepest-first before SYS itself.
    awk -v d="$SYS" 'index($2, d "/") == 1 {print length($2), $2}' /proc/mounts | sort -rn | while read _ m; do
        umount -l "$m" 2>/dev/null || true
    done
    # Also exact $SYS may already be gone after lazy nested drops; re-read.
    dev=$(awk -v m="$SYS" '$2==m {print $1}' /proc/mounts | tail -1)
    [ -n "$dev" ] || {
        # Detach any loop still tied to the system image even if mount gone
        for l in $(img_loops); do losetup -d "$(loop_dev "$l")" 2>/dev/null || true; done
        return 0
    }
    # 刚杀掉的容器进程、延迟卸载（umount -l）的挂载要过一会儿才真正放手：立刻 umount 会报 busy，
    # 系统盘就一直挂着，下次启动前的 e2fsck 也跳过了（KT5、PW3 模拟器都实测到）。最多等 5 秒。
    i=0
    while ! umount "$SYS" 2>/dev/null; do
        # Re-drop anything that reappeared / still nested
        awk -v d="$SYS" 'index($2, d "/") == 1 {print length($2), $2}' /proc/mounts | sort -rn | while read _ m; do
            umount -l "$m" 2>/dev/null || true
        done
        i=$((i + 1)); [ $i -ge 25 ] && { t "storage: $SYS still busy, left mounted"; break; }
        usleep 200000
    done
    case "$dev" in /dev/loop*) losetup -d "$dev" 2>/dev/null || true ;; esac
}
# ---- 退出清理：结束这一轮留下的 VeraDroid 进程，卸系统盘失败时找占用者再清（反馈 #437）----
# 以前 stop.sh 只杀“stop.sh 开始之前就在”的、命令行带 $VD/boot/ 的进程（本意是不误杀退出过程中用户又点的启动）。
# 可退出流程自己（旧一轮的 veradroid.sh 和它的子 shell）在 stop.sh 开始以后还会派出子 shell，它们起得晚，被放过了，
# 一直开着 $VD/boot 里的脚本和系统盘上的 $LOG：系统盘卸不掉、loop 摘不掉，插 USB 时 volumd 卸不掉 /mnt/base-us，
# 电脑上是一个打不开的盘，只能强制重启（KPW5 5.19.2 用户自己查出来的）。
# 现在按“是不是新点的启动”分，不再按起来的早晚分：
#   新点的启动 = 命令行是 $VD/boot/veradroid.sh 的入口（不是 --exit / --in-ns / --in-chroot），而且（看 /proc/<pid>/environ，
#   即进程 exec 时的环境，fork 出来的子 shell 和它一样）：
#     · 有 VD_EXIT_WAIT=1：入口发现回 Kindle 还没做完，脱离出去等它（veradroid.sh 开头）；
#     · VD_T0（入口脱离时记下的“点下去的时刻”，/proc/uptime 秒）不早于这次 stop.sh 开始的时刻；
#     · 还没脱离（环境里没有 VERADROID_DETACHED：刚点下，或没有 setsid 的固件）、并且比 stop.sh 起得晚：照旧算新点的。
#   这些和它们的子孙不动；其余命令行带 $VD/boot/ 的进程连同子孙（sleep、lipc-wait-event、timeout……命令行里没有 $VD/boot/，
#   父进程一死被 init 收养，照样开着 $LOG）一律结束。
#   另外不动：调用者自己和祖先（在等这次 stop）、调用者自己派出去的后台任务（framework_start 在后台把 Kindle 的服务起完）。
# vx_mark：stop.sh 一开始调一次，记下开始的时刻
vx_mark() {
    VX_UP=; read -r VX_UP _ < /proc/uptime 2>/dev/null
    VX_ST=$(awk '{print $22}' /proc/$$/stat 2>/dev/null)
}
# 结果同时写进用户存储上的 last-stop.log（系统盘卸了、强制重启以后也看得到；stop.sh 被调用时输出常常是 /dev/null）和内核日志
vx_log() {
    t "$*"
    echo "veradroid: $*" > /dev/kmsg 2>/dev/null
    [ -d "$VD" ] && echo "[$(date '+%F %T') up=$(cut -d' ' -f1 /proc/uptime)] $*" >> "$VD/last-stop.log" 2>/dev/null
    return 0
}
# 读 /proc 时进程可能刚好退出：2>/dev/null 写在 < 前面（dash / busybox sh 先处理 <，报错就漏进日志）
# 进程表：VX_PT=" pid:ppid pid:ppid …"（只用 shell 内建的 read，不为每个进程 fork）
vx_ptab() {
    VX_PT=
    for vx_s in /proc/[0-9]*/stat; do
        { read -r vx_l < "$vx_s"; } 2>/dev/null || continue
        vx_p=${vx_l%% *}; vx_l=${vx_l##*) }
        vx_l=${vx_l#* }; vx_l=${vx_l%% *}
        VX_PT="$VX_PT $vx_p:$vx_l"
    done
}
# $1 的全部子孙（按 VX_PT），追加到 VX_D
vx_desc() {
    vx_q=$1
    while [ -n "$vx_q" ]; do
        set -- $vx_q; vx_c=$1; shift; vx_q=$*
        for vx_e in $VX_PT; do
            [ "${vx_e#*:}" = "$vx_c" ] || continue
            vx_n=${vx_e%%:*}
            case "$VX_D " in *" $vx_n "*) continue ;; esac
            VX_D="$VX_D $vx_n"; vx_q="$vx_q $vx_n"
        done
    done
}
# 是不是退出过程中新点的启动（规则见上）。$1 = pid，$2 = 命令行（NUL 换成空格）
vx_newstart() {
    case "$2" in *"$VD/boot/veradroid.sh"*) ;; *) return 1 ;; esac
    case "$2" in *" --exit"*|*" --in-ns"*|*" --in-chroot"*) return 1 ;; esac
    # 不用跨行的 case 模式 / ${x#*换行…}：老机型的 busybox 1.28 ash 解析不了（整个 common.sh 报 missing '}'，0.9.159 门禁起不来）
    vx_env=$(tr '\000' '\n' 2>/dev/null < /proc/$1/environ)
    printf '%s\n' "$vx_env" | grep -qx 'VD_EXIT_WAIT=1' && return 0
    if printf '%s\n' "$vx_env" | grep -qx 'VERADROID_DETACHED=1'; then
        vx_t=$(printf '%s\n' "$vx_env" | sed -n 's/^VD_T0=//p' | head -n 1)
        if [ -n "$vx_t" ] && [ -n "$VX_UP" ]; then
            awk -v a="$vx_t" -v b="$VX_UP" 'BEGIN { exit !(a + 0 >= b + 0) }'
            return
        fi
        return 1
    fi
    vx_s=$(awk '{print $22}' /proc/$1/stat 2>/dev/null)
    [ -n "$vx_s" ] && [ -n "$VX_ST" ] && [ "$vx_s" -gt "$VX_ST" ] 2>/dev/null
}
# 不能动的：本进程和祖先、本进程的子孙、新点的启动和它的子孙。结果在 VX_SKIP（前后带空格）
vx_skipset() {
    VX_SKIP=" $$ "; vx_a=$$
    while [ -n "$vx_a" ] && [ "$vx_a" -gt 1 ] 2>/dev/null; do
        vx_a=$(awk '/^PPid:/ {print $2}' /proc/$vx_a/status 2>/dev/null); [ -n "$vx_a" ] && VX_SKIP="$VX_SKIP$vx_a "
    done
    VX_D=; vx_desc $$; VX_SKIP="$VX_SKIP${VX_D# } "
    VX_NEW=
    for vx_d in $(grep -l -e "$VD/boot/veradroid.sh" /proc/[0-9]*/cmdline 2>/dev/null); do
        vx_d=${vx_d%/cmdline}; vx_p=${vx_d#/proc/}
        case "$VX_SKIP" in *" $vx_p "*) continue ;; esac
        vx_newstart "$vx_p" "$(tr '\000' ' ' 2>/dev/null < $vx_d/cmdline)" || continue
        VX_NEW="$VX_NEW $vx_p"
    done
    # grep -l 越不过 NUL 的机器（busybox 版本不同）：退回逐个看
    if [ -z "$VX_NEW" ] && ! printf 'sh\000%s/boot/veradroid.sh\000' "$VD" | grep -q -e "$VD/boot/veradroid.sh" 2>/dev/null; then
        for vx_d in /proc/[0-9]*; do
            vx_p=${vx_d#/proc/}
            case "$VX_SKIP" in *" $vx_p "*) continue ;; esac
            vx_newstart "$vx_p" "$(tr '\000' ' ' 2>/dev/null < $vx_d/cmdline)" && VX_NEW="$VX_NEW $vx_p"
        done
    fi
    for vx_p in $VX_NEW; do VX_D=; vx_desc $vx_p; VX_SKIP="$VX_SKIP$vx_p ${VX_D# } "; done
}
# 结束 $VX_K 里的进程：先 SIGCONT（被冻住 / SIGSTOP 的收不到 TERM），TERM，最多等 1 秒，再 KILL
vx_kill() {
    [ -n "$VX_K" ] || return 0
    for vx_p in $VX_K; do kill -CONT $vx_p 2>/dev/null; kill $vx_p 2>/dev/null; done
    vx_i=0
    while [ $vx_i -lt 10 ]; do
        vx_a=; for vx_p in $VX_K; do kill -0 $vx_p 2>/dev/null && { vx_a=1; break; }; done
        [ -n "$vx_a" ] || break
        usleep 100000 2>/dev/null || sleep 1; vx_i=$((vx_i + 1))
    done
    for vx_p in $VX_K; do kill -9 $vx_p 2>/dev/null; done
    return 0
}
vx_cmd() { tr '\000' ' ' 2>/dev/null < /proc/$1/cmdline | cut -c1-${2:-70}; }
# 卸系统盘之前：结束这一轮留下的、命令行带 $VD/boot/ 的进程和它们的子孙（见上）
exit_sweep() {
    vx_ptab; vx_skipset
    VX_K=; vx_root=
    for vx_d in /proc/[0-9]*; do
        vx_p=${vx_d#/proc/}
        case "$VX_SKIP" in *" $vx_p "*) continue ;; esac
        case "$(tr '\000' ' ' 2>/dev/null < $vx_d/cmdline)" in *"$VD/boot/"*) ;; *) continue ;; esac
        VX_K="$VX_K $vx_p"
    done
    vx_root=$VX_K
    VX_D=; for vx_p in $vx_root; do vx_desc $vx_p; done
    for vx_p in $VX_D; do
        case "$VX_SKIP" in *" $vx_p "*) continue ;; esac
        case " $VX_K " in *" $vx_p "*) continue ;; esac
        VX_K="$VX_K $vx_p"
    done
    vx_msg=; for vx_p in $VX_K; do vx_msg="$vx_msg $vx_p:$(vx_cmd $vx_p 50)"; done
    vx_kill
    [ -n "$VX_K" ] && vx_log "stop: ended leftover VeraDroid processes still holding the user store:$vx_msg"
    [ -n "$VX_NEW" ] && vx_log "stop: kept a start the user tapped during the exit:$(for vx_p in $VX_NEW; do printf ' %s' $vx_p; done)"
    return 0
}
# 系统盘还挂着 / loop 还在
storage_held() { grep -q " $SYS " /proc/mounts 2>/dev/null || [ -n "$(img_loops)" ]; }
# 卸系统盘失败以后：找出还开着系统盘或程序目录里文件的进程（cwd / root / 打开的文件 / 映射），记下是谁，是我们的就结束。
# “我们的”：根目录 / 当前目录在系统盘上（容器进程），命令行带 $VD/ 或是 sleep / usleep，或者祖先里有命令行带 $VD/boot/ 的进程。
# 别人的（Kindle 自己的进程开着 $VD 里的文件）、不能动的（调用者和祖先、新点的启动）只记下来，不动。
exit_holders() {
    vx_ptab; vx_skipset
    VX_K=; vx_msg=; vx_other=; vx_kept=
    for vx_d in /proc/[0-9]*; do
        vx_p=${vx_d#/proc/}
        [ "$vx_p" = "$$" ] && continue
        vx_h=$(ls -l $vx_d/cwd $vx_d/root $vx_d/fd 2>/dev/null | grep -- "-> \($SYS\|$VD\)\(/\|\$\)" | head -n 1)
        [ -n "$vx_h" ] || vx_h=$(grep -e " $SYS/" -e " $VD/" $vx_d/maps 2>/dev/null | head -n 1)
        [ -n "$vx_h" ] || continue
        vx_h=${vx_h##*-> }; vx_h=${vx_h##* }
        vx_c=$(vx_cmd $vx_p 60)
        # 不能动的（祖先在等这次 stop、新点的启动、本进程的后台任务）：只记下来
        case "$VX_SKIP" in *" $vx_p "*) vx_kept="$vx_kept $vx_p:$vx_c($vx_h)"; continue ;; esac
        vx_ours=
        case "$(ls -l $vx_d/root $vx_d/cwd 2>/dev/null)" in *"-> $SYS"*) vx_ours=1 ;; esac
        case "$vx_c" in *"$VD/"*|sleep\ *|usleep\ *|/bin/sleep\ *) vx_ours=1 ;; esac
        if [ -z "$vx_ours" ]; then
            vx_a=$vx_p; vx_i=0
            while [ $vx_i -lt 12 ]; do
                vx_a=$(for vx_e in $VX_PT; do [ "${vx_e%%:*}" = "$vx_a" ] && { echo "${vx_e#*:}"; break; }; done)
                case "$vx_a" in ''|0|1) break ;; esac
                case "$(tr '\000' ' ' 2>/dev/null < /proc/$vx_a/cmdline)" in *"$VD/boot/"*) vx_ours=1; break ;; esac
                vx_i=$((vx_i + 1))
            done
        fi
        if [ -n "$vx_ours" ]; then VX_K="$VX_K $vx_p"; vx_msg="$vx_msg $vx_p:$vx_c($vx_h)"
        else vx_other="$vx_other $vx_p:$vx_c($vx_h)"; fi
    done
    vx_kill
    vx_log "stop: system image still held after unmounting; holders ended:${vx_msg:- none}${vx_other:+ | not ours, left alone:$vx_other}${vx_kept:+ | caller / new start, not touched:$vx_kept}"
    return 0
}
# ---- 退出清理 结束 ----
W=/dev/shm/veradroid-mini                       # 运行时状态（tmpfs，重启即消失）
R=$SYS/rootfs                              # 系统根目录
X=$W/kfb                                   # 宿主和系统之间的控制通道，容器里是 /dev/kfb
FZ=$W/freezer/vd                           # freezer cgroup
LOG=$SYS/veradroid.log
FB=/sys/class/graphics/fb0
# vfat /mnt/base-us is mounted noexec on some models; the host binaries live there.
# 在挑 fbink 之前做（noexec 时 -x 检查必然失败）。注意 KT5 模拟器上整包和越狱自带的 fbink 跑 -e 都会段错误，
# 那里退回“无 fbink”是 fbink 自己的问题，显示桥里编进去的 FBInk 库不受影响。
case "$(stat -f -c %T /mnt/base-us 2>/dev/null || true)" in
    vfat|msdos|exfat) mount -o remount,exec /mnt/base-us 2>/dev/null || true ;;
esac
# FBInk：优先用自己带的，否则借 KOReader / 越狱包里的。每个候选都真的跑一次 `-e`（打印屏幕几何）：
# 整包里的是 armhf 动态链接的，老固件（5.16 及以前的 armel 系统）上没有它的动态链接器；PW5 的面板上它还段错误过。
# 跑不起来就换下一个；都不行时显示桥有自己的退路。
FBINK=
fbink_probe() {
    if [ -n "$FBINK" ] && [ -x "$FBINK" ]; then
        "$FBINK" -e >/dev/null 2>&1 && return 0
        FBINK=
    fi
    # MTK 屏（fb0 叫 hwtcon*：PW5 以后）先试 fbink-mtk：底包里的 fbink 不认识 2026 年的 KT7 / PW7，把它们当 i.MX，
    # 发的刷新被驱动拒收（dmesg err cmd:0x4048462e）却返回成功，屏保、开机画面都刷不上屏。fbink-mtk 是补了这些设备号的同一版
    # FBInk，随在线更新的 bin/ 下发；老机型（i.MX）不用它，照旧用底包里的。
    fp_mtk=
    case "$(cat /sys/class/graphics/fb0/name 2>/dev/null)" in hwtcon*) fp_mtk="$VD/bin/fbink-mtk" ;; esac
    for f in $fp_mtk "$VD/bin/fbink" /mnt/us/koreader/fbink /mnt/us/libkh/bin/fbink; do
        [ -x "$f" ] || continue
        if "$f" -e >/dev/null 2>&1; then
            FBINK=$f
            return 0
        fi
    done
    return 1
}
fbink_probe || true
KFONT=
for f in /usr/java/lib/fonts/STHeitiMedium.ttf "$VD/fonts/DroidSansFallback.ttf" /system/fonts/DroidSansFallback.ttf; do
    [ -f "$f" ] && KFONT=$f && break
done
[ -n "$KFONT" ] || KFONT=/usr/java/lib/fonts/STHeitiMedium.ttf
# 方块风格的进度画面（开机画面底部的进度框、回到 Kindle 时的等待画面；安装器里内嵌同一份）
[ -f "$VD/boot/lib/progress.sh" ] && . "$VD/boot/lib/progress.sh"

t() { echo "[$(date +%H:%M:%S) up=$(cut -d' ' -f1 /proc/uptime)] $*"; }
# 分段计时（同完整版 perf_mark）：/dev/shm/vdperf 存在时才写，平时不多起进程。解冻路径每一步都打一行（veradroid.sh vd_thaw），
# 用 tests/thaw_prof 或 grep "perf:" 算各段耗时
perf_mark() { [ -f /dev/shm/vdperf ] && t "perf: $*"; return 0; }
# 关键耗时（S9）：512 MB 机型开机后为省电停了 logd，诊断包里没有 Android 日志，打开应用 / 切换 / 回 Kindle / 再进入 / 唤醒
# 各要多久都量不到。宿主在已有的事件点上记一行到 $W/timing.log（tmpfs，只追加，超过 24 KB 截成后 12 KB），诊断包带上它。
# 不起常驻进程、不加定时器。一行："月-日 时:分:秒 up=开机秒 事件 毫秒ms [说明]"，时间按 /proc/uptime（10 ms 一格）。
# tm_up2ms <"秒.百分秒">：换成毫秒放进 TM_MS（认不出 = 空）。不 fork
tm_up2ms() {
    case "$1" in
        *[!0-9.]*|.*|*.*.*) TM_MS= ;;
        *.[0-9][0-9]) TM_MS=$(( ${1%.*} * 1000 + 1${1#*.} * 10 - 1000 )) ;;
        *) TM_MS= ;;
    esac
}
# TM_NOW = 开机以来的毫秒（读不到 = 空）。不 fork
tm_now() { _tmu=; read -r _tmu _ 2>/dev/null < /proc/uptime; tm_up2ms "$_tmu"; TM_NOW=$TM_MS; }
# tm_put 事件 毫秒 [说明]：记一个已经算好的耗时
tm_put() {
    case "$2" in ''|*[!0-9]*) return 0 ;; esac
    [ -n "$W" ] && [ -d "$W" ] || return 0
    _tmf=$W/timing.log
    if [ -f "$_tmf" ] && [ "$(wc -c < "$_tmf" 2>/dev/null)" -gt 24576 ] 2>/dev/null; then
        tail -c 12288 "$_tmf" 2>/dev/null | sed 1d > "$_tmf.t" 2>/dev/null && mv -f "$_tmf.t" "$_tmf"
    fi
    _tmu=; read -r _tmu _ 2>/dev/null < /proc/uptime
    echo "$(date '+%m-%d %H:%M:%S' 2>/dev/null) up=$_tmu $1 $2ms${3:+ $3}" >> "$_tmf" 2>/dev/null
    return 0
}
# tm_log 事件 起点毫秒 [说明]：从起点到现在。起点不对、或者超过 1 小时（中间睡过 / 起点是别的一回的）不记
tm_log() {
    case "$2" in ''|*[!0-9]*) return 0 ;; esac
    tm_now; [ -n "$TM_NOW" ] || return 0
    [ "$TM_NOW" -ge "$2" ] && [ $((TM_NOW - $2)) -lt 3600000 ] || return 0
    # 计时区间里 Android 被冻结过（屏保、回 Kindle）：这个数不是真实耗时，行尾标 ~frozen，统计时剔除。exit 本身就包含冻结，不标
    _tlf=; case "$1" in exit*) ;; *) read -r _tlf 2>/dev/null < $W/tm.frz ;; esac
    case "$_tlf" in ''|*[!0-9]*) tm_put "$1" $((TM_NOW - $2)) "$3" ;;
        *) if [ "$_tlf" -ge "$2" ]; then tm_put "$1" $((TM_NOW - $2)) "$3 ~frozen"; else tm_put "$1" $((TM_NOW - $2)) "$3"; fi ;;
    esac
}
# 退出（stop.sh / do_exit）和存诊断时把 timing.log 最后 200 行存到用户存储 $VD/logs/timing.log（覆盖写，约 16 KB）：
# $W 是内存盘，闪退 / 重启 Kindle 以后就没了，而那正是最想看的。第一行记 boot_id；换了一次开机（中间重启过）时先把上一次的
# 挪成 timing.prev.log 再写，重启前那一轮不会被新一轮盖掉。这一轮还没有记录（刚重启后的 stop --stale）时什么都不动
tm_save() {
    [ -s "$W/timing.log" ] && [ -n "$VD" ] || return 0
    _tsd=$VD/logs; mkdir -p "$_tsd" 2>/dev/null || return 0
    _tsb=; read -r _tsb 2>/dev/null < /proc/sys/kernel/random/boot_id
    _tso=; [ -f "$_tsd/timing.log" ] && read -r _tso 2>/dev/null < "$_tsd/timing.log"
    [ -n "$_tso" ] && [ "$_tso" != "# boot $_tsb" ] && mv -f "$_tsd/timing.log" "$_tsd/timing.prev.log" 2>/dev/null
    { echo "# boot $_tsb"; tail -n 200 "$W/timing.log"; } > "$_tsd/timing.log.t" 2>/dev/null && mv -f "$_tsd/timing.log.t" "$_tsd/timing.log" 2>/dev/null
    rm -f "$_tsd/timing.log.t" 2>/dev/null
    return 0
}
# 打开 / 切换应用的起点：命令监听收到 "fg 包名"（桌面点图标、切换器、任务栈变了）时记一行到 $W/tm.pend，看门狗下一轮
# 用 ActivityManager 记的 lastVisibleTime 算出这个应用的窗口第一次画好用了多久（watchdog.sh tm_app_check）。
# 前 3 秒内桌面发过 "appdirs 同一个包"（点图标打开）算 open，否则算 switch。在命令监听里跑：不 fork，一次 read、一次追加
tm_fg_mark() {
    case "$1" in ''|home|com.veradroid.home|com.veradroid.home.*|com.veradroid.ime|*[!A-Za-z0-9._]*) _tm_lf=; return 0 ;; esac
    tm_now; [ -n "$TM_NOW" ] || return 0
    # 同一个包 20 秒内又来一次（桌面先发的 fg 之后任务栈通知又报一遍）：只算第一次
    case "$_tm_lf" in *" $1") _tmt=${_tm_lf%% *}; case "$_tmt" in ''|*[!0-9]*) ;; *) [ $((TM_NOW - _tmt)) -lt 20000 ] && return 0 ;; esac ;; esac
    _tm_lf="$TM_NOW $1"
    _tmk=switch
    case "$_tm_ad" in *" $1") _tmt=${_tm_ad%% *}; case "$_tmt" in ''|*[!0-9]*) ;; *) [ $((TM_NOW - _tmt)) -lt 3000 ] && _tmk=open ;; esac ;; esac
    echo "$TM_NOW $1 $_tmk" >> $W/tm.pend 2>/dev/null
    return 0
}
# 只开关 Wi-Fi 接口、不动飞行模式和蓝牙（支持 disableInterfaces 的固件用它，否则退回 wirelessEnable）
wifi_dis() { vd_timeout 3 lipc-hash-prop com.lab126.cmd disableInterfaces </dev/null 2>/dev/null | sed -n "s/^[[:space:]]*$1 = (\([0-9]*\)).*/\1/p" | head -1; }
wifi_state() {
    wa=$(vd_timeout 3 lipc-get-prop com.lab126.cmd wirelessEnable 2>/dev/null)
    [ "$wa" = 0 ] && { echo 0; return 0; }
    wd=$(wifi_dis wifi)
    if [ -n "$wd" ]; then [ "$wd" = 0 ] && ww=1 || ww=0; else ww=${wa:-1}; fi
    echo "$ww"
}
wifi_set() { # 0|1
    wd=$(wifi_dis wifi)
    if [ -n "$wd" ]; then
        wn=$(wifi_dis wan); [ "$1" = 1 ] && wv=0 || wv=1
        echo "{ wan = (${wn:-0}), wifi = ($wv) }" | vd_timeout 5 lipc-hash-prop com.lab126.cmd disableInterfaces >/dev/null 2>&1
        [ "$1" = 0 ] && vd_timeout 5 lipc-set-prop -i com.lab126.wifid enable 0 >/dev/null 2>&1 || true
        [ "$1" = 1 ] && [ "$(vd_timeout 5 lipc-get-prop com.lab126.cmd wirelessEnable 2>/dev/null)" = 0 ] && vd_timeout 5 lipc-set-prop -i com.lab126.cmd wirelessEnable 1
    else vd_timeout 5 lipc-set-prop -i com.lab126.cmd wirelessEnable "$1"; fi
}
# wifi_set 0 也会 lipc-set-prop com.lab126.wifid enable 0（真正停掉无线）。这个开关 Kindle 自己的界面不会去开，而且重启后还在：
# 以前回 Kindle 时只清 disableInterfaces，从不把它改回 1，结果原系统的 Wi-Fi 打不开、重启也搜不到网络
# （2026-12-07 小红书 P0：Kindle 2022 刷 Mini 后原系统 Wi-Fi 坏了）。离开 Android 时一律交还 wifid，
# 用户在 Mini 里关掉的 Wi-Fi 回 Kindle 时改成飞行模式（见 wifi_restore_iface；disableInterfaces 在 Kindle 设置里打不开）。
# 只修“不一致”：Kindle 认为 Wi-Fi 开着（接口没被 disableInterfaces 关、也不是飞行模式），wifid 却停着 = 原系统显示开着却搜不到网络。
# Kindle 认为关着时不动（disableInterfaces 会带着 wifid 一起变，用户在 Kindle 设置里一开就好，也尊重用户在 Mini 里的关闭）。
wifi_wifid_heal() {
    [ "$(wifi_state 2>/dev/null)" = 1 ] || return 0
    [ "$(vd_timeout 5 lipc-get-prop com.lab126.wifid enable 2>/dev/null | tr -d ' \r\n')" = 0 ] || return 0
    vd_timeout 5 lipc-set-prop -i com.lab126.wifid enable 1 >/dev/null 2>&1 || true
    type t >/dev/null 2>&1 && t "wifi: wifid enable was 0, handed back to Kindle (enable=1)"
    return 0
}
wifi_restore_iface() {
    wifi_wifid_heal
    # Honor user's explicit Wi-Fi OFF inside VeraDroid when returning to Kindle (KT6/5.18+ bug fix)
    if [ -f "$W/wifi.useroff" ]; then
        rm -f "$W/wifi.sleepoff" "$W/wifi.idleoff" 2>/dev/null
        # 用户在 VeraDroid 里关的 Wi-Fi：回 Kindle 时不能留着 disableInterfaces wifi=1——Kindle 自己的设置界面看不到、打不开它，
        # 重启后还在，原系统显示 Wi-Fi 开着却搜不到任何网络（2026-12-08 momo，诊断 #813 PW6）。换成 Kindle 界面里能直接打开的
        # 飞行模式（wirelessEnable=0），Wi-Fi 照样是关的，用户在 Kindle 设置里一点就开。
        if [ "$(wifi_dis wifi)" = 1 ]; then
            wn=$(wifi_dis wan)
            echo "{ wan = (${wn:-0}), wifi = (0) }" | vd_timeout 5 lipc-hash-prop com.lab126.cmd disableInterfaces >/dev/null 2>&1 || true
            vd_timeout 5 lipc-set-prop -i com.lab126.cmd wirelessEnable 0 >/dev/null 2>&1 || true
            type t >/dev/null 2>&1 && t "wifi: user turned wifi off in VeraDroid; handed back to Kindle as airplane mode (switchable in Kindle settings), cleared disableInterfaces"
        fi
        return 0
    fi
    rm -f "$W/wifi.idleoff" "$W/wifi.idle" 2>/dev/null
    if [ -f "$W/wifi.sleepoff" ]; then
        rm -f "$W/wifi.sleepoff"
        wifi_set 1 >/dev/null 2>&1 || true
    fi
    if [ "$(wifi_dis wifi)" = 1 ]; then
        wn=$(wifi_dis wan)
        echo "{ wan = (${wn:-0}), wifi = (0) }" | vd_timeout 5 lipc-hash-prop com.lab126.cmd disableInterfaces >/dev/null 2>&1 || true
    fi
    # 接口放开了，wifid 不一定跟着回来（wifi_set 0 单独写过 enable 0）：再核对一次
    wifi_wifid_heal
}
alive() { [ -f "$1" ] || return 1; _ap=; { read -r _ap < "$1"; } 2>/dev/null; [ -n "$_ap" ] && kill -0 "$_ap" 2>/dev/null; }
# 文件的 sha256（小写），按 大小:修改时间:inode 缓存在 $SYS/data/.vd-sha-cache（perf/mini）。
# 以前每次冷启动 boot.art 算 2 次、微信读书 base.apk（70–130 MB）算 1 次（slim_bootart_guard / slim_seed_aot），开机后
# slim_after_boot、after_boot、compile_scan、aot_fetch_pkg 各再算一遍：PW4 单核上开机前白等约 10 秒（用户诊断 G000T6：
# “swapfile on”到“props”之间 11 秒），开机后又和刚打开的微信读书抢 CPU。系统盘里的文件（$R/…）再带上 system.sqsh 的
# 大小和时间：换了镜像（OTA）同一路径、同一 inode 的 boot.art 也一定重算。
vd_sha256c() { # 文件
    _vc_f=$1; [ -r "$_vc_f" ] || return 1
    _vc_sig=$(stat -L -c '%s:%Y:%i' "$_vc_f" 2>/dev/null)
    case "$_vc_f" in "${R:-/nonexistent}"/*) [ -f "$SYS/system.sqsh" ] && _vc_sig="$_vc_sig:$(stat -L -c '%s:%Y' "$SYS/system.sqsh" 2>/dev/null)" ;; esac
    _vc_db=${VD_SHA_CACHE:-}
    [ -n "$_vc_db" ] || { [ -n "${SYS:-}" ] && [ -d "$SYS/data" ] && _vc_db=$SYS/data/.vd-sha-cache; }
    _vc_h=
    if [ -n "$_vc_sig" ] && [ -n "$_vc_db" ] && [ -r "$_vc_db" ]; then
        _vc_h=$(awk -v k="$_vc_f" -v s="$_vc_sig" '$1 == k && $2 == s { print $3; exit }' "$_vc_db" 2>/dev/null)
        case "$_vc_h" in [0-9a-f]*) [ ${#_vc_h} -eq 64 ] && { echo "$_vc_h"; return 0; } ;; esac
    fi
    _vc_h=$(sha256sum "$_vc_f" 2>/dev/null | awk '{print tolower($1); exit}')
    [ ${#_vc_h} -eq 64 ] || return 1
    if [ -n "$_vc_sig" ] && [ -n "$_vc_db" ]; then
        { awk -v k="$_vc_f" '$1 != k' "$_vc_db" 2>/dev/null | tail -n 30; echo "$_vc_f $_vc_sig $_vc_h"; } > "$_vc_db.tmp.$$" 2>/dev/null \
            && mv -f "$_vc_db.tmp.$$" "$_vc_db" 2>/dev/null || rm -f "$_vc_db.tmp.$$" 2>/dev/null
    fi
    echo "$_vc_h"
}
# 当前（子）shell 的唯一临时后缀（写入变量 $1）：BusyBox ash / POSIX sh 的子 shell 共享父 $$，
# 优先读 /proc/self/stat 首字段（当前子 shell 真实 PID，零 fork），无 /proc 时退化为随机字节或子进程 PID，再拼递增序号。
_vd_uniq() { # out_var
    _vu_p=
    if [ -r /proc/self/stat ]; then
        read -r _vu_p _ < /proc/self/stat 2>/dev/null
        case "$_vu_p" in ''|*[!0-9]*) _vu_p= ;; esac
    fi
    if [ -z "$_vu_p" ]; then
        if [ -r /dev/urandom ] && command -v od >/dev/null 2>&1; then
            _vu_p=$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')
        fi
        [ -n "$_vu_p" ] || _vu_p=$(sh -c 'echo $$' 2>/dev/null || echo $$)
    fi
    _VD_SEQ=$(( ${_VD_SEQ:-0} + 1 ))
    eval "$1=\"\$\$.\${_vu_p}.\${_VD_SEQ}\""
}
# 轻量文件互斥锁（原子 mkdir "$1.lock"，兼容 Kindle BusyBox ash，不依赖 flock）。
# 拿到锁返回 0（写当前真实 PID 到 lock/pid，便于检测死亡持有者）；超时返回 1，绝不永久卡死。
vd_file_lock() { # target_file
    _vl_d="$1.lock"
    case "$1" in */*) [ -d "${1%/*}" ] || return 1 ;; esac
    _vl_p=
    if [ -r /proc/self/stat ]; then
        read -r _vl_p _ < /proc/self/stat 2>/dev/null
        case "$_vl_p" in ''|*[!0-9]*) _vl_p= ;; esac
    fi
    if [ -z "${_VD_SL:-}" ]; then
        if usleep 1000 2>/dev/null; then _VD_SL=u
        elif sleep 0.01 2>/dev/null; then _VD_SL=f
        else _VD_SL=s; fi
    fi
    _vl_max=250; [ "$_VD_SL" = s ] && _vl_max=5
    _vl_i=0; _vl_empty=0
    while ! mkdir "$_vl_d" 2>/dev/null; do
        _vl_i=$((_vl_i + 1))
        [ "$_vl_i" -ge "$_vl_max" ] && return 1
        # 陈旧锁清理：仅在 Linux（/proc 存在、能拿到真实子 shell PID）且等待 >= 200ms 后检查持有者是否已死
        if [ -n "$_vl_p" ] && [ "$_vl_i" -ge 10 ]; then
            rd _vl_hp "$_vl_d/pid"
            case "$_vl_hp" in
                '')
                    _vl_empty=$((_vl_empty + 1))
                    if [ "$_vl_empty" -ge 50 ]; then
                        rm -f "$_vl_d/pid" 2>/dev/null; rmdir "$_vl_d" 2>/dev/null
                        _vl_empty=0; continue
                    fi ;;
                *[!0-9]*) _vl_empty=0 ;;
                *)
                    _vl_empty=0
                    if ! kill -0 "$_vl_hp" 2>/dev/null; then
                        rm -f "$_vl_d/pid" 2>/dev/null; rmdir "$_vl_d" 2>/dev/null
                        continue
                    fi ;;
            esac
        fi
        case "$_VD_SL" in u) usleep 20000 ;; f) sleep 0.02 ;; *) sleep 1 ;; esac
    done
    printf '%s\n' "${_vl_p:-$$}" > "$_vl_d/pid" 2>/dev/null
    return 0
}
vd_file_unlock() { # target_file
    rm -f "$1.lock/pid" 2>/dev/null
    rmdir "$1.lock" 2>/dev/null
    return 0
}
# 改 settings.conf 之类的 KEY=value 文件（vd_conf_set <文件> <KEY> [值]；不给值 = 删掉这个键）：写临时文件，写满 / 写失败就保留原文件。
# 以前各处是 `grep -v ... > x.tmp; echo >> x.tmp; mv x.tmp settings.conf`：系统盘（或 Kindle 的分区）写满时 grep 写出来的是被截断的一份，
# mv 照样把它换成 settings.conf，一次“旋转 / DNS / 不再询问”就丢掉所有设置。现在换之前核对：grep 没报错、行数对、最后一行完整。
vd_conf_set() {
    vc_f=$1; vc_k=$2; _vd_uniq vc_u; vc_t="$vc_f.vc.$vc_u"
    vc_lk=0; vd_file_lock "$vc_f" && vc_lk=1
    vc_rc=1
    if [ -f "$vc_f" ] || : > "$vc_f" 2>/dev/null; then
        grep -v "^$vc_k=" "$vc_f" > "$vc_t" 2>/dev/null
        if [ $? -le 1 ]; then
            vc_ok=1
            if [ $# -ge 3 ]; then
                printf '%s=%s\n' "$vc_k" "$3" >> "$vc_t" 2>/dev/null || vc_ok=0
            fi
            if [ "$vc_ok" = 1 ]; then
                vc_add=0; [ $# -ge 3 ] && vc_add=1
                vc_want=$(( $(grep -c '' "$vc_f" 2>/dev/null) - $(grep -c "^$vc_k=" "$vc_f" 2>/dev/null) + vc_add ))
                if [ "$(grep -c '' "$vc_t" 2>/dev/null)" = "$vc_want" ] && [ -z "$(tail -c1 "$vc_t" 2>/dev/null)" ]; then
                    mv -f "$vc_t" "$vc_f" && vc_rc=0
                fi
            fi
        fi
    fi
    [ "$vc_rc" = 0 ] || rm -f "$vc_t"
    [ "$vc_lk" = 1 ] && vd_file_unlock "$vc_f"
    return $vc_rc
}
# 给显示桥发命令。显示桥不在了就不写：往没有读端的 FIFO 里 echo 会永远卡在 open()，
# 命令监听、看门狗、唤醒流程以前都可能这样被拖死（显示桥崩过：tmpfs 写满时 SIGBUS）。
# timeout 的写法随固件里的 busybox 变：5.14 以后 `timeout N cmd`，PW2 5.12 / Voyage 5.13 的旧 busybox 只认 `timeout -t N cmd`
# （直接写 timeout 60 … 报 “can't execute '60'”，命令根本没跑：Voyage 模拟器上自检的 binder / 桌面 / 网络全部误报 FAIL）。
# 用法：vd_timeout 秒 命令…；两种都不支持时不限时直接跑。
vd_timeout() {
    vt_s=$1; shift
    if [ -z "${VD_TMO_STYLE:-}" ]; then
        if timeout 5 true 2>/dev/null; then VD_TMO_STYLE=new
        elif timeout -t 5 true 2>/dev/null; then VD_TMO_STYLE=old
        else VD_TMO_STYLE=none; fi
    fi
    case $VD_TMO_STYLE in
        new) timeout "$vt_s" "$@" ;;
        old) timeout -t "$vt_s" "$@" ;;
        *)
            # 无 timeout 命令的老 BusyBox 固件：纯 POSIX 子进程硬超时兜底，防止 FIFO 写端/lipc 永久阻塞
            case "$vt_s" in ''|0|*[!0-9]*) "$@" ; return $? ;; esac
            "$@" &
            vt_p=$!
            vt_k=0; vt_lim=$((vt_s * 10)); vt_to=0
            while kill -0 "$vt_p" 2>/dev/null; do
                if [ "$vt_k" -ge "$vt_lim" ]; then
                    kill "$vt_p" 2>/dev/null
                    usleep 200000 2>/dev/null || sleep 1
                    kill -9 "$vt_p" 2>/dev/null
                    vt_to=1
                    break
                fi
                if usleep 100000 2>/dev/null; then vt_k=$((vt_k + 1)); else sleep 1; vt_k=$((vt_k + 10)); fi
            done
            wait "$vt_p" 2>/dev/null
            vt_rc=$?
            [ "$vt_to" = 1 ] && return 124
            return "$vt_rc" ;;
    esac
}
# 显示桥在检查和写之间退出时，打开 FIFO 写会一直等一个读者：限 3 秒，不让调用者（sleep_watch、解冻）卡死
# 装着的微信读书包名（诊断收集用）：墨水屏版 com.tencent.weread.eink 之外，还有手机版 com.tencent.weread、
# 改过包名的 com.tencent.weread.einl 这类（用户诊断里只认 .eink，别的版本的包信息 / 帧统计都没收到）。
# 按前缀在 packages.list 里找，最多 4 个；一个都没有（还没开机完成、文件读不到）就还是 com.tencent.weread.eink
weread_pkgs() {
    _wpk=$(sed -n 's/^\(com\.tencent\.weread[A-Za-z0-9_.]*\) .*/\1/p' "$SYS/data/system/packages.list" 2>/dev/null | head -4)
    [ -n "$_wpk" ] || _wpk=com.tencent.weread.eink
    echo $_wpk
}
epd_send() { [ -p $X/epd.fifo ] && alive $W/epd.pid || return 1; vd_timeout 3 sh -c 'echo "$1" > "$2"' sh "$*" $X/epd.fifo; }
# 在 Android 里执行命令的前缀：平时用 nsenter 进容器的命名空间。3.0 内核（$W/mode=chroot）没有 /proc/PID/ns，
# nsenter 用不了：chroot 到 /proc/<容器 init>/root——这个特殊链接直接落在容器（另一个挂载命名空间）的根上，
# 容器里的 /dev、/proc、/data 都看得到。用法：$(vd_in) /system/bin/sh -c '...'（也能放在 timeout 后面）。
# 重要：after_boot 是后台子 shell，可能比容器活得更久。shell 里的 $P 会过期；必须优先用仍存活的 $W/pid，
# 否则 nsenter 报 can't open '/proc/<dead>/root'，after_boot: install FAILED（用户日志 73301533302 等）。
vd_in() {
    rd p "$W/pid"
    if ! { [ -n "$p" ] && kill -0 "$p" 2>/dev/null; }; then
        p=$P
        if ! { [ -n "$p" ] && kill -0 "$p" 2>/dev/null; }; then
            return 1
        fi
    fi
    P=$p
    if fis "$W/mode" chroot; then echo "chroot /proc/$p/root"
    else echo "nsenter -t $p -m -u -i -n -p -r -w"; fi
}
# 屏幕中间提示一行（启动 / 返回 / 错误），只在界面已暂停时用
[ -f "$VD/boot/lib/storage.sh" ] && . "$VD/boot/lib/storage.sh"     # 系统盘大小调整 / 断电后的收尾
[ -f "$VD/boot/lib/lock.sh" ] && . "$VD/boot/lib/lock.sh"           # 锁屏密码：屏保后上锁、USB 重置文件
[ -f "$VD/boot/lib/usb.sh" ] && . "$VD/boot/lib/usb.sh"             # 插 USB 线时问要不要切换到 USB 传输（cmd usbswitch）
[ -f "$VD/boot/lib/saver.sh" ] && . "$VD/boot/lib/saver.sh"         # 屏保挑选（桌面写的选择文件）
case "$0" in */veradroid.sh) ST_START=1 ;; esac                    # 只有真正启动 Android 时才做“下次启动时扩容”
# OWN_PAGE：屏幕上现在是我们自己的提示页。framework_stop 存“Kindle 画面”时看它，免得回 Kindle 时把提示页贴回来
splash() { OWN_PAGE=1; [ -x "$FBINK" ] && "$FBINK" -q -c -m -M -t regular=$KFONT,px=${2:-44} "$1" 2>/dev/null; }
# 没能启动 / 不启动时告诉用户为什么。书库点“启动”之后、Kindle 界面停下来之前出的错，屏幕上是书库和启动器的“正在打开”：
# 以前用 splash 写一行，5 秒后脚本退出、书库重画就盖掉了（pw5-5192 模拟器上一帧都没截到）；中文交给 eips 根本画不出来。
# 用户看到的就是“点了没反应”。现在：整屏写原因（中文 + 英文）和日志位置，每 5 秒重画、停留约 15 秒（启动器还开着，书库不重画），
# 再把原因记进系统盘外面的 veradroid/logs/start.log（系统盘没挂上时 veradroid.log 写进挂载点下面的空目录，挂上后就看不到了）。
VD_START_LOG=/mnt/base-us/veradroid-mini/logs/start.log
# 启动过程的关键一步记一行到 start.log（系统盘外面，USB 里 veradroid/logs/start.log 能看到；PW5 等机型的 veradroid.log 在系统盘镜像里，电脑上看不到）
vd_slog() {
    mkdir -p "${VD_START_LOG%/*}" 2>/dev/null
    if [ "$(wc -c 2>/dev/null < "$VD_START_LOG" || echo 0)" -gt 65536 ]; then
        _vd_uniq _vsl_u; _vsl_t="$VD_START_LOG.tmp.$_vsl_u"
        tail -c 32768 "$VD_START_LOG" > "$_vsl_t" 2>/dev/null && mv -f "$_vsl_t" "$VD_START_LOG" || rm -f "$_vsl_t"
    fi
    echo "[$(date '+%Y-%m-%d %H:%M:%S') up=$(cut -d' ' -f1 /proc/uptime)] $*" 2>/dev/null >> "$VD_START_LOG"
    return 0
}
vd_notice() { # 中文 英文 [秒数，默认 15]
    t "notice: $2"; OWN_PAGE=1
    vd_slog "${VN_TAG:-NOT STARTED}: $2 | $1"
    vn_s=${3:-15}; vn_i=0
    while :; do
        if ! { [ -x "$FBINK" ] && "$FBINK" -q -c -m -M -t regular=$KFONT,px=36 "$1

$2

日志 log: veradroid/logs/start.log" 2>/dev/null; }; then
            eips -c >/dev/null 2>&1; eips 1 3 "VeraDroid: $2" >/dev/null 2>&1; eips 1 6 "log: veradroid/logs/start.log" >/dev/null 2>&1
        fi
        [ $vn_i -ge $vn_s ] && break
        sleep 5; vn_i=$((vn_i + 5))
    done
    return 0
}
# 老底包（2026-12-06 以前装的，系统补丁打不上）这次运行里安卓核心进程自己重启过（用户看到的是微信读书突然重新打开）：
# 回到 Kindle 时告诉用户怎么修，七天最多说一次。以前只写在日志里，用户不知道。
base_old_notice() {
    [ -f "$W/base.old.ssr" ] || { rm -f "$W/base.old"; return 0; }
    rm -f "$W/base.old" "$W/base.old.ssr"
    bo_f=${VD_START_LOG%/logs/*}/state/base-notice; bo_now=$(date +%s); bo_l=0
    [ -r "$bo_f" ] && read -r bo_l < "$bo_f"
    case "$bo_l" in ''|*[!0-9]*) bo_l=0 ;; esac
    [ $((bo_now - bo_l)) -ge 604800 ] || [ "$bo_l" -gt "$bo_now" ] || return 0
    mkdir -p "${bo_f%/*}" 2>/dev/null; echo "$bo_now" > "$bo_f"
    ( VN_TAG=TIP; vd_notice "VeraDroid Mini：这台装的系统文件比较旧，微信读书偶尔会自己重新打开。重新运行一次安装脚本就能修好，书和登录都会保留" "VeraDroid Mini: the system files are old and WeRead may restart by itself. Run the installer once more to fix it; your data is kept" 10 ) </dev/null >/dev/null 2>&1 &
    return 0
}
# 启动 / 解冻锁的持有者还活着：pid 在，而且真是 veradroid.sh。锁目录在 tmpfs 里一直留到重启：持有者被杀掉以后，
# 同一个 pid 号以后可能分给别的进程，只看 kill -0 会一直当成“正在启动”，每次点都被忽略。
vd_lock_alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null && grep -q "boot/veradroid.sh" /proc/$1/cmdline 2>/dev/null; }
storage_mount

# 传书网页 / 商店 / 在线更新放安装包的暂存目录（Android 里是 /data/media/0/.upload，VeraHome 以普通应用 uid 写）。
# 只在开机完成后 chmod 一次不够（用户报告：KT6 5.17 上传和链接下载都报 Permission denied）：开机超过等待时间时那一步根本没跑；
# 目录还可能是旧版本 / 别的 uid 留下的，或者被换成了别的东西。容器启动前、开机完成后、每次打开传书和每次安装前都整理一遍。
upload_dir_fix() {
    ud=$SYS/data/media/0/.upload
    [ -d $SYS/data ] || return 0
    if [ -L "$ud" ] || { [ -e "$ud" ] && [ ! -d "$ud" ]; }; then rm -f "$ud"; fi
    mkdir -p "$ud" 2>/dev/null
    chmod 777 $SYS/data/media $SYS/data/media/0 "$ud" 2>/dev/null
    [ -d "$ud" ] && [ "$(stat -c %a "$ud" 2>/dev/null)" = 777 ]
}

# rm -rf 之前的防护：$1 下面（self=1 时包括 $1 本身）有任何挂载就返回 0。
# chroot 模式（5.17 的 4.9 内核、3.0 内核）的 bind 挂载直接落在宿主上（$R/data/media/0/KindleLibrary -> Kindle 的
# documents），stop 没卸干净时 rm -rf 会穿过去删掉 Kindle 的书。删之前一律先查。
# 2026-11-13 事故：容器自己的挂载命名空间里的挂载（Kindle 的 documents 就绑在那里）在宿主的 /proc/mounts 里看不到。
# 所以还要看容器 init 的挂载表，把容器里的路径换算回宿主路径（容器的 / = $R，/data = $SYS/data）再比。
mounts_under() { # dir [self]
    awk -v d="${1%/}" -v self="${2:-0}" '($2 == d && self == 1) || index($2, d "/") == 1 { f = 1 } END { exit !f }' /proc/mounts && return 0
    mounts_under_ns "$1" "${2:-0}"
}
# legacy 和 k49 不同：这里 $W/mode=chroot 也有自己的挂载命名空间（container_start 用 unshare -m 起容器，里面 pivot_root），
# 容器里的挂载不在宿主表里，所以 chroot 模式也要查（k49 的 chroot 模式没有 unshare -m，那边直接跳过）。
# 3.0 内核没有 /proc/PID/ns，判断不了是不是同一个命名空间：一律查。/proc/PID/mounts 的路径是相对那个进程的根写的，
# 换算回宿主路径在两种情况下都成立；最多多报（拒绝删除），不会漏报。
mounts_under_ns() { # dir [self]：只查容器命名空间里的挂载
    for mu_p in $(cat $W/pid 2>/dev/null); do
        [ -r /proc/$mu_p/mounts ] || continue
        mu_a=$(readlink /proc/$mu_p/ns/mnt 2>/dev/null)
        [ -n "$mu_a" ] && [ "$mu_a" = "$(readlink /proc/self/ns/mnt 2>/dev/null)" ] && continue
        awk -v d="${1%/}" -v self="${2:-0}" -v r="$R" -v sd="$SYS/data" '
            function hit(h) { return (h == d && self == 1) || index(h, d "/") == 1 }
            { m = $2; if (m == "/") m = ""
              if (hit(r m)) f = 1
              if (m == "/data" || index(m, "/data/") == 1) { if (hit(sd substr(m, 6))) f = 1 } }
            END { exit !f }' /proc/$mu_p/mounts && return 0
    done
    return 1
}

# ---- Kindle 书库（documents）在 Android 里的位置（2026-11-13 事故后改）----
# 以前 documents 直接绑在容器的 /data/media/0/KindleLibrary：Android 自己删 /data/media/0 时（PackageManager 准备用户存储失败
# → installd destroy_user_data 递归删 /data/data 和 /data/media/0，删除不检查挂载点），会穿过这个 bind 把 Kindle 的书全删掉。
# 现在绑在容器根下的 $KLIB_MP（不在 /data、/storage、/mnt 下面：vold 重启时会卸 /storage、/mnt 下的挂载），
# /data/media/0/KindleLibrary 只是指向它的符号链接：递归删除遇到符号链接只删链接本身（installd 用 O_NOFOLLOW / unlinkat）。
KLIB_MP=/kindle_library
# 书库最外层照旧可写：传书网页 / 文件管理“传到 Kindle 书库”是用户明确要做的事。Kindle 买的书和它们的侧边数据（Downloads）、
# 词典（dictionaries）不是 Android 该改的：在容器自己的（已 make-rprivate 的）挂载命名空间里，把 documents 的可写绑定下面这两个
# 目录各自绑到自身再改成只读（klib_rw 用 rbind 把可写层叠上去，连这两个只读子挂载一起）。Android 的应用读得到，写 / 删 / 改名
# 都是 EROFS；Kindle 那一侧（宿主命名空间）看不到这些挂载，完全不受影响。chroot 模式（HOSTNS）的挂载就在宿主上，不做。KLIB_PROTECT=0 关掉。
klib_protect() { # $1 = 容器私有命名空间里 documents 的可写绑定（$R$KLIB_MP / $R$KLIB_FSP）
    [ "${KLIB_PROTECT:-1}" = 1 ] && [ -z "$HOSTNS" ] || { echo "veradroid: klib: protect skipped (${HOSTNS:+chroot mode}${HOSTNS:-KLIB_PROTECT=$KLIB_PROTECT})" >&2; return 0; }
    kp_ok=; kp_bad=
    for kp_d in Downloads dictionaries; do
        [ -d "$1/$kp_d" ] && [ ! -L "$1/$kp_d" ] || continue
        mount --bind "$1/$kp_d" "$1/$kp_d" 2>/dev/null || { kp_bad="$kp_bad $kp_d(bind)"; continue; }
        if mount -o remount,ro,bind "$1/$kp_d" 2>/dev/null; then kp_ok="$kp_ok $kp_d"; else umount "$1/$kp_d" 2>/dev/null; kp_bad="$kp_bad $kp_d(ro)"; fi
    done
    echo "veradroid: klib: protect $1:${kp_ok:- none} read-only${kp_bad:+, failed:$kp_bad}" >&2
    return 0
}
klib_link() { # $1 = data 目录（宿主 $SYS/data，或容器里的 $R/data）。成功（链接就位）返回 0
    kl_m=$1/media/0; kl=$kl_m/KindleLibrary
    mkdir -p "$kl_m" 2>/dev/null || return 1
    if [ -L "$kl" ]; then
        [ "$(readlink "$kl")" = "$KLIB_MP" ] && return 0
        rm -f "$kl"
    elif [ -d "$kl" ]; then
        # 旧版本留下的挂载点目录。下面还挂着东西（上次没停干净）就什么都不动
        if mounts_under "$kl" 1; then t "klib: $kl is still a mount point, not converting"; return 1; fi
        if ! rmdir "$kl" 2>/dev/null; then
            # 不是空的：没挂 documents 时有人往里写过东西。原样挪开，不删
            kl_s=$kl_m/KindleLibrary.stray-$(date +%Y%m%d-%H%M%S)
            mv "$kl" "$kl_s" || return 1
            t "klib: old non-empty KindleLibrary directory kept as ${kl_s##*/}"
        fi
    elif [ -e "$kl" ]; then
        mv "$kl" "$kl.stray-$(date +%Y%m%d-%H%M%S)" || return 1
    fi
    ln -s "$KLIB_MP" "$kl"
}

# ---- documents 自检（2026-11-13 事故后加）：开机前记下 Kindle 书库里的文件，开机完成后核对 ----
DOCS_DIR=/mnt/base-us/documents
# 列出 documents 下的普通文件（相对 /mnt/us 的路径，和安装前备份 tgz 里的写法一致）。不算安装器脚本和临时文件
docs_list() { # [dir]
    ( cd "${1:-$DOCS_DIR}/.." 2>/dev/null && find documents -type f 2>/dev/null ) | grep -v \
        -e '^documents/VeraDroid\.sh' -e '^documents/VeraDroid-Experimental\.sh' -e '^documents/VeraDroid-Offline\.sh' \
        -e '^documents/bootstrap\.sh' -e '^documents/veradroid-.*\.tar\.gz' -e '\.partial$' -e '\.tmp$' \
        -e '^documents/VeraDroid-Report\.s' -e '^documents/VeraDroid-Uninstall\.s' \
        -e '^documents/VeraDroid\.sdr/' -e '^documents/VeraDroid-Experimental\.sdr/' -e '^documents/VeraDroid-Offline\.sdr/' -e '^documents/bootstrap\.sdr/' | sort
}
docs_snapshot() { docs_list > $W/docs.before 2>/dev/null; }
# $1 = 清单文件（docs_list 的格式）。全部还在返回 0；少了就大声记下来，能从安装前备份恢复的恢复（tar -k：绝不覆盖现有文件）
docs_verify() { # list [why]
    [ -s "$1" ] || return 0
    dv_m=$W/docs.missing; : > $dv_m
    while IFS= read -r f; do
        # Kindle 自己的崩溃记录（和索引给它建的 .sdr）回到 Kindle 时被 fw_tidy_crash 挪去 kindle-crash/：不是用户的文件，不算丢。
        # 以前更新后报 “DOCUMENTS LOSS: 24 of 68”，还从备份把它们放回书库（走查 0.4.121，PW5）。只有名字里带 _crash_ 的才去
        # 核对命名（fw_is_crash_dump 要起一个 grep，书多时不能每个文件都起）
        case "$f" in *_crash_*)
            dv_t=${f#documents/}; dv_t=${dv_t%%/*}
            type fw_is_crash_dump >/dev/null 2>&1 && fw_is_crash_dump "$dv_t" && continue ;;
        esac
        [ -e "$DOCS_DIR/../$f" ] || [ -L "$DOCS_DIR/../$f" ] || printf '%s\n' "$f" >> $dv_m
    done < "$1"
    [ -s $dv_m ] || return 0
    dv_n=$(wc -l < $dv_m | tr -d ' '); dv_all=$(wc -l < "$1" | tr -d ' ')
    dv_msg="!!! DOCUMENTS LOSS: $dv_n of $dv_all files in the Kindle library are gone (${2:-check})"
    t "$dv_msg"; echo "veradroid: $dv_msg" > /dev/kmsg 2>/dev/null
    { echo "[$(date '+%F %T')] $dv_msg"; head -50 $dv_m; } >> $VD/DOCUMENTS-LOSS.log 2>/dev/null
    dv_r=0
    for dv_b in $(ls -t /mnt/base-us/veradroid-mini/backup/user-backup-*.tgz 2>/dev/null) $(ls -t /mnt/base-us/veradroid-mini-user-backup-*.tgz 2>/dev/null); do   # root-legacy: 根目录里老版本的 / 用户改过名的备份也用来补
        tar -xzkf "$dv_b" -C "$DOCS_DIR/.." -T $dv_m 2>/dev/null
        dv_left=0; while IFS= read -r f; do [ -e "$DOCS_DIR/../$f" ] || dv_left=$((dv_left + 1)); done < $dv_m
        t "!!! documents: restored $((dv_n - dv_left)) of $dv_n from ${dv_b##*/}"; echo "[$(date '+%F %T')] restored $((dv_n - dv_left)) of $dv_n from $dv_b" >> $VD/DOCUMENTS-LOSS.log 2>/dev/null
        dv_r=1; [ $dv_left -eq 0 ] && break
    done
    if [ $dv_r != 1 ]; then
        dv_bm=$(sed -n 's/^result=//p' /mnt/base-us/veradroid-mini/state/backup.last 2>/dev/null | tail -1)
        t "!!! documents: no pre-install backup to restore from${dv_bm:+ (last pre-install backup: $dv_bm)}"
        # 更新前备份关着（设置 → 设备与更新 → 更新前备份）/ 空间不够没做：清单照样核对，但没有东西可以补
        echo "[$(date '+%F %T')] 没有安装前备份，少了的文件补不回来${dv_bm:+（这次安装的备份：$dv_bm；off = 更新前备份已关闭）}" >> $VD/DOCUMENTS-LOSS.log 2>/dev/null
    fi
    sync
    return 1
}

# S26（#471 / #474 / #505）：完全退出与冻结返回 Kindle 共用的电源状态兜底恢复：
# 1. 若有 $W/compile.pss（锁屏编译期间关闭过屏保），先按原值恢复并删标记；
# 2. 否则在非 SSH 调试保活时检查 preventScreenSaver，非 0 则主动写回 0，避免退回 Kindle 后无法进深度休眠而高速掉电。
power_state_restore() {
    _psr_why=${1:-exit}
    if [ -f "$W/compile.pss" ]; then
        _psr_v=$(cat "$W/compile.pss" 2>/dev/null)
        case "$_psr_v" in 0|1) ;; *) _psr_v=0 ;; esac
        vd_timeout 3 lipc-set-prop -i com.lab126.powerd preventScreenSaver "$_psr_v" >/dev/null 2>&1 \
            || vd_timeout 3 lipc-set-prop com.lab126.powerd preventScreenSaver "$_psr_v" >/dev/null 2>&1 || true
        rm -f "$W/compile.pss"
        t "$_psr_why: restored powerd preventScreenSaver=$_psr_v (from compile.pss)"
    elif [ ! -f "${UC_SSH_KEEPAWAKE:-/var/tmp/veradroid-mini-ssh/keep-awake}" ] && command -v lipc-get-prop >/dev/null 2>&1; then
        _psr_cur=$(vd_timeout 3 lipc-get-prop com.lab126.powerd preventScreenSaver 2>/dev/null | tr -dc '0-9')
        if [ -n "$_psr_cur" ] && [ "$_psr_cur" != 0 ]; then
            vd_timeout 3 lipc-set-prop -i com.lab126.powerd preventScreenSaver 0 >/dev/null 2>&1 \
                || vd_timeout 3 lipc-set-prop com.lab126.powerd preventScreenSaver 0 >/dev/null 2>&1 || true
            t "$_psr_why: cleared stale powerd preventScreenSaver=$_psr_cur -> 0 (no compile.pss)"
        fi
    fi
    return 0
}

# 回到 Kindle 以后的自检（stop.sh 结尾、冻结返回之后各跑一次）。用户报告（KT6，固件 5.17）：退出 VeraDroid 后 USB 连电脑
# 只看到一个打不开的灰色盘，重启 Kindle 才好。凡是会让 Kindle 的 USB / 用户存储不正常的残留都在这里查，
# 能当场修的修掉，修不掉的大声记下来：写进 $VD/last-stop.log（USB 里的 veradroid/last-stop.log，系统盘卸了也看得到）和内核日志。
#   $1 = stop（完全退出：不应该再有任何挂载 / loop / 占用）| freeze（冻结返回：系统盘按设计还挂着，只查 Kindle 自己的进程）
userstore_check() {
    uc_mode=${1:-stop}; uc_bad=; uc_fixed=; uc_pwr=
    _uc_proc=${UC_PROC:-/proc}
    # 1. volumd（管 USB 连接和用户存储）/ awesome 还停在 SIGSTOP：补发 SIGCONT
    for uc_n in volumd awesome; do
        # 为 USB 大容量存储按住的 volumd（framework.sh usb_hold_volumd）：负责进程系统盘卸完自己放开，这里不算残留
        [ "$uc_n" = volumd ] && type usb_hold_active >/dev/null 2>&1 && usb_hold_active && continue
        for uc_p in $(pidof $uc_n 2>/dev/null); do
            [ "$(awk '/^State:/ {print $2}' "$_uc_proc/$uc_p/status" 2>/dev/null)" = T ] || continue
            kill -CONT $uc_p 2>/dev/null; usleep 200000 2>/dev/null || true
            if [ "$(awk '/^State:/ {print $2}' "$_uc_proc/$uc_p/status" 2>/dev/null)" = T ]; then uc_bad="$uc_bad $uc_n($uc_p)=still-stopped"
            else uc_fixed="$uc_fixed $uc_n($uc_p)=was-stopped"; fi
        done
    done
    # 2. 我们停过的 MTP 服务（新固件的 USB 传输）没有回来：再起一次
    if [ -f /etc/upstart/mtp.conf ] && initctl status mtp 2>/dev/null | grep -q 'stop/waiting'; then
        rm -f /var/run/upstart/mtp.restarts /var/local/upstart/mtp.restarts 2>/dev/null
        start mtp >/dev/null 2>&1
        if initctl status mtp 2>/dev/null | grep -q 'start/running'; then uc_fixed="$uc_fixed mtp=was-not-running"; else uc_bad="$uc_bad mtp=not-running"; fi
    fi
    if [ "$uc_mode" = stop ]; then
        # 3. 系统盘 / 容器的挂载、loop 设备还在：USB 大容量存储模式的机型上 Kindle 卸不掉用户存储，电脑上就是一个打不开的盘
        uc_m=$(awk -v d="$SYS" '$2 == d || index($2, d "/") == 1 { n++ } END { print n + 0 }' "$_uc_proc/mounts" 2>/dev/null)
        [ "${uc_m:-0}" -gt 0 ] && uc_bad="$uc_bad mounts-under-system-image=$uc_m($(awk -v d="$SYS" '$2 == d || index($2, d "/") == 1 { printf "%s,", $2 }' "$_uc_proc/mounts" 2>/dev/null | cut -c1-300))"
        uc_l=$(img_loops | tr '\n' ' '); [ -n "$uc_l" ] && uc_bad="$uc_bad loop-still-attached=$uc_l"
        # 4. 谁还开着系统盘 / 程序目录里的文件（只在上面发现残留时才扫：要看每个进程的 fd，慢）
        if [ -n "$uc_bad" ]; then
            for uc_d in "$_uc_proc"/[0-9]*; do
                uc_p=${uc_d##*/}; [ "$uc_p" = "$$" ] && continue
                uc_h=$(ls -l "$uc_d/cwd" "$uc_d/root" "$uc_d/fd" 2>/dev/null | grep -c -- "-> \($SYS\|$VD\)\(/\|\$\)")
                [ "${uc_h:-0}" -gt 0 ] && uc_bad="$uc_bad holder=$uc_p:$(tr '\000' ' ' < "$uc_d/cmdline" 2>/dev/null | cut -c1-70)"
            done
        fi
    fi
    # 5. S26（#471 / #474 / #505）：完全退出与冻结返回 Kindle 后的休眠 / 省电自检与兜底修复
    # 5a. powerd preventScreenSaver：非 0（且非 SSH 调试保活）时主动写回 0，避免熄屏不休眠掉电
        _uc_ssh=${UC_SSH_KEEPAWAKE:-/var/tmp/veradroid-mini-ssh/keep-awake}
        if command -v lipc-get-prop >/dev/null 2>&1; then
            uc_pss=$(vd_timeout 3 lipc-get-prop com.lab126.powerd preventScreenSaver 2>/dev/null | tr -dc '0-9')
            if [ -n "$uc_pss" ] && [ "$uc_pss" != 0 ]; then
                if [ -f "$_uc_ssh" ]; then
                    uc_pwr="$uc_pwr pss=${uc_pss}(ssh)"
                else
                    vd_timeout 3 lipc-set-prop -i com.lab126.powerd preventScreenSaver 0 >/dev/null 2>&1 \
                        || vd_timeout 3 lipc-set-prop com.lab126.powerd preventScreenSaver 0 >/dev/null 2>&1 || true
                    uc_pss2=$(vd_timeout 3 lipc-get-prop com.lab126.powerd preventScreenSaver 2>/dev/null | tr -dc '0-9')
                    if [ "$uc_pss2" = 0 ]; then
                        uc_fixed="$uc_fixed preventScreenSaver=${uc_pss}->0"
                        uc_pwr="$uc_pwr pss=0"
                    else
                        uc_bad="$uc_bad preventScreenSaver=${uc_pss2:-$uc_pss}"
                        uc_pwr="$uc_pwr pss=${uc_pss2:-$uc_pss}"
                    fi
                fi
            else
                uc_pwr="$uc_pwr pss=${uc_pss:-?}"
            fi
        fi
        # 5b. /sys/power/wake_lock：记录当前仍持有的内核唤醒锁
        _uc_wlf=${UC_WAKE_LOCK:-/sys/power/wake_lock}
        if [ -r "$_uc_wlf" ]; then
            uc_wl=$(tr '\n\r\t' '   ' < "$_uc_wlf" 2>/dev/null | sed 's/^ *//; s/ *$//; s/  */ /g' | cut -c1-120)
            uc_pwr="$uc_pwr wake_lock=${uc_wl:-none}"
        fi
        # 5c. volumd 当前状态（若为 T 已在步骤 1 自动 SIGCONT）
        uc_vs=
        for uc_p in $(pidof volumd 2>/dev/null); do
            _uc_s=$(awk '/^State:/ {print $2}' "$_uc_proc/$uc_p/status" 2>/dev/null)
            [ -n "$_uc_s" ] && uc_vs="${uc_vs:+$uc_vs,}$_uc_s"
        done
        [ -n "$uc_vs" ] && uc_pwr="$uc_pwr volumd=$uc_vs"
        # 5d. cpufreq 调速器：若被锁死在 performance，自动恢复默认调速器
        _uc_cpud=${UC_CPUFREQ_DIR:-/sys/devices/system/cpu}
        uc_gov0=
        for uc_gf in "$_uc_cpud"/cpu[0-9]*/cpufreq/scaling_governor; do
            [ -r "$uc_gf" ] || continue
            uc_g=$(cat "$uc_gf" 2>/dev/null | tr -d '\r\n ')
            [ -n "$uc_g" ] || continue
            if [ "$uc_g" = performance ]; then
                _uc_af="${uc_gf%scaling_governor}scaling_available_governors"
                _uc_avail=$(cat "$_uc_af" 2>/dev/null)
                # 这个内核除了 performance 没有别的调速器可选（有的老固件就是这样，#557 / #560 PW4 5.10.2：硬写一个不存在的
                # ondemand，写不进去，报成“没恢复”）：那 performance 就是原生状态，不算问题、不去改。读不到可选列表时照旧试 ondemand。
                uc_def=
                case " $_uc_avail " in
                    *" ondemand "*) uc_def=ondemand ;;
                    *" interactive "*) uc_def=interactive ;;
                    *" schedutil "*) uc_def=schedutil ;;
                    *" conservative "*) uc_def=conservative ;;
                    "  ") uc_def=ondemand ;;
                esac
                if [ -z "$uc_def" ]; then
                    [ -n "$uc_gov0" ] || { uc_gov0=$uc_g; uc_pwr="$uc_pwr gov_avail=$(echo $_uc_avail | tr ' ' ',')"; }
                    continue
                fi
                echo "$uc_def" > "$uc_gf" 2>/dev/null || true
                uc_g2=$(cat "$uc_gf" 2>/dev/null | tr -d '\r\n ')
                _uc_cn=${uc_gf%/cpufreq/scaling_governor}; _uc_cn=${_uc_cn##*/}
                if [ "$uc_g2" != performance ] && [ -n "$uc_g2" ]; then
                    uc_fixed="$uc_fixed cpufreq($_uc_cn)=performance->$uc_g2"
                    uc_g=$uc_g2
                else
                    uc_bad="$uc_bad cpufreq($_uc_cn)=performance"
                fi
            fi
            [ -n "$uc_gov0" ] || uc_gov0=$uc_g
        done
        [ -n "$uc_gov0" ] && uc_pwr="$uc_pwr gov=$uc_gov0"
    uc_line="[$(date '+%F %T') up=$(cut -d' ' -f1 "$_uc_proc/uptime" 2>/dev/null)] after $uc_mode:"
    if [ -n "$uc_bad" ]; then
        uc_line="$uc_line USER STORE / USB NOT CLEAN:$uc_bad${uc_fixed:+ | repaired:$uc_fixed}"
        echo "veradroid: $uc_line" > /dev/kmsg 2>/dev/null
    elif [ -n "$uc_fixed" ]; then uc_line="$uc_line repaired:$uc_fixed"
    elif [ "$uc_mode" = freeze ]; then uc_line="$uc_line kindle processes running (android frozen, system image stays mounted)"
    else uc_line="$uc_line clean (volumd running, nothing of VeraDroid left on the user store)"; fi
    [ -n "$uc_pwr" ] && uc_line="$uc_line | pwr:$uc_pwr"
    t "$uc_line"
    if [ -d "$VD" ]; then
        _vd_uniq uc_u; uc_t="$VD/last-stop.log.tmp.$uc_u"
        { tail -n 60 "$VD/last-stop.log" 2>/dev/null; echo "$uc_line"; } > "$uc_t" 2>/dev/null && mv -f "$uc_t" "$VD/last-stop.log" 2>/dev/null || rm -f "$uc_t"
    fi
    [ -z "$uc_bad" ]
}
