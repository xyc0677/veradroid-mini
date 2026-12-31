#!/bin/sh
# 阅读与耗电统计（功能清单 R16）的离线测试：
#  1. 宿主 host/boot/lib/readstat.sh：假时钟 / 假标记文件跑 rd_tick，看什么时候算“在读”、什么时候写一段、断开怎么收尾；
#  2. MiniStub 的 ReadStats.java（有 javac / java 时）：用最小的 android 桩类编译，喂假的 reading.log / battery.log，
#     看并进 usage_stats 的键（和完整版一样）、重复打开不重复加、耗电按 读书 / 回 Kindle / 休眠 分开算。
# 用法：sh tests/readstats_test.sh   全过返回 0
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); echo "  [PASS] $1"; }
bad()  { FAIL=$((FAIL + 1)); echo "  [FAIL] $1" >&2; }

echo "--- host readstat.sh ---"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
host_run() { # 场景脚本（在子 shell 里跑，能用 tick / touch_now 等）
    rm -rf $T/h; mkdir -p $T/h/w $T/h/x $T/h/sys
    W=$T/h/w X=$T/h/x SYS=$T/h/sys REPO_DIR=$REPO_DIR sh -c '
        . "$REPO_DIR/host/boot/lib/readstat.sh"
        echo "1000 1800000000" > $W/clk
        rd_up()   { read -r u _ < $W/clk; echo $u; }
        rd_wall() { read -r _ w < $W/clk; echo $w; }
        rd_mtime() { [ -e "$1" ] && cat "$1.mt" 2>/dev/null || echo 0; }
        rd_clock() { RD_UP=$(rd_up); RD_WALL=$(rd_wall); RD_TOUCH=$(rd_mtime $X/lasttouch); _i=$(rd_mtime $W/lastinput); [ "$_i" -gt "$RD_TOUCH" ] && RD_TOUCH=$_i; return 0; }   # 假时钟；真的 rd_clock 在 fork_cut3_test.sh 里测
        adv()  { read -r u w < $W/clk; echo "$((u + $1)) $((w + $1))" > $W/clk; }        # 醒着过了 $1 秒
        susp() { read -r u w < $W/clk; echo "$((u + $1)) $((w + $1))" > $W/clk; }       # 休眠了 $1 秒（uptime 含休眠）
        touch_now() { : > $X/lasttouch; rd_wall > $X/lasttouch.mt; }
        tick() { adv ${1:-20}; rd_tick; }
        : > $W/booted
        '"$1"'
    '
}
# 一直在读、每 20 秒一轮、每分钟摸一次屏：满 5 分钟写一段（300 秒）
out=$(host_run 'touch_now; rd_tick; i=0; while [ $i -lt 16 ]; do [ $((i % 3)) = 0 ] && touch_now; tick 20; i=$((i+1)); done; cat $SYS/reading.log; echo "cur=$(cat $X/reading.cur)"')
case "$out" in "1800000000 300"*"cur="*) ok "reading 5+ min writes one 300 s chunk, rest pending in reading.cur" ;; *) bad "continuous reading chunk: [$out]" ;; esac
# 5 分钟不碰屏：不算，攒着的写出去
out=$(host_run 'touch_now; rd_tick; tick 20; tick 20; tick 20; i=0; while [ $i -lt 20 ]; do tick 20; i=$((i+1)); done; cat $SYS/reading.log; [ -f $W/rd.cur ] && echo STILL')
case "$out" in *STILL*) bad "idle: still accumulating [$out]" ;; "1800000000 "*) n=${out#* }; [ "$n" -ge 280 ] && [ "$n" -le 320 ] && ok "5 min without touch stops counting ($n s)" || bad "idle cutoff wrong: $n" ;; *) bad "idle: no chunk [$out]" ;; esac
# 回到 Kindle（冻结）：马上收尾
out=$(host_run 'touch_now; rd_tick; tick 20; tick 20; tick 20; : > $W/frozen; tick 60; cat $SYS/reading.log; [ -f $W/rd.cur ] && echo STILL; [ -f $X/reading.cur ] && echo CUR')
[ "$out" = "1800000000 60" ] && ok "freeze (back to Kindle) flushes the pending chunk" || bad "freeze flush: [$out]"
# 屏保：一样收尾，不算屏保时间
out=$(host_run 'touch_now; rd_tick; tick 20; : > $W/saver_frozen; tick 120; tick 120; cat $SYS/reading.log')
[ "$out" = "1800000000 20" ] && ok "saver flushes, saver time not counted" || bad "saver: [$out]"
# 中间休眠（两轮隔了 10 分钟）：前一段收尾，休眠的 10 分钟不算
out=$(host_run 'touch_now; rd_tick; tick 20; tick 20; susp 600; touch_now; rd_tick; tick 20; cat $SYS/reading.log; cat $X/reading.cur')
case "$out" in "1800000000 40"*"1800000640 20") ok "gap > 90 s (suspend) closes the chunk, gap not counted" ;; *) bad "suspend gap: [$out]" ;; esac
# 最前面不是单应用（$X/fg 是别的包）：不算
out=$(host_run 'echo com.example.other > $X/fg; touch_now; rd_tick; tick 20; tick 20; cat $SYS/reading.log 2>/dev/null; [ -f $W/rd.cur ] && echo STILL')
[ "$out" = "" ] && ok "other foreground app not counted" || bad "other fg: [$out]"
# 不到 5 秒的不记；rd_flush（stop.sh 调）把攒着的写出去
out=$(host_run 'touch_now; rd_tick; adv 3; rd_tick; rd_flush; cat $SYS/reading.log 2>/dev/null; echo "--"; touch_now; rd_tick; tick 20; tick 20; rd_flush; cat $SYS/reading.log; [ -f $W/rd.cur ] && echo STILL')
case "$out" in "--"*"40") ok "sub-5 s chunk dropped; rd_flush writes pending (stop.sh)" ;; *) bad "flush: [$out]" ;; esac
# reading.log 镜像给面板（644）
out=$(host_run 'touch_now; rd_tick; i=0; while [ $i -lt 16 ]; do touch_now; tick 20; i=$((i+1)); done; cmp -s $SYS/reading.log $X/reading.log && echo SAME; ls -l $X/reading.log | cut -c1-10')
case "$out" in SAME*"-rw-r--r--") ok "reading.log mirrored to kfb (0644)" ;; *) bad "mirror: [$out]" ;; esac

