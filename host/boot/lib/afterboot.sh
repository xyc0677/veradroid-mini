# SPDX-License-Identifier: GPL-3.0-or-later
# Re-create installd profile / data dirs immediately before pm install.
# A clean 32-bit image (or a mid-boot race) can drop them; installd then
# fails with create_app_data -1 / "Failed to prepare .../profiles/cur/0/<pkg>"
# (WeRead on KT5 2022, user diag).
ensure_installd_dirs() {
    mkdir -p $SYS/data/misc/profiles/cur/0 $SYS/data/misc/profiles/ref              $SYS/data/data $SYS/data/app $SYS/data/app-lib $SYS/data/dalvik-cache 2>/dev/null
    chown 1000:1000 $SYS/data/misc/profiles $SYS/data/misc/profiles/cur         $SYS/data/misc/profiles/cur/0 $SYS/data/misc/profiles/ref 2>/dev/null
    chmod 0771 $SYS/data/misc/profiles $SYS/data/misc/profiles/cur         $SYS/data/misc/profiles/cur/0 $SYS/data/misc/profiles/ref         $SYS/data/data $SYS/data/app 2>/dev/null
}

# 开机后处理：等 sys.boot_completed=1，把 $VD/apps/*.apk 装进系统（装好即删），装完打开桌面。
# 用户把 APK 通过 USB 放进 Kindle 的 veradroid/apps/ 即可。
# 剪贴板：TrustManager 的“设备已锁定”默认是 1，只有锁屏报告状态变化时才重算；我们没有 SystemUI 锁屏，
# ClipboardService 于是对所有应用返回空剪贴板。替锁屏报告一次（ITrustManager 第 5 个方法 reportKeyguardShowingChanged），
# 它按“没有密码、没显示锁屏”重算成未锁定。开机后、system_server 软重启后、屏保解冻后各调一次（重复调用无副作用）。
trust_unlock() {
    adb_sh_t 15 'service call trust 5' >/dev/null 2>&1
}
# 桌面（VeraHome）和输入法（VeraIME）是镜像里的系统应用，开机 dexopt 只给它们 verify-profile（解释执行 + JIT）：
# 方块主页第一次画 1.5–2.2 s（Voyage 模拟器）。编成 speed 以后同一台 0.9–1.05 s，之后两次重搭 1.3–1.8 s -> 0.8–0.9 s、0.6–0.7 -> 0.35 s。
# 编一次约 10 秒（Voyage 模拟器 dex2oat，odex 3 MB），换了镜像（升级）以后开机 dexopt 会把它打回 verify-profile，所以每次开机看一眼
# dalvik-cache 里 odex 的过滤器（直接读 OAT 头，不起 JVM），不是 speed 就在开机 90 秒后低优先级编一次。冻结 / 屏保时不编。
# VeraDroid Mini does not ship VeraHome; skip launcher AOT completely.
home_aot() {
    return 0
}
# 允许“未知来源”（Settings.Secure.install_non_market_apps = 1）。系统里没有“设置”应用，这个开关用户打不开；关着时 Android 里
# 的一切安装（文件管理器 / 浏览器点 APK、应用自己的更新）都被软件包安装程序拦下：“出于安全考虑，您的手机已设置为禁止安装
# 来源不明的应用”，点“设置”也没反应（社区 Oasis 3，0.8.13：“本地安装不了软件”）。新机型 435338c 在 afterboot 里做了，
# 老机型线是在那之前分出来的，一直没有。每次开机都看：先在宿主侧读 settings_secure.xml（不起 JVM），不是 1 才写。
unknown_sources_allow() {
    grep -qs 'name="install_non_market_apps" value="1"' $SYS/data/system/users/0/settings_secure.xml && return 0
    adb_sh 'settings put secure install_non_market_apps 1' >/dev/null 2>&1 && t "after_boot: install_non_market_apps=1 (unknown sources allowed)"
    return 0
}
adb_sh() {
    # Refresh into a live container; never run host sh if vd_in fails (empty prefix).
    pref=$(vd_in) || return 1
    [ -n "$pref" ] || return 1
    # am / pm / settings 是 ART 进程：栈限制按正在跑的镜像定（vd_art_stack，在子 shell 里改，不影响调用者）
    ( vd_art_stack
      $pref /system/bin/sh -c "export PATH=/system/bin:/system/xbin ANDROID_DATA=/data ANDROID_ROOT=/system; $*" )
}
# 多条 settings / pm 一次做完（标准输入一行一条，写法见 tools/vdbatch/VdBatch.java）。以前每条都单独起一次 Java，慢机器上一条 2–3 秒：
# 真机日志里第一次启动光这些就 50–70 秒，全挡在装微信读书前面。settings get 的结果按顺序一行一个写到标准输出。
# 没有这个程序 / 没跑完（看不到最后的 vdbatch: done）就按老办法逐条做一遍，结果一样只是慢。
ab_batch() {
    abb_in=$(cat); abb_j=$SYS/data/local/tmp/vdbatch.jar; abb_o=
    if [ -f "$VD/bin/vdbatch.jar" ]; then
        mkdir -p "$SYS/data/local/tmp" 2>/dev/null
        cmp -s "$VD/bin/vdbatch.jar" "$abb_j" 2>/dev/null || cp -f "$VD/bin/vdbatch.jar" "$abb_j" 2>/dev/null
        chmod 644 "$abb_j" 2>/dev/null
        abb_o=$(printf '%s\n' "$abb_in" | adb_sh 'CLASSPATH=/system/framework/settings.jar:/system/framework/pm.jar:/data/local/tmp/vdbatch.jar exec app_process /system/bin VdBatch' 2>/dev/null | tr -d '\r')
        case "$abb_o" in *"vdbatch: done "*)
            printf '%s\n' "$abb_o" | grep -v '^vdbatch: done '
            t "batch: $(printf '%s\n' "$abb_o" | sed -n 's/^vdbatch: done \([0-9]*\) \([0-9]*\) \([0-9]*\)$/\1 done, \2 not applicable, \3 ms/p')" >&2   # t 写标准输出，这里标准输出是 get 的结果
            return 0 ;;
        esac
        t "batch: did not finish, running the commands one by one" >&2
    fi
    adb_sh "$(printf '%s\n' "$abb_in" | awk '
        $1 == "settings" && $2 == "get" { print $0 " 2>/dev/null"; next }
        $1 == "settings" || $1 == "pm"  { print $0 " >/dev/null 2>&1"; next }
        $1 == "default" { n = split($5, o, ","); c = ""; for (i = 1; i <= n; i++) c = c "|" o[i]
            print "v=$(settings get " $2 " " $3 " 2>/dev/null); case \"$v\" in \"\"|null" c ") settings put " $2 " " $3 " " $4 " >/dev/null 2>&1 ;; esac" }')" </dev/null
}
# 带时限的 adb_sh：adb_sh_t <秒> 命令（新机型 pw6 / k49 的 afterboot.sh 里有同名函数；老机型线一直没有，webadmin.sh 的无线调试
# 全部走它，调用时是 "adb_sh_t: not found"：wa_adb_on 永远为假，无线调试开不起来）。到时限就放手，调用者的循环接着往下。
adb_sh_t() {
    tt=$1; shift
    pref=$(vd_in) || return 1
    [ -n "$pref" ] || return 1
    ( vd_art_stack
      vd_timeout "$tt" $pref /system/bin/sh -c "export PATH=/system/bin:/system/xbin ANDROID_DATA=/data ANDROID_ROOT=/system; $*" )
}

# 包是否已安装：读 PackageManager 自己维护的 packages.list（宿主上直接读文件，不用为一次查询起一个 JVM）
pkg_installed() { grep -q "^$1 " $SYS/data/system/packages.list 2>/dev/null; }

# ---- apps 文件夹里装不上的 APK（用户诊断：一个下载不完整的 APK 每次开机都重试，用户一直不知道为什么）----
# 直接问文件系统要大小：Kindle 的 busybox wc -c 会把整个文件读一遍（微信读书安装包 130 MB，开机时要问好几次）
apk_size() { stat -c %s "$1" 2>/dev/null || wc -c < "$1" 2>/dev/null | tr -d ' '; }
# 安装前的检查：返回 0 并打印原因 = 这个文件肯定装不上
apk_precheck() {
    sz=$(apk_size "$1")
    [ "${sz:-0}" -ge 1024 ] 2>/dev/null || { echo "文件是空的或太小（${sz:-0} 字节），多半是下载或拷贝没有完成。请重新下载后再放进来。"; return 0; }
    case "$(dd if="$1" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')" in
        504b0304) apk_abi_check "$1"; return $? ;;
    esac
    echo "这不是 APK 安装包（文件开头不是 ZIP 格式，可能是网页、压缩包或别的文件改了名字）。请从应用官网重新下载 .apk 文件。"
    return 0
}
apk_abi_check() { # $1 = apk
    [ "${APK_ABI_CHECK:-on}" = off ] && return 1
    command -v unzip >/dev/null 2>&1 || return 1
    aac_l=$(unzip -l "$1" 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && NF >= 4 && $NF ~ /^lib\/[^\/]+\/[^\/]+\.so$/ { print $NF }')
    [ -n "$aac_l" ] || return 1                        # 没有原生库：和 ABI 无关
    aac_64=$(printf '%s\n' "$aac_l" | sed -n 's#^lib/arm64-v8a/##p' | sort -u)
    aac_32=$(printf '%s\n' "$aac_l" | sed -n 's#^lib/armeabi-v7a/##p' | sort -u)
    [ -n "$aac_32" ] || aac_32=$(printf '%s\n' "$aac_l" | sed -n 's#^lib/armeabi/##p' | sort -u)
    [ -n "$aac_64" ] || return 1                       # 没有 64 位库：32 位是不是全的没法比（x86-only 交给 PackageManager 报）
    n64=$(printf '%s\n' "$aac_64" | grep -c .)
    n32=$(printf '%s\n' "$aac_32" | grep -c .)
    miss=$(printf '%s\n' "$aac_64" | while read -r so; do printf '%s\n' "$aac_32" | grep -qxF "$so" || echo "$so"; done)
    nm=$(printf '%s\n' "$miss" | grep -c .)
    if [ "$n32" -eq 0 ] || { [ "$nm" -ge 3 ] && [ $((n32 * 10)) -lt $((n64 * 8)) ]; }; then
        echo "这个安装包没有完整的 32 位版本，Kindle 上无法运行（32 位库 $n32 个，64 位库 $n64 个，缺 $(printf '%s\n' "$miss" | head -n 3 | tr '\n' ' ')等）。请找这个应用的 32 位（armeabi-v7a）版本。"
        return 0
    fi
    return 1
}
# PackageManager 的失败代码 -> 给用户看的原因
apk_fail_reason() { # $1 = pm 输出  $2 = apk（可选，用来进一步判断“格式不对”是哪一种）
    case "$1" in
    *INSTALL_FAILED_OLDER_SDK*) echo "这个版本要求更新的 Android，VeraDroid 是 Android 7.1。请换一个支持 Android 7 的旧版本。" ;;
    *INSTALL_FAILED_NO_MATCHING_ABIS*|*INSTALL_FAILED_CPU_ABI_INCOMPATIBLE*) echo "这个安装包只有 64 位或 x86 版本，Kindle 只能运行 32 位 ARM（armeabi-v7a）的应用。" ;;
    *INSTALL_FAILED_INSUFFICIENT_STORAGE*) echo "Android 的存储空间不够。删掉一些应用或书后，把文件名末尾的 .failed 去掉，重启 VeraDroid 会再装一次。" ;;
    *INSTALL_FAILED_UPDATE_INCOMPATIBLE*|*INSTALL_FAILED_INCONSISTENT_CERTIFICATES*|*INSTALL_FAILED_SHARED_USER_INCOMPATIBLE*)
        echo "已经装着同一个应用，但签名不一样（来源不同）。先在桌面上卸载旧的再装。" ;;
    *INSTALL_FAILED_DUPLICATE_PERMISSION*|*INSTALL_FAILED_CONFLICTING_PROVIDER*) echo "和已经装着的另一个应用冲突（同名的权限或内容提供者）。" ;;
    *INSTALL_FAILED_MISSING_SPLIT*|*INSTALL_FAILED_INVALID_APK*) echo "这是拆分安装包（APKS / XAPK）里的一部分，单独装不上。请下载完整的单个 APK。" ;;
    *INSTALL_FAILED_MISSING_SHARED_LIBRARY*) echo "这个应用需要 Google 服务或系统里没有的组件，VeraDroid 里不能运行。" ;;
    *INSTALL_PARSE_FAILED_NO_CERTIFICATES*|*INSTALL_PARSE_FAILED_CERTIFICATE_ENCODING*|*INSTALL_PARSE_FAILED_INCONSISTENT_CERTIFICATES*)
        echo "安装包没有签名或签名损坏，多半是文件不完整。请重新下载。" ;;
    *INSTALL_PARSE_FAILED_*|*INSTALL_FAILED_INVALID_URI*)
        # 没下载完的 ZIP（结尾的中央目录没了，PackageManager 报 "zipro: Invalid file"）和拆分包（ZIP 里只有几个 .apk）分开说
        if [ -n "$2" ] && [ -f "$2" ]; then
            if ! tail -c 65558 "$2" 2>/dev/null | od -An -tx1 -v | tr -d ' \n' 2>/dev/null | grep -q 504b0506; then
                echo "安装包不完整（文件结尾缺了一截，多半是下载或拷贝中断了）。请重新下载后再放进来。"; return 0
            fi
            if command -v unzip >/dev/null 2>&1; then
                l=$(unzip -l "$2" 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && NF >= 4 { print $NF }')
                if ! printf '%s\n' "$l" | grep -qx 'AndroidManifest.xml' && printf '%s\n' "$l" | grep -q '\.apk$'; then
                    echo "这是拆分安装包（APKS / XAPK，里面装着几个 APK），VeraDroid 只能装单个 APK。请下载完整的 APK 版本。"; return 0
                fi
            fi
        fi
        echo "安装包已损坏或格式不对，Android 7.1 读不了它的清单文件。请重新下载，或换一个旧一点的版本。" ;;
    *) echo "安装失败：$(printf '%s' "$1" | sed -n 's/.*Failure \[\([A-Z_]*\).*/\1/p' | head -1)。" ;;
    esac
}
# 重试计数（只在“没有拿到结论”时累加）：放在系统目录里，不在用户看得见的 apps 文件夹里
apk_tries_key() { printf '%s:%s' "$(basename "$1")" "$(apk_size "$1")" | tr -c 'A-Za-z0-9._:\n-' '_'; }
apk_tries_inc() {
    k=$(apk_tries_key "$1"); n=$(awk -v k="$k" '$1 == k { print $2 }' $SYS/apk-tries 2>/dev/null | tail -1)
    n=$(( ${n:-0} + 1 ))
    { grep -v "^$k " $SYS/apk-tries 2>/dev/null; echo "$k $n"; } > $SYS/apk-tries.tmp && mv -f $SYS/apk-tries.tmp $SYS/apk-tries
    echo $n
}
apk_tries_clear() { k=$(apk_tries_key "$1"); [ -f $SYS/apk-tries ] && { grep -v "^$k " $SYS/apk-tries > $SYS/apk-tries.tmp; mv -f $SYS/apk-tries.tmp $SYS/apk-tries; }; }
# 装不上：改名成 <文件名>.failed（不再每次开机重试），旁边写一个说明，Android 里弹通知（VeraHome 的 HostService 读 ctl/notice.*）
# 安装包本身完整，却报“没有签名 / 签名损坏”：刚开机、刚解冻时偶尔会这样，重启后同一个文件能装上。这种不算这个文件不行，留着下次开机再试
apk_flaky() { # $1 = pm 输出  $2 = apk
    case "$1" in *INSTALL_PARSE_FAILED_NO_CERTIFICATES*|*INSTALL_PARSE_FAILED_CERTIFICATE_ENCODING*) ;; *) return 1 ;; esac
    [ -f "$2" ] || return 1
    tail -c 65558 "$2" 2>/dev/null | od -An -tx1 -v | tr -d ' \n' 2>/dev/null | grep -q 504b0506
}
# 提示页（InstallPromptActivity）用：上一次没装上的原因，一行。以前失败后页面只会写“未检测到微信读书安装包”
inst_err() {
    printf '%s\n' "$1" > "$X/ctl/install.err.tmp" 2>/dev/null && chmod 644 "$X/ctl/install.err.tmp" 2>/dev/null \
        && mv -f "$X/ctl/install.err.tmp" "$X/ctl/install.err" 2>/dev/null
    return 0
}
apk_failed() { # $1 = apk  $2 = 原因（中文）  $3 = pm 原始输出（可空）
    nm=$(basename "$1")
    apk_tries_clear "$1"
    mv -f "$1" "$1.failed" 2>/dev/null
    {
        echo "$nm 没有装上。"
        echo
        echo "原因：$2"
        echo
        echo "这个文件已经改名为 $nm.failed，VeraDroid 不会再自动安装它。"
        echo "换一个能用的安装包放进这个文件夹即可；想再试一次，就把文件名末尾的 .failed 去掉。"
        [ -n "$3" ] && { echo; echo "系统返回：$(printf '%s' "$3" | tr '\r\n' '  ' | cut -c1-300)"; }
    } > "$1.failed.txt" 2>/dev/null
    t "after_boot: install FAILED, renamed to $nm.failed: $2"
    notice "应用没有装上：$nm" "$2"
    inst_err "$2"
}
# 在 Android 里给用户看一条通知（VeraHome 的 HostService：通知栏一条 + 屏幕上一个提示框）。第一行标题，其余是正文。
notice() {
    [ -d $X/ctl ] || return 0
    n=$(date +%s)$$
    printf '%s\n%s\n' "$1" "$2" > $X/ctl/notice.$n.tmp && chmod 666 $X/ctl/notice.$n.tmp && mv -f $X/ctl/notice.$n.tmp $X/ctl/notice.$n
}

