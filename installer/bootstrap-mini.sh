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
# 第 9 步会删掉 documents 里的安装入口（也就是正在跑的这个文件）。sh 是边读边执行的：文件被删、空间被新文件复用后，
# 后半段会读到别的内容（模拟器实测 12-11：“line 1157: syntax error: unterminated quoted string”，装好了却报失败）。
# 先把自己拷到内存里的 /tmp 再从那儿跑。
if [ -z "${MINI_SELF_COPY:-}" ] && [ -f "$0" ]; then
    # 按脚本所在的实际目录判断（以前看 $0：在 documents 里用相对路径 sh VeraDroid-Mini-Install.sh 运行时认不出来）
    case "$SCRIPT_DIR/" in
    /mnt/us/*|/mnt/base-us/*|*/documents/*)
        _self=/tmp/vd-mini-install.$$.sh
        if cp "$0" "$_self" 2>/dev/null; then
            MINI_SELF_COPY=1 MINI_SCRIPT_DIR=$SCRIPT_DIR exec sh "$_self" "$@"
        fi ;;
    esac
fi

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
    _mc_rc=$?
    # 中途出错退出（set -eu 下任何一条命令失败）：以前只剩半截日志、屏幕上什么都没有（GitHub #65）。
    # die() 自己已经说过原因的不再重复；别的失败说出最后一步在做什么、日志在哪
    if [ "$_mc_rc" != 0 ] && [ "${MINI_DIED:-0}" != 1 ]; then
        echo "[install] FAILED rc=$_mc_rc during: ${_say_last:-start}"
        say "VeraDroid Mini 安装中断（${_say_last:-开始阶段}）。日志：veradroid-mini/logs/install.log，可以重新点一次安装" \
            "VeraDroid Mini install stopped (rc=$_mc_rc) at: ${_say_last:-start}. See install.log" 2>/dev/null || true
        sleep 6 2>/dev/null || true
    fi
    [ "${_own_lock:-0}" = 1 ] && rm -rf "$INSTALL_LOCK" 2>/dev/null || true
    case "$0" in /tmp/vd-mini-install.*.sh) rm -f "$0" 2>/dev/null || true ;; esac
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
    _say_last=$1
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
    MINI_DIED=1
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
    _dt=; [ -r /proc/device-tree/compatible ] && _dt=$(tr '\0' ' ' < /proc/device-tree/compatible 2>/dev/null || true)   # 3.0 内核没有 device-tree（#65：日志首行噪音）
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
                *imx7d-zelda*) case "$(cut -c4-6 /proc/usid 2>/dev/null)" in 11L|0WL|0WM|0WN|0WP|0WQ) _zs=ko3 ;; 0LM|0LN|0LP|0LQ|0P1|0P2|0P6|0P7|0P8|0S1|0S2|0S3|0S4|0S7|0SA) _zs=oa2 ;;
                *) if [ -e /sys/class/backlight/lm3697-bl0 ]; then _zs=ko3; elif [ -e /sys/class/backlight/max77796-bl ]; then _zs=oa2; elif [ -e /proc/self/ns/pid ]; then _zs=ko3; else _zs=oa2; fi ;; esac; _md=$_zs ;;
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
    _pre_tmp_mb=$(( $(stat -c %s "$SYSTEM_IMG.tmp" 2>/dev/null || echo 0) / 1048576 ))
    rm -f "$SYSTEM_IMG.tmp" 2>/dev/null || true
    echo "[install] removed a half-built system image from an interrupted install (${_pre_tmp_mb} MB)"
fi
_pre_ram_kb=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)
_pre_free_mb=$(df -Pm /mnt/base-us 2>/dev/null | awk 'NR==2{print $4; exit}' || echo 0)
echo "[install] MemTotal=${_pre_ram_kb}kB /mnt/base-us free=${_pre_free_mb}MB"
# 门槛要和第 5 步建镜像时的检查一致（镜像 1280 MB + 350 = 1630 MB），没有本地离线包时再加上要下载的安装包（约 160 MB）。
# 以前这里只要 1500 MB：剩 1500–1800 MB 的用户先下完 150 多 MB 的包，到第 5 步才报“需要 1630 MB”，下好的包还占着空间
# （2026-12-08 模拟器实测 pw3 / pw5）。
# 2GB 版 PW2 / 4GB 版 KT4 这类小分区（GitHub #65 实测：用户分区 1352 MiB，清理后剩 1069 MB）：不够 1630 MB 时第 5 步按剩余空间
# 动态定盘（最小 640 MB，之后系统盘按需自动扩），这里只要求“最小镜像 + 余量”。
_pre_need_mb=1630
MINI_IMG_MIN=${MINI_IMG_MIN:-640}
if [ "${MINI_IMG_MB}" = auto ] && [ "${_pre_free_mb:-0}" -lt 1630 ] 2>/dev/null; then _pre_need_mb=$((MINI_IMG_MIN + 120)); fi
_pre_local=0
for _pb in "$SCRIPT_DIR"/veradroid-mini-*.tar.gz /mnt/us/documents/veradroid-mini-*.tar.gz /mnt/us/veradroid-mini-*.tar.gz "$VD/tmp"/veradroid-mini-*.tar.gz; do
    [ -s "$_pb" ] && { _pre_local=1; break; }
done
[ "$_pre_local" = 1 ] || _pre_need_mb=$((_pre_need_mb + 170))
if [ ! -f "$SYSTEM_IMG" ] && [ "${_pre_free_mb:-0}" -gt 0 ] 2>/dev/null && [ "${_pre_free_mb:-0}" -lt "$_pre_need_mb" ] 2>/dev/null; then
    die "可用存储不足（剩余 ${_pre_free_mb} MB，首次安装需至少 ${_pre_need_mb} MB；请先删掉一些书籍或旧安装包后重试）" "Low storage (${_pre_free_mb}MB free, need >=${_pre_need_mb}MB for fresh install)"
fi
if [ "${_pre_ram_kb:-0}" -gt 0 ] 2>/dev/null && [ "${_pre_ram_kb:-0}" -lt 350000 ] 2>/dev/null; then
    echo "[install] 256MB RAM device detected (${_pre_ram_kb}kB): enabling zram + low-RAM guardrails"
    say "检测到 256MB 内存机型（如 KPW2）：将自动启用内存压缩与低内存保护，首次启动约需 3–5 分钟..." "256MB RAM detected: enabling zram + low-RAM guardrails..."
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

# 离线包可能是很久以前留下的旧版（12-13 群反馈：KUAL「安装 / 更新」每次都从最早的 0.2.x 重装）。
# 能联网并且官网的 build 比离线包新时，不用它，改为在线下载；在线下载失败再回退到它。没网 / 读不出版本照旧用离线包。
_ver_lt() { # a b：a < b 时返回 0
    [ "$1" = "$2" ] && return 1
    _vl=$(printf '%s\n%s\n' "$1" "$2" | awk -F. '{ k=""; for (i=1;i<=6;i++) k=k sprintf("%06d", $i+0); print k }' | sort | head -n 1)
    _va=$(printf '%s\n' "$1" | awk -F. '{ k=""; for (i=1;i<=6;i++) k=k sprintf("%06d", $i+0); print k }')
    [ "$_vl" = "$_va" ]
}
_STALE_OFFLINE=""
if [ -n "$BUNDLE" ] && [ -f "$BUNDLE" ] && [ -z "${MINI_BUNDLE:-}" ] && [ "${MINI_USE_OFFLINE:-0}" != 1 ]; then
    _rj=$(curl -4 -fsSL --connect-timeout 8 --max-time 15 "${MINI_LATEST_URL:-https://veradroid.wenjin.jp/static/mini-latest.json}" 2>/dev/null \
          || curl -4 -fsSL --connect-timeout 8 --max-time 15 https://dl.wenjin.jp/static/mini-latest.json 2>/dev/null || true)
    _rb=$(printf '%s\n' "$_rj" | sed -n 's/.*"build"[[:space:]]*:[[:space:]]*"\([0-9][0-9.]*\)".*/\1/p' | head -n 1)
    if [ -n "$_rb" ]; then
        say "正在检查 Kindle 里的离线安装包是不是最新版..." "Checking the offline bundle version..."
        _lb=$(tar -xzOf "$BUNDLE" veradroid-mini/build 2>/dev/null | tr -cd '0-9.' | head -c 32)
        echo "[install] offline bundle $BUNDLE build=${_lb:-unknown}, online build=$_rb"
        if [ -n "$_lb" ] && _ver_lt "$_lb" "$_rb"; then
            say "离线安装包是旧版 $_lb，官网最新是 $_rb：改为在线下载最新版（下载失败再用离线包）" \
                "Offline bundle is old ($_lb < $_rb): downloading the latest instead"
            _STALE_OFFLINE=$BUNDLE
            BUNDLE=""
        fi
    fi
