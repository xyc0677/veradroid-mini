#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# VeraDroid Mini Unified Manager (Kindle-side CLI + Interactive Menu + KUAL)
# BusyBox ash / POSIX sh compatible.
set -u

PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
export PATH

VD=${VD:-/mnt/base-us/veradroid-mini}
SYS=${SYS:-/mnt/base-us/system/veradroid-mini}
SYSTEM_IMG=${SYSTEM_IMG:-/mnt/base-us/veradroid-mini-sys.img}
W=${W:-/dev/shm/veradroid-mini}
US_ROOT=${US_ROOT:-/mnt/us}
BASE_US=${BASE_US:-/mnt/base-us}
MAINLINE_VD=${MAINLINE_VD:-/mnt/base-us/veradroid}
DIAG_REPORT=${DIAG_REPORT:-$US_ROOT/veradroid-mini-diag-report.txt}
MINI_LATEST_MIRROR=${MINI_LATEST_MIRROR:-https://dl.wenjin.jp/static/mini-latest.json}
MINI_LATEST_URL=${MINI_LATEST_URL:-https://veradroid.wenjin.jp/static/mini-latest.json}
MINI_BOOTSTRAP_MIRROR=${MINI_BOOTSTRAP_MIRROR:-https://dl.wenjin.jp/static/bootstrap-mini.sh}
MINI_BOOTSTRAP_URL=${MINI_BOOTSTRAP_URL:-https://veradroid.wenjin.jp/static/bootstrap-mini.sh}
DIAG_URL=${DIAG_URL:-https://veradroid.wenjin.jp/api/diag/upload}
DRY_RUN=${DRY_RUN:-0}

# --- Screen & Output Helpers ---
# /mnt/base-us、/mnt/us 是 noexec 挂载：[ -x ] 成立、真跑却 Permission denied，以前就一直退回 eips（只显示英文）。
# 先原地试跑，跑不起来拷到 /var/tmp（tmpfs，可执行）再试（同完整版管理器）。
FBINK_BIN=
for _c in "$VD/bin/fbink" "$(command -v fbink 2>/dev/null || true)" /var/local/kmc/bin/fbink /var/local/kmc/kindlehf/bin/fbink /var/local/kmc/kindlepw2/bin/fbink /mnt/us/libkh/bin/fbink /mnt/us/koreader/fbink; do
    [ -n "$_c" ] && [ -f "$_c" ] || continue
    if "$_c" -e >/dev/null 2>&1; then FBINK_BIN=$_c; break; fi
    cp -f "$_c" /var/tmp/vd-mini-mgr-fbink 2>/dev/null && chmod 755 /var/tmp/vd-mini-mgr-fbink 2>/dev/null \
        && /var/tmp/vd-mini-mgr-fbink -e >/dev/null 2>&1 && { FBINK_BIN=/var/tmp/vd-mini-mgr-fbink; break; }
done
FONT_BIN=
for _f in /usr/java/lib/fonts/STHeitiMedium.ttf /usr/java/lib/fonts/STSongMedium.ttf /usr/java/lib/fonts/MYingHeiSMedium.ttf /usr/java/lib/fonts/MHeiM18030_E.ttf /usr/java/lib/fonts/MYingHei_18030_C-Medium.ttf; do
    [ -f "$_f" ] && { FONT_BIN=$_f; break; }
done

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
say() {
    _msg=$1
    _en=${2:-$1}
    printf '%s\n' "$_msg"
    if [ "${MGR_NO_EINK:-0}" != 1 ] && [ ! -t 1 ]; then
        # KUAL 关掉菜单、Kindle 重画主页要一点时间：第一次画之前等一下，否则会被盖掉（同完整版管理器）
        [ "${MGR_SAID:-0}" = 1 ] || { MGR_SAID=1; sleep 1; }
        if [ -n "$FBINK_BIN" ] && [ -n "$FONT_BIN" ]; then
            "$FBINK_BIN" -q -c -t regular="$FONT_BIN",px=24,top=36,left=28,right=28 "$_msg" >/dev/null 2>&1 && return 0
        fi
        if command -v eips >/dev/null 2>&1; then
            eips -c >/dev/null 2>&1 || true
            eips 1 3 "$_en" >/dev/null 2>&1 || true
        fi
    fi
}

# 会删东西的操作要确认：KUAL / 书库里没有键盘，第一次只说明，10 秒后、2 分钟内再点一次同一项才执行（同书库里的“VeraDroid Mini 卸载”）。
# 以前 KUAL 里误点一下“彻底卸载”，书、账号、设置马上全删。终端里问 y/N；--yes 跳过。
MGR_YES=${MGR_YES:-0}
MGR_CONFIRM_FILE=${MGR_CONFIRM_FILE:-/tmp/vd-mini-manager.confirm}
confirm_twice() { # 动作名 说明
    [ "$MGR_YES" = 1 ] && return 0
    [ "$DRY_RUN" = 1 ] && return 0
    if [ -t 0 ]; then
        printf '%s\n确定要执行吗？输入 y 确认 [y/N]: ' "$2"
        IFS= read -r _cf_a || return 1
        case "$_cf_a" in y|Y|yes|YES) return 0 ;; esac
        echo "已取消，什么都没改"
        return 1
    fi
    _cf_now=$(date +%s 2>/dev/null || echo 0)
    _cf_act=; _cf_t=
    read -r _cf_act _cf_t < "$MGR_CONFIRM_FILE" 2>/dev/null || true
    rm -f "$MGR_CONFIRM_FILE" 2>/dev/null
    case "$_cf_t" in ''|*[!0-9]*) _cf_t=0 ;; esac
    if [ "$_cf_act" = "$1" ] && [ $((_cf_now - _cf_t)) -ge 10 ] && [ $((_cf_now - _cf_t)) -le 120 ]; then
        return 0
    fi
    echo "$1 $_cf_now" > "$MGR_CONFIRM_FILE" 2>/dev/null
    say "$2
【需要确认】10 秒后、2 分钟内在 KUAL 里再点一次同一项才会执行；不想做就什么都不用点" "Tap the same item again in 10 s - 2 min to confirm"
    return 1
}

run_t() { # seconds cmd...
    _sec=$1; shift
    if command -v timeout >/dev/null 2>&1; then
        timeout "$_sec" "$@" 2>/dev/null
    else
        "$@" 2>/dev/null
    fi
}

detect_family() {
    if [ -n "${MINI_FAMILY:-}" ]; then echo "$MINI_FAMILY"; return 0; fi
    case "$(uname -r 2>/dev/null)" in
        3.*|4.1.*) echo legacy ;;
        4.9.*)     echo k49 ;;
        5.*|6.*)   echo pw6 ;;
        *)         echo k49 ;;
    esac
}

