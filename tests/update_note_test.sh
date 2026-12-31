#!/bin/sh
# 在线更新“正在连接更新服务器…”（#598，KPW4）：取清单时每次尝试都要更新面板上的提示（哪条线路、第几次），
# 小文件不再叠 curl 自带的重试（以前最坏 9 分钟屏幕不变），失败时把原因写出来。大文件（启动包）照旧带 --retry。
# 用法：sh tests/update_note_test.sh [要测的 sh]   全过返回 0
cd "$(dirname "$0")/.." || exit 2
SH=${1:-}; [ -n "$SH" ] || { busybox sh -c : 2>/dev/null && SH="busybox sh" || SH=sh; }
R=$(pwd); T=$(mktemp -d) || exit 2; trap 'rm -rf "$T"' EXIT
fails=0; ok() { echo "  ok   $*"; }; bad() { echo "  FAIL $*"; fails=$((fails + 1)); }
nl() { echo $(( $(wc -l < "$1" 2>/dev/null || echo 0) )); }   # macOS 的 wc 前面带空格
MU=$R/host/boot/lib/mini-update.sh
$SH -n "$MU" || bad "syntax"
mkdir -p $T/bin
# 假 curl：把参数记下来；按 $T/rc 里的一行一行返回退出码（用完了返回最后一个）；返回 0 时往 -o 的文件里写内容
cat > $T/bin/curl <<'EOC'
#!/bin/sh
echo "$*" >> "$FAKE_T/curl.args"
out=; prev=; for a in "$@"; do [ "$prev" = -o ] && out=$a; prev=$a; done
n=$(cat "$FAKE_T/n" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$FAKE_T/n"
rc=$(sed -n "${n}p" "$FAKE_T/rc"); [ -n "$rc" ] || rc=$(tail -1 "$FAKE_T/rc")
[ "$rc" = 0 ] && printf '{"build":"0.4.999"}' > "$out"
exit "$rc"
EOC
chmod 755 $T/bin/curl
run() { # <退出码序列，空格分开> <上限秒> -> 写 $T/notes（每次提示一行）、$T/curl.args、$T/ret
    rm -f $T/curl.args $T/n $T/notes $T/ret; printf '%s\n' $1 > $T/rc
    FAKE_T=$T PATH=$T/bin:$PATH $SH -c '
        . "'"$MU"'" 2>/dev/null
        mini_update_write_res() { echo "$1" >> "'"$T"'/notes"; }
        sleep() { :; }; t() { :; }
        _mu_co=; _mu_insec=
        _MU_NOTE="正在连接更新服务器…"
        [ "'"$2"'" -gt 30 ] && _MU_NOTE=
        _mu_fetch https://veradroid.wenjin.jp/static/mini-latest.json "'"$T"'/out.json" "'"$2"'"; echo "ret=$? last=$_MU_LAST_RC why=$(_mu_curl_why "$_MU_LAST_RC")" > "'"$T"'/ret"
    '
}
# 1 第一次（镜像）就成功
run "0" 30
grep -q '^ret=0 ' $T/ret && [ "$(nl $T/curl.args)" = 1 ] && ok "first try on the mirror succeeds: one curl call" || bad "first try: $(cat $T/ret) calls=$(wc -l < $T/curl.args)"
[ "$(cat $T/notes 2>/dev/null)" = "RUN|正在连接更新服务器…（镜像线路，第 1/2 次）" ] && ok "note says which line and which try" || bad "note: $(cat $T/notes 2>/dev/null)"
grep -q -- '--retry' $T/curl.args && bad "the 30 s manifest fetch still passes --retry to curl" || ok "no curl --retry for the small manifest fetch"
grep -q 'dl.wenjin.jp/static/mini-latest.json' $T/curl.args && ok "mirror first" || bad "mirror not tried first"
# 2 镜像两次都连不上，主站第二次成功
run "7 7 28 0" 30
grep -q '^ret=0 ' $T/ret && [ "$(nl $T/curl.args)" = 4 ] && ok "mirror fails twice, main succeeds on its 2nd try: 4 curl calls" || bad "failover: $(cat $T/ret) calls=$(wc -l < $T/curl.args)"
[ "$(sed -n 3p $T/notes)" = "RUN|正在连接更新服务器…（主线路，第 1/4 次）" ] && [ "$(sed -n 4p $T/notes)" = "RUN|正在连接更新服务器…（主线路，第 2/4 次）" ] && ok "notes follow the tries (mirror 1/2, 2/2, main 1/4, 2/4)" || bad "notes: $(tr '\n' ';' < $T/notes)"
# 3 六次都超时：失败，最后的原因能说成人话，总共不超过 6 次
run "28" 30
grep -q '^ret=1 last=28 why=超时' $T/ret && [ "$(nl $T/curl.args)" = 6 ] && [ "$(nl $T/notes)" = 6 ] && ok "all six tries time out: fails with a readable reason, 6 calls, 6 notes" || bad "all fail: $(cat $T/ret) calls=$(wc -l < $T/curl.args) notes=$(wc -l < $T/notes)"
grep -q '"ERR|连接更新服务器失败（$(_mu_curl_why "$_MU_LAST_RC")），请检查 Wi-Fi"' "$MU" && ok "the failure message carries the reason" || bad "failure message without the reason"
# 4 大文件（600 秒）照旧带 --retry，调用方没给提示就不写
run "0" 600
grep -q -- '--retry 2 --retry-delay 2' $T/curl.args && ok "large downloads keep curl --retry" || bad "large download lost --retry"
[ ! -s $T/notes ] && ok "no note when the caller did not ask for one (the boot package has its own percent line)" || bad "unexpected notes: $(cat $T/notes)"
# 5 数字字段：清单里的 boot_size 不带引号，要取得到（取不到就永远显示不出百分比）
printf '{\n  "build": "0.4.119",\n  "boot_size": 5397373,\n  "q": "12"\n}\n' > $T/m.json
got=$($SH -c '. "'"$MU"'" 2>/dev/null; echo "$(_mu_json_num boot_size "'"$T"'/m.json")/$(_mu_json_num q "'"$T"'/m.json")/$(_mu_json_num none "'"$T"'/m.json")/$(_mu_json_get build "'"$T"'/m.json")"')
[ "$got" = "5397373/12//0.4.119" ] && ok "unquoted and quoted numbers are read; missing key gives nothing; strings still work" || bad "json numbers: $got"
grep -q '_mu_boot_size=$(_mu_json_num "boot_size" "$_mu_manifest")' "$MU" && ok "the progress percent uses the number reader" || bad "boot_size still read with _mu_json_get"
# 6 这次更新里镜像不通、主线路通：下一个文件先走主线路；镜像没出问题时照旧先镜像
rm -f $T/curl.args $T/n $T/notes; printf '%s\n' 7 7 0 0 > $T/rc
FAKE_T=$T PATH=$T/bin:$PATH $SH -c '
    . "'"$MU"'" 2>/dev/null
    mini_update_write_res() { echo "$1" >> "'"$T"'/notes"; }
    sleep() { :; }; t() { :; }
    _mu_co=; _mu_insec=; _MU_NOTE="正在连接更新服务器…"
    _mu_fetch https://veradroid.wenjin.jp/static/mini-latest.json "'"$T"'/a.json" 30
    _MU_NOTE="正在下载系统更新包…"
    _mu_fetch https://veradroid.wenjin.jp/static/veradroid-mini-boot.tgz "'"$T"'/b.tgz" 600
    echo "bad=$_MU_MIR_BAD" > "'"$T"'/ret"
'
grep -q '^bad=1' $T/ret && ok "the mirror is remembered as down for this update" || bad "mirror flag: $(cat $T/ret)"
sed -n 4p $T/curl.args | grep -q 'https://veradroid.wenjin.jp/static/veradroid-mini-boot.tgz' && [ "$(nl $T/curl.args)" = 4 ] && ok "the next file goes to the main line first (no second wait on the dead mirror)" || bad "second file: $(sed -n 4p $T/curl.args | tr ' ' '\n' | grep http) calls=$(nl $T/curl.args)"
[ "$(tail -1 $T/notes)" = "RUN|正在下载系统更新包…（主线路，第 1/4 次）" ] && ok "the download step shows the line while still connecting" || bad "download note: $(tail -1 $T/notes)"
rm -f $T/curl.args $T/n $T/notes; printf '%s\n' 0 0 > $T/rc
FAKE_T=$T PATH=$T/bin:$PATH $SH -c '
    . "'"$MU"'" 2>/dev/null
    mini_update_write_res() { :; }; sleep() { :; }; t() { :; }
    _mu_co=; _mu_insec=
    _mu_fetch https://veradroid.wenjin.jp/static/mini-latest.json "'"$T"'/a.json" 30
    _mu_fetch https://veradroid.wenjin.jp/static/veradroid-mini-boot.tgz "'"$T"'/b.tgz" 600
'
[ "$(grep -c 'https://dl.wenjin.jp/' $T/curl.args)" = 2 ] && ok "a working mirror stays first for every file" || bad "mirror order changed: $(grep -c dl.wenjin.jp $T/curl.args) mirror calls"
[ $fails = 0 ] && echo "update_note_test: PASS" || echo "update_note_test: $fails FAILED"
exit $fails