fi

# Always honor any user-placed offline bundle immediately (never discard it for an online download,
# and clean up any leftover .part from a previously aborted online install).
OFFLINE_FALLBACK="$_STALE_OFFLINE"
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
                        _have=0; [ -f "$_sf" ] && _have=$(wc -c < "$_sf" 2>/dev/null | tr -d ' ' || echo 0)
                        _need=$(( _s1 - _s0 + 1 ))
                        [ "$_have" -ge "$_need" ] && { _sok=1; break; }
                        _rs=$(( _s0 + _have ))
                        _sp="${_sf}.part"
                        rm -f "$_sp" 2>/dev/null || true
                        _src=0
                        _shc=$(curl -4 $_sh1 -fSL $_stls -w '%{http_code}' -r "${_rs}-${_s1}" --speed-time "$_spd_t" --speed-limit $(( _spd_lim / _segs + 512 )) --connect-timeout 15 --max-time "$_max_t" -o "$_sp" "$_mu" 2>/dev/null) || _src=$?
                        _sps=0; [ -f "$_sp" ] && _sps=$(wc -c < "$_sp" 2>/dev/null | tr -d ' ' || echo 0)
                        if [ "$_shc" = 206 ] && [ "$_sps" -gt 0 ] 2>/dev/null && [ $(( _have + _sps )) -le "$_need" ]; then
                            if [ "$_have" = 0 ]; then
                                mv -f "$_sp" "$_sf" 2>/dev/null || _src=23
                            else
                                cat "$_sp" >> "$_sf" 2>/dev/null && rm -f "$_sp" 2>/dev/null || _src=23
                            fi
                            _have=$(wc -c < "$_sf" 2>/dev/null | tr -d ' ' || echo 0)
                            [ "$_have" -ge "$_need" ] && { _sok=1; break; }
                        else
                            rm -f "$_sp" 2>/dev/null || true
                            [ "$_shc" = 200 ] && break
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
                _fsz=$(wc -c < "$_dst" 2>/dev/null | tr -d ' ' || echo 0)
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
# 包里的文件名只列一次：每列一遍都要把 160 MB 的包整个解压一遍（老机型一遍十几秒），以前前后要列四五遍
_blist=
mini_blist() { [ -n "$_blist" ] || _blist=$(tar -tzf "$BUNDLE" 2>/dev/null || true); printf '%s\n' "$_blist"; }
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
            mini_blist > /dev/null; _kmod_list=$_blist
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