detect_model() {
    if [ -n "${MINI_MODEL:-}" ]; then echo "$MINI_MODEL"; return 0; fi
    if [ -r "$SYS/model" ]; then
        _m=$(cat "$SYS/model" 2>/dev/null | tr -cd 'a-z0-9_-')
        [ -n "$_m" ] && { echo "$_m"; return 0; }
    fi
    if [ -r "$W/submodel" ]; then
        _m=$(cat "$W/submodel" 2>/dev/null | tr -cd 'a-z0-9_-')
        [ -n "$_m" ] && { echo "$_m"; return 0; }
    fi
    _sn=
    [ -r /proc/usid ] && _sn=$(tr -cd 'A-Za-z0-9' < /proc/usid 2>/dev/null || true)
    [ -z "$_sn" ] && command -v idme >/dev/null 2>&1 && _sn=$(idme -g serial 2>/dev/null | tr -cd 'A-Za-z0-9' || true)
    _u6=$(printf '%s' "$_sn" | cut -c1-6)
    _sn3=$(printf '%s' "$_sn" | cut -c4-6)
    case "$_sn3" in
        33W|33X) echo pw6; return 0 ;;
        5R0|5R1|5R2|5R3|5R4|5R5|65N|65P|65Q) echo pw7; return 0 ;;
        6HQ|6HR|6HN|6HP|5W6|5W5|56T|56S|56U|56V) echo kt7; return 0 ;;
        4PG|4PE|4PL|4F8|4FA|454) echo ks3; return 0 ;;
        4VX|4PF|4PH|4F9|4FB|46P) echo ksc; return 0 ;;
        27J|2BL|263|227|2BM|23L|23M|270) echo ks; return 0 ;;
        3V0|3V1|3X5|3UV|3X4|3X3|41E|410|3XE) echo ks2; return 0 ;;
    esac
    case "$_u6" in
        G000P1|G000S1|G000SA|G000S2) echo oa2; return 0 ;;
        G000PP) echo pw4; return 0 ;;
        G000WL|G000WM|G000WN|G000WP|G000WQ|G0011L) echo ko3; return 0 ;;
        G090G1|G090LK|G090KB) echo pw3; return 0 ;;
        G000K9) echo kt3; return 0 ;;
        G0910L) echo kt4; return 0 ;;
        G0B0GC) echo oa1; return 0 ;;
        B01309) echo kv; return 0 ;;
        B05A22|901700) echo pw2; return 0 ;;
        90C606) echo kt2; return 0 ;;
        G001PX|G001LG) echo pw5; return 0 ;;
        G6G3KM) echo kt6; return 0 ;;
    esac
    _res=$(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null || true)
    _bpp=$(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null || true)
    case "$(uname -r 2>/dev/null)" in
        3.*)
            case "$(cut -c1-3 /proc/board_id 2>/dev/null || true)" in
                027|02A|02E|02F) echo pw2; return 0 ;;
                01A|01B|025|026|047|048) echo kv; return 0 ;;
                051|052|053|054|055|056) echo kt2; return 0 ;;
                091|092|093|094|095|096) echo kt3; return 0 ;;
                067|068|13G) echo pw3; return 0 ;;
                078|079|07F) echo oa1; return 0 ;;
            esac ;;
        4.9.*)
            case "${_res%%,*}" in
                1236|1248) echo pw5; return 0 ;;
                1860|1872|2480) echo ks; return 0 ;;
                1072) case "$(stat -f -c %T /mnt/base-us 2>/dev/null || true)" in vfat|msdos) echo kt5; return 0 ;; *) echo kt6; return 0 ;; esac ;;
            esac ;;
        5.*|6.*)
            [ "$_bpp" = 32 ] && { echo cs; return 0; }
            case "${_res%%,*}" in 1272) echo pw6; return 0 ;; 1072|1088) echo kt7; return 0 ;; *) echo pw7; return 0 ;; esac ;;
    esac
    detect_family
}

masked_serial() {
    _s=
    [ -r /proc/usid ] && _s=$(cat /proc/usid 2>/dev/null | tr -cd 'A-Za-z0-9')
    if [ -z "$_s" ] && command -v idme >/dev/null 2>&1; then
        _s=$(idme -g serial 2>/dev/null | tr -cd 'A-Za-z0-9')
    fi
    if [ "${#_s}" -ge 8 ]; then
        printf '%s****%s' "$(printf '%s' "$_s" | cut -c1-4)" "$(printf '%s' "$_s" | sed 's/.*\(....\)$/\1/')"
    elif [ -n "$_s" ]; then
        printf '****'
    else
        printf 'unknown'
    fi
}

sha256_of() {
    [ -r "$1" ] || { echo missing; return 0; }
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" 2>/dev/null | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'
    else
        echo unavailable
    fi
}

fetch_text() { # primary_url fallback_url
    _u1=$1; _u2=${2:-}
    for _u in "$_u1" "$_u2"; do
        [ -n "$_u" ] || continue
        _out=$(curl -fsSL --connect-timeout 10 --max-time 25 "$_u" 2>/dev/null) && [ -n "$_out" ] && { printf '%s\n' "$_out"; return 0; }
        _out=$(curl -kfsSL --connect-timeout 10 --max-time 25 "$_u" 2>/dev/null) && [ -n "$_out" ] && { printf '%s\n' "$_out"; return 0; }
    done
    return 1
}

json_str() { # json_text key
    printf '%s\n' "$1" | sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -n 1
}

local_build() {
    # $VD/build 才是 Mini 的 build（0.4.x）；version 文件是产品版本，一直是 0.1.0（诊断全报 0.1.0、check-update 永远提示有新版；2026-12-07 审计）
    for _vf in "$VD/build" "$VD/boot/mini-build" "$SYS/version" "$VD/version"; do
        if [ -r "$_vf" ]; then
            _v=$(cat "$_vf" 2>/dev/null | tr -cd '0-9A-Za-z._-')
            [ -n "$_v" ] && { echo "$_v"; return 0; }
        fi
    done
    if [ -r "$VD/boot/veradroid.sh" ]; then
        _v=$(sed -n 's/^MINI_BUILD=\([0-9.]*\).*/\1/p' "$VD/boot/veradroid.sh" 2>/dev/null | head -n 1)
        [ -n "$_v" ] && { echo "$_v"; return 0; }
    fi
    echo "not-installed"
}

effective_cfg() { # key default
    _k=$1; _def=$2; _val=
    for _cf in "$VD/boot/mini-config.conf" "$SYS/settings.conf"; do
        [ -r "$_cf" ] || continue
        _line=$(grep -E "^($_k=|: \"\$\{$_k:=)" "$_cf" 2>/dev/null | tail -n 1 || true)
        case "$_line" in
            "$_k="*) _val=${_line#*=}; _val=$(printf '%s' "$_val" | sed 's/[[:space:]]*#.*$//; s/^"//; s/"$//') ;;
            *":=\"\${$_k:="*) ;;
            ": \"\${$_k:="*) _val=$(printf '%s' "$_line" | sed "s/^: \"\${$_k:=//; s/}\"$//") ;;
        esac
    done
    printf '%s' "${_val:-$_def}"
}

# --- 1. Status ---
cmd_status() {
    _fam=$(detect_family); _mod=$(detect_model); _ver=$(local_build)
    _run="stopped"
    [ -f "$W/pid" ] && kill -0 "$(cat "$W/pid" 2>/dev/null)" 2>/dev/null && _run="running"
    [ -f "$W/frozen" ] && _run="frozen"
    # 回到 Kindle 默认是冻结：Android 和系统盘都还在，插电脑前要先「完全退出」（#462）
    case "$_run" in running|frozen) say "Android 在后台（${_run}），系统盘挂着：插电脑前先点「完全退出 VeraDroid Mini」" \
        "Android is $_run: tap 'Exit VeraDroid Mini completely' before plugging in USB" ;; esac
    _coex="none"
    [ -d "$MAINLINE_VD" ] || [ -f "$BASE_US/veradroid.img" ] && _coex="mainline-present"
    say "VeraDroid Mini 状态 | 机型: $_mod ($_fam) | 版本: $_ver | 容器: $_run | 主线共存: $_coex" \
        "Mini Status | model=$_mod($_fam) ver=$_ver state=$_run coex=$_coex"
}

