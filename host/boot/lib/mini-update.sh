# SPDX-License-Identifier: GPL-3.0-or-later
# One-click online updater for VeraDroid Mini.
# Triggered via `mini-update` command from MiniPanelActivity (cmd.sh).
# Downloads manifest from https://veradroid.wenjin.jp/static/mini-latest.json,
# verifies SHA256 of boot bundle + MiniStub.apk, and atomically updates:
#   - $VD/boot/ (preserving mini-config.conf)
#   - $VD/models/ (if included in boot bundle)
#   - $SYS/rootfs/system/priv-app/MiniStub/MiniStub.apk (chmod 644)
#   - /mnt/us/documents/VeraDroid-Mini.sh, VeraDroid-Mini-Update.sh (chmod 755)
#   - $VD/build
# NEVER touches $SYS/data (preserves WeRead login, books, and settings 100%).
#
# Writes result to $X/ctl/mini-update.result as:
#   OK|uptodate|<build>
#   OK|updated|<build>
#   ERR|<short-reason>

MINI_UPDATE_MANIFEST_URL="https://veradroid.wenjin.jp/static/mini-latest.json"

mini_update_write_res() {
    [ -n "${MU_QUIET:-}" ] && return 0     # 开机后台同步 AOT（weread_aot_autosync）不动面板上的“检查更新”结果
    [ -n "${X:-}" ] && [ -d "$X/ctl" ] || return 0
    _mu_rtmp="$X/ctl/mini-update.result.tmp.$$"
    printf '%s\n' "$1" > "$_mu_rtmp" 2>/dev/null \
        && chmod 644 "$_mu_rtmp" 2>/dev/null \
        && mv -f "$_mu_rtmp" "$X/ctl/mini-update.result" 2>/dev/null \
        || rm -f "$_mu_rtmp" 2>/dev/null
}

_mu_json_get() {
    sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$2" 2>/dev/null | head -n 1
}

# 数字字段（清单里 "boot_size": 5395582 不带引号；带引号的也认）。_mu_json_get 只认带引号的值，boot_size 一直取成空，
# 下载进度从来没显示过百分比，只有“已下载 N MB”（走查 12-24）
_mu_json_num() {
    sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\{0,1\}\([0-9][0-9]*\)\"\{0,1\}.*/\1/p" "$2" 2>/dev/null | head -n 1
}

_mu_sha256() {
    sha256sum "$1" 2>/dev/null | awk '{print tolower($1); exit}'
}

# 装着的 base.apk / boot.art：按 大小:时间:inode 缓存（common.sh vd_sha256c）；下载的临时文件照旧现算
_mu_sha256c() { if type vd_sha256c >/dev/null 2>&1; then vd_sha256c "$1"; else _mu_sha256 "$1"; fi; }

_mu_valid_sha256() {
    case "$1" in
        ''|*[!0-9a-fA-F]*) return 1 ;;
    esac
    [ "${#1}" -eq 64 ]
}

# 安装包里全部 dex（classes*.dex，按文件名排序）连起来的 sha256。同一个版本从不同渠道下载，安装包只差渠道标记，整个文件的 sha256
# 不同、程序是一样的：2.1.2 有三台机器因此认不出、一直自己编（单核 10 分钟编不完）。编好的代码只跟 dex 有关，ART 装载时还会再核对 dex 的校验。
# 67 MB 的 dex 在 PW5 模拟器上要 15 秒，按安装包的 sha256 记在 $SYS/data/.weread-dex.sha，一个安装包只算一次。
_mu_dex_sha() { # base.apk 它的sha256
    _mdx_c="$SYS/data/.weread-dex.sha"; _mdx_a=; _mdx_d=
    [ -r "$_mdx_c" ] && read -r _mdx_a _mdx_d < "$_mdx_c" 2>/dev/null
    if [ "$_mdx_a" = "$2" ] && _mu_valid_sha256 "$_mdx_d"; then echo "$_mdx_d"; return 0; fi
    _mdx_n=$(unzip -l "$1" 'classes*.dex' 2>/dev/null | awk '{print $NF}' | grep '^classes[0-9]*\.dex$' | LC_ALL=C sort)
    [ -n "$_mdx_n" ] || return 1
    rm -f "$_mdx_c.bad"
    _mdx_d=$(for _mdx_f in $_mdx_n; do unzip -p "$1" "$_mdx_f" 2>/dev/null || : > "$_mdx_c.bad"; done | sha256sum 2>/dev/null | cut -d' ' -f1)
    [ -f "$_mdx_c.bad" ] && { rm -f "$_mdx_c.bad"; return 1; }      # 没读全：这次不算，也不记
    _mu_valid_sha256 "$_mdx_d" || return 1
    echo "$2 $_mdx_d" > "$_mdx_c" 2>/dev/null
    echo "$_mdx_d"
}

_mu_valid_url() {
    case "$1" in
        https://veradroid.wenjin.jp/*|https://dl.wenjin.jp/*)
            case "$1" in
                *[!A-Za-z0-9._:/?%=-]*) return 1 ;;
                *) return 0 ;;
            esac ;;
        *) return 1 ;;
    esac
}

# curl 的退出码说成一句人话（面板上的失败提示用；和完整版联网入口的 vd_dl_why 同一套说法）
_mu_curl_why() {
    case "$1" in
        6) echo "解析不了域名，curl 6" ;;
        7) echo "连不上服务器，curl 7" ;;
        28) echo "超时，网络太慢或没有响应，curl 28" ;;
        35|51|58|60|77) echo "安全连接握手失败，curl $1" ;;
        22) echo "服务器返回错误，curl 22" ;;
        18|56) echo "下载中途断了，curl $1" ;;
        ''|0) echo "没有下到内容" ;;
        *) echo "curl $1" ;;
    esac
}

_mu_fetch_one() { # url out max_time max_tries
    _mfo_url=$1
    _mfo_out=$2
    _mfo_mt=${3:-60}
    _mfo_max=${4:-4}
    _mfo_part="${_mfo_out}.part"
    _mfo_cont=""
    [ "$_mfo_mt" -gt 120 ] 2>/dev/null && _mfo_cont="-C -"
    # 取清单这种小文件（单次上限不超过 30 秒）不再让 curl 自己重试：外面这层已经在重试了，叠起来一次“尝试”最长 1 分半，
    # 镜像 2 次 + 主站 4 次要 9 分钟，面板上一直只有“正在连接更新服务器...”（#598，KPW4）。大文件照旧。
    _mfo_rt="--retry 2 --retry-delay 2"
    [ "$_mfo_mt" -le 30 ] 2>/dev/null && _mfo_rt=
    if command -v curl >/dev/null 2>&1; then
        _mfo_try=0
        while [ "$_mfo_try" -lt "$_mfo_max" ]; do
            _mfo_try=$((_mfo_try + 1))
            _mfo_rc=0
            [ -n "$_mfo_cont" ] || rm -f "$_mfo_part" 2>/dev/null || true
            # 面板上的提示跟着走：哪条线路、第几次（只有调用方给了 _MU_NOTE 才写）
            [ -n "${_MU_NOTE:-}" ] && mini_update_write_res "RUN|${_MU_NOTE}（${_MU_LINE:-}第 $_mfo_try/$_mfo_max 次）"
            curl -4 --http1.1 $_mu_co $_mu_insec -fsSL $_mfo_cont \
                --speed-time 20 --speed-limit 2048 \
                --connect-timeout 10 --max-time "$_mfo_mt" \
                $_mfo_rt \
                "$_mfo_url" -o "$_mfo_part" >/dev/null 2>&1 || _mfo_rc=$?
            _MU_LAST_RC=$_mfo_rc
            if [ "$_mfo_rc" = 0 ] && [ -s "$_mfo_part" ]; then
                mv -f "$_mfo_part" "$_mfo_out" 2>/dev/null && return 0
                rm -f "$_mfo_part" "$_mfo_out" 2>/dev/null || true
                return 1
            fi
            type t >/dev/null 2>&1 && t "mini-update: fetch try $_mfo_try/$_mfo_max failed (rc=$_mfo_rc) $_mfo_url"
            case "$_mfo_rc" in
                35|51|58|60|77)
                    if [ -z "$_mu_insec" ]; then
                        _mu_insec="-k"
                        _mfo_try=$((_mfo_try - 1))
                        continue
                    fi
                    ;;
                33)
                    rm -f "$_mfo_part" 2>/dev/null || true
                    sleep 1
                    continue
                    ;;
                22)
                    if [ -n "$_mfo_cont" ] && [ -s "$_mfo_part" ]; then
                        rm -f "$_mfo_part" 2>/dev/null || true
                        sleep 1
                        continue
                    fi
                    rm -f "$_mfo_part" 2>/dev/null || true
                    return 1
                    ;;
                7|18|28|52|55|56)
                    ;;
                *)
                    rm -f "$_mfo_part" 2>/dev/null || true
                    ;;
            esac
            [ "$_mfo_try" -lt "$_mfo_max" ] && sleep 2
        done
        rm -f "$_mfo_part" 2>/dev/null || true
        return 1
    elif command -v wget >/dev/null 2>&1; then
        if wget -q -T "$_mfo_mt" -O "$_mfo_out" "$_mfo_url" >/dev/null 2>&1 && [ -s "$_mfo_out" ]; then
            return 0
        fi
        rm -f "$_mfo_out" 2>/dev/null || true
        if wget --no-check-certificate -q -T "$_mfo_mt" -O "$_mfo_out" "$_mfo_url" >/dev/null 2>&1 && [ -s "$_mfo_out" ]; then
            return 0
        fi
        rm -f "$_mfo_out" 2>/dev/null || true
        return 1
    fi
    return 1
}