# 开机完成后的数据自检（2026-11-13 事故后加）：
#  1. Kindle 书库：开机前的清单（container_start 的 docs_snapshot）和安装器留下的安装前清单（veradroid/state/docs-manifest）里的文件
#     必须都还在；少了就大声记下来（veradroid.log、内核日志、veradroid/DOCUMENTS-LOSS.log）并从安装前备份补回。
#  2. PackageManager 删过用户 0 的数据（uiderrors.txt 里新出现 "Destroying user"）：同样大声记下来。
boot_data_check() {
    docs_verify $W/docs.before "after boot, list taken before the container started"
    bm=/mnt/base-us/veradroid-mini/state/docs-manifest
    [ -f $bm ] || [ ! -f /mnt/base-us/veradroid-mini-docs-manifest ] || bm=/mnt/base-us/veradroid-mini-docs-manifest   # root-legacy: 老版本安装器写在根目录
    if [ -f $bm ]; then
        docs_verify $bm "after the first boot of a new install, list taken by the installer" && t "documents: all $(wc -l < $bm | tr -d ' ') files of the pre-install list are present"
        mv -f $bm $bm.checked 2>/dev/null
    fi
    ue=$SYS/data/system/uiderrors.txt; n0=$(cat $W/uiderr.lines 2>/dev/null); n0=${n0:-0}
    if [ -f $ue ] && tail -n +$((n0 + 1)) $ue 2>/dev/null | grep -q 'Destroying user'; then
        m="!!! ANDROID USER DATA DESTROYED by PackageManager during this boot: $(tail -n +$((n0 + 1)) $ue | grep 'Destroying user' | head -n 1 | cut -c1-200)"
        t "$m"; echo "veradroid: $m" > /dev/kmsg 2>/dev/null; echo "[$(date '+%F %T')] $m" >> $VD/DOCUMENTS-LOSS.log 2>/dev/null
    fi
    return 0
}
# Shizuku（moe.shizuku.privileged.api）：宿主本来就是 root，装了 Shizuku 就在开机完成后（和传书 / 商店装好它之后）
# 替用户跑一次它自带的启动器 libshizuku.so，等于 root 模式启动，之后哪个应用能用 Shizuku 仍由用户在 Shizuku 里逐个授权。
# SHIZUKU_AUTOSTART=off 关掉。
shizuku_start() {
    [ "${SHIZUKU_AUTOSTART:-on}" = off ] && return 0
    pkg_installed moe.shizuku.privileged.api || return 0
    local cp sd abi sl
    cp=
    if [ -f "$SYS/data/system/packages.xml" ] && [ ! -L "$SYS/data/system/packages.xml" ]; then
        cp=$(grep '<package [^>]*name="moe\.shizuku\.privileged\.api"' "$SYS/data/system/packages.xml" 2>/dev/null | sed -n 's/.*codePath="\([^"]*\)".*/\1/p' | head -n 1)
    fi
    if [ -z "$cp" ]; then
        cp=$(adb_sh 'dumpsys package moe.shizuku.privileged.api' 2>/dev/null | sed -n 's/^[[:space:]]*codePath=\([^[:space:]]*\).*/\1/p' | head -n 1 | tr -d '\r')
    fi
    case "$cp" in /data/app/moe.shizuku.privileged.api-*) ;; *) t "shizuku: invalid package codePath"; return 0 ;; esac
    case "$cp" in *[!A-Za-z0-9._/-]*|*..*) t "shizuku: unsafe codePath"; return 0 ;; esac
    case "${cp#/data/app/}" in */*) t "shizuku: unsafe codePath"; return 0 ;; esac
    [ -d "$SYS/data/app" ] && [ ! -L "$SYS/data/app" ] || { t "shizuku: /data/app invalid"; return 0; }
    sd=$SYS$cp
    [ -d "$sd" ] && [ ! -L "$sd" ] || { t "shizuku: app dir invalid"; return 0; }
    [ -d "$sd/lib" ] && [ ! -L "$sd/lib" ] || { t "shizuku: lib dir invalid"; return 0; }
    sl=
    for abi in arm armeabi-v7a armeabi; do
        if [ -d "$sd/lib/$abi" ] && [ ! -L "$sd/lib/$abi" ] && [ -f "$sd/lib/$abi/libshizuku.so" ] && [ ! -L "$sd/lib/$abi/libshizuku.so" ]; then
            sl=$cp/lib/$abi/libshizuku.so
            break
        fi
    done
    case "$sl" in /data/app/moe.shizuku.privileged.api-*/lib/*/libshizuku.so) ;; *) t "shizuku: starter not found"; return 0 ;; esac
    case "$sl" in *[!A-Za-z0-9._/-]*|*..*) return 0 ;; esac
    adb_sh 'pidof shizuku_server' >/dev/null 2>&1 && return 0
    if adb_sh "$sl" >/dev/null 2>&1; then t "shizuku: server started (root)"; else t "shizuku: start failed"; fi
}
# /data/media/0 是 0777，任何应用都能在里面建软链；宿主 root 做 mkdir/chmod/chown 时严禁跟随符号链接。
ab_safe_dir777() { # parent name...
    local p=$1 n d
    shift
    [ ! -L "$p" ] && [ -d "$p" ] || return 1
    for n in "$@"; do
        d=$p/$n
        [ -L "$d" ] && continue
        [ -d "$d" ] || mkdir "$d" 2>/dev/null || continue
        [ ! -L "$d" ] && [ -d "$d" ] && chmod 777 "$d" 2>/dev/null
    done
}
ab_safe_chown_tree() { # uid dir
    local u=$1 d=$2
    [ ! -L "$d" ] && [ -d "$d" ] || return 0
    if find -P "$d" -maxdepth 0 >/dev/null 2>&1; then
        find -P "$d" ! -type l -exec chown "$u" {} + 2>/dev/null
    else
        find "$d" ! -type l -exec chown "$u" {} + 2>/dev/null
    fi
}
ab_safe_chmod_files() { # mode dir
    local m=$1 d=$2
    [ ! -L "$d" ] && [ -d "$d" ] || return 0
    if find -P "$d" -maxdepth 0 >/dev/null 2>&1; then
        find -P "$d" -type f ! -type l -exec chmod "$m" {} + 2>/dev/null
    else
        find "$d" -type f ! -type l -exec chmod "$m" {} + 2>/dev/null
    fi
}

# 单应用模式启动时安全清理目标应用 2 天前的日志/临时缓存（绝不触碰 databases、shared_prefs 或已下载书籍）
single_app_cache_prune() {
    type single_app_active >/dev/null 2>&1 && single_app_active || return 0
    _scp_base="$SYS/data/data/$SINGLE_APP"
    [ -d "$_scp_base" ] && [ ! -L "$_scp_base" ] || return 0
    _scp_n=0
    for _scp_d in "$_scp_base/cache" "$_scp_base/files/xlog"; do
        [ -d "$_scp_d" ] && [ ! -L "$_scp_d" ] || continue
        _scp_c=$(find "$_scp_d" -type f -mtime +2 \( -name '*.log' -o -name '*.tmp' -o -name 'tlog*' -o -name 'xlog*' \) 2>/dev/null | wc -l | tr -d ' ')
        if [ "${_scp_c:-0}" -gt 0 ] 2>/dev/null; then
            find "$_scp_d" -type f -mtime +2 \( -name '*.log' -o -name '*.tmp' -o -name 'tlog*' -o -name 'xlog*' \) -exec rm -f {} + 2>/dev/null || true
            _scp_n=$((_scp_n + _scp_c))
        fi
    done
    [ "$_scp_n" -gt 0 ] && t "[single-app] pruned $_scp_n stale log/tmp files for $SINGLE_APP"
    return 0
}

# Pillar 1: Auto WeRead Cache Guard (prevents 4 GB KPW3 storage exhaustion & bookshelf lag).
# If WeRead cache/ > 60 MB on startup, prunes oldest files ONLY in whitelisted image/http/okhttp/fresco/glide
# cache subdirs until under 40 MB. NEVER touches databases/, shared_prefs/, files/books*, or login tokens!
weread_cache_guard() {
    _wcg_base="$SYS/data/data/${SINGLE_APP:-com.tencent.weread.eink}"
    _wcg_cache="$_wcg_base/cache"
    [ -d "$_wcg_cache" ] && [ ! -L "$_wcg_cache" ] || return 0
    _wcg_kb=$(du -sk "$_wcg_cache" 2>/dev/null | awk '{print $1}')
    case "$_wcg_kb" in ''|*[!0-9]*) return 0 ;; esac
    [ "$_wcg_kb" -gt 61440 ] || return 0
    _wcg_before=$_wcg_kb
    _wcg_target=40960
    _wcg_list="$W/wcg.files.$$"
    : > "$_wcg_list" 2>/dev/null || _wcg_list="/tmp/wcg.files.$$"
    : > "$_wcg_list" 2>/dev/null || return 0
    _wcg_stat_fmt=gnu
    stat -c '%Y %s %n' "$_wcg_cache" >/dev/null 2>&1 || _wcg_stat_fmt=bsd
    for _wcg_d in "$_wcg_cache"/image_cache "$_wcg_cache"/http_cache "$_wcg_cache"/okhttp* "$_wcg_cache"/fresco* "$_wcg_cache"/glide*; do
        [ -d "$_wcg_d" ] && [ ! -L "$_wcg_d" ] || continue
        if [ "$_wcg_stat_fmt" = gnu ]; then
            find "$_wcg_d" -type f ! -type l -exec stat -c '%Y %s %n' {} + 2>/dev/null >> "$_wcg_list" || true
        else
            find "$_wcg_d" -type f ! -type l -exec stat -f '%m %z %N' {} + 2>/dev/null >> "$_wcg_list" || true
        fi
    done
    if [ -s "$_wcg_list" ]; then
        _wcg_cur=$_wcg_before
        _wcg_rm_bytes=0
        sort -n "$_wcg_list" > "$_wcg_list.sorted" 2>/dev/null || cp "$_wcg_list" "$_wcg_list.sorted" 2>/dev/null
        while IFS= read -r _wcg_line; do
            [ "$_wcg_cur" -le "$_wcg_target" ] && break
            _wcg_rest=${_wcg_line#* }
            _wcg_sz=${_wcg_rest%% *}
            _wcg_path=${_wcg_rest#* }
            case "$_wcg_sz" in ''|*[!0-9]*) _wcg_sz=0 ;; esac
            [ -f "$_wcg_path" ] && [ ! -L "$_wcg_path" ] || continue
            if rm -f "$_wcg_path" 2>/dev/null; then
                _wcg_rm_bytes=$((_wcg_rm_bytes + _wcg_sz))
                _wcg_cur=$((_wcg_before - _wcg_rm_bytes / 1024))
            fi
        done < "$_wcg_list.sorted"
        rm -f "$_wcg_list.sorted" 2>/dev/null || true
    fi
    rm -f "$_wcg_list" 2>/dev/null || true
    _wcg_after=$(du -sk "$_wcg_cache" 2>/dev/null | awk '{print $1}')
    case "$_wcg_after" in ''|*[!0-9]*) _wcg_after=$_wcg_before ;; esac
    _wcg_reclaimed_kb=$((_wcg_before - _wcg_after))
    [ "$_wcg_reclaimed_kb" -gt 0 ] || return 0
    _wcg_reclaimed_mb=$(( (_wcg_reclaimed_kb + 512) / 1024 ))
    _wcg_before_mb=$(( _wcg_before / 1024 ))
    _wcg_after_mb=$(( _wcg_after / 1024 ))
    t "[turbo] weread-cache-guard: pruned ${_wcg_reclaimed_mb}MB (${_wcg_before_mb}MB -> ${_wcg_after_mb}MB)"
    return 0
}

# WeRead tmpfs telemetry/log/code_cache zero-eMMC-write: mount small capped tmpfs on
# files/xlog (8m) and existing files/tlog, files/bugly, files/beacon, files/mars, code_cache (2m each)
# so continuous telemetry/log writes stay in RAM and never stall slow Kindle eMMC.
# Never touches databases, shared_prefs, or downloaded books.
weread_xlog_tmpfs() {
    [ "${SINGLE_APP:-}" = "com.tencent.weread.eink" ] || return 0
    _wx_host="$SYS/data/data/com.tencent.weread.eink"
    [ -d "$_wx_host" ] && [ ! -L "$_wx_host" ] || return 0
    _wx_ug=$(stat -c '%u:%g' "$_wx_host" 2>/dev/null)
    _wx_u=${_wx_ug%%:*}
    _wx_g=${_wx_ug#*:}
    case "$_wx_u:$_wx_g" in
        [0-9]*:[0-9]*)
            case "$_wx_u$_wx_g" in *[!0-9]*) return 0 ;; esac ;;
        *) return 0 ;;
    esac
    [ -L "$_wx_host/files" ] && return 0
    if [ ! -d "$_wx_host/files" ]; then
        mkdir -p "$_wx_host/files" 2>/dev/null || return 0
        chown "$_wx_u:$_wx_g" "$_wx_host/files" 2>/dev/null || true
        chmod 0700 "$_wx_host/files" 2>/dev/null || true
    fi
    if [ ! -L "$_wx_host/files/xlog" ] && [ ! -d "$_wx_host/files/xlog" ]; then
        mkdir -p "$_wx_host/files/xlog" 2>/dev/null || true
        chown "$_wx_u:$_wx_g" "$_wx_host/files/xlog" 2>/dev/null || true
        chmod 0700 "$_wx_host/files/xlog" 2>/dev/null || true
    fi
    _wx_p=$(cat "$W/pid" 2>/dev/null)
    _wx_in_ns=0
    if [ -n "$_wx_p" ] && kill -0 "$_wx_p" 2>/dev/null && [ -e "/proc/$_wx_p/ns/mnt" ] &&
       [ "$(readlink /proc/1/ns/mnt 2>/dev/null)" != "$(readlink /proc/$_wx_p/ns/mnt 2>/dev/null)" ]; then
        _wx_in_ns=1
    fi
    _wx_done=""
    for _wx_spec in files/xlog:8m files/tlog:2m files/bugly:2m files/beacon:2m files/mars:2m; do
        _wx_rel=${_wx_spec%%:*}; _wx_sz=${_wx_spec#*:}
        _wx_dir="$_wx_host/$_wx_rel"
        _wx_mp="/data/data/com.tencent.weread.eink/$_wx_rel"
        [ -d "$_wx_dir" ] && [ ! -L "$_wx_dir" ] || continue
        if [ "$_wx_in_ns" = 1 ]; then
            if [ -r "/proc/$_wx_p/mounts" ] && grep -q " $_wx_mp tmpfs " "/proc/$_wx_p/mounts" 2>/dev/null; then
                continue
            fi
            if command -v nsenter >/dev/null 2>&1 &&
               nsenter -t "$_wx_p" -m -r -w -- /system/bin/mount -t tmpfs -o "size=$_wx_sz,mode=0700,uid=$_wx_u,gid=$_wx_g" tmpfs "$_wx_mp" >/dev/null 2>&1; then
                _wx_done="${_wx_done:+$_wx_done }$_wx_rel($_wx_sz)"
                continue
            fi
            if adb_sh "mount -t tmpfs -o size=$_wx_sz,mode=0700,uid=$_wx_u,gid=$_wx_g tmpfs $_wx_mp" >/dev/null 2>&1; then
                _wx_done="${_wx_done:+$_wx_done }$_wx_rel($_wx_sz)"
                continue
            fi
        fi
        grep -q " $_wx_dir tmpfs " /proc/mounts 2>/dev/null && continue
        if mount -t tmpfs -o "size=$_wx_sz,mode=0700,uid=$_wx_u,gid=$_wx_g" tmpfs "$_wx_dir" >/dev/null 2>&1; then
            _wx_done="${_wx_done:+$_wx_done }$_wx_rel($_wx_sz)"
        fi
    done
    [ -n "$_wx_done" ] && t "[turbo] mounted WeRead tmpfs: $_wx_done (uid=$_wx_u,gid=$_wx_g)"
    return 0
}

# Pre-fault SINGLE_APP .odex & native .so into kernel page cache in background
# so page turns and UI transitions hit RAM instead of slow eMMC.
weread_prefault() {
    # Skip post-boot 98-file pre-fault storm on <=512MB devices so it never triggers kswapd0 thrashing (DIAG #615)
    _wp_mt=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null)
    [ "${_wp_mt:-0}" -ge 650000 ] 2>/dev/null || return 0
    _wp_pkg=${SINGLE_APP:-com.tencent.weread.eink}
    [ -n "$_wp_pkg" ] && [ "$_wp_pkg" != none ] && [ "$_wp_pkg" != default ] || return 0
    (
        read -r _wp_pid _ < /proc/self/stat 2>/dev/null || _wp_pid=$$
        renice -n 19 -p "$_wp_pid" >/dev/null 2>&1 || true
        _wp_n=0
        for _wp_f in "$SYS"/data/app/"$_wp_pkg"-*/oat/arm*/base.odex "$SYS"/data/app/"$_wp_pkg"-*/lib/arm*/*.so; do
            [ -f "$_wp_f" ] || continue
            cat "$_wp_f" >/dev/null 2>&1 || true
            _wp_n=$((_wp_n + 1))
        done
        [ "$_wp_n" -gt 0 ] && t "[single-app] pre-faulted $_wp_n odex/so file(s) for $_wp_pkg into page cache"
    ) </dev/null >>"$LOG" 2>&1 &
    return 0
}

# 单应用直达模式（VeraDroid Mini 默认）：跳过桌面 AOT，直接拉起 $SINGLE_APP 并回收空闲服务/输入法/MiniStub 内存。
single_app_boot() {
    case "${SINGLE_APP:-}" in
        ''|none|default)
            rm -f "$W/single_app.started" "$W/single_app.restarts" 2>/dev/null || true
            return 1 ;;
        [A-Za-z]*)
            case "$SINGLE_APP" in *[!A-Za-z0-9_.]*) return 1 ;; esac ;;
        *) return 1 ;;
    esac
    if ! pkg_installed "$SINGLE_APP"; then
        t "[single-app] package $SINGLE_APP not installed, launching MiniStub install prompt"
        adb_sh 'am start -n com.veradroid.mini/.KioskActivity' >/dev/null 2>&1 || true
        return 0
    fi
    rm -f "$W/single_app.seen" 2>/dev/null
    type single_app_shortcut_sync >/dev/null 2>&1 && single_app_shortcut_sync
    single_app_cache_prune
    weread_xlog_tmpfs
    if type appslim_apply >/dev/null 2>&1 && grep -q "^$SINGLE_APP " "${APPSLIM_CONF:-$VD/boot/appslim.conf}" 2>/dev/null; then
        appslim_apply "$SINGLE_APP" prelaunch || true
    fi
    if [ "${SINGLE_APP_AUDIO:-1}" != 1 ]; then
        adb_sh 'stop audioserver; stop mediaserver; stop drmserver' >/dev/null 2>&1 || true
    fi
    _sa_up=0
    if adb_sh "pidof $SINGLE_APP" >/dev/null 2>&1; then
        _sa_up=1
        t "[single-app] $SINGLE_APP already running (direct Java launch)"
    else
        # 面板“显示大小”在没有 OEC 的镜像上换全局密度（appprof.sh appdpi_*）：拉起之前先换好，微信读书不用起来以后再重建一遍
        type appprof_density_fg >/dev/null 2>&1 && { appprof_density_fg "$SINGLE_APP" || true; }
        adb_sh "monkey -p $SINGLE_APP -c android.intent.category.LAUNCHER 1" >/dev/null 2>&1 || true
        _sa_w=0
        while [ $_sa_w -lt 8 ]; do
            if adb_sh "pidof $SINGLE_APP" >/dev/null 2>&1; then
                _sa_up=1
                break
            fi
            sleep 1; _sa_w=$((_sa_w + 1))
        done
    fi
    # Direct-Boot Layer 3 safety net: defer boot-fail-count reset to a 60s stability check
    if [ "$_sa_up" = 1 ] && [ -f "$VD/state/boot-fail-count" ]; then
        t "[direct-boot] $SINGLE_APP running, scheduling 60s stability check before resetting boot-fail-count"
        ( sleep 60; [ -f "$W/pid" ] && kill -0 "$(cat "$W/pid" 2>/dev/null)" 2>/dev/null && adb_sh "pidof $SINGLE_APP" >/dev/null 2>&1 && { printf '0\n' > "$VD/state/boot-fail-count" 2>/dev/null || true; : > "$W/direct-boot.ok" 2>/dev/null || true; sync 2>/dev/null || true; t "[direct-boot] 60s stability confirmed, boot-fail-count reset to 0"; } ) </dev/null >>"$LOG" 2>&1 &
    fi
    # Direct-Boot post-boot 10s touch-grab health check (recovers from late udev/framework race that can break top-edge pull-down)
    if [ -f "$W/direct-boot.active" ] || [ "${VD_DIRECT_BOOT:-0}" = 1 ]; then
        ( sleep 10; type input_direct_boot_verify >/dev/null 2>&1 && input_direct_boot_verify ) </dev/null >>"$LOG" 2>&1 &
    fi
    _sa_mt=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null)
    # Keep com.android.providers.media enabled (match Mainline; re-enable once if disabled by an earlier Mini build)
    if [ -f "$SYS/data/.vd-media-disabled" ]; then
        adb_sh 'pm enable com.android.providers.media >/dev/null 2>&1' || true
        rm -f "$SYS/data/.vd-media-disabled" 2>/dev/null || true
    fi
    if [ -n "$_sa_mt" ] && [ "$_sa_mt" -lt 350000 ] 2>/dev/null; then
        adb_sh 'am force-stop com.veradroid.mini >/dev/null 2>&1; am force-stop com.android.defcontainer >/dev/null 2>&1; am force-stop com.veradroid.ime >/dev/null 2>&1'
    else
        # 512MB+ 保持轻量 VeraIME 温活，点搜索秒弹键盘（参考 @shisandudetaipingyang / veradroid-mini-kpw4）
        adb_sh 'am force-stop com.android.defcontainer >/dev/null 2>&1'
    fi
    # 清理膨胀的 Bugly 遥测数据库，防止占用空间与 SQLite 写放大
    rm -f "$SYS/data/data/$SINGLE_APP/databases/bugly_db_"* 2>/dev/null || true
    # 记下拉起的时间（single_app_guard 的首次拉起宽限期用）；这次拉起后已经见过它在跑就记 seen
    cut -d. -f1 /proc/uptime > "$W/single_app.started" 2>/dev/null || true
    [ "$_sa_up" = 1 ] && : > "$W/single_app.seen" 2>/dev/null
    rm -f $W/boot.boost
    type cpu_gov_restore >/dev/null 2>&1 && cpu_gov_restore 2>/dev/null || true
    type cpu_gov_tune_on >/dev/null 2>&1 && cpu_gov_tune_on 2>/dev/null || true
    if [ "$_sa_up" = 1 ] && type appprof_fg >/dev/null 2>&1; then
        appprof_fg "$SINGLE_APP" || true
        t "[single-app] applied display profile for $SINGLE_APP"
    fi
    # 顶部留白（#388，appprof.sh）：appprof_fg 里已经让过的话什么都不做；没确认到单应用在跑时也照设置让（放在低内存机型
    # force-stop MiniStub 之后：白条是 MiniStub 的 TopGapService 盖的，先拉起来会被上面那次 force-stop 一起停掉）
    type appprof_topgap_fg >/dev/null 2>&1 && { appprof_topgap_fg "$SINGLE_APP" || true; }
    if [ "$_sa_up" = 1 ]; then
        # Single-core KPW3 guard: once $SINGLE_APP is confirmed running, trigger a clean FULL redraw
        # after 2s so the first app frame replaces any early black/80%-ghost boot transition frame.
        ( sleep 2; [ ! -f "$X/ctl/sleep" ] && type epd_send >/dev/null 2>&1 && epd_send FULL >/dev/null 2>&1 || true ) </dev/null >/dev/null 2>&1 &
    fi
    type single_app_protect >/dev/null 2>&1 && single_app_protect
    # Mini Fluidity Engine: single-page ZRAM swap-in, eMMC-friendly read-ahead, OOM protection
    # 单核机型避免 512KB 预读放大随机读延迟，也不对主进程 renice 以防 1585:1 CFS 工作线程饥饿（参考 veradroid-mini-kpw4）
    [ -w /proc/sys/vm/page-cluster ] && echo 0 > /proc/sys/vm/page-cluster 2>/dev/null || true
    _ab_nc=${CPU_CORES:-$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)}
    if [ "${_ab_nc:-1}" -le 1 ] 2>/dev/null; then
        for _ra in /sys/block/loop*/queue/read_ahead_kb; do [ -w "$_ra" ] && echo 32 > "$_ra" 2>/dev/null || true; done
        for _ra in /sys/block/mmcblk*/queue/read_ahead_kb; do [ -w "$_ra" ] && echo 64 > "$_ra" 2>/dev/null || true; done
    else
        # dual-core <700 MB (PW5 / KT5 / KO3 ...): 128 KB; 256 KB+ readahead thrashes the ~480 MB page cache on WeRead dex/odex faults
        _ra_mc=256; lowmem_ram 2>/dev/null && _ra_mc=128
        for _ra in /sys/block/loop*/queue/read_ahead_kb /sys/block/mmcblk*/queue/read_ahead_kb; do
            [ -w "$_ra" ] && echo "$_ra_mc" > "$_ra" 2>/dev/null || true
        done
    fi
    _wr_p=$(adb_sh "pidof $SINGLE_APP" 2>/dev/null | awk '{print $1}')
    if [ -n "$_wr_p" ]; then
        # Never relative-renice WeRead main thread (Android already sets UI thread to nice -4;
        # relative renice -n -8/-5 drives it to -20 and causes 1585:1 CFS starvation vs WRNetworkPool/glide).
        adb_sh "echo -500 > /proc/$_wr_p/oom_score_adj 2>/dev/null" >/dev/null 2>&1 || true
    fi
    # Mini v0.3.0 Full-Pipeline SCHED_FIFO Real-Time Preemption:
    # veradroid-epd (RT 25) + veradroid-input (RT 20) + InputDispatcher/InputReader (RT 18) + SurfaceFlinger (RT 15)
    mini_rt_pipeline
    ( for _h in i.weread.qq.com res.weread.qq.com weread.qq.com; do ping -c 1 -W 1 "$_h" >/dev/null 2>&1 || true; done ) </dev/null >/dev/null 2>&1 &
    # Note: do NOT run unguarded dex2oat quicken 35s after boot on battery — on single-core 512MB Kindles
    # (KPW3/KT5) it pegs CPU at 100% and consumes ~150MB RAM right while the user is reading. AOT is handled
    # safely while charging/idle by weread_profile_aot_tick() and compile.sh (with foreground preemption).
    # Mini Energy Engine: stop idle logd (+ debuggerd/gatekeeperd on <=512MB) in one batched nsenter call when debugboot is absent
    if [ ! -f /mnt/base-us/veradroid-mini/debugboot ]; then
        if [ -n "$_sa_mt" ] && [ "$_sa_mt" -lt 700000 ] 2>/dev/null; then
            adb_sh 'stop logd; stop debuggerd; stop gatekeeperd' >/dev/null 2>&1 && t "[energy] stopped idle logd + debuggerd + gatekeeperd (lowmem, debugboot absent)" || true
        else
            adb_sh 'stop logd' >/dev/null 2>&1 && t "[energy] stopped idle logd (debugboot absent)" || true
        fi
    fi
    t "[single-app] launched $SINGLE_APP, v0.4.2 RT+energy tune applied (page-cluster=0, ra=$(cat /sys/block/loop0/queue/read_ahead_kb 2>/dev/null || echo ?), oom=-500, nice=-8, audio=${SINGLE_APP_AUDIO:-1})"
    return 0
}

