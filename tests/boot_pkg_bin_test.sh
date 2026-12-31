#!/bin/sh
# 启动包里的 bin/ 必须和仓库 host/bin 逐文件一致（少一个、内容不同都算失败）。
# 用法：sh tests/boot_pkg_bin_test.sh <veradroid-mini-boot.tgz>   检查打好的包（发版前跑）
#       sh tests/boot_pkg_bin_test.sh                             不带参数：用 builder/mk-mini-ota.sh 现打一个再查
# 2026-12-23：mk-mini-ota.sh 以前只带 vdprefetch 和 vdminipanel，线上的包靠手工把 host/bin 盖进去。
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
P=${1:-}
if [ -z "$P" ]; then
    sh builder/mk-mini-ota.sh "$T/ota" 0.0.0 >/dev/null 2>&1 || { echo "boot_pkg_bin_test: FAIL (mk-mini-ota.sh failed)"; exit 1; }
    P=$T/ota/veradroid-mini-boot.tgz
fi
mkdir "$T/x"; tar -xzf "$P" -C "$T/x" 2>/dev/null || { echo "boot_pkg_bin_test: FAIL (cannot unpack $P)"; exit 1; }
[ -d "$T/x/bin" ] || { echo "boot_pkg_bin_test: FAIL (no bin/ in $P)"; exit 1; }
if diff -rq -x .DS_Store host/bin "$T/x/bin"; then
    echo "boot_pkg_bin_test: PASS ($(find host/bin -type f ! -name .DS_Store | wc -l | tr -d ' ') files identical)"; exit 0
fi
echo "boot_pkg_bin_test: FAIL ($P)"; exit 1
