#!/bin/bash
# zmod.sh <tag> <zram.ko> [zbench sample.bin]: on a running ld-hold emulator: zt.sh (lzo / lz4 round trip through /dev/zram0, swapon),
# the kernel's alignment trap counters before / after (word-wise access must not trap), then zbench on dumped pages. Runs ON the build host.
HERE=$(cd "$(dirname "$0")" && pwd); QA=${QA:-$WORK/qa}
E=$(cat "$QA/run-$1/ssh"); r() { $E -n "$*"; }
$E "mkdir -p /var/tmp; cat > /var/tmp/z.ko" < "$2"
$E "cat > /var/tmp/zt.sh" < "$HERE/../../vdloop/test/zt.sh"
echo "== $1 $(r 'uname -r; uname -v' | tr '\n' ' ')"
al() { r "grep -E 'System|Word|Half|Multi|DWord' /proc/cpu/alignment | tr -s ' \t\n' ' '"; }
echo "align before: $(al)"
r "sh /var/tmp/zt.sh /var/tmp/z.ko 2>&1; rm -f /var/tmp/z.ko"
echo "align after:  $(al)"
r "echo oops=\$(dmesg | grep -ci 'Unable to handle\|BUG:\|Internal error')"
[ -n "$3" ] || exit 0
$E "cat > /var/tmp/zbench; chmod 755 /var/tmp/zbench" < "$3"; $E "cat > /var/tmp/sample.bin" < "$4"
r "/var/tmp/zbench /var/tmp/sample.bin 2; rm -f /var/tmp/sample.bin /var/tmp/zbench"
