#!/bin/sh
# build-vdloop.sh <repo-host-dir> <out-dir>: vdloop.ko (tools/kmod/vdloop) for every kernel module set Mini ships (runs ON the build host).
#
#   3.0.35   one build per vermagic/config family: PW3 config (Amazon 3.0.35 tree as prepared for binder, PREEMPT) ->
#            extra/3.0.35-lab126/vdloop.ko for the generic set (offline package $VD/kmod/3.0.35-lab126, no uname-v);
#            old30/src-kv-565 and old30/src-pw2-5451 (no PREEMPT) -> extra/3.0.35-lab126/<set>/vdloop.ko.
#            No MODVERSIONS on 3.0: vermagic decides; every 3.0 Kindle config is UP + LBDAF (same block / VFS layouts).
#   3.10.53  kt3/amz (KT3 5.16.2.1.1 tree + device config) -> extra/3.10.53-lab126/kt3-5162/vdloop.ko
#   4.1.15   built against every prepared Amazon 4.1.15 tree; each set (host/boot/kmod/4.1.15-lab126/<set>/uname-v) gets
#            the build whose imported CRCs all equal the device kernel's (firmware-index.tsv: uname -v -> CRC table,
#            kindle-model-research/data). The 5.12.2 - 5.12.4 group (Amazon's package does not match those kernels,
#            see modfix41.sh) differs only in wake_up_process (task_struct; vdloop only passes the pointer from kthread_run):
#            that one CRC is set to the device's with modcrc.py, nothing else.
#            Also the sets that only the offline package carries ($VD/kmod/4.1.15-lab126/<set>, 5.16 / 5.17 firmwares):
#            their uname-v files are copied into vdloop/offline-sets/ from the legacy bundle's kmod/.
# Output: <out>/extra/<uname -r>/[<set>/]vdloop.ko + BUILD-NOTES, to copy into host/boot/kmod/.
set -eu
HOST=$1; OUT=$2
HERE=$(cd "$(dirname "$0")" && pwd)
B=${B:-$WORK/ld-build}
K=$AOSP_WORK/kmod
KMR=${KMR:-$B/kmr}            # copy of kindle-model-research: tools/modcrc.py, data/kernel-crcs, data/firmware-index.tsv
TC=$AOSP_WORK/src/prebuilts/gcc/linux-x86/arm/arm-linux-androideabi-4.9/bin/arm-linux-androideabi-
SRC=$B/src; mkdir -p $SRC; cp "$HERE/vdloop/vdloop.c" "$HERE/vdloop/Makefile" $SRC/
build() { # tree name
    o=$B/out/$2; rm -rf $o; mkdir -p $o; cp $SRC/vdloop.c $SRC/Makefile $o/; chmod -R a+rwX $o
    lv=; case "$1" in *imx41*|*gap41*) grep -q '^CONFIG_LOCALVERSION="-lab126"' $1/.config || lv=LOCALVERSION=-lab126 ;; esac
    docker run --rm --cpus=${CPUS:-2} --memory=3g -v $AOSP_WORK:$AOSP_WORK -v $WORK/aosp:$WORK/aosp \
        -v $B:$B -w $1 vdaosp:7.1 sh -c "export ARCH=arm CROSS_COMPILE=$TC; nice -n 12 make $lv M=$o modules > $o/build.log 2>&1; r=\$?; chmod -R a+rwX $o; exit \$r" \
        || { tail -20 $o/build.log; echo "build $2 failed" >&2; return 1; }
    ${TC}nm -u $o/vdloop.ko | grep -q __aeabi_uldivmod && { echo "$2: 64-bit division" >&2; return 1; }
    return 0
}
T41="imx41/amz/src-ko3 imx41/amz/src-ko3-5151 imx41/amz/src-kt4 imx41/amz/src-kt4-5151 imx41/amz/src-oa2 imx41/amz/src-pw4
     gap41/amz/src-kt4-5112 gap41/amz/src-oa2-51011 gap41/amz/src-oa2-5102 gap41/amz/src-oa2-5112 gap41/amz/src-oa2-595 gap41/amz/src-pw4-51012"