# --- 完全退出（插电脑前点一下，#462）---
# 装了 VeraDroid-Mini 插件就用它的 stop.sh（拷到 tmpfs 再跑、防连点、Kindle 原生提示能不能插电脑），
# 没装就自己跑 $VD/boot/stop.sh：cd /、带停止原因，最多等 MGR_STOP_WAIT 秒，stop.sh 卡住时 KUAL 界面不一直挂着。
cmd_stop() {
    _ks=${MGR_KUAL_STOP:-/mnt/us/extensions/VeraDroid-Mini/stop.sh}
    if [ -f "$_ks" ]; then
        exec /bin/sh "$_ks"
    fi
    _sp=$(cat "$W/pid" 2>/dev/null)
    if ! { [ -f "$W/frozen" ] || { [ -n "$_sp" ] && kill -0 "$_sp" 2>/dev/null; } || grep -q " $SYS " /proc/mounts 2>/dev/null; }; then
        say "VeraDroid Mini 没有在运行，可以直接插电脑" "VeraDroid Mini is not running: safe to plug in USB"
        return 0
    fi
    [ -f "$VD/boot/stop.sh" ] || { say "没找到 $VD/boot/stop.sh：请重启 Kindle 后再插电脑" "stop.sh missing: reboot before plugging in USB"; return 1; }
    say "正在完全退出 VeraDroid Mini（一般 10~40 秒）..." "Exiting VeraDroid Mini..."
    mkdir -p "$W" 2>/dev/null || true
    # 日志写不了也要照常退出：以前重定向失败时 stop.sh 根本没跑，却照样提示“可以插电脑了”
    _sl=/tmp/veradroid-mini-stop.log; ( : >> "$_sl" ) 2>/dev/null || _sl=/dev/null
    ( cd / && VD_STOP_REASON='mini manager stop' sh "$VD/boot/stop.sh" >>"$_sl" 2>&1 ) </dev/null >/dev/null 2>&1 &
    _st_pid=$!; _st_i=0
    while [ $_st_i -lt "${MGR_STOP_WAIT:-180}" ] && kill -0 "$_st_pid" 2>/dev/null; do sleep 1; _st_i=$((_st_i + 1)); done
    if kill -0 "$_st_pid" 2>/dev/null; then
        say "退出还没做完（已等 ${_st_i} 秒），会在后台接着做；先别插电脑，过一两分钟点「查看状态」" "Still exiting: wait a minute before plugging in USB"
        return 1
    fi
    if grep -q " $SYS " /proc/mounts 2>/dev/null || { [ -n "$_sp" ] && kill -0 "$_sp" 2>/dev/null; }; then
        say "没能完全退出：请重启 Kindle 后再插电脑（经过记在 /tmp/veradroid-mini-stop.log）" "Exit incomplete: reboot before plugging in USB"
        return 1
    fi
    say "已完全退出，可以插电脑了" "VeraDroid Mini exited: safe to plug in USB"
}

# --- 2. Install (retain user data) ---
cmd_install() {
    _fam=$(detect_family); _mod=$(detect_model)
    say "正在检查 VeraDroid Mini 安装环境 ($_mod/$_fam)..." "Checking Mini install env ($_mod/$_fam)..."
    if [ -d "$MAINLINE_VD" ] || [ -f "$BASE_US/veradroid.img" ]; then
        say "提示：检测到完整版 VeraDroid ($MAINLINE_VD)，Mini 与完整版相互独立，请勿同时运行。" \
            "Note: Full VeraDroid detected; do not run simultaneously."
    fi
    # 先下载官网最新的安装器；下载失败才用 Kindle 里留着的（留着的可能是很久以前的旧版：12-13 群反馈每次都从旧版重装）
    _local=
    for _cand in "$VD/bootstrap-mini.sh" "$US_ROOT/documents/bootstrap-mini.sh" "$US_ROOT/bootstrap-mini.sh"; do
        [ -f "$_cand" ] && { _local=$_cand; break; }
    done
    if [ "$DRY_RUN" = 1 ]; then
        echo "[DRY_RUN] install: model=$_mod fam=$_fam bootstrap=download (fallback ${_local:-none})"
        return 0
    fi
    _bs="/tmp/bootstrap-mini.$$.sh"
    if fetch_text "$MINI_BOOTSTRAP_MIRROR" "$MINI_BOOTSTRAP_URL" > "$_bs" && [ -s "$_bs" ] && sh -n "$_bs" 2>/dev/null; then
        chmod +x "$_bs"
    else
        rm -f "$_bs"
        if [ -n "$_local" ]; then
            say "下载最新安装器失败，改用 Kindle 里已有的：$_local" "Download failed; using local $_local"
            _bs=$_local
        else
            say "下载 bootstrap-mini.sh 失败，请检查网络连接。" "Failed to download bootstrap-mini.sh"
            return 1
        fi
    fi
    sh "$_bs"
}

# --- 3. Clean Install ---
cmd_clean_install() {
    confirm_twice clean-install "彻底重装会删掉 Mini 的系统盘（微信读书要重新登录、下载过的书要重新下），再重新安装" || return 0
    say "正在执行 VeraDroid Mini 彻底清理并重新安装..." "Running Mini clean install..."
    if [ "$DRY_RUN" = 1 ]; then
        echo "[DRY_RUN] clean-install: would stop container, unmount loops, remove $SYSTEM_IMG and $VD/boot, then install"
        return 0
    fi
    [ -x "$VD/boot/stop.sh" ] && sh "$VD/boot/stop.sh" >/dev/null 2>&1 || true
    umount -l "$SYS" 2>/dev/null || true
    rm -f "$SYSTEM_IMG" "$VD/veradroid-mini-sys.img" 2>/dev/null || true
    rm -rf "$VD/boot" "$VD/tmp" "$W" 2>/dev/null || true
    cmd_install
}

# --- 4. Check Update (read-only) ---
cmd_check_update() {
    _fam=$(detect_family); _cur=$(local_build)
    _json=$(fetch_text "$MINI_LATEST_MIRROR" "$MINI_LATEST_URL") || {
        say "检查更新失败：无法连接 mini-latest.json（dl.wenjin.jp / veradroid.wenjin.jp）" \
            "Update check failed: cannot reach mini-latest.json"
        return 1
    }
    _rem=$(json_str "$_json" "build")
    _sq_key="sqsh_${_fam}_sha256"
    _rem_sq=$(json_str "$_json" "$_sq_key")
    _rem_boot=$(json_str "$_json" "boot_sha256")
    # 安装器 / OTA 把 system.sqsh 放在系统镜像里（$SYS），不在 $VD（以前看错地方，sqsh 更新检查永远跳过；2026-12-07 审计）
    _loc_sq=$(sha256_of "$SYS/system.sqsh")
    _notes=$(json_str "$_json" "notes")
    _status="已是最新"
    if [ -n "$_rem" ] && [ "$_cur" != "$_rem" ]; then
        _status="发现新版本 ($_cur -> $_rem)"
    elif [ -n "$_rem_sq" ] && [ "$_loc_sq" != "missing" ] && [ "$_loc_sq" != "$_rem_sq" ]; then
        _status="检测到系统镜像更新 (system.sqsh)"
    fi
    printf '=== VeraDroid Mini 更新检查 ===\n'
    printf '本地版本:   %s\n' "$_cur"
    printf '云端版本:   %s\n' "${_rem:-unknown}"
    printf '设备家族:   %s\n' "$_fam"
    printf 'boot SHA:   %s\n' "${_rem_boot:-n/a}"
    printf '本地 sqsh:  %s\n' "$_loc_sq"
    printf '云端 sqsh:  %s\n' "${_rem_sq:-n/a}"
    printf '状态:       %s\n' "$_status"
    [ -n "$_notes" ] && printf '更新说明:   %s\n' "$_notes"
    say "Mini 更新检查：$_status (本地=$_cur / 云端=${_rem:-?})" "Mini check-update: $_cur -> ${_rem:-?}"
    return 0
}

