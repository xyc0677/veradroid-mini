#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Standalone release packager for VeraDroid Mini (runs ON the build host).
# NEVER writes to /root/ — stages in /tmp/ and outputs to $WORK/veradroid-mini/.
#
# Builds:
#   veradroid-mini-legacy-<ver>.tar.gz (+ .sha256)
#   veradroid-mini-k49-<ver>.tar.gz    (+ .sha256)
#   veradroid-mini-pw6-<ver>.tar.gz    (+ .sha256)
#   VeraDroid-Mini.zip                 (bookshelf installer/uninstaller + bootstrap-mini.sh)
#
# Usage:
#   sh builder/pack-mini.sh [version] [rootfs_pw6_tar_gz] [out_dir] [rootfs_a9_tar_gz] [rootfs_k49_tar_gz]
#   (or set ROOTFS_A9 / ROOTFS_K49 / ROOTFS_A7 env vars)
set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
VER=${1:-0.1.0}
MINI_BUILD=${MINI_BUILD:-0.2.2}
ROOTFS_A7=${ROOTFS_A7:-${2:-$WORK/veradroid-mini-rootfs-a7.tar.gz}}
OUT_DIR=${3:-$WORK/veradroid-mini}
ROOTFS_A9=${ROOTFS_A9:-${4:-$WORK/veradroid-mini-rootfs-a9.tar.gz}}
ROOTFS_K49=${ROOTFS_K49:-${5:-$WORK/veradroid-mini-rootfs-k49.tar.gz}}
RELEASES_DIR=${RELEASES_DIR:-$CLOUD_DIR/releases}

[ -f "$ROOTFS_A9" ] || { echo "ERROR: Cortex-A9 mini rootfs not found: $ROOTFS_A9" >&2; exit 1; }
[ -f "$ROOTFS_K49" ] || { echo "ERROR: k49 (32-bit binder v7) mini rootfs not found: $ROOTFS_K49" >&2; exit 1; }
[ -f "$ROOTFS_A7" ] || { echo "ERROR: pw6 (64-bit binder v8) mini rootfs not found: $ROOTFS_A7" >&2; exit 1; }
[ -d "$REPO_DIR/host/boot" ] || { echo "ERROR: missing $REPO_DIR/host/boot" >&2; exit 1; }
[ -d "$REPO_DIR/installer" ] || { echo "ERROR: missing $REPO_DIR/installer" >&2; exit 1; }

# Verify all 3 rootfs tarballs have MiniStub.apk, StatementService.apk, and ZERO VeraHome
for _rf in "$ROOTFS_A9" "$ROOTFS_K49" "$ROOTFS_A7"; do
    if tar -tzf "$_rf" | grep -qi 'VeraHome'; then
        echo "ERROR: $_rf contains VeraHome!" >&2
        exit 1
    fi
    if ! tar -tzf "$_rf" | grep -q 'MiniStub\.apk$'; then
        echo "ERROR: $_rf missing MiniStub.apk!" >&2
        exit 1
    fi
    if ! tar -tzf "$_rf" | grep -q 'StatementService\.apk$'; then
        echo "ERROR: $_rf missing StatementService.apk!" >&2
        exit 1
    fi
done

# Syntax check all shell scripts before packing
for _sh in $(find "$REPO_DIR/host/boot" "$REPO_DIR/host/entries" "$REPO_DIR/installer" "$REPO_DIR/builder" -name '*.sh' | LC_ALL=C sort); do
    sh -n "$_sh" || { echo "ERROR: sh -n failed on $_sh" >&2; exit 1; }
done

