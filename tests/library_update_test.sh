#!/bin/sh
# 书库入口“VeraDroid Mini 更新”（#571）：boot/library-update.sh 的各种状态，和入口铺到书库、装 / 卸载时的接线。
# 用真的 lib/mini-update.sh（只把下载换成从本地目录拷），common.sh / fbink / lipc 是假的。
# 用法：sh tests/library_update_test.sh [要测的 sh]   全过返回 0
cd "$(dirname "$0")/.." || exit 2
SH=${1:-}; [ -n "$SH" ] || { busybox sh -c : 2>/dev/null && SH="busybox sh" || SH=sh; }
R=$(pwd); T=$(mktemp -d) || exit 2; trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "  ok   $*"; }
bad() { echo "  FAIL $*"; fails=$((fails + 1)); }
command -v sha256sum >/dev/null 2>&1 || { mkdir -p "$T/p"; printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$T/p/sha256sum"; chmod 755 "$T/p/sha256sum"; PATH=$PATH:$T/p; }
LU=host/boot/library-update.sh; E=VeraDroid-Mini-Update.sh
for f in $LU host/entries/$E; do $SH -n $f && ok "syntax $f" || bad "syntax $f"; done
cmp -s host/entries/$E host/boot/entries/$E && ok "entry copies identical" || bad "host/entries and host/boot/entries differ"

mk() { # 新环境：装着 old1（只读镜像模式，系统盘没挂），服务器上是 $1
    d=$T/e; rm -rf "$d"; mkdir -p "$d/vd/boot/lib" "$d/vd/bin" "$d/vd/entries" "$d/vd/state" "$d/vd/fonts" "$d/w" "$d/sys/data" "$d/srv/b/boot/lib" "$d/srv/b/entries" "$d/bin"
    : > "$d/mounts"; : > "$d/screen"; : > "$d/lipc"; : > "$d/img"; : > "$d/sys/system.sqsh"
    echo old1 > "$d/vd/build"; echo 'echo old' > "$d/vd/boot/veradroid.sh"; cp $LU "$d/vd/boot/"; : > "$d/vd/fonts/DroidSansFallback.ttf"
    printf '#!/bin/sh\n[ "$1" = -e ] && exit 0\nfor a; do :; done; printf "%%s\\n" "$a" >> "%s/screen"\n' "$d" > "$d/vd/bin/fbink"
    printf '#!/bin/sh\necho 0\n' > "$d/bin/lipc-get-prop"; printf '#!/bin/sh\necho "$*" >> "%s/lipc"\n' "$d" > "$d/bin/lipc-set-prop"
    chmod 755 "$d/vd/bin/fbink" "$d/bin/"*; : > "$d/vd/bin/vdminipanel"; chmod 755 "$d/vd/bin/vdminipanel"
    cat > "$d/vd/boot/lib/common.sh" <<X
SYS=$d/sys; W=$d/w; X=$d/w/kfb
grep -q " $d/sys " $d/mounts || { [ -f $d/nomount ] || { echo "/dev/loop1 $d/sys ext4 rw 0 0" >> $d/mounts; echo MOUNT >> $d/calls; }; }
storage_umount() { : > $d/mounts; echo UMOUNT >> $d/calls; }
X
    { cat host/boot/lib/mini-update.sh; printf '_mu_fetch() { echo "lock $(cat %s/vd/state/install.lock/phase)" >> %s/calls; [ -f %s/offline ] && return 1; cp "%s/srv/$(basename "${1%%%%\\?*}")" "$2"; }\n' "$d" "$d" "$d" "$d"; } > "$d/vd/boot/lib/mini-update.sh"
    echo 'echo new' > "$d/srv/b/boot/veradroid.sh"; echo 'a() { :; }' > "$d/srv/b/boot/lib/common.sh"; cp host/entries/*.sh "$d/srv/b/entries/"
    ( cd "$d/srv/b" && tar czf ../boot.tgz boot entries ); echo apk > "$d/srv/MiniStub.apk"
    printf '{"version":"0.1.0","build":"%s","boot_url":"https://veradroid.wenjin.jp/static/boot.tgz","boot_sha256":"%s","ministub_url":"https://veradroid.wenjin.jp/static/MiniStub.apk","ministub_sha256":"%s"}\n' \
        "$1" "$(sha256sum "$d/srv/boot.tgz" | cut -d' ' -f1)" "$(sha256sum "$d/srv/MiniStub.apk" | cut -d' ' -f1)" > "$d/srv/mini-latest.json"
}
run() {
    ( PATH=$d/bin:$PATH; export PATH; VD=$d/vd LU_W=$d/w LU_SYS=$d/sys LU_IMG=$d/img LU_STOPPID=$d/stop.pid LU_MOUNTS=$d/mounts LU_HOLD=0 $SH "$d/vd/boot/library-update.sh" ) </dev/null >"$d/out" 2>&1; rc=$?
}
has() { grep -q "$1" "$d/$2" 2>/dev/null; }
info() { cat "$d/out" "$d/screen" "$d/calls" "$d/vd/logs/library-update.log" 2>/dev/null; }
clean() { [ ! -d "$d/vd/state/install.lock" ] && [ ! -f "$d/vd/state/keepawake.orig" ]; }

echo "== not running"
mk new1; run
[ $rc = 0 ] && [ "$(cat $d/vd/build)" = new1 ] && has 'echo new' vd/boot/veradroid.sh && has 'old1 → new1' screen && ok "updated old1 -> new1, result on screen" || bad "update rc=$rc $(info)"
[ -f $d/sys/apks/MiniStub.apk ] && ok "read-only image not mounted: MiniStub goes to apks/" || bad "MiniStub $(info)"
[ "$(sed -n 1p $d/calls)" = MOUNT ] && [ "$(tail -n 1 $d/calls)" = UMOUNT ] && ok "system image mounted, then unmounted again" || bad "mounts $(cat $d/calls)"
[ ! -f $d/w/update.pending ] && clean && has 'preventScreenSaver 0' lipc && ok "no pending mark, lock and keep-awake released" || bad "cleanup $(ls $d/w $d/vd/state)"
has 'lock replace' calls && ok "install lock held while updating" || bad "lock $(cat $d/calls)"
cmp -s $d/vd/entries/$E host/entries/$E && ok "entry installed into entries/" || bad "entry in entries/"
mk new1; rm $d/sys/system.sqsh; : > $d/vd/system.sqsh; run
[ $rc = 0 ] && [ -f $d/sys/apks/MiniStub.apk ] && [ "$(cat $d/vd/build)" = new1 ] && ok "read-only image in the program dir: updated" || bad "vd sqsh $(info)"
mk new1; mkdir -p $d/sys/rootfs/system/priv-app; run
[ $rc = 0 ] && [ -f $d/sys/apks/MiniStub.apk ] && [ -f $d/sys/rootfs/system/priv-app/MiniStub/MiniStub.apk ] && ok "old ext4 /system plus image: MiniStub in both" || bad "both $(info)"
mk new1; rm $d/sys/system.sqsh; run
[ $rc = 1 ] && has 'echo old' vd/boot/veradroid.sh && [ "$(cat $d/vd/build)" = old1 ] && ok "no MiniStub place: stops before replacing anything" || bad "no place $(info)"
mk old1; mkdir -p $d/sys/apks; cp $d/srv/MiniStub.apk $d/sys/apks/; run
[ $rc = 0 ] && has '已经是最新版本' screen && has 'echo old' vd/boot/veradroid.sh && clean && ok "already up to date" || bad "uptodate $(info)"
mk new1; : > $d/offline; run
[ $rc = 1 ] && has '更新没有成功' screen && has 'Wi-Fi' screen && [ "$(cat $d/vd/build)" = old1 ] && has UMOUNT calls && clean && ok "offline: reason shown, nothing replaced, image unmounted" || bad "offline $(info)"
# 用户存储 noexec（开机后还没启动过 Mini）：装着的 fbink 原地跑不了，要拷到内存盘再跑，提示从第一屏起就是中文
mk old1; mkdir -p $d/sys/apks; cp $d/srv/MiniStub.apk $d/sys/apks/
printf '#!/bin/sh\ncase "$0" in */vd/bin/*) echo "Permission denied" >&2; exit 126 ;; esac\n[ "$1" = -e ] && exit 0\nfor a; do :; done; printf "%%s\\n" "$a" >> "%s/screen"\n' "$d" > "$d/vd/bin/fbink"
run
[ $rc = 0 ] && has '正在检查' screen && has '已经是最新版本' screen && ! has 'no usable fbink' vd/logs/library-update.log && ok "noexec storage: fbink copied to tmpfs, Chinese from the first screen" || bad "noexec $(info)"
ls /tmp/veradroid-mini-libupd.* >/dev/null 2>&1 && bad "temp dir with the fbink copy left behind" || ok "fbink copy removed afterwards"
mk new1; echo bad >> $d/srv/boot.tgz; run
[ $rc = 1 ] && has '校验失败' screen && has 'echo old' vd/boot/veradroid.sh && ok "bad download: nothing replaced" || bad "bad sha $(info)"
mk new1; : > $d/nomount; run
[ $rc = 1 ] && has '系统盘挂不上' screen && has 'echo old' vd/boot/veradroid.sh && ok "image cannot be mounted: nothing replaced" || bad "nomount $(info)"

echo "== frozen / running / closing"
mk new1; echo $$ > $d/w/pid; : > $d/w/frozen; echo "/dev/loop1 $d/sys ext4 rw 0 0" > $d/mounts; run
[ $rc = 0 ] && [ "$(cat $d/vd/build)" = new1 ] && [ -f $d/w/update.pending ] && ! has UMOUNT calls && has '重新启动一次' screen && clean && ok "frozen: updated, cold start next time, image stays mounted" || bad "frozen $(info)"
mk new1; echo $$ > $d/w/pid; run
[ $rc = 1 ] && has '正在运行' screen && [ ! -f $d/calls ] && clean && ok "running: refused" || bad "running $(info)"
mk new1; mkdir $d/w/starting; echo $$ > $d/w/starting/pid; run
[ $rc = 1 ] && has '正在运行' screen && [ ! -f $d/calls ] && ok "starting: refused" || bad "starting $(info)"
mk new1; sleep 3 & echo $! > $d/stop.pid; run
[ $rc = 0 ] && has '正在退出' screen && [ "$(cat $d/vd/build)" = new1 ] && ok "stop.sh running: waits, then updates" || bad "stop wait $(info)"

echo "== lock / damaged"
mk new1; mkdir $d/vd/state/install.lock; echo $$ > $d/vd/state/install.lock/pid; run
has '正在安装或更新' screen && [ -d $d/vd/state/install.lock ] && [ ! -f $d/calls ] && ok "another installer: leaves it alone" || bad "lock $(info)"
mk new1; mkdir $d/vd/state/install.lock; echo 999999 > $d/vd/state/install.lock/pid; run
[ "$(cat $d/vd/build)" = new1 ] && clean && ok "stale lock taken over" || bad "stale lock $(info)"
mk new1; printf 'a() {\n if then\n}\n' > $d/vd/boot/lib/common.sh; run
[ $rc = 1 ] && has '程序文件不完整' screen && ok "damaged library: says reinstall" || bad "damaged $(info)"

echo "== wiring"
F=host/boot/lib/framework.sh
awk '/^launcher_ensure\(\)/,/^}/' $F | grep -q '^    update_entry_ensure ' && ok "launcher_ensure places the entry" || bad "launcher_ensure"
f=$T/f; mkdir -p $f/vd/boot/entries $f/vd/entries; cp host/entries/$E $f/vd/boot/entries/; echo stale > $f/vd/entries/$E
( VD=$f/vd; t() { echo "$*"; }; eval "$(awk '/^update_entry_ensure\(\)/,/^}/' $F)"; update_entry_ensure ) >/dev/null 2>&1
cmp -s $f/vd/entries/$E host/entries/$E && [ "$(ls $f/vd/entries | wc -l | tr -d ' ')" = 1 ] && ok "stale entry refreshed" || bad "update_entry_ensure"
for g in host/boot/uninstall.sh host/manager/veradroid-mini-manager.sh installer/VeraDroid-Mini-Uninstall.sh installer/bootstrap-mini.sh builder/pack-mini.sh builder/mk-mini-ota.sh; do
    grep -q "$E" $g && ok "$g handles the entry" || bad "$g"; $SH -n $g || bad "syntax $g"; done
[ $fails = 0 ] && echo "all passed" || echo "FAILED: $fails"
exit $fails