# MiniStub.apk 该放哪个目录；找不到时什么都不输出。只读镜像（system.sqsh，可能在 $SYS 也可能在 $VD，同 sqsh_find_image）
# 模式放 $SYS/apks，启动时绑到镜像上；安卓没在运行时镜像没挂，按“系统盘已挂上 + 有镜像文件”判断
_mu_ministub_dir() {
    if [ -f "${W:-/dev/shm/veradroid-mini}/sqsh.mounted" ] || grep -q " $SYS/rootfs/system squashfs " /proc/mounts 2>/dev/null; then
        echo "$SYS/apks"
    elif [ -d "$SYS/rootfs/system/priv-app" ]; then
        echo "$SYS/rootfs/system/priv-app/MiniStub"
    elif [ -d "$SYS/system/priv-app" ]; then
        echo "$SYS/system/priv-app/MiniStub"
    elif { [ -f "$SYS/system.sqsh" ] || [ -f "$VD/system.sqsh" ]; } && { [ -d "$SYS/data" ] || [ -d "$SYS/rootfs" ]; }; then
        echo "$SYS/apks"
    fi
}

_mu_fetch() { # url out max_time — tries dl.wenjin.jp mirror first, immediately fails over to veradroid.wenjin.jp on 404/error
    _mf_url=$1
    _mf_out=$2
    _mf_mt=${3:-60}
    rm -f "$_mf_out" "${_mf_out}.part" 2>/dev/null || true
    case "$_mf_url" in
        https://veradroid.wenjin.jp/*)
            _mf_mir="https://dl.wenjin.jp/${_mf_url#https://veradroid.wenjin.jp/}"
            # 这一次更新里镜像已经不通、主线路通过（_MU_MIR_BAD）：后面的文件直接先走主线路，不再每个文件都先等镜像超时
            # （走查 12-24：镜像连不上时，启动包和面板应用各白等约 70 秒，屏幕上还没有任何变化）
            if [ "${_MU_MIR_BAD:-0}" = 1 ]; then
                _MU_LINE="主线路，"; _mu_fetch_one "$_mf_url" "$_mf_out" "$_mf_mt" 4 && { _MU_LINE=; return 0; }
                rm -f "${_mf_out}.part" "$_mf_out" 2>/dev/null || true
                _MU_LINE="镜像线路，"; _mu_fetch_one "$_mf_mir" "$_mf_out" "$_mf_mt" 2 && { _MU_LINE=; return 0; }
                _MU_LINE=
            else
                _MU_LINE="镜像线路，"; _mu_fetch_one "$_mf_mir" "$_mf_out" "$_mf_mt" 2 && { _MU_LINE=; return 0; }
                rm -f "${_mf_out}.part" "$_mf_out" 2>/dev/null || true
                _MU_LINE="主线路，"; _mu_fetch_one "$_mf_url" "$_mf_out" "$_mf_mt" 4 && { _MU_LINE=; _MU_MIR_BAD=1; return 0; }
                _MU_LINE=
            fi
            ;;
        https://dl.wenjin.jp/*)
            _mf_orig="https://veradroid.wenjin.jp/${_mf_url#https://dl.wenjin.jp/}"
            _mu_fetch_one "$_mf_url" "$_mf_out" "$_mf_mt" 2 && return 0
            rm -f "${_mf_out}.part" "$_mf_out" 2>/dev/null || true
            _mu_fetch_one "$_mf_orig" "$_mf_out" "$_mf_mt" 4 && return 0
            ;;
        *)
            _mu_fetch_one "$_mf_url" "$_mf_out" "$_mf_mt" 4 && return 0
            ;;
    esac
    rm -f "${_mf_out}.part" "$_mf_out" 2>/dev/null || true
    return 1
}

# Optional SHA256-verified system.sqsh OTA delivery: downloads atomically to $SYS/system.sqsh.new
# (via dl.wenjin.jp mirror-first with -C - resume) and swaps on next boot in squashfs.sh before sqsh_mount.
mini_update_sync_sqsh() { # manifest_path
    _ms_man=$1
    [ -r "$_ms_man" ] || return 0
    [ -f "$SYS/system.sqsh" ] || return 0
    command -v sha256sum >/dev/null 2>&1 || return 0
    case "$(uname -r)" in
        3.*|4.1.*) _ms_fam=legacy ;;
        4.9.*)     _ms_fam=k49 ;;
        5.*)       _ms_fam=pw6 ;;
        *)         _ms_fam=k49 ;;
    esac
    _ms_url=$(_mu_json_get "sqsh_${_ms_fam}_url" "$_ms_man")
    _ms_sha=$(_mu_json_get "sqsh_${_ms_fam}_sha256" "$_ms_man" | tr 'A-Z' 'a-z')
    _mu_valid_url "$_ms_url" && _mu_valid_sha256 "$_ms_sha" || return 0

    _ms_cur=$(head -n 1 "$SYS/.sqsh.sha256" 2>/dev/null | tr -cd '0-9a-fA-F' | tr 'A-Z' 'a-z')
    if [ -z "$_ms_cur" ]; then
        _ms_cur=$(_mu_sha256 "$SYS/system.sqsh")
        [ -n "$_ms_cur" ] && printf '%s\n' "$_ms_cur" > "$SYS/.sqsh.sha256" 2>/dev/null || true
    fi
    [ "$_ms_cur" = "$_ms_sha" ] && return 0
    if [ -s "$SYS/system.sqsh.new" ] && [ "$(head -n 1 "$SYS/system.sqsh.new.sha256" 2>/dev/null | tr -cd '0-9a-fA-F' | tr 'A-Z' 'a-z')" = "$_ms_sha" ]; then
        return 0
    fi

    _ms_free_kb=$(df -k "$SYS" 2>/dev/null | awk 'NR>1{a=$4} END{print a+0}')
    if [ "${_ms_free_kb:-0}" -lt 122880 ] 2>/dev/null; then
        type t >/dev/null 2>&1 && t "mini-update: skip system.sqsh OTA (low space: ${_ms_free_kb}KB < 122880KB)"
        return 0
    fi

    mini_update_write_res "RUN|正在下载系统镜像优化包 (system.sqsh)..."
    _ms_dst="$SYS/system.sqsh.new"
    rm -f "$_ms_dst" "${_ms_dst}.sha256" 2>/dev/null || true
    if ! _mu_fetch "$_ms_url" "$_ms_dst" 600; then
        rm -f "$_ms_dst" "${_ms_dst}.part" 2>/dev/null || true
        type t >/dev/null 2>&1 && t "mini-update: system.sqsh OTA fetch skipped (network)"
        return 0
    fi
    _ms_got=$(_mu_sha256 "$_ms_dst")
    if [ "$_ms_got" != "$_ms_sha" ]; then
        rm -f "$_ms_dst" "${_ms_dst}.part" 2>/dev/null || true
        type t >/dev/null 2>&1 && t "mini-update: system.sqsh sha256 mismatch (got=$_ms_got want=$_ms_sha)"
        return 0
    fi
    printf '%s\n' "$_ms_sha" > "${_ms_dst}.sha256" 2>/dev/null || true
    [ -n "${W:-}" ] && [ -d "$W" ] && touch "$W/update.pending" 2>/dev/null || true
    type t >/dev/null 2>&1 && t "mini-update: staged verified system.sqsh.new ($_ms_fam, ${_ms_sha%????????????????????????????????????????????????????????}) for next boot"
    return 0
}