# --- 5. Update (OTA) ---
# 启动包里有书库更新程序（boot/library-update.sh，#571）就交给它：它看运行状态（运行中不更新、正在退出就等）、拿安装锁、
# 更新期间不进屏保、把进度和结果用中文画在屏幕上，没在运行时更新完会卸掉系统盘。
# 以前这里直接调 mini_update_run：common.sh 挂上的系统盘更新完一直挂着（之后插电脑，用户存储卸不下来），屏幕上也不显示结果。
# 老版本没有那个程序时走原来的办法，补上卸系统盘和结果提示。
cmd_update() {
    _lu=${MGR_LIB_UPDATE:-$VD/boot/library-update.sh}
    if [ "$DRY_RUN" = 1 ]; then
        if [ -f "$_lu" ]; then echo "[DRY_RUN] update: would run $_lu"
        else echo "[DRY_RUN] update: would invoke mini_update_run via $MINI_LATEST_MIRROR"; fi
        return 0
    fi
    if [ -f "$_lu" ] && sh -n "$_lu" 2>/dev/null; then
        VD=$VD sh "$_lu" </dev/null
        return $?
    fi
    say "正在检查并执行 VeraDroid Mini 在线更新..." "Running Mini online OTA update..."
    if [ -r "$VD/boot/lib/mini-update.sh" ]; then
        _up=$(cat "$W/pid" 2>/dev/null); _live=
        { [ -n "$_up" ] && kill -0 "$_up" 2>/dev/null; } && _live=1
        grep -q " $SYS " "${MGR_MOUNTS:-/proc/mounts}" 2>/dev/null && _live=1     # 本来就挂着的不动
        _old=$(local_build)
        (
            [ -r "$VD/boot/lib/common.sh" ] && . "$VD/boot/lib/common.sh"
            . "$VD/boot/lib/mini-update.sh"
            mini_update_run; _rc=$?
            [ -n "$_live" ] || { command -v storage_umount >/dev/null 2>&1 && storage_umount >/dev/null 2>&1; }
            exit $_rc
        )
        _rc=$?; _new=$(local_build)
        if [ "$_rc" != 0 ]; then
            say "VeraDroid Mini 在线更新没有成功（现在的版本 $_new），可以稍后再试一次" "Mini update failed (now $_new), try again later"
        elif [ "$_old" != "$_new" ]; then
            say "VeraDroid Mini 更新完成：$_old → $_new" "Mini updated: $_old -> $_new"
        else
            say "VeraDroid Mini 没有更新：已经是最新版本，或另一次更新正在进行（现在的版本 $_new）" "Mini not updated: already up to date or another update is running ($_new)"
        fi
        return $_rc
    fi
    cmd_install
}

# 彻底卸载（#372）：先照常卸载，再把普通卸载特意留下的东西也删掉（backup 里书 / 账号的副本、字体、屏保、logs、state，
# 以及老版本放在根目录的 veradroid-mini-media-keep），之后重新安装就是全新的。
cmd_uninstall_all() {
    confirm_twice uninstall-all "彻底卸载 Mini：连同保留的书、账号、字体、屏保和日志一起删，删了找不回来（Kindle 自己的书不动）" || return 0
    MGR_CONFIRMED=1 MGR_UNINSTALL_ALL=1 cmd_uninstall || return $?
    if [ "$DRY_RUN" = 1 ]; then echo "[DRY_RUN] uninstall-all: also remove $VD entirely, $SYSTEM_IMG and /mnt/base-us/veradroid-mini-media-keep"; return 0; fi
    case "$VD" in */veradroid-mini) ;; *) say "目录 $VD 不像 Mini 的目录，没有删" "Unexpected directory $VD, not removed"; return 1 ;; esac
    rm -rf "$VD" /mnt/base-us/veradroid-mini-media-keep 2>/dev/null || true
    # 普通卸载因为空间不够 / 被占用留下的系统盘镜像（书在里面）也删。还被 loop 占着就先不删：删了空间也要重启才放出来，
    # 界面却会说“全删了”（2026-12-17 审查）
    if [ -f "$SYSTEM_IMG" ] && cat ${MGR_SYSBLOCK:-/sys/block}/loop*/loop/backing_file 2>/dev/null | grep -qF "${SYSTEM_IMG##*/}"; then
        say "${SYSTEM_IMG##*/} 还被占用着，现在删不能放出空间：请重启 Kindle 后再点一次「彻底卸载」" "${SYSTEM_IMG##*/} is still in use: reboot, then run uninstall-all again"
        return 1
    fi
    rm -f "$SYSTEM_IMG" 2>/dev/null || true
    [ -f "$SYSTEM_IMG" ] && say "${SYSTEM_IMG##*/} 删不掉：请重启 Kindle 后再点一次「彻底卸载」" "${SYSTEM_IMG##*/} could not be removed: reboot and try again"
    say "保留的书、账号、字体、屏保和日志也一起删掉了，下次安装就是全新的" "Kept books, account and logs were removed too"
}