# BEGIN vd_sys_reclaim（bootstrap.sh / bootstrap-legacy.sh / Mini 的 bootstrap-mini.sh 三份一样，tests/install-holder-test.sh 比对）
# #447（KT6 2.10.151 -> 2.10.152 在线更新卡在“解压安装包”，代码 32）：旧版（2.10.149-2.10.151 / 2.0.153-2.0.155 / 0.9.157-0.9.159、
# Mini 0.4.89-0.4.90）退出或停 Android 时系统盘卸不干净（#437：命令监听占着系统盘上的 veradroid.log，盘只能延迟卸载，loop 一直摘不掉）。
# 以前安装器只会重试摘 loop，必然失败，只能让用户重启 Kindle。安装器是独立运行的，不能用旧版的 common.sh，这里自己做：
#  1. 找出还占着系统盘的进程：打开着盘上的文件、当前目录 / 根目录 / 程序在盘上、映射了盘上的文件、挂载命名空间里还挂着它；
#  2. 是 VeraDroid 的（命令行带 veradroid、程序 / 根目录在盘上、在 Android 容器的挂载命名空间里）就结束掉（先 TERM，1 秒后 KILL），
#     Kindle 自己的只记进日志不动；安装器自己和它派出的子进程不算；
#  3. 关掉盘上的交换文件（盘已延迟卸载时把同一个 loop 再挂一次、从那里关）；
#  4. 卸掉残留挂载（不行就延迟卸载）、摘 loop（盘上的 system.sqsh 这类先摘，镜像最后）。
# 之后由调用方再看一次镜像还在不在 loop 上。占用者和处理结果都写进安装日志。
# 用法：vd_sys_reclaim <镜像文件名> <系统盘挂载点> <写日志的命令> [scan]（scan：只把占用者写进日志，什么都不动）
# 要在 Kindle 自带的老 BusyBox 1.28 上能跑（门禁用 oldbb_check.sh 查；它的 awk 把 x = x (…) 当函数调用、运行时才报错，拼接要写成 x = x "" (…)）；不用 pgrep / pkill / fuser / lsof（老固件没有）。
vr_loops() { # 镜像文件名 挂载点 -> 每行 “loopN 主:次”：抓着镜像的 loop，和文件在这块盘上的 loop（system.sqsh 等）
    for vr_b in /sys/block/loop*/loop/backing_file; do
        [ -r "$vr_b" ] || continue
        vr_f=$(cat "$vr_b" 2>/dev/null) || vr_f=
        case "$vr_f" in
            */"$1"|*/"$1"" (deleted)"|"$2"/*) ;;
            # 系统盘延迟卸载以后，盘上文件的路径不再从 / 算起（只剩盘里的相对路径），按这个路径找不到；Kindle 自己的 sqsh 都找得到
            /*.sqsh|/*.img) [ -e "$vr_f" ] && continue ;;
            *) continue ;;
        esac
        vr_d=${vr_b%/loop/backing_file}
        echo "${vr_d##*/} $(cat "$vr_d/dev" 2>/dev/null)"
    done
    return 0
}
vr_mine() { # pid：是安装器自己或它派出的子进程
    vr_q=$1; vr_n=0
    while [ -n "$vr_q" ] && [ "$vr_q" != 0 ] && [ "$vr_q" != 1 ] && [ $vr_n -lt 64 ]; do
        [ "$vr_q" = "$$" ] && return 0
        vr_q=$(sed -n 's/^PPid:[[:space:]]*//p' /proc/$vr_q/status 2>/dev/null) || vr_q=
        vr_n=$((vr_n + 1))
    done
    return 1
}
vr_anc() { # pid：是安装器的祖先（桌面里点的更新：命令监听就是安装器的祖先，也是 #437 的占用者）
    vr_q=$(sed -n 's/^PPid:[[:space:]]*//p' /proc/$$/status 2>/dev/null) || vr_q=; vr_n=0
    while [ -n "$vr_q" ] && [ "$vr_q" != 0 ] && [ $vr_n -lt 64 ]; do
        [ "$vr_q" = "$1" ] && return 0
        vr_q=$(sed -n 's/^PPid:[[:space:]]*//p' /proc/$vr_q/status 2>/dev/null) || vr_q=
        vr_n=$((vr_n + 1))
    done
    return 1
}
vr_holders() { # 设好 VR_DEVS（“主:次” 列表）后：每行 “pid 怎么占着的”
    vr_dec=; vr_hex=
    for vr_m in $VR_DEVS; do
        vr_ma=${vr_m%%:*}; vr_mi=${vr_m##*:}
        case "$vr_ma$vr_mi" in ''|*[!0-9]*) continue ;; esac
        vr_dec="$vr_dec $((vr_ma * 256 + vr_mi))"
        vr_hex="$vr_hex $(printf '%02x:%02x' "$vr_ma" "$vr_mi")"
    done
    [ -n "$vr_dec" ] || return 0
    # 别的挂载命名空间里还挂着这块盘（Android 容器那边的进程；3.0 内核没有 /proc/<pid>/ns/mnt，直接看各进程的 mountinfo）：
    # 只在安装器自己这边已经没挂着它的时候才这样认（挂着的话人人的 mountinfo 里都有）
    vr_mymi=$(awk -v s=" $VR_DEVS " 'index(s, " " $3 " ") { print "y"; exit }' /proc/$$/mountinfo 2>/dev/null) || vr_mymi=
    for vr_p in /proc/[0-9]*; do
        vr_p=${vr_p#/proc/}
        [ "$vr_p" = "$$" ] && continue
        vr_why=$(stat -L -c '%d %n' /proc/$vr_p/cwd /proc/$vr_p/root /proc/$vr_p/exe /proc/$vr_p/fd/* 2>/dev/null |
            awk -v s=" $vr_dec " 'index(s, " " $1 " ") { n = $2; sub(/^\/proc\/[0-9]+\//, "", n); w = w "" (w == "" ? "" : ",") n } END { print w }') || vr_why=
        if [ -z "$vr_why" ]; then
            vr_why=$(awk -v s=" $vr_hex " 'index(s, " " $4 " ") && $5 != 0 { print "maps"; exit }' /proc/$vr_p/maps 2>/dev/null) || vr_why=
        fi
        if [ -z "$vr_why" ] && [ -z "$vr_mymi" ]; then
            vr_why=$(awk -v s=" $VR_DEVS " 'index(s, " " $3 " ") { print "mountns"; exit }' /proc/$vr_p/mountinfo 2>/dev/null) || vr_why=
        fi
        [ -n "$vr_why" ] || continue
        vr_mine "$vr_p" && vr_why="$vr_why,self"
        echo "$vr_p $vr_why"
    done
    return 0
}
vr_isvd() { # pid 怎么占着的 -> 0 = VeraDroid 的进程
    case "$(tr '\000' ' ' 2>/dev/null < /proc/$1/cmdline)" in *veradroid*|*VeraDroid*) return 0 ;; esac
    case ",$2," in *,root,*|*,exe,*|*,mountns,*) return 0 ;; esac
    vr_n1=$(readlink /proc/1/ns/mnt 2>/dev/null) || vr_n1=
    vr_np=$(readlink /proc/$1/ns/mnt 2>/dev/null) || vr_np=
    [ -n "$vr_n1" ] && [ -n "$vr_np" ] && [ "$vr_n1" != "$vr_np" ] && return 0
    return 1
}
vr_desc() { # pid -> “名字: 命令行”（日志用，截短）
    vr_c=$(cat /proc/$1/comm 2>/dev/null) || vr_c=?
    vr_a=$(tr '\000' ' ' 2>/dev/null < /proc/$1/cmdline | cut -c1-100) || vr_a=
    echo "$vr_c: $vr_a"
}
vd_sys_reclaim() { # 镜像文件名 挂载点 写日志的命令 [scan]
    vr_img=$1; vr_sys=$2; vr_lg=$3; vr_scan=${4:-}
    vr_l=$(vr_loops "$vr_img" "$vr_sys")
    VR_DEVS=$(printf '%s\n' "$vr_l" | awk 'NF == 2 { printf "%s ", $2 }')
    $vr_lg "sys reclaim${vr_scan:+ (scan)}: loops still holding the system disk: $(printf '%s\n' "$vr_l" | awk 'NF { printf "%s ", $1 }')"
    vr_h=$(vr_holders)
    vr_kill=
    if [ -z "$vr_h" ]; then
        $vr_lg "sys reclaim: no process holds it (a lazily unmounted tree or a swap file may still be releasing)"
    fi
    vr_old_ifs=$IFS
    IFS='
'
    for vr_e in $vr_h; do
        IFS=$vr_old_ifs
        vr_p=${vr_e%% *}; vr_w=${vr_e#* }
        vr_t="kindle process, not touched"
        vr_ds=$(vr_desc "$vr_p")
        if [ "${vr_w%,self}" != "$vr_w" ]; then
            vr_t="the installer itself, not touched"
        elif vr_isvd "$vr_p" "$vr_w"; then
            vr_t="veradroid process"
            if [ -z "$vr_scan" ]; then
                vr_t="veradroid process, stopped"
                vr_anc "$vr_p" && vr_t="veradroid process (installer's ancestor), stopped"
                kill -CONT "$vr_p" 2>/dev/null || true
                kill -TERM "$vr_p" 2>/dev/null || true
                vr_kill="$vr_kill $vr_p"
            fi
        fi
        $vr_lg "sys reclaim: pid $vr_p ($vr_ds) holds it via $vr_w: $vr_t"
    done
    IFS=$vr_old_ifs
    if [ -n "$vr_scan" ]; then
        vr_sw=$(awk 'NR > 1 && $2 == "file" { printf "%s ", $1 }' /proc/swaps 2>/dev/null) || vr_sw=
        [ -z "$vr_sw" ] || $vr_lg "sys reclaim: swap files on: $vr_sw"
        return 0
    fi
    if [ -n "$vr_kill" ]; then
        sleep 1
        for vr_p in $vr_kill; do
            [ -d /proc/$vr_p ] || continue
            kill -KILL "$vr_p" 2>/dev/null || true
            $vr_lg "sys reclaim: pid $vr_p did not exit on TERM, killed"
        done
        sleep 1
    fi
    # 盘上的交换文件（不在任何进程里，只在内核里抓着盘）：路径还在就直接 swapoff；盘已经延迟卸载了，/proc/swaps 里只剩盘内的
    # 相对路径（按它找不到文件，模拟器 kv-5136 0.9.159 实测 “/vdswap.img”）：把同一个 loop 再挂一次（内核给的是同一个文件系统），从那里 swapoff
    vr_sw=$(awk 'NR > 1 && $2 == "file" { print $1 }' /proc/swaps 2>/dev/null) || vr_sw=
    vr_gone=
    for vr_s in $vr_sw; do
        case "$vr_s" in
            "$vr_sys"/*) if swapoff "$vr_s" 2>/dev/null; then $vr_lg "sys reclaim: swap file $vr_s off"; else $vr_lg "sys reclaim: swapoff $vr_s failed"; fi ;;
            /*) [ -e "$vr_s" ] || vr_gone="$vr_gone $vr_s" ;;
        esac
    done
    if [ -n "$vr_gone" ]; then
        vr_tm=/tmp/vd-reclaim-swap.$$
        for vr_x in $(printf '%s\n' "$vr_l" | awk 'NF { print $1 }'); do
            [ -n "$vr_gone" ] || break
            vr_dv=/dev/$vr_x; [ -b "$vr_dv" ] || vr_dv=/dev/loop/${vr_x#loop}
            mkdir -p "$vr_tm" 2>/dev/null || break
            mount "$vr_dv" "$vr_tm" 2>/dev/null || { rmdir "$vr_tm" 2>/dev/null; continue; }
            vr_left=
            for vr_s in $vr_gone; do
                if [ -e "$vr_tm$vr_s" ] && swapoff "$vr_tm$vr_s" 2>/dev/null; then $vr_lg "sys reclaim: swap file $vr_s (on the detached system disk) off"
                else vr_left="$vr_left $vr_s"; fi
            done
            vr_gone=$vr_left
            umount "$vr_tm" 2>/dev/null || umount -l "$vr_tm" 2>/dev/null || true
            rmdir "$vr_tm" 2>/dev/null || true
        done
        [ -z "$vr_gone" ] || $vr_lg "sys reclaim: swap files still on:$vr_gone"
    fi
    # 残留挂载：系统盘挂载点和它下面的（最深的先），以及挂着这些 loop 的任何地方
    vr_mt=$(awk -v d="$vr_sys" -v s=" $(printf '%s\n' "$vr_l" | awk 'NF { printf "%s ", $1 }')" '
        { m = $2; dv = $1; sub(/^\/dev\/(block\/)?/, "", dv); sub(/^loop\//, "loop", dv)
          if (m == d || index(m, d "/") == 1 || index(s, " " dv " ")) print length(m), m }' /proc/mounts 2>/dev/null | sort -rn | awk '{ print $2 }') || vr_mt=
    for vr_m in $vr_mt; do
        if umount "$vr_m" 2>/dev/null; then $vr_lg "sys reclaim: unmounted $vr_m"
        elif umount -l "$vr_m" 2>/dev/null; then $vr_lg "sys reclaim: lazily unmounted $vr_m"
        else $vr_lg "sys reclaim: could not unmount $vr_m"; fi
    done
    # 盘上的 loop（system.sqsh 等）先摘，镜像自己的最后
    for vr_pass in 1 2; do
        for vr_x in $(printf '%s\n' "$vr_l" | awk 'NF { print $1 }'); do
            vr_bf=$(cat /sys/block/$vr_x/loop/backing_file 2>/dev/null) || continue
            case "$vr_bf" in */"$vr_img"|*/"$vr_img"" (deleted)") [ $vr_pass = 1 ] && continue ;; *) [ $vr_pass = 2 ] && continue ;; esac
            vr_dv=/dev/$vr_x; [ -b "$vr_dv" ] || vr_dv=/dev/loop/${vr_x#loop}
            losetup -d "$vr_dv" 2>/dev/null || true
        done
        sleep 1
    done
    vr_n=0
    while [ $vr_n -lt 5 ] && [ -n "$(vr_loops "$vr_img" "$vr_sys")" ]; do
        sleep 1; vr_n=$((vr_n + 1))
    done
    vr_left=$(vr_loops "$vr_img" "$vr_sys" | awk 'NF { printf "%s ", $1 }')
    $vr_lg "sys reclaim: done, loops left: ${vr_left:-none}"
    return 0
}
# END vd_sys_reclaim
mini_rlog() { echo "[install] $*"; }
# #447：旧版（Mini 0.4.89-0.4.90，#437 的问题）退出后系统盘可能只是延迟卸载了、loop 还被旧进程占着；
# 这时再挂一次就是两个文件系统实例写同一个镜像（数据必坏），扩容时往镜像后面追加也一样。先清理旧一轮的占用者，还不行就不装。
mini_sys_free() {
    [ -z "$(mini_img_loops)" ] && return 0
    mini_rlog "the system image is still on a loop device after unmounting: cleaning up what the previous run left behind"
    vd_sys_reclaim veradroid-mini-sys.img "$SYS" mini_rlog
    [ -z "$(mini_img_loops)" ] && return 0
    vd_sys_reclaim veradroid-mini-sys.img "$SYS" mini_rlog scan
    die "系统盘还在被上次的进程占用：请重启 Kindle 后再安装" "The system disk is still in use by a previous process: restart the Kindle, then install"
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

# BEGIN vd_img_unshort
# 系统盘镜像文件比里面的文件系统短（#711：扩容做完之后死机，重启后文件变回扩容前的大小）：内核怎么都不肯挂，以前重装也只会报
# “无法挂载系统盘”。没挂着时把文件补回文件系统的大小（每 8 MB 落盘一次），再完整检查。0 = 不用补 / 补好了；1 = 没补成（VSU_NEED = 还差多少 MB）
vd_img_unshort() {
    VSU_NEED=0
    [ -f "$SYSTEM_IMG" ] || return 0
    [ "$(dd if="$SYSTEM_IMG" bs=1 skip=1080 count=2 2>/dev/null | od -An -tx1 | tr -d ' \n')" = 53ef ] || return 0
    vsu_b=$(dd if="$SYSTEM_IMG" bs=1 skip=1028 count=4 2>/dev/null | od -An -tu4 | tr -d ' \n'); vsu_l=$(dd if="$SYSTEM_IMG" bs=1 skip=1048 count=4 2>/dev/null | od -An -tu4 | tr -d ' \n')
    case "$vsu_b$vsu_l" in ''|*[!0-9]*) return 0 ;; esac
    [ "$vsu_l" -le 6 ] 2>/dev/null || return 0
    set -- $(stat -c %s "$SYSTEM_IMG" 2>/dev/null | awk -v b="$vsu_b" -v l="$vsu_l" '{ f = b * (2 ^ l); printf "%d %d %d", (int($1 / 1024) < f), int($1 / 1048576), int((f + 1023) / 1024) }')
    [ "${1:-0}" = 1 ] || return 0
    vsu_o=$2; vsu_to=$3; vsu_f=$(df -kP /mnt/base-us 2>/dev/null | awk 'NR == 2 { printf "%d", $4 / 1024 }')
    echo "[install] system image file is $vsu_o MB but its filesystem is $vsu_to MB (free ${vsu_f:-?} MB): extending the file back"
    [ "${vsu_f:-0}" -ge $((vsu_to - vsu_o + 16)) ] || { VSU_NEED=$((vsu_to - vsu_o + 16 - ${vsu_f:-0})); return 1; }
    say "正在修复系统盘..." "Repairing the system disk..."
    # 文件长度不是整 MB：最后那不满 1 MB 里可能就是文件系统的块，从整 MB 处写零会盖掉它。先在末尾补齐到整 MB
    vsu_r=$(stat -c %s "$SYSTEM_IMG" 2>/dev/null | awk '{ r = $1 % 1048576; printf "%d", (r ? 1048576 - r : 0) }')
    if [ "${vsu_r:-0}" -gt 0 ]; then
        [ $((vsu_r / 4096)) = 0 ] || dd if=/dev/zero bs=4096 count=$((vsu_r / 4096)) >> "$SYSTEM_IMG" 2>/dev/null || return 1
        [ $((vsu_r % 4096)) = 0 ] || dd if=/dev/zero bs=1 count=$((vsu_r % 4096)) >> "$SYSTEM_IMG" 2>/dev/null || return 1
        vsu_o=$((vsu_o + 1))
    fi
    while [ "$vsu_o" -lt "$vsu_to" ]; do
        vsu_n=$((vsu_to - vsu_o)); [ "$vsu_n" -le 8 ] || vsu_n=8
        ${LOWPRI:-} dd if=/dev/zero of="$SYSTEM_IMG" bs=1048576 count=$vsu_n seek=$vsu_o conv=notrunc 2>/dev/null || return 1
        sync; vsu_o=$((vsu_o + vsu_n)); [ -z "${LOWPRI:-}" ] || sleep 1
    done
    vsu_e=$(command -v e2fsck 2>/dev/null) || { [ -x "$VD/bin/e2fsck" ] && vsu_e=$VD/bin/e2fsck; }
    if [ -n "$vsu_e" ]; then "$vsu_e" -f -y "$SYSTEM_IMG" >/dev/null 2>&1; echo "[install] system image repaired: e2fsck rc=$?"; fi
    return 0
}
# END vd_img_unshort

# --- 5. Detect in-place update vs fresh install (auto-size image so WeRead never hits low-storage) ---
UPDATE_MODE=0
_free_kb=$(df -k /mnt/base-us | awk 'NR==2{print $4}')
_free_mb=$(( ${_free_kb:-0} / 1024 ))
if [ "$MINI_IMG_MB" = "auto" ]; then
    if [ "$_free_mb" -ge 3600 ]; then
        MINI_IMG_MB=1792
    elif [ "$_free_mb" -ge 2300 ]; then
        MINI_IMG_MB=1536
    elif [ "$_free_mb" -ge 1630 ]; then
        MINI_IMG_MB=1280
    else
        # 小分区（#65）：剩余 - 260 MB，8 MB 对齐，限制在 [MINI_IMG_MIN, 1280]；系统盘之后由 sysgrow 按需扩（实测 808 -> 948 MB）
        MINI_IMG_MB=$(( (_free_mb - 260) / 8 * 8 ))
        [ "$MINI_IMG_MB" -gt 1280 ] && MINI_IMG_MB=1280
        [ "$MINI_IMG_MB" -lt "${MINI_IMG_MIN:-640}" ] && MINI_IMG_MB=${MINI_IMG_MIN:-640}
        MINI_IMG_SMALL=1
        echo "[install] small partition: ${_free_mb} MB free -> ${MINI_IMG_MB} MB system image"
    fi
fi
if [ -f "$SYSTEM_IMG" ]; then
    UPDATE_MODE=1
    echo "[install] existing $SYSTEM_IMG detected -> update mode (preserving $SYSTEM_IMG and $SYS/data)"
    say "检测到已有安装，正在无损更新 VeraDroid Mini（保留微信读书与书库数据）..." \
        "Updating VeraDroid Mini in-place (preserving WeRead & user data)..."
    # Safely expand legacy 1280 MB image by +512 MB if /mnt/base-us has >= 1200 MB free
    # stat，不用 wc -c：后者把一两 GB 的镜像从头读到尾，屏幕停在“检测到已有安装”好几分钟
    _img_bytes=$(stat -c %s "$SYSTEM_IMG" 2>/dev/null || echo 0)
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
        mini_sys_free
        if dd if=/dev/zero bs=1048576 count="$_add_mb" >> "$SYSTEM_IMG" 2>/dev/null; then
            sync 2>/dev/null || true
            "$_e2fs" -fp "$SYSTEM_IMG" >/dev/null 2>&1 || true
            "$_r2fs" -f "$SYSTEM_IMG" >/dev/null 2>&1 || true
            echo "[install] system image expanded successfully"
        fi
    fi
else
    _need_mb=$((MINI_IMG_MB + 350))
    [ "$_need_mb" -lt 1450 ] && _need_mb=1450
    # 动态定盘的小分区：镜像本身就是按剩余空间算的，只留 120 MB 余量（以前固定抬到 1450 MB，2GB 版 PW2 永远过不去，#65）
    [ "${MINI_IMG_SMALL:-0}" = 1 ] && _need_mb=$((MINI_IMG_MB + 120))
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
mini_sys_free
if ! vd_img_unshort && [ "$VSU_NEED" -gt 0 ]; then
    die "系统盘文件缺了一截，修复还差 $VSU_NEED MB 空间。请先在 Kindle 上删掉一些文件，再重新安装" "The system disk file is incomplete. Free $VSU_NEED MB more storage, then install again"
fi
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
mini_blist > /dev/null     # 先在当前 shell 里列好（管道里的子 shell 存不住）
TOP=$(mini_blist | head -n 1 | cut -d/ -f1)
[ "$TOP" = "." ] && TOP=$(mini_blist | sed -n '2p' | cut -d/ -f2)

# Preserve user-edited mini-config.conf across upgrades
SAVED_CONF=
if [ -f "$VD/boot/mini-config.conf" ]; then
    SAVED_CONF="$VD/tmp/mini-config.conf.saved"
    cp "$VD/boot/mini-config.conf" "$SAVED_CONF"
fi

# Extract everything except the large rootfs tarball / SquashFS image (streamed separately into $SYS).
# Kindle 的 busybox tar 不认 --exclude（不报错，直接忽略，GitHub #65）：145 MB 的 system.sqsh 会被一起解进 $STAGE，
# 空间紧的机器静默 ENOSPC。改成列出顶层两级的条目、去掉这两个大文件，再按名字解（目录名会连带解出里面的东西）。
_mdepth=2; mini_blist | grep -q '^\./veradroid-mini/' && _mdepth=3
_members=$(mini_blist | cut -d/ -f1-$_mdepth | grep -v '/$' | grep -v -e 'veradroid-mini-rootfs\.tar\.gz$' -e 'system\.sqsh$' | sort -u)
[ -n "$_members" ] || die "安装包为空或已损坏" "Bundle is empty or corrupt"
# shellcheck disable=SC2086
$_nice tar -xzf "$BUNDLE" -C "$STAGE" $_members \
    || die "解压宿主组件失败" "Failed to extract host files"

SRC="$STAGE"
[ -d "$STAGE/veradroid-mini" ] && SRC="$STAGE/veradroid-mini"
# 更新防护（S20，0.4.91：common.sh 在老 BusyBox 的 sh 上语法错误，装上以后启动、在线更新都跑不了）：替换以前用这台机器
# 自己的 sh 把新包里所有 .sh 解析一遍（sh -n，只解析不执行）；有没通过的就不装（旧的程序目录还没动），记进日志
_shbad=$(find "$SRC" -type f -name '*.sh' 2>/dev/null | while IFS= read -r _f; do _e=$(sh -n "$_f" 2>&1) || printf '%s: %s\n' "${_f#$SRC/}" "$(printf '%s' "$_e" | head -n 1)"; done)
if [ -n "$_shbad" ]; then
    { echo "$(date) scripts in the new package do not parse on this device's sh ($(busybox 2>&1 | head -n 1)), NOT installed:"; printf '%s\n' "$_shbad"; } >> "$LOG" 2>/dev/null
    rm -rf "$STAGE"
    die "新版本的启动脚本在这台 Kindle 上校验没通过，没有安装（原来的版本没动；日志 veradroid-mini/logs/install.log）" \
        "Scripts of the new version do not parse on this Kindle, not installed (the installed version is unchanged)"
fi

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
SQSH_ENTRY=$(mini_blist | grep 'system\.sqsh$' | head -n 1 || true)
ROOTFS_ENTRY=$(mini_blist | grep 'veradroid-mini-rootfs\.tar\.gz$' | head -n 1 || true)
[ -n "$ROOTFS_ENTRY" ] || die "安装包缺少 veradroid-mini-rootfs.tar.gz" "Bundle missing veradroid-mini-rootfs.tar.gz"
if [ -n "$SQSH_ENTRY" ] && ! grep -qw squashfs /proc/filesystems 2>/dev/null; then
    die "当前内核不支持 SquashFS，请改用 ext4 离线包" "Kernel lacks SquashFS support"
fi

# BEGIN mini_dalvik（R63m，完整版 R63 / #469 的 Mini 版；tests/aot_keep_test.sh 摘出这一段来跑）
# 编译缓存（$SYS/data/dalvik-cache 和 /data/app/*/oat）只在系统镜像真的变了时才清。以前每次安装 / 更新（auto-update.sh 下载本脚本
# 重装、KUAL / 离线包重装都走这里）都无条件清掉：只改了宿主脚本的更新之后，第一次开机微信读书也要整包重编（几分钟、锁屏 / 很慢），
# 开机时 slim_bootart_guard 又因为 .vd-bootart-sha 被删了再清一遍。
# Mini 的系统镜像：/system 是只读的 system.sqsh（rootfs 里没有 system，只有 init 等几个文件）。它只在两种情况下换：
#  - 安装 / 重装：离线包里带着整份 system.sqsh（各家族一份，12-07 以后没重做过），这里每次都重新写一遍；
#  - 面板“检查更新”（mini-update.sh）：清单里有新 sqsh 才下载成 system.sqsh.new，下次开机 sqsh_apply_pending 换上；那条路不清缓存，
#    开机的 slim_bootart_guard 按 boot.art 的 sha256 判断要不要清。
# 所以比对依据：
#  1. 新旧 system.sqsh 逐字节相同（cmp）= 系统一点没变：缓存全留，旧文件也留着（不换修改时间，hotboot 副本、sha 缓存都还有效）；
#  2. 不同：把新旧镜像各自只读挂上，按完整版的办法列 framework / app / priv-app 每个文件的大小 + 修改时间（mksquashfs 保留源文件时间）。
#     清单一样 → 全留；不一样但启动镜像（framework/<isa>/boot*.art / boot*.oat）那几行一样 → 只留启动镜像的缓存和应用的 odex
#     （应用 odex 是对着 /system 里的启动镜像编的，启动镜像没变就还有效），其余清掉；启动镜像变了 → 全清；
#  3. 拿不到旧清单（全新安装、旧镜像挂不上）或新镜像挂不上 → 照旧全清。
# MiniStub 不算（安装器自己从线上换，下面单独清它的缓存）；宿主开机时换掉的文件若留了 X.vdorig 按原文件算（完整版 #469；
# Mini 的 anrfix 是绑定挂载、不改镜像，这里只是防着以后的 ext4 布局）。保留时 .vd-bootart-sha 也留着，开机的 slim_bootart_guard
# 再用 boot.art 的 sha256 核对一次（不一致仍会全清），所以判断错了也只是多编一次，不会让 ART 用错的 odex。
MINI_OLD_IMG=; MINI_KEEP_DALVIK=; MINI_SQSH_SAME=; MINI_DALVIK_EARLY=
MINI_DTMP=$VD/tmp/dalvik.$$
mini_img_list() { # system 目录 -> 每行 “大小 修改时间 路径”，排好序
    ( cd "$1" 2>/dev/null && find framework app priv-app -xdev -type f -exec stat -c '%s %Y %n' {} + 2>/dev/null ) \
        | grep -v ' priv-app/MiniStub/' \
        | awk '{ n++; l[n] = $0; p = $0; sub(/^[^ ]* [^ ]* /, "", p); f[n] = p
                 if (p ~ /\.vdorig$/) { b = p; sub(/\.vdorig$/, "", b); o[b] = $1 " " $2 } }
           END { for (i = 1; i <= n; i++) { if (f[i] ~ /\.vdorig$/) continue
                     if (f[i] in o) print o[f[i]] " " f[i]; else print l[i] } }' | LC_ALL=C sort
}
mini_img_boot() { grep -E ' framework/[^/]+/boot[^/]*\.(art|oat)$' "$1"; }
mini_img_sqsh_list() { # 镜像文件 输出文件：只读挂到临时目录、列清单、卸掉。挂不上 / 列不出返回 1
    _mil_d=/tmp/vd-mini-img.$$; _mil_dev=; _mil_rc=0
    mkdir -p "$_mil_d" 2>/dev/null || return 1
    if ! mount -t squashfs -o ro,loop "$1" "$_mil_d" 2>/dev/null; then
        # 老 BusyBox 的 mount -o loop 认不到 /dev/loop/N（3.0 / 4.1 内核）：自己找一个空闲的 loop
        for _mil_dev in /dev/loop/[0-9]* /dev/loop[0-9]*; do
            [ -b "$_mil_dev" ] || continue
            losetup "$_mil_dev" >/dev/null 2>&1 && continue
            losetup "$_mil_dev" "$1" 2>/dev/null || continue
            mount -t squashfs -o ro "$_mil_dev" "$_mil_d" 2>/dev/null && break
            losetup -d "$_mil_dev" 2>/dev/null || true
            _mil_dev=
        done
        [ -n "$_mil_dev" ] || { rmdir "$_mil_d" 2>/dev/null || true; return 1; }
    fi
    mini_img_list "$_mil_d" > "$2" 2>/dev/null || _mil_rc=1
    umount "$_mil_d" 2>/dev/null || umount -l "$_mil_d" 2>/dev/null || true
    [ -n "$_mil_dev" ] && { losetup -d "$_mil_dev" 2>/dev/null || true; }
    # mount -o loop 自己接的 loop：按文件找出来摘掉（BusyBox 卸载时一般已经摘了）
    for _mil_b in /sys/block/loop*/loop/backing_file; do
        [ "$(cat "$_mil_b" 2>/dev/null)" = "$1" ] || continue
        _mil_n=${_mil_b%/loop/backing_file}; losetup -d "$(mini_loop_dev "${_mil_n##*/}")" 2>/dev/null || true
    done
    rmdir "$_mil_d" 2>/dev/null || true
    [ "$_mil_rc" = 0 ] && [ -s "$2" ]
}
mini_dalvik_decide() { # 新镜像就位以后、清缓存之前调：设 MINI_KEEP_DALVIK（空 = 全清，1 = 全留，boot = 只留启动镜像和应用 odex）
    MINI_KEEP_DALVIK=
    if [ "$MINI_SQSH_SAME" = 1 ]; then
        MINI_KEEP_DALVIK=1; echo "[install] dalvik-cache: kept (system.sqsh byte-identical to the installed one)"; return 0
    fi
    [ -n "$MINI_OLD_IMG" ] && [ -s "$MINI_OLD_IMG" ] || { echo "[install] dalvik-cache: wipe (no old system listing: fresh install or old image not readable)"; return 0; }
    if [ -f "$SYS/system.sqsh" ]; then
        mini_img_sqsh_list "$SYS/system.sqsh" "$MINI_DTMP/img.new" || { echo "[install] dalvik-cache: wipe (new system.sqsh could not be mounted to list it)"; return 0; }
    else
        mini_img_list "$SYS/rootfs/system" > "$MINI_DTMP/img.new" 2>/dev/null || true
        [ -s "$MINI_DTMP/img.new" ] || { echo "[install] dalvik-cache: wipe (new rootfs has no system files)"; return 0; }
    fi
    _md_diff=$(diff -u "$MINI_OLD_IMG" "$MINI_DTMP/img.new" 2>/dev/null | grep -c '^[-+][0-9]' || true)
    if cmp -s "$MINI_OLD_IMG" "$MINI_DTMP/img.new"; then
        MINI_KEEP_DALVIK=1; echo "[install] dalvik-cache: kept (framework and system apps unchanged, $(wc -l < "$MINI_DTMP/img.new" | tr -d ' ') files)"
    elif mini_img_boot "$MINI_OLD_IMG" > "$MINI_DTMP/boot.old" && [ -s "$MINI_DTMP/boot.old" ] &&
         mini_img_boot "$MINI_DTMP/img.new" > "$MINI_DTMP/boot.new" && cmp -s "$MINI_DTMP/boot.old" "$MINI_DTMP/boot.new"; then
        MINI_KEEP_DALVIK=boot
        echo "[install] dalvik-cache: wipe all but the boot image (system files changed: $_md_diff lines differ, e.g. $(diff -u "$MINI_OLD_IMG" "$MINI_DTMP/img.new" 2>/dev/null | grep '^[-+][0-9]' | head -n 2 | tr '\n' ' '); boot image unchanged ($(wc -l < "$MINI_DTMP/boot.new" | tr -d ' ') files), app odex kept)"
    else
        echo "[install] dalvik-cache: wipe (boot image changed: $_md_diff lines differ, e.g. $(diff -u "$MINI_OLD_IMG" "$MINI_DTMP/img.new" 2>/dev/null | grep '^[-+][0-9]' | grep -E ' framework/[^/]+/boot' | head -n 2 | tr '\n' ' '))"
    fi
    return 0
}
mini_dalvik_clean() { # 清缓存处调
    case "$MINI_KEEP_DALVIK" in
    1)  # 系统没变：只删 MiniStub 的（安装器可能从线上换了它）
        rm -f "$SYS"/data/dalvik-cache/*/*@MiniStub@* 2>/dev/null || true ;;
    boot)
        for _mdc_f in "$SYS"/data/dalvik-cache/* "$SYS"/data/dalvik-cache/*/*; do
            [ -f "$_mdc_f" ] || [ -L "$_mdc_f" ] || continue      # 启动镜像的 .oat 可能是指向 /system 的符号链接（宿主上看是断的）
            case "${_mdc_f##*/}" in system@framework@boot*.art|system@framework@boot*.oat) ;; *) rm -f "$_mdc_f" 2>/dev/null || true ;; esac
        done ;;
    *)  rm -rf "$SYS/data/dalvik-cache"/* "$SYS/data/app"/*/oat "$SYS/data/.vd-bootart-sha" 2>/dev/null || true ;;
    esac
    rm -rf "$MINI_DTMP" 2>/dev/null || true
}
# END mini_dalvik
rm -rf "$MINI_DTMP"; mkdir -p "$MINI_DTMP" 2>/dev/null || true
# 旧系统在 rootfs 里（ext4 布局，没有 system.sqsh）：rootfs 换掉之前先列清单
if [ ! -f "$SYS/system.sqsh" ] && [ -d "$SYS/rootfs/system/framework" ]; then
    mini_img_list "$SYS/rootfs/system" > "$MINI_DTMP/img.old" 2>/dev/null && [ -s "$MINI_DTMP/img.old" ] && MINI_OLD_IMG=$MINI_DTMP/img.old || true
