#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Standalone installer for VeraDroid Mini (100% isolated from full VeraDroid).
#   Install root:  /mnt/base-us/veradroid-mini
#   System image:  /mnt/base-us/veradroid-mini-sys.img (1280 MB default)
#   System mount:  /mnt/base-us/system/veradroid-mini
#   Runtime shm:   /dev/shm/veradroid-mini
#   Bookshelf:     /mnt/us/documents/VeraDroid-Mini.sh
#   Uninstaller:   /mnt/base-us/veradroid-mini/boot/uninstall.sh
#
# Supports both offline (veradroid-mini-*.tar.gz in /mnt/us/documents/ or /mnt/us/)
# and online (https://veradroid.wenjin.jp/bundles/veradroid-mini-<fam>-0.1.0.tar.gz).
set -eu

PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
export PATH

VD=/mnt/base-us/veradroid-mini
SYS=/mnt/base-us/system/veradroid-mini
SYSTEM_IMG=/mnt/base-us/veradroid-mini-sys.img
W=/dev/shm/veradroid-mini
MINI_VER=${MINI_VER:-0.1.0}
MINI_BUILD=${MINI_BUILD:-0.4.17}
MINI_IMG_MB=${MINI_IMG_MB:-auto}
MINI_BASE_URL=${MINI_BASE_URL:-https://veradroid.wenjin.jp/bundles}
MINI_MANIFEST_URL=${MINI_MANIFEST_URL:-https://veradroid.wenjin.jp/static/bootstrap-mini.json}
SCRIPT_DIR=${MINI_SCRIPT_DIR:-$(cd "$(dirname "$0")" 2>/dev/null && pwd || echo /mnt/us/documents)}

mkdir -p "$VD/logs" "$VD/state" "$VD/tmp" 2>/dev/null || true
LOG="$VD/logs/install.log"
exec >>"$LOG" 2>&1
echo "=== $(date) VeraDroid Mini bootstrap ($MINI_VER) ==="

# Prevent Kindle screensaver from sleeping and hiding install progress (3-6 min)
STAGE=
KEEPAWAKE_F="$VD/state/keepawake.orig"
mini_restore_screensaver() {
    _ka_v=0
    [ -r "$KEEPAWAKE_F" ] && _ka_v=$(cat "$KEEPAWAKE_F" 2>/dev/null || echo 0)
    case "$_ka_v" in 0|1) ;; *) _ka_v=0 ;; esac
    lipc-set-prop -i com.lab126.powerd preventScreenSaver "$_ka_v" 2>/dev/null \
        || lipc-set-prop com.lab126.powerd preventScreenSaver "$_ka_v" 2>/dev/null || true
    rm -f "$KEEPAWAKE_F" 2>/dev/null || true
}
mini_cleanup() {
    [ "${_own_lock:-0}" = 1 ] && rm -rf "$INSTALL_LOCK" 2>/dev/null || true
    [ -n "$STAGE" ] && rm -rf "$STAGE" 2>/dev/null || true
    if command -v mini_umount_sys >/dev/null 2>&1; then
        mini_umount_sys 2>/dev/null || true
    fi
    mini_restore_screensaver
}
if [ ! -f "$KEEPAWAKE_F" ]; then
    _ka_orig=$(lipc-get-prop com.lab126.powerd preventScreenSaver 2>/dev/null || echo 0)
    case "$_ka_orig" in 0|1) ;; *) _ka_orig=0 ;; esac
    printf '%s\n' "$_ka_orig" > "$KEEPAWAKE_F" 2>/dev/null || true
fi
lipc-set-prop -i com.lab126.powerd preventScreenSaver 1 2>/dev/null \
    || lipc-set-prop com.lab126.powerd preventScreenSaver 1 2>/dev/null || true
trap mini_cleanup EXIT

# --- Screen helper (fbink preferred, eips ASCII fallback) ---
FBINK_BIN=
for _c in "$VD/bin/fbink" "$(command -v fbink 2>/dev/null || true)" /var/local/kmc/bin/fbink /mnt/us/libkh/bin/fbink /mnt/us/koreader/fbink; do
    [ -n "$_c" ] && [ -x "$_c" ] && "$_c" -e >/dev/null 2>&1 && { FBINK_BIN=$_c; break; }
done
FONT_BIN=
for _f in /usr/java/lib/fonts/STHeitiMedium.ttf /usr/java/lib/fonts/STSongMedium.ttf /usr/java/lib/fonts/MYingHeiSMedium.ttf; do
    [ -f "$_f" ] && { FONT_BIN=$_f; break; }
done

say() {
    # 变量名不能和调用方重名：sh 没有局部变量，以前这里写 _en，下载进度循环里的 _en（标签）每刷新一次就被整句覆盖，
    # 屏幕上的英文进度越拼越长（2026-12-08 模拟器：“... 0.0 MB (18 KB/s, 4x, 4s) 77.1 MB (19733 ...”）
    _say_msg=$1
    _say_en=${2:-$1}
    _say_px=${3:-26}
    echo "[install] $_say_msg"
    if [ -n "$FBINK_BIN" ] && [ -x "$FBINK_BIN" ] && [ -n "$FONT_BIN" ]; then
        "$FBINK_BIN" -q -c -t regular="$FONT_BIN",px="$_say_px",top=40,left=30,right=30 "$_say_msg" >/dev/null 2>&1 && return 0
    fi
    if command -v eips >/dev/null 2>&1; then
        eips -c >/dev/null 2>&1 || true
        # eips 只画一行、超出屏宽的部分直接丢掉（PW3 上“空间不足”只剩半句，看不到要多少 MB）：按屏宽折行逐行画
        _say_cols=$(awk -F, '{c=int($1/16)-3; if (c<30) c=30; print c; exit}' /sys/class/graphics/fb0/virtual_size 2>/dev/null)
        _say_row=4
        printf '%s\n' "$_say_en" | awk -v w="${_say_cols:-60}" '{
            n=split($0, a, " "); l="";
            for (i=1; i<=n; i++) { if (l != "" && length(l)+1+length(a[i]) > w) { print l; l=a[i] } else { l = (l=="" ? a[i] : l " " a[i]) } }
            if (l != "") print l }' | while IFS= read -r _say_ln; do
            eips 1 "$_say_row" "$_say_ln" >/dev/null 2>&1 || true
            _say_row=$((_say_row + 1))
        done
    fi
}

die() {
    say "VeraDroid Mini 安装失败：$1" "VeraDroid Mini install failed: ${2:-$1}"
    sleep 8
    exit 1
}

# --- 0a. 固件太旧（2026-12-08，模拟器 KT3 5.9.7）：5.10.1.x 及以前的固件带 BusyBox 1.17，shell 没有 command、dd 不认 conv=、
# grep 不认 -E，安装器建系统盘那步就失败，启动脚本也跑不起来；5.10.2 起是 1.28.3（和 5.12 – 5.16 相同，都验证过）。
# 这些老内核的 binder 模块其实都有了（boot/kmod），缺的是宿主工具，所以这里直接说清楚、什么都不改。
# 这一段只用 1.17 也有的写法；老 shell 没有 command，say 画不到屏上，直接调 eips。
_bb=$(busybox 2>&1 | head -n 1 || true)
case "$_bb" in
    *"BusyBox v1."[0-9]" "*|*"BusyBox v1."[0-9]"."*|*"BusyBox v1.1"[0-9]"."*|*"BusyBox v1.2"[0-7]"."*)
        echo "[install] firmware too old: ${_bb%% (*} (need BusyBox >= 1.28, firmware >= 5.10.2)"
        eips -c >/dev/null 2>&1 || true
        eips 1 4 "VeraDroid Mini: Kindle firmware too old." >/dev/null 2>&1 || true
        eips 1 5 "Please update Kindle to 5.10.2 or newer." >/dev/null 2>&1 || true
        eips 1 6 "Nothing was changed." >/dev/null 2>&1 || true
        die "这台 Kindle 的固件太旧（${_bb%% (*}），Mini 需要 5.10.2 或更新的固件。请先更新 Kindle 固件再安装（没有改动你的 Kindle）" \
            "Kindle firmware too old (${_bb%% (*}); Mini needs firmware 5.10.2 or newer (nothing was changed)" ;;
esac

# --- 0. 只允许一个安装器在跑 ---
# 墨水屏上下载/建镜像时画面很久不变，用户常会再点一次书架的「安装」或 KUAL 菜单：两个安装器同时下载、合并、改名同一个
# .part，后一个在 mv 时失败退出，前一个装到一半的文件也可能被另一个截断（2026-12-08 模拟器 pw5b 复现：
# “mv: can't rename ...tar.gz.part: No such file or directory”）。用目录锁 + pid，占着锁的进程还活着就提示后退出。
INSTALL_LOCK="$VD/state/install.lock"
_own_lock=0
if ! mkdir "$INSTALL_LOCK" 2>/dev/null; then
    _lk_pid=$(cat "$INSTALL_LOCK/pid" 2>/dev/null || true)
    if [ -n "$_lk_pid" ] && [ "$_lk_pid" != "$$" ] && kill -0 "$_lk_pid" 2>/dev/null; then
        echo "[install] another installer is already running (pid $_lk_pid); this one exits without touching anything"
        say "VeraDroid Mini 正在安装中，请耐心等待（不用再点）..." "VeraDroid Mini is already installing, please wait..."
        trap - EXIT
        exit 0
    fi
    rm -rf "$INSTALL_LOCK" 2>/dev/null || true
    mkdir "$INSTALL_LOCK" 2>/dev/null || true