# --- 6. Uninstall ---
cmd_uninstall() {
    [ "${MGR_CONFIRMED:-0}" = 1 ] || confirm_twice uninstall "卸载 Mini：微信读书下载的书和账号会留在 veradroid-mini/backup，重新安装时放回去（Kindle 的书不动）" || return 0
    say "正在卸载 VeraDroid Mini 并恢复 Kindle 环境..." "Uninstalling VeraDroid Mini..."
    if [ "$DRY_RUN" = 1 ]; then
        echo "[DRY_RUN] uninstall: stop container, release loops/mounts, reset preventScreenSaver=0, clear wifi.sleepoff/useroff, remove $SYSTEM_IMG, $VD, $SYS, $US_ROOT/documents/VeraDroid-Mini.sh, KUAL entries"
        return 0
    fi
    if [ -f "$VD/boot/uninstall.sh" ]; then
        # 卸载器会删掉 $VD（连同它自己）：先拷到 /tmp 再跑（同 KUAL / 书库的卸载入口）
        cp -f "$VD/boot/uninstall.sh" /tmp/vd-mini-uninstall.$$.sh 2>/dev/null || true
        ( cd / && VD_UN_HOME=0 sh /tmp/vd-mini-uninstall.$$.sh </dev/null ); _un_rc=$?
        rm -f /tmp/vd-mini-uninstall.$$.sh
        # 以卸载器退出码为准。退出码 0 而系统盘镜像还在，是它故意留的（空间不够把书拷出来 / 镜像还被占着）：
        # 以前这里也报“没做完、再点一次”，第二次 boot/ 已经没了，走下面的旧方式把镜像连书一起删掉（2026-12-17 审查）
        if [ "$_un_rc" != 0 ] || [ -d "$VD/boot" ]; then
            say "卸载没有做完（退出码 $_un_rc，原因见 veradroid-mini/logs/uninstall.log）：重启 Kindle 后再点一次；还不行请点「上传诊断日志」" \
                "Uninstall incomplete (rc $_un_rc): reboot and try again"
            return 1
        fi
        [ -f "$SYSTEM_IMG" ] && [ "${MGR_UNINSTALL_ALL:-0}" != 1 ] && say "系统已删除，但 ${SYSTEM_IMG##*/} 留着（空间不够时书和账号在里面，或者它还被占用）：重新安装会接着用；不要了就重启后点「彻底卸载」" \
            "Uninstalled; ${SYSTEM_IMG##*/} kept (books inside or still in use)"
    else
        [ -x "$VD/boot/stop.sh" ] && sh "$VD/boot/stop.sh" >/dev/null 2>&1 || true
        for _mp in "$SYS/data/media/0/Fonts" "$SYS/system" "$SYS"; do
            umount -l "$_mp" 2>/dev/null || true
        done
        rm -f "$W/wifi.sleepoff" "$W/wifi.useroff" "$W/wifi.idleoff" 2>/dev/null || true
        command -v lipc-set-prop >/dev/null 2>&1 && {
            run_t 5 lipc-set-prop -i com.lab126.powerd preventScreenSaver 0 || true
        }
        # 没有卸载器时：镜像（上次空间不够留下的书可能在里面）和 backup/（上次卸载留的书和账号）普通卸载不删，彻底卸载才删
        if [ "${MGR_UNINSTALL_ALL:-0}" = 1 ]; then
            rm -f "$SYSTEM_IMG" 2>/dev/null || true
            rm -rf "$VD" 2>/dev/null || true
        else
            [ -f "$SYSTEM_IMG" ] && say "${SYSTEM_IMG##*/} 没有删（里面可能有书和账号）；不要了请点「彻底卸载」" "${SYSTEM_IMG##*/} kept (may hold books)"
            for _x in "$VD"/* "$VD"/.[!.]*; do
                [ -e "$_x" ] || continue
                case "${_x##*/}" in backup) continue ;; esac
                rm -rf "$_x" 2>/dev/null || true
            done
            rmdir "$VD" 2>/dev/null || true
        fi
        rm -f "$US_ROOT/documents/VeraDroid-Mini.sh" "$US_ROOT/documents/VeraDroid-Mini-Update.sh" "$US_ROOT/documents/VeraDroid-Mini-Install.sh" 2>/dev/null || true
        rm -rf "$SYS" "$W" "$US_ROOT/extensions/VeraDroid-Mini" "$US_ROOT/extensions/veradroid-mini-manager" 2>/dev/null || true
    fi
    # 不管走哪条卸载路径：把旧版本留下的 wifid enable=0 交还 Kindle（否则卸载后原系统 Wi-Fi 仍打不开）
    if command -v lipc-set-prop >/dev/null 2>&1 && [ "$(run_t 4 lipc-get-prop com.lab126.wifid enable | tr -d ' \r\n')" = 0 ]; then
        run_t 5 lipc-set-prop -i com.lab126.wifid enable 1 || true
        say "已恢复 Kindle 原系统 Wi-Fi（wifid enable=1）。" "Restored Kindle Wi-Fi (wifid enable=1)."
    fi
    say "VeraDroid Mini 已卸载完成。" "VeraDroid Mini uninstalled."
}

