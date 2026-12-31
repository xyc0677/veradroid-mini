#!/bin/bash
# build-zbench.sh <out>: static ARM zbench (runs ON the build host). lzo = lib/lzo of each kernel, lz4old = lz4 as first shipped (byte-wise
# access), lz4_N = the current patch-zram.py with a 2^N entry table. Same compiler and code generation flags as the kernel build.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd); B=${B:-$WORK/ld-build}; K=$AOSP_WORK/kmod; W=$B/zbench; rm -rf $W; mkdir -p $W/inc/linux $W/inc/asm
TC=$AOSP_WORK/src/prebuilts/gcc/linux-x86/arm/arm-linux-androideabi-4.9/bin/arm-linux-androideabi-
cat > $W/inc/k.h <<'H'
#pragma once
#include <stddef.h>
typedef unsigned long uintptr_t;
typedef unsigned char u8; typedef unsigned short u16; typedef unsigned int u32; typedef unsigned long long u64; typedef signed char s8;
typedef u16 __le16; typedef u32 __le32;
#define likely(x) __builtin_expect(!!(x),1)
#define unlikely(x) __builtin_expect(!!(x),0)
#define EXPORT_SYMBOL_GPL(x)
#define EXPORT_SYMBOL(x)
#define MODULE_LICENSE(x)
#define MODULE_DESCRIPTION(x)
#define noinline __attribute__((noinline))
void *memcpy(void *, const void *, size_t); void *memset(void *, int, size_t);
/* linux/unaligned/le_byteshift.h, what asm/unaligned.h of 3.0 / 3.10 uses on ARM */
static inline u16 gu2(const u8 *p) { return p[0] | p[1] << 8; }
static inline u32 gu4(const u8 *p) { return p[0] | p[1] << 8 | p[2] << 16 | p[3] << 24; }
static inline u64 gu8(const u8 *p) { return (u64)gu4(p + 4) << 32 | gu4(p); }
static inline void pu2(u16 v, u8 *p) { *p++ = v; *p++ = v >> 8; }
static inline void pu4(u32 v, u8 *p) { pu2(v >> 16, p + 2); pu2(v, p); }
static inline void pu8(u64 v, u8 *p) { pu4(v >> 32, p + 4); pu4(v, p); }
#define get_unaligned(p) ((__typeof__(*(p)))__builtin_choose_expr(sizeof(*(p)) == 2, gu2((const u8 *)(p)), __builtin_choose_expr(sizeof(*(p)) == 4, gu4((const u8 *)(p)), gu8((const u8 *)(p)))))
#define put_unaligned(v, p) do { if (sizeof(*(p)) == 2) pu2((v), (u8 *)(p)); else if (sizeof(*(p)) == 4) pu4((v), (u8 *)(p)); else pu8((v), (u8 *)(p)); } while (0)
#define BUILD_BUG_ON(x) ((void)sizeof(char[1 - 2 * !!(x)]))
#define get_unaligned_le32(p) gu4((const u8 *)(p))
#define get_unaligned_le16(p) gu2((const u8 *)(p))
#define put_unaligned_le16(v, p) pu2((v), (u8 *)(p))
H
for h in linux/module.h linux/kernel.h linux/string.h linux/init.h asm/unaligned.h; do echo '#include "k.h"' > $W/inc/$h; done
CF="-O2 -marm -march=armv7-a -mabi=aapcs-linux -msoft-float -fno-pic -fno-strict-aliasing -fno-common -fno-delete-null-pointer-checks -fno-builtin -include k.h -I$W/inc"
: > $W/variants.h; OBJ=
add() { # name dir flags files...: rename the public functions to <name>_c / <name>_d and link into one object
    n=$1 d=$2 fl=$3; shift 3; o=
    for f in "$@"; do ${TC}gcc $CF $fl -I$d -c $d/$f -o $W/$n-$f.o; o="$o $W/$n-$f.o"; done
    ${TC}ld -r -o $W/$n.t $o
    ${TC}objcopy $(${TC}nm -g --defined-only $W/$n.t | awk -v n=$n '{ s = $3; if (s ~ /^(lzo1x_1_compress|(vd_)?lz4_compress)$/) t = n "_c"; else if (s ~ /^(lzo1x_decompress_safe|(vd_)?lz4_decompress_unknownoutputsize)$/) t = n "_d"; else t = n "_x_" s; printf "--redefine-sym %s=%s ", s, t }') $W/$n.t $W/$n.o
    OBJ="$OBJ $W/$n.o"; echo "V($n)" >> $W/variants.h
}
for t in 30:$K/linux-3.0.35-amazon 310:$K/kt3/amz; do
    n=lzo${t%%:*}; mkdir -p $W/$n; cp ${t#*:}/lib/lzo/*.[ch] $W/$n/; cp ${t#*:}/include/linux/lzo.h $W/inc/linux/
    # shellcheck disable=SC2046
    add $n $W/$n "" $(cd $W/$n && ls lzo1x_compress.c lzo1x_decompress*.c)
done
L=$B/lz4src; [ -f $L/lz4defs.h ] || { echo "no $L (run build-zram-lz4.sh first)"; exit 1; }
mkdir -p $W/lz4old $W/inc/linux; cp $L/* $W/lz4old/; cp $L/lz4.h $W/inc/linux/
add lz4old $W/lz4old "" lz4_compress.c lz4_decompress.c
for h in 13 12 11 10; do
    z=$W/lz4_$h; mkdir -p $z; cp $B/zsrc-pw3-30/* $z/; VD_HASHLOG=$h python3 $HERE/../patch-zram.py $z $L >/dev/null
    add lz4_$h $z "-munaligned-access" vd_lz4_compress.c vd_lz4_decompress.c
done
arm-linux-gnueabihf-gcc -O2 -static -I$W $HERE/zbench.c $OBJ -Wl,--no-warn-mismatch -o $1
${TC}objdump -d $W/lz4_12.o | awk '$3 ~ /^(ldr|str|ldm|stm)/ {print $3}' | sort | uniq -c | sort -rn
