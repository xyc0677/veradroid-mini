#!/bin/sh
# 回归测试：bootstrap-mini.sh 分段下载 HTTP 206 校验（防止非 206 返回整文件污染段文件）
set -eu
cd "$(dirname "$0")/.."
fail() { echo "FAIL: $*"; exit 1; }
sh -n installer/bootstrap-mini.sh || fail "syntax installer/bootstrap-mini.sh"
command -v python3 >/dev/null && command -v curl >/dev/null || { echo "SKIP"; exit 0; }

W=$(mktemp -d "${TMPDIR:-/tmp}/vd-minidl.XXXXXX")
SRV=
trap '[ -z "$SRV" ] || { kill $SRV 2>/dev/null; wait $SRV 2>/dev/null || true; }; rm -rf "$W"' EXIT
python3 - "$W/big.bin" <<'PY'
import os, sys
with open(sys.argv[1], "wb") as f:
    f.write(os.urandom(9 * 1024 * 1024))
PY

cat > "$W/srv.py" <<'PY'
import http.server, os, re, socketserver, sys
FP, PF = sys.argv[1], sys.argv[2]
DATA = open(FP, "rb").read()
TOT = len(DATA)
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def do_HEAD(self):
        self.send_response(200)
        self.send_header("Content-Length", str(TOT))
        self.send_header("Accept-Ranges", "bytes")
        self.end_headers()
    def do_GET(self):
        rng = self.headers.get("Range")
        if self.path.startswith("/norange") or not rng:
            self.send_response(200)
            self.send_header("Content-Length", str(TOT))
            self.end_headers()
            self.wfile.write(DATA)
            return
        m = re.match(r"bytes=(\d+)-(\d*)", rng)
        a, b = int(m.group(1)), int(m.group(2)) if m.group(2) else TOT - 1
        b = min(b, TOT - 1)
        chunk = DATA[a:b+1]
        self.send_response(206)
        self.send_header("Content-Range", f"bytes {a}-{b}/{TOT}")
        self.send_header("Content-Length", str(len(chunk)))
        self.end_headers()
        self.wfile.write(chunk)
class S(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
s = S(("127.0.0.1", 0), H)
open(PF, "w").write(str(s.server_address[1]))
s.serve_forever()
PY
python3 "$W/srv.py" "$W/big.bin" "$W/port" & SRV=$!
i=0; while [ ! -s "$W/port" ]; do i=$((i+1)); [ $i -lt 50 ] || fail "srv"; sleep 0.1; done
P=$(cat "$W/port")
sum() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -c1-64; else shasum -a 256 "$1" | cut -c1-64; fi; }
WANT=$(sum "$W/big.bin")

# 提取 mini_curl_dl_single 和 mini_curl_dl
say() { :; }
mini_pick_url() { printf '%s\n' "$1"; }
eval "$(awk '/^mini_curl_dl_single\(\)/,/^}/' installer/bootstrap-mini.sh)"
eval "$(awk '/^mini_curl_dl\(\)/,/^}/' installer/bootstrap-mini.sh)"

# 1) 正常 4 段 206 下载
mini_curl_dl "http://127.0.0.1:$P/ok" "$W/o1" "t" "t" 2 1024 10 30 || fail "206 seg dl"
[ "$(sum "$W/o1")" = "$WANT" ] || fail "206 seg sha256"

# 2) HEAD 宣称 Accept-Ranges: bytes，但 GET 忽略 Range 回 200 -> 分段立即退出并自动回退单流下完且内容正确
mini_curl_dl "http://127.0.0.1:$P/norange" "$W/o2" "t" "t" 2 1024 10 30 || fail "200 fallback dl"
[ "$(sum "$W/o2")" = "$WANT" ] || fail "200 fallback sha256"

echo "mini_dl_range_test OK"