# Mini SCHED_FIFO Real-Time Preemption:
# On single-core or 512MB Kindles (KPW3/KT5/PW5), putting SurfaceFlinger/epd in SCHED_FIFO starves WeRead's
# CFS UI thread and triggers priority inversion. Only elevate veradroid-input (already handled by INPUT_RT)
# and keep full RT pipeline strictly for multi-core >=650MB devices (PW6/Colorsoft/Scribe).
mini_rt_pipeline() {
    command -v chrt >/dev/null 2>&1 || return 0
    _rt_mt=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null)
    _rt_nc=${CPU_CORES:-$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)}
    if [ "${_rt_nc:-1}" -le 1 ] 2>/dev/null || [ "${_rt_mt:-0}" -lt 650000 ] 2>/dev/null; then
        return 0
    fi
    _rt_cnt=0
    _epd_p=$(cat "$W/epd.pid" 2>/dev/null)
    if [ -n "$_epd_p" ] && kill -0 "$_epd_p" 2>/dev/null; then
        chrt -f -p 25 "$_epd_p" >/dev/null 2>&1 && _rt_cnt=$((_rt_cnt + 1)) || true
    fi
    _inp_p=$(cat "$W/input.pid" 2>/dev/null)
    if [ -n "$_inp_p" ] && kill -0 "$_inp_p" 2>/dev/null; then
        chrt -f -p 20 "$_inp_p" >/dev/null 2>&1 && _rt_cnt=$((_rt_cnt + 1)) || true
    fi
    _rt_l=$(cat "$FZ/cgroup.procs" 2>/dev/null); [ -n "$_rt_l" ] || _rt_l=$(ns_pids 2>/dev/null)
    for _rp in $_rt_l; do
        _rc=$(cat "/proc/$_rp/comm" 2>/dev/null)
        case "$_rc" in
            surfaceflinger)
                chrt -f -p 15 "$_rp" >/dev/null 2>&1 && _rt_cnt=$((_rt_cnt + 1)) || true ;;
            system_server)
                for _tf in /proc/$_rp/task/*/comm; do
                    [ -r "$_tf" ] || continue
                    case "$(cat "$_tf" 2>/dev/null)" in
                        InputDispatcher|InputReader)
                            _tid=${_tf%/comm}; _tid=${_tid##*/}
                            chrt -f -p 18 "$_tid" >/dev/null 2>&1 && _rt_cnt=$((_rt_cnt + 1)) || true ;;
                    esac
                done ;;
        esac
    done
    [ "$_rt_cnt" -gt 0 ] && t "[rt] SCHED_FIFO applied to $_rt_cnt display/input pipeline threads"
    return 0
}

