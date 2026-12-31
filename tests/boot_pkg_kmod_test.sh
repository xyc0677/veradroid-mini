#!/bin/sh
# 启动包里的 boot/kmod 必须和仓库 host/boot/kmod 逐文件一致（多、少、内容不同都算失败）。
# 用法：sh tests/boot_pkg_kmod_test.sh <veradroid-mini-boot.tgz>   检查打好的包（发版前跑）
#       sh tests/boot_pkg_kmod_test.sh                             不带参数：用临时包自检这个检查本身
# 2026-12-23：主线几次打包都排除了这个目录，线上的模块比仓库旧了两轮。
cd "$(dirname "$0")/.." || exit 1
K=host/boot/kmod
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
check() { # tgz：不一致时打印差异并返回 1
    rm -rf "$T/x"; mkdir "$T/x"
    tar -xzf "$1" -C "$T/x" 2>/dev/null || { echo "cannot unpack $1"; return 1; }
    [ -d "$T/x/boot/kmod" ] || { echo "no boot/kmod in $1"; return 1; }
    diff -rq -x .DS_Store "$K" "$T/x/boot/kmod"
}
if [ -n "$1" ]; then
    if check "$1"; then echo "boot_pkg_kmod_test: PASS ($(find "$K" -type f ! -name .DS_Store | wc -l | tr -d ' ') files identical)"; exit 0; fi
    echo "boot_pkg_kmod_test: FAIL ($1)"; exit 1
fi
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
export COPYFILE_DISABLE=1
mkdir -p "$T/s/boot"; cp -R "$K" "$T/s/boot/kmod"; pack() { tar -czf "$T/p.tgz" -C "$T/s" boot; }
V=$T/s/boot/kmod/extra/3.0.35-lab126/vdloop.ko
pack; check "$T/p.tgz" >/dev/null && ok "same files: accepted" || bad "same files refused"
echo x >> "$V"; pack; check "$T/p.tgz" >/dev/null && bad "changed module accepted" || ok "changed module: refused"
rm -f "$V"; pack; check "$T/p.tgz" >/dev/null && bad "missing module accepted" || ok "missing module: refused"
cp "$K/extra/3.0.35-lab126/vdloop.ko" "$V"; echo x > "$T/s/boot/kmod/extra/old.ko"; pack
check "$T/p.tgz" >/dev/null && bad "extra file accepted" || ok "extra file: refused"
rm -rf "$T/s/boot/kmod"; pack; check "$T/p.tgz" >/dev/null && bad "package without kmod accepted" || ok "no kmod: refused"
[ $fail = 0 ] && echo "boot_pkg_kmod_test: PASS" || { echo "boot_pkg_kmod_test: FAIL"; exit 1; }
