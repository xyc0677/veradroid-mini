#!/bin/sh
# 安装失败时日志要写出 PackageManager 的失败代码，但不能写出应用名 / 文件名（cmd.sh）
cd "$(dirname "$0")/.." || exit 1
fail=0; is() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: [$2]"; fail=1; fi; }
for d in host; do
    code=$(sed -n '/^ *_icode=; /,/^ *t "install: done/p' $d/boot/lib/cmd.sh)
    [ -n "$code" ] || { echo "FAIL: $d 没找到"; fail=1; continue; }
    t() { echo "$*"; }; iname=up1.apk
    ist=error; r='安装失败（Failure [INSTALL_FAILED_INSUFFICIENT_STORAGE: com.secret.app needs space]）'
    is "$d 有代码" "$(eval "$code")" "install: done up1.apk -> error (INSTALL_FAILED_INSUFFICIENT_STORAGE)"
    r='com.secret.app boom'; is "$d 没代码：只写长度" "$(eval "$code")" "install: done up1.apk -> error (no code, 19 bytes of output)"
    ist=done; r=Success; is "$d 成功：和以前一样" "$(eval "$code")" "install: done up1.apk -> done"
done
exit $fail
