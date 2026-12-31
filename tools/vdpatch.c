// SPDX-License-Identifier: GPL-3.0-or-later
// vdpatch：把 tools/anrfix/mkvdp.py 生成的差分应用到旧文件上，写出新文件（ANR 补丁版 services.jar / services.odex，
// host/boot/lib/container.sh 的 anrfix_prepare 用）。差分从标准输入读（先 gunzip）：
//     gunzip -c 差分.vdp.gz | vdpatch 旧文件 新文件
// 格式：魔数 "VDP1" + 新文件长度（u32 LE）；之后重复 [x u32][y u32][z i32][x 字节 diff][y 字节 extra]，x=y=z=0 结束。
// diff 字节与旧文件当前位置的字节相加（mod 256）输出，extra 原样输出，然后旧文件读位置 += x + z（bsdiff 的三元组）。
// 写完的长度和头里的不一样、旧文件读越界、输入提前结束都返回非 0（调用方另外核对 md5）。
// 不用 libc：直接系统调用（ARM EABI），静态链接，几 KB，Kindle 各代内核都能跑。没有除法（ARMv7 IDIV_COUNT=0）。
// 编译（tools/anrfix/build.sh 里同一条）：arm-linux-gnueabihf-gcc -Os -marm -march=armv7-a -mfloat-abi=soft -nostdlib -static
//   -ffreestanding -fno-builtin -fno-stack-protector -fno-tree-loop-distribute-patterns -Wl,--build-id=none，再 strip
typedef unsigned int u32;
typedef int i32;

#define NR_exit 1
#define NR_read 3
#define NR_write 4
#define NR_open 5
#define NR_close 6
#define NR_lseek 19

static long sys3(long n, long a, long b, long c) {
    register long r7 __asm__("r7") = n;
    register long r0 __asm__("r0") = a;
    register long r1 __asm__("r1") = b;
    register long r2 __asm__("r2") = c;
    __asm__ volatile("svc 0" : "+r"(r0) : "r"(r7), "r"(r1), "r"(r2) : "memory");
    return r0;
}

#define BUF 65536
static unsigned char ibuf[BUF], obuf[BUF], dbuf[BUF];
static u32 ipos, ilen, opos;
static int ifd = 0, ofd = -1, oldfd = -1;
static u32 written;

static void die(int rc) {
    if (ofd >= 0) sys3(NR_close, ofd, 0, 0);
    sys3(NR_exit, rc, 0, 0);
    for (;;) {}
}
static void say(const char *s) {
    u32 n = 0;
    while (s[n]) n++;
    sys3(NR_write, 2, (long)s, n);
}

static int getb(void) {   // 标准输入的下一个字节；结束 -1
    if (ipos == ilen) {
        long n;
        do { n = sys3(NR_read, ifd, (long)ibuf, BUF); } while (n == -4);   // EINTR
        if (n <= 0) return -1;
        ipos = 0; ilen = (u32)n;
    }
    return ibuf[ipos++];
}
static u32 getu(void) {
    u32 v = 0;
    for (int k = 0; k < 4; k++) {
        int c = getb();
        if (c < 0) { say("vdpatch: truncated input\n"); die(3); }
        v |= (u32)c << (8 * k);
    }
    return v;
}
static void flush(void) {
    u32 o = 0;
    while (o < opos) {
        long n = sys3(NR_write, ofd, (long)(obuf + o), opos - o);
        if (n == -4) continue;
        if (n <= 0) { say("vdpatch: write failed\n"); die(2); }
        o += (u32)n;
    }
    opos = 0;
}
static void putb(unsigned char c) {
    obuf[opos++] = c;
    written++;
    if (opos == BUF) flush();
}

int cmain(long *sp) {
    long argc = sp[0];
    char **argv = (char **)(sp + 1);
    if (argc != 3) { say("usage: gunzip -c patch.vdp.gz | vdpatch OLD NEW\n"); die(1); }
    oldfd = (int)sys3(NR_open, (long)argv[1], 0 /* O_RDONLY */, 0);
    if (oldfd < 0) { say("vdpatch: cannot open old file\n"); die(2); }
    if (getb() != 'V' || getb() != 'D' || getb() != 'P' || getb() != '1') { say("vdpatch: bad magic\n"); die(3); }
    u32 newlen = getu();
    ofd = (int)sys3(NR_open, (long)argv[2], 01 | 0100 | 01000 /* O_WRONLY|O_CREAT|O_TRUNC */, 0644);
    if (ofd < 0) { say("vdpatch: cannot create new file\n"); die(2); }
    long oldpos = 0;
    for (;;) {
        u32 x = getu(), y = getu();
        i32 z = (i32)getu();
        if (x == 0 && y == 0 && z == 0) break;
        if (written + x + y < written || written + x + y > newlen) { say("vdpatch: output too long\n"); die(3); }
        if (sys3(NR_lseek, oldfd, oldpos, 0 /* SEEK_SET */) != oldpos) { say("vdpatch: seek failed\n"); die(3); }
        while (x > 0) {
            u32 want = x > BUF ? BUF : x, got = 0;
            while (got < want) {
                long n = sys3(NR_read, oldfd, (long)(dbuf + got), want - got);
                if (n == -4) continue;
                if (n <= 0) { say("vdpatch: old file too short\n"); die(3); }
                got += (u32)n;
            }
            for (u32 k = 0; k < want; k++) {
                int c = getb();
                if (c < 0) { say("vdpatch: truncated input\n"); die(3); }
                putb((unsigned char)(dbuf[k] + (unsigned char)c));
            }
            x -= want;
            oldpos += want;
        }
        while (y > 0) {
            int c = getb();
            if (c < 0) { say("vdpatch: truncated input\n"); die(3); }
            putb((unsigned char)c);
            y--;
        }
        oldpos += z;
        if (oldpos < 0) { say("vdpatch: bad seek\n"); die(3); }
    }
    flush();
    if (written != newlen) { say("vdpatch: length mismatch\n"); die(3); }
    if (sys3(NR_close, ofd, 0, 0) != 0) { ofd = -1; say("vdpatch: close failed\n"); die(2); }
    ofd = -1;
    die(0);
    return 0;
}

__attribute__((naked, noreturn)) void _start(void) {
    __asm__ volatile("mov r0, sp\n\tbic sp, sp, #7\n\tbl cmain\n\tmov r7, #1\n\tsvc 0\n");
}
