#!/bin/sh
# 推荐设置一键套用（R34）：MiniStub assets/appreco.conf（和完整版 VeraHome 的同一份）格式与内容、MiniReco（只套 TAPZONE / TAPZONE_SWAP / TAPZONE_KEY），
# 面板“更多设置”接上了、快照只在本机；点屏翻页的风险提示（R33）；build.sh 把 assets 打进 APK。
# VD_REPO=<完整版仓库> 时：appreco.conf 一字不差、AppReco.java 的 class 以下一样。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL $*"; fail=1; }
M=android/MiniStub
S=$M/src/com/veradroid/mini
C=$M/assets/appreco.conf
[ -f $C ] || { echo "FAIL no $C"; exit 1; }
JAVAC=javac; JAVA=java
for d in /opt/homebrew/opt/openjdk/bin /usr/local/opt/openjdk/bin; do [ -x $d/javac ] && { JAVAC=$d/javac; JAVA=$d/java; }; done
if "$JAVAC" -version >/dev/null 2>&1; then
    T=$(mktemp -d)
    "$JAVAC" -encoding UTF-8 -nowarn -d $T $S/AppReco.java $S/MiniReco.java $M/tests-jvm/com/veradroid/mini/AppRecoTest.java 2>&1 | grep -v '^Note'
    "$JAVA" -Dfile.encoding=UTF-8 -cp $T com.veradroid.mini.AppRecoTest $C || fail=1
    rm -rf $T
else
    echo "appreco: no JDK, JVM part skipped"
fi
for f in $S/AppReco.java $S/MiniReco.java; do grep -q '^import android\.' $f && F "$f must stay plain Java"; done
awk '/^[ \t]*$/ { prev = ""; next } /^#/ { prev = "#"; next } { if (prev != "#") { print "FAIL " FILENAME ":" NR ": no reason comment above: " $0; bad = 1 } prev = "d" } END { exit bad }' $C || fail=1
[ "$(grep -c '音量键翻页”，没开的话，点两侧不会翻页$' $C)" = 3 ] || F "weread note must say tapping the sides won't turn pages"
P=$S/MiniPanelActivity.java
need() { grep -qF "$2" "$1" || F "$(basename "$1"): $3"; }
need $P 'MiniReco.rec(recoLines, recoPkg)' 'panel reads the table for the single app'
need $P 'getSharedPreferences("appreco", MODE_PRIVATE)' 'snapshot in local prefs'
need $P 'btnReco.setText(!done ? "推荐设置" : "撤销推荐");' 'apply / undo button (R59: small button in the header)'
need $P '.title("套用推荐设置？")' 'apply asks first (R59)'
need $P 'TAPZONE_TIP = "开着时两侧的按钮、划线短按会变成翻页；点不动就先在这里关掉"' 'tap zone tip'
need $P 'moreContainer.addView(makeNote(TAPZONE_TIP));' 'tip shown under the tap zone row'
sed -n '/final Map<String, String> reco = MiniReco.rec/,/moreContainer.addView(txtReco);/p' $P | grep -nE 'diag|upload|http|HostReq' && F "reco must not upload anything"
need $M/build.sh 'ASSETS="-A assets"' 'build.sh packs assets'
need $M/build.sh 'AndroidManifest.xml src assets res build.sh' 'build host build ships assets'
if [ -n "${VD_REPO:-}" ]; then
    cmp -s $C "$VD_REPO/android/packages/VeraHome/assets/appreco.conf" || F "appreco.conf differs from VeraHome's"
    a=$(sed -n '/^final class AppReco/,$p' $S/AppReco.java | cksum)
    b=$(sed -n '/^final class AppReco/,$p' "$VD_REPO/android/packages/VeraHome/src/com/veradroid/home/AppReco.java" | cksum)
    [ "$a" = "$b" ] || F "AppReco.java differs from VeraHome's (below the class line)"
fi
[ $fail = 0 ] && echo "appreco_test: ok"
exit $fail
