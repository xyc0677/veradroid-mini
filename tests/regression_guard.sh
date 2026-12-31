#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Cross-repo regression guard for VeraDroid Mini (veradroid-mini).
# Exits 0 only when every syntax, ARMv7 IDIV_COUNT=0, and fix-invariant check passes.
set -eu

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
PASS=0
FAIL=0

ok()   { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  [FAIL] %s\n' "$1" >&2; }

echo "=== VeraDroid Mini Regression Guard ($REPO_DIR) ==="

# 1. POSIX / BusyBox sh -n syntax check on every .sh under host/ (and installer/builder)
echo "--- 1. Shell syntax (sh -n) ---"
SH_TOTAL=0
SH_BAD=0
cd "$REPO_DIR"
_list=$(mktemp /tmp/rg-mini.XXXXXX)
trap 'rm -f "$_list"' EXIT
find host installer builder -type f -name '*.sh' 2>/dev/null | sort > "$_list"
while IFS= read -r f; do
    [ -n "$f" ] || continue
    SH_TOTAL=$((SH_TOTAL + 1))
    if ! sh -n "$f" 2>/dev/null; then
        fail "sh -n failed: $f"
        SH_BAD=$((SH_BAD + 1))
    fi
done < "$_list"
if [ "$SH_TOTAL" -gt 0 ] && [ "$SH_BAD" -eq 0 ]; then
    ok "sh -n passed on all $SH_TOTAL shell scripts under host/, installer/, builder/"
elif [ "$SH_TOTAL" -eq 0 ]; then
    fail "no .sh files found"
fi

# 2. ARMv7 IDIV_COUNT=0 check on all native binaries
echo "--- 2. ARMv7 no-IDIV (sdiv/udiv == 0) ---"
OBJDUMP=""
for cand in arm-linux-gnueabihf-objdump llvm-objdump /opt/homebrew/opt/llvm/bin/llvm-objdump objdump; do
    if command -v "$cand" >/dev/null 2>&1; then
        OBJDUMP=$cand
        break
    fi
done
if [ -z "$OBJDUMP" ]; then
    fail "no objdump tool found (need arm-linux-gnueabihf-objdump, llvm-objdump, or objdump)"
else
    BIN_TOTAL=0
    find host -type f \( \
        -name 'veradroid-epd' -o -name 'veradroid-input' -o -name 'vdd' \
        -o -name 'vdminipanel' -o -name 'libvdshim.so' -o -name 'hwcomposer.kindle.so' -o -name 'vdpatch' \
    \) 2>/dev/null | sort > "$_list"
    while IFS= read -r b; do
        [ -n "$b" ] || continue
        BIN_TOTAL=$((BIN_TOTAL + 1))
        # 去掉符号的 Thumb-2 程序，GNU objdump 会按 ARM 硬解码，常量偶尔像除法指令（误报）：入口是奇数地址就按 Thumb 解码
        thumb=; case "$OBJDUMP" in *llvm*) ;; *) [ "$(od -An -tu1 -j24 -N1 "$b" | awk '{print $1 % 2}')" = 1 ] && thumb="-M force-thumb" ;; esac
        idiv=$("$OBJDUMP" -d $thumb "$b" 2>/dev/null | grep -cE '[[:space:]](sdiv|udiv)[[:space:]]' || true)
        if [ "${idiv:-0}" = "0" ]; then
            ok "IDIV_COUNT=0: $b"
        else
            fail "IDIV_COUNT=$idiv (must be 0): $b"
        fi
    done < "$_list"
    [ "$BIN_TOTAL" -gt 0 ] || fail "no ARMv7 native binaries found under host/"
fi

# 3. Config & Fix Invariants
echo "--- 3. Config & Fix Invariants ---"

CT="$REPO_DIR/host/boot/lib/container.sh"
if grep -q -- '--anim-mode \${KFB_ANIM_MODE:-0}' "$CT" && ! grep -q -- '--anim-mode \${KFB_ANIM_MODE:-1}' "$CT"; then
    ok "container.sh uses --anim-mode \${KFB_ANIM_MODE:-0}"
else
    fail "container.sh missing --anim-mode \${KFB_ANIM_MODE:-0} or regressed to :-1"
fi

CMDF="$REPO_DIR/host/boot/lib/cmd.sh"
if grep -q 'app_files_dir_fix' "$CMDF"; then
    ok "cmd.sh contains app_files_dir_fix"
else
    fail "cmd.sh missing app_files_dir_fix"
fi

SLP="$REPO_DIR/host/boot/lib/sleep.sh"
if grep -q '\[ "\${SLEEP_WIFI_OFF:-0}" = 1 \]' "$SLP" \
    && grep -q 'wifi\.useroff' "$SLP" \
    && grep -q 'sleep_wifi_restore' "$SLP" \
    && grep -qE 'for [A-Za-z0-9_]+ in 0 3 6|sleep 3' "$SLP"; then
    ok "sleep.sh defaults SLEEP_WIFI_OFF=0 and has hardened sleep_wifi_restore"
else
    fail "sleep.sh missing SLEEP_WIFI_OFF=0 default or hardened sleep_wifi_restore"
fi

MC="$REPO_DIR/host/boot/mini-config.conf"
if grep -q '^: "\${VDMEMD:=0}"' "$MC" \
    && grep -q '^: "\${KFB_SMOOTH:=3}"' "$MC" \
    && ! grep -q '^KFB_ONEPAGE=1' "$MC" \
    && ! grep -q '^KFB_RGB565=1' "$MC" \
    && ! grep -q '^VDD_RUST=0' "$MC"; then
    ok "mini-config.conf has VDMEMD:=0, KFB_SMOOTH:=3 (clear, since 0.4.59), no forced ONEPAGE/RGB565, no stale VDD_RUST=0"
