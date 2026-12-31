#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Build VeraDroid Mini online-update artifacts for https://veradroid.wenjin.jp/static/:
#   - veradroid-mini-boot.tgz  (boot/, models/, entries/*.sh, bin/)
#   - MiniStub.apk             (copied from android/MiniStub/MiniStub.apk)
#   - mini-latest.json         (manifest with SHA256 hashes)
#
# Usage:
#   sh builder/mk-mini-ota.sh [out_dir] [build] [version] [notes]
set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_DIR=$(cd "$SCRIPT_DIR/.." && pwd)
OUT_DIR=${1:-/tmp/veradroid-mini-ota}
BUILD=${2:-0.2.2}
VER=${3:-0.1.0}
NOTES=${4:-"v0.2.2：下拉面板新增屏幕方向切换、防旧离线包原地 TP、自动扩容防微信读书空间不足、排障显示真实可用内存"}
BASE_URL=${MINI_STATIC_URL:-https://veradroid.wenjin.jp/static}
MINISTUB_APK="$REPO_DIR/android/MiniStub/MiniStub.apk"

[ -f "$MINISTUB_APK" ] || { echo "ERROR: missing $MINISTUB_APK (run android/MiniStub/build.sh first)" >&2; exit 1; }

# Syntax check all host boot & entry scripts before packing
find "$REPO_DIR/host/boot" "$REPO_DIR/host/entries" -name '*.sh' | LC_ALL=C sort | while IFS= read -r _sh; do
    sh -n "$_sh" || { echo "ERROR: sh -n failed on $_sh" >&2; exit 1; }
done

STAGE=$(mktemp -d /tmp/mini-ota-stage.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$OUT_DIR" "$STAGE/entries"

cp -a "$REPO_DIR/host/boot" "$STAGE/boot"
cp -a "$REPO_DIR/host/models" "$STAGE/models"
# 两个 KUAL 插件跟着启动包走（framework.sh kual_plugin_ensure：用户装了插件、这里的 rev 更新时刷新）
sh "$REPO_DIR/tests/kual_rev_test.sh" >/dev/null || { echo "ERROR: KUAL plugin changed without a new rev (tests/kual_rev_test.sh)" >&2; exit 1; }
mkdir -p "$STAGE/boot/kual"
cp -R "$REPO_DIR/installer/kual/extensions/VeraDroid-Mini" "$STAGE/boot/kual/VeraDroid-Mini"
chmod 0755 "$STAGE/boot/kual/VeraDroid-Mini/"*.sh
cp -R "$REPO_DIR/host/manager/kual/veradroid-mini-manager" "$STAGE/boot/kual/veradroid-mini-manager"
cp -f "$REPO_DIR/host/manager/veradroid-mini-manager.sh" "$STAGE/boot/kual/veradroid-mini-manager/veradroid-mini-manager.sh"
chmod 0755 "$STAGE/boot/kual/veradroid-mini-manager/"*.sh "$STAGE/boot/kual/veradroid-mini-manager/bin/"*.sh
cmp "$REPO_DIR/host/entries/VeraDroid-Mini-Update.sh" "$REPO_DIR/host/boot/entries/VeraDroid-Mini-Update.sh"   # 两份必须一样
cp -f "$REPO_DIR/host/entries/"*.sh "$STAGE/entries/"
# host/bin 整个带上（显示桥、输入、vdd、面板程序、anrfix 补丁……）。以前这里只带 vdprefetch 和 vdminipanel，
# 线上的启动包一直是手工把整个 host/bin 盖进去的（12-23 备 0.4.116 时对比线上包发现）：只用这个脚本打包的话，
# 跨好几个版本更新上来的用户拿不到别的程序的新版。在线更新（mini-update.sh）按包里有的逐个替换。
if [ -d "$REPO_DIR/host/bin" ]; then
    mkdir -p "$STAGE/bin"
    for _b in "$REPO_DIR/host/bin/"*; do [ -f "$_b" ] && cp -f "$_b" "$STAGE/bin/"; done
fi
if [ -n "${VDMINIPANEL_BIN:-}" ] && [ -f "$VDMINIPANEL_BIN" ]; then
    mkdir -p "$STAGE/bin"
    cp -f "$VDMINIPANEL_BIN" "$STAGE/bin/vdminipanel"
fi
rmdir "$STAGE/bin" 2>/dev/null || true

find "$STAGE" \( -name '.DS_Store' -o -name '._*' -o -name '*.rej' -o -name '*.orig' \) -delete
find "$STAGE" -type d -exec chmod 0755 {} +
find "$STAGE" -type f -exec chmod 0644 {} +
chmod 0755 "$STAGE/boot/"*.sh "$STAGE/boot/direct-boot/"*.sh "$STAGE/entries/"*.sh "$STAGE/bin/"* 2>/dev/null || true
[ -f "$STAGE/boot/lib/auto-update.sh" ] && chmod 0755 "$STAGE/boot/lib/auto-update.sh"

BOOT_TGZ="$OUT_DIR/veradroid-mini-boot.tgz"
# macOS 的 tar（bsdtar）会把 com.apple.provenance 之类的扩展属性写成 pax 头，COPYFILE_DISABLE 管不住：
# 包里每个文件前多一个 LIBARCHIVE.xattr 头，Linux 上解包满屏警告，线上在 Linux 打的包没有这个（12-23 备 0.4.116 时发现）。
# 认得 --no-xattrs 的 tar 就加上；打完再查一遍，包里还有 pax 头就不出包
TAR_NOX=
tar --no-xattrs -cf /dev/null -C "$STAGE" entries 2>/dev/null && TAR_NOX=--no-xattrs
# 属主写成 root:root（线上的包一直是；在 Mac 上打出来是打包人的账号）。GNU tar 和 bsdtar 的写法不同
if tar --owner=0 --group=0 --numeric-owner -cf /dev/null -C "$STAGE" entries 2>/dev/null; then TAR_NOX="$TAR_NOX --owner=0 --group=0 --numeric-owner"
elif tar --uid 0 --gid 0 --uname root --gname root -cf /dev/null -C "$STAGE" entries 2>/dev/null; then TAR_NOX="$TAR_NOX --uid 0 --gid 0 --uname root --gname root"; fi
if [ -d "$STAGE/bin" ]; then
    COPYFILE_DISABLE=1 tar $TAR_NOX -czf "$BOOT_TGZ.tmp" -C "$STAGE" boot models entries bin
else
    COPYFILE_DISABLE=1 tar $TAR_NOX -czf "$BOOT_TGZ.tmp" -C "$STAGE" boot models entries
fi
if gzip -dc "$BOOT_TGZ.tmp" | LC_ALL=C grep -a -q -e 'LIBARCHIVE\.xattr' -e 'SCHILY\.xattr' -e 'PaxHeader'; then
    echo "ERROR: $BOOT_TGZ.tmp carries extended-attribute (pax) headers; build it with a tar that supports --no-xattrs, or on Linux" >&2
    rm -f "$BOOT_TGZ.tmp"; exit 1
fi
gzip -t "$BOOT_TGZ.tmp"
mv -f "$BOOT_TGZ.tmp" "$BOOT_TGZ"
chmod 0644 "$BOOT_TGZ"

cp -f "$MINISTUB_APK" "$OUT_DIR/MiniStub.apk"
chmod 0644 "$OUT_DIR/MiniStub.apk"

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

BOOT_SHA=$(sha256_file "$BOOT_TGZ")
APK_SHA=$(sha256_file "$OUT_DIR/MiniStub.apk")

cat > "$OUT_DIR/mini-latest.json" <<EOF
{
  "version": "$VER",
  "build": "$BUILD",
  "boot_url": "${BASE_URL%/}/veradroid-mini-boot.tgz?v=${BOOT_SHA:0:8}",
  "boot_sha256": "$BOOT_SHA",
  "ministub_url": "${BASE_URL%/}/MiniStub.apk?v=${APK_SHA:0:8}",
  "ministub_sha256": "$APK_SHA",
  "notes": "$NOTES"
}
EOF
chmod 0644 "$OUT_DIR/mini-latest.json"

echo "[mk-mini-ota] built in $OUT_DIR:"
ls -lh "$OUT_DIR/veradroid-mini-boot.tgz" "$OUT_DIR/MiniStub.apk" "$OUT_DIR/mini-latest.json"
cat "$OUT_DIR/mini-latest.json"
