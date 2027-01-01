#!/bin/sh
# #837–#840：PW6 镜像里的以太网服务报“以太网”，微信读书自动下载只认 Wi-Fi。ethwifi_prepare：认得的镜像才绑补丁版；
# 别的镜像不动；包坏了 / 绑不上就照原样启动；ETH_WIFI=0 拆掉；已经绑着不重复绑。
cd "$(dirname "$0")/.." || exit 2
fail=0; F() { echo "FAIL: $*"; fail=1; }
C=host/boot/lib/container.sh; Z=host/bin/ethernet-service-wifi.odex.gz
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
sed -n '/^ETHWIFI_O=/,/^}$/p' $C > $T/c1; awk '/^ethwifi_md5\(\)/{print; next} /^ethwifi_prepare\(\) \{/{f=1} f{print} f&&/^}/{exit}' $C > $T/fn.sh; grep '^ETHWIFI_' $C > $T/var.sh
. $T/var.sh; . $T/fn.sh
[ "$(gunzip -c $Z | md5sum | cut -c1-32)" = "$ETHWIFI_NEW" ] || F "随包文件的 md5 和脚本里写的不一致"
gunzip -c $Z > $T/new.odex; grep -q WIFI $T/new.odex || F "随包文件里没有 WIFI"
[ "$(wc -c < $T/new.odex)" = 90592 ] || F "长度不对"
awk '/^container_start\(\) \{/{f=1} f&&/ethwifi_prepare/{e=NR} f&&/appdata_owner_fix/{a=NR; exit} END{exit !(e && a && e<a)}' $C || F "container_start 没有在启动前调用"
VD=$T/vd; SYS=$T/sys; R=$T/r; VD_MOUNTS=$T/mounts; mkdir -p $VD/bin $SYS $R/system/framework/oat/arm; cp $Z $VD/bin/; : > $VD_MOUNTS
O=$R/$ETHWIFI_O; echo image > $O; REAL=$ETHWIFI_ORIG
t() { echo "$*" >> $T/log; }
mount() { echo "mount $*" >> $T/m; [ "$1" = --bind ] && [ -z "$MFAIL" ] && { cp "$2" "$3"; echo "x $3 ext3" >> $VD_MOUNTS; }; [ -z "$MFAIL" ]; }
umount() { echo "umount $*" >> $T/m; : > $VD_MOUNTS; }
r() { : > $T/m; : > $T/log; ethwifi_prepare; }
ETHWIFI_ORIG=$REAL; r; [ -s $T/m ] && F "不认得的镜像也动了"
ETHWIFI_ORIG=$(ethwifi_md5 $O); MFAIL=1; r; [ "$(cat $O)" = image ] && grep -q "image copy kept" $T/log || F "绑不上时没有照原样"
MFAIL=; echo junk > $VD/bin/ethernet-service-wifi.odex.gz; rm -f $SYS/ethwifi.odex; r; [ -s $T/m ] && F "包坏了还去绑"; [ -e $SYS/ethwifi.odex.new ] && F "留下了半截文件"
cp $Z $VD/bin/; r; [ "$(ethwifi_md5 $O)" = $ETHWIFI_NEW ] && grep -q "apps see Wi-Fi" $T/log || F "没有绑上补丁版"
r; [ -s $T/m ] && F "已经绑着又绑一次"
ETH_WIFI=0; r; grep -q "^umount" $T/m && [ ! -e $SYS/ethwifi.odex ] || F "ETH_WIFI=0 没有拆掉"
[ $fail = 0 ] && echo "=== eth_wifi_test: PASS ===" || { echo "=== eth_wifi_test: FAIL ==="; exit 1; }
