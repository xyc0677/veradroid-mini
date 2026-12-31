#!/bin/sh
# 实体翻页键在书架 / 文件夹浮窗里滚列表（#196）：选列表的逻辑（JVM）、接线（会话 → 无障碍滚动，宿主开关，桌面拉起，打包 res），
# 阅读页不受影响的前提（只接应用没接住的音量调节，听书时照旧调音量），无障碍服务平时关着、闲了自己关。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
M=android/MiniStub
S=$M/src/com/veradroid/mini
JAVAC=javac; JAVA=java
for d in /opt/homebrew/opt/openjdk/bin /usr/local/opt/openjdk/bin; do [ -x $d/javac ] && { JAVAC=$d/javac; JAVA=$d/java; }; done
if "$JAVAC" -version >/dev/null 2>&1; then
    T=$(mktemp -d)
    "$JAVAC" -encoding UTF-8 -nowarn -d $T $S/PageScroll.java $M/tests-jvm/com/veradroid/mini/PageScrollTest.java 2>&1 | grep -v '^Note'
    "$JAVA" -cp $T com.veradroid.mini.PageScrollTest || fail=1
    rm -rf $T
else
    echo "pagekeys: no JDK, JVM part skipped"
fi
grep -q '^import android\.' $S/PageScroll.java && F "PageScroll.java must stay plain Java"
need() { grep -qF "$2" "$1" || F "$(basename "$1"): $3"; }
P=$S/PageKeyService.java; A=$S/ScrollA11yService.java; X=$M/AndroidManifest.xml
need $P 'setPlaybackToRemote(new VolumeProvider(VolumeProvider.VOLUME_CONTROL_RELATIVE' 'remote volume session'
need $P 'PlaybackState.STATE_PLAYING' 'session must be playing to get the volume keys'
need $P 's.setCallback(new MediaSession.Callback()' 'without a callback the volume adjust is dropped'
need $P 'if (direction == 0) return;' 'key-up adjust ignored'
need $P 'if (!PageScroll.due(now, mLastScroll)) return;' 'held key does not flood scrolls'
need $P 'am.isMusicActive()' 'listening to audio keeps volume keys'
need $P 'ScrollA11yService.request(this, PageScroll.forward(direction))' 'unhandled key scrolls'
need $P '"/dev/kfb/ctl/pagekeys"' 'host switch'
need $A 'ACTION_SCROLL_FORWARD' 'scroll forward'
need $A 'ACTION_SCROLL_BACKWARD' 'scroll backward'
need $A 'mHandler.postDelayed(mIdleOff, IDLE_MS)' 'turns itself off when idle'
need $A 'AccessibilityWindowInfo.TYPE_APPLICATION' 'only app windows'
grep -q 'flagRequestFilterKeyEvents\|onKeyEvent' $A $M/res/xml/scroll_a11y.xml && F "must not filter keys (reader keeps its keys)"
need $M/res/xml/scroll_a11y.xml 'android:canRetrieveWindowContent="true"' 'can read the window'
need $M/res/xml/scroll_a11y.xml 'flagRetrieveInteractiveWindows' 'sees popup windows'
need $X 'android.permission.WRITE_SECURE_SETTINGS' 'may switch its own service'
need $X 'android:name=".PageKeyService"' 'service declared'
need $X 'android.permission.BIND_ACCESSIBILITY_SERVICE' 'a11y service protected'
need $X '@xml/scroll_a11y' 'a11y meta-data'
grep -q 'android:versionCode="\(29\|[3-9][0-9]\)"' $X || F "versionCode must be >= 29"
need $S/KioskActivity.java 'PageKeyService.sync(this);' 'launcher starts it'
need $M/build.sh 'RES="-S res"' 'build.sh packs res'
need host/boot/lib/input.sh '$X/ctl/pagekeys' 'host writes the switch'
sed -n '/\$X\/ctl\/pagekeys/p' host/boot/lib/input.sh | grep -q 'KFB_KEYS' || F "switch follows KFB_KEYS"
sh -n host/boot/lib/input.sh || F "input.sh syntax"
# 那一行真跑一遍：有翻页键写 1，没有写 0，没有 ctl 目录不写
L=$(grep -F '$X/ctl/pagekeys' host/boot/lib/input.sh | grep -v '^ *#')
T=$(mktemp -d); mkdir -p $T/ctl
( X=$T; KFB_KEYS=/dev/input/event2; eval "$L" ); [ "$(cat $T/ctl/pagekeys 2>/dev/null)" = 1 ] || F "keys present -> 1"
( X=$T; KFB_KEYS=; eval "$L" ); [ "$(cat $T/ctl/pagekeys 2>/dev/null)" = 0 ] || F "no keys -> 0"
rm -rf $T/ctl; ( X=$T; KFB_KEYS=x; eval "$L" ); [ -e $T/ctl/pagekeys ] && F "no ctl dir -> nothing written"
rm -rf $T
[ $fail = 0 ] && echo "pagekeys_test: ok"
exit $fail
