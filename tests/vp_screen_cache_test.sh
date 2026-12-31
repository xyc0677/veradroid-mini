#!/bin/sh
# 整屏进度画面的缓存：第一次一笔一笔画并存下帧缓冲；一模一样的一屏第二次只写回帧缓冲 + 刷新一次；内容变了不命中
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
T=$(mktemp -d); mkdir -p $T/sys $T/cache
echo 8 > $T/sys/bits_per_pixel; echo "1088,2896" > $T/sys/virtual_size; echo 3 > $T/sys/rotate; echo 1088 > $T/sys/stride
# 假 fbink：每次调用记一行，并往“帧缓冲”里追加一点内容（模拟画上去了）
cat > $T/fbink <<EOS
#!/bin/sh
echo "\$*" >> $T/calls
case "\$*" in *"-e"*) echo "viewWidth=1072;viewHeight=1448;screenWidth=1072;screenHeight=1448;";; esac
case "\$*" in *" -t "*|*" -k "*) printf 'x' >> $T/fb ;; esac
exit 0
EOS
chmod +x $T/fbink; : > $T/font.ttf
run() { # $1 标题
    : > $T/calls
    VP_FBDEV=$T/fb VP_FBSYS=$T/sys VP_CACHE_DIR=$T/cache sh -c "
        . host/boot/lib/progress.sh 2>/dev/null
        VP_FB=$T/fbink; VP_FZB=$T/font.ttf; VP_FZR=$T/font.ttf; VP_FEN=$T/font.ttf; VP_W=1072; VP_H=1448; VP_MODE=fb
        VP_TITLE='$1'; VP_CAPS=BACK; VP_SUB=sub; VP_FOOT=foot; VP_STEPS=; VP_HEAD=wait; VP_REF=0; VP_N=20
        vp_screen; echo \"hit=\${VP_CACHE_HIT:-0} on=\$VP_ON cells=\$VP_CELLS\"" 2>/dev/null
}
printf 'OLD' > $T/fb
r1=$(run "标题一"); n1=$(wc -l < $T/calls | tr -d ' ')
[ "$r1" = "hit=0 on=1 cells=-1" ] && [ "$n1" -gt 8 ] && ok "first time: drawn stroke by stroke ($n1 fbink calls)" || bad "first draw: $r1 calls=$n1"
ls $T/cache/*.fb >/dev/null 2>&1 && ok "frame saved after the first draw" || bad "no cache file"
drawn=$(md5sum < $T/fb | cut -c1-32)
printf 'SOMETHING ELSE ON SCREEN' > $T/fb
r2=$(run "标题一"); n2=$(wc -l < $T/calls | tr -d ' ')
[ "$r2" = "hit=1 on=1 cells=-1" ] && [ "$n2" = 1 ] && ok "same screen again: one fbink call (the refresh), same state" || bad "second draw: $r2 calls=$n2 ($(cat $T/calls))"
[ "$(md5sum < $T/fb | cut -c1-32)" = "$drawn" ] && ok "framebuffer restored byte for byte" || bad "framebuffer differs after cache hit"
r3=$(run "标题二"); n3=$(wc -l < $T/calls | tr -d ' ')
[ "${r3%% *}" = "hit=0" ] && [ "$n3" -gt 8 ] && ok "different text: not served from the cache" || bad "changed text hit the cache: $r3"
echo 16 > $T/sys/bits_per_pixel; rm -f $T/cache/*.fb
r4=$(run "标题一"); ls $T/cache/*.fb >/dev/null 2>&1 && bad "cached on a non-8-bit framebuffer" || ok "16-bit framebuffer: cache not used"
echo 8 > $T/sys/bits_per_pixel
i=0; while [ $i -lt 7 ]; do run "标题$i" >/dev/null; i=$((i + 1)); done
[ "$(ls $T/cache/*.fb | wc -l | tr -d ' ')" -le 4 ] && ok "at most 4 cached screens kept" || bad "cache grows: $(ls $T/cache | wc -l)"
rm -rf $T
grep -q 'VP_CACHE_DIR=\$VD/cache/vp' host/boot/lib/framework.sh && ok "the back-to-Kindle wait screen uses the cache" || bad "wait screen not wired"
[ $fail = 0 ] && echo "vp_screen_cache_test: PASS" || { echo "vp_screen_cache_test: FAIL"; exit 1; }
