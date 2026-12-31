#!/bin/sh
# R59（#458 KT6）：面板防误点。
#  1. TapGuard（有 JDK 时跑 tests-jvm/TapGuardTest）：横 / 斜 / 竖划过 slop、刚滚完落下、按着时内容滚了 -> 抬手不算点按；原地点按照常。
#  2. 面板滚动区用 GuardScrollView（抬手 / 按下时拦截，移动中不拦横向，滑块照常拖）。
#  3. 推荐设置入口是标题行里的小按钮（不是“更多设置”里的整行 flex 按钮），套用前确认，撤销有提示；versionCode ≥ 34。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
M=android/MiniStub
S=$M/src/com/veradroid/mini
P=$S/MiniPanelActivity.java
G=$S/GuardScrollView.java
JAVAC=javac; JAVA=java
for d in /opt/homebrew/opt/openjdk/bin /usr/local/opt/openjdk/bin; do [ -x $d/javac ] && { JAVAC=$d/javac; JAVA=$d/java; }; done
if "$JAVAC" -version >/dev/null 2>&1; then
    T=$(mktemp -d)
    "$JAVAC" -encoding UTF-8 -nowarn -d $T $S/TapGuard.java $M/tests-jvm/com/veradroid/mini/TapGuardTest.java 2>&1 | grep -v '^Note'
    "$JAVA" -Dfile.encoding=UTF-8 -cp $T com.veradroid.mini.TapGuardTest || fail=1
    rm -rf $T
else
    echo "tapguard: no JDK, JVM part skipped"
fi
grep -q '^import android\.' $S/TapGuard.java && F "TapGuard must stay plain Java"
need() { grep -qF "$2" "$1" || F "$(basename "$1"): $3"; }
need $P 'ScrollView scroller = new GuardScrollView(this);' 'panel scroller is the guarded one'
need $G 'class GuardScrollView extends ScrollView' 'GuardScrollView is a ScrollView'
need $G 'case MotionEvent.ACTION_UP: return guard.up(' 'intercepts at the lift when it was a swipe'
need $G 'case MotionEvent.ACTION_DOWN: return guard.swiping();' 'intercepts a touch that lands while settling'
# 移动途中不能拦（会抢走背光 / 色温滑块的横向拖动）
sed -n '/onInterceptTouchEvent/,/^    }/p' $G | grep -q 'ACTION_MOVE' && F "GuardScrollView must not intercept on MOVE (seek bars)"
need $G 'protected void onScrollChanged' 'tracks scrolling for the settle window'
# 推荐设置：标题行的小按钮
need $P 'header.addView(recoTopBtn, recoTopLp);' 'reco button sits in the header row'
grep -A1 'LayoutParams recoTopLp = new' $P | grep -q 'LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT)' || F "reco button must be WRAP_CONTENT (not the whole row)"
grep -q 'makeFlexButton("", recoRow' $P && F "reco must not be a full-row button in the more drawer any more"
grep -q 'moreContainer.addView(recoRow)' $P && F "reco row must not be in the more drawer"
need $P '.positive("套用", doReco)' 'apply asks first'
need $P '撤销推荐' 'undo label'
grep -q 'android:versionCode="\(3[4-9]\|[4-9][0-9]\)"' $M/AndroidManifest.xml || F "MiniStub versionCode must be >= 34"
[ $fail = 0 ] && echo "tapguard_test: ok"
exit $fail