# Optional one-time SHA256-verified offline WeRead AOT (base.odex + base.art) OTA delivery.
# Runs non-fatally: skips in 0ms if already seeded, if WeRead APK/boot.art SHA256 doesn't match,
# or if free space is tight. Never fails the main system update.
# 每个跳过原因都记一行（以前全是静默 return：现场日志里一条 AOT 记录都没有，查不出 2.1.2 为什么从没装上）
_ma_skip() { _ma_why=$1; type t >/dev/null 2>&1 && t "weread-aot-sync: $1"; return 0; }
mini_update_sync_aot() { # manifest_path tmp_dir
    _ma_man=$1
    _ma_tmp=$2
    _ma_done=; _ma_why=
    [ -r "$_ma_man" ] || { _ma_skip "no manifest"; return 0; }
    command -v sha256sum >/dev/null 2>&1 || { _ma_skip "no sha256sum"; return 0; }
    _ma_boot="${R:-$SYS/rootfs}/system/framework/arm/boot.art"
    [ -r "$_ma_boot" ] || { _ma_skip "boot.art not readable ($_ma_boot)"; return 0; }

    _ma_app=""
    if type app_dir >/dev/null 2>&1; then
        _ma_ad=$(app_dir com.tencent.weread.eink 2>/dev/null || true)
        [ -n "$_ma_ad" ] && [ -f "$SYS/data/app/$_ma_ad/base.apk" ] && _ma_app="$SYS/data/app/$_ma_ad"
    fi
    if [ -z "$_ma_app" ]; then
        for _ma_c in "$SYS/data/app/com.tencent.weread.eink"-*; do
            [ -f "$_ma_c/base.apk" ] && { _ma_app=$_ma_c; break; }
        done
    fi
    [ -n "$_ma_app" ] || { _ma_skip "WeRead not installed"; return 0; }
    # Offline AOT base.odex encodes --dex-location=/data/app/<pkg>-1/base.apk; skip non-1 install dirs
    # 重装 / 升级后会落在 -2：云端另有按 -2 路径编的一套（清单 key 带 _d2），没有就跳过
    case "$_ma_app" in
        *-1) _ma_sfx= ;;
        *-2) _ma_sfx=_d2 ;;
        *) _ma_skip "install dir ${_ma_app##*/} is neither -1 nor -2 (left to the local compile)"; return 0 ;;
    esac

    _ma_oat="$_ma_app/oat/arm"
    _ma_cur_sz=0
    [ -f "$_ma_oat/base.odex" ] && _ma_cur_sz=$(stat -Lc %s "$_ma_oat/base.odex" 2>/dev/null || wc -c < "$_ma_oat/base.odex" 2>/dev/null | tr -d ' ')
    _ma_cur_flt=""
    [ -f "$_ma_oat/base.odex" ] && _ma_cur_flt=$(dd if="$_ma_oat/base.odex" bs=4096 count=4 2>/dev/null | tr '\0' '\n' 2>/dev/null | sed -n '/^compiler-filter$/{n;p;q;}')
    # 已经是全量编译（speed / everything，>= 30 MiB）：跳过。speed-profile / space 带 app image 的：清单里有全量包（aotfull_*）就升级，
    # 没有才跳过（0.4.57：单核 1 GHz 替身上 1.9.7 冷启动 speed-profile 47 s 到 100 s 以上，全量 17-22 s；speed-profile 的热点记录只有 2.7 KB）
    _ma_have_sp=
    case "$_ma_cur_flt" in
        speed|everything)
            if [ "${_ma_cur_sz:-0}" -ge 31457280 ] 2>/dev/null; then _ma_why=compiled; return 0; fi ;;
        speed-profile|space)
            if [ "${_ma_cur_sz:-0}" -ge 31457280 ] 2>/dev/null && [ -s "$_ma_oat/base.art" ]; then _ma_have_sp=1; fi ;;
    esac

    _ma_apk_sha=$(_mu_sha256c "$_ma_app/base.apk")
    [ -n "$_ma_apk_sha" ] || { _ma_skip "base.apk unreadable"; return 0; }
    _ma_tag=""; _ma_dex=
    for _ma_t in 197 212; do
        _ma_msha=$(_mu_json_get "aot_${_ma_t}_apk_sha256" "$_ma_man" | tr 'A-Z' 'a-z')
        if [ -n "$_ma_msha" ] && [ "$_ma_msha" = "$_ma_apk_sha" ]; then
            _ma_tag=$_ma_t
            break
        fi
    done
    # 整个文件对不上：再比程序内容（_mu_dex_sha），一样就当成清单里那个版本，后面按它的 sha256 核对包
    if [ -z "$_ma_tag" ] && grep -q '"aot_[0-9]*_dex_sha256"' "$_ma_man" 2>/dev/null; then
        _ma_dex=$(_mu_dex_sha "$_ma_app/base.apk" "$_ma_apk_sha")
        for _ma_t in 197 212; do
            [ -n "$_ma_dex" ] && [ "$(_mu_json_get "aot_${_ma_t}_dex_sha256" "$_ma_man" | tr 'A-Z' 'a-z')" = "$_ma_dex" ] || continue
            _ma_msha=$(_mu_json_get "aot_${_ma_t}_apk_sha256" "$_ma_man" | tr 'A-Z' 'a-z')
            _mu_valid_sha256 "$_ma_msha" || continue
            type t >/dev/null 2>&1 && t "mini-update: base.apk ${_ma_apk_sha%${_ma_apk_sha#????????}} has the same dex as build $_ma_t, using its AOT"
            _ma_tag=$_ma_t; _ma_apk_sha=$_ma_msha; break
        done
    fi
    [ -n "$_ma_tag" ] || { _ma_skip "base.apk ${_ma_apk_sha%${_ma_apk_sha#????????}} is not a build we have AOT for${_ma_dex:+, dex ${_ma_dex%${_ma_dex#????????}}} (left to the local compile)"; return 0; }

    case "$(uname -r)" in
        3.*|4.1.*) _ma_fam=legacy ;;
        4.9.*)     _ma_fam=k49 ;;
        5.*)       _ma_fam=pw6 ;;
        *)         _ma_fam=k49 ;;
    esac
    # 全量包（aotfull_*：只有 base.odex + meta.txt，不带 app image）优先；旧客户端只认 aot_*，那一组保持 speed-profile 不变
    _ma_url=$(_mu_json_get "aotfull_${_ma_tag}_${_ma_fam}${_ma_sfx}_url" "$_ma_man")
    _ma_sha=$(_mu_json_get "aotfull_${_ma_tag}_${_ma_fam}${_ma_sfx}_sha256" "$_ma_man" | tr 'A-Z' 'a-z')
    _ma_full=1
    if ! { _mu_valid_url "$_ma_url" && _mu_valid_sha256 "$_ma_sha"; }; then
        _ma_full=
        [ -n "$_ma_have_sp" ] && { _ma_why=compiled; return 0; }
        _ma_url=$(_mu_json_get "aot_${_ma_tag}_${_ma_fam}${_ma_sfx}_url" "$_ma_man")
        _ma_sha=$(_mu_json_get "aot_${_ma_tag}_${_ma_fam}${_ma_sfx}_sha256" "$_ma_man" | tr 'A-Z' 'a-z')
    fi
    _mu_valid_url "$_ma_url" && _mu_valid_sha256 "$_ma_sha" || { _ma_skip "manifest has no aot_${_ma_tag}_${_ma_fam}${_ma_sfx} (install dir ${_ma_app##*/})"; return 0; }

    # Require enough free space on $SYS/data before downloading（全量包：下载约 25 MB + 解出 74 MB odex）
    _ma_need_kb=65536
    [ -n "$_ma_full" ] && _ma_need_kb=143360
    [ "$_ma_tag" = "212" ] && _ma_need_kb=204800
    _ma_free_kb=$(df -k "$SYS/data" 2>/dev/null | awk 'NR>1{a=$4} END{print a+0}')
    if [ "${_ma_free_kb:-0}" -lt "$_ma_need_kb" ] 2>/dev/null; then
        _ma_skip "skip AOT $_ma_tag/$_ma_fam (low space: ${_ma_free_kb}KB < ${_ma_need_kb}KB)"
        return 0
    fi

    mini_update_write_res "RUN|正在下载微信读书加速包 (AOT)..."
    _ma_tgz="$_ma_tmp/weread-aot-${_ma_tag}-${_ma_fam}.tar.gz"
    if ! _mu_fetch "$_ma_url" "$_ma_tgz" 240; then
        _ma_skip "AOT fetch failed (network or no room in $_ma_tmp)"; _ma_why=network
        return 0
    fi
    _ma_got=$(_mu_sha256 "$_ma_tgz")
    if [ "$_ma_got" != "$_ma_sha" ]; then
        rm -f "$_ma_tgz" 2>/dev/null || true
        type t >/dev/null 2>&1 && t "mini-update: AOT sha256 mismatch (got=$_ma_got want=$_ma_sha)"
        return 0
    fi

    _ma_ext="$_ma_tmp/aot-ext"
    rm -rf "$_ma_ext" 2>/dev/null || true
    mkdir -p "$_ma_ext" 2>/dev/null || return 0
    if ! tar -xzf "$_ma_tgz" -C "$_ma_ext" meta.txt 2>/dev/null || [ ! -r "$_ma_ext/meta.txt" ]; then
        rm -rf "$_ma_ext" "$_ma_tgz" 2>/dev/null || true
        return 0
    fi
    _ma_want_boot=""; _ma_want_apk=""
    while IFS='=' read -r _ma_k _ma_v || [ -n "$_ma_k" ]; do
        case "$_ma_k" in
            boot_art_sha256) _ma_want_boot=$(printf '%s' "$_ma_v" | tr -cd '0-9a-fA-F' | tr 'A-Z' 'a-z') ;;
            apk_sha256)      _ma_want_apk=$(printf '%s' "$_ma_v" | tr -cd '0-9a-fA-F' | tr 'A-Z' 'a-z') ;;
        esac
    done < "$_ma_ext/meta.txt"
    _ma_boot_sha=$(_mu_sha256c "$_ma_boot")
    if [ "$_ma_want_boot" != "$_ma_boot_sha" ] || [ "$_ma_want_apk" != "$_ma_apk_sha" ]; then
        rm -rf "$_ma_ext" "$_ma_tgz" 2>/dev/null || true
        _ma_skip "skip AOT $_ma_tag/$_ma_fam (boot.art or apk sha mismatch)"
        return 0
    fi

    mini_update_write_res "RUN|正在写入微信读书加速包..."
    # 正在跑的本地 dex2oat（compile.sh）先停掉，免得它晚一步写完、把装好的 AOT 又盖回 verify-at-runtime
    type compile_preempt_pkg >/dev/null 2>&1 && compile_preempt_pkg com.tencent.weread.eink >/dev/null 2>&1 || true
    mkdir -p "$_ma_oat" 2>/dev/null || { rm -rf "$_ma_ext" "$_ma_tgz" 2>/dev/null || true; return 0; }
    chmod 755 "$_ma_app/oat" "$_ma_oat" 2>/dev/null || true
    chown 1000:1000 "$_ma_app/oat" "$_ma_oat" 2>/dev/null || true
    _ma_ok=
    if [ -n "$_ma_full" ]; then
        # 全量包没有 app image：旧的 base.art 是配 speed-profile 那份 odex 的，先删掉再换 odex
        if tar -xOzf "$_ma_tgz" base.odex > "$_ma_oat/base.odex.tmp.$$" 2>/dev/null \
            && [ -s "$_ma_oat/base.odex.tmp.$$" ] \
            && chmod 644 "$_ma_oat/base.odex.tmp.$$" 2>/dev/null \
            && { chown 1000:1000 "$_ma_oat/base.odex.tmp.$$" 2>/dev/null || true; } \
            && rm -f "$_ma_oat/base.art" 2>/dev/null \
            && mv -f "$_ma_oat/base.odex.tmp.$$" "$_ma_oat/base.odex" 2>/dev/null; then _ma_ok=1; fi
    elif tar -xOzf "$_ma_tgz" base.odex > "$_ma_oat/base.odex.tmp.$$" 2>/dev/null \
        && tar -xOzf "$_ma_tgz" base.art > "$_ma_oat/base.art.tmp.$$" 2>/dev/null \
        && [ -s "$_ma_oat/base.odex.tmp.$$" ] && [ -s "$_ma_oat/base.art.tmp.$$" ] \
        && chmod 644 "$_ma_oat/base.odex.tmp.$$" "$_ma_oat/base.art.tmp.$$" 2>/dev/null \
        && { chown 1000:1000 "$_ma_oat/base.odex.tmp.$$" "$_ma_oat/base.art.tmp.$$" 2>/dev/null || true; } \
        && mv -f "$_ma_oat/base.odex.tmp.$$" "$_ma_oat/base.odex" 2>/dev/null \
        && mv -f "$_ma_oat/base.art.tmp.$$" "$_ma_oat/base.art" 2>/dev/null; then _ma_ok=1
    fi
    if [ -n "$_ma_ok" ]; then
        [ -n "${W:-}" ] && {
            [ -f "$W/compile.queue" ] && sed -i "/^com\.tencent\.weread\.eink\( \|\$\)/d" "$W/compile.queue" 2>/dev/null || true
            rm -f "$W/compile.nocode.com.tencent.weread.eink" 2>/dev/null || true
        }
        _ma_done=1
        type t >/dev/null 2>&1 && t "mini-update: installed OTA AOT $_ma_tag/$_ma_fam${_ma_full:+ (full speed)} into $_ma_oat"
    else
        rm -f "$_ma_oat/base.odex.tmp.$$" "$_ma_oat/base.art.tmp.$$" 2>/dev/null || true
        type t >/dev/null 2>&1 && t "mini-update: failed to install OTA AOT $_ma_tag/$_ma_fam (cleaned)"
    fi
    rm -rf "$_ma_ext" "$_ma_tgz" 2>/dev/null || true
    return 0
}