# --- 7. Diagnose (ULTRA-DETAILED) ---
cmd_diagnose() {
    _fam=$(detect_family); _mod=$(detect_model); _ver=$(local_build)
    _ok=0; _warn=0; _fail=0
    _rpt="$DIAG_REPORT"
    mkdir -p "$(dirname "$_rpt")" 2>/dev/null || true
    {
        echo "========================================================"
        echo "  VeraDroid Mini 深度诊断报告 (Ultra-Detailed Diagnose)"
        echo "========================================================"
        echo "生成时间: $(date '+%Y-%m-%d %H:%M:%S %z' 2>/dev/null || date)"
        echo ""
        echo "[1] 设备与内核"
        echo "  机型 / 家族: $_mod / $_fam"
        echo "  序列号(脱敏): $(masked_serial)"
        echo "  固件版本: $(cat /etc/prettyversion.txt 2>/dev/null | head -n 1 || echo unknown)"
        echo "  内核: $(uname -r -v 2>/dev/null || uname -a)"
        echo "  CPU 核心数: $(grep -c '^processor' /proc/cpuinfo 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo unknown)"
        if [ -r /proc/meminfo ]; then
            awk '/^(MemTotal|MemAvailable|SwapTotal|SwapFree):/{printf "  %s %s %s\n",$1,$2,$3}' /proc/meminfo 2>/dev/null
        fi
        # 老内核（3.0 / 3.10 / 4.1）的模块只提供 vndbinder（Kindle 自己不用 binder），只看 /dev/binder 会把好好的模块报成 missing（#815）
        _binder=
        grep -qw vndbinder /proc/misc 2>/dev/null && _binder="vndbinder"
        grep -qw binder /proc/filesystems 2>/dev/null && _binder="${_binder:+$_binder+}binderfs"
        [ -z "$_binder" ] && [ -e /dev/binder ] && _binder="dev-binder-only"
        [ -n "$_binder" ] || _binder="missing"
        grep -q "^binder " /proc/modules 2>/dev/null && _binder="$_binder(module-loaded, refcnt $(cat /sys/module/binder/refcnt 2>/dev/null))"
        echo "  Binder 状态: $_binder"

        echo ""
        echo "[2] 安装与主线共存检查"
        echo "  Mini 版本: $_ver"
        echo "  VD 目录: $VD ($([ -d "$VD" ] && echo exists || echo missing))"
        echo "  系统镜像: $SYSTEM_IMG ($([ -f "$SYSTEM_IMG" ] && ls -lh "$SYSTEM_IMG" 2>/dev/null | awk '{print $5}' || echo missing))"
        if [ -d "$MAINLINE_VD" ] || [ -f "$BASE_US/veradroid.img" ]; then
            echo "  [WARN] 检测到主线 VeraDroid 共存 ($MAINLINE_VD)"
        else
            echo "  [OK] 无主线共存冲突"
        fi
        _free_mb=$(df -Pm "$BASE_US" 2>/dev/null | awk 'NR==2{print $4; exit}')
        echo "  $BASE_US 剩余: ${_free_mb:-?} MB（首次安装需 >= 930 MB，建议 1800 MB 以上）"
        if [ ! -f "$SYSTEM_IMG" ] && [ "${_free_mb:-0}" -gt 0 ] 2>/dev/null && [ "${_free_mb:-0}" -lt 930 ] 2>/dev/null; then
            echo "  [FAIL] 剩余空间不足 930 MB，安装器会拒绝安装：请先删书或旧安装包"
        fi
        if [ -r "$VD/logs/install.log" ]; then
            echo "  安装日志 install.log 最后 15 行:"
            tail -n 15 "$VD/logs/install.log" 2>/dev/null | sed 's/^/    /'
        elif [ ! -f "$SYSTEM_IMG" ]; then
            echo "  [INFO] 没有 install.log：安装器可能从未运行（KUAL 菜单未触发或下载安装器失败）"
        fi

        echo ""
        echo "[3] system.sqsh 压缩与块大小检查"
        _sq="$SYS/system.sqsh"
        if [ -f "$_sq" ]; then
            _sq_sz=$(wc -c < "$_sq" 2>/dev/null | tr -d ' ')
            _sq_mg=$(dd if="$_sq" bs=1 count=4 2>/dev/null | tr -cd 'A-Za-z0-9')
            echo "  路径: $_sq (${_sq_sz} B, magic=${_sq_mg:-?}, sha256=$(sha256_of "$_sq"))"
            if command -v unsquashfs >/dev/null 2>&1; then
                unsquashfs -s "$_sq" 2>/dev/null | grep -iE 'Compression|Block size|Filesystem' | sed 's/^/  /' || true
            fi
        else
            if grep -q " $SYS " /proc/mounts 2>/dev/null; then echo "  [WARN] $_sq 不存在（系统镜像已挂载）"
            else echo "  [INFO] 系统镜像未挂载（Mini 没在运行），跳过 system.sqsh 检查"; fi
        fi

        echo ""
        echo "[4] 核心二进制校验与实时进程"
        for _b in vdd vdminipanel veradroid-epd veradroid-input slirp4netns fbink; do
            echo "  $_b: $(sha256_of "$VD/bin/$_b")"
        done
        echo "  实时进程:"
        ps 2>/dev/null | grep -E 'vdd|vdmemd|vdminipanel|veradroid-epd|veradroid-input|slirp4netns' | grep -v grep | sed 's/^/    /' || true

        echo ""
        echo "[5] 生效配置不变量"
        _single=$(effective_cfg SINGLE_APP com.tencent.weread.eink)
        echo "  SINGLE_APP=$_single"
        echo "  VDMEMD=$(effective_cfg VDMEMD 0)"
        echo "  KFB_SMOOTH=$(effective_cfg KFB_SMOOTH 2)"
        echo "  KFB_MODE=$(effective_cfg KFB_MODE 0)"
        echo "  KFB_ONEPAGE=$(effective_cfg KFB_ONEPAGE auto)"
        echo "  KFB_RGB565=$(effective_cfg KFB_RGB565 auto)"
        echo "  KFB_HZ=$(effective_cfg KFB_HZ auto)"
        echo "  SLEEP_WIFI_OFF=$(effective_cfg SLEEP_WIFI_OFF 0)"
        echo "  CACHE_DEDUP_S=$(effective_cfg CACHE_DEDUP_S 3)"

        echo ""
        echo "[6] 挂载、磁盘与 Loop 状态"
        df -h "$US_ROOT" "$BASE_US" "$SYS" 2>/dev/null | sed 's/^/  /' || df -h 2>/dev/null | head -n 8 | sed 's/^/  /'
        df -i "$SYS" 2>/dev/null | sed 's/^/  /' || true
        command -v losetup >/dev/null 2>&1 && losetup -a 2>/dev/null | sed 's/^/  /' || true

        echo ""
        echo "[7] 网络、DNS、镜像延迟与时区"
        if command -v lipc-get-prop >/dev/null 2>&1; then
            echo "  wifid enable: $(run_t 4 lipc-get-prop com.lab126.wifid enable || echo err)"
            echo "  cmState: $(run_t 4 lipc-get-prop -s com.lab126.wifid cmState || echo err)"
        fi
        [ -f "$W/wifi.sleepoff" ] && echo "  [WARN] 残留 $W/wifi.sleepoff"
        [ -f "$W/wifi.useroff" ] && echo "  [INFO] 存在 $W/wifi.useroff"
        echo "  时区: $(date +%Z%z 2>/dev/null) / $(tail -n 1 /var/local/system/tz 2>/dev/null | LC_ALL=C tr -cd 'A-Za-z0-9+:/_<>,.-' | cut -c1-40)"   # 选过时区后是二进制文件，只有最后一行是文字
        if [ "${DIAG_SKIP_NET:-0}" != 1 ] && command -v curl >/dev/null 2>&1; then
            for _h in https://veradroid.wenjin.jp/static/mini-latest.json https://veradroid.wenjin.jp/status; do
                _lat=$(curl -o /dev/null -sS -w 'http=%{http_code} total=%{time_total}s' --connect-timeout 5 --max-time 8 "$_h" 2>/dev/null || echo "unreachable")
                echo "  探测 $_h -> $_lat"
            done
        fi

        echo ""
        echo "[8] 电源、休眠与唤醒源"
        if command -v lipc-get-prop >/dev/null 2>&1; then
            echo "  battLevel=$(run_t 4 lipc-get-prop com.lab126.powerd battLevel || echo ?) isCharging=$(run_t 4 lipc-get-prop com.lab126.powerd isCharging || echo ?) preventScreenSaver=$(run_t 4 lipc-get-prop com.lab126.powerd preventScreenSaver || echo ?)"
        fi
        command -v powerd_test >/dev/null 2>&1 && run_t 4 powerd_test -s | head -n 20 | sed 's/^/  /' || true
        if [ -r /sys/kernel/debug/wakeup_sources ]; then
            echo "  Active wakeup_sources:"
            awk 'NR==1 || $6+0 > 0' /sys/kernel/debug/wakeup_sources 2>/dev/null | head -n 15 | sed 's/^/    /'
        elif [ -r /proc/wakelocks ]; then
            echo "  Active wakelocks:"
            awk 'NR==1 || $7+0 > 0' /proc/wakelocks 2>/dev/null | head -n 15 | sed 's/^/    /'
        fi

        echo ""
        echo "[9] 单应用 AOT 与 WeRead 目录权限"
        # Mini 没在跑时系统盘没挂上，$SYS/data/app 不存在：那时看不到 odex，不能报 missing（反馈 #118 就是这样误报的）
        if [ -d "$SYS/data/app" ]; then
            _odex=$(ls -lh "$SYS/data/app/${_single}"*/oat/arm/base.odex 2>/dev/null | head -n 1 || true)
            echo "  ${_single} base.odex: ${_odex:-missing}"
        else
            echo "  ${_single} base.odex: 无法检查（Mini 没在运行，系统盘未挂载；请先启动 Mini 再生成报告）"
        fi
        for _pkg in "$_single" com.tencent.weread.eink com.tencent.weread; do
            _fdir="$SYS/data/data/$_pkg/files"
            if [ -d "$_fdir" ]; then
                echo "  $_fdir: $(ls -ld "$_fdir" 2>/dev/null)"
            fi
        done

        echo ""
        echo "[10] 近期异常统计 (OOM / ANR / FATAL / EROFS)"
        _vlog="$VD/logs/veradroid.log"
        [ -f "$_vlog" ] || _vlog="$SYS/veradroid.log"
        [ -f "$_vlog" ] || _vlog="$VD/logs/veradroid-last.log"     # Mini 已退出：停止时留下的那份
        if [ -r "$_vlog" ]; then
            echo "  veradroid.log: OOM=$(grep -ciE 'out of memory|oom' "$_vlog" 2>/dev/null || true) ANR=$(grep -ci 'ANR' "$_vlog" 2>/dev/null || true) FATAL=$(grep -ci 'FATAL' "$_vlog" 2>/dev/null || true) EROFS=$(grep -ci 'read-only file system|EROFS' "$_vlog" 2>/dev/null || true)"
            # 反复安装 / 预编译、闪退看这几行就知道停在哪一步（#745）
            grep -aE 'compile: |aot: |after_boot: (preinstall|install)|rescan_apks|single app|started|restart|died|killed' "$_vlog" 2>/dev/null | tail -n 40 | cut -c1-200 | sed 's/^/    /'
        else
            echo "  veradroid.log: 未找到"
        fi
        if command -v dmesg >/dev/null 2>&1; then
            echo "  dmesg errors: $(dmesg 2>/dev/null | grep -ciE 'oom|panic|oops|ext4-fs error|squashfs error|i/o error' || echo 0)"
        fi
    } > "$_rpt"

    _warns=$(grep -c '\[WARN\]' "$_rpt" 2>/dev/null || true); _warns=${_warns:-0}
    _fails=$(grep -c '\[FAIL\]' "$_rpt" 2>/dev/null || true); _fails=${_fails:-0}
    if [ "$_fails" -gt 0 ]; then _lvl="RED(异常)"; elif [ "$_warns" -gt 0 ]; then _lvl="YELLOW(告警:$_warns)"; else _lvl="GREEN(正常)"; fi
    say "Mini 诊断完成 [$_lvl] | 报告已保存: $_rpt" "Mini Diagnose [$_lvl] saved to $_rpt"
    return 0
}