else
    fail "mini-config.conf failed invariant check"
fi

MU="$REPO_DIR/host/boot/lib/mini-update.sh"
if ! grep -qE 's/\^KFB_SMOOTH=2\$/KFB_SMOOTH=1/|KFB_SMOOTH=2.*->.*1' "$MU"; then
    ok "mini-update.sh has no KFB_SMOOTH=2 -> 1 downgrade"
else
    fail "mini-update.sh still contains KFB_SMOOTH=2 -> 1 downgrade"
fi

MEM="$REPO_DIR/host/boot/lib/memory.sh"
if grep -q 'sleep \${CACHE_DEDUP_S:-3}' "$MEM" \
    && grep -q '_dd_min=\${CACHE_DEDUP_MIN_AVAIL_KB:-0}' "$MEM" \
    && grep -q 'if \[ -f \$W/frozen \] || \[ -f \$W/saver_frozen \]; then sleep 60; continue; fi' "$MEM" \
    && grep -q 'dalvik\.vm\.backgroundgctype CMS' "$MEM" \
    && grep -q 'DisableHSpaceCompactForOOM' "$MEM" \
    && grep -q "grep -c '\^processor' /proc/cpuinfo" "$MEM"; then
    ok "memory.sh: page-cache dedup every 3 s while running (0.4.57), not while frozen, optional avail gate; CMS GC; CPU_CORES /proc/cpuinfo fallback"
else
    fail "memory.sh failed invariant check"
fi

for m in kt5 kt6; do
    mf="$REPO_DIR/host/models/$m.conf"
    if grep -q '^CPU_CORES=1' "$mf" && grep -q '^KFB_HZ=30' "$mf"; then
        ok "models/$m.conf sets CPU_CORES=1 and KFB_HZ=30"
    else
        fail "models/$m.conf missing CPU_CORES=1 or KFB_HZ=30"
    fi
done

for m in oa2 ko3; do
    mf="$REPO_DIR/host/models/$m.conf"
    if grep -q '^KFB_HZ=30' "$mf"; then
        ok "models/$m.conf sets KFB_HZ=30"
    else
        fail "models/$m.conf missing KFB_HZ=30"
    fi
done

PM="$REPO_DIR/builder/pack-mini.sh"
MKSQ="$REPO_DIR/builder/mk-mini-squashfs.sh"
if grep -q '_sq_comp=gzip32' "$PM" \
    && ! grep -q '_sq_comp=gzip$' "$PM" \
    && grep -q -- '-comp gzip -b 32768' "$MKSQ"; then
    ok "pack-mini.sh uses gzip32 (-comp gzip -b 32768) for all 3 families"
else
    fail "pack-mini.sh or mk-mini-squashfs.sh missing universal gzip32 (-b 32768)"
fi

SLM="$REPO_DIR/host/boot/lib/slim.sh"
if grep -q '^aot_fetch_pkg()' "$SLM"; then
    ok "slim.sh contains aot_fetch_pkg()"
else
    fail "slim.sh missing aot_fetch_pkg()"
fi

STF="$REPO_DIR/host/boot/lib/settings.sh"
if grep -q "grep -v '\^KFB_ANIM_MODE=' \"\$SYS/settings.app\"" "$STF"; then
    ok "settings.sh clears stale KFB_ANIM_MODE from settings.app on KFB_ANIM_MODE=0"
else
    fail "settings.sh missing settings.app KFB_ANIM_MODE=0 cleanup"
fi

# 4. Unified Manager + KUAL Extension + Standby-Power Hardening
echo "--- 4. Manager, KUAL & Standby-Power Invariants ---"
MGR="$REPO_DIR/host/manager/veradroid-mini-manager.sh"
KBIN="$REPO_DIR/host/manager/kual/veradroid-mini-manager/bin/veradroid-mini-manager.sh"
KMENU="$REPO_DIR/host/manager/kual/veradroid-mini-manager/menu.json"
KXML="$REPO_DIR/host/manager/kual/veradroid-mini-manager/config.xml"

if [ -f "$MGR" ] && [ -f "$KBIN" ] && sh -n "$MGR" && sh -n "$KBIN" \
    && grep -q 'https://veradroid\.wenjin\.jp/api/diag/upload' "$MGR" \
    && ! grep -q '/api/diagnostics' "$MGR"; then
    ok "manager + KUAL wrapper pass sh -n and use /api/diag/upload"
else
    fail "manager or KUAL wrapper failed sh -n or diag endpoint check"
fi

if [ -f "$KMENU" ] && python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$KMENU" 2>/dev/null; then
    ok "KUAL menu.json is valid JSON"
else
    fail "KUAL menu.json missing or invalid JSON"
fi

if [ -f "$KXML" ] && python3 -c 'import xml.etree.ElementTree as ET,sys; ET.parse(sys.argv[1])' "$KXML" 2>/dev/null; then
    ok "KUAL config.xml is valid XML"
else
    fail "KUAL config.xml missing or invalid XML"
fi

ENG="$REPO_DIR/host/boot/lib/energy.sh"
WDG="$REPO_DIR/host/boot/lib/watchdog.sh"
if grep -q 'sleep_poll_saver' "$SLP" && grep -q 'sleep 5' "$SLP" \
    && grep -q 'vd_timeout 5 lipc-get-prop com\.lab126\.powerd battLevel' "$ENG" \
    && grep -q 'vd_timeout 5 lipc-get-prop com\.lab126\.powerd isCharging' "$ENG" \
    && grep -q 'powerd_test -s' "$WDG"; then
    ok "standby-power hardening + powerd_test -s diag present"
