#!/usr/bin/env python3
# s1mini：B2.jar = 原 services.jar 的 META-INF 原样 + classes.dex（补丁 dex：AppErrors 三个类）+ classes2.dex（原 jar 的 classes.dex
# 压缩数据逐字节照搬，只改名字）。这样设备上从镜像里的原 jar 用很小的差分就能拼出来。
# 12-27：原 dex 里还改 1 个字节（trimgt）：ActivityManagerService.setProcessMemoryTrimLevel 的 `if (app.trimMemoryLevel < level`
# 允许等于，否则同一级别的“清缓存”通知第二次起全部被拒（完整版 #702：8 次发送 8 次被拒）。压缩数据只重压改动所在的块（splice）。
# 12-28：再改 2 个字节：Mini 也启动 TrustManagerService。剪贴板服务每次读都要问它“设备锁着吗”，Mini 的镜像没起它，结果是空指针，
# 异常原样抛回应用：输入框长按（粘贴）、辅助功能查看输入框、应用自己读剪贴板都会闪退。开机后 afterboot.sh trust_unlock 报一次“没锁屏”。
# 用法：mkjar.py 原jar 补丁dex 输出jar
import hashlib, sys, struct, zipfile, zlib
src, pdex, outp = sys.argv[1:4]
raw = open(src, 'rb').read()
zf = zipfile.ZipFile(src)
DOSTIME, DOSDATE = 0, (2008 - 1980) << 9 | 1 << 5 | 1
def rawdata(zi):
    o = zi.header_offset
    n, e = struct.unpack_from('<HH', raw, o + 26)
    s = o + 30 + n + e
    return raw[s:s + zi.compress_size]
ents = []   # (name, method, crc, csize, usize, data)
for zi in zf.infolist():
    if zi.filename == 'classes.dex': continue
    ents.append((zi.filename.encode(), zi.compress_type, zi.CRC, zi.compress_size, zi.file_size, rawdata(zi)))
# 改几个字节后整段重压，后面所有的压缩数据都会错开几位，差分变成 3 MB。所以只重压改动所在的 deflate 块，其余块逐位照搬，
# 并让照搬的部分和原来的位对齐一致（差分里就是“相同”）。
LB = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
LX = [0] * 8 + [1] * 4 + [2] * 4 + [3] * 4 + [4] * 4 + [5] * 4 + [0]
DX = [0, 0, 0, 0] + [x for x in range(1, 14) for _ in (0, 1)]
def huff(lens):
    c = 0; t = {}
    for n in range(1, 16):
        for sym, l in enumerate(lens):
            if l == n: t[(n, c)] = sym; c += 1
        c <<= 1
    return t
def blocks(z):
    """deflate 流的块边界：[(起始位, 起始输出位置)]，最后一项是结尾"""
    v = z + b'\0' * 8; pos = 0; out = 0; r = []
    def bits(n):
        nonlocal pos
        x = (int.from_bytes(v[pos >> 3:(pos >> 3) + 4], 'little') >> (pos & 7)) & ((1 << n) - 1); pos += n; return x
    def sym(t):
        nonlocal pos
        c = 0
        for n in range(1, 16):
            c = c << 1 | (v[pos >> 3] >> (pos & 7)) & 1; pos += 1
            if (n, c) in t: return t[(n, c)]
        raise ValueError(pos)
    while True:
        r.append((pos, out)); last = bits(1); k = bits(2)
        if k == 0:
            pos = (pos + 7) & ~7; n = bits(16); bits(16); pos += 8 * n; out += n
        else:
            if k == 1: lt = huff([8] * 144 + [9] * 112 + [7] * 24 + [8] * 8); dt = huff([5] * 30)
            else:
                hl, hd, hc = bits(5) + 257, bits(5) + 1, bits(4) + 4; cl = [0] * 19
                for i in range(hc): cl[[16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15][i]] = bits(3)
                ct = huff(cl); L = []
                while len(L) < hl + hd:
                    q = sym(ct)
                    if q < 16: L.append(q)
                    elif q == 16: L += [L[-1]] * (3 + bits(2))
                    elif q == 17: L += [0] * (3 + bits(3))
                    else: L += [0] * (11 + bits(7))
                lt = huff(L[:hl]); dt = huff(L[hl:])
            while True:
                q = sym(lt)
                if q < 256: out += 1
                elif q == 256: break
                else: out += LB[q - 257] + bits(LX[q - 257]); bits(DX[sym(dt)])
        if last: r.append((pos, out)); return r
