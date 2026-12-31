#!/bin/sh
# 完整面板不起 am 也能打开（#613：am 要先起一个 Java 进程，老机型上好几秒）。cmd.sh android_panel_open：面板应用的进程活着时
# 先放 ctl/act.panel，文件 0.8 秒内被删掉（应用回了 ctlack）就算开好、不起 am；没人删、进程不在、PANEL_FAST=0 时照旧走 am。
# MiniStub 侧：PanelTrigger（FileObserver 看 act.panel、startActivity、回 ctlack）由 MiniApp.onCreate 启动。
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
PASS=0; FAIL=0
ok() { echo "PASS $*"; PASS=$((PASS + 1)); }
bad() { echo "FAIL $*"; FAIL=$((FAIL + 1)); }
run() { # 情形 -> "am=<次数>|fast=<0|1>|left=<act.panel 还在不在>|answered=<有没有“没回应”那行>"
    T=$(mktemp -d)
    CASE=$1 TDIR=$T REPO_DIR=$REPO_DIR sh -c '
        VD="$TDIR/vd"; SYS="$TDIR/sys"; W="$TDIR/w"; X="$W/kfb"; LOG="$TDIR/vd.log"
        mkdir -p "$VD/boot/lib" "$SYS" "$X/ctl" "$X/home"
        : > "$LOG"; echo 0 > "$TDIR/am.cnt"
        t() { echo "$*" >> "$LOG"; }
        alive() { [ -f "$1" ] && kill -0 "$(cat "$1" 2>/dev/null)" 2>/dev/null; }
        panel_noanim() { :; }
        status_write() { :; }
        adb_sh_t() { c=$(cat "$TDIR/am.cnt"); echo $((c + 1)) > "$TDIR/am.cnt"; echo "Starting: Intent { cmp=com.veradroid.mini/.MiniPanelActivity }"; return 0; }
        . "$REPO_DIR/host/boot/lib/cmd.sh"
        case "$CASE" in
            answers)   pidof() { return 0; }
                       ( i=0; while [ $i -lt 20 ]; do [ -e "$X/ctl/act.panel" ] && { rm -f "$X/ctl/act.panel"; break; }; sleep 1; i=$((i + 1)); done ) & ;;   # 充当面板应用：看到文件、过一会儿回确认
            silent)    pidof() { return 0; } ;;                                         # 进程在，但没人回确认（旧版面板应用）
            dead)      pidof() { return 1; } ;;                                         # 进程不在
            off)       pidof() { return 0; }; PANEL_FAST=0 ;;
            defcfg)    pidof() { return 0; }; . "$REPO_DIR/host/boot/mini-config.conf"      # 默认配置：PANEL_COMPONENT 写着 MiniPanelActivity，也要走快路
                       ( i=0; while [ $i -lt 20 ]; do [ -e "$X/ctl/act.panel" ] && { rm -f "$X/ctl/act.panel"; break; }; sleep 1; i=$((i + 1)); done ) & ;;
            custom)    pidof() { return 0; }; PANEL_COMPONENT=com.example.other/.Panel ;;   # 指定了别的界面：只能走 am
            late|latethaw|lateold)                                                      # 面板应用 2 拍以后才回应（平时等 8 拍 = 0.8 秒；测试里 1 拍 = 1 秒，所以这里让它第 12 拍才回）
                       pidof() { return 0; }
                       echo "1000.00 1.0" > "$TDIR/uptime"; VD_PROC_UPTIME="$TDIR/uptime"
                       case "$CASE" in late) echo 990 > "$W/helpers.up" ;; latethaw) mkdir -p "$W/thawing" ;; lateold) echo 900 > "$W/helpers.up" ;; esac   # 10 秒前刚回来 / 正在解冻 / 100 秒前回来的
                       ( sleep 12; rm -f "$X/ctl/act.panel" ) & ;;
        esac
        usleep() { sleep 1; }       # 测试里把 0.1 秒一拍放慢成 1 秒一拍，时序才稳
        android_panel_open
        i=0
        while [ $i -lt 30 ]; do [ ! -f "$W/panel.am.pid" ] && [ $i -ge 2 ] && { grep -q "opened by the panel app itself" "$LOG" || [ "$(cat "$TDIR/am.cnt")" -ge 1 ]; } && break; sleep 1; i=$((i + 1)); done
        echo "am=$(cat "$TDIR/am.cnt")|fast=$(grep -c "opened by the panel app itself" "$LOG")|left=$([ -e "$X/ctl/act.panel" ] && echo 1 || echo 0)|noanswer=$(grep -c "did not answer" "$LOG")"
    ' 2>/dev/null
    rm -rf "$T"
}
o=$(run answers); [ "$o" = "am=0|fast=1|left=0|noanswer=0" ] && ok "面板应用回了确认：不起 am ($o)" || bad "面板应用回了确认却还是走了 am：$o"
o=$(run silent);  [ "$o" = "am=1|fast=0|left=0|noanswer=1" ] && ok "没人回确认：0.8 秒后走 am，文件收走 ($o)" || bad "没人回确认时：$o"
o=$(run dead);    [ "$o" = "am=1|fast=0|left=0|noanswer=0" ] && ok "面板应用进程不在：直接走 am ($o)" || bad "进程不在时：$o"
o=$(run off);     [ "$o" = "am=1|fast=0|left=0|noanswer=0" ] && ok "PANEL_FAST=0：直接走 am ($o)" || bad "PANEL_FAST=0 时：$o"
o=$(run defcfg);  [ "$o" = "am=0|fast=1|left=0|noanswer=0" ] && ok "默认配置（PANEL_COMPONENT=MiniPanelActivity）：走快路、不起 am ($o)" || bad "默认配置下没走快路（0.4.122 第一版候选就是这样，走查量到仍是 am）：$o"
o=$(run late);     [ "$o" = "am=0|fast=1|left=0|noanswer=0" ] && ok "刚回来 10 秒，面板应用晚回应：多等、不起 am ($o)" || bad "刚回来时没有多等面板应用：$o"
o=$(run latethaw); [ "$o" = "am=0|fast=1|left=0|noanswer=0" ] && ok "正在解冻，面板应用晚回应：多等、不起 am ($o)" || bad "正在解冻时没有多等面板应用：$o"
o=$(run lateold);  [ "$o" = "am=1|fast=0|left=0|noanswer=1" ] && ok "回来已经 100 秒，面板应用晚回应：照旧 0.8 秒后走 am ($o)" || bad "平时也在多等：$o"
o=$(run custom);  [ "$o" = "am=1|fast=0|left=0|noanswer=0" ] && ok "指定了别的面板界面：直接走 am ($o)" || bad "指定别的界面时：$o"
grep -q '^PANEL_COMPONENT=com.veradroid.mini/.MiniPanelActivity$' "$REPO_DIR/host/boot/mini-config.conf" && grep -q '^    PANEL_COMPONENT=com.veradroid.mini/.MiniPanelActivity$' "$REPO_DIR/host/boot/lib/settings.sh" \
    && ok "两处默认的 PANEL_COMPONENT 和 cmd.sh 认的默认值一致" || bad "默认的 PANEL_COMPONENT 变了，cmd.sh android_panel_open 里认的默认值要跟着改"
S=$REPO_DIR/android/MiniStub
grep -q 'android:name=".MiniApp"' "$S/AndroidManifest.xml" && grep -q 'PanelTrigger.start(this)' "$S/src/com/veradroid/mini/MiniApp.java" \
    && grep -q '"act.panel".equals(name)' "$S/src/com/veradroid/mini/PanelTrigger.java" && grep -q 'KfbBridge.sendCmd("ctlack act.panel")' "$S/src/com/veradroid/mini/PanelTrigger.java" \
    && grep -q 'private static FileObserver observer' "$S/src/com/veradroid/mini/PanelTrigger.java" \
    && ok "MiniStub：MiniApp 启动 PanelTrigger，看 act.panel、回 ctlack，observer 是静态强引用" || bad "MiniStub 侧不完整"
grep -q 'notice.\*|act.\*)' "$REPO_DIR/host/boot/lib/cmd.sh" && ok "宿主的 ctlack 认 act.*（收到就删文件）" || bad "宿主的 ctlack 不认 act.*"
echo "=== panel_fast_open_test: PASS=$PASS FAIL=$FAIL ==="
[ "$FAIL" -eq 0 ]