else
    fail "missing standby-power hardening (sleep_poll_saver backoff, vd_timeout bat, or powerd_test -s)"
fi

# Wave 33: native panel mode buttons must also override the foreground app's own KFB_SMOOTH (WeRead built-in profile)
NPL="$REPO_DIR/host/boot/lib/nativepanel.sh"
if grep -q 'appprof_set "\$_np_pkg|' "$NPL" && ! grep -q 'KFB_SMOOTH=4\\nKFB_MODE' "$NPL"; then
    ok "native panel mode_fast/mode_clear also saves foreground app profile"
else
    fail "native panel mode switch only writes global KFB_SMOOTH (overridden by WeRead profile)"
fi

# Wave 33: veradroid-input grabs PAGE_KEYS devices; gestures file must carry PT_MAP / PT_SWAP for live swap
if grep -q 'echo "PT_SWAP=\${PAGE_KEYS_SWAP:-0}"' "$REPO_DIR/host/boot/lib/settings.sh" \
    && grep -q 'echo "PT_MAP=\${PAGE_KEYS_MAP:-volume}"' "$REPO_DIR/host/boot/lib/settings.sh"; then
    ok "gestures_write publishes PT_MAP/PT_SWAP to veradroid-input"
else
    fail "gestures_write missing PT_MAP/PT_SWAP (page-key swap needs reboot)"
fi

# Wave 33 P0: wifid handed back to Kindle (start + return), and SAVER_EXIT_H ignored in direct-boot mode
if grep -q '^wifi_wifid_heal()' "$REPO_DIR/host/boot/lib/common.sh" && grep -q 'wifi_wifid_heal' "$REPO_DIR/host/boot/veradroid.sh" \
    && grep -q 'ignored in direct-boot mode' "$REPO_DIR/host/boot/lib/sleep.sh"; then
    ok "wifid heal + direct-boot saver-exit guard present"
else
    fail "missing wifid heal or direct-boot SAVER_EXIT_H guard"
fi

# 2026-12-07 audit batch: no barrier=0, anonymised diag id, panel always via cmd.sh, powerd-stuck forced wake, build-first version
# 2026-12-08：barrier=0 只允许出现在老内核（3.x / 4.1）那一行（站长决定老机型恢复流畅）；新内核仍保持写屏障
if ! grep -v '^[[:space:]]*#' "$REPO_DIR/host/boot/lib/common.sh" "$REPO_DIR/installer/bootstrap-mini.sh" | grep 'barrier=0' | grep -qv '3\.\*|4\.1\.\*' \
    && grep -qF 'vd_diag_anon_id "$id"' "$REPO_DIR/host/boot/lib/cmd.sh" \
    && grep -qF 'vd_diag_anon_id "$_md_did"' "$REPO_DIR/host/boot/lib/mini-diag.sh" \
    && ! grep -qF 'echo panel > "$X/ctl/vdd.cmd"' "$REPO_DIR/host/boot/action.sh" \
    && grep -q 'SLEEP_STUCK_WAKE_N' "$REPO_DIR/host/boot/lib/sleep.sh" \
    && grep -qF '"$VD/build" "$VD/boot/mini-build"' "$REPO_DIR/host/manager/veradroid-mini-manager.sh"; then
    ok "audit batch invariants (barrier, anon diag id, panel path, stuck wake, build version)"
else
    fail "audit batch invariant regressed (barrier=0 / raw serial / vdd panel / stuck wake / version)"
fi

# 2026-12-08: OTA ships boot/repair/VeraDroid-Mini-Repair.sh (byte-identical to installer copy, with REV marker); launcher_ensure refreshes stale local copies
if cmp -s "$REPO_DIR/installer/VeraDroid-Mini-Repair.sh" "$REPO_DIR/host/boot/repair/VeraDroid-Mini-Repair.sh" \
    && grep -q '^# VD_REPAIR_REV=[0-9]' "$REPO_DIR/installer/VeraDroid-Mini-Repair.sh" \
    && grep -q '^repair_entry_sync()' "$REPO_DIR/host/boot/lib/framework.sh" \
    && grep -q 'repair_entry_sync 2>/dev/null' "$REPO_DIR/host/boot/lib/framework.sh"; then
    ok "repair script shipped in boot/repair and synced to local copies"
else
    fail "boot/repair/VeraDroid-Mini-Repair.sh out of sync with installer copy (or REV/sync hook missing)"
fi

# 2026-12-08 P0s: installer refuses legacy kernels with no binder and no module set (#77 KT3 3.10.53);
# a successful pm install -d downgrade of SINGLE_APP clears its data (#779 KPW2 1.5.2 over 2.x)
if grep -q '^# --- 1a. binder' "$REPO_DIR/installer/bootstrap-mini.sh" && grep -q '3.0.35\*|3.10.53\*|4.1.15\*) ;;' "$REPO_DIR/installer/bootstrap-mini.sh" \
    && grep -q '^single_app_vc()' "$REPO_DIR/host/boot/lib/afterboot.sh" && grep -qF 'pm clear $SINGLE_APP' "$REPO_DIR/host/boot/lib/afterboot.sh"; then
    ok "binder precheck for unknown legacy kernels + downgrade clears app data"
else
    fail "missing binder precheck or downgrade data clear"
fi

