#!/bin/sh
# 两个 KUAL 插件的版本号文件 rev：
#   installer/kual/extensions/VeraDroid-Mini/rev        插件 VeraDroid-Mini
#   host/manager/kual/veradroid-mini-manager/rev        管理插件（打包时还要带上 host/manager/veradroid-mini-manager.sh）
# 第一栏是数字（年月日 + 两位序号），Kindle 上按它决定要不要用启动包带的插件换掉装着的（framework.sh kual_plugin_ensure）；
# 第二栏是插件其余文件的校验值。改了插件却没改 rev，装着旧插件的用户就收不到这次改动，所以这里拦住：
#   sh tests/kual_rev_test.sh --print   算出两个插件现在该写的校验值；数字自己加大
cd "$(dirname "$0")/.." || exit 2
K=installer/kual/extensions/VeraDroid-Mini
M=host/manager/kual/veradroid-mini-manager
MS=host/manager/veradroid-mini-manager.sh
# 校验值：按打进包里的相对路径排序，路径和内容一起算
sum_of() { # 插件目录 [额外放进插件根目录的文件]
    { ( cd "$1" && find . -type f ! -name rev | sed 's#^\./##' ); [ -n "${2:-}" ] && echo "${2##*/}"; } | LC_ALL=C sort | while IFS= read -r f; do
        echo "$f"; if [ -f "$1/$f" ]; then cat "$1/$f"; else cat "$2"; fi
    done | cksum | awk '{print $1}'
}
sk=$(sum_of "$K"); sm=$(sum_of "$M" "$MS")
[ "${1:-}" = --print ] && { echo "$K/rev: $sk"; echo "$M/rev: $sm"; exit 0; }
fail=0
F() { echo "FAIL $*"; fail=1; }
chk() { # 目录 校验值
    [ -f "$1/rev" ] || { F "$1/rev missing"; return; }
    set -- "$1" "$2" $(head -n 1 "$1/rev")
    case "$3" in ''|*[!0-9]*) F "$1/rev: first field must be a number (got '$3')" ;; esac
    [ "${#3}" = 10 ] || F "$1/rev: use YYYYMMDDNN (got '$3')"
    [ "$4" = "$2" ] || F "$1 changed (checksum $2, rev says '$4'): raise the number in $1/rev and write the new checksum (sh tests/kual_rev_test.sh --print)"
}
chk "$K" "$sk"; chk "$M" "$sm"

# kual_plugin_ensure：没装插件不建；rev 更新才换；装着的更新不换回去；脚本坏了不换
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
FW=host/boot/lib/framework.sh
awk '/^launcher_ensure\(\)/,/^}/' $FW | grep -q '^    kual_plugin_ensure ' || F "launcher_ensure should call kual_plugin_ensure"
mk() { rm -rf "$T/vd" "$T/ext"; mkdir -p "$T/vd/boot/kual" "$T/ext"; cp -R "$K" "$T/vd/boot/kual/VeraDroid-Mini"
       cp -R "$M" "$T/vd/boot/kual/veradroid-mini-manager"; cp "$MS" "$T/vd/boot/kual/veradroid-mini-manager/"; }
run() { ( VD=$T/vd; FW_KUAL_EXT=$T/ext; t() { echo "$*" >> "$T/log"; }
          eval "$(awk '/^_kual_sync\(\)/,/^}/' $FW)"; eval "$(awk '/^kual_plugin_ensure\(\)/,/^}/' $FW)"; kual_plugin_ensure ); }
same() { ( cd "$1" && find . -type f ) | while IFS= read -r f; do cmp -s "$1/$f" "$2/$f" || echo "$f"; done; }
E=$T/ext/VeraDroid-Mini; EM=$T/ext/veradroid-mini-manager
mk; run; { [ -e "$E" ] || [ -e "$EM" ]; } && F "must not create a plugin for users who never installed it"
mk; mkdir -p "$E"; echo '{}' > "$E/menu.json"; echo old > "$E/stop.sh"; echo keep > "$E/restore-entry.sh"
: > "$T/log"; run
[ -z "$(same "$T/vd/boot/kual/VeraDroid-Mini" "$E")" ] || F "old plugin without rev: not refreshed: $(same "$T/vd/boot/kual/VeraDroid-Mini" "$E" | tr '\n' ' ')"
[ -x "$E/update.sh" ] || F "refreshed scripts should be executable"
[ "$(cat "$E/restore-entry.sh")" = keep ] || F "extra files in the installed plugin must stay"
grep -q 'kual: VeraDroid-Mini plugin refreshed (rev none -> ' "$T/log" || F "refresh should be logged: $(cat "$T/log")"
[ -e "$EM" ] && F "refreshing one plugin must not create the other"
find "$T/ext" -name '*tmp*' | grep -q . && F "temp files left behind"
echo old > "$E/stop.sh"; run
[ "$(cat "$E/stop.sh")" = old ] || F "same rev: nothing should be copied"
echo "9999999999 x" > "$E/rev"; echo newer > "$E/start.sh"; run
[ "$(cat "$E/start.sh")" = newer ] || F "a newer installed plugin must not be replaced by the bundled one"
mk; mkdir -p "$E"; echo '{}' > "$E/menu.json"; echo 'if then' > "$T/vd/boot/kual/VeraDroid-Mini/start.sh"; run
[ -f "$E/stop.sh" ] && F "a bundled plugin that does not parse must not be copied"
mk; mkdir -p "$E"; echo '{}' > "$E/menu.json"; rm -f "$T/vd/boot/kual/VeraDroid-Mini/rev"; run
[ -f "$E/stop.sh" ] && F "no rev in the bundle (old boot package): leave the plugin alone"
# 管理插件：有 bin/ 子目录和根目录的管理器脚本；装着的是 1.0.0 那种只有 menu.json + bin 的老包
mk; mkdir -p "$EM"; echo '{}' > "$EM/menu.json"; : > "$T/log"; run
[ -z "$(same "$T/vd/boot/kual/veradroid-mini-manager" "$EM")" ] || F "manager plugin not refreshed: $(same "$T/vd/boot/kual/veradroid-mini-manager" "$EM" | tr '\n' ' ')"
{ [ -x "$EM/bin/veradroid-mini-manager.sh" ] && [ -x "$EM/veradroid-mini-manager.sh" ]; } || F "manager plugin scripts should be executable"
grep -q 'kual: veradroid-mini-manager plugin refreshed' "$T/log" || F "manager refresh should be logged: $(cat "$T/log")"
[ -e "$E" ] && F "refreshing the manager plugin must not create VeraDroid-Mini"
mk; mkdir -p "$EM"; echo '{}' > "$EM/menu.json"; echo 'if then' > "$T/vd/boot/kual/veradroid-mini-manager/bin/veradroid-mini-manager.sh"; run
[ -f "$EM/veradroid-mini-manager.sh" ] && F "a manager plugin whose wrapper does not parse must not be copied"
# 打包脚本都把两个插件放进启动包，摆法和官网的插件包一样
for b in builder/mk-mini-ota.sh builder/pack-mini.sh; do
    grep -q 'boot/kual/VeraDroid-Mini"' $b && grep -q 'veradroid-mini-manager.sh" "$[A-Z_a-z]*/boot/kual/veradroid-mini-manager/veradroid-mini-manager.sh"' $b || F "$b should pack both plugins into boot/kual"
done
[ "$fail" = 0 ] && echo "PASS kual_rev_test"
exit "$fail"