fi
echo "$$" > "$INSTALL_LOCK/pid" 2>/dev/null || true
_own_lock=1

# --- 1. Detect kernel family & exact 21-model ID ---
KREL=$(uname -r)
if [ -n "${MINI_FAMILY:-}" ]; then
    FAM=$MINI_FAMILY
else
    case "$KREL" in
        3.*|4.1.*) FAM=legacy ;;
        4.9.*)     FAM=k49 ;;
        5.*|6.*)   FAM=pw6 ;;
        *)         FAM=k49 ;;
    esac
fi
mini_detect_model() {
    [ -n "${MINI_MODEL:-}" ] && { echo "$MINI_MODEL"; return 0; }
    _md=
    _dt=$(tr '\0' ' ' < /proc/device-tree/compatible 2>/dev/null || true)
    _res=$(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null || true)
    _sn3=$(cut -c4-6 /proc/usid 2>/dev/null || true)
    [ -n "$_sn3" ] || _sn3=$(idme -g serial 2>/dev/null | cut -c4-6 || true)
    case "$KREL" in
        3.*)
            case "$(cut -c1-3 /proc/board_id 2>/dev/null || true)" in
                027|02A|02E|02F) _md=pw2 ;;
                01A|01B|025|026|047|048) _md=kv ;;
                051|052|053|054|055|056) _md=kt2 ;;
                091|092|093|094|095|096) _md=kt3 ;;
                067|068|13G) _md=pw3 ;;
                078|079|07F) _md=oa1 ;;
            esac
            if [ -z "$_md" ]; then
                _mt=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)
                if grep -q 'Name="fsr_keypad"' /proc/bus/input/devices 2>/dev/null; then _md=kv
                elif grep -qi 'zforce' /proc/bus/input/devices 2>/dev/null; then
                    [ "${_mt:-0}" -ge 350000 ] 2>/dev/null && _md=kt3 || _md=kt2
                else
                    _ss=$(awk -F'[:x p]' '/^U:/ { w=$2; h=$3; if (w+0 > 0) { print (w < h ? w : h); exit } }' /sys/class/graphics/fb0/modes 2>/dev/null || true)
                    case "$_ss" in
                        600) [ "${_mt:-0}" -ge 350000 ] 2>/dev/null && _md=kt3 || _md=kt2 ;;
                        758) _md=pw2 ;;
                        1072) _md=pw3 ;;
                    esac
                fi
            fi ;;
        4.1.*)
            case "$_dt" in
                *imx7d-zelda*) [ -e /proc/self/ns/pid ] && _md=ko3 || _md=oa2 ;;
                *imx6sll*)
                    _ss=$(awk -F'[:x p]' '/^U:/ { w=$2; h=$3; if (w+0 > 0) { print (w < h ? w : h); exit } }' /sys/class/graphics/fb0/modes 2>/dev/null || true)
                    [ "$_ss" = 600 ] && _md=kt4 || _md=pw4 ;;
            esac
            if [ -z "$_md" ]; then
                _sn6=$(cut -c1-6 /proc/usid 2>/dev/null || true)
                [ -n "$_sn6" ] || _sn6=$(idme -g serial 2>/dev/null | cut -c1-6 || true)
                case "$_sn6" in
                    G000P1|G000S1|G000SA|G000S2) _md=oa2 ;;
                    G000PP) _md=pw4 ;;
                    G000WL|G000WM|G000WN|G000WP|G000WQ|G0011L) _md=ko3 ;;   # Oasis 3（同完整版 tester.sh 的 11L / 0WL-0WQ）
                esac
            fi ;;
        *)
            case "$_dt" in
                *sangria*) _md=pw6 ;;
                *seabreeze*) _md=cs ;;
                *pw7*) _md=pw7 ;;
                *po8*|*prosecco*|*platpo8*|*kt7*|*kc2026*|*basic6*) _md=kt7 ;;
                *paloma*|*pa6*) _md=ks3 ;;
                *calvados*|*cs8*) _md=ksc ;;
                *malbec*) _md=pw5 ;;
                *rossini*) _md=kt6 ;;
                *cava*) _md=kt5 ;;
                *barolo*) _md=ks ;;
                *pisco*) _md=ks2 ;;
            esac
            case "$_sn3" in
                6HQ|6HR|6HN|6HP|5W6|5W5|56T|56S|56U|56V) _md=kt7 ;;
                33W|33X) _md=pw6 ;;
                5R0|5R1|5R2|5R3|5R4|5R5|65N|65P|65Q) _md=pw7 ;;
                4PG|4PE|4PL|4F8|4FA|454) _md=ks3 ;;
                4VX|4PF|4PH|4F9|4FB|46P) _md=ksc ;;
            esac
            if [ -z "$_md" ]; then
                case "$_dt" in
                    *mt8110*)
                        case "${_res%%,*}" in
                            1236|1248) _md=pw5 ;;
                            1860|1872|2480)
                                case "$_sn3" in
                                    27J|2BL|263|227|2BM|23L|23M|270) _md=ks ;;
                                    3V0|3V1|3X5|3UV|3X4|3X3|41E|410|3XE) _md=ks2 ;;
                                    *) [ "${_res%%,*}" = 1872 ] && _md=ks2 || _md=ks ;;
                                esac ;;
                            1072) case "$(stat -f -c %T /mnt/base-us 2>/dev/null || true)" in
                                      vfat|msdos) _md=kt5 ;;
                                      *) _md=kt6 ;;
                                  esac ;;
                        esac ;;
                esac
            fi
            if [ -z "$_md" ] && [ "${_res%%,*}" = 1272 ]; then
                if [ "$(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null || true)" = 32 ] || grep -q '^cfa ' /proc/modules 2>/dev/null; then _md=cs; fi
            fi
            if [ -z "$_md" ]; then
                case "$KREL" in
                    5.*|6.*)
                        case "$_res" in
                            1272,*) _md=pw6 ;;
                            1072,*|1088,*) _md=kt7 ;;
                            *) _md=pw7 ;;
                        esac ;;
                esac
            fi ;;
    esac
    echo "${_md:-$FAM}"
}
MODEL=$(mini_detect_model)
echo "[install] kernel=$KREL family=$FAM model=$MODEL"
# --- 1a. binder 预检（2026-12-08 用户反馈 #77：KT3 固件 5.16.2.1.1 的内核是 3.10.53，没有 binder，包里也没有这个内核的模块；
# 以前照样装完 1.28 GB，每次开机 2 分钟后退回 Kindle）。legacy 包只带 3.0.35 / 3.10.53 / 4.1.15 的 binder.ko：别的内核又没自带 binder 就别装了。
# 3.10.53（KT3）的模块 0.4.45 起放在 boot/kmod/（随 OTA 下发）；具体是不是这台机器的内核版本由下面 2b 按 uname -v 再查一遍。
if [ "$FAM" = legacy ] && [ "${MINI_SKIP_KCHECK:-0}" != 1 ] \
   && ! grep -qw vndbinder /proc/misc 2>/dev/null && ! grep -qw binder /proc/filesystems 2>/dev/null; then
    case "$KREL" in
        3.0.35*|3.10.53*|4.1.15*) ;;
        *) die "这台 Kindle 的内核（$KREL）还没有 Mini 需要的 binder 模块，装上也进不了系统。已记录，适配好后官网会公告，现在不用再试（没有改动你的 Kindle）" \
               "Kernel $KREL has no binder and no prebuilt module yet; Mini cannot run here (nothing was changed)" ;;
    esac
fi
mkdir -p "$VD/state" 2>/dev/null || true
printf '%s\n' "$MODEL" > "$VD/state/model" 2>/dev/null || true
# --- 1b. Pre-check storage & RAM (KPW2 2GB/256MB guard, feedback #47) ---
# 上一次首次安装在建系统盘时断掉（断电、被杀、dd 失败）会留下 1.2–1.8 GB 的 veradroid-mini-sys.img.tmp：以前要到第 5 步建镜像前才删，
# 可空间检查在删之前——这份半成品自己就占掉一个镜像的空间，之后每次都报“存储不足”（2026-12-09 巡检：kpw3 剩 700 多 MB、前天还能装、
# 昨天起就提示存储不够）。这时已经拿着安装锁，不会有别的安装器在写它：先删掉再量。
if [ -f "$SYSTEM_IMG.tmp" ] && [ ! -L "$SYSTEM_IMG.tmp" ]; then
    _pre_tmp_mb=$(( $(wc -c < "$SYSTEM_IMG.tmp" 2>/dev/null || echo 0) / 1048576 ))
    rm -f "$SYSTEM_IMG.tmp" 2>/dev/null || true
    echo "[install] removed a half-built system image from an interrupted install (${_pre_tmp_mb} MB)"