# 2026-12-08 #782: a screensaver during the boot splash must not freeze Android (oa1 stalled at 45% twice)
if grep -q 'screensaver: android still booting (splash on), android left running' "$REPO_DIR/host/boot/lib/sleep.sh" \
    && cmp -s "$REPO_DIR/installer/VeraDroid-Mini-Repair.sh" "$REPO_DIR/host/boot/repair/VeraDroid-Mini-Repair.sh"; then
    ok "no freeze during boot splash; repair copy in sync"
else
    fail "screensaver may freeze a booting Android, or boot/repair copy out of sync"
fi

# 2026-12-08 #77: KT3 3.10.53 module set ships in boot/kmod (OTA); kmod.sh looks there before $VD/kmod
_kt3=$REPO_DIR/host/boot/kmod/3.10.53-lab126/kt3-5162
if grep -q 'for kr in $VD/boot/kmod $VD/kmod; do' "$REPO_DIR/host/boot/lib/kmod.sh" \
    && grep -qxF '#8 PREEMPT Tue Aug 1 12:47:03 UTC 2023' "$_kt3/uname-v" \
    && ( for _m in binder uinput zram; do LC_ALL=C grep -aq 'vermagic=3.10.53-lab126 preempt mod_unload ARMv7 p2v8' "$_kt3/$_m.ko" || exit 1; done ) \
    && LC_ALL=C grep -aq 'vndbinder' "$_kt3/binder.ko"; then
    ok "KT3 3.10.53 binder/uinput/zram set in boot/kmod, kmod.sh searches boot/kmod first"
else
    fail "KT3 3.10.53 module set missing/wrong vermagic, or kmod.sh does not search boot/kmod"
fi

# 2026-12-08 用户视角巡检：安装 zip 联网取最新 bootstrap；存储预检与第 5 步一致；say 不覆盖调用方变量；单实例锁；
# Mini 面板的刷新档位 / 全刷页数对微信读书真的生效
if grep -q 'grep -q .\^MINI_BUILD=. "\$B.net"' "$REPO_DIR/installer/mk-installer-zip.sh" \
    && grep -q '^_pre_need_mb=1630$' "$REPO_DIR/installer/bootstrap-mini.sh" \
    && grep -q '_say_en=\${2:-\$1}' "$REPO_DIR/installer/bootstrap-mini.sh" && ! grep -q '^    _en=\${2:-\$1}' "$REPO_DIR/installer/bootstrap-mini.sh" \
    && grep -q 'INSTALL_LOCK="\$VD/state/install.lock"' "$REPO_DIR/installer/bootstrap-mini.sh" \
    && grep -q "grep -q '\^KFB_SMOOTH=' \"\$SYS/settings.conf\"" "$REPO_DIR/host/boot/lib/appprof.sh" \
    && grep -qx 'KFB_FLASH=10' "$REPO_DIR/host/boot/mini-config.conf"; then
    ok "installer: fresh bootstrap via zip, storage precheck, say vars, single instance; panel mode/flash reach WeRead"
else
    fail "installer UX fixes or panel->WeRead display fixes missing"
fi

# 2026-12-08: every boot/kmod set = binder.ko + uinput.ko (+ zram.ko) with the vermagic of its kernel and a non-empty uname-v
_bad=
for _s in "$REPO_DIR"/host/boot/kmod/*/*/; do
    _r=$(basename "$(dirname "$_s")")
    [ "$_r" = extra ] && continue   # optional modules (vdloop / zram lz4), checked below
    _ms="binder uinput"
    case $_r in 3.10.53-lab126) _vm='vermagic=3.10.53-lab126 preempt mod_unload ARMv7 p2v8' ;; 4.1.15-lab126) _vm='vermagic=4.1.15-lab126 SMP preempt mod_unload modversions ARMv7 p2v8' ;;
        3.0.35-lab126) _ms="binder zram"; _vm='vermagic=3.0.35-lab126 '; grep -q PREEMPT "$_s/uname-v" && _vm='vermagic=3.0.35-lab126 preempt mod_unload ARMv7 p2v8' ;;
        *) _bad="$_bad $_s(release)"; continue ;; esac
    [ -s "$_s/uname-v" ] || _bad="$_bad $_s(uname-v)"
    for _m in $_ms; do LC_ALL=C grep -aqF "$_vm" "$_s/$_m.ko" 2>/dev/null || _bad="$_bad $_s$_m"; done
done
if [ -z "$_bad" ] && [ "$(ls -d "$REPO_DIR"/host/boot/kmod/4.1.15-lab126/*/ | wc -l)" -ge 20 ] && [ "$(wc -l < "$REPO_DIR"/host/boot/kmod/3.10.53-lab126/kt3-5162/uname-v)" -ge 44 ]; then
    ok "boot/kmod sets complete (binder/uinput + vermagic + uname-v)"
else
    fail "boot/kmod set broken:$_bad"
fi