STAGE=$(mktemp -d /tmp/pack-mini-stage.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$OUT_DIR"

# Verify Cortex-A9 legacy rootfs /init has NO ARMv7 integer division extension (idiv)
if command -v readelf >/dev/null 2>&1; then
    _a9_chk="$STAGE/check-a9-init"
    mkdir -p "$_a9_chk"
    _init_ent=$(tar -tzf "$ROOTFS_A9" | grep -E '^(\./)?init$' | head -n 1 || true)
    [ -n "$_init_ent" ] || { echo "ERROR: $ROOTFS_A9 missing /init" >&2; exit 1; }
    tar -xzf "$ROOTFS_A9" -C "$_a9_chk" "$_init_ent"
    if readelf -A "$_a9_chk/init" | grep -qi 'Allowed in v7-A with integer division extension'; then
        echo "ERROR: $ROOTFS_A9 /init contains ARMv7 idiv (SIGILL on Cortex-A9)!" >&2
        readelf -A "$_a9_chk/init" | grep -E 'Tag_CPU|Tag_DIV' >&2 || true
        exit 1
    fi
    echo "[pack-mini] VERIFIED Cortex-A9 no-idiv on $ROOTFS_A9 (/init)"
    rm -rf "$_a9_chk"
fi

# Verify k49 (32-bit binder v7) and pw6/a7 (64-bit binder v8) do not share the same libbinder.so
_k49_lb=$(tar -tzf "$ROOTFS_K49" | grep -E '^(\./)?system/lib/libbinder\.so$' | head -n 1 || true)
_a7_lb=$(tar -tzf "$ROOTFS_A7" | grep -E '^(\./)?system/lib/libbinder\.so$' | head -n 1 || true)
[ -n "$_k49_lb" ] || { echo "ERROR: $ROOTFS_K49 missing system/lib/libbinder.so" >&2; exit 1; }
[ -n "$_a7_lb" ] || { echo "ERROR: $ROOTFS_A7 missing system/lib/libbinder.so" >&2; exit 1; }
_k49_lb_sha=$(tar -xOzf "$ROOTFS_K49" "$_k49_lb" | sha256sum | awk '{print $1}')
_a7_lb_sha=$(tar -xOzf "$ROOTFS_A7" "$_a7_lb" | sha256sum | awk '{print $1}')
if [ "$_k49_lb_sha" = "$_a7_lb_sha" ]; then
    echo "ERROR: $ROOTFS_K49 and $ROOTFS_A7 have identical libbinder.so ($_k49_lb_sha) — binder v7/v8 mismatch!" >&2
    exit 1
fi
echo "[pack-mini] VERIFIED distinct binder libbinder.so: k49=${_k49_lb_sha} vs pw6=${_a7_lb_sha}"

latest_base_tar() { # fam
    _fam=$1
    case "$_fam" in
        legacy) [ -n "${BASE_LEGACY:-}" ] && { echo "$BASE_LEGACY"; return 0; } ;;
        k49)    [ -n "${BASE_K49:-}" ]    && { echo "$BASE_K49"; return 0; } ;;
        pw6)    [ -n "${BASE_PW6:-}" ]    && { echo "$BASE_PW6"; return 0; } ;;
    esac
    ls -t "$RELEASES_DIR"/veradroid-"$_fam"-[0-9]*.tar.gz 2>/dev/null \
        | grep -v -e '\.parts\.tar\.gz$' -e '\.patch\.tar\.gz$' \
        | head -n 1
}

normalize_perms() { # dir
    _d=$1
    find "$_d" -type d -exec chmod 0755 {} +
    find "$_d" -type f -exec chmod 0644 {} +
    chmod 0755 "$_d/bin/"* "$_d/boot/"*.sh "$_d/boot/direct-boot/"*.sh "$_d/entries/"*.sh "$_d/kual/VeraDroid-Mini/"*.sh "$_d/boot/kual/VeraDroid-Mini/"*.sh "$_d/boot/kual/veradroid-mini-manager/"*.sh "$_d/boot/kual/veradroid-mini-manager/bin/"*.sh "$_d/bootstrap-mini.sh" 2>/dev/null || true
    [ -f "$_d/boot/lib/auto-update.sh" ] && chmod 0755 "$_d/boot/lib/auto-update.sh"
    [ -f "$_d/libandroid_runtime.so" ] && chmod 0755 "$_d/libandroid_runtime.so"
    return 0
}

