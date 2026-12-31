#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# 从仓库重打官网上的两个 Mini KUAL 插件包（#411 排查时发现官网上的是手工打的旧包：
# VeraDroid-Mini-KUAL.zip 停在 12-13、veradroid-mini-manager-kual.zip 停在 12-16，仓库之后的 su / 日志改动都没送到用户手上；
# OTA 也不带 KUAL 插件）。只打包、不上传：
#   dist/kual/VeraDroid-Mini-KUAL.zip           解压到 Kindle 根目录（包里是 extensions/VeraDroid-Mini/）
#   dist/kual/veradroid-mini-manager-kual.zip   解压到 extensions/（包里是 veradroid-mini-manager/）
set -eu
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
OUT=${1:-$REPO_DIR/dist/kual}
ST=$(mktemp -d); trap 'rm -rf "$ST"' EXIT
mkdir -p "$OUT"

for f in "$REPO_DIR"/installer/kual/extensions/VeraDroid-Mini/*.sh "$REPO_DIR"/host/manager/kual/veradroid-mini-manager/bin/*.sh \
         "$REPO_DIR/host/manager/veradroid-mini-manager.sh"; do
    sh -n "$f" || { echo "sh -n failed: $f" >&2; exit 1; }
done
for j in "$REPO_DIR/installer/kual/extensions/VeraDroid-Mini/menu.json" "$REPO_DIR/host/manager/kual/veradroid-mini-manager/menu.json"; do
    python3 -m json.tool "$j" >/dev/null || { echo "bad json: $j" >&2; exit 1; }
done

mkdir -p "$ST/a/extensions"
cp -R "$REPO_DIR/installer/kual/extensions/VeraDroid-Mini" "$ST/a/extensions/VeraDroid-Mini"
mkdir -p "$ST/b"
cp -R "$REPO_DIR/host/manager/kual/veradroid-mini-manager" "$ST/b/veradroid-mini-manager"
cp "$REPO_DIR/host/manager/veradroid-mini-manager.sh" "$ST/b/veradroid-mini-manager/veradroid-mini-manager.sh"
chmod 755 "$ST"/a/extensions/VeraDroid-Mini/*.sh "$ST"/b/veradroid-mini-manager/*.sh "$ST"/b/veradroid-mini-manager/bin/*.sh

rm -f "$OUT/VeraDroid-Mini-KUAL.zip" "$OUT/veradroid-mini-manager-kual.zip"
(cd "$ST/a" && COPYFILE_DISABLE=1 zip -qrX "$OUT/VeraDroid-Mini-KUAL.zip" extensions)
(cd "$ST/b" && COPYFILE_DISABLE=1 zip -qrX "$OUT/veradroid-mini-manager-kual.zip" veradroid-mini-manager)
ls -l "$OUT/VeraDroid-Mini-KUAL.zip" "$OUT/veradroid-mini-manager-kual.zip"
