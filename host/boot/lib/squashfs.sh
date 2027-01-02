# SPDX-License-Identifier: GPL-3.0-or-later
# Read-only SquashFS /system mount + writable single-file bind-mount overlays for VeraDroid Mini v0.4.0.
# Zero OverlayFS dependency: Android /system is natively read-only and /data is a separate ext4 mount.
# If system.sqsh is absent or the kernel lacks squashfs, silently falls back to ext4 $R/system.

# In-place sed that preserves the target inode (required when build.prop is bind-mounted over RO SquashFS,
# where `sed -i` fails with EROFS trying to create a temp file in RO /system).
prop_sed_inplace() {
    _psi_tmp="$W/prop.sed.$$"
    sed "$1" "$2" > "$_psi_tmp" 2>/dev/null && cat "$_psi_tmp" > "$2" 2>/dev/null
    _psi_rc=$?
    rm -f "$_psi_tmp"
    return $_psi_rc
}

sqsh_find_image() {
    for _sq in "$SYS/system.sqsh" "$VD/system.sqsh"; do
        [ -f "$_sq" ] && { echo "$_sq"; return 0; }
    done
    return 1
}

sqsh_active() {
    [ -f "$W/sqsh.mounted" ] && grep -q " $R/system squashfs " /proc/mounts 2>/dev/null
}

