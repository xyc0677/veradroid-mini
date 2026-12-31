#!/bin/sh
# 老机型的 ash（BusyBox 1.28.3，PW2 / PW3 / KT2 / KV）解析不了跨行的 ${x%%换行*} / ${x#*换行}：报 “missing '}'”，整个文件都加载不了，
# 系统启动不了（12-28 在 PW2 模拟器上抓到：memkeep.sh ui_stall_anr）。换行要放进变量：nl='<换行>'; ${x%%"$nl"*}
cd "$(dirname "$0")/.." || exit 1
python3 - "$@" <<'P'
import glob, re, sys
fs = sys.argv[1:] or sorted(set(glob.glob('host/**/*.sh', recursive=True) + glob.glob('installer/**/*.sh', recursive=True) + glob.glob('cloud/static/*.sh')))
bad = 0
for f in fs:
    s = open(f, encoding='utf-8', errors='replace').read()
    # 整行注释换成空行，行号不变
    s = '\n'.join('' if re.match(r'\s*#', l) else l for l in s.split('\n'))
    for m in re.finditer(r'\$\{[A-Za-z_][A-Za-z0-9_]*(?:##?|%%?)[^}\n]*\n', s):
        bad += 1; print('FAIL: %s:%d: %s' % (f, s.count('\n', 0, m.start()) + 1, m.group(0).strip()))
if len(fs) < 1: print('FAIL: no scripts found'); bad = 1
print('ok: %d scripts, no multi-line ${x%%...} / ${x#...}' % len(fs) if not bad else 'FAILED: %d' % bad)
sys.exit(1 if bad else 0)
P