# 2026-12-09: boot/kmod/extra = optional modules. vdloop.ko for every 4.1.15 set (same set names, 4.1 vermagic), for KT3 and the
# three 3.0.35 builds; zram.ko there only for 3.x (lz4 build: has the vd_lz4 parameter). Off by default: common.sh vdloop_mount
# only with state/loop-kmod=1, kmod.sh only swaps zram with ZRAM_LZ4=1.
_bad=
_x=$REPO_DIR/host/boot/kmod/extra
for _s in "$REPO_DIR"/host/boot/kmod/4.1.15-lab126/*/; do
    _n=$(basename "$_s")
    LC_ALL=C grep -aqF 'vermagic=4.1.15-lab126 SMP preempt mod_unload modversions ARMv7 p2v8' "$_x/4.1.15-lab126/$_n/vdloop.ko" 2>/dev/null || _bad="$_bad 4.1/$_n"
done
for _k in 3.10.53-lab126/kt3-5162 3.0.35-lab126 3.0.35-lab126/kv-565 3.0.35-lab126/pw2-5451; do
    _vm="vermagic=${_k%%/*} preempt mod_unload ARMv7 p2v8"; [ "$_k" = 3.0.35-lab126/pw2-5451 ] && _vm='vermagic=3.0.35-lab126 mod_unload ARMv7 p2v8'
    for _m in vdloop zram; do LC_ALL=C grep -aqF "$_vm" "$_x/$_k/$_m.ko" 2>/dev/null || _bad="$_bad $_k/$_m"; done
    LC_ALL=C grep -aq 'vd_lz4_build=2' "$_x/$_k/zram.ko" 2>/dev/null || _bad="$_bad $_k/zram-lz4"
done
ls "$_x"/4.1.15-lab126/*/zram.ko >/dev/null 2>&1 && _bad="$_bad 4.1-zram-in-boot-extra"
# 2026-12-22: the 4.1.15 sets only the offline package carries ($VD/kmod, 5.16 / 5.17 firmwares) get vdloop too;
# vdloop_ko finds their uname-v under $VD/kmod
for _o in "$REPO_DIR"/tools/kmod/vdloop/offline-sets/4.1.15-lab126/*/; do
    _n=$(basename "$_o")
    LC_ALL=C grep -aqF 'vermagic=4.1.15-lab126 SMP preempt mod_unload modversions ARMv7 p2v8' "$_x/4.1.15-lab126/$_n/vdloop.ko" 2>/dev/null || _bad="$_bad offline/$_n"
done
grep -q '$VD/kmod/$_vk_r/$(basename "$_vk_d")/uname-v' "$REPO_DIR/host/boot/lib/common.sh" || _bad="$_bad vdloop_ko-offline"
if [ -z "$_bad" ] && grep -q 'vdloop_mount "$1" "$2" && return 0' "$REPO_DIR/host/boot/lib/common.sh" \
   && grep -q '_vm_on=${LOOP_KMOD:-$(cat "$VD/state/loop-kmod" 2>/dev/null)}' "$REPO_DIR/host/boot/lib/common.sh" \
   && grep -q 'ZRAM_LZ4=0 ' "$REPO_DIR/host/boot/lib/settings.sh" \
   && grep -q 'vdloop_attach "$_slm_img"' "$REPO_DIR/host/boot/lib/squashfs.sh"; then
    ok "boot/kmod/extra: vdloop for every set + zram lz4 for 3.x, both opt-in"
else
    fail "boot/kmod/extra incomplete or not opt-in:$_bad"
fi

# 2026-12-08: no compile while system_server is younger than COMPILE_SS_SETTLE_S (watchdog loop on soft restart)
if grep -q '^compile_ss_settling()' "$REPO_DIR/host/boot/lib/compile.sh" && grep -q 'if compile_ss_settling; then' "$REPO_DIR/host/boot/lib/compile.sh"; then
    ok "compile waits for a freshly started system_server"
else
    fail "compile may hold installd while system_server is still booting"
fi

# 2026-12-08 #78: the bridge's picture quality pass (GL16 FULL re-draw of "picture" tiles) flashed WeRead's 想法 sheet,
# avatars and the IME keyboard after 均衡 became the default; Mini starts the bridge with --qpass 0 and sends QPASS on apply
if [ "$(grep -c -- '--qpass ${KFB_QPASS:-0}' "$REPO_DIR/host/boot/lib/container.sh")" = 2 ] \
    && grep -q '^    KFB_QPASS=0$' "$REPO_DIR/host/boot/lib/settings.sh" && grep -q 'echo "QPASS ${KFB_QPASS:-0}"' "$REPO_DIR/host/boot/lib/settings.sh"; then
    ok "picture quality pass off by default (no 想法 / keyboard flashing)"
else
    fail "bridge picture quality pass may flash WeRead sheets and the keyboard again"
fi

# 2026-12-08: firmware <= 5.10.1.x ships BusyBox 1.17 (no `command`, dd conv=, grep -E): installer stops before touching anything
if grep -q '^# --- 0a. 固件太旧' "$REPO_DIR/installer/bootstrap-mini.sh" \
    && grep -qF '*"BusyBox v1.1"[0-9]"."*' "$REPO_DIR/installer/bootstrap-mini.sh" \
    && [ "$(grep -n '^# --- 0a. 固件太旧' "$REPO_DIR/installer/bootstrap-mini.sh" | cut -d: -f1)" -lt "$(grep -n '^# --- 1. Detect kernel family' "$REPO_DIR/installer/bootstrap-mini.sh" | cut -d: -f1)" ]; then
    ok "installer refuses firmware with BusyBox < 1.28 (<= 5.10.1.x) up front"
else
    fail "installer would run on BusyBox 1.17 firmware and fail half way"
fi

# 2026-12-08: no binder and no module set for this kernel -> notice before the Kindle UI is paused; module failed to load -> back to Kindle
if grep -q '^kmod_binder_possible()' "$REPO_DIR/host/boot/lib/kmod.sh" && grep -q '^if ! kmod_binder_possible; then' "$REPO_DIR/host/boot/veradroid.sh" \
    && [ "$(grep -n '^if ! kmod_binder_possible; then' "$REPO_DIR/host/boot/veradroid.sh" | cut -d: -f1)" -lt "$(grep -n '^framework_stop ||' "$REPO_DIR/host/boot/veradroid.sh" | cut -d: -f1)" ] \
    && grep -q 'kmod_binder_ready || { t "binder module did not load: back to Kindle"' "$REPO_DIR/host/boot/veradroid.sh"; then
    ok "no binder: notice + exit before pausing Kindle; failed insmod returns to Kindle"
else
    fail "boot without binder may still pause Kindle and die 20 s later without a notice"
fi

# 2026-12-08 #815/#77: an idle binder module loaded before this start (coexisting full VeraDroid, hand-placed module) is replaced
# by the package's own; the manager reports vndbinder/binderfs instead of calling a working module "missing"
if grep -q 'cat /sys/module/binder/refcnt 2>/dev/null)" = 0 \] && rmmod binder' "$REPO_DIR/host/boot/lib/kmod.sh" \
    && grep -q 'grep -qw vndbinder /proc/misc 2>/dev/null && _binder="vndbinder"' "$REPO_DIR/host/manager/veradroid-mini-manager.sh"; then
    ok "idle foreign binder module replaced at start; manager binder status knows vndbinder"
else
    fail "a stale binder module may be reused, or the manager reports a working module as missing"
fi

# 2026-12-08 KV/OA1/PW3 "died repeatedly": single-app relaunch ran monkey under a 10 s limit; on slow Kindles the monkey JVM alone
# takes longer, so every relaunch was killed before it fired and the guard fell back to Kindle after 3 ticks
if grep -q 'alive "\$W/single_app.relaunch.pid" && return 0' "$REPO_DIR/host/boot/lib/watchdog.sh" \
    && ! grep -q 'adb_sh_t 10 "monkey' "$REPO_DIR/host/boot/lib/watchdog.sh"; then
    ok "single-app relaunch runs in background with a long limit and is not counted again while in flight"
else
    fail "single-app relaunch may be killed after 10 s on slow models and count as repeated deaths"
fi

# 2026-12-08 耗电统计：屏保兜底强制唤醒不能被“刚挂起醒来”或“刚插拔 USB”的 lipc 超时触发，powerd 真卡死时仍要唤醒（KS3/KSC/PW4）
if sh "$REPO_DIR/tests/sleep_stuck_test.sh" >/dev/null 2>&1; then
    ok "saver forced wake: stuck powerd still wakes; suspend / USB plug timeouts not counted"
else
    fail "saver forced wake misfires after suspend/USB, or no longer wakes a stuck powerd (tests/sleep_stuck_test.sh)"
fi
# sr_stuck 总是 0/1：日志标签只在真的卡住时才写 "stuck"
if ! grep -v '^ *#' "$REPO_DIR/host/boot/lib/sleep.sh" | grep -qF '${sr_stuck:+'; then
    ok "reconcile log tags 'stuck' only when stuck"
else
    fail "reconcile log tags every line as stuck (\${sr_stuck:+...} with sr_stuck=0)"
fi
# 面板用 am start 打开：慢机上 JVM 起来就要 20 多秒，10 秒时限下面板永远出不来
if grep -q 'adb_sh_t 60 "am start -f 0x14000000 -n ${PANEL_COMPONENT' "$REPO_DIR/host/boot/lib/cmd.sh"; then
    ok "android panel am start has a 60 s limit"
else
    fail "android panel am start limit too short for slow models"
fi

# #91 KPW3：连续下拉不能同时起好几个 am start（互相抢 CPU、全超时）
if grep -q 'alive "\$W/panel.am.pid" && return 0' "$REPO_DIR/host/boot/lib/cmd.sh" && grep -q 'panel.am.pid' "$REPO_DIR/host/boot/stop.sh"; then
    ok "android panel: one am start at a time (panel.am.pid)"
else
    fail "android panel may start several am processes on repeated pulls (#91)"
fi

# 2026-12-09 微信读书 2.1.2 云端 AOT 以前只在手动“检查更新”时装（4.1 内核 2.1.2 用户 0 台装上、一直解释执行 -> 冷启动 ANR 被杀）：
# 开机后看门狗自动同步、跳过原因都写日志、下载不走小 tmpfs、不动面板上的更新结果
MUP="$REPO_DIR/host/boot/lib/mini-update.sh"
if grep -q 'weread_aot_autosync_tick' "$REPO_DIR/host/boot/lib/watchdog.sh" && grep -q '^weread_aot_autosync()' "$MUP" \
    && grep -q 'MU_QUIET=1 mini_update_sync_aot' "$MUP" && grep -q '\[ -n "\${MU_QUIET:-}" \] && return 0' "$MUP" \
    && grep -q '_was_tmp=/mnt/base-us/veradroid-mini/aot-dl/' "$MUP" && grep -q '_ma_skip "install dir' "$MUP" && grep -q '_ma_sfx=_d2' "$MUP"; then
    ok "WeRead cloud AOT synced automatically after boot, every skip logged"
else
    fail "WeRead cloud AOT only installed by a manual update check, or skips silently"
fi

# 云端预编译的 space 全量 AOT 不能被本地 speed-profile / speed 重编覆盖（PW3 模板：127 MB space 被换成 80 MB speed-profile）
if grep -q 'speed-profile) case "\$1" in speed-profile|speed|everything|space) return 0' "$REPO_DIR/host/boot/lib/compile.sh" \
    && grep -A2 '^        space|speed|everything)$' "$REPO_DIR/host/boot/lib/afterboot.sh" | grep -q 'return 0'; then
    ok "cloud space AOT counts as compiled (compile.sh + charging turbo AOT)"
else
    fail "local recompiles may replace the cloud space AOT with a smaller speed-profile"
fi

# 2026-12-09 Voyage / PW3：开机 5 分钟内、微信读书第一次拉起还没跑起来就被看守记成 3 次“死掉”退回 Kindle（10 次）；
# 上一轮留下的 ss.pid 让每次重新进 Android 都记一条假的“system_server restarted”
WD="$REPO_DIR/host/boot/lib/watchdog.sh"; AB="$REPO_DIR/host/boot/lib/afterboot.sh"
if grep -q 'if \[ ! -f "\$W/single_app.seen" \]; then' "$WD" && grep -q '\[ \$((_sag_now - _sag_st)) -lt 180 \] && return 0' "$WD" \
    && grep -q 'cut -d. -f1 /proc/uptime > "\$W/single_app.started"' "$AB" && grep -q 'single_app.seen' "$REPO_DIR/host/boot/stop.sh"; then
    ok "single-app guard: no death counted before the first launch was seen running (180 s grace)"
else
    fail "single-app guard may count the slow first launch as deaths and return to Kindle"
fi
if awk '/echo "\$\{_ab_ss%% \*\}" > \$W\/ss.pid/{a=NR} /cut -d. -f1 \/proc\/uptime > \$W\/booted/{b=NR} END{exit !(a && b && a<b)}' "$AB"; then
    ok "system_server restart baseline reset at boot completed (no stale ss.pid false restart)"
else
    fail "stale ss.pid from the previous run logs a false system_server restart after every boot"
fi

# R16 阅读与耗电统计（#386）：宿主记阅读时长（readstat.sh）、电量记录镜像给面板、面板统计页（ReadStats）
if sh "$REPO_DIR/tests/readstats_test.sh" >/dev/null 2>&1; then
    ok "reading time / battery stats (tests/readstats_test.sh)"
else
    fail "reading time / battery stats broken (tests/readstats_test.sh)"
fi
if sh "$REPO_DIR/tests/wifi_ps_auto_test.sh" >/dev/null 2>&1; then
    ok "Wi-Fi smart power save (tests/wifi_ps_auto_test.sh)"
else
    fail "Wi-Fi smart power save broken (tests/wifi_ps_auto_test.sh)"
fi
# 唤醒 / 冷启动提速（完整版 perf/resume 移植）：屏保里等出屏保事件；完整退出后 --stale 快速路径（stop.clean）；第二次 settings_load 守卫
if sh "$REPO_DIR/tests/sleep_evwake_test.sh" >/dev/null 2>&1; then
    ok "saver wake event watcher (tests/sleep_evwake_test.sh)"
else
    fail "saver wake event watcher broken (tests/sleep_evwake_test.sh)"
fi
if sh "$REPO_DIR/tests/perf_resume_test.sh" >/dev/null 2>&1; then
    ok "cold start fast paths: stop.clean / settings_sig / wifid heal in background (tests/perf_resume_test.sh)"
else
    fail "cold start fast paths broken (tests/perf_resume_test.sh)"
fi
if sh "$REPO_DIR/tests/compile_aot_done_test.sh" >/dev/null 2>&1; then
    ok "cloud AOT already installed is not queued again, no locked compile / force-stop (tests/compile_aot_done_test.sh)"
else
    fail "cloud AOT already installed still queued for local compile (tests/compile_aot_done_test.sh)"
fi
if sh "$REPO_DIR/tests/battery_epd_test.sh" >/dev/null 2>&1; then
    ok "battery follows Kindle powerd (mirror + status, #409); display bridge from mainline epd.c 12-17 (tests/battery_epd_test.sh)"
else
    fail "battery sync / display bridge check broken (tests/battery_epd_test.sh)"
fi

if sh "$REPO_DIR/tests/thaw_fast_test.sh" >/dev/null 2>&1; then
    ok "thaw fast path: detach before loading libs, display released right after thaw (tests/thaw_fast_test.sh)"
else
    fail "thaw fast path broken (tests/thaw_fast_test.sh)"
fi

# 2026-12-18 #417: the fast thaw (run inside the command listener started at cold boot) must not draw the boot splash over WeRead
if sh "$REPO_DIR/tests/thaw_no_splash_test.sh" >/dev/null 2>&1; then
    ok "fast thaw does not draw the boot splash (tests/thaw_no_splash_test.sh)"
else
    fail "fast thaw may draw the boot splash over Android (tests/thaw_no_splash_test.sh)"
fi

# 2026-12-18 #418/#417: tapping the entry while the return to Kindle (do_exit) is still running waits for it instead of racing it
if sh "$REPO_DIR/tests/exit_wait_test.sh" >/dev/null 2>&1; then
    ok "entry waits for an unfinished return to Kindle (tests/exit_wait_test.sh)"
else
    fail "entry may race an unfinished return to Kindle (tests/exit_wait_test.sh)"
fi

# 2026-12-18 #422/#423：面板“上传日志”带上显示桥计数（STATS）、SurfaceFlinger 图层 / hwcomposer 计数和窗口列表（查“返回后不刷新”）
if sh "$REPO_DIR/tests/diag_display_test.sh" >/dev/null 2>&1; then
    ok "diag carries epd STATS, dumpsys SurfaceFlinger and window list (tests/diag_display_test.sh)"
else
    fail "diag lacks the display evidence for 'screen not refreshed' reports (tests/diag_display_test.sh)"
fi

# 2026-12-18 #418 S8: returning to Kindle after an online update freezes as usual; the update is applied by a cold start on the next entry
if sh "$REPO_DIR/tests/update_return_test.sh" >/dev/null 2>&1; then
    ok "online update pending: return to Kindle freezes, next entry cold-starts to apply it (tests/update_return_test.sh)"
else
    fail "online update pending still stops Android on return, or the update is not applied on the next entry (tests/update_return_test.sh)"
fi

# 2026-12-18 #424 R54: system font picker in the MiniStub panel; "fallback" (default) only appends the font to the end of the fallback chain
if sh "$REPO_DIR/tests/sysfont_test.sh" >/dev/null 2>&1; then
    ok "system font: fallback mode appends only, replace mode (CJK fonts keep Roboto for Latin and curly quotes, #433), two-failed-boots safety, Kindle fonts folder, panel picker (tests/sysfont_test.sh)"
else
    fail "system font picker / fallback mode broken (tests/sysfont_test.sh)"
fi
if sh "$REPO_DIR/tests/cover_why_test.sh" >/dev/null 2>&1; then
    ok "cover lookup says why nothing was found (#579); panel binary matches its source and links the FBInk with KT7 / PW7 (tests/cover_why_test.sh)"
else
    fail "cover lookup reason / panel binary out of step with its source or FBInk (tests/cover_why_test.sh)"
fi
if sh "$REPO_DIR/tests/index_note_test.sh" >/dev/null 2>&1; then
    ok "each return to Kindle leaves one numbers-only line about the Kindle index; rescan log without file names; both in the diagnostics bundle (tests/index_note_test.sh)"
else
    fail "Kindle index note / diagnostics wiring broken (tests/index_note_test.sh)"
fi

# 2026-12-18 perf/battery（#427）：冻结的 Android 不再让输入设备唤醒源挡住 Kindle 休眠（epwfix）；屏保里守候活着时轮询放慢到每 20 秒
if sh "$REPO_DIR/tests/battery_wake_test.sh" >/dev/null 2>&1; then
    ok "EventHub input fds without EPOLLWAKEUP (epwfix), saver polling every 20 s while the wake watcher runs (tests/battery_wake_test.sh)"
else
    fail "epwfix / saver poll pace broken (tests/battery_wake_test.sh)"
fi

# 2026-12-18 #432 / #434：面板对比度以全局为准、重开面板显示刚改的值；极速面板亮度 / 暖光显示数值（#433 的中文字体整体替换在 sysfont_test 里）
if sh "$REPO_DIR/tests/panel_values_test.sh" >/dev/null 2>&1; then
    ok "panel values: global contrast wins over app profiles, pending contrast shown on re-open, quick panel shows brightness / warmth numbers (tests/panel_values_test.sh)"
else
    fail "panel contrast / quick panel values broken (tests/panel_values_test.sh)"
fi
if sh "$REPO_DIR/tests/tapguard_test.sh" >/dev/null 2>&1; then
    ok "panel tap guard: swipes / taps right after a scroll do not click, reco is a small header button that asks first (tests/tapguard_test.sh)"
else
    fail "panel tap guard or reco button placement broken (tests/tapguard_test.sh)"
fi

# 2026-12-18 S1 + S13（完整版 perf/anr-nokill 移植）：ANR 不立刻杀进程，补丁版 services 由启动包里的差分拼出、按 md5 核对后绑上，ANR_FIX=0 还原
if sh "$REPO_DIR/tests/anrfix_test.sh" >/dev/null 2>&1; then
    ok "ANR no-kill services: md5-gated patch from bin/anrfix-*.vdp.gz, bound over the image, ANR_FIX=0 restores (tests/anrfix_test.sh)"
else
    fail "ANR no-kill services patch / bind / restore broken (tests/anrfix_test.sh)"
fi

# 2026-12-18 S10 #367：唤醒后断网，一发现断开、Kindle 没在自己重连就立刻推 Wi-Fi（不等 6 秒），正在重连时不打断
if sh "$REPO_DIR/tests/wifi_wake_nudge_test.sh" >/dev/null 2>&1; then
    ok "wake: Wi-Fi nudged at once when disconnected, a reconnect in progress is left alone (tests/wifi_wake_nudge_test.sh)"
else
    fail "wake: Wi-Fi nudge still waits 6 s, or interrupts a reconnect in progress (tests/wifi_wake_nudge_test.sh)"
fi

# 2026-12-18 S2/S3：512 MB 机型再进入（冷启动）时触摸前端的等待挪到容器启动前，不再干等
if sh "$REPO_DIR/tests/reenter_cold_fast_test.sh" >/dev/null 2>&1; then
    ok "cold re-entry: touch frontend wait deferred until just before the container starts (tests/reenter_cold_fast_test.sh)"
else
    fail "cold re-entry: touch frontend wait no longer deferred (tests/reenter_cold_fast_test.sh)"
fi

# R62 / #462：KUAL 菜单“完全退出 VeraDroid Mini”（走 boot/stop.sh 的 tmpfs 副本、防连点、没在运行只提示）
if sh "$REPO_DIR/tests/boot_pkg_kmod_test.sh" >/dev/null 2>&1; then
    ok "boot package kmod check: changed / missing / extra modules are refused (tests/boot_pkg_kmod_test.sh)"
else
    fail "boot package kmod check broken (tests/boot_pkg_kmod_test.sh)"
fi
if sh "$REPO_DIR/tests/kual_stop_test.sh" >/dev/null 2>&1; then
    ok "KUAL full stop: tmpfs stop.sh, double-tap guard, not-running notice (tests/kual_stop_test.sh)"
else
    fail "KUAL full stop item broken (tests/kual_stop_test.sh)"
fi

echo "=== Summary: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
