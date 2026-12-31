#!/usr/bin/env python3
# s1mini：生成 vdpatch 差分（bsdiff 算法；格式为可顺序读的流，设备上 gunzip -c | vdpatch 旧文件 新文件 应用）
# 格式：魔数 "VDP1" + 新文件长度(u32 LE)；之后重复 [x(u32) y(u32) z(i32)][x 字节 diff][y 字节 extra]，x=y=z=0 结束。
# diff 字节与旧文件对应字节相加（mod 256）输出，extra 原样输出，然后旧文件读指针 += x + z。
import sys, struct, gzip, bsdiff4.core as core
old = open(sys.argv[1], 'rb').read(); new = open(sys.argv[2], 'rb').read()
ctrl, bdiff, bextra = core.diff(old, new)
if isinstance(ctrl, (bytes, bytearray)):   # bsdiff4 1.4：控制块是 int64 编码的字节串
    v = [core.decode_int64(ctrl[j:j + 8]) for j in range(0, len(ctrl), 8)]; ctrl = [tuple(v[i:i + 3]) for i in range(0, len(v), 3)]
out = bytearray(b'VDP1' + struct.pack('<I', len(new)))
di = ei = 0
for x, y, z in ctrl:
    out += struct.pack('<IIi', x, y, z); out += bdiff[di:di + x]; out += bextra[ei:ei + y]; di += x; ei += y
out += struct.pack('<IIi', 0, 0, 0)
# 自检：按格式在 Python 里应用一遍
o = 8; op = 0; res = bytearray()
while True:
    x, y, z = struct.unpack_from('<IIi', out, o); o += 12
    if x == 0 and y == 0 and z == 0: break
    d = out[o:o + x]; o += x
    res += bytes((d[k] + old[op + k]) & 255 for k in range(x)) if x < 64 else bytes(map(lambda a, b: (a + b) & 255, d, old[op:op + x]))
    res += out[o:o + y]; o += y; op += x + z
assert bytes(res) == new, 'self-check failed'
with gzip.GzipFile(sys.argv[3], 'wb', compresslevel=9, mtime=0) as g: g.write(out)
print(sys.argv[3], 'ctrl', len(ctrl), 'raw', len(out))