fi
_pre_ram_kb=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)
_pre_free_mb=$(df -Pm /mnt/base-us 2>/dev/null | awk 'NR==2{print $4; exit}' || echo 0)
echo "[install] MemTotal=${_pre_ram_kb}kB /mnt/base-us free=${_pre_free_mb}MB"
# 门槛按「这次实际要建的镜像 + 暂存」算，不再写死 1630 MB：2 GB 机型（如 PW2，用户分区只有 1.35 GB）
# 物理上腾不出 1630 MB，写死会把它们全挡在门外（GitHub #65）。有本地离线包时暂存按 160 MB 算，需联网下载再加 170 MB。
_pre_img_mb=${MINI_IMG_MB:-auto}
if [ "$_pre_img_mb" = auto ]; then
    if   [ "${_pre_free_mb:-0}" -ge 3600 ] 2>/dev/null; then _pre_img_mb=1792
    elif [ "${_pre_free_mb:-0}" -ge 2300 ] 2>/dev/null; then _pre_img_mb=1536
    else
        _pre_img_mb=$(( ${_pre_free_mb:-0} - 260 ))
        [ "$_pre_img_mb" -gt 1792 ] && _pre_img_mb=1792
        [ "$_pre_img_mb" -lt 560 ]  && _pre_img_mb=560
    fi
fi
case "$_pre_img_mb" in ''|*[!0-9]*) _pre_img_mb=560 ;; esac
_pre_need_mb=$((_pre_img_mb + 160))
_pre_local=0
for _pb in "$SCRIPT_DIR"/veradroid-mini-*.tar.gz /mnt/us/documents/veradroid-mini-*.tar.gz /mnt/us/veradroid-mini-*.tar.gz "$VD/tmp"/veradroid-mini-*.tar.gz; do
    [ -s "$_pb" ] && { _pre_local=1; break; }
done
[ "$_pre_local" = 1 ] || _pre_need_mb=$((_pre_need_mb + 170))
if [ ! -f "$SYSTEM_IMG" ] && [ "${_pre_free_mb:-0}" -gt 0 ] 2>/dev/null && [ "${_pre_free_mb:-0}" -lt "$_pre_need_mb" ] 2>/dev/null; then
    die "可用存储不足（剩余 ${_pre_free_mb} MB，首次安装需至少 ${_pre_need_mb} MB；请先删掉一些书籍或旧安装包后重试）" "Low storage (${_pre_free_mb}MB free, need >=${_pre_need_mb}MB for fresh install)"
fi
if [ "${_pre_ram_kb:-0}" -gt 0 ] 2>/dev/null && [ "${_pre_ram_kb:-0}" -lt 350000 ] 2>/dev/null; then
    echo "[install] 256MB RAM device detected (${_pre_ram_kb}kB): enabling 256MB swapfile + low-RAM guardrails"
    say "检测到 256MB 内存机型（如 KPW2）：将自动启用 256MB 交换空间与低内存保护，首次启动约需 3–5 分钟..." "256MB RAM detected: enabling 256MB swapfile + low-RAM guardrails..."
    sleep 4
fi
say "正在准备安装 VeraDroid Mini ($FAM)..." "Preparing VeraDroid Mini ($FAM)..."

# --- 2. Locate offline bundle (ALWAYS prioritize user-placed offline bundle over any partial online download) ---
BUNDLE=${MINI_BUNDLE:-}
DOWNLOADED=0
_OFFLINE_DIRS="$SCRIPT_DIR /mnt/us /mnt/base-us /mnt/us/documents /mnt/base-us/documents /mnt/us/veradroid-mini /mnt/base-us/veradroid-mini /mnt/us/downloads /mnt/base-us/downloads $VD/update"
if [ -z "$BUNDLE" ]; then
    # Pick the newest valid (>=10 MB) matching family bundle across all candidate directories
    for _dir in $_OFFLINE_DIRS; do
        [ -d "$_dir" ] || continue
        for _cand in "$_dir"/veradroid-mini-"$FAM"-*.tar.gz; do
            [ -f "$_cand" ] || continue
            _csz=$(wc -c < "$_cand" 2>/dev/null || echo 0)
            [ "${_csz:-0}" -ge 10485760 ] 2>/dev/null || continue
            if [ -z "$BUNDLE" ] || [ "$_cand" -nt "$BUNDLE" ]; then
                BUNDLE=$_cand
            fi
        done
    done
fi
if [ -z "$BUNDLE" ]; then
    for _dir in $_OFFLINE_DIRS; do
        [ -d "$_dir" ] || continue
        for _cand in "$_dir"/veradroid-mini-*.tar.gz; do
            [ -f "$_cand" ] || continue
            _csz=$(wc -c < "$_cand" 2>/dev/null || echo 0)
            [ "${_csz:-0}" -ge 10485760 ] 2>/dev/null || continue
            if [ -z "$BUNDLE" ] || [ "$_cand" -nt "$BUNDLE" ]; then
                BUNDLE=$_cand
            fi
        done
    done
fi

# Always honor any user-placed offline bundle immediately (never discard it for an online download,
# and clean up any leftover .part from a previously aborted online install).
OFFLINE_FALLBACK=""
if [ -n "$BUNDLE" ] && [ -f "$BUNDLE" ]; then
    echo "[install] prioritizing local offline bundle: $BUNDLE"
    rm -f "$VD/tmp"/veradroid-mini-*.part "$VD/tmp"/veradroid-mini-*.tar.gz 2>/dev/null || true
fi

# Direct China mirror probe (dl.wenjin.jp bypasses China->Cloudflare throttling; falls back cleanly to primary URL)
MINI_MIRROR=${MINI_MIRROR:-https://dl.wenjin.jp}
VD_SEGS=${VD_SEGS:-4}
mini_pick_url() {
    _pu=$1
    [ -n "${MINI_MIRROR:-}" ] || { echo "$_pu"; return 0; }
    case "$_pu" in
        https://veradroid.wenjin.jp/*) _pm="${MINI_MIRROR%/}/${_pu#https://veradroid.wenjin.jp/}" ;;
        *) echo "$_pu"; return 0 ;;
    esac
    _pm_res=$(curl -4 -s -o /dev/null -r 0-262143 --connect-timeout 5 --max-time 8 -w '%{http_code} %{speed_download}' "$_pm" 2>/dev/null || true)
    _pm_code=${_pm_res%% *}; _pm_spd=${_pm_res#* }; _pm_spd=${_pm_spd%%.*}
    case "$_pm_spd" in ''|*[!0-9]*) _pm_spd=0 ;; esac
    if [ "$_pm_code" = 206 ] && [ "$_pm_spd" -ge 51200 ] 2>/dev/null; then
        echo "[install] direct mirror fast (${_pm_spd} B/s): $_pm" >&2
        echo "$_pm"
        return 0
    fi
    echo "$_pu"
}

# Helper: single-stream resilient curl download with automatic resume across TCP resets (rc=56/18/28/52),
# stall detection (--speed-time/--speed-limit), TLS -k fallback, and old-curl --http1.1 fallback.
# Args: url dst label_zh label_en [max_tries=6] [speed_limit=4096] [speed_time=15] [max_time=300]
mini_curl_dl_single() {
    _u=$1; _dst=$2; _label=$3; _en=$4
    _max_att=${5:-6}; _spd_lim=${6:-4096}; _spd_t=${7:-15}; _max_t=${8:-300}
    _ok=0; _rc=0; _tls=""; _h1="--http1.1"
    _att=0
    while [ "$_att" -lt "$_max_att" ]; do
        _att=$((_att + 1))
        (
            _el=0
            _prev_sz=0
            [ -f "$_dst" ] && _prev_sz=$(wc -c < "$_dst" 2>/dev/null || echo 0)
            while :; do
                sleep 4
                _el=$((_el + 4))
                _sz=0
                [ -f "$_dst" ] && _sz=$(wc -c < "$_dst" 2>/dev/null || echo 0)
                _dlt=$(( _sz - _prev_sz ))
                [ "$_dlt" -lt 0 ] && _dlt=0
                _kbps=$(( _dlt / 4096 ))
                _prev_sz=$_sz
                _mb_i=$(( _sz / 1048576 ))
                _mb_d=$(( (_sz % 1048576) * 10 / 1048576 ))
                say "${_label} 已下载 ${_mb_i}.${_mb_d} MB（${_kbps} KB/s，第 ${_att}/${_max_att} 次，${_el}s）" \
                    "${_en} ${_mb_i}.${_mb_d} MB (${_kbps} KB/s, try ${_att}/${_max_att}, ${_el}s)"
            done
        ) >/dev/null 2>&1 &
        _pp=$!
        if curl -4 $_h1 -fSL $_tls -C - --speed-time "$_spd_t" --speed-limit "$_spd_lim" --connect-timeout 15 --max-time "$_max_t" "$_u" -o "$_dst"; then
            _ok=1; _rc=0
        else
            _rc=$?
        fi
        kill "$_pp" 2>/dev/null || true
        wait "$_pp" 2>/dev/null || true
        [ "$_ok" = 1 ] && return 0
        echo "[install] curl attempt $_att/$_max_att failed (rc=$_rc, tls='${_tls:-strict}', h1='${_h1:-default}')"
        case "$_rc" in
            2) [ -n "$_h1" ] && { _h1=""; continue; } ;; # old Kindle curl without --http1.1
            35|51|58|60|77) [ -z "$_tls" ] && { _tls="-k"; continue; } ;;
            7|18|28|52|55|56) sleep 2; continue ;;
            33) rm -f "$_dst" 2>/dev/null || true; sleep 1; continue ;; # HTTP 416 range mismatch: restart clean
            22) [ -s "$_dst" ] && { rm -f "$_dst" 2>/dev/null || true; sleep 1; continue; } ;; # HTTP 416 under -f
        esac
        break
    done
    return "${_rc:-1}"
}

