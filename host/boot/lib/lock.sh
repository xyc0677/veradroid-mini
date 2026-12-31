# SPDX-License-Identifier: GPL-3.0-or-later
# 锁屏密码（反馈 #395；Mini 里是 MiniStub 的 PinLockService / PinStore，照完整版 VeraHome LockScreen）。密码本身只在 Android 里
# （MiniStub 设备加密区私有目录 files/pin.conf，加盐 PBKDF2，只存哈希），宿主不读内容、不进日志和诊断包。宿主只做两件事：
#   lock_request      屏保前 / 醒来后 / 从 Kindle 回来时让 MiniStub 盖上锁屏（ctl/act.lock；没设密码时什么都不做）
#   lock_reset_check  用户忘了密码：USB 里在 veradroid-mini/ 放 reset-pin.txt（或 reset-pin、RESET-PIN.txt；KUAL“清除 Android
#                     锁屏密码”放的也是它），下次启动 / 解冻 / 屏保醒来时删掉它并写 ctl/lock.reset，MiniStub 清掉密码。
# Mini 的 /data/user_de/0 是指向 /data/data 的绝对符号链接（宿主上不能顺着它走），两处都看
lock_pin_set() {
    [ -f "$SYS/data/data/com.veradroid.mini/files/pin.conf" ] && return 0
    [ ! -L "$SYS/data/user_de/0" ] && [ -f "$SYS/data/user_de/0/com.veradroid.mini/files/pin.conf" ]
}
lock_request() {
    [ -d $X/ctl ] && { : > $X/ctl/.act.lock.$$ && chmod 644 $X/ctl/.act.lock.$$ && mv -f $X/ctl/.act.lock.$$ $X/ctl/act.lock; } 2>/dev/null
    # 设了密码、而且是醒来 / 解冻（不是进屏保那次）：PinLockService 平时自己看着 ctl 目录，万一它被系统杀了还没拉起来，
    # 用 am 补叫一次（后台，不拖慢醒来；没设密码的不花这个钱）
    if lock_pin_set && [ "$(cat $W/sleep.cur 2>/dev/null)" != saver ] && type adb_sh >/dev/null 2>&1; then
        ( sleep 2; adb_sh "am startservice -n com.veradroid.mini/.PinLockService" ) </dev/null >/dev/null 2>&1 3>&- &
    fi
    return 0
}
lock_reset_check() {
    for f in "$VD/reset-pin.txt" "$VD/reset-pin" "$VD/RESET-PIN.txt" "$VD/reset-pin.txt.txt"; do
        [ -e "$f" ] || continue
        rm -f "$f"
        [ -d $X/ctl ] && { : > $X/ctl/.lock.reset.$$ && chmod 644 $X/ctl/.lock.reset.$$ && mv -f $X/ctl/.lock.reset.$$ $X/ctl/lock.reset; } 2>/dev/null
        t "lock: reset file found ($f), asking MiniStub to clear the PIN"
        return 0
    done
    return 0
}