# SERIAL=1: one small build after the other with one CPU each (while emulator gates are running on the build host)
pids=
bg() { if [ "${SERIAL:-0}" = 1 ]; then "$@"; else "$@" & pids="$pids $!"; fi; }
bg build $K/linux-3.0.35-amazon pw3-30
bg build $K/old30/src-kv-565 kv-565
bg build $K/old30/src-pw2-5451 pw2-5451
bg build $K/kt3/amz kt3-5162
for t in $T41; do n=t41-${t##*/src-}-${t%%/*}; bg build $K/$t $n; done
for p in $pids; do wait $p; done
rm -rf $OUT; mkdir -p $OUT/extra/3.0.35-lab126/kv-565 $OUT/extra/3.0.35-lab126/pw2-5451 $OUT/extra/3.10.53-lab126/kt3-5162
put() { cp $B/out/$1/vdloop.ko $2/vdloop.ko; ${TC}strip --strip-debug $2/vdloop.ko; }
put pw3-30 $OUT/extra/3.0.35-lab126; put kv-565 $OUT/extra/3.0.35-lab126/kv-565; put pw2-5451 $OUT/extra/3.0.35-lab126/pw2-5451
put kt3-5162 $OUT/extra/3.10.53-lab126/kt3-5162
# 4.1.15: pick per set by CRC
python3 - "$HOST/boot/kmod/4.1.15-lab126" "$KMR" "$B/out" "$OUT/extra/4.1.15-lab126" "$TC" "$HERE/vdloop/offline-sets/4.1.15-lab126" <<'PY'
import csv, glob, os, shutil, subprocess, sys
sets, kmr, outd, dst, tc, offline = sys.argv[1:]
idx = {}
for r in csv.DictReader(open(kmr + "/data/firmware-index.tsv"), delimiter="\t"):
    if r["kernel"].startswith("4.1.15"): idx.setdefault(r["uname_v"], set()).add(r["crcs_file"])
builds = sorted(glob.glob(outd + "/t41-*/vdloop.ko"))
def chk(ko, c):
    p = subprocess.run(["python3", kmr + "/tools/modcrc.py", "check", ko, "%s/data/kernel-crcs/%s.crcs" % (kmr, c)], capture_output=True, text=True)
    return p.returncode == 0, [l.split()[1] for l in p.stdout.splitlines() if l.startswith(("DIFF", "MISSING"))]
fail = 0
for d in sorted(glob.glob(sets + "/*/uname-v")) + sorted(glob.glob(offline + "/*/uname-v")):
    s = os.path.basename(os.path.dirname(d))
    crcs = set()
    for l in open(d).read().splitlines():
        crcs |= idx.get(l, set())
    if not crcs: print(s, "NO CRC TABLE"); fail = 1; continue
    pick = None; fix = None
    for b in builds:
        if all(chk(b, c)[0] for c in crcs): pick = b; break
    if not pick:
        for b in builds:
            diffs = set()
            for c in crcs: diffs |= set(chk(b, c)[1])
            if diffs == {"wake_up_process"}: pick = b; fix = diffs; break
    if not pick: print(s, "NO MATCHING BUILD"); fail = 1; continue
    o = os.path.join(dst, s); os.makedirs(o, exist_ok=True)
    if fix:
        c = sorted(crcs)[0]
        subprocess.check_call(["python3", kmr + "/tools/modcrc.py", "set", pick, "%s/data/kernel-crcs/%s.crcs" % (kmr, c), o + "/vdloop.ko", "wake_up_process"])
        assert all(chk(o + "/vdloop.ko", c)[0] for c in crcs)
    else:
        shutil.copy(pick, o + "/vdloop.ko")
    subprocess.check_call([tc + "strip", "--strip-debug", o + "/vdloop.ko"])
    assert all(chk(o + "/vdloop.ko", c)[0] for c in crcs)
    note = "vdloop.ko built against %s (tools/kmod/build-vdloop.sh); imported CRCs equal %s" % (pick.split("/")[-2], ", ".join(sorted(crcs)))
    if fix: note += "; wake_up_process CRC set to the device's (only the task_struct pointer is passed)"
    open(o + "/BUILD-NOTES", "w").write(note + "\n")
    print(s, "->", pick.split("/")[-2], "(wake_up_process CRC set)" if fix else "")
sys.exit(fail)
PY
for m in $(find $OUT -name vdloop.ko | sort); do echo "${m#$OUT/} $(strings $m | grep ^vermagic= | cut -d= -f2) $(sha256sum $m | cut -c1-12)"; done