fi

# Free transient caches/swapfile if needed so in-place update never hits ENOSPC (never touches $SYS/data user files)
rm -rf "$SYS/rootfs.old" "$SYS/system.sqsh.new" 2>/dev/null || true
_sys_free_kb=$(df -k "$SYS" 2>/dev/null | awk 'NR==2{print $4}' || echo 0)
# 编译缓存以前在这里每次都清（腾地方）；现在只在空间真的紧时才清（R63m）
if [ "${_sys_free_kb:-0}" -lt 358400 ] && [ -d "$SYS/data/dalvik-cache" ]; then
    rm -rf "$SYS/data/dalvik-cache"/* 2>/dev/null || true
    MINI_DALVIK_EARLY=1
    echo "[install] dalvik-cache: freed before writing the system image (free=${_sys_free_kb}KB < 358400KB)"
    _sys_free_kb=$(df -k "$SYS" 2>/dev/null | awk 'NR==2{print $4}' || echo 0)
fi
if [ "${_sys_free_kb:-0}" -lt 358400 ] && [ -f "$SYS/vdswap.img" ]; then
    echo "[install] freeing transient $SYS/vdswap.img before rootfs update (free=${_sys_free_kb}KB)"
    rm -f "$SYS/vdswap.img" 2>/dev/null || true
fi

if [ -n "$SQSH_ENTRY" ]; then
    say "正在写入 SquashFS 只读系统镜像（约 30 秒）..." "Writing SquashFS system.sqsh (~30s)..."
    $_nice tar -xOzf "$BUNDLE" "$SQSH_ENTRY" > "$SYS/system.sqsh.new" \
        || die "写入 system.sqsh 失败" "Failed to extract system.sqsh"
    chmod 644 "$SYS/system.sqsh.new" 2>/dev/null || true
    if [ -f "$SYS/system.sqsh" ] && cmp -s "$SYS/system.sqsh" "$SYS/system.sqsh.new" 2>/dev/null; then
        rm -f "$SYS/system.sqsh.new"; MINI_SQSH_SAME=1
        echo "[install] system.sqsh unchanged (byte-identical), kept the installed copy"
    else
        if [ -f "$SYS/system.sqsh" ] && [ -z "$MINI_OLD_IMG" ]; then
            mini_img_sqsh_list "$SYS/system.sqsh" "$MINI_DTMP/img.old" && MINI_OLD_IMG=$MINI_DTMP/img.old \
                || echo "[install] old system.sqsh could not be mounted to list it"
        fi
        mv -f "$SYS/system.sqsh.new" "$SYS/system.sqsh"
        rm -f "$SYS/.sqsh.sha256" 2>/dev/null || true     # 记的是旧镜像的 sha256（mini-update.sh 缺了会自己重算）
    fi
else
    say "正在解压 Micro-AOSP 系统镜像（约 1-2 分钟）..." "Extracting Micro-AOSP rootfs (1-2 min)..."
    if [ -f "$SYS/system.sqsh" ] && [ -z "$MINI_OLD_IMG" ]; then
        mini_img_sqsh_list "$SYS/system.sqsh" "$MINI_DTMP/img.old" && MINI_OLD_IMG=$MINI_DTMP/img.old || true
    fi
    rm -f "$SYS/system.sqsh" "$SYS/.sqsh.sha256" 2>/dev/null || true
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

# 面板 MiniStub：离线包 rootfs / system.sqsh 里自带的是做镜像那天的旧版（12-07 的没有“阅读时显示时间电量”等），
# 新版只靠在线更新放进来。以前重装（KUAL / 安装器）以后面板就退回旧版，在线更新又因为版本号已是最新不再补（#197、群 #638 #672）。
# 现在按线上清单下载当前 MiniStub，校验后放到在线更新会放的位置：只读镜像 -> $SYS/apks（开机时绑定覆盖），否则 rootfs 的 priv-app。
# 下不到（离线安装）就保持原样：只读镜像模式下原来 $SYS/apks 里那份来自在线更新，不比镜像里的旧，不再删
mini_install_ministub() {
    _ms_json="$VD/tmp/mini-latest.$$.json"
    mkdir -p "$VD/tmp" 2>/dev/null || true
    command -v curl >/dev/null 2>&1 && command -v sha256sum >/dev/null 2>&1 || { echo "[install] MiniStub: no curl/sha256sum, skipped"; return 0; }
    _ms_lu=${MINI_LATEST_URL:-https://veradroid.wenjin.jp/static/mini-latest.json}
    if ! { curl -4 --http1.1 -fsSL --connect-timeout 10 --max-time 20 "$_ms_lu" -o "$_ms_json" 2>/dev/null \
           || curl -4 -fsSL -k --connect-timeout 10 --max-time 20 "$_ms_lu" -o "$_ms_json" 2>/dev/null; }; then
        rm -f "$_ms_json"; echo "[install] MiniStub: mini-latest.json not reachable, keeping what is there"; return 0
    fi
    _ms_url=$(sed -n 's/.*"ministub_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_ms_json" | head -n 1)
    _ms_sha=$(sed -n 's/.*"ministub_sha256"[[:space:]]*:[[:space:]]*"\([0-9a-f]\{64\}\)".*/\1/p' "$_ms_json" | head -n 1)
    rm -f "$_ms_json"
    case "$_ms_url" in https://*) ;; *) echo "[install] MiniStub: no url in mini-latest.json"; return 0 ;; esac
    [ -n "$_ms_sha" ] || { echo "[install] MiniStub: no sha256 in mini-latest.json"; return 0; }
    if [ -f "$SYS/system.sqsh" ]; then _ms_dir="$SYS/apks"; else _ms_dir="$SYS/rootfs/system/priv-app/MiniStub"; fi
    mkdir -p "$_ms_dir" 2>/dev/null || true
    _ms_part="$_ms_dir/MiniStub.apk.part"; rm -f "$_ms_part"
    if { curl -4 --http1.1 -fsSL --connect-timeout 10 --max-time 60 "$_ms_url" -o "$_ms_part" 2>/dev/null \
         || curl -4 -fsSL -k --connect-timeout 10 --max-time 60 "$_ms_url" -o "$_ms_part" 2>/dev/null; } &&
       [ "$(sha256sum "$_ms_part" 2>/dev/null | awk '{print $1}')" = "$_ms_sha" ]; then
        chmod 644 "$_ms_part" 2>/dev/null || true
        mv -f "$_ms_part" "$_ms_dir/MiniStub.apk" && chown 0:0 "$_ms_dir/MiniStub.apk" 2>/dev/null
        echo "[install] MiniStub.apk -> $_ms_dir ($(printf %s "$_ms_sha" | cut -c1-8))"
    else
        rm -f "$_ms_part" 2>/dev/null
        echo "[install] WARN: MiniStub download/verify failed, keeping what is there"
    fi
    return 0
}
mini_install_ministub || true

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
# 编译缓存：系统镜像没变就留着（R63m，见上面 mini_dalvik），以前这里每次都清
mini_dalvik_decide
mini_dalvik_clean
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

# --- 9. Clean old installer/clutter entries & place the pure-ASCII launcher + update entry (#571) ---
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
        "VeraDroid-Mini-Update.sh" \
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
    for _ue in "$VD/boot/entries/VeraDroid-Mini-Update.sh" "$VD/entries/VeraDroid-Mini-Update.sh"; do
        [ -f "$_ue" ] || continue
        cp -f "$_ue" "/mnt/us/documents/VeraDroid-Mini-Update.sh" 2>/dev/null && chmod 755 "/mnt/us/documents/VeraDroid-Mini-Update.sh" 2>/dev/null || true
        break
    done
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

# 只让书库重看我们自己的入口，不整库重扫：整库重扫会重建条目，书会从收藏夹里掉出来（12-11 KPW3 用户装完 Mini 有 130 本，#851）
for _rs in "VeraDroid-Mini.sh" "VeraDroid-Mini-Update.sh" "VeraDroid-Mini-Install.sh" "VeraDroid-Mini-Uninstall.sh" "VeraDroid Mini 启动.sh" "VeraDroid Mini 安装.sh"; do
    lipc-set-prop com.lab126.scanner reScanFile "/mnt/us/documents/$_rs" >/dev/null 2>&1 || true
done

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