# Helper: mirror-first + 4-segment Range download (matching Mainline bootstrap.sh VD_SEGS=4) with automatic single-stream fallback.
# Args: url dst label_zh label_en [max_tries=6] [speed_limit=4096] [speed_time=15] [max_time=300]
mini_curl_dl() {
    _mu=$(mini_pick_url "$1")
    _dst=$2; _label=$3; _en=$4
    _max_att=${5:-6}; _spd_lim=${6:-4096}; _spd_t=${7:-15}; _max_t=${8:-300}
    _segs=${VD_SEGS:-4}
    case "$_segs" in ''|*[!0-9]*) _segs=1 ;; esac
    [ "$_segs" -gt 6 ] && _segs=6
    # Use multi-segment Range download for files >= 8 MB when Accept-Ranges: bytes is advertised
    if [ "$_segs" -gt 1 ] && [ ! -s "$_dst" ]; then
        _hdr=$(curl -4 -sI -L --connect-timeout 8 --max-time 12 "$_mu" 2>/dev/null || curl -4 -sI -L -k --connect-timeout 8 --max-time 12 "$_mu" 2>/dev/null || true)
        _cl=$(printf '%s\n' "$_hdr" | awk 'tolower($1)=="content-length:"{gsub(/\r/,"",$2); c=$2} END{print c}')
        _ar=$(printf '%s\n' "$_hdr" | awk 'tolower($1)=="accept-ranges:"{gsub(/\r/,"",$2); a=tolower($2)} END{print a}')
        case "$_cl" in ''|*[!0-9]*) _cl=0 ;; esac
        if [ "$_cl" -ge 8388608 ] && [ "$_ar" = "bytes" ]; then
            _sdir="${_dst}.seg"
            mkdir -p "$_sdir" 2>/dev/null || true
            _chunk=$(( (_cl + _segs - 1) / _segs ))
            _pids=""
            _si=0
            while [ "$_si" -lt "$_segs" ]; do
                _s0=$(( _si * _chunk ))
                _s1=$(( _s0 + _chunk - 1 ))
                [ "$_s1" -ge "$_cl" ] && _s1=$(( _cl - 1 ))
                _sf="$_sdir/$_si"
                (
                    _stry=0; _stls=""; _sh1="--http1.1"; _sok=0
                    while [ "$_stry" -lt "$_max_att" ]; do
                        _stry=$((_stry + 1))
                        _have=0; [ -f "$_sf" ] && _have=$(wc -c < "$_sf" 2>/dev/null || echo 0)
                        _need=$(( _s1 - _s0 + 1 ))
                        [ "$_have" -ge "$_need" ] && { _sok=1; break; }
                        _rs=$(( _s0 + _have ))
                        if curl -4 $_sh1 -fSL $_stls -r "${_rs}-${_s1}" --speed-time "$_spd_t" --speed-limit $(( _spd_lim / _segs + 512 )) --connect-timeout 15 --max-time "$_max_t" "$_mu" >> "$_sf" 2>/dev/null; then
                            _have=$(wc -c < "$_sf" 2>/dev/null || echo 0)
                            [ "$_have" -ge "$_need" ] && { _sok=1; break; }
                        else
                            _src=$?
                            case "$_src" in
                                2) [ -n "$_sh1" ] && { _sh1=""; continue; } ;;
                                35|51|58|60|77) [ -z "$_stls" ] && { _stls="-k"; continue; } ;;
                            esac
                        fi
                        sleep 2
                    done
                    [ "$_sok" = 1 ]
                ) &
                _pids="$_pids $!"
                _si=$((_si + 1))
            done
            (
                _el=0; _prev=0
                while :; do
                    sleep 4; _el=$((_el + 4))
                    _tot=0
                    for _f in "$_sdir"/*; do
                        [ -f "$_f" ] && _tot=$(( _tot + $(wc -c < "$_f" 2>/dev/null || echo 0) ))
                    done
                    _dlt=$(( _tot - _prev )); [ "$_dlt" -lt 0 ] && _dlt=0
                    _kbps=$(( _dlt / 4096 )); _prev=$_tot
                    _mb_i=$(( _tot / 1048576 )); _mb_d=$(( (_tot % 1048576) * 10 / 1048576 ))
                    say "${_label} 已下载 ${_mb_i}.${_mb_d} MB（${_kbps} KB/s，${_segs}线程，${_el}s）" \
                        "${_en} ${_mb_i}.${_mb_d} MB (${_kbps} KB/s, ${_segs}x, ${_el}s)"
                done
            ) >/dev/null 2>&1 &
            _pp=$!
            _seg_ok=1
            for _p in $_pids; do wait "$_p" || _seg_ok=0; done
            kill "$_pp" 2>/dev/null || true
            wait "$_pp" 2>/dev/null || true
            if [ "$_seg_ok" = 1 ]; then
                : > "$_dst"
                _si=0
                while [ "$_si" -lt "$_segs" ]; do
                    cat "$_sdir/$_si" >> "$_dst" && rm -f "$_sdir/$_si"
                    _si=$((_si + 1))
                done
                rmdir "$_sdir" 2>/dev/null || rm -rf "$_sdir" 2>/dev/null || true
                _fsz=$(wc -c < "$_dst" 2>/dev/null || echo 0)
                if [ "$_fsz" = "$_cl" ]; then
                    return 0
                fi
                rm -f "$_dst" 2>/dev/null || true
            fi
            rm -rf "$_sdir" 2>/dev/null || true
            echo "[install] segmented download incomplete; falling back to single-stream"
        fi
    fi
    mini_curl_dl_single "$_mu" "$_dst" "$_label" "$_en" "$_max_att" "$_spd_lim" "$_spd_t" "$_max_t"
}

if [ -n "$BUNDLE" ] && [ -f "$BUNDLE" ]; then
    echo "[install] using offline bundle: $BUNDLE"
    say "使用本地离线包安装 VeraDroid Mini（无需重新下载系统包）..." "Using offline bundle for VeraDroid Mini..."
else
    # Fetch bootstrap-mini.json to pin URL & sha256 so curl -C - NEVER splices two different releases into a corrupt .part!
    _exp_url="${MINI_BASE_URL%/}/veradroid-mini-${FAM}-${MINI_VER}.tar.gz"
    _exp_sha=""
    _mj="$VD/tmp/bm-fam.json"
    rm -f "$_mj"
    if curl -4 --http1.1 -fsSL --connect-timeout 10 --max-time 15 "$MINI_MANIFEST_URL" -o "$_mj" 2>/dev/null \
       || curl -4 --http1.1 -fsSL -k --connect-timeout 10 --max-time 15 "$MINI_MANIFEST_URL" -o "$_mj" 2>/dev/null; then
        _fam_blk=$(sed -n "/\"$FAM\"/,/}/p" "$_mj" 2>/dev/null || true)
        _fu=$(printf '%s\n' "$_fam_blk" | sed -n 's/.*"url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
        _fs=$(printf '%s\n' "$_fam_blk" | sed -n 's/.*"sha256"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
        [ -n "$_fu" ] && _exp_url="$_fu"
        [ -n "$_fs" ] && _exp_sha="$_fs"
    fi
    rm -f "$_mj"
    _tag=$(printf '%s' "${_exp_sha:-$MINI_BUILD}" | cut -c1-8)
    # Remove any stale .part from older releases so -C - can never corrupt gzip!
    for _oldp in "$VD/tmp"/veradroid-mini-"$FAM"-*.part; do
        [ -f "$_oldp" ] && [ "$_oldp" != "$VD/tmp/veradroid-mini-${FAM}-${_tag}.tar.gz.part" ] && rm -f "$_oldp" 2>/dev/null || true
    done
    URL="$_exp_url"
    BUNDLE="$VD/tmp/veradroid-mini-${FAM}-${_tag}.tar.gz"
    say "正在下载 VeraDroid Mini ($FAM)..." "Downloading VeraDroid Mini ($FAM)..."
    echo "[install] downloading $URL -> $BUNDLE (sha=${_exp_sha:-none})"
    _dl_rc=0
    if mini_curl_dl "$URL" "$BUNDLE.part" "正在下载 VeraDroid Mini ($FAM)..." "Downloading VeraDroid Mini ($FAM)..."; then
        mv -f "$BUNDLE.part" "$BUNDLE"
        if [ -n "$_exp_sha" ] && command -v sha256sum >/dev/null 2>&1; then
            _got_sha=$(sha256sum "$BUNDLE" | awk '{print $1}')
            if [ "$_got_sha" != "$_exp_sha" ]; then
                echo "[install] sha256 mismatch after download (want=$_exp_sha got=$_got_sha); deleting corrupt file"
                rm -f "$BUNDLE"
                die "下载的安装包校验不完整，已自动清理残片，请重新点一次安装（或改用离线包）" "Downloaded bundle SHA256 mismatch (cleaned)"
            fi
        fi
        DOWNLOADED=1
    else
        _dl_rc=$?
        if [ -n "$OFFLINE_FALLBACK" ] && [ -f "$OFFLINE_FALLBACK" ]; then
            echo "[install] online download failed (rc=$_dl_rc); falling back to offline bundle: $OFFLINE_FALLBACK"
            say "在线下载失败，回退使用本地离线包安装..." "Online download failed; using local offline bundle..."
            BUNDLE="$OFFLINE_FALLBACK"
        elif [ "$_dl_rc" = 28 ] || [ "$_dl_rc" = 56 ]; then
            die "当前网络连海外服务器断流/超时（错误码 $_dl_rc），已保留断点进度；再点一次安装可继续断点续传，或直接放官网离线包到 Kindle 根目录！" \
                "Network reset/timeout (curl rc=$_dl_rc). Retry to resume, or place offline bundle in Kindle root."
        else
            die "下载失败 (错误码 $_dl_rc)，请检查 Wi-Fi 或使用离线包" "Download failed (curl rc=$_dl_rc)"
        fi
    fi
fi

# Verify optional sha256 sidecar and gzip integrity (auto-delete corrupt downloaded file)
if [ -f "$BUNDLE.sha256" ] && command -v sha256sum >/dev/null 2>&1; then
    _exp=$(awk '{print $1; exit}' "$BUNDLE.sha256" 2>/dev/null || true)
    _got=$(sha256sum "$BUNDLE" | awk '{print $1}')
    if [ -n "$_exp" ] && [ "$_exp" != "$_got" ]; then
        [ "$DOWNLOADED" = 1 ] && rm -f "$BUNDLE"
        die "安装包校验失败 (SHA256 不匹配)" "Bundle SHA256 mismatch"
    fi
fi
if ! gzip -t "$BUNDLE" >/dev/null 2>&1; then
    [ "$DOWNLOADED" = 1 ] && rm -f "$BUNDLE"
    die "安装包损坏 (gzip 校验失败)，请重新下载完整离线包或再点一次安装" "Corrupt bundle (gzip check failed)"
fi

# --- 2b. Pre-install kernel compatibility guard (3.0 / 4.1 / 4.9 need binder.ko if kernel lacks built-in binder) ---
case "$KREL" in
    3.*|4.1.*|4.9.*)
        if [ ! -e /dev/binder ] && [ ! -e /dev/vndbinder ] \
            && ! grep -qw vndbinder /proc/misc 2>/dev/null \
            && ! grep -qw binder /proc/misc 2>/dev/null \
            && ! grep -qw binder /proc/filesystems 2>/dev/null; then
            _kv=$(uname -v)
            _pv=$(cat /etc/prettyversion.txt 2>/dev/null | tr '\r\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//' || true)
            echo "[install] checking $KREL kmod compatibility: uname-r=$KREL uname-v=$_kv pretty=${_pv:-unknown}"
            _kmod_list=$(tar -tzf "$BUNDLE" 2>/dev/null || true)
            _kmod_ok=0
            # Flat layout (3.0.35 / generic): kmod/<KREL>/binder.ko
            if printf '%s\n' "$_kmod_list" | grep -q "kmod/${KREL}/binder\.ko\$"; then
                _kmod_ok=1
                echo "[install] matched flat binder.ko for $KREL"
            fi
            _uv_entries=$(printf '%s\n' "$_kmod_list" | grep "kmod/${KREL}/.*/uname-v\$" || true)
            if [ "$_kmod_ok" != 1 ] && [ -n "$_uv_entries" ]; then
                _kchk="$VD/tmp/kchk.$$"
                rm -rf "$_kchk"
                mkdir -p "$_kchk"
                if tar -xzf "$BUNDLE" -C "$_kchk" $_uv_entries 2>/dev/null; then
                    for _uv_ent in $_uv_entries; do
                        _uv_file="$_kchk/$_uv_ent"
                        _ko_ent="${_uv_ent%uname-v}binder.ko"
                        [ -f "$_uv_file" ] || continue
                        case "
$_kmod_list
" in
                            *"
$_ko_ent
"*) ;;
                            *) continue ;;
                        esac
                        while IFS= read -r _line || [ -n "$_line" ]; do
                            if [ "$_line" = "$_kv" ]; then
                                _kmod_ok=1
                                echo "[install] matched binder.ko set: ${_uv_ent%/uname-v}"
                                break
                            fi
                        done < "$_uv_file"
                        [ "$_kmod_ok" = 1 ] && break
                    done
                fi
                rm -rf "$_kchk"
            fi
            if [ "$_kmod_ok" != 1 ]; then
                echo "[install] ABORT: no matching binder.ko for $KREL | $_kv | ${_pv:-unknown}"
                [ "$DOWNLOADED" = 1 ] && rm -f "$BUNDLE"
                say "当前固件内核暂未适配 binder 模块，已安全退出，未改动任何文件" \
                    "Unsupported kernel build (no matching binder.ko). Exited safely without changes."
                sleep 5
                exit 1
            fi
        fi
        ;;
