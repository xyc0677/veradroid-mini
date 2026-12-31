#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# KUAL action: 忘了 Mini 的锁屏密码（#395）。在 veradroid-mini 文件夹里放 reset-pin.txt：下次进入 Mini / 从屏保醒来时
# 宿主（boot/lib/lock.sh lock_reset_check）删掉它并让 MiniStub 清掉密码。和用 USB 手动放这个文件是一回事，不需要 root。
PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
# KUAL 可能不是 root：先写 /mnt/us（用户存储，谁都能写），它和宿主看的 /mnt/base-us/veradroid-mini 是同一个文件夹
VD=/mnt/us/veradroid-mini
[ -d "$VD" ] || VD=/mnt/base-us/veradroid-mini
say() { command -v eips >/dev/null 2>&1 && { eips -c >/dev/null 2>&1; eips 1 4 "$1" >/dev/null 2>&1; eips 1 6 "$2" >/dev/null 2>&1; }; }
if [ -d "$VD" ] && { echo "reset" > "$VD/reset-pin.txt" || echo "reset" > "/mnt/base-us/veradroid-mini/reset-pin.txt"; } 2>/dev/null; then
    say "Mini lock PIN will be cleared next time Mini starts or wakes." "Start VeraDroid Mini now."
else
    say "VeraDroid Mini is not installed (no veradroid-mini folder)." ""
fi
sleep 4
