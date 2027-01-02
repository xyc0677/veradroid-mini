#!/bin/sh
# #846：Kindle 黑夜模式（epdcMode=Y8INV）进 Android 时切掉、回来还原；白天模式不碰
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT; mkdir -p "$T/bin" "$T/fw"
printf '#!/bin/sh\ncat %s/mode\n' "$T" > "$T/bin/lipc-get-prop"; printf '#!/bin/sh\necho "$3" > %s/mode; echo "$3" >> %s/sets\n' "$T" "$T" > "$T/bin/lipc-set-prop"
chmod 755 "$T"/bin/*; PATH=$T/bin:$PATH
for f in host/boot/lib/framework.sh; do
    . "$PWD/$f"; t() { :; }; _fw_tmo() { shift; "$@"; }; FWD=$T/fw
    F() { echo "FAIL $f: $*"; exit 1; }
    echo Y8 > "$T/mode"; : > "$T/sets"; fw_night_off; fw_night_restore; [ ! -s "$T/sets" ] || F "touched although dark mode is off"
    echo Y8INV > "$T/mode"; fw_night_off; [ "$(cat "$T/mode")" = Y8 ] && [ -f "$FWD/epdc.inv" ] || F "not switched off"
    fw_night_restore; [ "$(cat "$T/mode")" = Y8INV ] && [ ! -e "$FWD/epdc.inv" ] || F "not restored"
done
echo PASS