verify_bundle() { # tarball fam
    _tb=$1
    _fam=$2
    gzip -t "$_tb" || { echo "ERROR: gzip -t failed on $_tb" >&2; rm -f "$_tb"; exit 1; }
    _lst=$(tar -tvzf "$_tb") || { echo "ERROR: tar -tvzf failed on $_tb" >&2; rm -f "$_tb"; exit 1; }
    _zm=$(printf '%s\n' "$_lst" | grep -cE '^[-d]---------' || true)
    if [ "$_zm" -ne 0 ]; then
        echo "ERROR: ZERO_MODE=$_zm detected in $_tb:" >&2
        printf '%s\n' "$_lst" | grep -E '^[-d]---------' | head -n 20 >&2
        rm -f "$_tb"
        exit 1
    fi
    if ! printf '%s\n' "$_lst" | grep -qE '^drwx.* veradroid-mini/?$'; then
        echo "ERROR: veradroid-mini/ missing drwx permission in $_tb" >&2
        rm -f "$_tb"
        exit 1
    fi
    if printf '%s\n' "$_lst" | grep -E ' veradroid-mini/boot/[^/]+\.sh$' | grep -vq '^-rwx'; then
        echo "ERROR: non-executable top-level boot/*.sh in $_tb" >&2
        rm -f "$_tb"
        exit 1
    fi
    for _req in \
        veradroid-mini/bin/fbink \
        veradroid-mini/bin/veradroid-epd \
        veradroid-mini/bin/veradroid-input \
        veradroid-mini/bin/vdbtkeys \
        veradroid-mini/bin/vdkaf \
        veradroid-mini/bin/slirp4netns \
        veradroid-mini/boot/veradroid.sh \
        veradroid-mini/boot/stop.sh \
        veradroid-mini/boot/uninstall.sh \
        veradroid-mini/boot/direct-boot/enable-direct-boot.sh \
        veradroid-mini/boot/direct-boot/disable-direct-boot.sh \
        veradroid-mini/boot/direct-boot/return-kindle.sh \
        veradroid-mini/entries/VeraDroid-Mini.sh \
        veradroid-mini/entries/VeraDroid-Mini-Update.sh \
        veradroid-mini/boot/library-update.sh \
        veradroid-mini/entries/VeraDroid-Mini-Uninstall.sh; do
        if ! printf '%s\n' "$_lst" | grep -qE "^-rwx.* ${_req}$"; then
            echo "ERROR: missing or non-executable $_req in $_tb" >&2
            rm -f "$_tb"
            exit 1
        fi
    done
    if ! printf '%s\n' "$_lst" | grep -q ' veradroid-mini/boot/direct-boot/veradroid-mini-boot\.conf$'; then
        echo "ERROR: missing veradroid-mini/boot/direct-boot/veradroid-mini-boot.conf in $_tb" >&2
        rm -f "$_tb"
        exit 1
    fi
    if ! printf '%s\n' "$_lst" | grep -q ' veradroid-mini/veradroid-mini-rootfs\.tar\.gz$'; then
        echo "ERROR: missing veradroid-mini-rootfs.tar.gz in $_tb" >&2
        rm -f "$_tb"
        exit 1
    fi
    if [ "$_fam" = legacy ]; then
        if ! printf '%s\n' "$_lst" | grep -q ' veradroid-mini/kmod/'; then
            echo "ERROR: legacy bundle missing kmod/ in $_tb" >&2
            rm -f "$_tb"
            exit 1
        fi
    fi
    echo "[pack-mini] VERIFIED $_tb (ZERO_MODE=0, gzip OK)"
}