echo "--- wiring ---"
grep -q 'compile energy readstat tz' "$REPO_DIR/host/boot/veradroid.sh" && ok "veradroid.sh loads readstat.sh" || bad "veradroid.sh does not load readstat.sh"
grep -q 'type rd_tick >/dev/null 2>&1 && rd_tick' "$REPO_DIR/host/boot/lib/watchdog.sh" && ok "watchdog calls rd_tick" || bad "watchdog does not call rd_tick"
grep -q 'readstat.sh" && rd_flush' "$REPO_DIR/host/boot/stop.sh" && ok "stop.sh flushes pending reading time" || bad "stop.sh does not flush reading time"
grep -q '^bat_mirror()' "$REPO_DIR/host/boot/lib/energy.sh" && grep -q '^    bat_mirror$' "$REPO_DIR/host/boot/lib/energy.sh" && ok "energy.sh mirrors battery.log to kfb" || bad "energy.sh has no battery.log mirror"
MP="$REPO_DIR/android/MiniStub/src/com/veradroid/mini/MiniPanelActivity.java"
grep -q '"阅读与耗电统计"' "$MP" && grep -q 'ReadStats.report(this, singleApp)' "$MP" && ok "panel has the stats entry" || bad "panel stats entry missing"

echo "--- ReadStats.java ---"
JAVAC=; JAVA=
for c in javac /opt/homebrew/opt/openjdk/bin/javac; do "$c" -version >/dev/null 2>&1 && { JAVAC=$c; break; }; done
for c in java /opt/homebrew/opt/openjdk/bin/java; do "$c" -version >/dev/null 2>&1 && { JAVA=$c; break; }; done
if [ -z "$JAVAC" ] || [ -z "$JAVA" ]; then
    echo "  [SKIP] no working javac / java"
else
    J=$T/j; mkdir -p $J/src/android/content $J/src/com/veradroid/mini $J/kfb $J/out
    cat > $J/src/android/content/SharedPreferences.java <<'EOF'
package android.content;
public interface SharedPreferences {
    long getLong(String k, long d); String getString(String k, String d); Editor edit(); java.util.Map<String, ?> getAll();
    interface Editor { Editor putLong(String k, long v); Editor putString(String k, String v); boolean commit(); void apply(); }
}
EOF
    cat > $J/src/android/content/Context.java <<'EOF'
package android.content;
public class Context {
    public static final int MODE_PRIVATE = 0;
    public final java.util.HashMap<String, Object> store = new java.util.HashMap<String, Object>();
    public SharedPreferences getSharedPreferences(String n, int m) {
        final java.util.HashMap<String, Object> s = store;
        return new SharedPreferences() {
            public long getLong(String k, long d) { Object o = s.get(k); return o == null ? d : (Long) o; }
            public String getString(String k, String d) { Object o = s.get(k); return o == null ? d : (String) o; }
            public java.util.Map<String, ?> getAll() { return s; }
            public Editor edit() {
                final java.util.HashMap<String, Object> p = new java.util.HashMap<String, Object>();
                return new Editor() {
                    public Editor putLong(String k, long v) { p.put(k, v); return this; }
                    public Editor putString(String k, String v) { p.put(k, v); return this; }
                    public boolean commit() { s.putAll(p); return true; }
                    public void apply() { commit(); }
                };
            }
        };
    }
}
EOF
    cat > $J/src/com/veradroid/mini/KfbBridge.java <<'EOF'