# --- 8. Upload Log (Privacy-Safe) ---
cmd_upload_log() {
    cmd_diagnose || true
    _tmp="/tmp/vd-mini-upload.$$"
    _tgz="/tmp/vd-mini-diag.$$.tgz"
    rm -rf "$_tmp" "$_tgz"
    mkdir -p "$_tmp"
    cp -f "$DIAG_REPORT" "$_tmp/mini-diag-report.txt" 2>/dev/null || true
    [ -r "$VD/logs/install.log" ] && tail -c 262144 "$VD/logs/install.log" > "$_tmp/install.log" 2>/dev/null || true
    # KUAL 插件 / 管理器每点一次的记录（#411）
    for _kl in "$US_ROOT/veradroid-mini-kual.log" /tmp/veradroid-mini-kual.log; do [ -r "$_kl" ] && tail -c 32768 "$_kl" >> "$_tmp/kual.log" 2>/dev/null || true; done
    df -Pm > "$_tmp/df-m.txt" 2>/dev/null || true
    for _lf in "$VD/logs/veradroid.log" "$VD/logs/veradroid.log.1" "$VD/logs/veradroid.log.prev" "$SYS/veradroid.log" "$VD/logs/veradroid-last.log" "$W/epd.log" "$W/input.log"; do
        [ -f "$_lf" ] && cp -f "$_lf" "$_tmp/$(basename "$_lf")" 2>/dev/null || true
    done
    # Strictly privacy-safe configs only (NO books, NO Wi-Fi PSKs, NO WeRead cookies/accounts)
    for _cf in "$VD/boot/mini-config.conf" "$SYS/settings.conf" "$SYS/settings.app" "$SYS/data/system/packages.list"; do
        [ -f "$_cf" ] && cp -f "$_cf" "$_tmp/$(basename "$_cf")" 2>/dev/null || true
    done
    ps > "$_tmp/ps.txt" 2>/dev/null || true
    free > "$_tmp/free.txt" 2>/dev/null || true
    df -h > "$_tmp/df.txt" 2>/dev/null || true
    mount > "$_tmp/mount.txt" 2>/dev/null || true
    dmesg > "$_tmp/dmesg.txt" 2>/dev/null || true
    command -v powerd_test >/dev/null 2>&1 && run_t 4 powerd_test -s > "$_tmp/powerd.txt" || true
    cat /sys/kernel/debug/wakeup_sources > "$_tmp/wakeup_sources.txt" 2>/dev/null || cat /proc/wakelocks > "$_tmp/wakeup_sources.txt" 2>/dev/null || true

    tar -czf "$_tgz" -C "$_tmp" . 2>/dev/null || { rm -rf "$_tmp" "$_tgz"; say "打包诊断日志失败" "Diag tar failed"; return 1; }
    if [ "$DRY_RUN" = 1 ]; then
        echo "[DRY_RUN] upload-log: archive=$_tgz ($(wc -c < "$_tgz" | tr -d ' ') B) -> $DIAG_URL"
        rm -rf "$_tmp" "$_tgz"
        return 0
    fi
    _id=$(cat "$SYS/device-id" 2>/dev/null | tr -cd '0-9A-Za-z' | cut -c1-40)
    [ -n "$_id" ] || _id=$(masked_serial | tr -cd '0-9A-Za-z')
    _id=$(vd_diag_anon_id "$_id")
    _mod="mini-$(detect_model)"
    _ver=$(local_build)
    _r=$(curl -sS --connect-timeout 20 --max-time 120 -H "Expect:" \
        -F "device_id=$_id" -F "model=$_mod" -F "version=$_ver" -F "file=@$_tgz" \
        "$DIAG_URL" 2>&1) || \
    _r=$(curl -k -sS --connect-timeout 20 --max-time 120 -H "Expect:" \
        -F "device_id=$_id" -F "model=$_mod" -F "version=$_ver" -F "file=@$_tgz" \
        "$DIAG_URL" 2>&1)
    _file=$(printf '%s' "$_r" | sed -n 's/.*"file"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9._-]\{1,80\}\)".*/\1/p' | head -n 1)
    rm -rf "$_tmp" "$_tgz"
    if [ -n "$_file" ]; then
        say "诊断日志上传成功！诊断编号: $_file" "Diag uploaded OK! ID: $_file"
        return 0
    fi
    say "诊断日志上传失败: $(printf '%s' "$_r" | tr '\n' ' ' | cut -c1-100)
先确认 Wi-Fi 连着再点一次；还不行：用 USB 把 Kindle 根目录的 veradroid-mini-diag-report.txt 发给我们" "Diag upload failed: check Wi-Fi; or send veradroid-mini-diag-report.txt via USB"
    return 1
}

