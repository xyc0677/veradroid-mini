#!/bin/sh
# 按程序内容认预编译包（aot_dex_sha / aot_dex_twin / aot_fetch_pkg，slim.sh），不需要设备：
#  1 只差渠道标记（zip 里多一个文件）的安装包：整个文件 sha256 不同、dex 一样，照样装上索引里那一份
#  2 dex 不一样：不装，记一次 miss，日志写出 dex
#  3 索引没登记 dex_sha256（老索引）：和以前一样，不去算 dex
#  4 同一个安装包只算一次 dex；读不全时不算也不记
# 用法：sh tests/aot_dex_twin_test.sh   全过返回 0
cd "$(dirname "$0")/.." || exit 2
command -v python3 >/dev/null && command -v unzip >/dev/null || { echo "SKIP"; exit 0; }
T=$(mktemp -d) || exit 2; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
command -v sha256sum >/dev/null 2>&1 || { printf '#!/bin/sh\nshasum -a 256 "$@"\n' > "$T/bin/sha256sum"; chmod +x "$T/bin/sha256sum"; }
RU=$(command -v unzip)
# 设备上的 unzip -l 和这里的列格式不同，取最后一列都一样；顺手数调用次数
printf '#!/bin/sh\necho x >> "%s/unzip.n"\n[ -f "%s/unzip.bad" ] && [ "$1" = -p ] && exit 1\nexec "%s" "$@"\n' "$T" "$T" "$RU" > "$T/bin/unzip"; chmod +x "$T/bin/unzip"
PATH="$T/bin:$PATH"; export PATH
python3 - "$T" <<'P'
import sys,zipfile
T=sys.argv[1]
def mk(n,dexes,extra):
    with zipfile.ZipFile(f"{T}/{n}","w",zipfile.ZIP_DEFLATED) as z:
        for k,v in dexes: z.writestr(k,v)
        for k in extra: z.writestr(k,k*9)