pack_family() { # fam
    _fam=$1
    _base=$(latest_base_tar "$_fam")
    [ -n "$_base" ] && [ -f "$_base" ] || { echo "ERROR: no base bundle found for $_fam in $RELEASES_DIR" >&2; exit 1; }
    echo "[pack-mini] === Building $_fam (base: $(basename "$_base")) ==="

    _work="$STAGE/$_fam"
    _base_ex="$_work/base"
    _pkg="$_work/veradroid-mini"
    rm -rf "$_work"
    mkdir -p "$_base_ex" "$_pkg/bin" "$_pkg/entries"

    # Extract only host ARM binaries, kmod (if present), user0, and libandroid_runtime.so from base release
    nice -n 12 tar -xzf "$_base" -C "$_base_ex" \
        --exclude='*/rootfs.tar.gz' \
        --exclude='*/rootfs' \
        --exclude='*/apks' \
        --exclude='*/boot' \
        --exclude='*/models' \
        --exclude='*/entries' \
        --exclude='*/kual' \
        --exclude='*/screensaver'

    _bsrc="$_base_ex/veradroid-pw6"
    [ -d "$_bsrc/bin" ] || { echo "ERROR: base bundle $_base missing veradroid-pw6/bin" >&2; exit 1; }
    cp -a "$_bsrc/bin/." "$_pkg/bin/"

    # Copy kmod/ (+ kmod.id / kmod.sets) if present (legacy 3.0 / 4.1)
    if [ -d "$_bsrc/kmod" ]; then
        cp -a "$_bsrc/kmod" "$_pkg/kmod"
        [ -f "$_bsrc/kmod.id" ] && cp -f "$_bsrc/kmod.id" "$_pkg/kmod.id"
        [ -f "$_bsrc/kmod.sets" ] && cp -f "$_bsrc/kmod.sets" "$_pkg/kmod.sets"
    fi
    # Copy user0 defaults and family libandroid_runtime.so if present
    [ -d "$_bsrc/user0" ] && cp -a "$_bsrc/user0" "$_pkg/user0"
    [ -f "$_bsrc/user0.xml" ] && cp -f "$_bsrc/user0.xml" "$_pkg/user0.xml"
    [ -f "$_bsrc/libandroid_runtime.so" ] && cp -f "$_bsrc/libandroid_runtime.so" "$_pkg/libandroid_runtime.so"

    # Overlay shared host/bin binaries (e.g. vdkaf) and per-family host/bin/<fam> binaries if present
    for _hb in "$REPO_DIR/host/bin/"*; do
        [ -f "$_hb" ] && cp -f "$_hb" "$_pkg/bin/"
    done
    if [ -d "$REPO_DIR/host/bin/$_fam" ]; then
        cp -a "$REPO_DIR/host/bin/$_fam/." "$_pkg/bin/"
    fi
    # #767：老的 vdbtkeys 不认 --epd-fifo（只会往完整版的管道发），蓝牙翻页器翻页没有动画。新编的放 host/bin/vdbtkeys 会盖掉它
    grep -q -e '--epd-fifo' "$_pkg/bin/vdbtkeys" || echo "WARNING: $_fam bin/vdbtkeys is an old build (no --epd-fifo): Bluetooth page turns will have no animation" >&2
    # Optional Wave 3 native FBInk panel binary (override via VDMINIPANEL_BIN if built externally)
    if [ -n "${VDMINIPANEL_BIN:-}" ] && [ -f "$VDMINIPANEL_BIN" ]; then
        cp -f "$VDMINIPANEL_BIN" "$_pkg/bin/vdminipanel"
        chmod 0755 "$_pkg/bin/vdminipanel"
    fi

    # Copy VeraDroid Mini host runtime, models, and bookshelf entries
    cp -a "$REPO_DIR/host/boot" "$_pkg/boot"
    cp -a "$REPO_DIR/host/models" "$_pkg/models"
    cp -a "$REPO_DIR/host/entries/." "$_pkg/entries/"
    cp -f "$REPO_DIR/installer/VeraDroid-Mini-Uninstall.sh" "$_pkg/entries/VeraDroid-Mini-Uninstall.sh"
    cp -f "$REPO_DIR/installer/bootstrap-mini.sh" "$_pkg/bootstrap-mini.sh"
    if [ -d "$REPO_DIR/installer/kual/extensions/VeraDroid-Mini" ]; then
        mkdir -p "$_pkg/kual"
        cp -a "$REPO_DIR/installer/kual/extensions/VeraDroid-Mini" "$_pkg/kual/VeraDroid-Mini"
        # 启动包里也放一份（framework.sh kual_plugin_ensure；在线更新包同样带着）
        mkdir -p "$_pkg/boot/kual"
        cp -a "$REPO_DIR/installer/kual/extensions/VeraDroid-Mini" "$_pkg/boot/kual/VeraDroid-Mini"
        cp -a "$REPO_DIR/host/manager/kual/veradroid-mini-manager" "$_pkg/boot/kual/veradroid-mini-manager"
        cp -f "$REPO_DIR/host/manager/veradroid-mini-manager.sh" "$_pkg/boot/kual/veradroid-mini-manager/veradroid-mini-manager.sh"
    fi

    # Include architecture/binder-matched standalone Micro-AOSP rootfs (ZERO VeraHome, includes MiniStub.apk)
    #   legacy: Cortex-A9 no-idiv + 32-bit binder v7
    #   k49:    Cortex-A7/A53 + 32-bit binder v7 (pw5/kt5/kt6/ks)
    #   pw6:    Cortex-A53 + 64-bit binder v8
    case "$_fam" in
        legacy) _src_rootfs="$ROOTFS_A9" ;;
        k49)    _src_rootfs="$ROOTFS_K49" ;;
        pw6)    _src_rootfs="$ROOTFS_A7" ;;
        *)      echo "ERROR: unknown family $_fam" >&2; exit 1 ;;
    esac
    if [ "${PACK_SQUASHFS:-0}" = 1 ] && command -v mksquashfs >/dev/null 2>&1; then
        _sq_comp=gzip32
        echo "[pack-mini] building $_sq_comp SquashFS system.sqsh for $_fam..."
        sh "$SCRIPT_DIR/mk-mini-squashfs.sh" "$_src_rootfs" "$_pkg/system.sqsh" "$_sq_comp"
        chmod 0644 "$_pkg/system.sqsh"
        _skel="$_work/skel"
        rm -rf "$_skel" && mkdir -p "$_skel"
        nice -n 12 tar -xzf "$_src_rootfs" -C "$_skel" --exclude='system/*' --exclude='./system/*'
        mkdir -p "$_skel/system"
        nice -n 12 tar -czf "$_pkg/veradroid-mini-rootfs.tar.gz" -C "$_skel" .
        rm -rf "$_skel"
    else
        cp -f "$_src_rootfs" "$_pkg/veradroid-mini-rootfs.tar.gz"
    fi

    # Stamp version, build, and manifest
    printf '%s\n' "$VER" > "$_pkg/version"
    printf '%s\n' "$MINI_BUILD" > "$_pkg/build"
    _git=$(git -C "$REPO_DIR" rev-parse --short HEAD 2>/dev/null || echo "nogit")
    printf '{"product":"veradroid-mini-%s","version":"%s","build":"%s","created":"%s","git":"%s"}\n' \
        "$_fam" "$VER" "$MINI_BUILD" "$(date +%F)" "$_git" > "$_pkg/manifest.json"

    # Clean macOS / temp junk
    find "$_pkg" \( -name '.DS_Store' -o -name '._*' -o -name '*.rej' -o -name '*.orig' \) -delete

    normalize_perms "$_pkg"

    # Write SHA256SUMS inside bundle
    (cd "$_pkg" && find . -type f ! -name SHA256SUMS | sed 's|^\./||' | LC_ALL=C sort | xargs -d '\n' sha256sum > SHA256SUMS)
    chmod 0644 "$_pkg/SHA256SUMS"

    _out="$OUT_DIR/veradroid-mini-${_fam}-${VER}.tar.gz"
    (
        cd "$_work"
        [ -f veradroid-mini/bin/fbink ] && echo veradroid-mini/bin/fbink
        find veradroid-mini ! -path veradroid-mini/bin/fbink | LC_ALL=C sort
    ) > "$_work/tar.list"

    nice -n 12 tar --owner=0 --group=0 --numeric-owner --no-recursion \
        -czf "$_out.partial" -C "$_work" -T "$_work/tar.list"
    verify_bundle "$_out.partial" "$_fam"
    mv -f "$_out.partial" "$_out"
    (cd "$OUT_DIR" && sha256sum "$(basename "$_out")" > "$(basename "$_out").sha256")
}

pack_family legacy
pack_family k49
pack_family pw6

# Build VeraDroid-Mini.zip (single self-contained Chinese installer entry)
echo "[pack-mini] === Building VeraDroid-Mini.zip ==="
sh "$REPO_DIR/installer/mk-installer-zip.sh" "$OUT_DIR/VeraDroid-Mini.zip"

echo "=== VeraDroid Mini Pack Summary ($OUT_DIR) ==="
ls -lh "$OUT_DIR"
