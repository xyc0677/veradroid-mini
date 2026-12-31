#!/bin/sh
# 锁屏密码（反馈 #395）的离线测试：
#  1. MiniStub 的 PinStore.java（有 javac / java 时）：加盐哈希、文件里没有明文、输错计次和等待（5 次 30 秒起翻倍、最多 1 小时、
#     时钟往回拨不会锁几年）、重开文件次数还在、本次开机已解锁、旧请求文件不算、文件被改坏不崩；
#  2. 宿主 lock.sh：act.lock / lock.reset 的写法，设了密码醒来时才用 am 补叫服务（进屏保那次不叫）；
#  3. KUAL“清除 Android 锁屏密码”放 reset-pin.txt；
#  4. 接线：清单里有服务、桌面起来先查锁、面板有入口、诊断包不收 pin.conf。
# 用法：sh tests/pinlock_test.sh   全过返回 0
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); echo "  [PASS] $1"; }
bad()  { FAIL=$((FAIL + 1)); echo "  [FAIL] $1" >&2; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
SRC="$REPO_DIR/android/MiniStub/src/com/veradroid/mini"

echo "--- PinStore.java ---"
JAVAC=; JAVA=
for c in javac /opt/homebrew/opt/openjdk/bin/javac; do "$c" -version >/dev/null 2>&1 && { JAVAC=$c; break; }; done
for c in java /opt/homebrew/opt/openjdk/bin/java; do "$c" -version >/dev/null 2>&1 && { JAVA=$c; break; }; done
if [ -z "$JAVAC" ] || [ -z "$JAVA" ]; then
    echo "  [SKIP] no working javac / java"
else
    J=$T/j; mkdir -p $J/src/com/veradroid/mini $J/out
    cp "$SRC/PinStore.java" $J/src/com/veradroid/mini/
    cat > $J/src/com/veradroid/mini/PinStoreT.java <<'EOF'
package com.veradroid.mini;
import java.io.File;
public class PinStoreT {
    static int fail = 0;
    static long clock = 1800000000000L;
    static void check(boolean b, String what) { System.out.println((b ? "  [PASS] " : "  [FAIL] ") + what); if (!b) fail++; }
    static PinStore open(File f) { return new PinStore(f) { @Override long now() { return clock; } }; }
    static String read(File f) throws Exception { return new String(java.nio.file.Files.readAllBytes(f.toPath()), "UTF-8"); }
    public static void main(String[] a) throws Exception {
        File f = new File(a[0], "files/pin.conf");
        check(PinStore.valid("1234") && PinStore.valid("123456") && !PinStore.valid("123") && !PinStore.valid("1234567")
              && !PinStore.valid("12a4") && !PinStore.valid(null) && !PinStore.valid("１２３４"), "valid(): 4-6 ASCII digits only");
        PinStore s = open(f);
        check(!s.enabled() && s.check("0000", "S1"), "no PIN set: disabled, anything passes");
        check(s.set("4821", "S1") && s.enabled() && s.len() == 4, "set 4-digit PIN");
        String txt = read(f);
        check(!txt.contains("4821") && txt.contains("hash=") && txt.contains("salt="), "file has salt + hash, no plain PIN");
        check(!f.canExecute() && f.canRead(), "pin.conf readable by owner");
        PinStore s2 = open(new File(a[0], "other/pin.conf"));
        s2.set("4821", null);
        String h1 = txt.replaceAll("(?s).*hash=([0-9a-f]+).*", "$1"), h2 = read(new File(a[0], "other/pin.conf")).replaceAll("(?s).*hash=([0-9a-f]+).*", "$1");
        check(h1.length() == 64 && !h1.equals(h2), "same PIN, different salt -> different hash (64 hex)");
        check(s.unlockedIn("S1") && !s.unlockedIn("S2") && !s.unlockedIn(null), "set() marks this session unlocked only");
        s.markLocked();
        check(!open(f).unlockedIn("S1"), "markLocked persists (killed service relocks)");
        check(!s.check("1111", "S1") && s.fails() == 1 && s.waitMs() == 0, "wrong PIN: 1 fail, no wait yet");
        check(s.check("4821", "S1") && s.fails() == 0 && open(f).unlockedIn("S1"), "right PIN: fails reset, session unlocked");
        for (int i = 0; i < 4; i++) s.check("0000", "S1");
        check(s.fails() == 4 && s.waitMs() == 0, "4 wrong: still no wait");
        s.check("0000", "S1");
        check(s.fails() == 5 && s.waitMs() == 30000L, "5th wrong: wait 30 s");
        check(!s.check("4821", "S1") && s.fails() == 5, "during the wait even the right PIN is refused and not counted");
        PinStore r = open(f);
        check(r.fails() == 5 && r.waitMs() == 30000L, "fail count + wait survive reopening (restart / kill)");
        clock += 30001L;
        check(s.waitMs() == 0, "wait over after 30 s");
        s.check("0000", "S1");
        check(s.waitMs() == 60000L, "6th wrong: 60 s");
        clock += 60001L; s.check("0000", "S1");
        check(s.waitMs() == 120000L, "7th wrong: 2 min (doubling)");
        check(PinStore.lockoutMs(4) == 0 && PinStore.lockoutMs(5) == 30000L && PinStore.lockoutMs(11) == 1920000L
              && PinStore.lockoutMs(12) == 3600000L && PinStore.lockoutMs(99) == 3600000L, "lockoutMs caps at 1 h");
        long sum = 0; for (int i = 5; i < 10000; i++) sum += PinStore.lockoutMs(i);
        check(sum > 365L * 24 * 3600 * 1000, "trying all 10000 4-digit PINs takes over a year");
        clock -= 10L * 365 * 24 * 3600 * 1000;   // 时钟往回拨 10 年
        check(s.waitMs() <= 120000L, "clock set back: wait capped at this step (" + s.waitMs() + " ms)");
        clock += 10L * 365 * 24 * 3600 * 1000 + 200000L;
        check(s.check("4821", "S2") && s.fails() == 0 && s.waitMs() == 0, "right PIN after the wait clears everything");
        check(PinStore.waitText(30000) .equals("30 秒") && PinStore.waitText(120000).equals("2 分钟") && PinStore.waitText(3600000).equals("1 小时"), "waitText");
        // 旧请求文件：设密码以前的、处理过的都不算
        long since = s.since();
        check(since == clock - 0 || since > 0, "since() recorded");
        PinStore n = open(new File(a[0], "n/pin.conf"));
        clock += 1000; n.set("123456", "S1"); long t0 = clock;
        check(!n.fresh(t0 - 60000) && n.fresh(t0 - 1000) && n.fresh(t0 + 5000) && !n.fresh(0), "fresh(): older than set time ignored (2 s slack for 1 s mtime)");
        n.seen(t0 + 5000);
        check(!open(new File(a[0], "n/pin.conf")).fresh(t0 + 5000) && n.fresh(t0 + 6000), "seen(): handled request not counted again");
        check(n.len() == 6 && !n.check("12345", "S1") && n.check("123456", "S1"), "6-digit PIN");
        // 文件被改坏：核对失败，不崩
        java.nio.file.Files.write(f.toPath(), "salt=zz1\nhash=abc\nfails=x\nuntil=y\n".getBytes("UTF-8"));
        PinStore bad = open(f);
        boolean crashed = false, res = true;
        try { res = bad.check("4821", "S1"); } catch (Throwable e) { crashed = true; }
        check(!crashed && !res && bad.enabled(), "corrupt pin.conf: check fails, no crash, still locked");
        check(bad.clear() && !f.exists() && !open(f).enabled(), "clear() removes the file");
        if (fail > 0) System.exit(1);
    }
}
EOF
    if "$JAVAC" -encoding UTF-8 -d $J/out $J/src/com/veradroid/mini/*.java >$J/javac.log 2>&1; then
        ok "PinStore.java compiles (no android deps)"
        if "$JAVA" -cp $J/out com.veradroid.mini.PinStoreT $J/data > $J/run.log 2>&1; then
            cat $J/run.log; PASS=$((PASS + $(grep -c '\[PASS\]' $J/run.log)))
        else
            cat $J/run.log >&2; FAIL=$((FAIL + 1 + $(grep -c '\[FAIL\]' $J/run.log)))
        fi
    else
        cat $J/javac.log >&2; bad "PinStore.java does not compile"
    fi
fi

echo "--- host lock.sh ---"
host_run() {
    rm -rf $T/h; mkdir -p $T/h/w $T/h/x/ctl $T/h/sys $T/h/vd
    W=$T/h/w X=$T/h/x SYS=$T/h/sys VD=$T/h/vd REPO_DIR=$REPO_DIR sh -c '
        t() { echo "LOG $*" >> $W/log; }
        adb_sh() { echo "$*" >> $W/adb; }
        . "$REPO_DIR/host/boot/lib/lock.sh"
        '"$1"'
    '
}
out=$(host_run 'echo saver > $W/sleep.cur; lock_request; ls $X/ctl; ls -l $X/ctl/act.lock | cut -c1-10')
case "$out" in "act.lock"*"-rw-r--r--") ok "lock_request writes ctl/act.lock (0644, atomic, no temp left)" ;; *) bad "lock_request: [$out]" ;; esac
out=$(host_run 'echo active > $W/sleep.cur; lock_request; sleep 3; cat $W/adb 2>/dev/null; echo end')
[ "$out" = "end" ] && ok "no PIN set: no am call on wake" || bad "no PIN but am called: [$out]"
out=$(host_run 'mkdir -p $SYS/data/data/com.veradroid.mini/files $SYS/data/user_de; ln -s /data/data $SYS/data/user_de/0; : > $SYS/data/data/com.veradroid.mini/files/pin.conf; echo saver > $W/sleep.cur; lock_request; sleep 3; cat $W/adb 2>/dev/null; echo end')
[ "$out" = "end" ] && ok "PIN set, entering saver: no am call (Android about to freeze)" || bad "saver am: [$out]"
out=$(host_run 'mkdir -p $SYS/data/data/com.veradroid.mini/files $SYS/data/user_de; ln -s /data/data $SYS/data/user_de/0; : > $SYS/data/data/com.veradroid.mini/files/pin.conf; echo active > $W/sleep.cur; lock_request; echo ret; sleep 3; cat $W/adb')
case "$out" in "ret"*"am startservice -n com.veradroid.mini/.PinLockService") ok "PIN set, waking: am startservice in background (returns at once)" ;; *) bad "wake am: [$out]" ;; esac
out=$(host_run ': > $VD/reset-pin.txt; lock_reset_check; ls $VD; ls $X/ctl; grep -c reset $W/log')
case "$out" in "lock.reset"*"1") ok "reset-pin.txt -> deleted, ctl/lock.reset written" ;; *) bad "reset: [$out]" ;; esac
grep -q 'type lock_request >/dev/null 2>&1 && lock_request' "$REPO_DIR/host/boot/lib/sleep.sh" && ok "sleep.sh requests the lock (saver + wake)" || bad "sleep.sh lock_request missing"
grep -q 'lock_reset_check; lock_request; }' "$REPO_DIR/host/boot/veradroid.sh" && ok "thaw (back from Kindle) requests the lock" || bad "thaw lock_request missing"

echo "--- KUAL clear-pin ---"
K="$REPO_DIR/installer/kual/extensions/VeraDroid-Mini"
mkdir -p $T/k/us/veradroid-mini
sed -e "s#/mnt/us/veradroid-mini#$T/k/us/veradroid-mini#g" -e "s#/mnt/base-us/veradroid-mini#$T/k/base/veradroid-mini#g" -e 's/^sleep 4$/:/' "$K/clear-pin.sh" > $T/k/c.sh
PATH=/nonexistent:/usr/bin:/bin sh $T/k/c.sh >/dev/null 2>&1
[ -f $T/k/us/veradroid-mini/reset-pin.txt ] && ok "clear-pin.sh drops reset-pin.txt in veradroid-mini" || bad "clear-pin.sh did not write reset-pin.txt"
grep -q '"/mnt/us/extensions/VeraDroid-Mini/clear-pin.sh"' "$K/menu.json" && ok "KUAL menu has the clear-PIN entry" || bad "KUAL menu entry missing"

echo "--- wiring ---"
M="$REPO_DIR/android/MiniStub/AndroidManifest.xml"
grep -q 'android:name=".PinLockService"' "$M" && ok "manifest declares PinLockService" || bad "manifest: no PinLockService"
grep -q 'PinLockService.ensure(this)' "$SRC/KioskActivity.java" && ok "KioskActivity checks the lock before opening the app" || bad "KioskActivity does not call ensure"
grep -q 'showPinSetup()' "$SRC/MiniPanelActivity.java" && grep -q '"锁屏密码：' "$SRC/MiniPanelActivity.java" && ok "panel has the PIN entry" || bad "panel PIN entry missing"
grep -q 'TYPE_SYSTEM_ERROR' "$SRC/PinLockService.java" && grep -q 'KEYCODE_BACK' "$SRC/PinLockService.java" && ok "lock is a system-error overlay that eats BACK" || bad "overlay / BACK handling missing"
if grep -n 'Log\.' "$SRC/PinStore.java" "$SRC/PinLockService.java" | grep -qi 'pin\b\|typed\|first\|again'; then bad "PIN may be logged"; else ok "no PIN in logs"; fi
if grep -rn 'user_de\|pin\.conf' "$REPO_DIR/host/boot/lib/mini-diag.sh" "$REPO_DIR/host/boot/lib/diagboot.sh" >/dev/null 2>&1; then bad "diagnostics touch pin.conf"; else ok "diagnostics do not collect pin.conf"; fi
echo "=== pinlock_test: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