# Find an already-attached loop block device backed by $1 (supports both /dev/loop/N and /dev/loopN).
sqsh_find_loop() {
    _sfl_img=$1
    for _sfl_bf in /sys/block/loop*/loop/backing_file; do
        [ -r "$_sfl_bf" ] || continue
        _sfl_cur=
        read -r _sfl_cur < "$_sfl_bf" 2>/dev/null || continue
        [ "$_sfl_cur" = "$_sfl_img" ] || continue
        _sfl_n=${_sfl_bf#/sys/block/loop}; _sfl_n=${_sfl_n%%/loop/backing_file}
        for _sfl_dev in "/dev/loop/$_sfl_n" "/dev/loop$_sfl_n"; do
            [ -b "$_sfl_dev" ] && { echo "$_sfl_dev"; return 0; }
        done
    done
    return 1
}

# Mount SquashFS $1 onto $2 read-only, reusing existing loop device or falling back to manual /dev/loop/N + losetup
# (Kindle 3.0.35/4.1.15 BusyBox `mount -o loop` often fails when loop nodes live at /dev/loop/N).
sqsh_loop_mount() {
    _slm_img=$1; _slm_dst=$2
    _slm_dev=
    [ -r "$W/sqsh.loop" ] && read -r _slm_dev < "$W/sqsh.loop" 2>/dev/null || true
    if [ -n "$_slm_dev" ] && [ -b "$_slm_dev" ]; then
        if mount -t squashfs -o ro "$_slm_dev" "$_slm_dst" 2>/dev/null; then
            return 0
        fi
    fi
    _slm_dev=$(sqsh_find_loop "$_slm_img" 2>/dev/null || true)
    if [ -n "$_slm_dev" ] && [ -b "$_slm_dev" ]; then
        if mount -t squashfs -o ro "$_slm_dev" "$_slm_dst" 2>/dev/null; then
            printf '%s\n' "$_slm_dev" > "$W/sqsh.loop" 2>/dev/null || true
            return 0
        fi
    fi
    # vdloop（common.sh，$VD/state/loop-kmod=1）：system.sqsh（Android 读得最多的 /system）也不再在页缓存里多存几份。
    # 在系统盘里（$SYS/system.sqsh，安装器的布局）：模式 1，bio 转给系统盘所在的设备（loopd0 再直通分区），ext4 里那份压缩数据的缓存也省了；
    # 在 vfat 上（$VD/system.sqsh）：模式 2。只读；更新时 sqsh_apply_pending 照样能摘掉它（sqsh_find_loop 也认 loopdN），
    # 停止时 img_release_nested 按 backing_file 摘（和嵌套的普通 loop 一样）
    if type vdloop_on >/dev/null 2>&1 && vdloop_on && _slm_dev=$(vdloop_attach "$_slm_img"); then
        if mount -t squashfs -o ro "$_slm_dev" "$_slm_dst" 2>/dev/null; then
            printf '%s\n' "$_slm_dev" > "$W/sqsh.loop" 2>/dev/null || true
            t "[sqsh] through vdloop mode $(cat /sys/block/${_slm_dev##*/}/loop/vd_mode 2>/dev/null) (${_slm_dev##*/})"
            return 0
        fi
        losetup -d "$_slm_dev" 2>/dev/null || true
    fi
    if mount -t squashfs -o ro,loop "$_slm_img" "$_slm_dst" 2>/dev/null; then
        _slm_dev=$(sqsh_find_loop "$_slm_img" 2>/dev/null || true)
        [ -n "$_slm_dev" ] && printf '%s\n' "$_slm_dev" > "$W/sqsh.loop" 2>/dev/null || true
        return 0
    fi
    for _slm_dev in /dev/loop/[0-9]* /dev/loop[0-9]*; do
        [ -b "$_slm_dev" ] || continue
        losetup "$_slm_dev" >/dev/null 2>&1 && continue
        losetup "$_slm_dev" "$_slm_img" 2>/dev/null || continue
        if mount -t squashfs -o ro "$_slm_dev" "$_slm_dst" 2>/dev/null; then
            printf '%s\n' "$_slm_dev" > "$W/sqsh.loop" 2>/dev/null || true
            return 0
        fi
        losetup -d "$_slm_dev" 2>/dev/null || true
    done
    return 1
}

sqsh_apply_pending() {
    [ -s "$SYS/system.sqsh.new" ] || return 0
    grep -q " $R/system squashfs " /proc/mounts 2>/dev/null && return 0
    if [ "$(dd if="$SYS/system.sqsh.new" bs=4 count=1 2>/dev/null)" != "hsqs" ]; then
        t "[sqsh] discarding invalid system.sqsh.new (bad magic)"
        rm -f "$SYS/system.sqsh.new" "$SYS/system.sqsh.new.sha256" 2>/dev/null || true
        return 0
    fi
    _sap_want=$(head -n 1 "$SYS/system.sqsh.new.sha256" 2>/dev/null | tr -cd '0-9a-fA-F' | tr 'A-Z' 'a-z')
    if [ -n "$_sap_want" ] && command -v sha256sum >/dev/null 2>&1; then
        _sap_got=$(sha256sum "$SYS/system.sqsh.new" 2>/dev/null | awk '{print tolower($1); exit}')
        if [ "$_sap_got" != "$_sap_want" ]; then
            t "[sqsh] discarding corrupt system.sqsh.new (sha256 mismatch)"
            rm -f "$SYS/system.sqsh.new" "$SYS/system.sqsh.new.sha256" 2>/dev/null || true
            return 0
        fi
    fi
    _sap_old_loop=$(sqsh_find_loop "$SYS/system.sqsh" 2>/dev/null || true)
    [ -n "$_sap_old_loop" ] && losetup -d "$_sap_old_loop" 2>/dev/null || true
    rm -f "$W/sqsh.loop" 2>/dev/null || true
    if mv -f "$SYS/system.sqsh.new" "$SYS/system.sqsh" 2>/dev/null; then
        [ -n "$_sap_want" ] && printf '%s\n' "$_sap_want" > "$SYS/.sqsh.sha256" 2>/dev/null || true
        rm -f "$SYS/system.sqsh.new.sha256" 2>/dev/null || true
        t "[sqsh] applied pending OTA system.sqsh update"
    fi
    return 0
}

# 启动镜像（/system/framework/arm：boot.art、boot*.oat，约 70 MB）不压缩的副本（Mini 比完整版卡：#484 KV）。
# 系统镜像是 gzip 压缩的 squashfs，Android 一直在读这几个文件；内存紧的机型上它们的缓存常被挤掉，挤掉后每次缺页都要重新解压
# 32 KB，单核机器上一直占着 CPU。开机完成后在后台拷一份到系统盘（$SYS/hotboot/<镜像大小-时间>/，空间够才拷），下次启动
# 把它绑在 /system/framework/arm 上：内容一字不差（boot.art 的校验和、应用编好的 odex 都照旧有效），只是不用再解压。
# 系统镜像换了（大小 / 时间变了）旧副本自动作废、删掉。SQSH_HOTBOOT=0 关掉。
sqsh_hot_dir() { # $1 = 镜像文件
    [ -n "$1" ] && [ -f "$1" ] || return 1
    echo "$SYS/hotboot/$(stat -c %s-%Y "$1" 2>/dev/null)"
}
sqsh_hot_bind() { # $1 = 镜像文件  $2 = 1（在容器的挂载命名空间里）
    [ "${SQSH_HOTBOOT:-1}" = 1 ] || return 0
    _sh_d=$(sqsh_hot_dir "$1") || return 0
    [ -f "$_sh_d/.complete" ] && [ -d "$R/system/framework/arm" ] || return 0
    grep -q " $R/system/framework/arm " /proc/mounts 2>/dev/null && return 0
    if mount --bind "$_sh_d" "$R/system/framework/arm" 2>/dev/null; then
        [ "$2" = 1 ] || t "[sqsh] boot image served uncompressed from ${_sh_d#$SYS/}"
    fi
    return 0
}
# 开机完成后后台调（afterboot.sh）。已经有了 / 空间不够（拷完至少还剩 150 MB）/ 系统镜像没挂上就什么都不做
sqsh_hot_prepare() {
    [ "${SQSH_HOTBOOT:-1}" = 1 ] || return 0
    _hp_img=$(sqsh_find_image) || return 0
    grep -q " $R/system squashfs " /proc/mounts 2>/dev/null || [ -f "$W/sqsh.mounted" ] || return 0
    _hp_d=$(sqsh_hot_dir "$_hp_img") || return 0
    for _hp_o in "$SYS"/hotboot/*; do [ -d "$_hp_o" ] && [ "$_hp_o" != "$_hp_d" ] && [ "$_hp_o" != "$_hp_d-lib" ] && rm -rf "$_hp_o"; done
    [ -f "$_hp_d/.complete" ] && return 0
    # 系统镜像挂在宿主上就直接读；挂在容器自己的挂载命名空间里（老机型）就从容器 init 的 /proc/<pid>/root 读
    _hp_src=$R/system/framework/arm; _hp_mf=/proc/mounts
    if [ ! -f "$_hp_src/boot.art" ]; then
        _hp_pid=$(cat "$W/pid" 2>/dev/null)
        [ -n "$_hp_pid" ] && [ -f "/proc/$_hp_pid/root/system/framework/arm/boot.art" ] || return 0
        _hp_src=/proc/$_hp_pid/root/system/framework/arm; _hp_mf=/proc/$_hp_pid/mounts
    fi
    # 已经绑着副本的话源目录就是副本本身：不用拷
    grep -q "/system/framework/arm " "$_hp_mf" 2>/dev/null && return 0
    _hp_need=$(du -sk "$_hp_src" 2>/dev/null | awk '{print $1}')
    _hp_free=$(df -k "$SYS" 2>/dev/null | awk 'NR == 2 {print $4}')
    case "$_hp_need$_hp_free" in ''|*[!0-9]*) return 0 ;; esac
    if [ $((_hp_free - _hp_need)) -lt "${SQSH_HOTBOOT_RESERVE:-153600}" ] 2>/dev/null; then t "[sqsh] hotboot: not enough room (need ${_hp_need} KB, free ${_hp_free} KB), boot image stays compressed"; return 0; fi
    rm -rf "$_hp_d.tmp" "$_hp_d"; mkdir -p "$_hp_d.tmp" || return 0
    if cp -a "$_hp_src"/. "$_hp_d.tmp"/ 2>/dev/null && sync; then
        _hp_bad=
        for _hp_f in "$_hp_src"/*; do [ -f "$_hp_f" ] || continue; cmp -s "$_hp_f" "$_hp_d.tmp/${_hp_f##*/}" || { _hp_bad=${_hp_f##*/}; break; }; done
        if [ -z "$_hp_bad" ] && mv "$_hp_d.tmp" "$_hp_d" && : > "$_hp_d/.complete"; then
            t "[sqsh] hotboot: uncompressed boot image copy ready (${_hp_need} KB), used from the next start"
            return 0
        fi
    fi
    rm -rf "$_hp_d.tmp" "$_hp_d"; t "[sqsh] hotboot: copy failed${_hp_bad:+ ($_hp_bad differs)}, boot image stays compressed"
    return 0
}
# 系统库（/system/lib，约 60 MB）同样的不压缩副本（$SYS/hotboot/<镜像大小-时间>-lib/）：KT2（256 MB，0.4.140 用户日志）启动镜像已经不压缩，
# 两天仍有 233 万次主缺页，系统库被挤出缓存后每次缺页还是要解压。从镜像另外只读挂一份来拷（/system/lib 上可能已经绑着补丁过的库）。
# hw/、libvdshim.so、alarmfix / epwfix 照旧绑在它上面。拷完要还剩 300 MB；以后剩余不到 100 MB 时开机删掉副本还给用户。SQSH_HOTLIB=0 关掉。
sqsh_hotlib_bind() { # $1 = 镜像文件  $2 = 1（在容器的挂载命名空间里）
    _sl_d=$(sqsh_hot_dir "$1") || return 0; _sl_d=$_sl_d-lib
    [ -f "$_sl_d/.complete" ] && [ -d "$R/system/lib" ] || return 0
    grep -q " $R/system/lib " /proc/mounts 2>/dev/null && return 0
    if [ "$2" != 1 ]; then
        _sl_free=$(df -k "$SYS" 2>/dev/null | awk 'NR == 2 {print $4}')
        if [ "${SQSH_HOTBOOT:-1}" != 1 ] || [ "${SQSH_HOTLIB:-1}" != 1 ] || [ "${_sl_free:-999999}" -lt "${SQSH_HOTLIB_MIN:-102400}" ] 2>/dev/null; then
            rm -rf "$_sl_d"; t "[sqsh] hotlib: copy removed (free ${_sl_free:-?} KB)"; return 0
        fi
    fi
    if mount --bind "$_sl_d" "$R/system/lib" 2>/dev/null; then
        mount -o remount,ro,bind "$R/system/lib" 2>/dev/null || true     # 和镜像一样只读
        [ "$2" = 1 ] || t "[sqsh] system libraries served uncompressed from ${_sl_d#$SYS/}"
    fi
    return 0
}
sqsh_hotlib_prepare() { # 开机完成后后台调，排在 sqsh_hot_prepare 后面
    [ "${SQSH_HOTBOOT:-1}" = 1 ] && [ "${SQSH_HOTLIB:-1}" = 1 ] || return 0
    _lp_img=$(sqsh_find_image) || return 0
    [ -f "$W/sqsh.mounted" ] || return 0
    _lp_d=$(sqsh_hot_dir "$_lp_img") || return 0; _lp_d=$_lp_d-lib
    [ -f "$_lp_d/.complete" ] && return 0
    _lp_dev=; [ -r "$W/sqsh.loop" ] && read -r _lp_dev < "$W/sqsh.loop" 2>/dev/null
    [ -n "$_lp_dev" ] && [ -b "$_lp_dev" ] || return 0
    _lp_m=$W/sqsh.src; mkdir -p "$_lp_m" || return 0
    mount -t squashfs -o ro "$_lp_dev" "$_lp_m" 2>/dev/null || { rmdir "$_lp_m" 2>/dev/null; return 0; }
    _lp_need=$(du -sk "$_lp_m/lib" 2>/dev/null | awk '{print $1}'); _lp_free=$(df -k "$SYS" 2>/dev/null | awk 'NR == 2 {print $4}')
    _lp_ok=0
    case "${_lp_need:-x}${_lp_free:-x}" in
        *[!0-9]*) ;;
        *) if [ $((_lp_free - _lp_need)) -lt "${SQSH_HOTLIB_RESERVE:-307200}" ]; then
               t "[sqsh] hotlib: not enough room (need $_lp_need KB, free $_lp_free KB), libraries stay compressed"
           else
               rm -rf "$_lp_d.tmp" "$_lp_d"
               if mkdir -p "$_lp_d.tmp" && cp -a "$_lp_m/lib"/. "$_lp_d.tmp"/ 2>/dev/null && sync; then
                   _lp_ok=1
                   for _lp_f in "$_lp_m/lib"/* "$_lp_m/lib"/*/*; do
                       [ -f "$_lp_f" ] || continue
                       cmp -s "$_lp_f" "$_lp_d.tmp/${_lp_f#"$_lp_m"/lib/}" || { _lp_ok=0; break; }
                   done
               fi
               if [ "$_lp_ok" = 1 ] && mv "$_lp_d.tmp" "$_lp_d" && : > "$_lp_d/.complete"; then
                   t "[sqsh] hotlib: uncompressed library copy ready ($_lp_need KB), used from the next start"
               else rm -rf "$_lp_d.tmp" "$_lp_d"; t "[sqsh] hotlib: copy failed, libraries stay compressed"; fi
           fi ;;
    esac
    umount "$_lp_m" 2>/dev/null || umount -l "$_lp_m" 2>/dev/null; rmdir "$_lp_m" 2>/dev/null
    return 0
}
sqsh_mount() {
    _sq_in_ns=0
    [ "$1" = "--in-ns" ] && _sq_in_ns=1
    [ "$_sq_in_ns" = 0 ] && sqsh_apply_pending
    _sq_img=$(sqsh_find_image) || return 0
    grep -qw squashfs /proc/filesystems 2>/dev/null || {
        t "[sqsh] kernel lacks squashfs, using ext4 /system"
        return 0
    }
    mkdir -p "$R/system" 2>/dev/null || true
    if [ "$_sq_in_ns" = 1 ]; then
        if [ ! -e "$R/system/bin/app_process32" ] && [ ! -e "$R/system/bin/app_process" ]; then
            if ! sqsh_loop_mount "$_sq_img" "$R/system"; then
                echo "veradroid: [sqsh] failed to mount $_sq_img on $R/system inside ns" >&2
                return 1
            fi
        fi
    elif ! grep -q " $R/system squashfs " /proc/mounts 2>/dev/null; then
        if ! sqsh_loop_mount "$_sq_img" "$R/system"; then
            t "[sqsh] failed to mount $_sq_img on $R/system, falling back to ext4"
            return 0
        fi
        t "[sqsh] mounted $_sq_img read-only on $R/system ($(cat "$W/sqsh.loop" 2>/dev/null || echo loop))"
    fi
    : > "$W/sqsh.mounted" 2>/dev/null || true
    sqsh_hot_bind "$_sq_img" "$_sq_in_ns"
    sqsh_hotlib_bind "$_sq_img" "$_sq_in_ns"

    # Bind-mount writable RAM copy of build.prop so props_apply / memory.sh work transparently
    if [ -f "$R/system/build.prop" ]; then
        if [ "$_sq_in_ns" = 1 ]; then
            [ -f "$W/build.prop" ] || { cp -f "$R/system/build.prop" "$W/build.prop" 2>/dev/null && chmod 644 "$W/build.prop" 2>/dev/null; }
            [ -f "$W/build.prop" ] && mount --bind "$W/build.prop" "$R/system/build.prop" 2>/dev/null || true
        elif ! grep -q " $R/system/build.prop " /proc/mounts 2>/dev/null; then
            cp -f "$R/system/build.prop" "$W/build.prop" 2>/dev/null \
                && chmod 644 "$W/build.prop" 2>/dev/null \
                && mount --bind "$W/build.prop" "$R/system/build.prop" 2>/dev/null || true
        fi
    fi

    # Bind-mount writable RAM copy of /system/usr/keylayout so page_keys_layout() (KV fsr_keypad.kl / OA gpio-keys.kl)
    # can write & live-update keylayouts over read-only SquashFS with zero EROFS.
    if [ -d "$R/system/usr/keylayout" ]; then
        if [ "$_sq_in_ns" = 1 ]; then
            if [ ! -d "$W/keylayout" ]; then
                mkdir -p "$W/keylayout" 2>/dev/null \
                    && cp -a "$R/system/usr/keylayout"/. "$W/keylayout/" 2>/dev/null || true
            fi
            [ -d "$W/keylayout" ] && mount --bind "$W/keylayout" "$R/system/usr/keylayout" 2>/dev/null || true
        elif ! grep -q " $R/system/usr/keylayout " /proc/mounts 2>/dev/null; then
            mkdir -p "$W/keylayout" 2>/dev/null \
                && cp -a "$R/system/usr/keylayout"/. "$W/keylayout/" 2>/dev/null \
                && mount --bind "$W/keylayout" "$R/system/usr/keylayout" 2>/dev/null || true
        fi
    fi

    # Bind-mount OTA-updated MiniStub.apk over read-only SquashFS if present
    if [ -f "$SYS/apks/MiniStub.apk" ] && [ -f "$R/system/priv-app/MiniStub/MiniStub.apk" ]; then
        if [ "$_sq_in_ns" = 1 ] || ! grep -q " $R/system/priv-app/MiniStub/MiniStub.apk " /proc/mounts 2>/dev/null; then
            mount --bind "$SYS/apks/MiniStub.apk" "$R/system/priv-app/MiniStub/MiniStub.apk" 2>/dev/null \
                && { [ "$_sq_in_ns" = 1 ] || t "[sqsh] bound OTA MiniStub.apk"; } || true
        fi
    fi

    # hwcomposer.kindle.so（系统合成，android/hwcomposer，和完整版同一个文件）：SquashFS 镜像里没有这个模块，/system/lib/hw 只读，
    # 下面那段按文件绑定的办法装不上（目标文件不存在），Mini 一直跑的是 SurfaceFlinger 的软件 GLES：每一帧都直接画进显示桥正在读
    # 的那一页，libagl 一个矩形分两个三角形先后画，桥接读到画了一半的帧就是三角形 / 45 度斜线花屏（2026-12-12 群反馈，模拟器
    # TEARCHECK：pw3 12 轮面板 78 次，pw5 95 次；只关单页还剩 31 次）。和 keylayout 一样换成内存里的副本（镜像原有的
    # gralloc / keystore + bin/ 里的模块）再绑定上去；模块和显示桥用 fb.lock 同步。KFB_HWC=0 时模块看到 hwc.off 不加载。
    if [ -f "$VD/bin/hwcomposer.kindle.so" ] && [ -d "$R/system/lib/hw" ] && [ ! -f "$R/system/lib/hw/hwcomposer.kindle.so" ]; then
        if [ ! -f "$W/hw/hwcomposer.kindle.so" ] || ! cmp -s "$VD/bin/hwcomposer.kindle.so" "$W/hw/hwcomposer.kindle.so"; then
            rm -rf "$W/hw.new" && mkdir -p "$W/hw.new" && cp -a "$R/system/lib/hw"/. "$W/hw.new/" 2>/dev/null \
                && cp "$VD/bin/hwcomposer.kindle.so" "$W/hw.new/hwcomposer.kindle.so" && chmod 644 "$W/hw.new/hwcomposer.kindle.so" \
                && rm -rf "$W/hw" && mv "$W/hw.new" "$W/hw" || rm -rf "$W/hw.new"
        fi
        if [ -f "$W/hw/hwcomposer.kindle.so" ]; then
            if [ "$_sq_in_ns" = 1 ]; then
                mount --bind "$W/hw" "$R/system/lib/hw" 2>/dev/null || true
            elif ! grep -q " $R/system/lib/hw " /proc/mounts 2>/dev/null; then
                mount --bind "$W/hw" "$R/system/lib/hw" 2>/dev/null && t "[sqsh] hwcomposer.kindle.so installed (RAM copy of /system/lib/hw)" || true
            fi
        fi
    fi

    # Bind-mount updated libvdshim.so / hwcomposer.kindle.so over read-only SquashFS if newer
    if [ -f "$VD/bin/libvdshim.so" ] && [ -f "$R/system/lib/libvdshim.so" ] &&
       ! cmp -s "$VD/bin/libvdshim.so" "$R/system/lib/libvdshim.so"; then
        if [ "$_sq_in_ns" = 1 ] || ! grep -q " $R/system/lib/libvdshim.so " /proc/mounts 2>/dev/null; then
            mount --bind "$VD/bin/libvdshim.so" "$R/system/lib/libvdshim.so" 2>/dev/null || true
        fi
    fi
    if [ -f "$VD/bin/hwcomposer.kindle.so" ] && [ -f "$R/system/lib/hw/hwcomposer.kindle.so" ] &&
       ! cmp -s "$VD/bin/hwcomposer.kindle.so" "$R/system/lib/hw/hwcomposer.kindle.so"; then
        if [ "$_sq_in_ns" = 1 ] || ! grep -q " $R/system/lib/hw/hwcomposer.kindle.so " /proc/mounts 2>/dev/null; then
            mount --bind "$VD/bin/hwcomposer.kindle.so" "$R/system/lib/hw/hwcomposer.kindle.so" 2>/dev/null || true
        fi
    fi
    return 0
}

