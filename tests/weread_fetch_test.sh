#!/bin/sh
# 提示页“联网下载微信读书”（weread_fetch）：下载 → 核对 → 放进 apks → 走安装；各种失败都有原因、不留半截文件
cd "$(dirname "$0")/.." || exit 1
fail=0; is() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: [$2] != [$3]"; fail=1; fi; }
has() { case "$2" in *"$3"*) echo "ok: $1" ;; *) echo "FAIL: $1: [$2] lacks [$3]"; fail=1 ;; esac; }
T=$(mktemp -d) || exit 1; trap 'rm -rf "$T"' EXIT
grep -q '^        weread_fetch)' host/boot/lib/cmd.sh && echo "ok: 命令已接上" || { echo "FAIL: cmd.sh"; fail=1; }
W=$T/w X=$T/x SYS=$T/sys VD=$T/b/veradroid-mini LOG=$T/log MINI_BASE=$T/b
. host/boot/lib/mini-update.sh
t() { echo "$*" >> "$T/log"; }
sleep() { command sleep 0.05; }
mini_installing_flag_set() { echo 1 > "$X/ctl/installing.apk"; }
mini_rescan_apks() { ls "$T/b/veradroid-mini/apks" > "$T/scanned"; [ -f "$X/ctl/installing.apk" ] && echo flag >> "$T/scanned"; }
df() { printf 'Filesystem 1024-blocks Used Available Capacity Mounted\nx 1 1 %s 1%% /\n' "${FREE:-900000}"; }
echo APKDATA > "$T/good"; SHA=$(sha256sum "$T/good" | cut -d' ' -f1)
_mu_fetch() { # url out max
    echo "$1" >> "$T/urls"
    case "$1" in
        *.json) [ "${NET:-1}" = 1 ] || { _MU_LAST_RC=7; return 1; }
                printf '{\n "weread_url": "%s",\n "weread_sha256": "%s"\n}\n' "${URL:-https://veradroid.wenjin.jp/static/w.apk?v=1}" "$SHA" > "$2" ;;
        *) echo part > "$2.part"; command sleep 0.3; cat "$X/ctl/weread.dl" > "$T/progress"; rm -f "$2.part"
           [ "${DL:-1}" = 1 ] || { _MU_LAST_RC=28; return 1; }
           if [ "${BAD:-0}" = 1 ]; then echo broken > "$2"; else cp "$T/good" "$2"; fi ;;
    esac
}
new() { rm -rf "$T/w" "$T/x" "$T/b" "$T/scanned" "$T/progress" "$T/urls"; mkdir -p "$T/w" "$T/x/ctl" "$T/b/veradroid-mini"; }
left() { ls "$T/w" "$T/b/veradroid-mini" "$T/b/veradroid-mini/apks" | grep -E 'pid|installing|wr-dl|\.apk' | tr '\n' ' '; }
new; ( weread_fetch ); is "下好并交给安装" "$(tr '\n' ' ' < "$T/scanned")" "weread.apk flag "
has "下载中有进度" "$(cat "$T/progress")" "RUN|已下载"; is "进度文件清掉" "$(ls "$T/x/ctl")" installing.apk
new; ( NET=0; weread_fetch ); has "没网有原因" "$(cat "$T/x/ctl/weread.dl")" "ERR|连不上下载服务器"; is "没网不留东西" "$(left)" ""
new; ( DL=0; weread_fetch ); has "下到一半有原因" "$(cat "$T/x/ctl/weread.dl")" "ERR|没有下载完"; is "半截不留" "$(left)" ""
new; ( BAD=1; weread_fetch ); has "内容不对不安装" "$(cat "$T/x/ctl/weread.dl")" "ERR|下载的文件不完整"; is "坏文件不留" "$(left)$(cat "$T/scanned" 2>/dev/null)" ""
new; ( URL=http://evil.example/w.apk; weread_fetch ); has "只认自己的下载站" "$(cat "$T/x/ctl/weread.dl")" "ERR|服务器上的下载信息不对"; is "没去别处下" "$(grep -c evil "$T/urls")" 0
new; ( FREE=50000; weread_fetch ); has "空间不够先说" "$(cat "$T/x/ctl/weread.dl")" "只有 48 MB"; is "空间不够不联网" "$(ls "$T/urls" 2>/dev/null)" ""
new; echo $$ > "$T/w/weread.dl.pid"; ( weread_fetch ); is "连点两下只下一份" "$(ls "$T/urls" 2>/dev/null)" ""
[ $fail = 0 ] && echo "weread_fetch_test: ok"; exit $fail
