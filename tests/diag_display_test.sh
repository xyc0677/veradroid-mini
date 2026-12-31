#!/bin/sh
# 面板“上传日志”（mini_diag_upload）带上查“屏幕不刷新”要的东西（#422 / #423：KPW4 微信读书看完“想法”返回后页面不刷新，
# 诊断里 logcat 是空的（logd 停着），epd.log 只记画出去的区域，分不清是显示桥没收到帧还是收到了没画）：
#  - 拷 epd.log 之前先给显示桥发 STATS（刷新计数写进 epd.log）
#  - dumpsys SurfaceFlinger（图层列表 + hwcomposer.kindle 的帧计数），限 192 KB
#  - dumpsys window windows 只留窗口 / 焦点 / 可见性几行
# 在电脑上把 Android、显示桥、curl 都换成假的，实跑一遍函数，看上传的归档里有没有这些文件、内容对不对。
cd "$(dirname "$0")/.." || exit 2
fail=0
F() { echo "FAIL: $*"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/sys" "$T/vd" "$T/w" "$T/x/ctl" "$T/bin" "$T/up"

# 假 curl：把 -F file=@<归档> 拷出来，回一个服务器文件名
cat > "$T/bin/curl" <<EOF
#!/bin/sh
for a in "\$@"; do case "\$a" in file=@*) cp "\${a#file=@}" "$T/up/diag.tgz" ;; esac; done
printf '{"ok":true,"file":"TEST-1.tgz"}\nhttp=200'
EOF
# 假的容器入口：vd_in 给出的前缀就是它，按第一个参数假装成 Android 里的命令
cat > "$T/bin/fakein" <<'EOF'
#!/bin/sh
case "$1" in
    /system/bin/dumpsys)
        case "$2" in
            SurfaceFlinger)
                echo "Visible layers (count = 2)"
                echo "+ Layer 0x1 (com.tencent.weread.eink/com.tencent.weread.ReaderFragmentActivity)"
                echo "hwc_kindle: 1072x1448 30 Hz, frames written here 10 + unchanged 3, GLES frames 2, y8=1 (frames 9)"
                # 很长的输出要被截断
                i=0; while [ $i -lt 4000 ]; do echo "padding line $i ......................................................"; i=$((i + 1)); done ;;
            window)
                echo "WINDOW MANAGER WINDOWS (dumpsys window windows)"
                echo "  Window #0 Window{abc u0 com.tencent.weread.eink/com.tencent.weread.ReaderFragmentActivity}:"
                echo "    mAttrs=WM.LayoutParams{(0,0)(fillxfill) ty=1}"
                echo "    unrelated noise line"
                echo "    mHasSurface=true mShownPosition=[0,0] isReadyForDisplay()=true"
                echo "  mCurrentFocus=Window{abc u0 com.tencent.weread.eink/com.tencent.weread.ReaderFragmentActivity}" ;;
            meminfo) echo "Total RAM: 1" ;;
        esac ;;
    /system/bin/logcat) echo "logcat read failure" ;;
esac
EOF
chmod +x "$T/bin/curl" "$T/bin/fakein"
echo "[1] epd: started" > "$T/w/epd.log"
echo $$ > "$T/w/pid"
echo 0.4.99 > "$T/vd/build"
echo pw4 > "$T/sys/model"

PATH="$T/bin:$PATH" SYS=$T/sys VD=$T/vd W=$T/w X=$T/x TDIR=$T LOG=$T/sys/veradroid.log FAKE=$T sh -c '
    . host/boot/lib/mini-diag.sh
    vd_timeout() { shift; "$@"; }
    vd_in() { echo "$FAKE/bin/fakein"; }
    epd_send() { echo "$*" >> "$FAKE/epd.sent"; echo "[2] epd: stats sent=1" >> "$W/epd.log"; }
    sleep() { :; }
    mini_diag_upload
' >/dev/null 2>&1

grep -q '^OK:TEST-1.tgz' "$T/x/ctl/diag.res" 2>/dev/null || F "upload did not report OK: $(cat "$T/x/ctl/diag.res" 2>/dev/null)"
[ "$(cat "$T/epd.sent" 2>/dev/null)" = STATS ] || F "STATS not sent to the display bridge before collecting: $(cat "$T/epd.sent" 2>/dev/null)"
mkdir -p "$T/ex"
tar -xzf "$T/up/diag.tgz" -C "$T/ex" 2>/dev/null || F "no archive uploaded"
grep -q 'epd: stats sent=' "$T/ex/epd.log" 2>/dev/null || F "epd.log copied before STATS was written"
grep -q 'hwc_kindle: 1072x1448' "$T/ex/dumpsys-sf.txt" 2>/dev/null || F "dumpsys-sf.txt missing the hwcomposer counters"
sz=$(wc -c < "$T/ex/dumpsys-sf.txt" 2>/dev/null | tr -d ' ')
[ "${sz:-0}" -le 196608 ] && [ "${sz:-0}" -gt 100000 ] || F "dumpsys-sf.txt not capped at 192 KB (size ${sz:-none})"
grep -q 'Window #0' "$T/ex/dumpsys-window.txt" 2>/dev/null && grep -q 'mCurrentFocus=' "$T/ex/dumpsys-window.txt" \
    && grep -q 'mHasSurface=true' "$T/ex/dumpsys-window.txt" || F "dumpsys-window.txt missing window / focus lines"
grep -q 'unrelated noise' "$T/ex/dumpsys-window.txt" 2>/dev/null && F "dumpsys-window.txt not filtered"

# Android 冻着时（回 Kindle / 屏保）不进容器：不该有这两个文件，也不能卡住
rm -rf "$T/up/diag.tgz" "$T/ex" "$T/epd.sent"; touch "$T/w/frozen"
PATH="$T/bin:$PATH" SYS=$T/sys VD=$T/vd W=$T/w X=$T/x TDIR=$T LOG=$T/sys/veradroid.log FAKE=$T sh -c '
    . host/boot/lib/mini-diag.sh
    vd_timeout() { shift; "$@"; }
    vd_in() { echo "$FAKE/bin/fakein"; }
    sleep() { :; }
    mini_diag_upload
' >/dev/null 2>&1
mkdir -p "$T/ex"; tar -xzf "$T/up/diag.tgz" -C "$T/ex" 2>/dev/null || F "frozen: no archive uploaded"
[ -e "$T/ex/dumpsys-sf.txt" ] && F "frozen: must not dumpsys into a frozen container"
[ -e "$T/ex/epd.log" ] || F "frozen: epd.log missing (no epd_send must not break collection)"

[ $fail = 0 ] && echo "diag_display_test: PASS"
exit $fail
