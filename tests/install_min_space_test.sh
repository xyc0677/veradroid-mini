#!/bin/sh
# 管理器“诊断”里写的最低空间要和安装器一致（以前一个写 1500，一个只要 930，KO1 这类剩 1 GB 的机器被说成装不了）
cd "$(dirname "$0")/.." || exit 1
B=installer/bootstrap-mini.sh; G=host/manager/veradroid-mini-manager.sh
min=$(sed -n 's/^MINI_IMG_MIN=${MINI_IMG_MIN:-\([0-9]*\)}.*/\1/p' $B)
room=$(sed -n 's/.*_pre_need_mb=$((MINI_IMG_MIN + \([0-9]*\))).*/\1/p' $B)
pkg=$(sed -n 's/.*_pre_need_mb=$((_pre_need_mb + \([0-9]*\))).*/\1/p' $B)
need=$((min + room + pkg))
[ "$need" -gt 600 ] || { echo "FAIL: cannot read the installer numbers ($min/$room/$pkg)"; exit 1; }
[ "$(grep -c "剩余空间不足 $need MB" $G)" = 1 ] && [ "$(grep -c -- "-lt $need \]" $G)" = 1 ] || { echo "FAIL: manager does not say $need MB"; exit 1; }
echo "install_min_space_test: ok ($need MB)"