d=[("classes.dex",b"A"*70000),("classes2.dex",b"B"*5000),("classes10.dex",b"C"*300)]
mk("ref.apk",d,["AndroidManifest.xml"])
mk("chan.apk",[d[2],d[0],d[1]],["AndroidManifest.xml","META-INF/channel_x","assets/classes3.dex"])   # 换渠道、换顺序
mk("other.apk",[d[0],("classes2.dex",b"X"*5000),d[2]],["AndroidManifest.xml"])
P
sha() { sha256sum "$1" | cut -d' ' -f1; }
fail() { echo "FAIL ($L): $*"; [ -f "$T/log" ] && cat "$T/log"; exit 1; }
PK=com.tencent.weread.eink
for L in host/boot; do (
    R=$T/r; SYS=$T/sys; W=$T/w; t() { echo "$*" >> "$T/log"; }
    rm -rf "$R" "$SYS" "$W" "$T/log" "$T/unzip.n" "$T/unzip.bad"; mkdir -p "$R/system/framework/arm" "$SYS/data/app/$PK-1" "$W" "$T/pk"
    printf boot > "$R/system/framework/arm/boot.art"; BS=$(sha "$R/system/framework/arm/boot.art"); RS=$(sha "$T/ref.apk")
    . "$L/lib/slim.sh" >/dev/null 2>&1
    app_dir() { echo "$PK-1"; }
    df() { printf 'fs 1 1 9999999 1 /\nfs 1 1 9999999 1 /\n'; }; chown() { :; }
    printf odex > "$T/pk/base.odex"; printf art > "$T/pk/base.art"; printf 'apk_sha256=%s\nboot_art_sha256=%s\n' "$RS" "$BS" > "$T/pk/meta.txt"
    tar -czf "$T/pk.tgz" -C "$T/pk" base.odex base.art meta.txt; TS=$(sha "$T/pk.tgz")
    DS=$(aot_dex_sha ref.test "$T/ref.apk" x)
    [ "${#DS}" = 64 ] || fail "dex sha of the reference apk: '$DS'"
    idx() { # 1 = 带 dex_sha256
        printf '{\n  "entries": [\n    {\n      "pkg": "other.app",\n      "apk_sha256": "%s",\n      "dex_sha256": "%s"\n    },\n    {\n      "tag": "weread-212",\n      "pkg": "%s",\n      "apk_sha256": "%s",\n%s\n      "bootart_sha256": "%s",\n      "url": "https://x/y.tgz",\n      "sha256": "%s",\n      "odex_size": 4,\n      "art_size": 3\n    }\n  ]\n}\n' \
            0000 "$DS" "$PK" "$RS" "$([ "$1" = 1 ] && printf '      "dex_sha256": "%s",' "$DS")" "$BS" "$TS" | if [ "$1" = 1 ]; then cat; else grep -v dex_sha256; fi > "$T/idx.json"; rm -f "$W/aot-index.json"
    }
    curl() { cf=$T/pk.tgz; while [ $# -gt 0 ]; do case "$1" in *aot-index.json) [ "$cf" = "$T/pk.tgz" ] && [ "$1" != "${1#http}" ] && cf=$T/idx.json ;; -o) cp "$cf" "$2"; return 0 ;; esac; shift; done; }
    A=$SYS/data/app/$PK-1; put() { cp "$T/$1" "$A/base.apk"; rm -rf "$A/oat" "$W"/aot.miss.* "$T/log" "$T/unzip.n"; }
    # 1
    idx 1; put chan.apk; [ "$(sha "$A/base.apk")" != "$RS" ] || fail "test setup: channel apk equals the reference"
    aot_fetch_pkg $PK || fail "same dex, other channel: not installed"
    [ "$(cat "$A/oat/arm/base.odex")" = odex ] && grep -q "has the same dex as" "$T/log" || fail "same dex: odex / log"
    # 4 第二次不再解压
    rm -rf "$A/oat"; rm -f "$T/unzip.n"; aot_fetch_pkg $PK || fail "second run"; [ ! -f "$T/unzip.n" ] || fail "dex hashed again for the same apk"
    # 2
    put other.apk; aot_fetch_pkg $PK && fail "different dex installed"
    [ ! -e "$A/oat/arm/base.odex" ] && [ -s "$W/aot.miss.$PK" ] && grep -q "is not in the index" "$T/log" || fail "different dex: miss / log"
    grep -q "^$(sha "$A/base.apk"):$BS\$" "$W/aot.miss.$PK" || fail "miss key is not the installed apk"
    rm -f "$T/unzip.n" "$T/log"; aot_fetch_pkg $PK && fail "miss ignored"; [ ! -f "$T/log" ] || fail "miss did not short-circuit"
    # 原版照旧，不解压
    put ref.apk; aot_fetch_pkg $PK || fail "reference apk"; [ ! -f "$T/unzip.n" ] || fail "reference apk was unzipped"
    # 3
    idx 0; put chan.apk; aot_fetch_pkg $PK && fail "old index matched"; [ ! -f "$T/unzip.n" ] || fail "old index: dex hashed"
    # 读不全
    idx 1; put chan.apk; rm -f "$SYS/data/.vd-dexsha"; : > "$T/unzip.bad"; aot_fetch_pkg $PK && fail "partial read matched"
    ! grep -q "^$PK " "$SYS/data/.vd-dexsha" 2>/dev/null || fail "partial read was cached"
    # 开机同步 / 检查更新走的那一条（mini-update.sh 的 mini_update_sync_aot）：清单 mini-latest.json
    . "$L/lib/mini-update.sh" >/dev/null 2>&1
    mini_update_write_res() { :; }; _mu_valid_url() { [ -n "$1" ]; }; uname() { echo 4.9.77; }
    _mu_fetch() { cp "$T/pk.tgz" "$2"; }
    man() { { echo '{'; printf '  "aot_212_apk_sha256": "%s",\n' "$RS"; [ "$1" = 1 ] && printf '  "aot_212_dex_sha256": "%s",\n' "$DS"; printf '  "aot_212_k49_url": "https://x/y.tgz",\n  "aot_212_k49_sha256": "%s"\n}\n' "$TS"; } > "$T/man.json"; }
    rm -f "$T/unzip.bad"; mkdir -p "$T/dl"
    man 1; put chan.apk; mini_update_sync_aot "$T/man.json" "$T/dl"
    [ "$(cat "$A/oat/arm/base.odex" 2>/dev/null)" = odex ] && grep -q "has the same dex as build 212" "$T/log" || fail "mini-update: same dex not installed"
    rm -rf "$A/oat"; rm -f "$T/unzip.n"; mini_update_sync_aot "$T/man.json" "$T/dl"; [ -s "$A/oat/arm/base.odex" ] && [ ! -f "$T/unzip.n" ] || fail "mini-update: dex hashed twice"
    put other.apk; mini_update_sync_aot "$T/man.json" "$T/dl"; [ ! -e "$A/oat/arm/base.odex" ] && grep -q "is not a build we have AOT for, dex " "$T/log" || fail "mini-update: different dex"
    man 0; put chan.apk; mini_update_sync_aot "$T/man.json" "$T/dl"; [ ! -e "$A/oat/arm/base.odex" ] && [ ! -f "$T/unzip.n" ] && grep -q "is not a build we have AOT for (left" "$T/log" || fail "mini-update: old manifest"
    echo "ok $L"
) || exit 1; done
echo "PASS aot-dex-twin"