# Pillar 2: Idle Charging-Only speed-profile Hot-Method AOT.
# Checks /sys/class/power_supply/*/status = Charging|Full (fallback lipc isCharging=1).
# 内建读，不起 cat。有电源节点明确说 Discharging（在用电池）而且没有一个说在充：不再问 lipc（以前没插电时看门狗每轮都要
# 起一次 lipc-get-prop 和 tr，读书时 20 秒一次）。节点读不到、或者只说 Unknown / Not charging 的机型照旧问 lipc。
is_charging_now() {
    _ic_dis=0
    for _ic_s in ${IC_SUPPLY:-/sys/class/power_supply}/*/status; do
        [ -r "$_ic_s" ] || continue
        _ic_v=; { read -r _ic_v < "$_ic_s"; } 2>/dev/null
        case "$_ic_v" in
            Charging|Full) return 0 ;;
            Discharging) _ic_dis=1 ;;
        esac
    done
    [ "$_ic_dis" = 1 ] && return 1
    [ "$(lipc-get-prop com.lab126.powerd isCharging 2>/dev/null | tr -cd '0-9')" = 1 ] && return 0
    return 1
}

# Runs at most once per session AND at most once per 24h ($SYS/data/.weread-profile-aot.ts),
# ONLY while charging AND (screensaver active OR >=180s after boot with no recent reading input).
weread_profile_aot_tick() {
    [ "${APP_COMPILE:-auto}" = off ] && return 0
    [ "${COMPILE_HOT_ONLY:-0}" = 1 ] && return 0     # 256 MB：微信读书开着时再起 dex2oat 内存不够，只走锁屏编译（先结束微信读书）
    [ -f "$W/weread.profile.aot.done" ] && return 0
    [ -f "$W/booted" ] || return 0
    [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ] || [ -f "$W/installing" ] && return 0
    alive "$W/aot.pid" && return 0
    # Bidirectional mutex with compile_worker / compile_held so we never contend on PackageManager mInstallLock
    alive "$W/compile.pid" && return 0
    type compile_held >/dev/null 2>&1 && compile_held && return 0
    ab_stopping && return 0
    _wa_pkg=${SINGLE_APP:-com.tencent.weread.eink}
    [ -n "$_wa_pkg" ] && [ "$_wa_pkg" != none ] && [ "$_wa_pkg" != default ] || return 0
    is_charging_now || return 0     # 只在充电时做：先看这个（不起进程），没插电的每一轮到这里就回去了
    pkg_installed "$_wa_pkg" || return 0
    _wa_stamp="$SYS/data/.weread-profile-aot.ts"
    _wa_epoch=$(date +%s 2>/dev/null || echo 0)
    if [ -f "$_wa_stamp" ]; then
        _wa_prev=$(cat "$_wa_stamp" 2>/dev/null | tr -cd '0-9')
        if [ -n "$_wa_prev" ] && [ "$_wa_epoch" -gt "$_wa_prev" ] 2>/dev/null && [ $((_wa_epoch - _wa_prev)) -lt 86400 ]; then
            : > "$W/weread.profile.aot.done" 2>/dev/null || true
            return 0
        fi
    fi
    _wa_ok=0
    # Charging-only hot-method speed-profile AOT: running unpreempted dex2oat on battery while reading
    # pegs CPU and eats ~120MB RAM on 512MB/single-core Kindles (KPW3/KT5).
    if is_charging_now; then
        _wa_ok=1
    fi
    [ "$_wa_ok" = 1 ] || return 0
    _wa_ready=0
    if [ -f "$W/saver_nofreeze" ] || [ "$(cat "$W/sleep.cur" 2>/dev/null)" = saver ]; then
        _wa_ready=1
    else
        _wa_b=$(cat "$W/booted" 2>/dev/null | tr -cd '0-9')
        _wa_up=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
        if [ -n "$_wa_b" ] && [ $((_wa_up - _wa_b)) -ge 180 ] 2>/dev/null; then
            _wa_idle_ok=1
            _wa_now=$(date +%s 2>/dev/null || echo 0)
            # action.sh updates $W/lastinput via touch (0-byte file): compare stat -c %Y mtime against epoch
            for _wa_tf in "$W/lastinput" "$X/lasttouch"; do
                [ -f "$_wa_tf" ] || continue
                _wa_mt=$(stat -c %Y "$_wa_tf" 2>/dev/null || echo 0)
                case "$_wa_mt" in ''|*[!0-9]*) _wa_mt=0 ;; esac
                if [ "$_wa_mt" -gt 0 ] && [ "$_wa_now" -gt 0 ] && [ $((_wa_now - _wa_mt)) -lt 120 ] 2>/dev/null; then
                    _wa_idle_ok=0; break
                fi
            done
            [ "$_wa_idle_ok" = 1 ] && _wa_ready=1
        fi
    fi
    [ "$_wa_ready" = 1 ] || return 0
    # Require a meaningful JIT profile (>= 8 KB) before running speed-profile AOT so empty/boot-only profiles
    # never burn CPU or falsely lock the 24h cooldown stamp.
    _wa_prof="$SYS/data/misc/profiles/cur/0/$_wa_pkg/primary.prof"
    _wa_ref="$SYS/data/misc/profiles/ref/$_wa_pkg/primary.prof"
    _wa_psz=0
    [ -f "$_wa_prof" ] && _wa_psz=$(stat -Lc %s "$_wa_prof" 2>/dev/null || wc -c < "$_wa_prof" 2>/dev/null | tr -d ' ')
    _wa_rsz=0
    [ -f "$_wa_ref" ] && _wa_rsz=$(stat -Lc %s "$_wa_ref" 2>/dev/null || wc -c < "$_wa_ref" 2>/dev/null | tr -d ' ')
    _wa_cur_flt=""
    type odex_filter >/dev/null 2>&1 && _wa_cur_flt=$(odex_filter "$_wa_pkg" 2>/dev/null || true)
    # If already speed-profile/speed (e.g. seeded offline AOT), only recompile when new cur profile >= 8 KB
    case "$_wa_cur_flt" in
        # space：云端预编译的 2.1.2 全量 AOT（mini-update.sh 同步来的，127 MB）。以前不在这里，充电时的热点编译会把它换成
        # 只编热点方法的 speed-profile（PW3 模板实测 127 MB space -> 80 MB speed-profile）。全量编过的不再动
        # speed / everything：云端全量包（0.4.57 起 1.9.7 也是全量，74 MB）。热点编译只会把它降成 speed-profile，同样不再动
        space|speed|everything)
            return 0 ;;
        speed-profile)
            [ "${_wa_psz:-0}" -ge 8192 ] 2>/dev/null || return 0 ;;
        *)
            [ "${_wa_psz:-0}" -ge 8192 ] 2>/dev/null || [ "${_wa_rsz:-0}" -ge 8192 ] 2>/dev/null || return 0 ;;
    esac
    : > "$W/weread.profile.aot.done" 2>/dev/null || true
    (
        read -r _wa_pid _ < /proc/self/stat 2>/dev/null || _wa_pid=$$
        echo "$_wa_pid" > "$W/aot.pid" 2>/dev/null || true
        trap 'rm -f "$W/aot.pid"' EXIT
        renice -n 19 -p "$_wa_pid" >/dev/null 2>&1 || renice 19 "$_wa_pid" >/dev/null 2>&1 || true
        ab_stopping && exit 0
        alive "$W/compile.pid" && exit 0
        type compile_held >/dev/null 2>&1 && compile_held && exit 0
        _cp=$(cat "$W/pid" 2>/dev/null)
        [ -n "$_cp" ] && kill -0 "$_cp" 2>/dev/null || exit 0
        [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ] || [ -f "$W/installing" ] && exit 0
        # Hard-link existing base.odex/base.art before compile -f so a 500s timeout/kill never leaves oat/arm/ empty
        _wa_oat=""
        if type app_dir >/dev/null 2>&1; then
            _wa_ad=$(app_dir "$_wa_pkg" 2>/dev/null || true)
            [ -n "$_wa_ad" ] && [ -d "$SYS/data/app/$_wa_ad/oat/arm" ] && _wa_oat="$SYS/data/app/$_wa_ad/oat/arm"
        fi
        if [ -n "$_wa_oat" ]; then
            [ -s "$_wa_oat/base.odex" ] && ln -f "$_wa_oat/base.odex" "$_wa_oat/base.odex.vdkeep" 2>/dev/null || true
            [ -s "$_wa_oat/base.art" ]  && ln -f "$_wa_oat/base.art"  "$_wa_oat/base.art.vdkeep"  2>/dev/null || true
        fi
        _wa_t0=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
        t "[turbo] starting speed-profile hot-method AOT for $_wa_pkg (cur=${_wa_psz:-0}B ref=${_wa_rsz:-0}B)"
        _wa_out=$(adb_sh_t 500 "nice -n 19 cmd package compile -m speed-profile -f $_wa_pkg" 2>&1)
        _wa_rc=$?
        _wa_t1=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
        _wa_new_flt=""
        type odex_filter >/dev/null 2>&1 && _wa_new_flt=$(odex_filter "$_wa_pkg" 2>/dev/null || true)
        if [ -n "$_wa_oat" ]; then
            if [ ! -s "$_wa_oat/base.odex" ] && [ -s "$_wa_oat/base.odex.vdkeep" ]; then
                mv -f "$_wa_oat/base.odex.vdkeep" "$_wa_oat/base.odex" 2>/dev/null || true
                [ -s "$_wa_oat/base.art.vdkeep" ] && mv -f "$_wa_oat/base.art.vdkeep" "$_wa_oat/base.art" 2>/dev/null || true
                t "[turbo] $_wa_pkg compile aborted/empty, restored previous odex from vdkeep"
            else
                rm -f "$_wa_oat/base.odex.vdkeep" "$_wa_oat/base.art.vdkeep" 2>/dev/null || true
            fi
        fi
        if [ "$_wa_rc" -eq 0 ] && { [ "$_wa_new_flt" = "speed-profile" ] || [ "$_wa_new_flt" = "speed" ] || [ "$_wa_new_flt" = "everything" ]; }; then
            date +%s > "$_wa_stamp" 2>/dev/null || true
            t "[turbo] $_wa_pkg speed-profile AOT completed in $((_wa_t1 - _wa_t0))s (filter=$_wa_new_flt)"
        else
            _wa_msg=$(printf '%s' "$_wa_out" | tr '\r\n' ' ' | cut -c1-200)
            t "[turbo] $_wa_pkg speed-profile AOT skipped/failed (rc=$_wa_rc, filter=${_wa_new_flt:-none}, $((_wa_t1 - _wa_t0))s): ${_wa_msg:-no output}"
        fi
    ) </dev/null >>"$LOG" 2>&1 &
    return 0
}

weread_speed_aot() {
    weread_profile_aot_tick || true
    return 0
}

# Install /data/local/tmp/vdinst.apk via pm. On Android 7.1 release builds,
# `pm install -d` rejects non-debuggable downgrades (and signature mismatches
# fail with UPDATE_INCOMPATIBLE): automatically uninstall the existing package
# (parsed from pm output, falling back to SINGLE_APP) and retry `pm install -r -g`.
apk_pm_install() {
    _api_vc0=$(single_app_vc)
    _api_r=$(adb_sh 'pm install -r -d -g /data/local/tmp/vdinst.apk' 2>&1)
    if apk_flaky "$_api_r" "$SYS/data/local/tmp/vdinst.apk"; then
        t "after_boot: could not read the signature of an intact apk, trying once more"
        sleep 3; _api_r=$(adb_sh 'pm install -r -d -g /data/local/tmp/vdinst.apk' 2>&1)
    fi
    case "$_api_r" in
        *Success*)
            # pm install -d 直接降级成功时数据还是新版本写的：旧版一读就崩（诊断 #779：KPW2 放了 1.5.2，2.x 的数据 → 每次 7 秒内闪退、
            # 3 次后退回 Kindle）。降级 = 从干净数据开始，和下面“卸载再装”那条路的结果一样。
            _api_vc1=$(single_app_vc)
            case "$_api_vc0:$_api_vc1" in
                *[!0-9:]*|:*|*:) ;;
                *) if [ "$_api_vc1" -lt "$_api_vc0" ] 2>/dev/null; then
                       adb_sh "am force-stop $SINGLE_APP; pm clear $SINGLE_APP" >/dev/null 2>&1 || true
                       case "$SINGLE_APP" in com.tencent.weread*) type weread_clean_ext_data >/dev/null 2>&1 && weread_clean_ext_data ;; esac
                       t "after_boot: $SINGLE_APP downgraded $_api_vc0 -> $_api_vc1: cleared its data (data from the newer version crashes the older one)"
                   fi ;;
            esac
            printf '%s\n' "$_api_r"
            return 0 ;;
        *INSTALL_FAILED_VERSION_DOWNGRADE*|*INSTALL_FAILED_UPDATE_INCOMPATIBLE*)
            _api_pkg=$(printf '%s' "$_api_r" | sed -n 's/.*Package \([A-Za-z][A-Za-z0-9_.]*\) .*/\1/p' | head -n 1)
            if [ -z "$_api_pkg" ]; then
                case "${SINGLE_APP:-}" in
                    ''|none|default) ;;
                    [A-Za-z]*)
                        case "$SINGLE_APP" in *[!A-Za-z0-9_.]*) ;; *) _api_pkg=$SINGLE_APP ;; esac ;;
                esac
            fi
            case "$_api_pkg" in
                ''|com.veradroid.mini|com.veradroid.ime|*[!A-Za-z0-9_.]*) _api_pkg= ;;
            esac
            if [ -n "$_api_pkg" ] && pkg_installed "$_api_pkg"; then
                t "after_boot: downgrade/replace detected, uninstalling existing $_api_pkg"
                adb_sh "pm uninstall $_api_pkg" >/dev/null 2>&1 || true
                case "$_api_pkg" in com.tencent.weread*) type weread_clean_ext_data >/dev/null 2>&1 && weread_clean_ext_data ;; esac
                _api_r=$(adb_sh 'pm install -r -g /data/local/tmp/vdinst.apk' 2>&1)
            fi ;;
    esac
    printf '%s\n' "$_api_r"
    return 0
}
# 单应用当前装的 versionCode（没装 / 没设单应用时输出空）
single_app_vc() {
    case "${SINGLE_APP:-}" in ''|none|default|*[!A-Za-z0-9_.]*) return 0 ;; esac
    adb_sh "dumpsys package $SINGLE_APP" 2>/dev/null | tr -d '\r' 2>/dev/null | sed -n 's/^ *versionCode=\([0-9]*\).*/\1/p' | head -n 1
}
apk_aot_reset() {
    rm -f "$SYS/data/.vd-weread-aot"* "$SYS/data/.weread-profile-aot.ts" "$W/aot.done" "$W/weread.profile.aot.done" 2>/dev/null || true
    if [ -n "${SINGLE_APP:-}" ] && [ -f "$SYS/data/.vd-compile.log" ]; then
        { grep -v "^$SINGLE_APP " "$SYS/data/.vd-compile.log" 2>/dev/null || true; } > "$SYS/data/.vd-compile.log.tmp" \
            && mv -f "$SYS/data/.vd-compile.log.tmp" "$SYS/data/.vd-compile.log" 2>/dev/null \
            || rm -f "$SYS/data/.vd-compile.log.tmp" 2>/dev/null
    fi
}
# Detect pending preinstall / drop-in APKs and mirror state to /dev/kfb/ctl/installing.apk
mini_apk_scan_dirs() {
    printf '%s\n' \
        "$SYS/preinstall" \
        "$VD/apps" \
        /mnt/us/veradroid-mini/apks \
        /mnt/base-us/veradroid-mini/apks \
        /mnt/us/veradroid-mini-apks \
        /mnt/base-us/veradroid-mini-apks \
        /mnt/us/documents/veradroid-mini-apks \
        /mnt/us/apks \
        /mnt/base-us/apks
}
mini_preinstall_apk_pending() {
    for _mp_d in $(mini_apk_scan_dirs); do
        [ -d "$_mp_d" ] && [ ! -L "$_mp_d" ] || continue
        for _mp_f in "$_mp_d"/*.apk; do
            [ -f "$_mp_f" ] && return 0
        done
    done
    return 1
}
mini_rescan_apks() {
    [ ! -f "$W/rescan.lock" ] || return 0
    : > "$W/rescan.lock" 2>/dev/null
    trap 'rm -f "$W/rescan.lock"; mini_installing_flag_clear' EXIT
    APK_DONE=$SYS/data/.vd-apk-done
    apk_key() { printf '%s %s %s' "$(basename "$1")" "$(apk_size "$1")" "$(stat -c %Y "$1" 2>/dev/null)"; }
    apk_done_has() { [ -f "$APK_DONE" ] && grep -qxF "$(apk_key "$1")" "$APK_DONE"; }
    _mr_seen=" "
    for _ad in $(mini_apk_scan_dirs); do
        [ -d "$_ad" ] && [ ! -L "$_ad" ] || continue
        for f in "$_ad"/*.apk; do
            [ -f "$f" ] || continue
            mini_installing_flag_set
            _ab_bn=$(basename "$f")
            _ab_sig="${_ab_bn}:$(apk_size "$f")"
            case "$_mr_seen" in *" $_ab_sig "*) continue ;; esac
            if apk_done_has "$f"; then continue; fi
            t "rescan_apks: installing $_ab_bn from $_ad ($(apk_size "$f") bytes)"
            if bad=$(apk_precheck "$f"); then
                apk_failed "$f" "$bad" ""
                continue
            fi
            ensure_installd_dirs
            mkdir -p "$SYS/data/local/tmp" 2>/dev/null
            cp -f "$f" "$SYS/data/local/tmp/vdinst.apk" || continue
            type compile_hold >/dev/null 2>&1 && compile_hold
            r=$(apk_pm_install)
            type compile_release >/dev/null 2>&1 && compile_release
            rm -f "$SYS/data/local/tmp/vdinst.apk" 2>/dev/null
            printf '%s\n' "$r" | tail -n 3 >> "$LOG"
            if printf '%s' "$r" | grep -q Success; then
                _mr_seen="${_mr_seen}${_ab_sig} "
                apk_tries_clear "$f"
                apk_aot_reset
                [ -n "${SINGLE_APP:-}" ] && type app_files_dir_fix >/dev/null 2>&1 && app_files_dir_fix "$SINGLE_APP"
                rm -f "$f" 2>/dev/null; [ -e "$f" ] && mv -f "$f" "$f.installed" 2>/dev/null
                [ -e "$f" ] && { apk_key "$f" >> "$APK_DONE"; echo >> "$APK_DONE"; }
                type slim_seed_aot >/dev/null 2>&1 && slim_seed_aot || true
                [ -n "${SINGLE_APP:-}" ] && type aot_fetch_pkg >/dev/null 2>&1 && aot_fetch_pkg "$SINGLE_APP" >/dev/null 2>&1 || true
                t "rescan_apks: installed $_ab_bn"
            elif apk_flaky "$r" "$f"; then
                inst_err "安装包是完整的，但系统这次没能读出它的签名。请重启 VeraDroid Mini，会自动再装一次。"
            elif printf '%s' "$r" | grep -q 'Failure \['; then
                apk_failed "$f" "$(apk_fail_reason "$r" "$f")" "$r"
            else
                inst_err "系统没有回应，这次没有装完。请稍后点「重新检测」，或重启 VeraDroid Mini 再试。"
            fi
        done
    done
    mini_installing_flag_clear
    rm -f "$W/rescan.lock"
    trap - EXIT
}
mini_installing_flag_set() {
    read -r _mf_pid _ < /proc/self/stat; echo "$_mf_pid" > "$W/installing"      # 息屏时不冻结（pkg_busy）
    rm -f "$X/ctl/install.err" 2>/dev/null
    [ -d "$X/ctl" ] || return 0
    printf '1\n' > "$X/ctl/installing.apk.tmp" 2>/dev/null \
        && chmod 644 "$X/ctl/installing.apk.tmp" 2>/dev/null \
        && mv -f "$X/ctl/installing.apk.tmp" "$X/ctl/installing.apk" 2>/dev/null \
        || rm -f "$X/ctl/installing.apk.tmp" 2>/dev/null
}
mini_installing_flag_clear() {
    read -r _mf_pid _ < /proc/self/stat; [ "$(cat "$W/installing" 2>/dev/null)" = "$_mf_pid" ] && rm -f "$W/installing"
    rm -f "$X/ctl/installing.apk" "$X/ctl/installing.apk.tmp" 2>/dev/null || true
}

# stop.sh 正在跑（它把自己的 pid 写在 /tmp/veradroid-stop.pid）：after_boot 不再往后台分新的子 shell
ab_stopping() { ab_sp=; [ -r /tmp/veradroid-mini-stop.pid ] && { read -r ab_sp < /tmp/veradroid-mini-stop.pid; } 2>/dev/null; [ -n "$ab_sp" ] && kill -0 "$ab_sp" 2>/dev/null; }
after_boot() {
    # Re-assert binder before waiting — covers init races that hide the node.
    binder_repair 2>/dev/null || true
    local i=0 w=2 n t0 el P0
    MEDIA_STOPPED=
    t0=$(cut -d. -f1 /proc/uptime); P0=$(cat $W/pid 2>/dev/null)
    # First boot after an upgrade re-dexopts every app (the installer clears dalvik-cache): with a big app such as
    # WeRead that took 11 min on a 5.17 emulator. Giving up after 5 min skipped the whole after_boot for that session
    # (no $W/booted -> no background compile, no IME / .vdhome / time format fixes). Keep waiting up to 30 min:
    # every 2 s for the first 5 min, then every 10 s. The loop still ends at once when the container goes away.
    while :; do
        # Re-read live pid each iteration (container may have been restarted; shell $P goes stale).
        P=$(cat $W/pid 2>/dev/null)
        [ -n "$P" ] && kill -0 "$P" 2>/dev/null || return 0
        # Android was restarted while we waited: the new start has its own after_boot.
        [ -z "$P0" ] || [ "$P" = "$P0" ] || return 0
        # Do not run settings before boot_completed: every adb_sh is an nsenter+Android shell.
        [ -f "$X/ctl/booted" ] && break     # 开机完成标记（bootwatch.sh boot_mark_setup）：看文件，不起进程
        [ "$(adb_sh 'getprop sys.boot_completed' 2>/dev/null | tr -d '\r\n')" = 1 ] && break
        # 内核没有 seccomp（3.0 / 4.1 的 Kindle 都没开）：mediacodec / mediaextractor 一进 minijail 就 abort，init 每几秒重启一次。
        # 开机期间就要停：Oasis 3 模拟器上这两个循环吃满两个核，system_server 15 分钟都没开完机。它们在这些机器上本来就用不了。
        if [ -z "$MEDIA_STOPPED" ] && ! grep -q '^Seccomp:' /proc/self/status 2>/dev/null &&
           [ -n "$(adb_sh 'getprop init.svc.mediacodec' 2>/dev/null | tr -d '\r\n')" ]; then
            adb_sh 'setprop ctl.stop mediacodec; setprop ctl.stop mediaextractor' >/dev/null 2>&1 && { MEDIA_STOPPED=1; t "no seccomp: stopped mediacodec / mediaextractor"; }
        fi
        el=$(( $(cut -d. -f1 /proc/uptime) - t0 ))
        [ $el -ge 1800 ] && { rm -f $W/boot.boost; type cpu_gov_restore >/dev/null 2>&1 && cpu_gov_restore 2>/dev/null || true; t "after_boot: boot not completed after ${el}s"; return 0; }
        [ $el -ge 300 ] && w=10
        # Progress every ~30 s (every ~60 s after 5 min) so long first boots are diagnosable in veradroid.log
        i=$((i + 1)); n=15; [ $w = 10 ] && n=6
        [ $((i % n)) -eq 0 ] && t "after_boot: still waiting for boot_completed (${el}s)"
        sleep $w
    done
    t "after_boot: boot completed"
    tm_up2ms "$VD_T0"; tm_log boot "$TM_MS" "cold start -> boot_completed"   # 冷启动（timing.log，S9；查询间隔 3–10 秒，精度到秒级）
    rm -f $SYS/sysfont.try       # 带着系统字体开机完成了（container.sh 的 sysfont_prepare）
    type lock_reset_check >/dev/null 2>&1 && lock_reset_check   # USB 上的锁屏密码重置文件（lock.sh）
    boot_data_check
    type media_rw >/dev/null 2>&1 && media_rw       # 书 / 媒体目录（VeraDroid-Media）的可写层（media.sh；bind 风格，和 pw6 / k49 一样）
    type media_verify >/dev/null 2>&1 && media_verify   # VeraDroid-Media 各目录的文件个数没少（media.sh）
    # system_server 重启检测（watchdog.sh）的基准换成这次开机的 system_server：ss.pid 在 STALE_KEEP 里、停止时不删，
    # 以前每次重新进 Android，开机完成后第一轮看门狗都拿上一轮的 pid 比，记一条假的“system_server restarted”
    # （Voyage 用户诊断里 305 次都紧跟在 boot completed 后面）
    _ab_ss=$(pidof system_server 2>/dev/null); [ -n "$_ab_ss" ] && echo "${_ab_ss%% *}" > $W/ss.pid
    # 有等着装的安装包：从现在起就算在装，后面的设置阶段（512 MB 机型约 20 秒）息屏也不冻结，提示页也直接写“正在安装”
    mini_preinstall_apk_pending && mini_installing_flag_set
    cut -d. -f1 /proc/uptime > $W/booted     # compile.sh：开机完成一分钟后才开始后台预编译（看门狗）
    type input_open_check >/dev/null 2>&1 && input_open_check      # 触摸屏 Android 真的打开了没有（input.sh）
    # 审计 r108 #12：这个版本开过机了。reclaim.sh 只在这之后一天才清更新留下的回退副本（rootfs.bak / host.bak）；
    # 只在 boot-ok 不比 version 新时重写，所以它的时间就是“更新以后第一次成功开机”
    if [ ! -f $VD/state/boot-ok ] || [ ! $VD/state/boot-ok -nt $SYS/version ]; then mkdir -p $VD/state 2>/dev/null; : > $VD/state/boot-ok 2>/dev/null; fi
    rm -f $VD/state/loop-kmod.pending 2>/dev/null   # 挂了 vdloop 的这次开到了 boot completed（common.sh vdloop_mount）
    # 有些机型/模拟器上 epd 收不到 Android 首帧，splash_end 的 FULL 也可能落在 e-ink 尚未就绪时；
    # 开机完成后再强制一次整页 GC16，避免停在原生 Kindle/黑屏。
    epd_send FULL
    sleep 1
    # 单应用先调好（perf/mini）：微信读书开机时已经由 KioskActivity（桌面）拉起、显示桥也放开了，以前它的显示档位（KFB_SMOOTH /
    # 全刷 / 滚动 DU）、顶部留白、预读、停 logd 这些要等下面一长串开机杂事（每次开机的权限修正、chown、status_write，
    # 每个版本一次的 settings / pm 各起一个 JVM）做完才轮到：PW4 用户诊断 G000T6 开机完成后 112 秒才生效，这期间看书用的是
    # 全局参数、单核 CPU 还被杂事占着。没有要装的 APK 时（预装 / apps 文件夹 / USB 投放都没有）提到最前面做；
    # 有要装的照旧装完再做（要先装上、种好 AOT 才能启动）。
    SA_EARLY=
    if type single_app_active >/dev/null 2>&1 && single_app_active && ! ls "$VD"/apps/*.apk >/dev/null 2>&1 && ! mini_preinstall_apk_pending; then
        _sae_t=$(cut -d' ' -f1 /proc/uptime)
        dns_apply
        single_app_boot || true
        SA_EARLY=1
        t "after_boot: single app tuned first ($(awk -v a="$_sae_t" -v b="$(cut -d' ' -f1 /proc/uptime)" 'BEGIN { printf "%.1f", b - a }') s), housekeeping follows"
    fi
    # 下面这些都是写进 Android 数据库后就一直有效的设置（settings / pm disable）。每条命令都要起一个新的 JVM，
    # PW6 真机上一共约 10 秒 CPU，正好压在桌面刚出来的时候。每个版本只做一次；恢复出厂会清掉 data，标记跟着没了，自然重做。
    ABV=$(cat $SYS/version 2>/dev/null); ABM=$SYS/data/.vd-afterboot
    AB_ONCE=
    [ -n "$ABV" ] && [ "$(cat $ABM 2>/dev/null)" = "$ABV" ] || AB_ONCE=1
    if [ -n "$AB_ONCE" ]; then
        # AOSP crash dialogs (e.g. a transient media provider restart) cover the e-ink UI.
        _ab_l='settings put global hide_error_dialogs 1
settings put global show_first_crash_dialog 0
settings put global show_restart_in_crash_dialog 0'
        # 系统里没有开机向导（Provision）：不标记“已完成设置”时 HOME 键被忽略（user setup is in progress）、快捷设置受限
        _ab_l="$_ab_l
settings put global device_provisioned 1
settings put secure user_setup_complete 1"
        # 用不到的后台服务：通知排序助手常驻约 37 MB；并关闭云备份与后台扫描省电（参考文石 Go 6 Gen 2）
        _ab_l="$_ab_l
pm disable-user --user 0 android.ext.services
settings put secure backup_enabled 0
settings put global wifi_scan_always_enabled 0"
        if lowmem; then
            set -- $(heap_values); hg=$1; hs=$2   # 和 heap_fix 一致（memory.sh）
            for _ab_p in com.android.printspooler com.android.managedprovisioning com.android.companiondevicesupport com.android.bookmarkprovider com.android.providers.calendar com.android.calendar com.android.sharedstoragebackup com.android.camera2 com.android.gallery3d; do
                pkg_installed "$_ab_p" && _ab_l="$_ab_l
pm disable-user --user 0 $_ab_p"
            done
            adb_sh 'setprop dalvik.vm.heapgrowthlimit '"$hg"'; setprop dalvik.vm.heapsize '"$hs" >/dev/null 2>&1 || true
        fi
        if lowmem_ram && [ ! -f "$SYS/data/.vd-anim-zero" ]; then   # 说明见下面那段；第一次开机和别的一起做掉
            _ab_l="$_ab_l
default global window_animation_scale 0 1,1.0
default global transition_animation_scale 0 1,1.0
default global animator_duration_scale 0 1,1.0"
            _ab_az=1
        fi
        printf '%s\n' "$_ab_l" | ab_batch >/dev/null && [ -n "${_ab_az:-}" ] && : > "$SYS/data/.vd-anim-zero" 2>/dev/null
        lowmem && t "low-ram: disabled extra pkgs"
    fi
    # 低内存机型（< 700MB）首次开机归零系统动画，避免 60Hz 过渡动画白烧 CPU；仅首次执行且不覆盖用户手动覆写
    if lowmem_ram && [ ! -f "$SYS/data/.vd-anim-zero" ]; then
        printf 'default global %s 0 1,1.0\n' window_animation_scale transition_animation_scale animator_duration_scale | ab_batch >/dev/null \
            && : > "$SYS/data/.vd-anim-zero" 2>/dev/null \
            && t "low-ram: zero animation scales applied (first boot)" || true
    fi
    slim_after_boot
    media_svc         # 应用用相机、播放器不会卡死
    unknown_sources_allow
    lmk_tune          # 运行时参数，不持久：每次开机都要做
    proc_limit_apply  # 机型文件的 PROC_LIMIT（memory.sh）：同样不持久
    trust_unlock      # 剪贴板可读（见 trust_unlock）
    # 默认桌面固定为 VeraHome（装了自带“桌面”入口的应用后，系统会让用户重新选）。cmd 走 binder，不起 JVM，约 0.1 秒。
    adb_sh 'cmd package set-home-activity com.veradroid.mini/.KioskActivity' >/dev/null 2>&1
    for _md in "$SYS/data/media" "$SYS/data/media/0"; do
        [ ! -L "$_md" ] && [ -d "$_md" ] && chmod 777 "$_md" 2>/dev/null   # init / vold 会把它们改回 770，传书和读书应用都要能进去
    done
    # 商店 / 传书 / 在线更新的下载暂存目录：宿主固定从这里 pm install。
    # 以前它可能不存在或者属主不对，商店点“安装”会报“无法创建下载目录”。
    # /data/media/0 is 0771 root:sdcard_rw on a clean image; VeraHome's uid is
    # not in that group, so it cannot even traverse into .upload. Fix the parent
    # too, or every transfer fails with "Permission denied".
    # 更新文件夹里的说明：以前照抄完整版，叫人放完整版的包（12-29 更正）。旧说明没有“VeraDroid Mini”字样，换掉
    if ! grep -q 'VeraDroid Mini' $VD/update/README.txt 2>/dev/null; then
        mkdir -p $VD/update 2>/dev/null && cat > $VD/update/README.txt 2>/dev/null <<'RDME'
VeraDroid Mini 离线更新

有网络时在 Mini 面板里点更新就行，不用这个文件夹。没有网络时：

1. 在电脑上打开 https://veradroid.wenjin.jp/mini ，下载
   VeraDroid-Mini.zip 和这台机型的 veradroid-mini-…tar.gz
2. zip 解压出来的 VeraDroid-Mini-Install.sh 放进 Kindle 的 documents 文件夹，
   veradroid-mini-…tar.gz 不要解压，放进 Kindle 根目录
3. 在书库里点“VeraDroid Mini 安装”

不要放完整版的包（veradroid-pw6 / k49 / legacy-…），Mini 用不了。
RDME
    fi
    upload_dir_fix || t "after_boot: upload staging dir $SYS/data/media/0/.upload is not usable ($(ls -ldn $SYS/data/media/0/.upload 2>&1))"
    # 桌面的主题 / 状态目录 .vdhome：系统重装后 VeraHome 的 uid 可能变了（Scribe 2 模拟器实测 u0_a4 -> u0_a2），
    # 目录还属于旧 uid 时壁纸 / 自定义图标写不进去。每次开机把它交给当前的 VeraHome。
    hu=$(awk '$1 == "com.veradroid.mini" { print $2; exit }' $SYS/data/system/packages.list 2>/dev/null)
    # /sdcard/VeraDroid（壁纸图库、自定义图标）也是 VeraHome 建的 0700 目录，同样要跟着换所有者：rc089 矩阵 kt6-5192 上重装后
    # VeraHome 从 10006 变成 10001，这个目录还属于 10006，网页传壁纸报“空间不够：剩余 0 MB”、VeraDroid/icons 里的图标不生效。
    if [ ! -L "$SYS/data/media/0" ] && [ -d "$SYS/data/media/0" ]; then
        case "$hu" in ''|*[!0-9]*) ;; *) for hd in .vdhome VeraDroid; do ab_safe_chown_tree "$hu" "$SYS/data/media/0/$hd"; done ;; esac
    fi
    type kfb_home_chown >/dev/null 2>&1 && kfb_home_chown
    type status_write >/dev/null 2>&1 && status_write
    # WeRead and other readers keep downloads under /sdcard/Android/data and
    # /sdcard/WeRead.  The parents are often 0770 root:root after a clean
    # install, so the app's DownloadService never finishes.
    ab_safe_dir777 "$SYS/data/media/0" Android WeRead Download
    ab_safe_dir777 "$SYS/data/media/0/Android" data obb
    # 内部存储/Screensaver：屏保图片放这里（saver.sh）
    type saver_dir_fix >/dev/null 2>&1 && saver_dir_fix
    # Books pushed by the host are root:root 0600; KOReader runs as an app uid
    # and cannot read them. Make the book directory readable on every boot.
    ab_safe_dir777 "$SYS/data/media/0" Books
    ab_safe_chmod_files 644 "$SYS/data/media/0/Books"
    # installd creates per-app profile dirs here; a clean 32-bit image may not have
    # them, and then every new APK fails with create_app_data -1.
    ensure_installd_dirs
    # 安装时只做 interpret-only（装得快，传书 / 商店装 127 MB 的微信读书不用在安装里等 dex2oat），
    # 装完由 compile.sh 在后台低优先级编成 speed（F6）。APP_COMPILE=off 时保持以前的做法：
    # PW6 (957 MB) 安装时直接 speed；512 MB 机型 interpret-only。不在开机时编译（QEMU 上开机期间的 dex2oat 不可靠）。
    mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    # 512 MB（老机型全是）：安装时只做 verify-at-runtime。interpret-only 对大应用要几百 MB（番茄 243 MB dex：dex2oat 455 MB、
    # 交换区用完、600 s 还没完），装的时候整机卡死；verify-at-runtime 74 s、256 MB。小应用装完照样由 compile.sh 在空闲时编。
    if [ "${mt:-0}" -lt 700000 ] && [ "${COMPILE_BIG_LOW:-on}" != off ]; then
        adb_sh 'setprop pm.dexopt.install verify-at-runtime; setprop pm.dexopt.bg-dexopt verify-at-runtime' >/dev/null 2>&1
    elif [ "${APP_COMPILE:-auto}" != off ]; then
        adb_sh 'setprop pm.dexopt.install interpret-only; setprop pm.dexopt.bg-dexopt interpret-only' >/dev/null 2>&1
    elif [ "${mt:-0}" -ge 700000 ]; then
        adb_sh 'setprop pm.dexopt.install speed; setprop pm.dexopt.bg-dexopt speed' >/dev/null 2>&1
    else
        adb_sh 'setprop pm.dexopt.install interpret-only; setprop pm.dexopt.bg-dexopt interpret-only' >/dev/null 2>&1
    fi
    # 系统自带的 WebView（Chromium 52，读 /data/local/tmp/webview-command-line，调试版系统才有这个口子）。
    # 镜像里有空 GLES2（libGLESv2_vdnull，docs/webview-nogpu.md）时：不能 --disable-gpu——那样 WebView 不建同步合成器，
    # 网页正文永远空白；GPU 线程拿空 GLES2 建上下文，网页由 CPU 画。关掉要媒体服务的视频编解码探测（没有 mediaserver，
    # 探测会抛异常让 WebView 崩），关掉会画到 GPU 纹理里的加速 canvas / WebGL（空 GLES2 画不出东西，页面会自己退回软件）。
    # 旧镜像没有这个库：保持原来的 --disable-gpu（至少不崩）。
    mkdir -p $SYS/data/local/tmp
    if [ -f $SYS/rootfs/system/lib/libGLESv2_vdnull.so ]; then
        echo "webview --skip-gpu-data-loading --disable-accelerated-video-decode --disable-webrtc-hw-encoding --disable-webrtc-hw-decoding --disable-accelerated-2d-canvas --disable-webgl --disable-gpu-rasterization" > $SYS/data/local/tmp/webview-command-line
    else
        echo "webview --skip-gpu-data-loading --disable-gpu" > $SYS/data/local/tmp/webview-command-line
    fi
    chmod 644 $SYS/data/local/tmp/webview-command-line
    local d=$VD/apps f
    # 装好后删不掉的安装包（KT6 / Scribe 5.17+ 的加密存储上，中文文件名的 rm 会失败：用户诊断，
    # 每次进 Android 都把微信读书重装一遍，正在看书时被强制关掉）：按 名字 大小 修改时间 记下，以后跳过
    APK_DONE=$SYS/data/.vd-apk-done
    apk_key() { printf '%s %s %s' "$(basename "$1")" "$(apk_size "$1")" "$(stat -c %Y "$1" 2>/dev/null)"; }
    apk_done_has() { [ -f "$APK_DONE" ] && grep -qxF "$(apk_key "$1")" "$APK_DONE"; }
    for f in "$d"/*.apk; do
        [ -f "$f" ] || continue
        if apk_done_has "$f"; then t "after_boot: $(basename "$f") was installed before (file could not be removed), skip"; continue; fi
        # Never replace the system MiniStub/VeraIME with a data-app copy on every boot, and skip VeraHome.apk in Mini.
        case "$(basename "$f")" in
            MiniStub.apk)
                if pkg_installed com.veradroid.mini; then
                    t "after_boot: MiniStub already system app, skip"; continue
                fi ;;
            VeraHome.apk)
                t "after_boot: VeraHome.apk skipped in VeraDroid Mini"; continue ;;
            VeraIME.apk)
                if pkg_installed com.veradroid.ime; then
                    t "after_boot: VeraIME already installed, skip"; continue
                fi ;;
        esac
        t "after_boot: install $(basename "$f") ($(apk_size "$f") bytes)"
        # 安装期间不要冻结 Android（屏保 / 休眠时 sleep.sh 看这个标记）：冻在 dex2oat 中间，解冻后 PackageManager
        # 的线程还卡着，system_server 会被自己的 Watchdog 杀掉（用户诊断：屏保 4.5 小时后解冻，Android 重启）
        # 检查、拷贝安装包之前就写：不然刚好在这几秒息屏会先被冻住
        read -r mypid _ < /proc/self/stat; echo "$mypid" > $W/installing    # 本进程（after_boot 是后台子 shell，$$ 是早已退出的父进程）
        # 文件本身就不是安装包（空文件、网页、没下载完）：不用起 pm，直接告诉用户
        if bad=$(apk_precheck "$f"); then
            apk_failed "$f" "$bad" ""
            rm -f $W/installing
            continue
        fi
        # /data/local/tmp 在容器内可写；pm 需要读得到文件
        ensure_installd_dirs
        mkdir -p $SYS/data/local/tmp 2>/dev/null
        if ! cp "$f" $SYS/data/local/tmp/vdinst.apk; then
            rm -f $SYS/data/local/tmp/vdinst.apk
            t "after_boot: failed to copy $(basename "$f") to /data/local/tmp (storage full?), skipping"
            rm -f $W/installing
            continue
        fi
        type compile_hold >/dev/null 2>&1 && compile_hold      # 后台编译拿着 PackageManager 的锁：先让开（compile.sh）
        type vp_kvw >/dev/null 2>&1 && vp_kvw $X/ctl/apkinst.status state=installing "name=$(basename "$f")" "start=$(date +%s)" from=apps
        r=$(apk_pm_install)
        type compile_release >/dev/null 2>&1 && compile_release
        rm -f $W/installing
        printf '%s\n' "$r" | tail -n 3 >> $LOG
        ist=error; printf '%s' "$r" | grep -q Success && ist=done
        type vp_kvw >/dev/null 2>&1 && vp_kvw $X/ctl/apkinst.status "state=$ist" "name=$(basename "$f")" "result=$(printf '%s' "$r" | tail -n 1)" from=apps
        if printf '%s' "$r" | grep -q Success; then
            AB_ONCE=1      # 装了东西（可能是输入法）：下面的输入法设置要重做
            apk_tries_clear "$f"
            apk_aot_reset
            rm -f "$f" 2>/dev/null; [ -e "$f" ] && mv -f "$f" "$f.installed" 2>/dev/null
            if [ -e "$f" ]; then
                apk_key "$f" >> "$APK_DONE"; echo >> "$APK_DONE"
                t "after_boot: installed; could not remove the apk, recorded so it is not installed again"
            else
                t "after_boot: installed, apk removed"
            fi
        elif printf '%s' "$r" | grep -q 'Failure \[' && ! apk_flaky "$r" "$f"; then
            # PackageManager 明确拒绝了这个文件：每次开机重试也不会变，改名停掉重试，并告诉用户为什么
            apk_failed "$f" "$(apk_fail_reason "$r" "$f")" "$r"
        else
            # 没有拿到 PackageManager 的结论（中途停止 / 回到 Kindle / 系统重启）：留着下次开机再装，最多试 3 次
            n=$(apk_tries_inc "$f")
            if [ "$n" -ge 3 ]; then
                if apk_flaky "$r" "$f"; then apk_failed "$f" "安装包看起来是完整的，但连续 $n 次开机系统都读不出它的签名。请换一个来源重新下载。" "$r"; else
                apk_failed "$f" "连续 $n 次开机都没能装完（安装过程中系统停止了）。可以在传书网页里重新上传安装。" "$r"
                fi
            else
                t "after_boot: install interrupted ($n/3), apk kept for the next boot"
            fi
        fi
        rm -f $SYS/data/local/tmp/vdinst.apk
    done
    # Standalone Mini preinstall / drop-in APK hook: scan $SYS/preinstall/ and USB
    # veradroid-mini-apks/ folders on every boot, auto-downgrade/replace if needed,
    # remove each source APK on success, and reset AOT state before launching SINGLE_APP.
    # Always force verify-at-runtime before preinstall so first-boot WeRead install completes in ~20s on 512MB Kindles.
    if mini_preinstall_apk_pending; then
        mini_installing_flag_set
        adb_sh 'setprop pm.dexopt.install verify-at-runtime' >/dev/null 2>&1 || true
    fi
    _ab_seen=" "
    for _ad in $(mini_apk_scan_dirs); do
        [ -d "$_ad" ] && [ ! -L "$_ad" ] || continue
        for f in "$_ad"/*.apk; do
            [ -f "$f" ] || continue
            mini_installing_flag_set
            _ab_bn=$(basename "$f")
            _ab_sig="${_ab_bn}:$(apk_size "$f")"
            case "$_ab_seen" in
                *" $_ab_sig "*)
                    rm -f "$f" 2>/dev/null || true
                    t "after_boot: preinstall duplicate $_ab_bn in $_ad removed"
                    continue ;;
            esac
            if apk_done_has "$f"; then
                t "after_boot: $_ab_bn in $_ad was installed before (file could not be removed), skip"
                continue
            fi
            t "after_boot: preinstall $_ab_bn from $_ad ($(apk_size "$f") bytes)"
            if bad=$(apk_precheck "$f"); then
                apk_failed "$f" "$bad" ""
                continue
            fi
            ensure_installd_dirs
            mkdir -p "$SYS/data/local/tmp" 2>/dev/null
            if ! cp -f "$f" "$SYS/data/local/tmp/vdinst.apk"; then
                rm -f "$SYS/data/local/tmp/vdinst.apk"
                t "after_boot: preinstall copy failed for $_ab_bn, skipping"
                continue
            fi
            type compile_hold >/dev/null 2>&1 && compile_hold
            r=$(apk_pm_install)
            type compile_release >/dev/null 2>&1 && compile_release
            rm -f "$SYS/data/local/tmp/vdinst.apk" 2>/dev/null
            printf '%s\n' "$r" | tail -n 3 >> "$LOG"
            if printf '%s' "$r" | grep -q Success; then
                AB_ONCE=1
                _ab_seen="${_ab_seen}${_ab_sig} "
                apk_tries_clear "$f"
                apk_aot_reset
                rm -f "$f" 2>/dev/null; [ -e "$f" ] && mv -f "$f" "$f.installed" 2>/dev/null
                if [ -e "$f" ]; then
                    apk_key "$f" >> "$APK_DONE"; echo >> "$APK_DONE"
                    t "after_boot: preinstall installed $_ab_bn; could not remove, recorded so it is not installed again"
                else
                    t "after_boot: preinstall installed $_ab_bn, removed"
                fi
            elif apk_flaky "$r" "$f"; then
                n=$(apk_tries_inc "$f")
                if [ "$n" -ge 3 ]; then
                    apk_failed "$f" "安装包看起来是完整的，但连续 $n 次开机系统都读不出它的签名。请换一个来源重新下载。" "$r"
                else
                    t "after_boot: preinstall could not read the signature of an intact apk ($n/3), kept for the next boot"
                    inst_err "安装包是完整的，但系统这次没能读出它的签名。请重启 VeraDroid Mini，会自动再装一次。"
                fi
            elif printf '%s' "$r" | grep -q 'Failure \['; then
                apk_failed "$f" "$(apk_fail_reason "$r" "$f")" "$r"
            else
                t "after_boot: preinstall FAILED for $_ab_bn: $(printf '%s' "$r" | tail -n 1)"
                inst_err "系统没有回应，这次没有装完。请重启 VeraDroid Mini，会自动再装一次。"
            fi
        done
    done
    rmdir "$SYS/preinstall" 2>/dev/null || true
    # 以前就没装上、安装包已经改名的：没有新的可装时，把当时的原因再给提示页
    if [ ! -f "$X/ctl/install.err" ] && [ -n "${SINGLE_APP:-}" ] && ! pkg_installed "$SINGLE_APP"; then
        for _ad in $(mini_apk_scan_dirs); do
            for f in "$_ad"/*.apk.failed.txt; do
                [ -f "$f" ] && [ -f "${f%.txt}" ] && inst_err "$(sed -n 's/^原因：//p' "$f" | head -n 1)"
            done
        done
    fi
    # Seed SHA256-verified offline AOT (base.odex + base.art) immediately after first-boot preinstall
    # so WeRead launches pre-compiled on the very first run with zero on-device dex2oat.
    [ -n "${SINGLE_APP:-}" ] && type app_files_dir_fix >/dev/null 2>&1 && app_files_dir_fix "$SINGLE_APP"
    type slim_seed_aot >/dev/null 2>&1 && slim_seed_aot || true
    # 编好的代码放进去以后才让提示页打开微信读书（InstallPromptActivity 等这个标记）：以前一装完就打开，编好的代码要再过
    # 10–57 秒才放好，新装的人第一次用（登录、书架、第一本书）整个过程跑的都是没编译的代码
    mini_installing_flag_clear
    # Auto-heal existing Mini WeRead 2.1.2 (or other store app) via cloud offline AOT in background so boot is never blocked
    if [ -n "${SINGLE_APP:-}" ] && [ "$SINGLE_APP" != none ] && type aot_fetch_pkg >/dev/null 2>&1; then
        ( sleep 15; aot_fetch_pkg "$SINGLE_APP" ) </dev/null >>${LOG:-/dev/null} 2>&1 &
    fi
    # 输入法：VeraIME 装好后确保在已启用列表中；仅当默认输入法为空或所属包已卸载时才设为默认，保留用户第三方输入法
    if [ -n "$AB_ONCE" ] && pkg_installed com.veradroid.ime; then
        ime='com.veradroid.ime/.VeraImeService'
        _ab_im=$(printf 'settings get secure enabled_input_methods\nsettings get secure default_input_method\n' | ab_batch)
        cur_en=$(printf '%s\n' "$_ab_im" | sed -n 1p | tr -d "\r\n'\"\\\`\$")
        case "$cur_en" in
            ''|null) adb_sh "settings put secure enabled_input_methods '$ime'" >/dev/null 2>&1 ;;
            *"$ime"*) ;;
            *) adb_sh "settings put secure enabled_input_methods '${cur_en}:${ime}'" >/dev/null 2>&1 ;;
        esac
        cur_def=$(printf '%s\n' "$_ab_im" | sed -n 2p | tr -d '\r\n')
        def_pkg=${cur_def%%/*}
        if [ -z "$cur_def" ] || [ "$cur_def" = null ] || [ -z "$def_pkg" ] || ! pkg_installed "$def_pkg"; then
            adb_sh "settings put secure default_input_method '$ime'" >/dev/null 2>&1
            t "after_boot: VeraIME enabled (default)"
        else
            t "after_boot: VeraIME enabled (kept default $cur_def)"
        fi
    fi
    [ -n "$AB_ONCE" ] && [ -n "$ABV" ] && echo "$ABV" > $ABM
    # Issue #8: apply configured DNS BEFORE single_app_boot so WeRead has working DNS on cold-boot first frame
    [ -n "$SA_EARLY" ] || { dns_apply; single_app_boot || true; }
    rm -f $W/boot.boost
    type cpu_gov_restore >/dev/null 2>&1 && cpu_gov_restore 2>/dev/null || true
    type cpu_gov_tune_on >/dev/null 2>&1 && cpu_gov_tune_on 2>/dev/null || true
    weread_speed_aot || true
    # 12 / 24 小时制跟 Kindle（tz.sh；值没变就不写）
    type time_format_apply >/dev/null 2>&1 && time_format_apply
    type tz_sync_live >/dev/null 2>&1 && tz_sync_live       # 开机前按偏移猜的时区，后台已经查到准确名字时换掉
    shizuku_start
    type boot_block_apply >/dev/null 2>&1 && ! ab_stopping && ( boot_block_apply ) </dev/null >>$LOG 2>&1 &
    if ! { type single_app_active >/dev/null 2>&1 && single_app_active; }; then
        type appslim_all >/dev/null 2>&1 && ! ab_stopping && ( appslim_all boot ) </dev/null >>$LOG 2>&1 &
    fi
    # Non-blocking cleanup of stale OTA / Android temp staging files so repeated updates never bloat /data
    ! ab_stopping && ( ota_temp_cleanup; weread_upgrade_cleanup ) </dev/null >>$LOG 2>&1 &
    # 第一次开机没来得及建的交换文件（memory.sh swapfile_on 推迟的）：微信读书出来 3 分钟后慢慢写
    ! ab_stopping && [ -f "$W/swapfile.defer" ] && ( sleep 180 </dev/null >/dev/null 2>&1; ab_stopping && exit 0; [ -s $W/pid ] || exit 0
        exec >>$LOG 2>&1; swapfile_late ) </dev/null >/dev/null 2>&1 &
    # 启动镜像不压缩的副本（squashfs.sh）：开机 3 分钟后、低优先级做一次（已有就立刻返回）
    ! ab_stopping && type sqsh_hot_prepare >/dev/null 2>&1 && ( sleep 180; ab_stopping && exit 0; read -r hp_me _ < /proc/self/stat; renice 19 "$hp_me" >/dev/null 2>&1; sqsh_hot_prepare; ab_stopping || sqsh_hotlib_prepare ) </dev/null >>$LOG 2>&1 &
}

# 微信读书自己下载的升级安装包（#167：升级提示一来就下载几十 MB，存储本来就小）：开机后删掉它目录和“下载”里名字带
# weread / upgrade / update 的大 .apk（> 5 MB、10 分钟以前的，正在下的不动）。只删安装包，书和数据一律不碰
weread_upgrade_cleanup() {
    [ -n "${SYS:-}" ] && [ -d "$SYS/data" ] || return 0
    wuc_n=0
    for wuc_d in "$SYS/data/data/com.tencent.weread.eink" "$SYS/data/data/com.tencent.weread" "$SYS/data/media/0/Android/data/com.tencent.weread.eink" "$SYS/data/media/0/Android/data/com.tencent.weread" "$SYS/data/media/0/Download"; do
        [ -d "$wuc_d" ] || continue
        for wuc_f in $(find "$wuc_d" -maxdepth 6 -type f \( -iname "*weread*.apk" -o -iname "*upgrade*.apk" -o -iname "*update*.apk" \) -size +5120k -mmin +10 2>/dev/null); do
            rm -f "$wuc_f" 2>/dev/null && wuc_n=$((wuc_n + 1))
        done
    done
    [ "$wuc_n" -gt 0 ] && t "weread: removed $wuc_n downloaded upgrade package(s)"
    return 0
}
ota_temp_cleanup() {
    [ -n "${SYS:-}" ] && [ -d "$SYS/data" ] && {
        # 只删 30 分钟以前的：Android 起来以后跑，正在装的应用（PackageManager 的 vmdl*.tmp、宿主放的 *.apk）不能删，
        # 以前一律删，开机后几分钟内装的应用会 "Failed rename" 装不上（KT3 模拟器 2026-12-10：微信读书 dexopt 到一半目录没了）
        find "$SYS/data/app" -maxdepth 1 -name "vmdl*.tmp" -mmin +30 -exec rm -rf {} \; 2>/dev/null || true
        find "$SYS/data/local/tmp" -maxdepth 1 \( -name "*.apk" -o -name "*.tar.gz" \) -mmin +30 -exec rm -f {} \; 2>/dev/null || true
    }
    [ -n "${VD:-}" ] && {
        rm -f "$VD/state"/ota-*.tar.gz 2>/dev/null || true
        [ -d "$VD/tmp" ] && rm -rf "$VD/tmp"/* 2>/dev/null || true
    }
    return 0
}

# 小内存机型（< 700 MB：PW5 / KT5 / KT6 / 老机型）：ActivityManager 按“内存 + 屏幕尺寸”给 lmkd 选杀进程的门槛，
# Kindle 的大屏让它选了大屏手机那一档：文件缓存低于 72 MB 就连前台应用也杀。512 MB 的 Kindle 上微信读书（墨水屏版）
# 每 12 秒被杀一次、无限重启（KT5 模拟器实测）。开机后用 vdlmk 把门槛降下来（单位：页 = 4 KB）：
# 前台 8 MB、可见 12 MB、可感知 16 MB、备份 20 MB、缓存 24–32 MB。1 GB 机型的门槛见 memkeep.sh（LMK_MINFREE）。
lmk_tune() {
    lmk_kernel_tune 2>/dev/null || true
    if type lmk_send >/dev/null 2>&1; then lmk_send; return 0; fi
    mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    [ -n "$mt" ] && [ "$mt" -lt 700000 ] || return 0
    [ -x "$VD/bin/vdlmk" ] || { t "lmk: vdlmk missing"; return 0; }
    s=/proc/$P/root/dev/socket/lmkd
    i=0; while [ ! -S "$s" ] && [ $i -lt 30 ]; do sleep 1; i=$((i + 1)); done
    if [ -S "$s" ]; then
        "$VD/bin/vdlmk" "$s" 2048:0 3072:100 4096:200 8192:300 14336:900 16384:906 >>$LOG 2>&1 \
            && t "lmk: lmkd thresholds set" || t "lmk: vdlmk failed"
    else
        t "lmk: lmkd socket missing, kernel minfree only"
    fi
}