esac

# --- 3. Stop any running VeraDroid Mini instance ---
if [ -f "$VD/boot/stop.sh" ]; then
    echo "[install] stopping existing VeraDroid Mini"
    VD="$VD" sh "$VD/boot/stop.sh" >/dev/null 2>&1 || true
fi
swapoff "$SYS/vdswap.img" 2>/dev/null || true

# --- 4. Loop mount helpers (3.0 ext3 user_xattr vs 4.1+/4.9+/5.x ext4) ---
LOOPOPT_TURBO=rw,noatime,nodiratime,commit=60
LOOPOPT=rw,noatime,nodiratime
LOOPOPT_BASE=rw,noatime
case "$KREL" in
    3.*)
        FS_TYPE=ext3
        LOOPOPT_TURBO=rw,noatime,nodiratime,commit=60,user_xattr
        LOOPOPT=rw,noatime,nodiratime,user_xattr
        LOOPOPT_BASE=rw,noatime,user_xattr
        ;;
    *)
        FS_TYPE=ext4
        ;;
esac
# 2026-12-08 站长决定：老机型（3.x / 4.1 内核，loop-on-vfat + 老 eMMC）恢复 barrier=0。12-07 去掉后老机型普遍反馈“更新后卡出翔”
# （KPW3 / KO3 / KPW2，巡检 #9）：写屏障让每次 fsync 都强制刷盘。代价：长按电源键强制重启时有小概率写坏数据。新机型（4.9+）保持写屏障。
case "$(uname -r)" in 3.*|4.1.*) LOOPOPT_TURBO="$LOOPOPT_TURBO,barrier=0" ;; esac

mini_img_loops() {
    for _b in /sys/block/loop*/loop/backing_file; do
        case "$(cat "$_b" 2>/dev/null || true)" in
            *veradroid-mini-sys.img)
                _d=${_b%/loop/backing_file}
                echo "${_d##*/}"
                ;;
        esac
    done
}