def splice(z, od, nd):
    bl = blocks(z); assert bl[-1][1] == len(od) and bl[-1][0] <= 8 * len(z)
    big = int.from_bytes(z, 'little'); parts = []; n = [0]
    def put(x, w): parts.append((x, w)); n[0] += w
    def lit(c):         # 固定哈夫曼的一个字面量（高位先出）
        x, w = (0x30 + c, 8) if c < 144 else (0x190 + c - 144, 9)
        put(int(bin(x)[2:].zfill(w)[::-1], 2), w)
    diff = [i for i in range(len(od)) if od[i] != nd[i]]
    for (p0, o0), (p1, o1) in zip(bl, bl[1:]):
        if not any(o0 <= i < o1 for i in diff): put(big >> p0 & ((1 << (p1 - p0)) - 1), p1 - p0); continue
        assert p1 != bl[-1][0], 'last block changed'
        e = o1
        while p1 % 2 and e > o0 and (e == o1 or nd[e] < 144): e -= 1    # 要奇数位时，尾巴里放恰好一个 9 位字面量
        if n[0] % 8: put(0, 3); put(0, -n[0] % 8); put(0xffff0000, 32)      # 空的存储块：对齐到字节
        co = zlib.compressobj(9, 8, -15, 9); c = co.compress(nd[o0:e]) + co.flush(zlib.Z_SYNC_FLUSH)
        put(int.from_bytes(c, 'little'), 8 * len(c))
        put(2, 3)                                                    # 固定哈夫曼块：尾巴
        for c in nd[e:o1]: lit(c)
        put(0, 7)
        if (n[0] - p1) % 2: raise AssertionError('odd alignment')
        while n[0] % 8 != p1 % 8: put(2, 10)                         # 空的固定块，每个 10 位
    r = bytearray(); acc = 0; k = 0
    for x, w in parts:
        acc |= x << k; k += w; b = k >> 3; r += (acc & ((1 << (8 * b)) - 1)).to_bytes(b, 'little'); acc >>= 8 * b; k -= 8 * b
    if k: r += acc.to_bytes(1, 'little')
    r = bytes(r); assert zlib.decompress(r, -15) == nd; return r
def dex_types(d):
    u = lambda f, o: struct.unpack_from(f, d, o)
    sn, so, tn, to = u('<IIII', 56)
    def s(i):
        o = u('<I', so + 4 * i)[0]
        while d[o] & 0x80: o += 1
        return d[o + 1:d.index(b'\0', o + 1)]
    return [s(u('<I', to + 4 * i)[0]) for i in range(tn)]
TRUST = {}
def is_trust(d, o):
    if not TRUST: TRUST[dex_types(d).index(b'Lcom/android/server/trust/TrustManagerService;')] = 1
    return 0 < o < len(d) - 12 and d[o] == 0x08 and d[o + 4] == 0x54 and d[o + 8] == 0x1c and struct.unpack_from('<H', d, o + 10)[0] in TRUST
def patch(d):
    # iget v2, v0, ProcessRecord.trimMemoryLevel ; if-ge v2, v8, +1d ; ... -> if-gt。前一条指令的字段号各版 dex 不同，不比
    hit = [i for i in range(0, len(d) - 8, 2) if d[i:i + 2] == b'\x52\x02' and d[i + 4:i + 8] == b'\x35\x82\x1d\x00']
    assert len(hit) == 1, hit
    b = bytearray(d); b[hit[0] + 4] = 0x36
    # SystemServer：if-nez disableTrustManager, +4 ; if-eqz isMini, 起 TrustManagerService 的那段 -> goto/16（Mini 也起，见文件头）。
    # 目标那段：move-object/from16 v0, this ; iget-object v4, v0, mSystemServiceManager ; const-class v5, TrustManagerService
    tr = [i for i in range(0, len(d) - 8, 2) if d[i] == 0x39 and d[i + 2:i + 6] == b'\x04\x00\x38\x06' and
          is_trust(d, i + 4 + 2 * struct.unpack_from('<h', d, i + 6)[0])]
    assert len(tr) == 1, tr
    b[tr[0] + 4:tr[0] + 6] = b'\x29\x00'
    b[12:32] = hashlib.sha1(bytes(b[32:])).digest(); b[8:12] = struct.pack('<I', zlib.adler32(bytes(b[12:])) & 0xffffffff)
    return bytes(b)
pd = open(pdex, 'rb').read()
co = zlib.compressobj(9, zlib.DEFLATED, -15); cd = co.compress(pd) + co.flush()
ents.append((b'classes.dex', 8, zlib.crc32(pd) & 0xffffffff, len(cd), len(pd), cd))
zi = zf.getinfo('classes.dex')
od = zf.read('classes.dex'); nd = patch(od); nc = splice(rawdata(zi), od, nd)
ents.append((b'classes2.dex', 8, zlib.crc32(nd) & 0xffffffff, len(nc), len(nd), nc))
out = bytearray(); cdir = bytearray()
for name, m, crc, cs, us, data in ents:
    off = len(out)
    out += struct.pack('<IHHHHHIIIHH', 0x04034b50, 20, 0, m, DOSTIME, DOSDATE, crc, cs, us, len(name), 0) + name + data
    cdir += struct.pack('<IHHHHHHIIIHHHHHII', 0x02014b50, 20, 20, 0, m, DOSTIME, DOSDATE, crc, cs, us, len(name), 0, 0, 0, 0, 0, off) + name
cdo = len(out); out += cdir
out += struct.pack('<IHHHHIIH', 0x06054b50, 0, 0, len(ents), len(ents), len(cdir), cdo, 0)
open(outp, 'wb').write(out)
z = zipfile.ZipFile(outp); assert z.testzip() is None
assert z.read('classes2.dex') == nd and z.read('classes.dex') == pd
print(outp, len(out), [i.filename for i in z.infolist()])