# 开机后自动装微信读书的云端 AOT。以前只有用户在面板里手动“检查更新”才会装（自动更新 auto-update.sh 只看 bootstrap-mini.json），
# 4.1 内核的 2.1.2 用户几乎没人装上：微信读书一直解释执行，冷启动主线程卡 >10 秒，TIME_TICK 判 ANR、hide_error_dialogs 下直接被杀。
# 下载放 Kindle 的存储（/mnt/base-us），不放 /tmp（tmpfs 太小，2.1.2 的包 60 MB）。成功 / 确定装不了（版本不对、目录不对）都记下，
# 6 小时内不再试；只有网络失败下次开机还会试。低优先级、单独一把锁，和手动“检查更新”互不干扰。
weread_aot_autosync() {
    _was_st="$SYS/data/.weread-aot-sync.ts"
    _was_now=$(date +%s 2>/dev/null || echo 0)
    _was_prev=$(cat "$_was_st" 2>/dev/null | tr -cd '0-9')
    if [ -n "$_was_prev" ] && [ "$_was_now" -gt "$_was_prev" ] 2>/dev/null && [ $((_was_now - _was_prev)) -lt 21600 ]; then return 0; fi
    _was_lock=/tmp/weread-aot-sync.lock
    mkdir "$_was_lock" 2>/dev/null || return 0
    [ -d /tmp/mini-upd.lock ] && { rm -rf "$_was_lock"; return 0; }   # 手动更新正在跑，它自己会同步 AOT
    # 自己的目录：$VD/tmp/* 会被 ota_temp_cleanup（afterboot）和自动更新整个清掉，下到一半目录没了 curl 报 23（模拟器实测）
    _was_tmp=/mnt/base-us/veradroid-mini/aot-dl/weread-aot.$$
    rm -rf /mnt/base-us/veradroid-mini/aot-dl 2>/dev/null
    mkdir -p "$_was_tmp" 2>/dev/null || { rm -rf "$_was_lock"; return 0; }
    _mu_co=""; _mu_insec=""; _was_net=
    if _mu_fetch "$MINI_UPDATE_MANIFEST_URL" "$_was_tmp/mini-latest.json" 30; then
        MU_QUIET=1 mini_update_sync_aot "$_was_tmp/mini-latest.json" "$_was_tmp"
        if [ "$_ma_why" = network ]; then _was_net=1; else echo "$_was_now" > "$_was_st" 2>/dev/null; fi
    else
        _was_net=1
    fi
    # 网络不通（刚开机 Wi-Fi 还没连上很常见）：10 分钟后本次开机里再试，最多 3 次（weread_aot_autosync_tick 看 $W/weread.aot.sync.retry）
    if [ -n "$_was_net" ]; then
        _was_n=$(cut -d' ' -f2 "$W/weread.aot.sync.retry" 2>/dev/null | tr -cd '0-9'); _was_n=$(( ${_was_n:-0} + 1 ))
        if [ "$_was_n" -lt 3 ]; then
            echo "$(( $(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0) + 600 )) $_was_n" > "$W/weread.aot.sync.retry" 2>/dev/null
            rm -f "$W/weread.aot.sync.started" 2>/dev/null
            type t >/dev/null 2>&1 && t "weread-aot-sync: no network (${_ma_why:-manifest}), retry $_was_n/2 in 10 min"
        else
            type t >/dev/null 2>&1 && t "weread-aot-sync: no network after 3 tries, next boot"
        fi
    fi
    rm -rf "$_was_tmp" "$_was_lock" 2>/dev/null
    return 0
}

