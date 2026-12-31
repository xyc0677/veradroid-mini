#!/bin/sh
# 点屏幕两侧翻页只在阅读页生效（#645 / #646 / #650：KPW4 Mini 上书架里点两侧的书被当成翻页键，书架跟着滚、点不开）。
# MiniStub 0.3.21：ReaderPage（纯 Java 的判断）+ ReaderWatch（任务栈监听，微信读书不在阅读页时让 TapZones 放 tzoff）；
# 宿主 watchdog.sh tz_mark_tick：记号在时给它续期（触摸程序只认 30 分钟以内的），面板应用的进程没了就删掉。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
M=android/MiniStub; S=$M/src/com/veradroid/mini
# 1 判断本身（有 JDK 时在 JVM 上跑）
JAVAC=javac; JAVA=java
for d in /opt/homebrew/opt/openjdk/bin /usr/local/opt/openjdk/bin; do [ -x $d/javac ] && { JAVAC=$d/javac; JAVA=$d/java; }; done
if "$JAVAC" -version >/dev/null 2>&1; then
    T=$(mktemp -d)
    "$JAVAC" -encoding UTF-8 -nowarn -d $T $S/ReaderPage.java $M/tests-jvm/com/veradroid/mini/ReaderPageTest.java 2>&1 | grep -v '^Note'
    "$JAVA" -Dfile.encoding=UTF-8 -cp $T com.veradroid.mini.ReaderPageTest || fail=1
    rm -rf $T
else
    echo "reader_page: no JDK, JVM part skipped"
fi
grep -q '^import android\.' $S/ReaderPage.java && F "ReaderPage.java must stay plain Java"
# 2 接线：进程一起来就登记；六个回调和 7.1.1 的接口对得上；有权限；只在主线程动 TapZones；自己的界面在最前面时不动
grep -q 'ReaderWatch.start(this)' $S/MiniApp.java || F "MiniApp does not start ReaderWatch"
for m in onTaskStackChanged onActivityPinned onPinnedActivityRestartAttempt onPinnedStackAnimationEnded onActivityForcedResizable onActivityDismissingDockedStack; do
    grep -q "public void $m(" $S/ReaderWatch.java || F "ReaderWatch: ITaskStackListener.$m missing (7.1.1 has six methods)"
done
grep -q 'registerTaskStackListener' $S/ReaderWatch.java || F "ReaderWatch does not register the listener"
grep -q 'private static ITaskStackListener listener;' $S/ReaderWatch.java || F "the listener must be held by a static field"
grep -q 'android.permission.MANAGE_ACTIVITY_STACKS' $M/AndroidManifest.xml || F "manifest lacks MANAGE_ACTIVITY_STACKS"
awk '/if \(r == ReaderPage.OURS\) \{/ { on = 1 } on && /return;/ { ok = 1; exit } on && /TapZones.cover/ { exit } END { exit !ok }' $S/ReaderWatch.java || F "ReaderWatch must leave the mark alone while our own UI is on top"
grep -q 'TapZones.cover(OWNER, r == ReaderPage.OTHER)' $S/ReaderWatch.java || F "ReaderWatch must cover only on non-reader pages"
# 记号没摆成（全新安装第一次开机 /dev/kfb/home 还没建）：不能记成已摆好，2 秒后重试
grep -q 'static synchronized boolean cover(String owner, boolean on)' $S/TapZones.java || F "TapZones.cover must report whether the mark was written"
awk '/if \(!TapZones.cover\(OWNER, r == ReaderPage.OTHER\)\) \{/ { on = 1 } on && /H.postDelayed\(OURS_CHECK, 2000\)/ { a = 1 } on && /return;/ { b = NR; on = 0 } /^        last = r;/ { c = NR } END { exit !(a && b && c && b < c) }' $S/ReaderWatch.java || F "ReaderWatch must retry and not record the state when the mark could not be written"
grep -q 'AccessibilityService' $S/ReaderWatch.java && F "ReaderWatch must not use an accessibility service (slows every app down)"
# 2b 同一个任务里退回书架没有任务栈通知（走查 0.4.125 候选：12 次全漏）：触摸之后再看几次；自己的界面在最前面时隔 2 秒再看
grep -q 'new FileObserver("/dev/kfb", FileObserver.ATTRIB | FileObserver.CREATE)' $S/ReaderWatch.java || F "ReaderWatch must watch /dev/kfb for touches (lasttouch mtime)"
grep -q 'if (!"lasttouch".equals(name)) return;' $S/ReaderWatch.java || F "touch watch must only react to lasttouch"
grep -q 'TOUCH_DELAYS_MS = { 400L, 1500L, 4000L }' $S/ReaderWatch.java || F "re-check 0.4 s, 1.5 s and 4 s after a touch"
grep -q 'private static FileObserver touchObs;' $S/ReaderWatch.java || F "the touch observer must be held by a static field"
grep -q 'H.postDelayed(OURS_CHECK, 2000)' $S/ReaderWatch.java || F "while our own UI is on top: look again after 2 s"
awk '/static synchronized void start\(Context c\)/ { on = 1 } on && /startTouchWatch\(\);/ { a = NR } on && /registerTaskStackListener/ { b = NR } END { exit !(a && b && a < b) }' $S/ReaderWatch.java || F "the touch watch must start even if the task stack listener cannot be registered"
# 3 宿主：记号在、面板应用活着 -> 续期；进程没了 -> 删；记号不在 -> 什么都不做（不起 pidof）
W=host/boot/lib/watchdog.sh
grep -q '^tz_mark_tick() {' $W || { F "watchdog.sh has no tz_mark_tick"; echo "=== reader_page_test: FAIL ==="; exit 1; }
T=$(mktemp -d); mkdir -p $T/kfb/home
run() { ( X=$T/kfb; ALIVE=$1; t() { echo "$*" >> $T/log; }; pidof() { echo x >> $T/pidof.calls; [ "$ALIVE" = 1 ]; }
          eval "$(awk '/^tz_mark_tick\(\)/,/^}/' $W)"; tz_mark_tick ); }
: > $T/pidof.calls; run 1; [ ! -s $T/pidof.calls ] || F "no mark: must not run pidof"
echo 1 > $T/kfb/home/tzoff; touch -t 202001010000 $T/kfb/home/tzoff; run 1
[ -f $T/kfb/home/tzoff ] && [ -z "$(find $T/kfb/home/tzoff -mmin +5 2>/dev/null)" ] || F "mark present and panel app alive: mtime not refreshed"
[ "$(cat $T/kfb/home/tzoff)" = 1 ] || F "refresh changed the content of the mark"
run 0; [ ! -e $T/kfb/home/tzoff ] || F "panel app gone: stale mark not removed"
rm -rf $T
grep -q 'type tz_mark_tick >/dev/null 2>&1 && tz_mark_tick' $W || F "watchdog loop does not call tz_mark_tick"
grep -q 'tz_mark_tick' host/boot/lib/sleep.sh || F "sleep.sh does not refresh the mark after a thaw"
[ $fail = 0 ] && echo "=== reader_page_test: PASS ===" || { echo "=== reader_page_test: FAIL ==="; exit 1; }