sqsh_umount() {
    for _mp in \
        "$R/system/framework/oat/arm/services.odex" \
        "$R/system/framework/services.jar" \
        "$R/system/framework/arm" \
        "$R/system/build.prop" \
        "$R/system/usr/keylayout" \
        "$R/system/priv-app/MiniStub/MiniStub.apk" \
        "$R/system/lib/libvdshim.so" \
        "$R/system/lib/hw/hwcomposer.kindle.so" \
        "$R/system/lib/hw" \
        "$R/system/lib" \
        "$W/sqsh.src" \
        "$R/system/bin/netd"; do
        grep -q " $_mp " /proc/mounts 2>/dev/null && { umount "$_mp" 2>/dev/null || umount -l "$_mp" 2>/dev/null || true; }
    done
    if grep -q " $R/system squashfs " /proc/mounts 2>/dev/null; then
        umount "$R/system" 2>/dev/null || umount -l "$R/system" 2>/dev/null || true
    fi
    _su_dev=
    [ -r "$W/sqsh.loop" ] && read -r _su_dev < "$W/sqsh.loop" 2>/dev/null || true
    [ -n "$_su_dev" ] && [ -b "$_su_dev" ] && losetup -d "$_su_dev" 2>/dev/null || true
    # Fallback: detach any remaining loop backed by system.sqsh even if $W/sqsh.loop was missing or umount -l needed a tick
    for _su_bf in /sys/block/loop*/loop/backing_file; do
        [ -r "$_su_bf" ] || continue
        _su_f=
        read -r _su_f < "$_su_bf" 2>/dev/null || continue
        case "$_su_f" in
            *system.sqsh*)
                _su_n=${_su_bf#/sys/block/loop}; _su_n=${_su_n%%/loop/backing_file}
                for _su_d in "/dev/loop/$_su_n" "/dev/loop$_su_n"; do
                    [ -b "$_su_d" ] && losetup -d "$_su_d" 2>/dev/null || true
                done ;;
        esac
    done
    rm -rf "$W/sqsh.mounted" "$W/build.prop" "$W/keylayout" "$W/sqsh.loop" 2>/dev/null || true
    return 0
}
