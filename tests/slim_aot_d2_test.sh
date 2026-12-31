#!/bin/sh
# Unit tests for slim_seed_aot -2 install dir handling (d2 seed support + silent skip when cloud AOT already installed)
set -e
cd "$(dirname "$0")/.." || exit 2
sh -n host/boot/lib/slim.sh || { echo "FAIL: sh -n host/boot/lib/slim.sh"; exit 1; }

T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT

# Provide portable sha256sum wrapper if running on macOS
BIN="$T/bin"
mkdir -p "$BIN"
if ! command -v sha256sum >/dev/null 2>&1; then
    cat > "$BIN/sha256sum" <<'EOF'
#!/bin/sh
shasum -a 256 "$@"
EOF
    chmod +x "$BIN/sha256sum"
    PATH="$BIN:$PATH"; export PATH
fi

R="$T/rootfs"
SYS="$T/sys"
W="$T/w"
mkdir -p "$R/system/framework/arm" "$R/system/etc/veradroid/aot/com.tencent.weread.eink" "$SYS/data/app" "$W"
printf 'boot-art-content' > "$R/system/framework/arm/boot.art"
BOOT_SHA=$(sha256sum "$R/system/framework/arm/boot.art" | awk '{print tolower($1)}')

LOGF="$T/log.txt"
t() { echo "$*" >> "$LOGF"; }
slim_sha() { sha256sum "$1" | awk '{print tolower($1)}'; }

. host/boot/lib/slim.sh

# Case 1: -2 dir with d2 seed present -> seeds from d2/
mkdir -p "$SYS/data/app/com.tencent.weread.eink-2"
printf 'apk-v2-content' > "$SYS/data/app/com.tencent.weread.eink-2/base.apk"
APK_SHA=$(sha256sum "$SYS/data/app/com.tencent.weread.eink-2/base.apk" | awk '{print tolower($1)}')

mkdir -p "$R/system/etc/veradroid/aot/com.tencent.weread.eink/d2"
printf 'd1-odex' > "$R/system/etc/veradroid/aot/com.tencent.weread.eink/base.odex"
printf 'd1-art'  > "$R/system/etc/veradroid/aot/com.tencent.weread.eink/base.art"
printf 'apk_sha256=%s\nboot_art_sha256=%s\n' "$APK_SHA" "$BOOT_SHA" > "$R/system/etc/veradroid/aot/com.tencent.weread.eink/meta.txt"
printf 'd2-odex-payload' > "$R/system/etc/veradroid/aot/com.tencent.weread.eink/d2/base.odex"
printf 'd2-art-payload'  > "$R/system/etc/veradroid/aot/com.tencent.weread.eink/d2/base.art"
printf 'apk_sha256=%s\nboot_art_sha256=%s\n' "$APK_SHA" "$BOOT_SHA" > "$R/system/etc/veradroid/aot/com.tencent.weread.eink/d2/meta.txt"

: > "$LOGF"
slim_seed_aot
[ "$(cat "$SYS/data/app/com.tencent.weread.eink-2/oat/arm/base.odex")" = "d2-odex-payload" ] || { echo "FAIL: case 1 did not seed d2 odex"; exit 1; }
[ "$(cat "$SYS/data/app/com.tencent.weread.eink-2/oat/arm/base.art")" = "d2-art-payload" ] || { echo "FAIL: case 1 did not seed d2 art"; exit 1; }
grep -q "seeded pre-AOT com.tencent.weread.eink" "$LOGF" || { echo "FAIL: case 1 missing seeded log"; exit 1; }
echo "ok case 1: -2 dir seeded from d2/ offline seed"

# Case 2: -2 dir without d2 seed, but already has cloud AOT (speed-profile + base.art) -> silent skip, no noisy skip log
rm -rf "$R/system/etc/veradroid/aot/com.tencent.weread.eink/d2"
printf 'header\0compiler-filter\0speed-profile\0tail' > "$SYS/data/app/com.tencent.weread.eink-2/oat/arm/base.odex"
printf 'art-ok' > "$SYS/data/app/com.tencent.weread.eink-2/oat/arm/base.art"
: > "$LOGF"
slim_seed_aot
[ ! -s "$LOGF" ] || { echo "FAIL: case 2 should skip silently when cloud AOT already installed, got: $(cat "$LOGF")"; exit 1; }
echo "ok case 2: -2 dir with existing cloud AOT skips silently"

# Case 3: -2 dir without d2 seed and no compiled odex -> does NOT copy -1 odex, logs clear cloud-AOT message
rm -rf "$SYS/data/app/com.tencent.weread.eink-2/oat"
: > "$LOGF"
slim_seed_aot
[ ! -e "$SYS/data/app/com.tencent.weread.eink-2/oat/arm/base.odex" ] || { echo "FAIL: case 3 must not copy -1 odex to -2"; exit 1; }
grep -q "no offline -2 seed; cloud AOT will handle -2" "$LOGF" || { echo "FAIL: case 3 unexpected log: $(cat "$LOGF")"; exit 1; }
echo "ok case 3: -2 dir without d2 seed defers cleanly to cloud AOT"

# Case 4: -1 dir still seeds normally from root seed dir
rm -rf "$SYS/data/app/com.tencent.weread.eink-2"
mkdir -p "$SYS/data/app/com.tencent.weread.eink-1"
printf 'apk-v2-content' > "$SYS/data/app/com.tencent.weread.eink-1/base.apk"
: > "$LOGF"
slim_seed_aot
[ "$(cat "$SYS/data/app/com.tencent.weread.eink-1/oat/arm/base.odex")" = "d1-odex" ] || { echo "FAIL: case 4 did not seed -1 odex"; exit 1; }
echo "ok case 4: -1 dir seeds normally"

echo "PASS slim_aot_d2"