mini_loop_dev() {
    _n=${1#loop}
    [ -b "/dev/loop$_n" ] && echo "/dev/loop$_n" || echo "/dev/loop/$_n"
}

mini_umount_sys() {
    if grep -q " $SYS " /proc/mounts 2>/dev/null; then
        umount "$SYS" 2>/dev/null || umount -l "$SYS" 2>/dev/null || true
    fi
    for _l in $(mini_img_loops); do
        losetup -d "$(mini_loop_dev "$_l")" 2>/dev/null || true
    done
}

mini_mount_sys() {
    mkdir -p "$SYS" 2>/dev/null || true
    grep -q " $SYS " /proc/mounts 2>/dev/null && return 0
    if mount -t "$FS_TYPE" -o "loop,$LOOPOPT_TURBO" "$SYSTEM_IMG" "$SYS" 2>/dev/null; then
        echo "[install] mounted $SYS ($FS_TYPE turbo: $LOOPOPT_TURBO)"
        return 0
    elif mount -t "$FS_TYPE" -o "loop,$LOOPOPT" "$SYSTEM_IMG" "$SYS" 2>/dev/null; then
        echo "[install] mounted $SYS ($FS_TYPE noatime: $LOOPOPT)"
        return 0
    elif mount -t "$FS_TYPE" -o "loop,$LOOPOPT_BASE" "$SYSTEM_IMG" "$SYS" 2>/dev/null; then
        echo "[install] mounted $SYS ($FS_TYPE base: $LOOPOPT_BASE)"
        return 0
    elif mount -t "$FS_TYPE" -o loop "$SYSTEM_IMG" "$SYS" 2>/dev/null; then
        echo "[install] mounted $SYS ($FS_TYPE plain)"
        return 0
    fi
    for _dev in /dev/loop/[0-9]* /dev/loop[0-9]*; do
        [ -b "$_dev" ] || continue
        losetup "$_dev" >/dev/null 2>&1 && continue
        losetup "$_dev" "$SYSTEM_IMG" 2>/dev/null || continue
        if mount -t "$FS_TYPE" -o "$LOOPOPT_TURBO" "$_dev" "$SYS" 2>/dev/null; then
            echo "[install] mounted $SYS ($FS_TYPE turbo: $LOOPOPT_TURBO on $_dev)"
            return 0
        elif mount -t "$FS_TYPE" -o "$LOOPOPT" "$_dev" "$SYS" 2>/dev/null; then
            echo "[install] mounted $SYS ($FS_TYPE noatime: $LOOPOPT on $_dev)"
            return 0
        elif mount -t "$FS_TYPE" -o "$LOOPOPT_BASE" "$_dev" "$SYS" 2>/dev/null; then
            echo "[install] mounted $SYS ($FS_TYPE base: $LOOPOPT_BASE on $_dev)"
            return 0
        elif mount -t "$FS_TYPE" "$_dev" "$SYS" 2>/dev/null; then
            echo "[install] mounted $SYS ($FS_TYPE plain on $_dev)"
            return 0
        fi
        losetup -d "$_dev" 2>/dev/null || true
    done
    return 1
}

# --- 5. Detect in-place update vs fresh install (auto-size image so WeRead never hits low-storage) ---
UPDATE_MODE=0
_free_kb=$(df -k /mnt/base-us | awk 'NR==2{print $4}')
_free_mb=$(( ${_free_kb:-0} / 1024 ))
if [ "$MINI_IMG_MB" = "auto" ]; then
    if   [ "$_free_mb" -ge 3600 ]; then MINI_IMG_MB=1792
    elif [ "$_free_mb" -ge 2300 ]; then MINI_IMG_MB=1536
    else
        # 2 GB 机型（PW2 等）：按可用空间向下取，留 260 MB 给镜像外的暂存/入口文件（GitHub #65）
        MINI_IMG_MB=$((_free_mb - 260))
        [ "$MINI_IMG_MB" -gt 1792 ] && MINI_IMG_MB=1792
        [ "$MINI_IMG_MB" -lt 560 ]  && MINI_IMG_MB=560
    fi
fi
if [ -f "$SYSTEM_IMG" ]; then
    UPDATE_MODE=1
    echo "[install] existing $SYSTEM_IMG detected -> update mode (preserving $SYSTEM_IMG and $SYS/data)"
    say "检测到已有安装，正在无损更新 VeraDroid Mini（保留微信读书与书库数据）..." \
        "Updating VeraDroid Mini in-place (preserving WeRead & user data)..."
    # Safely expand legacy 1280 MB image by +512 MB if /mnt/base-us has >= 1200 MB free
    _img_bytes=$(wc -c < "$SYSTEM_IMG" 2>/dev/null || echo 0)
    _img_mb=$(( ${_img_bytes:-0} / 1048576 ))
    _r2fs=""
    _e2fs=""
    for _c in "$VD/bin/resize2fs" "$(command -v resize2fs 2>/dev/null || true)"; do [ -n "$_c" ] && [ -x "$_c" ] && { _r2fs=$_c; break; }; done
    for _c in "$VD/bin/e2fsck" "$(command -v e2fsck 2>/dev/null || true)"; do [ -n "$_c" ] && [ -x "$_c" ] && { _e2fs=$_c; break; }; done
    if [ "$_img_mb" -gt 0 ] && [ "$_img_mb" -lt 1500 ] && [ "$_free_mb" -ge 1200 ] && [ -n "$_r2fs" ] && [ -n "$_e2fs" ]; then
        _add_mb=512
        echo "[install] growing $SYSTEM_IMG (${_img_mb}MB -> $((_img_mb + _add_mb))MB) to prevent WeRead low-storage warnings"
        say "正在无损扩容系统盘（+${_add_mb} MB，避免微信读书提示空间不足）..." \
            "Expanding system image (+${_add_mb} MB)..."
        mini_umount_sys
        if dd if=/dev/zero bs=1048576 count="$_add_mb" >> "$SYSTEM_IMG" 2>/dev/null; then
            sync 2>/dev/null || true
            "$_e2fs" -fp "$SYSTEM_IMG" >/dev/null 2>&1 || true
            "$_r2fs" -f "$SYSTEM_IMG" >/dev/null 2>&1 || true
            echo "[install] system image expanded successfully"
        fi
    fi
else
    # 暂存目录只需容纳宿主组件（约 16 MB）与解包过程；120 MB 足够，
    # 原来的 1450 MB 硬下限会把 2 GB 机型直接挡死（GitHub #65）
    _need_mb=$((MINI_IMG_MB + 120))
    _need_kb=$((_need_mb * 1024))
    if [ "${_free_kb:-0}" -lt "$_need_kb" ]; then
        die "Kindle 存储空间不足（需要 ${_need_mb} MB，剩余 $(( ${_free_kb:-0} / 1024 )) MB）" \
            "Not enough free space (need ${_need_mb} MB)"
    fi
    say "正在创建系统镜像 0%（约需 3–5 分钟，请勿断电）" \
        "Creating ${MINI_IMG_MB} MB system image 0% (3-5 min, do not power off)..."
    rm -f "$SYSTEM_IMG.tmp"
    # Write in 8 MB chunks under nice -n 19 + sync/yield so 512 MB Kindles (PW3/PW4) never starve cvm/pmond
    _nice=""
    command -v nice >/dev/null 2>&1 && _nice="nice -n 19"
    _cur=0
    _last_pct=0
    while [ "$_cur" -lt "$MINI_IMG_MB" ]; do
        _n=$((MINI_IMG_MB - _cur))
        [ "$_n" -le 8 ] || _n=8
        $_nice dd if=/dev/zero of="$SYSTEM_IMG.tmp" bs=1048576 seek="$_cur" count="$_n" conv=notrunc 2>/dev/null \
            || die "创建系统镜像失败" "Failed to allocate system image"
        sync 2>/dev/null || true
        _cur=$((_cur + _n))
        _pct=$((_cur * 100 / MINI_IMG_MB))
        _bucket=$((_pct / 10 * 10))
        if [ "$_bucket" -gt "$_last_pct" ]; then
            _last_pct=$_bucket
            say "正在创建系统镜像 ${_bucket}%（约需 3–5 分钟，请勿断电）" \
                "Creating system image ${_bucket}% (3-5 min, do not power off)..."
        fi
        if [ $((_cur % 64)) -eq 0 ]; then
            sleep 1
        else
            usleep 100000 2>/dev/null || true
        fi
    done
    say "正在格式化系统镜像 ($FS_TYPE)..." "Formatting system image ($FS_TYPE)..."
    if [ "$FS_TYPE" = ext3 ]; then
        $_nice mkfs.ext3 -F "$SYSTEM_IMG.tmp" >/dev/null 2>&1 \
            || die "格式化 ext3 失败" "mkfs.ext3 failed"
    else
        $_nice mkfs.ext4 -F -O ^metadata_csum "$SYSTEM_IMG.tmp" >/dev/null 2>&1 \
            || $_nice mkfs.ext4 -F "$SYSTEM_IMG.tmp" >/dev/null 2>&1 \
            || die "格式化 ext4 失败" "mkfs.ext4 failed"
    fi
    sync 2>/dev/null || true
    mv -f "$SYSTEM_IMG.tmp" "$SYSTEM_IMG"
fi

mini_umount_sys
mini_mount_sys || die "无法挂载系统镜像 $SYSTEM_IMG" "Failed to mount $SYSTEM_IMG"
printf '%s\n' "$MODEL" > "$SYS/model" 2>/dev/null || true
chmod 644 "$SYS/model" 2>/dev/null || true

# --- 6. Extract host files into /mnt/base-us/veradroid-mini/ ---
say "正在安装 VeraDroid Mini 宿主组件..." "Installing VeraDroid Mini host files..."
_nice=""
command -v nice >/dev/null 2>&1 && _nice="nice -n 19"
STAGE="$VD/tmp/extract.$$"
rm -rf "$STAGE"
mkdir -p "$STAGE"

# Detect top-level prefix inside bundle (veradroid-mini/ or ./)
TOP=$(tar -tzf "$BUNDLE" | head -n 1 | cut -d/ -f1)
[ "$TOP" = "." ] && TOP=$(tar -tzf "$BUNDLE" | sed -n '2p' | cut -d/ -f2)

# Preserve user-edited mini-config.conf across upgrades
SAVED_CONF=
if [ -f "$VD/boot/mini-config.conf" ]; then
    SAVED_CONF="$VD/tmp/mini-config.conf.saved"
    cp "$VD/boot/mini-config.conf" "$SAVED_CONF"
fi

# Extract everything except the large rootfs tarball / SquashFS image (streamed separately into $SYS).
# Kindle 的 busybox tar 不认 --exclude（不报错，直接忽略，GitHub #65）：145 MB 的 system.sqsh 会被一起解进 $STAGE，
# 空间紧的机器静默 ENOSPC。改成列出顶层两级的条目、去掉这两个大文件，再按名字解（目录名会连带解出里面的东西）。
_mdepth=2; tar -tzf "$BUNDLE" | grep -q '^\./veradroid-mini/' && _mdepth=3
_members=$(tar -tzf "$BUNDLE" | cut -d/ -f1-$_mdepth | grep -v '/$' | grep -v -e 'veradroid-mini-rootfs\.tar\.gz$' -e 'system\.sqsh$' | sort -u)
[ -n "$_members" ] || die "安装包为空或已损坏" "Bundle is empty or corrupt"
# shellcheck disable=SC2086
$_nice tar -xzf "$BUNDLE" -C "$STAGE" $_members \
    || die "解压宿主组件失败" "Failed to extract host files"

SRC="$STAGE"
[ -d "$STAGE/veradroid-mini" ] && SRC="$STAGE/veradroid-mini"

for _d in boot bin models entries kmod user0 apks kual; do
    if [ -d "$SRC/$_d" ]; then
        rm -rf "$VD/$_d"
        cp -r "$SRC/$_d" "$VD/$_d"
    fi
done
for _f in version build manifest.json kmod.id kmod.sets user0.xml libandroid_runtime.so LICENSE NOTICE; do
    [ -f "$SRC/$_f" ] && cp -f "$SRC/$_f" "$VD/$_f"
done
if [ ! -s "$SRC/build" ]; then
    printf '%s\n' "$MINI_BUILD" > "$VD/build"
fi
chmod 644 "$VD/build" 2>/dev/null || true

# Free staging directory immediately so /mnt/base-us stays clean on 4 GB Kindles
rm -rf "$STAGE"

chmod 755 "$VD/bin/"* "$VD/boot/"*.sh "$VD/entries/"*.sh 2>/dev/null || true
chmod 644 "$VD/boot/lib/"*.sh 2>/dev/null || true
[ -f "$VD/boot/lib/auto-update.sh" ] && chmod 755 "$VD/boot/lib/auto-update.sh" 2>/dev/null || true

# Update FBINK_BIN now that $VD/bin/fbink is installed
[ -x "$VD/bin/fbink" ] && "$VD/bin/fbink" -e >/dev/null 2>&1 && FBINK_BIN="$VD/bin/fbink"

# Restore user mini-config.conf or write clean defaults
if [ -n "$SAVED_CONF" ] && [ -f "$SAVED_CONF" ]; then
    cp -f "$SAVED_CONF" "$VD/boot/mini-config.conf"
    rm -f "$SAVED_CONF"
elif [ ! -f "$VD/boot/mini-config.conf" ]; then
    cat > "$VD/boot/mini-config.conf" <<'EOF'
# VeraDroid Mini — Standalone Runtime Configuration
SINGLE_APP=com.tencent.weread.eink
PANEL_COMPONENT=com.veradroid.mini/.MiniPanelActivity
SWAPFILE_MB=auto
ZRAM_MB=auto
KINDLE_UI=auto
RETURN_MODE=freeze
SINGLE_APP_AUDIO=1
SINGLE_APP_AUTOWIFI=1
KFB_SMOOTH=1
BOOST_MS=180
IDLE_FREEZE=0
IDLE_WAKE=120
SLIM=1
BOOT_BLOCK=1
HIDE_SU=1
AUTO_UPDATE=0
EOF
fi
chmod 644 "$VD/boot/mini-config.conf" 2>/dev/null || true

# Create custom screensaver directory with a short Chinese readme
mkdir -p "$VD/screensaver" 2>/dev/null || true
if [ ! -f "$VD/screensaver/README.txt" ]; then
    cat > "$VD/screensaver/README.txt" 2>/dev/null <<'EOF' || true
VeraDroid Mini 自定义屏保
把 PNG / JPG / JPEG / BMP 图片放进这个文件夹，休眠时将自动轮换显示。
不放图片或清空后，自动恢复使用 Kindle 原生屏保。
EOF
fi
if [ -d /mnt/us ] && ! [ /mnt/us/veradroid-mini/screensaver -ef "$VD/screensaver" ] 2>/dev/null; then
    mkdir -p /mnt/us/veradroid-mini/screensaver 2>/dev/null || true
    [ -f /mnt/us/veradroid-mini/screensaver/README.txt ] || cp -f "$VD/screensaver/README.txt" /mnt/us/veradroid-mini/screensaver/README.txt 2>/dev/null || true
fi

# --- 7. Stream rootfs (+ optional gzip SquashFS system.sqsh) directly into $SYS ---
SQSH_ENTRY=$(tar -tzf "$BUNDLE" | grep 'system\.sqsh$' | head -n 1 || true)
ROOTFS_ENTRY=$(tar -tzf "$BUNDLE" | grep 'veradroid-mini-rootfs\.tar\.gz$' | head -n 1 || true)
[ -n "$ROOTFS_ENTRY" ] || die "安装包缺少 veradroid-mini-rootfs.tar.gz" "Bundle missing veradroid-mini-rootfs.tar.gz"
if [ -n "$SQSH_ENTRY" ] && ! grep -qw squashfs /proc/filesystems 2>/dev/null; then
    die "当前内核不支持 SquashFS，请改用 ext4 离线包" "Kernel lacks SquashFS support"
fi

# Free transient caches/swapfile if needed so in-place update never hits ENOSPC (never touches $SYS/data user files)
rm -rf "$SYS/rootfs.old" "$SYS/system.sqsh.new" "$SYS/data/dalvik-cache"/* 2>/dev/null || true
_sys_free_kb=$(df -k "$SYS" 2>/dev/null | awk 'NR==2{print $4}' || echo 0)
if [ "${_sys_free_kb:-0}" -lt 358400 ] && [ -f "$SYS/vdswap.img" ]; then
    echo "[install] freeing transient $SYS/vdswap.img before rootfs update (free=${_sys_free_kb}KB)"
    rm -f "$SYS/vdswap.img" 2>/dev/null || true
fi

if [ -n "$SQSH_ENTRY" ]; then
    say "正在写入 SquashFS 只读系统镜像（约 30 秒）..." "Writing SquashFS system.sqsh (~30s)..."
    $_nice tar -xOzf "$BUNDLE" "$SQSH_ENTRY" > "$SYS/system.sqsh.new" \
        || die "写入 system.sqsh 失败" "Failed to extract system.sqsh"
    chmod 644 "$SYS/system.sqsh.new" 2>/dev/null || true
    mv -f "$SYS/system.sqsh.new" "$SYS/system.sqsh"
    rm -f "$SYS/apks/MiniStub.apk" 2>/dev/null || true
else
    say "正在解压 Micro-AOSP 系统镜像（约 1-2 分钟）..." "Extracting Micro-AOSP rootfs (1-2 min)..."
    rm -f "$SYS/system.sqsh" 2>/dev/null || true
fi

rm -rf "$SYS/rootfs.new"
mkdir -p "$SYS/rootfs.new"
$_nice tar -xOzf "$BUNDLE" "$ROOTFS_ENTRY" | $_nice tar -xzf - -C "$SYS/rootfs.new" \
    || die "解压 rootfs 失败" "Failed to extract rootfs"
mkdir -p "$SYS/rootfs.new/system"

rm -rf "$SYS/rootfs.old"
[ -d "$SYS/rootfs" ] && mv "$SYS/rootfs" "$SYS/rootfs.old"
mv "$SYS/rootfs.new" "$SYS/rootfs"
rm -rf "$SYS/rootfs.old"

# Prepare Android data, installd profile, & cache dirs (preserve existing $SYS/data across upgrades)
mkdir -p "$SYS/data/media/0" "$SYS/data/local/tmp" \
    "$SYS/data/misc/profiles/cur/0" "$SYS/data/misc/profiles/ref" \
    "$SYS/data/data" "$SYS/data/app" "$SYS/data/app-lib" "$SYS/data/dalvik-cache" \
    "$SYS/cache" "$VD/apps" 2>/dev/null || true
chmod 777 "$SYS/data/media" "$SYS/data/media/0" 2>/dev/null || true
chown 1000:1000 "$SYS/data/misc/profiles" "$SYS/data/misc/profiles/cur" \
    "$SYS/data/misc/profiles/cur/0" "$SYS/data/misc/profiles/ref" 2>/dev/null || true
chmod 0771 "$SYS/data/misc/profiles" "$SYS/data/misc/profiles/cur" \
    "$SYS/data/misc/profiles/cur/0" "$SYS/data/misc/profiles/ref" \
    "$SYS/data/data" "$SYS/data/app" 2>/dev/null || true
rm -rf "$SYS/data/dalvik-cache"/* "$SYS/data/app"/*/oat "$SYS/data/.vd-bootart-sha" 2>/dev/null || true
[ -f "$VD/version" ] && cp -f "$VD/version" "$SYS/version"

# --- 8. Create user APK drop folder & stage preinstall APKs ---
if mkdir -p /mnt/us/veradroid-mini-apks 2>/dev/null; then
    printf '%s\n' "默认联网安装会自动下载官方微信读书墨水屏版，无需手动放 APK。如需自定义其他阅读 App 或降级旧版微信读书（如 1.5.4 / 1.9.7），把 .apk 复制到本文件夹，弹出 Kindle 点击书架上的「VeraDroid Mini」即可自动覆盖安装。" \
        > /mnt/us/veradroid-mini-apks/如需自定义或降级APK放这里.txt 2>/dev/null || true
    rm -f /mnt/us/veradroid-mini-apks/把微信读书APK放这里.txt 2>/dev/null || true
    echo "[install] ensured /mnt/us/veradroid-mini-apks/ with readme"
fi
_pre_n=0
_seen_apks=" "
for _apkdir in \
    /mnt/us/veradroid-mini-apks \
    /mnt/us/documents/veradroid-mini-apks \
    /mnt/base-us/veradroid-mini-apks \
    /mnt/base-us/documents/veradroid-mini-apks \
    "$VD/apks"; do
    [ -n "$_apkdir" ] && [ -d "$_apkdir" ] || continue
    for _apk in "$_apkdir"/*.apk; do
        [ -f "$_apk" ] || continue
        _base=$(basename "$_apk")
        case "$_seen_apks" in
            *" $_base "*) continue ;;
        esac
        mkdir -p "$SYS/preinstall"
        if cp -f "$_apk" "$SYS/preinstall/$_base"; then
            chmod 644 "$SYS/preinstall/$_base" 2>/dev/null || true
            _seen_apks="$_seen_apks$_base "
            _pre_n=$((_pre_n + 1))
            echo "[install] staged preinstall APK: $_base (from $_apkdir)"
        fi
    done
done
[ "$_pre_n" -gt 0 ] && echo "[install] staged $_pre_n APK(s) into $SYS/preinstall/"

# --- 8b. Auto-download official WeRead E-Ink APK if no user APK staged ---
_pre_count=0
for _existing_apk in "$SYS/preinstall"/*.apk; do
    [ -f "$_existing_apk" ] && _pre_count=$((_pre_count + 1))
done
_weread_installed=0
for _inst_dir in "$SYS/data/app"/com.tencent.weread.eink-*; do
    [ -d "$_inst_dir" ] && _weread_installed=1
done
[ -d "$SYS/data/data/com.tencent.weread.eink" ] && _weread_installed=1

_json_get() {
    sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$2" 2>/dev/null | head -n 1
}

if [ "$_pre_count" -eq 0 ] && [ "$_weread_installed" -eq 0 ]; then
    _mjson="$VD/tmp/bootstrap-mini.json"
    rm -f "$_mjson"
    _fetch_ok=0
    if command -v curl >/dev/null 2>&1; then
        { curl -4 --http1.1 -fsSL --retry 2 --connect-timeout 10 --max-time 15 "$MINI_MANIFEST_URL" -o "$_mjson" 2>/dev/null \
          || curl -4 --http1.1 -fsSL -k --connect-timeout 10 --max-time 15 "$MINI_MANIFEST_URL" -o "$_mjson" 2>/dev/null \
          || curl -4 -fsSL -k --connect-timeout 10 --max-time 15 "$MINI_MANIFEST_URL" -o "$_mjson" 2>/dev/null; } && _fetch_ok=1 || true
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 15 -O "$_mjson" "$MINI_MANIFEST_URL" 2>/dev/null && _fetch_ok=1 || true
    fi
    _wr_url=""
    _wr_sha=""
    if [ "$_fetch_ok" = 1 ] && [ -s "$_mjson" ]; then
        _wr_url=$(_json_get "weread_url" "$_mjson" || true)
        _wr_sha=$(_json_get "weread_sha256" "$_mjson" || true)
    fi
    rm -f "$_mjson"
    if [ -n "$_wr_url" ]; then
        mkdir -p "$SYS/preinstall"
        _wr_tag=$(printf '%s' "${_wr_sha:-default}" | cut -c1-8)
        for _old_wrp in "$SYS/preinstall"/weread*.apk.part; do
            [ -f "$_old_wrp" ] && [ "$_old_wrp" != "$SYS/preinstall/weread-${_wr_tag}.apk.part" ] && rm -f "$_old_wrp" 2>/dev/null || true
        done
        _wr_part="$SYS/preinstall/weread-${_wr_tag}.apk.part"
        _wr_dest="$SYS/preinstall/weread.apk"
        say "系统已装好！正在补充下载微信读书 1.9.7 轻量去更新版（仅 37 MB）..." \
            "Downloading WeRead 1.9.7 light no-update APK (~37 MB)..."
        echo "[install] auto-downloading WeRead APK: $_wr_url -> $_wr_dest"
        _dl_ok=0
        if command -v curl >/dev/null 2>&1; then
            # Optional 37 MB WeRead APK: fail fast on stalled Wi-Fi (3 tries, >=8 KB/s over 15s, max 90s/try) so install never hangs
            mini_curl_dl "$_wr_url" "$_wr_part" "正在补充下载微信读书 1.9.7（仅 37 MB）..." "Downloading WeRead 1.9.7 (~37 MB)..." 3 8192 15 90 && _dl_ok=1 || true
        elif command -v wget >/dev/null 2>&1; then
            for _try in 1 2 3; do
                wget -q -c -T 20 --tries=1 -O "$_wr_part" "$_wr_url" && { _dl_ok=1; break; } || true
                sleep 2
            done
        fi
        if [ "$_dl_ok" = 1 ] && [ -s "$_wr_part" ]; then
            _sha_ok=1
            if [ -n "$_wr_sha" ] && command -v sha256sum >/dev/null 2>&1; then
                _got_sha=$(sha256sum "$_wr_part" 2>/dev/null | awk '{print $1}' || true)
                if [ "$_got_sha" != "$_wr_sha" ]; then
                    echo "[install] WARN: WeRead APK sha256 mismatch (want=$_wr_sha got=$_got_sha); removing partial file"
                    _sha_ok=0
                fi
            fi
            if [ "$_sha_ok" = 1 ]; then
                mv -f "$_wr_part" "$_wr_dest"
                chmod 644 "$_wr_dest" 2>/dev/null || true
                echo "[install] auto-downloaded WeRead APK -> $_wr_dest"
            else
                rm -f "$_wr_part"
                say "微信读书自动下载校验失败，已跳过（可稍后手动放入 APK）" \
                    "WeRead APK verify failed, skipped (you can drop APK later)"
            fi
        else
            echo "[install] WARN: WeRead APK download failed (partial kept for resume); continuing system install"
            say "微信读书自动下载失败，已跳过（系统安装继续，可稍后放入 APK）" \
                "WeRead APK download failed, skipped (continuing system install)"
        fi
    else
        echo "[install] skip WeRead auto-download (manifest unreachable or no weread_url)"
    fi
elif [ "$_pre_count" -gt 0 ]; then
    echo "[install] using user-provided APK(s); skipping WeRead auto-download"
else
    echo "[install] WeRead already installed in data/app; skipping WeRead auto-download"
fi

# --- 9. Clean old installer/clutter entries & place ONLY ONE pure-ASCII launcher ---
# Kindle's sh_integration launcher requires pure ASCII filenames; Chinese title & cover
# are rendered from "# Name:" (line 2) and "# Icon:" (line 4) inside VeraDroid-Mini.sh.
for _doc in /mnt/us/documents /mnt/base-us/documents; do
    [ -d "$_doc" ] || continue
    for _old in \
        "VeraDroid Mini 安装.sh" \
        "VeraDroid Mini 启动.sh" \
        "VeraDroid-Mini-Install.sh" \
        "VeraDroid-Mini-Uninstall.sh" \
        "VeraDroid-Mini.sh" \
        "bootstrap-mini.sh"; do
        rm -f "$_doc/$_old" 2>/dev/null || true
        rm -rf "$_doc/$_old.sdr" "$_doc/${_old%.sh}.sdr" 2>/dev/null || true
    done
done

if [ -d /mnt/us/documents ]; then
    if [ -f "$VD/entries/VeraDroid-Mini.sh" ]; then
        cp -f "$VD/entries/VeraDroid-Mini.sh" "/mnt/us/documents/VeraDroid-Mini.sh"
    else
        cat > "/mnt/us/documents/VeraDroid-Mini.sh" <<'EOF'
#!/bin/sh
# Name: VeraDroid Mini
# Author: ajie / wenjin.jp
# DontUseFBInk
export VD=/mnt/base-us/veradroid-mini
exec sh /mnt/base-us/veradroid-mini/boot/veradroid.sh >/dev/null 2>&1 </dev/null
EOF
    fi
    chmod 755 "/mnt/us/documents/VeraDroid-Mini.sh" 2>/dev/null || true
fi

if [ -d /mnt/us/extensions ] && [ -d "$VD/kual/VeraDroid-Mini" ]; then
    rm -rf /mnt/us/extensions/VeraDroid-Mini 2>/dev/null || true
    cp -r "$VD/kual/VeraDroid-Mini" /mnt/us/extensions/VeraDroid-Mini 2>/dev/null || true
    chmod 755 /mnt/us/extensions/VeraDroid-Mini/*.sh 2>/dev/null || true
fi

# --- 10. Clean up temporary files & unmount system image ---
rm -rf "$STAGE"
[ "$DOWNLOADED" = 1 ] && rm -f "$BUNDLE"
sync 2>/dev/null || true
mini_umount_sys

lipc-set-prop com.lab126.scanner doFullScan 1 >/dev/null 2>&1 || true

if [ "${MINI_NO_AUTOLAUNCH:-0}" = "1" ]; then
    if [ "$UPDATE_MODE" = 1 ]; then
        say "无损更新完成！已保留微信读书与书库数据，请在书架点击「VeraDroid Mini」。" \
            "Update complete (data preserved)! Tap 'VeraDroid Mini' in your library." 32
    else
        say "安装完成！请在书架点击「VeraDroid Mini」。" \
            "Install complete! Tap 'VeraDroid Mini' in your library." 32
    fi
    echo "=== $(date) VeraDroid Mini bootstrap completed (update=$UPDATE_MODE MINI_NO_AUTOLAUNCH=1) ==="
    exit 0
fi

if [ "$UPDATE_MODE" = 1 ]; then
    say "无损更新完成！已保留微信读书与书库数据，3 秒后自动进入 VeraDroid Mini..." \
        "Update complete (data preserved)! Launching VeraDroid Mini in 3s..." 32
else
    say "安装完成！3 秒后自动进入 VeraDroid Mini..." \
        "Install complete! Launching VeraDroid Mini in 3s..." 32
fi
echo "=== $(date) VeraDroid Mini bootstrap completed (update=$UPDATE_MODE); auto-launching ==="
sleep 3
mini_restore_screensaver
[ "${_own_lock:-0}" = 1 ] && rm -rf "$INSTALL_LOCK" 2>/dev/null || true
trap - EXIT
export VD=/mnt/base-us/veradroid-mini
exec sh /mnt/base-us/veradroid-mini/boot/veradroid.sh >/dev/null 2>&1 </dev/null
