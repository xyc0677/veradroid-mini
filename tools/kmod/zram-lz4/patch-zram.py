#!/usr/bin/env python3
"""patch-zram.py <zram-src-dir> <lz4-src-dir>: add lz4 to a staging zram copy (3.0.35 xvmalloc or 3.10.53 zsmalloc).
<lz4-src-dir> = lib/lz4 of a 4.1.15 tree (+ include/linux/lz4.h copied in as lz4.h)."""
import os, re, shutil, sys
z, l = sys.argv[1:3]
here = os.path.dirname(os.path.abspath(__file__))
def sub(path, old, new, count=1, regex=False):
    s = open(path).read()
    n = len(re.findall(old, s)) if regex else s.count(old)
    if n < count: sys.exit("%s: %r found %d times, want >= %d" % (path, old, n, count))
    s = re.sub(old, new, s) if regex else s.replace(old, new)
    open(path, "w").write(s)
HASHLOG = int(os.environ.get("VD_HASHLOG", "11"))
def fast_access(t):
    """lz4defs.h: these kernels' get_unaligned() on ARM assembles every word from bytes. ARMv7 does unaligned ldr / str / ldrh /
    strh in hardware once SCTLR.A is clear (arch/arm/mm/alignment.c alignment_init clears it on ARMv6+), but not ldm / ldrd: the
    structs are packed so that gcc only emits the single-word forms (built with -munaligned-access, see the Makefile below)."""
    for w in ("16", "32", "64"):
        old = "typedef struct _U%s_S { u%s v; } U%s_S;" % (w, w, w)
        if old not in t: sys.exit("lz4defs.h: U%s_S not found" % w)
        t = t.replace(old, old.replace("} U", "} __attribute__((packed, may_alias)) U"))
    t, n = re.subn(r"#if defined\(CONFIG_HAVE_EFFICIENT_UNALIGNED_ACCESS\).*?&& defined\(ARM_EFFICIENT_UNALIGNED_ACCESS\)", "#if 1", t, flags=re.S)
    if n != 1: sys.exit("lz4defs.h: unaligned access #if not found")
    t, n = re.subn(r"#define HASHLOG64K\t.*", "#define HASHLOG64K\t%d" % HASHLOG, t)
    if n != 1: sys.exit("lz4defs.h: HASHLOG64K not found")
    return t
d = os.path.join(z, "zram_drv.c")
sub(d, "#include <linux/lzo.h>", "#include <linux/lzo.h>\n#include \"vd_lz4.h\"")
sub(d, "lzo1x_1_compress(", "vd_zcompress(")
sub(d, "lzo1x_decompress_safe(", "vd_zdecompress(")
sub(d, "LZO1X_MEM_COMPRESS", "VD_ZWORKMEM")
s = os.path.join(z, "zram_sysfs.c")
sub(s, "static DEVICE_ATTR(disksize,", """#include "vd_lz4.h"
static ssize_t comp_algorithm_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	return vd_comp_algorithm_show(dev_to_zram(dev)->init_done, buf);
}
static ssize_t comp_algorithm_store(struct device *dev, struct device_attribute *attr, const char *buf, size_t len)
{
	return vd_comp_algorithm_store(dev_to_zram(dev)->init_done, buf, len);
}
static DEVICE_ATTR(comp_algorithm, S_IRUGO | S_IWUSR, comp_algorithm_show, comp_algorithm_store);
static DEVICE_ATTR(disksize,""")
sub(s, "\t&dev_attr_disksize.attr,", "\t&dev_attr_disksize.attr,\n\t&dev_attr_comp_algorithm.attr,")
for f in ("vd_lz4.h", "vd_lz4_glue.c"):
    shutil.copy(os.path.join(here, f), z)
for f in ("lz4_compress.c", "lz4_decompress.c", "lz4defs.h", "lz4.h"):
    t = open(os.path.join(l, f)).read()
    t = t.replace("#include <linux/lz4.h>", "#include \"lz4.h\"")
    t = re.sub(r"^(EXPORT_SYMBOL|MODULE_LICENSE|MODULE_DESCRIPTION)\(.*\);\s*$", "", t, flags=re.M)
    t = re.sub(r"\blz4_compress\b", "vd_lz4_compress", t)
    t = re.sub(r"\blz4_decompress_unknownoutputsize\b", "vd_lz4_decompress_unknownoutputsize", t)
    t = re.sub(r"\blz4_decompress\b", "vd_lz4_decompress", t)
    t = re.sub(r"\blz4hc_compress\b", "vd_lz4hc_compress", t)
    if f == "lz4defs.h":
        t = fast_access(t)
    if f == "lz4_compress.c":
        # the 64k path (every zram page) only needs its own table cleared, not the 16 KB of the generic one
        a, b = t.split("static inline int lz4_compress64kctx(", 1)
        old = "memset((void *)hashtable, 0, LZ4_MEM_COMPRESS);"
        if b.count(old) != 1: sys.exit("lz4_compress.c: memset of the 64k table not found")
        t = a + "static inline int lz4_compress64kctx(" + b.replace(old, "memset((void *)hashtable, 0, HASH64KTABLESIZE * sizeof(u16));")
    open(os.path.join(z, "vd_" + f if f.endswith(".c") else f), "w").write(t)
m = os.path.join(z, "Makefile")
t = open(m).read()
t = re.sub(r"^(zram-y\s*:=.*)$", r"\1 vd_lz4_glue.o vd_lz4_compress.o vd_lz4_decompress.o", t, flags=re.M)
t += "\nCFLAGS_vd_lz4_compress.o := -munaligned-access\nCFLAGS_vd_lz4_decompress.o := -munaligned-access\n"
open(m, "w").write(t)
print("patched", z)
