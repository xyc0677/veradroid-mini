# SPDX-License-Identifier: GPL-3.0-or-later
# 外挂内核模块：3.0.35（PW2 / PW3 …）和 4.1.15（PW4 / 入门款 2019 / Oasis 2 / Oasis 3）的内核没有 binder（4.1 还没有 tun、uinput；
# 3.0 没有 zram）。
# 整包里按内核版本放预编的模块：
#   $VD/kmod/<uname -r>/{binder,zram}.ko                    3.0.35：所有机型同一个内核配置（zram：Amazon 3.0.35 源码树 drivers/staging/zram，tools/kmod/build-zram.sh）
#   $VD/kmod/<uname -r>/<编号>/{binder,uinput}.ko + uname-v 4.1.15：每个机型 / 固件的内核各编一份（结构体布局按那个内核核对过，
#                                                          docs/imx41.md），uname-v 是那个内核的 `uname -v`，完全一致才加载。
#                                                          uname-v 可以有多行：同一组固件（config 和全部导出 CRC 都相同、只有编译时间不同，
#                                                          docs/imx41.md §10.5）共用一份模块，每行一个固件的 `uname -v`
#   $VD/kmod/extra/<uname -r>/<编号>/zram.ko                 可选模块（0.8.14 起）：4.1.15 的 5.14.1 – 5.15.1.1 固件内核没编 zram
#                                                          （5.16.2.1 起亚马逊编进内核了）。zram.ko 里带着 zsmalloc，压缩用内核自带的 LZO
#                                                          （tools/kmod/build-zram41.sh）。放在套件目录外面：套件的编号（kmod.sets）和
#                                                          kmod.id 都不变，0.8.13 及以前的自动更新照常（docs/imx41.md §11）。
#                                                          只在选中的套件就是 <编号> 时加载；加载失败只记日志，不影响启动。
#   3.10.53（Kindle 8 / KT3，5.16.2.1.1 等）：$VD/boot/kmod/3.10.53-lab126/<编号>/{binder,uinput,zram}.ko + uname-v（Mini 0.4.45 起）。
#                                                          亚马逊 Kindle_src_5.16.2.1.1_4097490002（linux-3.10.53）+ 设备 config 编，没有 MODVERSIONS，
#                                                          vermagic "3.10.53-lab126 preempt mod_unload ARMv7 p2v8"；put_user 走 vd_uaccess.h
#                                                          （直接用内核的 put_user，BINDER_VERSION 返回 -22，用户 #77 的诊断里见过）。
# 两个位置，布局相同：$VD/boot/kmod 随启动脚本 OTA 下发（0.4.45 起），先找它；再找离线包带的 $VD/kmod。
# 已经装好的机器不用重新下载整包就能拿到新内核的模块；boot/kmod 里的套件也会盖过 $VD/kmod 里同一内核的旧套件
# （#77 那台 KT3 的 $VD/kmod 里有一份手放的坏模块，uname-v 能对上）。
# 内核换了（固件升级）而没有对应的模块时一律不加载：宁可起不来（有提示），也不把按别的内核编的模块塞进去。
# 设备节点已经存在的就不加载；模块不会卸载（下次启动直接复用）。
kmod_dir() {
    v=$(uname -v)
    for kr in $VD/boot/kmod $VD/kmod; do
        d=$kr/$(uname -r)
        [ -d "$d" ] || continue
        if ls $d/*.ko >/dev/null 2>&1; then echo $d; return 0; fi
        for s in $d/*/; do
            [ -f "${s}uname-v" ] && kmod_unamev_has "${s}uname-v" "$v" && { echo ${s%/}; return 0; }
        done
    done
    return 1
}
# kmod_unamev_has 文件 版本串：文件里有一行和版本串完全一样（整行比较，不当正则；最后一行没有换行也算）
kmod_unamev_has() {
    while IFS= read -r kul || [ -n "$kul" ]; do [ "$kul" = "$2" ] && return 0; done < "$1"
    return 1
}
# kmod_binder_ready：Android 能用的 binder 已经在了（内核自带或模块已加载的 vndbinder，或 binderfs），和 container.sh 的要求一致
kmod_binder_ready() { grep -qw vndbinder /proc/misc 2>/dev/null || grep -qw binder /proc/filesystems 2>/dev/null; }
# kmod_binder_possible：已经有，或者能找到这个内核的模块套件。都没有就别暂停 Kindle 界面了：以前照样往下走，
# 23 秒后容器才报 "no binder device"、屏幕上什么都没有（巡检 2026-12-08，Kindle 8 用户升到 0.4.44 后）
kmod_binder_possible() {
    kmod_binder_ready && return 0
    kbp=$(kmod_dir) || return 1
    [ -f "$kbp/binder.ko" ] || [ -f "$kbp/binder-compatbrk.ko" ]
}
# kmod_zram_lz4_late：模块不会卸载，改成 ZRAM_LZ4=1 时如果只有 LZO 的那份已经加载着，要等 Kindle 重启才换得上；写一行日志，免得以为已经在用
kmod_zram_lz4_late() {
    [ "${ZRAM_LZ4:-0}" = 1 ] || return 0
    case "$(uname -r)" in 3.*) ;; *) return 0 ;; esac
    grep -qw lz4 "${KZL_ALG:-/sys/block/zram0/comp_algorithm}" 2>/dev/null || t "kmod: zram is already loaded without lz4, ZRAM_LZ4=1 takes effect after a Kindle restart"
    return 0
}
kmod_load() {
    d=$(kmod_dir) || {
        if [ -d $VD/kmod/$(uname -r) ] || [ -d $VD/boot/kmod/$(uname -r) ]; then t "kmod: no modules for this kernel build ($(uname -v))"
        elif [ -d $VD/kmod ] || [ -d $VD/boot/kmod ]; then t "kmod: no module set for kernel $(uname -r) (binder must be built in, or Android cannot start)"; fi
        return 0; }
    for m in tun uinput binder zram; do
        [ -f "$d/$m.ko" ] || continue
        if grep -q "^$m " /proc/modules; then
            # binder 已经在内存里但没人打开（refcnt 0）：先卸掉、换成这个包自己的那份。共存的完整版（#815）或用户自己手放、
            # 按别的配置编的模块（#77 那份 BINDER_VERSION 返回 -22）都会被沿用，Android 起不来，以前只能让用户重启 Kindle
            if [ $m = binder ] && [ "$(cat /sys/module/binder/refcnt 2>/dev/null)" = 0 ] && rmmod binder 2>>$LOG; then
                t "kmod: unloaded an idle binder module (loaded before this start) to load this package's own"
            else
                [ $m = zram ] && kmod_zram_lz4_late
                continue
            fi
        fi
        # 内核里已经有这个设备就不加载。按 /proc/misc 判断，不看 /dev 里的节点：下面 mknod 补建的 /dev/uinput 在模块卸掉后还在，
        # 看节点的话就再也不会加载 uinput（模拟器里卸载后重启 VeraDroid 时出现过）
        case $m in
            binder) grep -qw vndbinder /proc/misc && continue ;;
            tun)    grep -qw tun /proc/misc && continue ;;
            uinput) grep -qw uinput /proc/misc && continue ;;
            zram)   [ -e /sys/block/zram0 ] && continue ;;
        esac
        a=; [ $m = zram ] && a="num_devices=1"   # legacy：Amazon 3.0.35 源码树 drivers/staging/zram 编的（tools/kmod/build-zram.sh）
        ko=$d/$m.ko
        # 3.0.35 的几代固件内核版本号一样，但 Voyage 5.13 的内核开着 CONFIG_COMPAT_BRK：task_struct 里多一个字段，
        # 后面的 pid / tgid 都错开 4 字节。按 PW3 配置编的 binder 在它上面读到的进程号全是乱的（日志里 "binder: 0:0"、
        # 事务目标是一串负数），system_server 一启动就崩、Android 永远开不了机（kv-5136 模拟器实测）。按那份配置另编一个。
        if [ $m = binder ] && [ -f "$d/binder-compatbrk.ko" ] && zcat /proc/config.gz 2>/dev/null | grep -q '^CONFIG_COMPAT_BRK=y'; then
            ko=$d/binder-compatbrk.ko
        fi
        # 3.0 / 3.10 的 zram 只有 LZO。ZRAM_LZ4=1（默认 0）：换成带 lz4 的那份（tools/kmod/zram-lz4，同一份 staging zram 源码 +
        # 4.1.15 的 lib/lz4），加 vd_lz4=1 后 comp_algorithm 才列出 lz4，memory.sh zram_algo_lz4 照常挑它。没有这份就照旧。
        if [ $m = zram ] && [ "${ZRAM_LZ4:-0}" = 1 ]; then
            case "$(uname -r)" in 3.*)
                zx=$VD/boot/kmod/extra/$(uname -r); [ "$d" = "${d%/$(uname -r)}/$(uname -r)" ] || zx=$zx/${d##*/}
                [ -f "$zx/zram.ko" ] && grep -q vd_lz4 "$zx/zram.ko" 2>/dev/null && { ko=$zx/zram.ko; a="$a vd_lz4=1"; } ;;
            esac
        fi
        if insmod "$ko" $a 2>>$LOG; then t "kmod: loaded $m (${ko#$VD/}${a:+ $a})"; else t "kmod: insmod ${ko##*/} failed"; fi
    done
    # 可选模块（只有 4.1 的套件有）：ZRAM_MB=0 时不加载
    kr=${d%%/$(uname -r)*}   # $VD/boot/kmod 或 $VD/kmod
    x=$VD/boot/kmod/extra/$(uname -r)/${d##*/}; [ -f "$x/zram.ko" ] || x=$VD/kmod/extra/$(uname -r)/${d##*/}   # 套件可能在 boot/kmod，它的 extra 还在离线包里
    if [ "$d" != "$kr/$(uname -r)" ] && [ -f "$x/zram.ko" ] && [ "${ZRAM_MB:-0}" -gt 0 ] 2>/dev/null \
       && ! grep -q '^zram ' /proc/modules && [ ! -e /sys/block/zram0 ]; then
        if insmod "$x/zram.ko" num_devices=1 2>>$LOG; then t "kmod: loaded zram (${x#$VD/})"; else t "kmod: insmod ${x#$VD/}/zram.ko failed"; fi
    fi
    # 没有 devtmpfs 自动建节点时，按 /proc/misc 里的次设备号补建（misc 主设备号 10）
    for n in vndbinder:vndbinder tun:net/tun uinput:uinput; do
        name=${n%%:*}; node=/dev/${n#*:}
        [ -e $node ] && continue
        minor=$(awk -v m=$name '$2==m{print $1}' /proc/misc 2>/dev/null)
        [ -n "$minor" ] || continue
        mkdir -p "$(dirname $node)"; mknod $node c 10 $minor && t "kmod: mknod $node"
    done
    return 0
}
