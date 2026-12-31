#!/bin/sh
# 安装标记（$W/installing）从检查安装包之前就写；完整的安装包偶发“读不出签名”时重试、留到下次开机；失败原因给提示页
cd "$(dirname "$0")/.." || exit 1
fail=0; is() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: [$2] != [$3]"; fail=1; fi; }
T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/w" "$T/x/ctl" "$T/sys/data/local/tmp" "$T/apks"; echo "$$ x" > "$T/stat"
W=$T/w X=$T/x SYS=$T/sys LOG=$T/log SINGLE_APP=com.a.b
sed "s#/proc/self/stat#$T/stat#g" host/boot/lib/afterboot.sh > "$T/ab.sh"; . "$T/ab.sh"
t() { echo "$*" >> "$T/log"; }; notice() { :; }; sleep() { :; }; ensure_installd_dirs() { :; }; pkg_installed() { return 1; }
apk_size() { wc -c < "$1" | tr -d ' '; }; single_app_vc() { :; }; apk_aot_reset() { :; }
mini_apk_scan_dirs() { echo "$T/apks"; }
stat() { echo 1; }
mk() { { printf 'PK\003\004'; dd if=/dev/zero bs=1024 count=4 2>/dev/null; [ "$1" = cut ] || printf 'PK\005\006xxxxxxxxxxxxxxxxxx'; } > "$T/apks/w.apk"; }
apk_precheck() { [ -f "$W/installing" ] && echo yes > "$T/mark_at_check"; return 1; }
NC='Failure [INSTALL_PARSE_FAILED_NO_CERTIFICATES: Failed to collect certificates]'
# 1. 检查时标记已经在；第一次读不出签名、第二次成功
mk ok; echo 0 > "$T/n"
adb_sh() { case "$1" in *"pm install"*) n=$(($(cat "$T/n") + 1)); echo $n > "$T/n"; [ $n -ge ${OKAT:-2} ] && echo Success || echo "$NC" ;; esac; }
( mini_rescan_apks )
is "检查安装包时标记已写" "$(cat "$T/mark_at_check" 2>/dev/null)" yes
is "原地再试一次就装上" "$(cat "$T/n") $(ls "$T/apks")" "2 "
is "装完标记清掉" "$(ls "$W") $(ls "$X/ctl")" " "
# 2. 一直读不出签名、包是完整的：不改名，页面有原因
mk ok; echo 0 > "$T/n"; OKAT=99; ( mini_rescan_apks )
is "完整的包留着" "$(ls "$T/apks")" w.apk
case "$(cat "$X/ctl/install.err" 2>/dev/null)" in *完整*重启*) echo "ok: 页面原因" ;; *) echo "FAIL: 页面原因"; fail=1 ;; esac
# 3. 包本身缺尾巴：和以前一样改名，页面有原因
mk cut; echo 0 > "$T/n"; ( mini_rescan_apks )
is "缺尾巴的包改名、不重试" "$(cat "$T/n") $(ls "$T/apks" | tr '\n' ' ')" "1 w.apk.failed w.apk.failed.txt "
is "页面原因有内容" "$([ -s "$X/ctl/install.err" ] && echo 1)" 1
# 4. 开机后流程和命令安装：标记写在检查前面
o=$(awk '/^after_boot\(\)/{p=1} p&&/mini_preinstall_apk_pending && mini_installing_flag_set/&&!a{a=NR} p&&/> \$W\/booted/&&!b{b=NR} END{print (a&&b&&a<b)?1:0}' host/boot/lib/afterboot.sh); is "开机完成就写标记" "$o" 1
o=$(awk '/alive \$W\/installing \|\| echo/{a=NR} /bad=\$\(apk_precheck "\$_hpath"\)/{b=NR} END{print (a&&b&&a<b)?1:0}' host/boot/lib/cmd.sh); is "点安装就写标记" "$o" 1
exit $fail
