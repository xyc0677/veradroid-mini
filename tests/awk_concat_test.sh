#!/bin/sh
# 老机型（BusyBox 1.28 的 awk）把 “变量 (…)” 当成函数调用：x = x (c ? a : b) 这种拼接，解析能过，跑到那一行才报
# Call to undefined function，那一段输出就没了。门禁里老机型线会查（oldbb_check.sh 的 AWK_CONCAT），12-27 就是在那一步
# 才拦下来的（energy.sh 里新加的挂起分段统计），白跑了一轮。这里在本机先查一遍：同样的静态规则，扫宿主脚本里所有
# 单引号写的 awk 程序。要拼接就写成 x = x "" (…)，或者用分隔符变量。
cd "$(dirname "$0")/.." || exit 2
T=$(mktemp -d) || exit 2
trap 'rm -rf "$T"' EXIT
find host/boot -type f -name '*.sh' 2>/dev/null | LC_ALL=C sort > "$T/list"
[ -s "$T/list" ] || { echo "awk_concat_test: no scripts found"; exit 1; }
python3 - "$T/list" > "$T/out" <<'PY' || { echo "awk_concat_test: scanner crashed"; exit 1; }
import re, sys
KW = set('if while for return print printf getline in delete do else exit next nextfile function func and or not '
         'length substr index split sub gsub match sprintf sin cos atan2 exp log sqrt int rand srand tolower toupper '
         'system close fflush strftime systime gensub'.split())
k = 0
for name in open(sys.argv[1], encoding='utf-8').read().split('\n'):
    if not name: continue
    s = open(name, encoding='utf-8', errors='replace').read()
    for m in re.finditer(r"(?<![\w.-])awk((?:\s+-[A-Za-z]+(?:\s+(?:[^\s'\"]|'[^']*'|\"[^\"]*\")+)?)*)\s+'", s):
        st = m.end(); en = s.find("'", st)
        if en < 0: continue
        nxt = s[en + 1:en + 2]
        if nxt in ('"', '$') or (nxt and not nxt.isspace() and nxt not in ';|)&<>`'): continue
        prog = s[st:en]; line = s.count('\n', 0, m.start()) + 1; k += 1
        body = re.sub(r'(?<![\w)\]])/(?:[^/\\\n]|\\.)+/', '//', prog)
        body = re.sub(r'"(?:[^"\\\n]|\\.)*"', '""', body)
        funcs = set(re.findall(r'\bfunction\s+([A-Za-z_]\w*)', body))
        for c in re.finditer(r'(?<![\w$])([A-Za-z_]\w*)\s+\(', body):
            w = c.group(1)
            if w in KW or w in funcs: continue
            if re.search(r'\bfunction\s+$', body[:c.start()]): continue
            print('AWK_CONCAT %s:%d: "%s (" is a call to an undefined function on BusyBox 1.28 awk; write %s "" (' % (name, line + body.count('\n', 0, c.start()), w, w))
print('CHECKED %d' % k)
PY
n=$(sed -n 's/^CHECKED //p' "$T/out")
if grep -q '^AWK_CONCAT' "$T/out"; then grep '^AWK_CONCAT' "$T/out"; echo "=== awk_concat_test: FAIL ==="; exit 1; fi
[ "${n:-0}" -ge 100 ] || { echo "awk_concat_test: only ${n:-0} awk programs found, the scanner is not seeing them"; echo "=== awk_concat_test: FAIL ==="; exit 1; }
echo "=== awk_concat_test: PASS ==="