# --- 9. Optimize (One-Click Repair & Tune) ---
cmd_optimize() {
    _fixed=0
    say "正在执行 VeraDroid Mini 一键优化与修复..." "Running Mini optimize & repair..."

    # 1. WeRead / SINGLE_APP files dir ownership & permissions fix
    _single=$(effective_cfg SINGLE_APP com.tencent.weread.eink)
    for _pkg in "$_single" com.tencent.weread.eink com.tencent.weread; do
        _pdir="$SYS/data/data/$_pkg"
        [ -d "$_pdir" ] || continue
        _fdir="$_pdir/files"
        if [ "$DRY_RUN" = 1 ]; then
            echo "[DRY_RUN] optimize: check/fix $_fdir ownership & perms"
        else
            mkdir -p "$_fdir" 2>/dev/null || true
            chmod 700 "$_fdir" 2>/dev/null || true
            if [ -r "$SYS/data/system/packages.list" ]; then
                _uid=$(awk -v p="$_pkg" '$1==p{print $2; exit}' "$SYS/data/system/packages.list" 2>/dev/null)
                case "$_uid" in ''|*[!0-9]*) ;; *) chown "$_uid:$_uid" "$_fdir" 2>/dev/null || true ;; esac
            fi
        fi
        _fixed=$((_fixed + 1))
    done

    # 2. Clean stale vmdl*.tmp & OTA/Android temp staging files
    if [ -d "$SYS/data/app" ]; then
        for _vtmp in "$SYS/data/app"/vmdl*.tmp; do
            [ -e "$_vtmp" ] || continue
            if [ "$DRY_RUN" = 1 ]; then echo "[DRY_RUN] optimize: rm -rf $_vtmp"
            else rm -rf "$_vtmp" 2>/dev/null || true; fi
            _fixed=$((_fixed + 1))
        done
    fi
    # 安装 / 更新进行中（安装器持有 state/install.lock）时不碰 $VD/tmp：里面是正在下载的包和安装失败时留下的配置备份（2026-12-07 审计）
    _otmp_vd="$VD/tmp"/*
    { [ -d "$VD/state/install.lock" ] || ps w 2>/dev/null | grep -q "[b]ootstrap-mini\|[m]ini-update\|[V]eraDroid-Mini-Install"; } && _otmp_vd=
    for _otmp in "$SYS/data/local/tmp"/*.apk "$SYS/data/local/tmp"/*.tar.gz "$SYS/data/local/tmp"/aot-*.tar.gz "$VD/state"/ota-*.tar.gz $_otmp_vd; do
        [ -e "$_otmp" ] || continue
        if [ "$DRY_RUN" = 1 ]; then echo "[DRY_RUN] optimize: rm -rf $_otmp"
        else rm -rf "$_otmp" 2>/dev/null || true; fi
        _fixed=$((_fixed + 1))
    done

    # 3. Clear stuck wifi.sleepoff / wifi.useroff
    for _wf in "$W/wifi.sleepoff" "$W/wifi.useroff" "$W/wifi.idleoff"; do
        if [ -f "$_wf" ]; then
            if [ "$DRY_RUN" = 1 ]; then echo "[DRY_RUN] optimize: rm -f $_wf"
            else rm -f "$_wf" 2>/dev/null || true; fi
            _fixed=$((_fixed + 1))
        fi
    done

    # 3b. Kindle 原系统 Wi-Fi 被旧版本停用（wifid enable=0，重启也不恢复）：交还
    if command -v lipc-get-prop >/dev/null 2>&1 && [ "$(run_t 4 lipc-get-prop com.lab126.wifid enable | tr -d ' \r\n')" = 0 ]; then
        if [ "$DRY_RUN" = 1 ]; then echo "[DRY_RUN] optimize: lipc-set-prop com.lab126.wifid enable 1"
        else run_t 5 lipc-set-prop -i com.lab126.wifid enable 1 || true; say "已恢复 Kindle 原系统 Wi-Fi。" "Restored Kindle Wi-Fi."; fi
        _fixed=$((_fixed + 1))
    fi

    # 4. Reset preventScreenSaver=0
    if command -v lipc-set-prop >/dev/null 2>&1; then
        if [ "$DRY_RUN" = 1 ]; then echo "[DRY_RUN] optimize: lipc-set-prop preventScreenSaver 0"
        else run_t 5 lipc-set-prop -i com.lab126.powerd preventScreenSaver 0 || true; fi
        _fixed=$((_fixed + 1))
    fi

    # 5. Sync shared /mnt/base-us/fonts -> $SYS/data/media/0/Fonts
    if [ -d "$BASE_US/fonts" ] && [ -d "$SYS/data/media/0" ]; then
        if [ "$DRY_RUN" = 1 ]; then
            echo "[DRY_RUN] optimize: sync $BASE_US/fonts -> $SYS/data/media/0/Fonts"
        else
            mkdir -p "$SYS/data/media/0/Fonts" 2>/dev/null || true
            cp -rn "$BASE_US/fonts/"* "$SYS/data/media/0/Fonts/" 2>/dev/null || true
        fi
        _fixed=$((_fixed + 1))
    fi

    # 6. Cloud AOT auto-fetch for SINGLE_APP (if slim.sh provides aot_fetch_pkg)
    if [ -r "$VD/boot/lib/slim.sh" ] && grep -q 'aot_fetch_pkg' "$VD/boot/lib/slim.sh" 2>/dev/null; then
        if [ "$DRY_RUN" = 1 ]; then
            echo "[DRY_RUN] optimize: aot_fetch_pkg $_single"
        else
            ( . "$VD/boot/lib/slim.sh" 2>/dev/null && type aot_fetch_pkg >/dev/null 2>&1 && aot_fetch_pkg "$_single" ) || true
        fi
        _fixed=$((_fixed + 1))
    fi

    # 7. Clean colliding VeraDroid-WeRead.sh shortcut if Mini is active
    # 只删 Mini 自己的那份（和 VeraDroid-Mini-Uninstall.sh 一样看内容）：完整版也有同名入口，以前一律删（2026-12-07 审计）
    if [ -f "$US_ROOT/documents/VeraDroid-WeRead.sh" ] && [ -f "$US_ROOT/documents/VeraDroid-Mini.sh" ] \
       && grep -q "/mnt/base-us/veradroid-mini/" "$US_ROOT/documents/VeraDroid-WeRead.sh" 2>/dev/null; then
        if [ "$DRY_RUN" = 1 ]; then echo "[DRY_RUN] optimize: warn/clean colliding VeraDroid-WeRead.sh"
        else rm -f "$US_ROOT/documents/VeraDroid-WeRead.sh" 2>/dev/null || true; fi
        _fixed=$((_fixed + 1))
    fi

    say "Mini 一键优化完成 (已处理 ${_fixed} 项)" "Mini optimize done ($_fixed items)"
    return 0
}

show_help() {
    cat <<'EOF'
VeraDroid Mini 统一管理工具 (veradroid-mini-manager.sh)
用法: veradroid-mini-manager.sh [选项]
  --status         查看当前状态与版本
  --install        安装或修复安装（保留用户数据与设置）
  --clean-install  彻底清理后重新安装
  --check-update   只读检查在线更新（mini-latest.json）
  --update         在线 OTA 更新（dl.wenjin.jp 镜像优先）
  --uninstall      卸载并恢复 Kindle 原生环境（书和账号留在 backup）
  --uninstall-all  彻底卸载（书、账号、设置全删）
  --yes, -y        跳过“点两次”确认
  --diagnose       深度诊断并生成 /mnt/us/veradroid-mini-diag-report.txt
  --upload-log     隐私安全打包上传诊断日志并显示诊断编号
  --stop           完全退出 Android、卸下系统盘（插电脑前点一下）
  --optimize       一键修复权限/清理临时文件/重置Wi-Fi与屏保/同步字体/拉取云端AOT
  --help           显示本帮助
无参数在终端运行时进入交互菜单。
EOF
}

interactive_menu() {
    while :; do
        printf '\n=== VeraDroid Mini 管理菜单 ===\n'
        printf '1. 查看状态 (--status)\n'
        printf '2. 安装 / 保留数据重装 (--install)\n'
        printf '3. 彻底重装 (--clean-install)\n'
        printf '4. 检查更新 (--check-update)\n'
        printf '5. 在线更新 (--update)\n'
        printf '6. 深度诊断 (--diagnose)\n'
        printf '7. 上传诊断日志 (--upload-log)\n'
        printf '8. 一键优化与修复 (--optimize)\n'
        printf '9. 卸载，书和账号保留 (--uninstall)\n'
        printf 'a. 彻底卸载，全删 (--uninstall-all)\n'
        printf 's. 完全退出，插电脑前用 (--stop)\n'
        printf '0. 退出\n'
        printf '请选择 [0-9]: '
        read -r _ch || break
        case "$_ch" in
            1) cmd_status ;;
            2) cmd_install ;;
            3) cmd_clean_install ;;
            4) cmd_check_update ;;
            5) cmd_update ;;
            6) cmd_diagnose ;;
            7) cmd_upload_log ;;
            8) cmd_optimize ;;
            9) cmd_uninstall ;;
            a|A) cmd_uninstall_all ;;
            s|S) cmd_stop ;;
            0|q|Q) break ;;
            *) printf '无效选项: %s\n' "$_ch" ;;
        esac
    done
}

# --yes / -y 可以放在任何位置
_mgr_act=
for _a in "$@"; do
    case "$_a" in --yes|-y) MGR_YES=1 ;; *) [ -z "$_mgr_act" ] && _mgr_act=$_a ;; esac
done
set -- ${_mgr_act:+"$_mgr_act"}
case "${1:-}" in
    --status)        cmd_status ;;
    --install)       cmd_install ;;
    --clean-install) cmd_clean_install ;;
    --check-update)  cmd_check_update ;;
    --update)        cmd_update ;;
    --uninstall)     cmd_uninstall ;;
    --uninstall-all) cmd_uninstall_all ;;
    --diagnose)      cmd_diagnose ;;
    --upload-log)    cmd_upload_log ;;
    --optimize)      cmd_optimize ;;
    --stop)          cmd_stop ;;
    --help|-h)       show_help ;;
    "")
        if [ -t 0 ]; then interactive_menu; else cmd_status; fi ;;
    *)
        printf '未知参数: %s\n' "$1" >&2
        show_help >&2
        exit 2 ;;
esac
