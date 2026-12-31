#!/bin/sh
# #579：找不到封面时要写明原因（编号出现几次、后面有没有网址、网址像不像封面、缓存里有没有），
# 而且重编面板程序不能把 2026 款机型的屏幕库支持丢掉（见 tools/minipanel/README.md 的编译步骤）。
cd "$(dirname "$0")/.." || exit 1
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
S=tools/minipanel/vdminipanel.c; B=host/bin/vdminipanel
grep -q 'occ=%d url=%d nourl=%d other=%d miss=%d last=%s' $S && ok "source prints the reason fields" || bad "source lacks the reason fields"
grep -q "c != '='" $S && ok "the printed URL carries no '=' (the host parses bookid= from this line)" || bad "URL may carry '='"
grep -q 'g_cd_occ = g_cd_url = g_cd_nourl = g_cd_other = g_cd_miss = 0' $S && ok "counters reset per run" || bad "counters not reset"
# 二进制要和源码一起更新：里面有同一个格式串
LC_ALL=C grep -aq 'occ=%d url=%d nourl=%d other=%d miss=%d last=%s' $B && ok "binary was rebuilt from this source" || bad "binary is older than the source (rebuild it)"
# 屏幕库：带 KT7 / PW7 的那份（旧库的版本串是 v1.25.0-git，新机型上画不出来）
LC_ALL=C grep -aq 'v1.25.0-543-g886f25f-vd-kt7pw7' $B && LC_ALL=C grep -aq 'PaperWhite 7' $B && ok "binary links the FBInk build that knows KT7 / PW7" || bad "binary links an FBInk without KT7 / PW7"
[ "$(head -c 4 $B | od -An -c | tr -d ' ')" = '177ELF' ] && [ "$(od -An -tu2 -j 18 -N 2 $B | tr -d ' ')" = 40 ] && ok "ARM ELF" || bad "not an ARM ELF"
# 宿主（完整版 saver.sh 同款）从这一行取编号的写法，带上新字段后仍然取对
line='no cover for current bookid=CB_TESTbk0xJ54878879WDlAFWX (root=/proc/1/root webp_hit=0 occ=2 url=1 nourl=1 other=0 miss=1 last=https://res.weread.qq.com/wrepub/CB_TESTbk0xJ54878879WDlAFWX_parsecover?x_1)'
id=$(printf '%s\n' "$line" | sed -n 's/.*bookid=\([A-Za-z0-9_.-][A-Za-z0-9_.-]*\).*/\1/p' | head -1)
[ "$id" = CB_TESTbk0xJ54878879WDlAFWX ] && ok "host still extracts the bookId from the longer line" || bad "host extraction broke: $id"
# #579 / #595：导入书的封面网址 “…_parsecover” 没有扩展名，要在它后面截断（数据库里后面紧跟下一列的字节）
grep -q 'strstr(url, "_parsecover")' $S && LC_ALL=C grep -aq '_parsecover' $B && ok "imported-book cover URLs are cut right after _parsecover (source and binary)" || bad "no _parsecover trim in source or binary"
[ $fail = 0 ] && echo "cover_why_test: PASS" || { echo "cover_why_test: FAIL"; exit 1; }
