#!/bin/sh
# KUAL 插件 / 管理器外壳每点一次都在 veradroid-mini-kual.log 里留下几行（#411：KO3 5.16.1 上点了就“闪退”，官网没有任何日志）。
# 在电脑上模拟 KUAL 不是 root 的几种情况，用能找到的每种 sh（sh / dash / busybox ash）各跑一遍：
#  - 一个 su 都没有：记下“没有 root”，退出码 1
#  - su 能跑但不给 root（id -u 不是 0）：记下这个 su 给的 uid，跳过，最后“没有 root”
#  - 坏 su 在前、好 su 在后：记下两次尝试、用哪个 su 重跑、重跑后的那次点击（su_env=1）；退出码原样带回
#  - 日志超过 64 KB 只留最后 300 行
# 只跑到“需要 root”/“没装”为止，不碰下载、安装、卸载（那些分支不受这次改动影响，manager_test.sh 已覆盖 su 逻辑本身）。
cd "$(dirname "$0")/.." || exit 2
fail=0; pass=0
ok() { pass=$((pass + 1)); }
F() { echo "FAIL [$SHN] $*"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
K=installer/kual/extensions/VeraDroid-Mini
KBIN=host/manager/kual/veradroid-mini-manager/bin/veradroid-mini-manager.sh
SULIST='/var/local/mkk/su /var/local/kmc/bin/su /var/local/kmc/kindlehf/bin/su /usr/bin/su /bin/su'

if [ "$(id -u)" = 0 ]; then echo "SKIP kual_log_test: needs a non-root user"; exit 0; fi

# 假 su：wsuok 给“root”（FAKE_UID=0），wsunr 能跑但 id -u 还是普通用户，wsufail 直接失败
printf '#!/bin/sh\n[ "$1" = -c ] || exit 1\nFAKE_UID=0 exec sh -c "$(printf %%s "$2" | sed "s/id -u/echo 0/")"\n' > "$T/wsuok"
printf '#!/bin/sh\n[ "$1" = -c ] || exit 1\nexec sh -c "$2"\n' > "$T/wsunr"
printf '#!/bin/sh\nexit 1\n' > "$T/wsufail"
chmod +x "$T/wsuok" "$T/wsunr" "$T/wsufail"

# 拷一份，su 候选换成假的、sleep 去掉、id -u 判断可被 FAKE_UID 覆盖
mk() { # 源文件 目标 su 列表
    sed -e "s#$SULIST#$3#" -e 's/^\( *\)sleep [0-9]*$/\1:/' -e 's/sleep 6; exit 1/exit 1/' \
        -e 's/"$(id -u 2>\/dev\/null)" != 0/"${FAKE_UID:-$(id -u)}" != 0/' "$1" > "$2"
}

shells=sh
command -v dash >/dev/null 2>&1 && shells="$shells dash"
command -v busybox >/dev/null 2>&1 && busybox sh -c : 2>/dev/null && shells="$shells busybox"

for SHN in $shells; do
    case "$SHN" in busybox) SHC="busybox sh" ;; *) SHC=$SHN ;; esac
    for k in install start repair uninstall stop update; do
        # 1. 一个 su 都没有
        L=$T/$SHN-$k-1.log; rm -f "$L"
        mk "$K/$k.sh" "$T/$k.sh" "$T/nosuchsu"
        VD_KUAL_LOG=$L $SHC "$T/$k.sh" </dev/null >/dev/null 2>&1; rc=$?
        [ "$rc" = 1 ] && ok || F "$k.sh no su: rc should be 1 (got $rc)"
        grep -q "$k.sh\[[0-9]*\] uid=[0-9]* tap: " "$L" 2>/dev/null && ok || F "$k.sh no su: tap line missing: $(cat "$L" 2>/dev/null)"
        grep -q "not root and no su gives root" "$L" && ok || F "$k.sh no su: 'not root' line missing"
        # 2. su 能跑但不给 root
        L=$T/$SHN-$k-2.log; rm -f "$L"
        mk "$K/$k.sh" "$T/$k.sh" "$T/wsufail $T/wsunr"
        VD_KUAL_LOG=$L $SHC "$T/$k.sh" </dev/null >/dev/null 2>&1; rc=$?
        [ "$rc" = 1 ] && ok || F "$k.sh non-root su: rc should be 1 (got $rc)"
        grep -q "su $T/wsufail: id -u -> ''" "$L" && ok || F "$k.sh: failing su not logged: $(cat "$L")"
        grep -q "su $T/wsunr: id -u -> '$(id -u)'" "$L" && ok || F "$k.sh: non-root su uid not logged: $(cat "$L")"
        grep -q "re-run as root" "$L" && F "$k.sh: must not re-run through a su that does not give root" || ok
    done

    # 3. 好 su 在后：start.sh（没装 Mini → 记“not installed”，退出码 1 原样带回）
    L=$T/$SHN-start-3.log; rm -f "$L"
    mk "$K/start.sh" "$T/start.sh" "$T/wsufail $T/wsuok"
    VD_KUAL_LOG=$L $SHC "$T/start.sh" </dev/null >/dev/null 2>&1; rc=$?
    [ "$rc" = 1 ] && ok || F "start.sh via su: rc should come back as 1 (got $rc)"
    grep -q "re-run as root via $T/wsuok" "$L" && ok || F "start.sh: chosen su not logged: $(cat "$L")"
    grep -q "su_env=1" "$L" && ok || F "start.sh: the re-run under su did not log its tap: $(cat "$L")"
    grep -q "not installed" "$L" && ok || F "start.sh: 'not installed' not logged: $(cat "$L")"
    [ "$(grep -c 'tap: ' "$L")" = 2 ] && ok || F "start.sh: expected exactly 2 taps (before / after su): $(cat "$L")"

    # 4. 管理器外壳：没有 su；有好 su 时用插件自带的管理器
    W=$T/ext/veradroid-mini-manager; rm -rf "$T/ext"; mkdir -p "$W/bin"
    printf '#!/bin/sh\necho "bundled $1"\nexit 4\n#    --status)\n' > "$W/veradroid-mini-manager.sh"
    L=$T/$SHN-mgr-1.log; rm -f "$L"
    mk "$KBIN" "$W/bin/w.sh" "$T/nosuchsu"
    VD_KUAL_LOG=$L $SHC "$W/bin/w.sh" --status </dev/null >/dev/null 2>&1; rc=$?
    [ "$rc" = 1 ] && ok || F "wrapper no su: rc should be 1 (got $rc)"
    grep -q "tap: args='--status'" "$L" && grep -q "not root and no su gives root" "$L" && ok || F "wrapper no su: log: $(cat "$L")"
    L=$T/$SHN-mgr-2.log; rm -f "$L"
    mk "$KBIN" "$W/bin/w.sh" "$T/wsunr $T/wsuok"
    o=$(VD_KUAL_LOG=$L $SHC "$W/bin/w.sh" --status </dev/null 2>/dev/null); rc=$?
    [ "$rc" = 4 ] && [ "$o" = "bundled --status" ] && ok || F "wrapper via su: got rc=$rc out=$o"
    grep -q "re-run as root via $T/wsuok" "$L" && grep -q "manager $W/bin/../veradroid-mini-manager.sh" "$L" && ok \
        || F "wrapper via su: log: $(cat "$L")"

    # 5. 超过 64 KB 只留最后 300 行
    L=$T/$SHN-big.log; i=0; : > "$L"
    while [ $i -lt 1200 ]; do echo "old line $i xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"; i=$((i + 1)); done >> "$L"
    mk "$K/start.sh" "$T/start.sh" "$T/nosuchsu"
    VD_KUAL_LOG=$L $SHC "$T/start.sh" </dev/null >/dev/null 2>&1
    n=$(wc -l < "$L"); n=$((n + 0))
    [ "$n" -le 302 ] && [ "$n" -ge 300 ] && ok || F "big log should be cut to ~300 lines (got $n)"
    grep -q "old line 1199" "$L" && ! grep -q "old line 100 " "$L" && ok || F "big log should keep the newest lines"
done

echo "kual_log_test [$shells]: $pass passed$( [ "$fail" = 0 ] || echo ', FAILED')"
exit "$fail"