package com.veradroid.mini;
final class KfbBridge {
    static java.util.Map<String, String> readStatus(android.content.Context c) {
        java.util.HashMap<String, String> m = new java.util.HashMap<String, String>();
        m.put("battery", "57"); m.put("charging", "0"); m.put("batdrain", "2.5"); m.put("batmins", "90");
        return m;
    }
}
EOF
    cp "$REPO_DIR/android/MiniStub/src/com/veradroid/mini/ReadStats.java" $J/src/com/veradroid/mini/
    now=$(date +%s)
    # 阅读：今天两段 + 昨天一段 + 一行坏的 + 1970 年的
    {
        echo "$((now - 3600)) 300"; echo "$((now - 3000)) 120"; echo "$((now - 86400 - 600)) 600"; echo "garbage line"; echo "100 50"
    } > $J/kfb/reading.log
    echo "$((now - 60)) 45" > $J/kfb/reading.cur
    # 电量：过去一天，读书 2 小时掉 8%，休眠 8 小时（一行隔 8 小时）掉 2%，充电一段不算
    b0=$((now - 20 * 3600))
    {
        i=0; while [ $i -le 12 ]; do echo "$((b0 + i * 600)) $((90 - i * 8 / 12)) 0 run"; i=$((i + 1)); done
        echo "$((b0 + 12 * 600 + 8 * 3600)) 80 0 saver"
        echo "$((b0 + 12 * 600 + 8 * 3600 + 600)) 85 1 run"
        echo "$((b0 + 12 * 600 + 8 * 3600 + 1200)) 90 1 run"
    } > $J/kfb/battery.log
    cat > $J/src/T.java <<EOF
import com.veradroid.mini.*;
public class T {
    public static void main(String[] a) throws Exception {
        com.veradroid.mini.ReadStatsT.run("$J/kfb/");
    }
}
EOF
    cat > $J/src/com/veradroid/mini/ReadStatsT.java <<'EOF'
package com.veradroid.mini;
public class ReadStatsT {
    static int fail = 0;
    static void check(boolean b, String what) { System.out.println((b ? "  [PASS] " : "  [FAIL] ") + what); if (!b) fail++; }
    public static void run(String kfb) {
        ReadStats.KFB = kfb;
        android.content.Context c = new android.content.Context();
        String pkg = "com.tencent.weread.eink";
        String r1 = ReadStats.report(c, pkg);
        java.util.HashMap<String, Object> s = c.store;
        String today = new java.text.SimpleDateFormat("yyyyMMdd", java.util.Locale.US).format(new java.util.Date());
        Object tot = s.get("read.total.ms");
        check(Long.valueOf(1020000L).equals(tot), "read.total.ms = 1020 s (bad / 1970 lines skipped): " + tot);
        Object td = s.get("read." + today + ".ms");
        boolean early = new java.util.Date().getHours() < 1;  // 刚过零点时“今天”的两段可能落在昨天
        check(early || Long.valueOf(420000L).equals(td), "read.<today>.ms = 420 s: " + td);
        check(s.get("read.app." + pkg + ".total.ms") != null && pkg.equals(s.get("read.apps")), "per-app keys like the full version");
        ReadStats.report(c, pkg);
        check(Long.valueOf(1020000L).equals(s.get("read.total.ms")), "opening twice does not double count");
        check(r1.contains("【阅读时长】") && r1.contains("今天 ") && r1.contains("本周") && r1.contains("近 4 周") && r1.contains("累计 17 分钟"), "report has day / week / total");
        check(r1.contains("读书时 2 小时") && r1.contains("掉了 8%") && r1.contains("每小时约 4.0%"), "run drain 8% over 2 h = 4.0%/h");
        check(r1.contains("休眠 / 屏保时 8 小时") && r1.contains("掉了 2%"), "sleep gap counted as sleep, 2%");
        check(r1.contains("当前电量 57%") && r1.contains("2.5% / 小时"), "current battery + drain since start");
        check(r1.contains("休眠时耗电正常"), "sleep rate 0.25%/h is normal");
        if (fail > 0 || System.getenv("SHOW") != null) System.out.println(r1);
        if (fail > 0) System.exit(1);
    }
}
EOF
    if "$JAVAC" -encoding UTF-8 -d $J/out $(find $J/src -name '*.java') >$J/javac.log 2>&1; then
        ok "ReadStats.java compiles (stubbed android)"
        if "$JAVA" -cp $J/out T > $J/run.log 2>&1; then
            cat $J/run.log; PASS=$((PASS + $(grep -c '\[PASS\]' $J/run.log)))
        else
            cat $J/run.log >&2; FAIL=$((FAIL + 1 + $(grep -c '\[FAIL\]' $J/run.log)))
        fi
    else
        cat $J/javac.log >&2; bad "ReadStats.java does not compile"
    fi
fi
echo "=== readstats_test: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