# 提示页的“联网下载”（cmd: weread_fetch）：安装时没下成微信读书的机器，以前只能插电脑放安装包（#803）。
# 地址和 sha256 取自安装器同一份清单；核对过才放进 apks 文件夹，接着走“重新检测”那条路装。进度 / 原因写 ctl/weread.dl，一行：
#   RUN|<进度>   ERR|<原因>   （装上或交给安装后删掉）
WEREAD_FETCH_MANIFEST="https://veradroid.wenjin.jp/static/bootstrap-mini.json"
weread_fetch_say() {
    [ -d "$X/ctl" ] || return 0
    printf '%s\n' "$1" > "$X/ctl/weread.dl.tmp" 2>/dev/null && chmod 644 "$X/ctl/weread.dl.tmp" 2>/dev/null && mv -f "$X/ctl/weread.dl.tmp" "$X/ctl/weread.dl" 2>/dev/null
    return 0
}
weread_fetch() {
    _wf_o=; { read -r _wf_o < "$W/weread.dl.pid"; } 2>/dev/null
    [ -n "$_wf_o" ] && kill -0 "$_wf_o" 2>/dev/null && return 0        # 连点两下：已经在下了
    read -r _wf_me _ < /proc/self/stat; echo "$_wf_me" > "$W/weread.dl.pid"
    echo "$_wf_me" > "$W/installing"                                   # 息屏时不冻结（pkg_busy）
    _wf_b=${MINI_BASE:-/mnt/base-us}/veradroid-mini; _wf_d=$_wf_b/wr-dl
    rm -rf "$_wf_d" 2>/dev/null; mkdir -p "$_wf_d" "$_wf_b/apks" 2>/dev/null
    weread_fetch_say "RUN|正在连接下载服务器…"
    _wf_err=
    _wf_free=$(df -Pk "$_wf_b" 2>/dev/null | awk 'NR > 1 { print $(NF - 2); exit }')
    _mu_co=; _mu_insec=
    if [ -n "$_wf_free" ] && [ "$_wf_free" -lt 102400 ] 2>/dev/null; then _wf_err="Kindle 剩余空间只有 $((_wf_free / 1024)) MB，至少要 100 MB"
    elif ! _mu_fetch "$WEREAD_FETCH_MANIFEST" "$_wf_d/m.json" 30; then _wf_err="连不上下载服务器（$(_mu_curl_why "${_MU_LAST_RC:-}")），请先确认 Kindle 已连上 Wi-Fi"
    else
        _wf_u=$(_mu_json_get weread_url "$_wf_d/m.json"); _wf_s=$(_mu_json_get weread_sha256 "$_wf_d/m.json" | tr 'A-Z' 'a-z')
        if ! _mu_valid_url "$_wf_u" || ! _mu_valid_sha256 "$_wf_s"; then _wf_err="服务器上的下载信息不对，请稍后再试"
        else
            ( while [ -f "$_wf_d/m.json" ]; do
                _wf_n=$(cat "$_wf_d/w.apk.part" 2>/dev/null | wc -c)
                weread_fetch_say "RUN|已下载 $(( ${_wf_n:-0} / 1048576 )) MB，共约 37 MB"
                sleep 5
              done ) 3>&- &
            _wf_p=$!
            _wf_rc=0; _mu_fetch "$_wf_u" "$_wf_d/w.apk" 1200 || _wf_rc=1
            rm -f "$_wf_d/m.json"; kill "$_wf_p" 2>/dev/null; wait "$_wf_p" 2>/dev/null
            if [ "$_wf_rc" != 0 ]; then _wf_err="没有下载完（$(_mu_curl_why "${_MU_LAST_RC:-}")）"
            elif [ "$(_mu_sha256 "$_wf_d/w.apk")" != "$_wf_s" ]; then _wf_err="下载的文件不完整，请再试一次"
            elif ! mv -f "$_wf_d/w.apk" "$_wf_b/apks/weread.apk"; then _wf_err="写不进 Kindle 的存储"
            fi
        fi
    fi
    rm -rf "$_wf_d" 2>/dev/null
    if [ -n "$_wf_err" ]; then
        t "weread_fetch: failed: $_wf_err"; weread_fetch_say "ERR|$_wf_err"
        rm -f "$W/installing" "$W/weread.dl.pid"; return 1
    fi
    t "weread_fetch: downloaded and verified, installing"
    mini_installing_flag_set                                          # 页面直接转成“正在安装”，中间不闪回“未检测到”
    rm -f "$X/ctl/weread.dl" "$W/weread.dl.pid"
    mini_rescan_apks
}

# 看门狗每轮调：开机 2 分钟后、微信读书已装好时，每次开机后台做一次（低优先级）
weread_aot_autosync_tick() {
    [ -f "$W/weread.aot.sync.started" ] && return 0
    [ -f "$W/booted" ] || return 0
    [ -f "$W/wifi.useroff" ] && { _wat_net=0; return 0; }     # 用户自己关着 Wi-Fi：不用查，省得每轮起几个进程
    # 512MB 单核礼让：唤醒黄金窗口或用户最近 30 秒内正在活跃翻页阅读时推迟，避免下载/解压几十 MB 引发 I/O 卡顿
    type wake_in_grace >/dev/null 2>&1 && wake_in_grace && return 0
    type reading_active_s >/dev/null 2>&1 && reading_active_s 30 && return 0
    _wat_r=$(cut -d' ' -f1 "$W/weread.aot.sync.retry" 2>/dev/null | tr -cd '0-9')
    [ -n "$_wat_r" ] && [ "$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)" -lt "$_wat_r" ] 2>/dev/null && return 0
    [ -f "$SYS/data/system/packages.list" ] && grep -q '^com.tencent.weread.eink ' "$SYS/data/system/packages.list" 2>/dev/null || return 0
    _wat_b=$(cat "$W/booted" 2>/dev/null | tr -cd '0-9'); _wat_up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
    [ -n "$_wat_b" ] && [ $((_wat_up - _wat_b)) -ge 120 ] 2>/dev/null || return 0
    # 没网就先不开始，也不占次数：平时关着 Wi-Fi 看书的人，三次都落在关网的时候，后来开了网也不再试，一直没用上加速包（PW3 日志）。
    # 刚连上的头一轮也不算，下一轮还连着才下（开网多半是要马上用）
    if type net_host_up >/dev/null 2>&1 && ! net_host_up; then _wat_net=0; return 0; fi
    _wat_net=$((${_wat_net:-0} + 1)); [ "$_wat_net" -ge 2 ] || return 0
    : > "$W/weread.aot.sync.started"
    ( read -r _wat_pid _ < /proc/self/stat 2>/dev/null && { renice -n 19 -p "$_wat_pid" >/dev/null 2>&1; ionice -c 3 -p "$_wat_pid" >/dev/null 2>&1; }
      weread_aot_autosync ) </dev/null >>"$LOG" 2>&1 &
}

# 手动“检查更新”时顺带装 AOT：包（全量 25 MB，2.1.2 约 60 MB）下到 Kindle 的存储里，不下到 /tmp。
# 以前传的是 $_mu_tmp（/tmp/mini-upd.$$，tmpfs，老机型只有几十 MB，还和 Kindle 自己的程序共用）：60 MB 的包把 /tmp 写满，
# 下载失败（日志里只有 “AOT fetch failed (network or no room)”），写满的这段时间里 Kindle 自己用 /tmp 的程序也跟着出错。
# 开机后自动同步（weread_aot_autosync）早就下在 aot-dl/ 里；这里用单独的 aot-upd.<pid>，两边同时跑也不会删到对方的文件。
mini_update_aot_here() { # manifest
    [ -n "${MU_RESCUE:-}" ] && return 0     # 启动失败后的救援更新（veradroid.sh vd_libfail）：只换启动包，不下 AOT
    _mah_d="${VD:-/mnt/base-us/veradroid-mini}/aot-upd.$$"
    rm -rf "${VD:-/mnt/base-us/veradroid-mini}"/aot-upd.* 2>/dev/null
    _mah_free=$(df -k "${VD:-/mnt/base-us/veradroid-mini}" 2>/dev/null | awk 'NR>1{a=$4} END{print a+0}')
    if [ "${_mah_free:-0}" -lt 102400 ] 2>/dev/null; then
        type t >/dev/null 2>&1 && t "weread-aot-sync: skip (Kindle storage ${_mah_free}KB free, need 100 MB for the download)"
        return 0
    fi
    mkdir -p "$_mah_d" 2>/dev/null || return 0
    mini_update_sync_aot "$1" "$_mah_d" || true
    rm -rf "$_mah_d" 2>/dev/null
    return 0
}

# 更新防护（S20，0.4.91：common.sh 在老 BusyBox 的 sh 上语法错误，装上以后启动、在线更新都跑不了）：
# 新启动包解开以后、替换以前，用这台机器自己的 sh 把包里所有 .sh 解析一遍（sh -n，只解析不执行）。
# 输出没通过的文件（相对路径: 第一行错误），全过什么都不输出
_mu_shcheck() { # 目录
    find "$1" -type f -name '*.sh' 2>/dev/null | while IFS= read -r _msc_f; do
        _msc_e=$(sh -n "$_msc_f" 2>&1) || printf '%s: %s\n' "${_msc_f#$1/}" "$(printf '%s' "$_msc_e" | head -n 1)"
    done
}

mini_update_run() {
    _mu_lock="/tmp/mini-upd.lock"
    if ! mkdir "$_mu_lock" 2>/dev/null; then
        _mu_lpid=$(cat "$_mu_lock/pid" 2>/dev/null || true)
        if [ -n "$_mu_lpid" ] && kill -0 "$_mu_lpid" 2>/dev/null; then
            # Never overwrite an active update with ERR| (causes false failure toast while the first run succeeds, feedback #48)
            mini_update_write_res "RUN|更新正在进行中，请稍候..."
            return 0
        fi
        rm -rf "$_mu_lock" 2>/dev/null || true
        mkdir "$_mu_lock" 2>/dev/null || {
            mini_update_write_res "ERR|无法获取更新锁"
            return 1
        }
    fi
    echo "$$" > "$_mu_lock/pid" 2>/dev/null || true
    # Clear any stale ERR|/OK| immediately so MiniPanelActivity never reads a leftover result within 1s mtime granularity
    mini_update_write_res "RUN|正在连接更新服务器..."

    _mu_tmp="/tmp/mini-upd.$$"
    rm -rf "$_mu_tmp" 2>/dev/null || true
    if ! mkdir -p "$_mu_tmp" 2>/dev/null; then
        rm -rf "$_mu_lock" 2>/dev/null || true
        mini_update_write_res "ERR|临时目录创建失败"
        return 1
    fi

    _mu_cleanup() {
        rm -rf "$_mu_tmp" "$_mu_lock" 2>/dev/null || true
    }

    # Optional network.conf overrides (same whitelist as mini-diag.sh)
    _mu_co=""
    _mu_insec=""
    _mu_nc="/mnt/base-us/veradroid-mini/network.conf"
    if [ -f "$_mu_nc" ] && [ ! -L "$_mu_nc" ]; then
        while IFS= read -r _mu_l || [ -n "$_mu_l" ]; do
            _mu_l=$(printf '%s' "$_mu_l" | tr -d '\r')
            case "$_mu_l" in
                VD_PROXY=*) _mu_v=$(printf '%s' "${_mu_l#VD_PROXY=}" | sed 's/^[" ]*//; s/[" ]*$//'); case "$_mu_v" in ''|*[!A-Za-z0-9._:/@-]*) ;; *) _mu_co="$_mu_co -x $_mu_v" ;; esac ;;
                VD_IP=*)    _mu_v=$(printf '%s' "${_mu_l#VD_IP=}"    | sed 's/^[" ]*//; s/[" ]*$//'); case "$_mu_v" in ''|*[!0-9.]*) ;; *) _mu_co="$_mu_co --resolve veradroid.wenjin.jp:443:$_mu_v --resolve veradroid.wenjin.jp:80:$_mu_v" ;; esac ;;
                VD_DNS=*)   _mu_v=$(printf '%s' "${_mu_l#VD_DNS=}"   | sed 's/^[" ]*//; s/[" ]*$//'); case "$_mu_v" in ''|*[!0-9.,]*) ;; *) _mu_co="$_mu_co --dns-servers $_mu_v" ;; esac ;;
            esac
        done < "$_mu_nc"
    fi

    # 1. Fetch remote manifest
    _mu_manifest="$_mu_tmp/mini-latest.json"
    _MU_NOTE="正在连接更新服务器…"; _MU_LAST_RC=
    if ! _mu_fetch "$MINI_UPDATE_MANIFEST_URL" "$_mu_manifest" 30; then
        _MU_NOTE=
        _mu_cleanup
        mini_update_write_res "ERR|连接更新服务器失败（$(_mu_curl_why "$_MU_LAST_RC")），请检查 Wi-Fi"
        type t >/dev/null 2>&1 && t "mini-update: failed to fetch manifest"
        return 1
    fi

    _MU_NOTE=
    _mu_ver=$(_mu_json_get "version" "$_mu_manifest")
    _mu_build=$(_mu_json_get "build" "$_mu_manifest")
    _mu_boot_url=$(_mu_json_get "boot_url" "$_mu_manifest")
    _mu_boot_sha=$(_mu_json_get "boot_sha256" "$_mu_manifest" | tr 'A-Z' 'a-z')
    _mu_apk_url=$(_mu_json_get "ministub_url" "$_mu_manifest")
    _mu_apk_sha=$(_mu_json_get "ministub_sha256" "$_mu_manifest" | tr 'A-Z' 'a-z')

    case "$_mu_build" in
        ''|*[!A-Za-z0-9._-]*)
            _mu_cleanup
            mini_update_write_res "ERR|更新清单格式无效"
            type t >/dev/null 2>&1 && t "mini-update: invalid build in manifest"
            return 1 ;;
    esac

    # 2. Compare remote build against local $VD/build
    _mu_local=$(head -n 1 "$VD/build" 2>/dev/null | tr -cd 'A-Za-z0-9._-')
    # 版本一样、但启动包里的辅助程序不在或不能执行（KT5 诊断 #975 2026-12-10：0.4.61 上 bin/vdminipanel 不在，封面屏保一直退回 Kindle 自带的图，
    # 原生面板也没有）：先补执行权限；还是不行就照常重新套一次启动包（每个版本只试一次，免得包里本来就没有时每次都下载）
    if [ -n "$_mu_local" ] && [ "$_mu_local" = "$_mu_build" ]; then
        [ -f "$VD/bin/vdminipanel" ] && [ ! -x "$VD/bin/vdminipanel" ] && chmod 755 "$VD/bin/vdminipanel" 2>/dev/null
        if [ ! -x "$VD/bin/vdminipanel" ] && [ ! -f "$VD/state/mu.repair.$_mu_build" ]; then
            mkdir -p "$VD/state" 2>/dev/null; : > "$VD/state/mu.repair.$_mu_build" 2>/dev/null
            type t >/dev/null 2>&1 && t "mini-update: $_mu_build installed but bin/vdminipanel is missing, re-applying the boot bundle"
            _mu_local=
        fi
    fi
    # 版本一样、但在用的 MiniStub 不是这个版本的（#197 KO2 2026-12-11：删掉镜像重装以后，安装脚本写入新的 system.sqsh 时删掉了
    # $SYS/apks/MiniStub.apk，退回镜像里自带的旧版，面板里没有“阅读时显示时间电量”；版本号已经是最新，在线更新就再也不补）：
    # 重新套一次更新（MiniStub 跟着换），每个版本只试一次
    if [ -n "$_mu_local" ] && [ "$_mu_local" = "$_mu_build" ] && _mu_valid_sha256 "$_mu_apk_sha" && [ ! -f "$VD/state/mu.stub.$_mu_build" ]; then
        _mu_cur_apk=
        for _mu_c in "$SYS/apks/MiniStub.apk" "$SYS/rootfs/system/priv-app/MiniStub/MiniStub.apk" "$SYS/system/priv-app/MiniStub/MiniStub.apk"; do
            [ -f "$_mu_c" ] && { _mu_cur_apk=$_mu_c; break; }
        done
        # 只读镜像模式下 $SYS/apks 里没有新版、镜像又没挂着（安卓没在跑）时一个也找不到，以前就跳过了：
        # 在用的只能是镜像里自带的旧版（群 #672 KPW4 用 KUAL 升到 0.4.70 后没有“时间电量”开关），也要补
        if [ -z "$_mu_cur_apk" ] && [ -f "$SYS/system.sqsh" ] && [ ! -f "$SYS/apks/MiniStub.apk" ]; then
            mkdir -p "$VD/state" 2>/dev/null; : > "$VD/state/mu.stub.$_mu_build" 2>/dev/null
            type t >/dev/null 2>&1 && t "mini-update: $_mu_build installed but only the image's built-in MiniStub is there, re-applying"
            _mu_local=
        fi
        if [ -n "$_mu_cur_apk" ] && command -v sha256sum >/dev/null 2>&1 &&
           [ "$(sha256sum "$_mu_cur_apk" 2>/dev/null | cut -d' ' -f1)" != "$_mu_apk_sha" ]; then
            mkdir -p "$VD/state" 2>/dev/null; : > "$VD/state/mu.stub.$_mu_build" 2>/dev/null
            type t >/dev/null 2>&1 && t "mini-update: $_mu_build installed but MiniStub differs from the manifest ($_mu_cur_apk), re-applying"
            _mu_local=
        fi
    fi
    if [ -n "$_mu_local" ] && [ "$_mu_local" = "$_mu_build" ]; then
        mini_update_sync_sqsh "$_mu_manifest" || true
        mini_update_aot_here "$_mu_manifest"
        _mu_cleanup
        mini_update_write_res "OK|uptodate|$_mu_build"
        type t >/dev/null 2>&1 && t "mini-update: already up to date ($_mu_build)"
        return 0
    fi

    # 3. Validate download URLs & SHA256 hashes
    if ! _mu_valid_url "$_mu_boot_url" || ! _mu_valid_url "$_mu_apk_url"; then
        _mu_cleanup
        mini_update_write_res "ERR|更新地址无效"
        type t >/dev/null 2>&1 && t "mini-update: invalid url in manifest"
        return 1
    fi
    if ! _mu_valid_sha256 "$_mu_boot_sha" || ! _mu_valid_sha256 "$_mu_apk_sha"; then
        _mu_cleanup
        mini_update_write_res "ERR|更新校验信息无效"
        type t >/dev/null 2>&1 && t "mini-update: invalid sha256 in manifest"
        return 1
    fi
    if ! command -v sha256sum >/dev/null 2>&1; then
        _mu_cleanup
        mini_update_write_res "ERR|系统缺少 sha256sum"
        return 1
    fi

    # 4. Download boot bundle + MiniStub.apk
    mini_update_write_res "RUN|正在下载系统更新包..."
    _mu_boot_tgz="$_mu_tmp/veradroid-mini-boot.tgz"
    _mu_apk="$_mu_tmp/MiniStub.apk"
    # 下载进度（#172）：每 2 秒看一眼下了多少；清单里有 boot_size 就报百分比，没有就报已下载多少 MB
    _mu_boot_size=$(_mu_json_num "boot_size" "$_mu_manifest"); case "$_mu_boot_size" in ''|*[!0-9]*) _mu_boot_size=0 ;; esac
    : > "$_mu_tmp/.dl" 2>/dev/null
    ( while [ -f "$_mu_tmp/.dl" ]; do
          sleep 2; [ -f "$_mu_tmp/.dl" ] || break
          _mp_n=$(wc -c < "$_mu_boot_tgz.part" 2>/dev/null || echo 0); _mp_n=${_mp_n:-0}
          [ "$_mp_n" -gt 0 ] 2>/dev/null || continue
          if [ "$_mu_boot_size" -gt 0 ]; then _mp_p=$((_mp_n * 100 / _mu_boot_size)); [ $_mp_p -gt 99 ] && _mp_p=99
              mini_update_write_res "RUN|正在下载系统更新包… $_mp_p%"
          else mini_update_write_res "RUN|正在下载系统更新包… 已下载 $((_mp_n / 1048576)).$(( (_mp_n % 1048576) * 10 / 1048576 )) MB"; fi
      done ) </dev/null >/dev/null 2>&1 &
    _mu_dlp=$!
    # boot 包 / MiniStub 给 600 秒：大于 120 秒 _mu_fetch_one 才开断点续传（-C -）。以前 120 秒、不续传，每次重试都从零开始，
    # 夜里服务器出口只有几 KB/s 时 3.6 MB 的 boot 包永远下不完，面板一直报“下载系统脚本包失败”（#106 KPW4：实测 7 KB/s）
    # 还没下到字节时（在连线路）上面的进度循环不写字：让 _mu_fetch_one 每次尝试前写一句带线路的提示，下到字节后进度循环接手
    _MU_NOTE="正在下载系统更新包…"
    _mu_fetch "$_mu_boot_url" "$_mu_boot_tgz" 600; _mu_frc=$?
    _MU_NOTE=
    rm -f "$_mu_tmp/.dl" 2>/dev/null; kill "$_mu_dlp" 2>/dev/null
    if [ "$_mu_frc" != 0 ]; then
        _mu_cleanup
        mini_update_write_res "ERR|下载系统脚本包失败"
        type t >/dev/null 2>&1 && t "mini-update: failed to download boot bundle"
        return 1
    fi
    _MU_NOTE="正在下载面板应用…"
    if ! _mu_fetch "$_mu_apk_url" "$_mu_apk" 600; then
        _MU_NOTE=
        _mu_cleanup
        mini_update_write_res "ERR|下载 MiniStub 失败"
        type t >/dev/null 2>&1 && t "mini-update: failed to download MiniStub.apk"
        return 1
    fi
    _MU_NOTE=

    # 5. Verify SHA256 hashes & archive integrity
    # 下完以后校验、解压、逐个检查脚本在老机型上要二三十秒（走查 0.4.120：屏幕这段时间还停在“正在下载面板应用…”）
    mini_update_write_res "RUN|下载完成，正在校验更新包..."
    _mu_got_boot=$(_mu_sha256 "$_mu_boot_tgz")
    if [ "$_mu_got_boot" != "$_mu_boot_sha" ]; then
        _mu_cleanup
        mini_update_write_res "ERR|系统脚本包校验失败"
        type t >/dev/null 2>&1 && t "mini-update: boot sha256 mismatch (got=$_mu_got_boot want=$_mu_boot_sha)"
        return 1
    fi
    _mu_got_apk=$(_mu_sha256 "$_mu_apk")
    if [ "$_mu_got_apk" != "$_mu_apk_sha" ]; then
        _mu_cleanup
        mini_update_write_res "ERR|MiniStub 校验失败"
        type t >/dev/null 2>&1 && t "mini-update: MiniStub sha256 mismatch (got=$_mu_got_apk want=$_mu_apk_sha)"
        return 1
    fi

    _mu_stage="$_mu_tmp/stage"
    mkdir -p "$_mu_stage"
    if ! gzip -t "$_mu_boot_tgz" >/dev/null 2>&1 || ! tar -xzf "$_mu_boot_tgz" -C "$_mu_stage" 2>/dev/null; then
        _mu_cleanup
        mini_update_write_res "ERR|解压更新包失败"
        type t >/dev/null 2>&1 && t "mini-update: extract boot bundle failed"
        return 1
    fi
    if [ ! -f "$_mu_stage/boot/veradroid.sh" ] || ! sh -n "$_mu_stage/boot/veradroid.sh" 2>/dev/null; then
        _mu_cleanup
        mini_update_write_res "ERR|更新包内容不完整"
        type t >/dev/null 2>&1 && t "mini-update: boot/veradroid.sh missing or invalid"
        return 1
    fi
    _mu_shbad=$(_mu_shcheck "$_mu_stage")
    if [ -n "$_mu_shbad" ]; then
        mkdir -p "$VD/logs" 2>/dev/null
        { echo "[$(date '+%Y-%m-%d %H:%M:%S')] mini-update $_mu_build: scripts in the new boot bundle do not parse on this device's sh, NOT installed:"
          printf '%s\n' "$_mu_shbad"; } >> "$VD/logs/update-check.log" 2>/dev/null
        _mu_cleanup
        mini_update_write_res "ERR|新版本的启动脚本在本机校验没通过，未安装（日志 veradroid-mini/logs/update-check.log）"
        type t >/dev/null 2>&1 && t "mini-update: $_mu_build not installed, scripts do not parse here: $(printf '%s' "$_mu_shbad" | head -n 3 | tr '\n' ' ')"
        return 1
    fi

    # 系统盘没挂上之类的情况要在替换启动包以前就停下：以前换完 boot/ 才报错，版本号没写，新旧混着。
    # 救援更新（MU_RESCUE，启动脚本坏了、系统盘还没挂）本来就只指望换启动包，照旧往下走
    if [ -z "${MU_RESCUE:-}" ] && [ -z "$(_mu_ministub_dir)" ]; then
        _mu_cleanup
        mini_update_write_res "ERR|找不到 MiniStub 系统目录"
        type t >/dev/null 2>&1 && t "mini-update: priv-app dir not found under $SYS, nothing replaced"
        return 1
    fi

    # 6. Atomically update $VD/boot/ (preserving user mini-config.conf, migrating stale defaults)
    mini_update_write_res "RUN|正在校验并安装更新..."
    if [ -f "$VD/boot/mini-config.conf" ]; then
        cp -f "$VD/boot/mini-config.conf" "$_mu_stage/boot/mini-config.conf" 2>/dev/null || true
        sed -i \
            -e 's/^BOOST_MS=180$/BOOST_MS=350/' \
            -e 's/^BOOST_MS=280$/BOOST_MS=350/' \
            -e 's/^IDLE_FREEZE=25$/IDLE_FREEZE=0/' \
            -e 's/^SINGLE_APP_AUTOWIFI=0$/SINGLE_APP_AUTOWIFI=1/' \
            -e 's/^: "\${KFB_FLASH:=8}"$/KFB_FLASH=10/' \
            -e 's/^: "\${KFB_FLASH:=10}"$/KFB_FLASH=10/' \
            "$_mu_stage/boot/mini-config.conf" 2>/dev/null || true
        grep -q '^G_EDGE_SENS=' "$_mu_stage/boot/mini-config.conf" 2>/dev/null || echo 'G_EDGE_SENS=2' >> "$_mu_stage/boot/mini-config.conf"
        # One-time migration: upgrade old 1-bit DU / forced RGB565+ONEPAGE Mini display defaults to Balanced REAGL (KFB_SMOOTH=2)
        if [ ! -f "$SYS/.vd-mig-smooth2" ]; then
            sed -i \
                -e 's/^KFB_SMOOTH=1$/KFB_SMOOTH=2/' \
                -e 's/^: "\${KFB_SMOOTH:=1}"$/: "${KFB_SMOOTH:=2}"/' \
                -e 's/^: "\${KFB_MODE:=2}"$/: "${KFB_MODE:=0}"/' \
                -e 's/^: "\${KFB_SETTLE:=0}"$/: "${KFB_SETTLE:=40}"/' \
                -e 's/^: "\${KFB_SCROLLWFM:=1}"$/: "${KFB_SCROLLWFM:=0}"/' \
                -e '/^KFB_ONEPAGE=1$/d' \
                -e '/^KFB_RGB565=1$/d' \
                "$_mu_stage/boot/mini-config.conf" 2>/dev/null || true
            : > "$SYS/.vd-mig-smooth2" 2>/dev/null || true
        fi
    fi
    # One-time migration for 0.2.x upgraders whose settings.conf / mini-config.conf still has stale G_TWO_TAP=0
    if [ ! -f "$SYS/.vd-mig-twotap" ]; then
        [ -f "$_mu_stage/boot/mini-config.conf" ] && sed -i 's/^G_TWO_TAP=0$/G_TWO_TAP=1/' "$_mu_stage/boot/mini-config.conf" 2>/dev/null || true
        # settings.conf 是用户自己的选择（关掉的双指轻点不能在更新后被强行打开；2026-12-07 审计），只迁移出厂配置
        : > "$SYS/.vd-mig-twotap" 2>/dev/null || true
    fi
    find "$_mu_stage/boot" -type d -exec chmod 755 {} + 2>/dev/null || true
    find "$_mu_stage/boot" -type f -exec chmod 644 {} + 2>/dev/null || true
    chmod 755 "$_mu_stage/boot/"*.sh "$_mu_stage/boot/direct-boot/"*.sh 2>/dev/null || true
    [ -f "$_mu_stage/boot/lib/auto-update.sh" ] && chmod 755 "$_mu_stage/boot/lib/auto-update.sh" 2>/dev/null || true

    _mu_boot_new="$VD/boot.new.$$"
    rm -rf "$_mu_boot_new" "$VD/boot.old" 2>/dev/null || true
    if ! cp -r "$_mu_stage/boot" "$_mu_boot_new" 2>/dev/null; then
        rm -rf "$_mu_boot_new" 2>/dev/null || true
        _mu_cleanup
        mini_update_write_res "ERR|写入启动脚本失败（空间不足？）"
        type t >/dev/null 2>&1 && t "mini-update: failed to stage $VD/boot"
        return 1
    fi
    if [ -d "$VD/boot" ]; then
        if ! mv "$VD/boot" "$VD/boot.old" 2>/dev/null || ! mv "$_mu_boot_new" "$VD/boot" 2>/dev/null; then
            [ ! -d "$VD/boot" ] && [ -d "$VD/boot.old" ] && mv "$VD/boot.old" "$VD/boot" 2>/dev/null || true
            rm -rf "$_mu_boot_new" 2>/dev/null || true
            _mu_cleanup
            mini_update_write_res "ERR|替换启动脚本失败"
            type t >/dev/null 2>&1 && t "mini-update: atomic swap of $VD/boot failed"
            return 1
        fi
        rm -rf "$VD/boot.old" 2>/dev/null || true
    else
        mv "$_mu_boot_new" "$VD/boot" 2>/dev/null || true
    fi

    # Optional: update $VD/models/ if present in bundle
    if [ -d "$_mu_stage/models" ]; then
        _mu_mod_new="$VD/models.new.$$"
        rm -rf "$_mu_mod_new" "$VD/models.old" 2>/dev/null || true
        if cp -r "$_mu_stage/models" "$_mu_mod_new" 2>/dev/null; then
            [ -d "$VD/models" ] && mv "$VD/models" "$VD/models.old" 2>/dev/null || true
            if mv "$_mu_mod_new" "$VD/models" 2>/dev/null; then
                rm -rf "$VD/models.old" 2>/dev/null || true
            else
                [ ! -d "$VD/models" ] && [ -d "$VD/models.old" ] && mv "$VD/models.old" "$VD/models" 2>/dev/null || true
                rm -rf "$_mu_mod_new" 2>/dev/null || true
            fi
        fi
    fi

    # Optional: update $VD/bin/* helpers (e.g. vdprefetch) if present in bundle
    if [ -d "$_mu_stage/bin" ]; then
        mkdir -p "$VD/bin" 2>/dev/null || true
        for _mu_bf in "$_mu_stage/bin"/*; do
            [ -f "$_mu_bf" ] || continue
            _mu_bn=${_mu_bf##*/}
            if cp -f "$_mu_bf" "$VD/bin/$_mu_bn.new.$$" 2>/dev/null \
                && chmod 755 "$VD/bin/$_mu_bn.new.$$" 2>/dev/null \
                && mv -f "$VD/bin/$_mu_bn.new.$$" "$VD/bin/$_mu_bn" 2>/dev/null; then
                :
            else
                rm -f "$VD/bin/$_mu_bn.new.$$" 2>/dev/null || true
            fi
        done
    fi

    # 7. Atomically update MiniStub.apk (NEVER touches $SYS/data; supports read-only SquashFS /system via $SYS/apks/MiniStub.apk bind-mount)
    _mu_apk_dir=$(_mu_ministub_dir)
    if [ -z "$_mu_apk_dir" ]; then
        _mu_cleanup
        mini_update_write_res "ERR|找不到 MiniStub 系统目录"
        type t >/dev/null 2>&1 && t "mini-update: priv-app dir not found under $SYS"
        return 1
    fi
    mkdir -p "$_mu_apk_dir" 2>/dev/null || true
    chmod 755 "$_mu_apk_dir" 2>/dev/null || true
    _mu_apk_tmp="$_mu_apk_dir/MiniStub.apk.new.$$"
    if ! cp -f "$_mu_apk" "$_mu_apk_tmp" 2>/dev/null \
        || ! chmod 644 "$_mu_apk_tmp" 2>/dev/null \
        || ! mv -f "$_mu_apk_tmp" "$_mu_apk_dir/MiniStub.apk" 2>/dev/null; then
        rm -f "$_mu_apk_tmp" 2>/dev/null || true
        _mu_cleanup
        mini_update_write_res "ERR|替换 MiniStub.apk 失败"
        type t >/dev/null 2>&1 && t "mini-update: failed to replace $_mu_apk_dir/MiniStub.apk"
        return 1
    fi
    chown 0:0 "$_mu_apk_dir/MiniStub.apk" 2>/dev/null || true
    # ext4 里有旧的 /system、又有只读镜像：下次启动用的是镜像，$SYS/apks 里也要放一份
    if [ "$_mu_apk_dir" != "$SYS/apks" ] && { [ -f "$SYS/system.sqsh" ] || [ -f "$VD/system.sqsh" ]; } && mkdir -p "$SYS/apks" 2>/dev/null; then
        cp -f "$_mu_apk" "$SYS/apks/MiniStub.apk.new.$$" 2>/dev/null && chmod 644 "$SYS/apks/MiniStub.apk.new.$$" 2>/dev/null \
            && mv -f "$SYS/apks/MiniStub.apk.new.$$" "$SYS/apks/MiniStub.apk" 2>/dev/null || rm -f "$SYS/apks/MiniStub.apk.new.$$" 2>/dev/null
    fi

    # 8. Update bookshelf launch script /mnt/us/documents/VeraDroid-Mini.sh
    if [ -f "$_mu_stage/entries/VeraDroid-Mini.sh" ]; then
        mkdir -p "$VD/entries" 2>/dev/null || true
        cp -f "$_mu_stage/entries/VeraDroid-Mini.sh" "$VD/entries/VeraDroid-Mini.sh" 2>/dev/null || true
        chmod 755 "$VD/entries/VeraDroid-Mini.sh" 2>/dev/null || true
        if [ -d /mnt/us/documents ]; then
            cp -f "$_mu_stage/entries/VeraDroid-Mini.sh" "/mnt/us/documents/VeraDroid-Mini.sh" 2>/dev/null || true
            chmod 755 "/mnt/us/documents/VeraDroid-Mini.sh" 2>/dev/null || true
        fi
    fi

    # 书库的“更新”入口（#571）。它可能正是现在在跑的那个脚本：先写临时文件再改名，不原地覆盖
    if [ -f "$_mu_stage/entries/VeraDroid-Mini-Update.sh" ]; then
        for _mu_ed in "$VD/entries" /mnt/us/documents; do
            [ -d "$_mu_ed" ] || continue
            _mu_ef="$_mu_ed/VeraDroid-Mini-Update.sh"
            cp -f "$_mu_stage/entries/VeraDroid-Mini-Update.sh" "$_mu_ef.tmp.$$" 2>/dev/null && chmod 755 "$_mu_ef.tmp.$$" 2>/dev/null \
                && mv -f "$_mu_ef.tmp.$$" "$_mu_ef" 2>/dev/null || rm -f "$_mu_ef.tmp.$$" 2>/dev/null || true
        done
    fi

    # 8b. Optional OTA system.sqsh + one-time WeRead AOT acceleration pack (non-fatal)
    mini_update_sync_sqsh "$_mu_manifest" || true
    mini_update_aot_here "$_mu_manifest"

    # 9. Stamp $VD/build (and $VD/version if present) & mark pending cold-stop on next exit
    printf '%s\n' "$_mu_build" > "$VD/build.tmp.$$" 2>/dev/null \
        && chmod 644 "$VD/build.tmp.$$" 2>/dev/null \
        && mv -f "$VD/build.tmp.$$" "$VD/build" 2>/dev/null \
        || rm -f "$VD/build.tmp.$$" 2>/dev/null
    if [ -n "$_mu_ver" ]; then
        printf '%s\n' "$_mu_ver" > "$VD/version.tmp.$$" 2>/dev/null \
            && chmod 644 "$VD/version.tmp.$$" 2>/dev/null \
            && mv -f "$VD/version.tmp.$$" "$VD/version" 2>/dev/null \
            || rm -f "$VD/version.tmp.$$" 2>/dev/null
    fi
    [ -n "${W:-}" ] && [ -d "$W" ] && touch "$W/update.pending" 2>/dev/null || true
    mini_update_write_res "RUN|正在写入磁盘..."
    type status_write >/dev/null 2>&1 && status_write >/dev/null 2>&1 || true
    sync 2>/dev/null || true

    _mu_cleanup
    # Clean stale OTA / Android temp staging files so repeated updates never accumulate bloat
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
    mini_update_write_res "OK|updated|$_mu_build"
    type t >/dev/null 2>&1 && t "mini-update: updated ${_mu_local:-unknown} -> $_mu_build${_mu_insec:+ (tls-fallback)}"
    return 0
}
