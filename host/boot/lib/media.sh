# SPDX-License-Identifier: GPL-3.0-or-later
# 书和媒体放在 Kindle 的大空间里（docs/media-on-kindle.md）。
# 这个文件在 host/pw6、host/k49、host/legacy 里是同一份（tests/media-on-kindle-test.sh 核对）；差别只有 VM_STYLE（legacy 的 common.sh 里设成 link）。
#
# 背景：系统盘是 vfat 用户分区上的一个 ext4 镜像（最大 4 GB），书 / 下载 / 媒体放进去很快塞满，而 Kindle 这边常有一百多 GB 空闲。
# 做法：选定的目录（Books Download Documents Movies Music Pictures DCIM WeRead）真正放在 vfat 上的 /mnt/base-us/VeraDroid-Media/<目录>
# （电脑接 USB 也看得见），开机时绑到 Android 的 /data/media/0/<目录>。
#
# 安全原则（用户的书第一）：
#   * 完全由用户自己开关，默认不开、不自动迁移。老用户升级后原样不动；新装且 Kindle 空间充足时只是“建议开启”（info 里 m.suggest=1）。
#   * 迁移只在 Android 没在运行时做（开机前 media_prepare，用户在 VeraHome 存储页点“现在重启并迁移”）：先拷贝，同步、清缓存后逐个核对
#     大小 + 内容（cmp / md5sum），核对通过的才删原件。任何一步失败或被打断：原件还在，再来一次接着做（文件系统本身就是进度）。
#   * 搬不了的（单个文件 ≥ 4 GB、符号链接、名字里有 tab / 换行、拷贝失败）一律留在原处，目录改名为 <目录>_in_image 留在 Android 存储里，不删。
#   * vfat 不允许的文件名字符（\ : * ? " < > | 控制字符、结尾的点和空格）换成 _，大小写不敏感造成的重名加 ~1 ~2，对照表写在 VeraDroid-Media/.vd-renames.txt。
#   * 开机时 vfat 没挂上 / 掉盘 / 不是我们建的目录（哨兵文件 .vd-media-id 对不上）：不绑，目录上盖一层只读空 tmpfs，
#     Android 里看到的是空的只读目录，写不进镜像；也不会把空目录当成用户数据。
#   * 开机期间（PackageManager 准备用户存储时）只读绑进去，开机完成后 media_rw 再叠一层可写的（和 Kindle 书库 klib_rw 一样，
#     2026-11-13 事故的教训：installd 递归删 /data/media/0 会穿过 bind）。可写的那份挂在容器根下的 /vdmedia，不在 /data 下面。
#   * 运行中 vfat 掉线（卸载、volumd 在整理）：media_guard 在目录上盖只读 tmpfs，通知用户；恢复靠重启 Android（旧挂载实例可能已失效，不自动接回）。
#   * 数据在 veradroid/ 程序目录之外：卸载、整包更新（host.bak）、vd_prog_rm、回收、备份都不会碰它。
#
# 状态（都在 vfat 上，系统盘卸了也在）：veradroid/state/media.conf（id= on=Books,Download decided=1）、media.want（Books=on|off 待办）、
# media.last（上次结果）、media.plan.<目录>（迁移清单）、media.created（本次迁移新建的目标文件，核对失败时只删这些）。
# 读小文件不起进程（看门狗一轮里七成的外部命令是 $(cat 小文件)，走查 12-25）。每个用到的文件自己带一份定义：有的库会被单独引用。
# fis <文件> <值>：文件第一行等于这个值（代替 [ "$(cat f 2>/dev/null)" = v ]）；rd <变量> <文件>：第一行读进变量，读不了时变量为空并返回 1。
fis() { _fi=; [ -r "$1" ] && { read -r _fi < "$1"; } 2>/dev/null; [ "$_fi" = "$2" ]; }
rd() { eval "$1="; [ -r "$2" ] || return 1; { read -r "$1" < "$2"; } 2>/dev/null; return 0; }
VM_TOP=${VM_TOP:-/mnt/base-us}
VM_ROOT=${VM_ROOT:-$VM_TOP/VeraDroid-Media}
VM_ST=$VM_TOP/veradroid/state
VM_LOGDIR=$VM_TOP/veradroid/logs
VM_CONF=$VM_ST/media.conf
VM_WANT=$VM_ST/media.want
VM_LAST=$VM_ST/media.last
VM_MP=/vdmedia                       # 容器根下的挂载点（可写层的来源）
VM_STYLE=${VM_STYLE:-bind}           # bind：data/media/0/<目录> 是挂载点（pw6 / k49）；link：是指向 $VM_MP/<目录> 的符号链接（legacy，和它的 KindleLibrary 一样）
VM_DIRS="Books Download Documents Movies Music Pictures DCIM WeRead"
VM_KEEP=${VM_KEEP:-256}              # 迁到 vfat 之后至少给 Kindle 留这么多 MB
VM_IMGKEEP=${VM_IMGKEEP:-128}        # 迁回系统盘之后至少给系统盘留这么多 MB
VM_FATMAX=4294967295                 # FAT32 单文件上限（字节）
VM_SUGGEST_MB=${VM_SUGGEST_MB:-8192} # Kindle 空闲不少于这么多 MB 才建议开启
VM_VERIFY=${VM_VERIFY:-full}         # full = 大小 + 内容；size = 只比大小（只在测试里用）

vm_log() {
    mkdir -p "$VM_LOGDIR" 2>/dev/null
    echo "[$(date '+%F %T')] $*" >> "$VM_LOGDIR/media.log" 2>/dev/null
    if type t >/dev/null 2>&1; then t "media: $*" >&2; fi
    return 0
}
vm_num() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ ${#1} -le 12 ]; }

# ---- 前提 ----
vm_fs() {
    if [ -n "${VM_TEST_FS:-}" ]; then echo "$VM_TEST_FS"; return 0; fi
    vm_f=$(awk -v m="$VM_TOP" '$2 == m { f = $3 } END { print f }' /proc/mounts 2>/dev/null)
    [ -n "$vm_f" ] || vm_f=$(stat -f -c %T "$VM_TOP" 2>/dev/null)
    echo "$vm_f"
}
vm_isvfat() { case "$(vm_fs)" in vfat|msdos|fat|fat32) return 0 ;; esac; return 1; }
# 只有“系统盘是 vfat 上的镜像”的机型有意义：ext4 用户盘的机型（没有镜像）、exfat 等没有 4 GB 的问题，一律跳过
# VM_NEEDS_NS=1 (legacy common.sh): on the 3.0 kernels (no PID / mount namespaces, hostns) Android runs in a private mount namespace the host cannot enter
# (no setns), so the writable layer after boot (media_rw) cannot be put on top of the read-only boot mount and the folders would stay read-only: not offered there
vm_ns_ok() {
    [ -n "${VM_NEEDS_NS:-}" ] || return 0
    type hostns >/dev/null 2>&1 || return 0
    hostns && return 1
    return 0
}
vm_applicable() { [ -f "${SYSTEM_IMG:-$VM_TOP/veradroid-mini-sys.img}" ] && vm_isvfat && vm_ns_ok; }
vm_dir_ok() {
    case "$1" in ''|*[!A-Za-z0-9]*) return 1 ;; esac
    case " $VM_DIRS " in *" $1 "*) return 0 ;; esac
    return 1
}
vm_free_kb() { # 路径 -> 剩余 KB
    if [ "$1" = "$VM_TOP" ] && [ -n "${VM_TEST_FREE_KB:-}" ]; then echo "$VM_TEST_FREE_KB"; return 0; fi
    if [ "$1" = "${SYS:-/nonexistent}" ] && [ -n "${VM_TEST_IMGFREE_KB:-}" ]; then echo "$VM_TEST_IMGFREE_KB"; return 0; fi
    df -kP "$1" 2>/dev/null | awk 'NR == 2 { print $4 + 0 }'
}
vm_kb_of() { du -sk "$1" 2>/dev/null | awk '{ s = $1 } END { print s + 0 }'; }

# ---- 配置 ----
vm_conf_val() { sed -n "s/^$1=//p" "$VM_CONF" 2>/dev/null | tail -n 1 | tr -d '\r\n'; }
vm_conf_set() { # 键 值（值为空 = 删掉这一项）
    mkdir -p "$VM_ST" 2>/dev/null || return 1
    vm_t="$VM_CONF.tmp.$$"
    { grep -v "^$1=" "$VM_CONF" 2>/dev/null; [ -z "$2" ] || printf '%s=%s\n' "$1" "$2"; :; } > "$vm_t" 2>/dev/null && mv -f "$vm_t" "$VM_CONF" && return 0
    rm -f "$vm_t" 2>/dev/null; return 1
}
vm_enabled() { # 已开启的目录（只认白名单里的）
    for vm_e in $(vm_conf_val on | tr ',' ' '); do vm_dir_ok "$vm_e" && echo "$vm_e"; done
}
vm_is_on() { vm_dir_ok "$1" || return 1; case ",$(vm_conf_val on)," in *",$1,"*) return 0 ;; esac; return 1; }
vm_on_set() { # 目录 add|del
    vm_o=; for vm_e in $(vm_enabled); do [ "$vm_e" = "$1" ] || vm_o="${vm_o:+$vm_o,}$vm_e"; done
    [ "$2" = add ] && vm_o="${vm_o:+$vm_o,}$1"
    vm_conf_set on "$vm_o"
}
vm_id_new() { cat /proc/sys/kernel/random/uuid 2>/dev/null || echo "vm-$(date +%s)-$$"; }
vm_sentinel() { head -c 64 "$VM_ROOT/.vd-media-id" 2>/dev/null | tr -d '\r\n'; }

# 源是不是真的、是我们建的：vfat 挂着、哨兵对得上、目录在且不是链接。开机绑之前、运行中守护都用它。绝不会因为“目录是空的”就认。
vm_src_ok() {
    vm_dir_ok "$1" || return 1
    vm_isvfat || return 1
    vm_i=$(vm_conf_val id); [ -n "$vm_i" ] || return 1
    [ -f "$VM_ROOT/.vd-media-id" ] && [ ! -L "$VM_ROOT/.vd-media-id" ] || return 1
    [ "$(vm_sentinel)" = "$vm_i" ] || return 1
    [ -d "$VM_ROOT/$1" ] && [ ! -L "$VM_ROOT/$1" ]
}
# 第一次开启时建 VeraDroid-Media 和哨兵。哨兵已经有而 conf 里没有 id（用户删过 veradroid/）：认回哨兵里的 id。
vm_root_init() {
    vm_isvfat || return 1
    vm_i=$(vm_conf_val id)
    if [ -z "$vm_i" ]; then vm_i=$(vm_sentinel); [ -n "$vm_i" ] || vm_i=$(vm_id_new); vm_conf_set id "$vm_i" || return 1; fi
    mkdir -p "$VM_ROOT" 2>/dev/null || return 1
    if [ ! -f "$VM_ROOT/.vd-media-id" ]; then printf '%s\n' "$vm_i" > "$VM_ROOT/.vd-media-id.tmp" && mv -f "$VM_ROOT/.vd-media-id.tmp" "$VM_ROOT/.vd-media-id" || return 1
    elif [ "$(vm_sentinel)" != "$vm_i" ]; then
        # 这是用户明确要求开启的那一刻：哨兵是我们自己建的，以哨兵为准
        vm_conf_set id "$(vm_sentinel)" || return 1
    fi
    if [ ! -f "$VM_ROOT/README.txt" ]; then
        cat > "$VM_ROOT/README.txt" 2>/dev/null <<'EOF'
这里是 VeraDroid 的“书和媒体放在 Kindle 空间”：每个文件夹（Books、Download、Movies ……）就是 Android 里 内部存储 的同名文件夹。
接电脑可以直接往里拷文件；Android 里在对应文件夹里就能看到。
不要删除这个文件夹，也不要删除里面的 .vd-media-id（VeraDroid 靠它确认这是自己的文件夹，没有它就不会把这里接进 Android）。
卸载 VeraDroid 不会删除这里的文件。要把文件放回 Android 存储，在 VeraDroid 设置 → 存储空间 里关闭对应的开关。
FAT32 的限制：单个文件不能超过 4 GB；文件名不能含 \ : * ? " < > | ；大小写不敏感。VeraDroid 搬不了的文件留在 Android 存储的 <文件夹>_in_image 里。
EOF
    fi
    return 0
}

# ---- 待办 / 结果 ----
vm_want_get() { sed -n "s/^$1=//p" "$VM_WANT" 2>/dev/null | tail -n 1 | tr -cd 'a-z'; }
vm_want_set() { # 目录 on|off|"" （空 = 删掉）
    mkdir -p "$VM_ST" 2>/dev/null || return 1
    vm_t="$VM_WANT.tmp.$$"
    { grep -v "^$1=" "$VM_WANT" 2>/dev/null; [ -z "$2" ] || printf '%s=%s\n' "$1" "$2"; :; } > "$vm_t" 2>/dev/null || { rm -f "$vm_t"; return 1; }
    if [ -s "$vm_t" ]; then mv -f "$vm_t" "$VM_WANT"; else rm -f "$vm_t" "$VM_WANT"; fi
}
vm_last() { # 结果 操作 目录 搬了 留下 原因 MB
    mkdir -p "$VM_ST" 2>/dev/null
    { echo "time=$(date '+%F %T')"; echo "result=$1"; echo "op=$2"; echo "dir=$3"; echo "moved=$4"; echo "left=$5"; echo "reason=$6"; echo "mb=$7"; } > "$VM_LAST.tmp" 2>/dev/null && mv -f "$VM_LAST.tmp" "$VM_LAST"
    vm_log "result: $1 $2 $3 moved=$4 left=$5 reason=$6 mb=$7"
    if [ -d "${X:-/nonexistent}/ctl" ]; then cp "$VM_LAST" "$X/ctl/media.last.tmp" 2>/dev/null && chmod 644 "$X/ctl/media.last.tmp" && mv -f "$X/ctl/media.last.tmp" "$X/ctl/media.last"; fi
    return 0
}
vm_progress() { # 阶段 完成 总数
    if type splash >/dev/null 2>&1; then
        vm_pc=36     # splash 的第二个参数是字号：以前把进度换算成 20–80 传进去，字从小一路变到 80 像素（完整版走查 12-24）
        splash "VeraDroid：正在整理 $VM_CUR 里的文件（$1 ${2:-0}/${3:-0}），请不要关机" "$vm_pc" 2>/dev/null
    fi
    echo "phase=$1 dir=$VM_CUR done=${2:-0} total=${3:-0}" > "$VM_ST/media.progress" 2>/dev/null
    return 0
}

# ---- 内容核对 ----
vm_same() { # 两个文件大小和内容都一样
    [ "$(stat -c %s "$1" 2>/dev/null)" = "$(stat -c %s "$2" 2>/dev/null)" ] || return 1
    [ "$(stat -c %s "$1" 2>/dev/null)" != "" ] || return 1
    [ "$VM_VERIFY" = size ] && return 0
    if command -v cmp >/dev/null 2>&1; then cmp -s "$1" "$2"; return $?; fi
    vm_a=$(md5sum < "$1" 2>/dev/null | cut -d' ' -f1); vm_b=$(md5sum < "$2" 2>/dev/null | cut -d' ' -f1)
    [ -n "$vm_a" ] && [ "$vm_a" = "$vm_b" ]
}
vm_dropcache() { sync 2>/dev/null; echo 3 > /proc/sys/vm/drop_caches 2>/dev/null; return 0; }

# ---- 迁移清单 ----
# 输入（find 的原始输出）：“大小<TAB>./相对路径”。输出：“大小<TAB>原路径<TAB>目标路径”，或“SKIP<TAB>原因<TAB>原路径”。
# 去 vfat：非法字符换 _、结尾的点 / 空格换 _、整条路径（不分大小写）重名加 ~N；单个文件超过 4 GB 的跳过。去 ext4（mode=off）：路径照旧。
vm_plan_awk() { # on|off
    awk -v mode="$1" -v maxsz="$VM_FATMAX" '
    BEGIN { FS = "\n"; for (c = 1; c < 32; c++) ctl = ctl sprintf("%c", c); ctl = ctl sprintf("%c", 127) }
    {
        i = index($0, "\t"); if (i < 1) next
        sz = substr($0, 1, i - 1) + 0; rel = substr($0, i + 1); sub(/^\.\//, "", rel)
        if (rel == "" ) next
        if (index(rel, "\t") > 0) { print "SKIP\tname\t" rel; next }
        if (mode == "on" && sz > maxsz) { print "SKIP\ttoobig\t" rel; next }
        out = rel
        if (mode == "on") {
            n = split(rel, p, "/"); out = ""
            for (k = 1; k <= n; k++) {
                c = p[k]
                gsub(/[\\:*?"<>|]/, "_", c)
                for (j = 1; j <= length(c); j++) if (index(ctl, substr(c, j, 1)) > 0) c = substr(c, 1, j - 1) "_" substr(c, j + 1)
                while (c ~ /[. ]$/) c = substr(c, 1, length(c) - 1) "_"
                if (c == "") c = "_"
                out = out "" (k > 1 ? "/" : "") c
            }
        }
        key = tolower(out)
        if (key in seen) {
            base = out; ext = ""
            if (match(out, /\.[A-Za-z0-9_]+$/)) { base = substr(out, 1, RSTART - 1); ext = substr(out, RSTART) }
            for (j = 1; ; j++) { cand = base "~" j ext; if (!(tolower(cand) in seen)) break }
            out = cand; key = tolower(out)
        }
        seen[key] = 1
        print sz "\t" rel "\t" out
    }'
}
# vm_plan 模式 目录名 源 目标：写 $VM_ST/media.plan.<目录>；设置 VM_P_N（要搬的个数）VM_P_SKIP（跳过的）VM_P_KB（要搬的总大小，KB）
vm_plan() {
    VM_P_N=0; VM_P_SKIP=0; VM_P_KB=0
    vm_pf=$VM_ST/media.plan.$2; vm_raw=$vm_pf.raw
    mkdir -p "$VM_ST" 2>/dev/null || return 1
    ( cd "$3" 2>/dev/null && find . -type f -print0 2>/dev/null | xargs -0 stat -c '%s	%n' 2>/dev/null ) > "$vm_raw" 2>/dev/null
    # xargs -0 / find -print0 用不了的固件：清单会是空的，源里却有文件。这时宁可不动
    if [ ! -s "$vm_raw" ] && [ -n "$(find "$3" -type f 2>/dev/null | head -n 1)" ]; then rm -f "$vm_raw"; return 2; fi
    vm_plan_awk "$1" < "$vm_raw" > "$vm_pf.awk" 2>/dev/null || { rm -f "$vm_raw" "$vm_pf.awk"; return 2; }
    rm -f "$vm_raw"
    : > "$vm_pf.tmp"
    vm_tab=$(printf '\t')
    while IFS="$vm_tab" read -r vm_a vm_b vm_c; do
        [ -n "$vm_a" ] || continue
        if [ "$vm_a" = SKIP ]; then printf 'SKIP\t%s\t%s\n' "$vm_b" "$vm_c" >> "$vm_pf.tmp"; VM_P_SKIP=$((VM_P_SKIP + 1)); continue; fi
        # 目标那边已经有同名的（上次没做完留下的，或者用户自己放的）：内容一样就认；不一样就改名，绝不覆盖
        if [ -e "$4/$vm_c" ] || [ -L "$4/$vm_c" ]; then
            if [ -f "$3/$vm_b" ] && [ ! -L "$4/$vm_c" ] && vm_same "$3/$vm_b" "$4/$vm_c"; then :
            else
                vm_bs=${vm_c%.*}; vm_ex=; [ "$vm_bs" != "$vm_c" ] && vm_ex=.${vm_c##*.}
                case "$vm_ex" in *[!A-Za-z0-9_.]*|*/*) vm_bs=$vm_c; vm_ex= ;; esac
                vm_j=1; while [ -e "$4/$vm_bs~$vm_j$vm_ex" ] || [ -L "$4/$vm_bs~$vm_j$vm_ex" ]; do vm_j=$((vm_j + 1)); done
                vm_c=$vm_bs~$vm_j$vm_ex
            fi
        fi
        printf '%s\t%s\t%s\n' "$vm_a" "$vm_b" "$vm_c" >> "$vm_pf.tmp"
        VM_P_N=$((VM_P_N + 1)); VM_P_KB=$((VM_P_KB + (vm_a + 1023) / 1024))
    done < "$vm_pf.awk"
    rm -f "$vm_pf.awk"
    mv -f "$vm_pf.tmp" "$vm_pf"
}

# 目标路径的上一级目录建好；失败（名字不被文件系统接受等）返回 1
vm_copy_one() { # 原 目标
    mkdir -p "${2%/*}" 2>/dev/null || return 1
    rm -f "$2.vdpart" 2>/dev/null
    cp "$1" "$2.vdpart" 2>/dev/null || { rm -f "$2.vdpart" 2>/dev/null; return 1; }
    [ "$(stat -c %s "$1" 2>/dev/null)" = "$(stat -c %s "$2.vdpart" 2>/dev/null)" ] || { rm -f "$2.vdpart" 2>/dev/null; return 1; }
    touch -r "$1" "$2.vdpart" 2>/dev/null
    if [ -n "${VM_TEST_CORRUPT:-}" ] && [ "${1##*/}" = "$VM_TEST_CORRUPT" ]; then printf 'X' | dd of="$2.vdpart" bs=1 count=1 conv=notrunc 2>/dev/null; fi
    mv "$2.vdpart" "$2" 2>/dev/null || { rm -f "$2.vdpart" 2>/dev/null; return 1; }
    echo "$2" >> "$VM_ST/media.created" 2>/dev/null
    return 0
}

# 迁回系统盘（ext4）后，把宿主 root 拷回来的目录 / 文件归还给 Android media_rw（1023:1023）并恢复可写权限（不跟随符号链接）
vm_fix_ext4_perms() {
    [ ! -L "$1" ] && [ -d "$1" ] || return 0
    find "$1" ! -type l -exec chown 1023:1023 {} + 2>/dev/null || chown -R 1023:1023 "$1" 2>/dev/null || true
    find "$1" -type d ! -type l -exec chmod 777 {} + 2>/dev/null || chmod -R a+rwX "$1" 2>/dev/null || true
    find "$1" -type f ! -type l -exec chmod 666 {} + 2>/dev/null || true
}

# ---- 迁移一个目录（Android 没在运行时）----
# vm_move 模式 目录：on = 系统盘 -> vfat；off = vfat -> 系统盘。结果写 media.last。返回 0 = 完成（含 partial），1 = 没做（refused / failed）
vm_move() {
    vm_mode=$1; VM_CUR=$2
    vm_dir_ok "$VM_CUR" || { vm_last refused "$vm_mode" "$VM_CUR" 0 0 baddir 0; return 1; }
    if ! vm_applicable; then vm_last refused "$vm_mode" "$VM_CUR" 0 0 notapplicable 0; return 1; fi
    [ -d "${SYS:-/nonexistent}/data/media" ] || { vm_last refused "$vm_mode" "$VM_CUR" 0 0 nodata 0; return 1; }
    vm_img=$SYS/data/media/0/$VM_CUR
    # legacy（link 风格）：开着的时候这里是指向容器里 $VM_MP/<目录> 的符号链接，宿主上是悬空的。只认我们自己的链接，换回真目录
    if [ -L "$vm_img" ]; then
        if [ "$(readlink "$vm_img" 2>/dev/null)" = "$VM_MP/$VM_CUR" ]; then rm -f "$vm_img"; mkdir -p "$vm_img" 2>/dev/null; chmod 777 "$vm_img" 2>/dev/null
        else vm_last refused "$vm_mode" "$VM_CUR" 0 0 islink 0; return 1; fi
    fi
    if [ "$vm_mode" = on ]; then
        vm_sd=$vm_img; vm_dd=$VM_ROOT/$VM_CUR
        vm_root_init || { vm_last failed on "$VM_CUR" 0 0 rootinit 0; return 1; }
        mkdir -p "$vm_dd" 2>/dev/null || { vm_last failed on "$VM_CUR" 0 0 mkdir 0; return 1; }
        mkdir -p "$vm_sd" 2>/dev/null
    else
        vm_sd=$VM_ROOT/$VM_CUR; vm_dd=$vm_img
        mkdir -p "$vm_dd" 2>/dev/null || { vm_last failed off "$VM_CUR" 0 0 mkdir 0; return 1; }
    fi
    # 源不能是链接、不能有东西挂在上面（绝不穿过挂载动手）
    if [ -L "$vm_sd" ]; then vm_last refused "$vm_mode" "$VM_CUR" 0 0 islink 0; return 1; fi
    if [ -d "$vm_sd" ] && type mounts_under >/dev/null 2>&1 && mounts_under "$vm_sd" 1; then vm_last refused "$vm_mode" "$VM_CUR" 0 0 mounted 0; return 1; fi
    if [ "$vm_mode" = off ] && [ ! -d "$vm_sd" ]; then
        vm_fix_ext4_perms "$vm_dd"
        vm_on_set "$VM_CUR" del; vm_last ok off "$VM_CUR" 0 0 empty 0; return 0
    fi
    [ -d "$vm_sd" ] || { vm_last ok "$vm_mode" "$VM_CUR" 0 0 empty 0; [ "$vm_mode" = on ] && vm_on_set "$VM_CUR" add; return 0; }
    # 上次留下的半截文件（只认我们自己的后缀）
    find "$vm_dd" -type f -name '*.vdpart' -exec rm -f {} \; 2>/dev/null
    vm_plan "$vm_mode" "$VM_CUR" "$vm_sd" "$vm_dd"; vm_rc=$?
    [ $vm_rc = 0 ] || { vm_last failed "$vm_mode" "$VM_CUR" 0 0 planfail 0; return 1; }
    vm_pf=$VM_ST/media.plan.$VM_CUR
    vm_mb=$((VM_P_KB / 1024))
    # 空间：迁到 vfat 要给 Kindle 留 VM_KEEP；迁回系统盘要给系统盘留 VM_IMGKEEP。不够就一个字节都不动。
    if [ "$vm_mode" = on ]; then vm_fr=$(vm_free_kb "$VM_TOP"); vm_kp=$VM_KEEP; vm_why=nospace
    else vm_fr=$(vm_free_kb "$SYS"); vm_kp=$VM_IMGKEEP; vm_why=noroom; fi
    vm_num "$vm_fr" || vm_fr=0
    if [ $((VM_P_KB + vm_kp * 1024)) -gt "$vm_fr" ]; then
        vm_log "$vm_mode $VM_CUR refused: need $vm_mb MB + $vm_kp MB spare, free $((vm_fr / 1024)) MB"
        rm -f "$vm_pf"; vm_last refused "$vm_mode" "$VM_CUR" 0 "$VM_P_N" "$vm_why" "$vm_mb"; return 1
    fi
    if [ "$VM_P_KB" -gt 65536 ] && type st_battery_ok >/dev/null 2>&1 && ! st_battery_ok; then
        rm -f "$vm_pf"; vm_last refused "$vm_mode" "$VM_CUR" 0 "$VM_P_N" battery "$vm_mb"; return 1
    fi
    vm_log "$vm_mode $VM_CUR: $VM_P_N files, $vm_mb MB, $VM_P_SKIP skipped"
    # 改过名的、留在 Android 存储里没搬的，记在 VeraDroid-Media/.vd-renames.txt（电脑上能看到）
    if [ "$vm_mode" = on ]; then
        awk -F'\t' -v d="$VM_CUR" '$1 == "SKIP" { print d "/" $3 "  (stays in Android storage: " $2 ")"; next } $2 != $3 { print d "/" $2 "  ->  " d "/" $3 }' "$vm_pf" >> "$VM_ROOT/.vd-renames.txt" 2>/dev/null
    fi
    # 第一遍：拷贝（拷不了的留着，不影响别的）
    vm_i=0; vm_fail=0; vm_tab=$(printf '\t')
    [ -f "$VM_ST/media.created" ] || : > "$VM_ST/media.created"
    while IFS="$vm_tab" read -r vm_a vm_b vm_c; do
        [ "$vm_a" = SKIP ] && continue
        vm_i=$((vm_i + 1)); [ $((vm_i % 20)) = 0 ] && vm_progress 拷贝 "$vm_i" "$VM_P_N"
        if [ -n "${VM_TEST_DIE_COPY:-}" ] && [ "$vm_i" -gt "$VM_TEST_DIE_COPY" ]; then exit 9; fi
        [ -e "$vm_sd/$vm_b" ] || continue                         # 原件已经搬走了（上次做完的）
        [ -e "$vm_dd/$vm_c" ] && continue                         # 目标已经在（核对留给第二遍）
        vm_copy_one "$vm_sd/$vm_b" "$vm_dd/$vm_c" || { vm_fail=$((vm_fail + 1)); vm_log "copy failed: $vm_b"; }
    done < "$vm_pf"
    # 第二遍：先同步、清缓存（核对读的是盘上的，不是内存里的），再逐个核对，核对通过的才删原件
    vm_progress 核对 0 "$VM_P_N"; vm_dropcache
    vm_i=0; vm_moved=0; vm_bad=0
    while IFS="$vm_tab" read -r vm_a vm_b vm_c; do
        [ "$vm_a" = SKIP ] && continue
        vm_i=$((vm_i + 1)); [ $((vm_i % 20)) = 0 ] && vm_progress 核对 "$vm_i" "$VM_P_N"
        if [ -n "${VM_TEST_DIE_VERIFY:-}" ] && [ "$vm_i" -gt "$VM_TEST_DIE_VERIFY" ]; then exit 9; fi
        if [ ! -e "$vm_sd/$vm_b" ]; then [ -e "$vm_dd/$vm_c" ] && vm_moved=$((vm_moved + 1)); continue; fi
        if [ -e "$vm_dd/$vm_c" ] && vm_same "$vm_sd/$vm_b" "$vm_dd/$vm_c"; then
            rm -f "$vm_sd/$vm_b" && vm_moved=$((vm_moved + 1)) || vm_bad=$((vm_bad + 1))
        else
            vm_bad=$((vm_bad + 1)); vm_log "verify failed, original kept: $vm_b"
            # 目标那份坏了：只删这次迁移自己新建的（media.created 里有的），用户原来就有的不动
            if [ -e "$vm_dd/$vm_c" ] && grep -Fxq -- "$vm_dd/$vm_c" "$VM_ST/media.created" 2>/dev/null; then rm -f "$vm_dd/$vm_c"; fi
        fi
    done < "$vm_pf"
    sync 2>/dev/null
    # 空目录收掉（rmdir 非空会失败，没有关系）；还剩东西的 = 没搬成的
    find "$vm_sd" -mindepth 1 -depth -type d -exec rmdir {} \; 2>/dev/null
    vm_left=0
    if [ -n "$(find "$vm_sd" -mindepth 1 2>/dev/null | head -n 1)" ]; then vm_left=$(find "$vm_sd" -mindepth 1 \( -type f -o -type l \) 2>/dev/null | wc -l | tr -d ' '); [ "${vm_left:-0}" -gt 0 ] || vm_left=1; fi
    rm -f "$vm_pf" "$VM_ST/media.created" "$VM_ST/media.progress"
    if [ "$vm_mode" = on ]; then
        if [ "$vm_moved" -eq 0 ] && [ "$vm_left" -gt 0 ]; then vm_last failed on "$VM_CUR" 0 "$vm_left" copyfail "$vm_mb"; return 1; fi
        if [ "$vm_left" -gt 0 ]; then
            # 没搬成的留在 Android 存储里，目录改名 <目录>_in_image（用户看得到），再给 Android 一个空的挂载点
            vm_ks=${vm_sd}_in_image; [ -e "$vm_ks" ] && vm_ks=${vm_sd}_in_image-$(date +%Y%m%d-%H%M%S)
            mv "$vm_sd" "$vm_ks" || { vm_last failed on "$VM_CUR" "$vm_moved" "$vm_left" renamefail "$vm_mb"; return 1; }
            mkdir -p "$vm_sd"; chmod 777 "$vm_sd" 2>/dev/null
            vm_log "on $VM_CUR: $vm_left files could not be moved, kept in ${vm_ks##*/}"
        fi
        chmod 777 "$vm_dd" 2>/dev/null
        vm_on_set "$VM_CUR" add || { vm_last failed on "$VM_CUR" "$vm_moved" "$vm_left" conf "$vm_mb"; return 1; }
        vm_conf_set decided 1
        [ "$vm_left" -gt 0 ] && vm_r=partial || vm_r=ok
        vm_last "$vm_r" on "$VM_CUR" "$vm_moved" "$vm_left" "" "$vm_mb"
        return 0
    fi
    # off：留在 vfat 上没搬成的（核对失败的）还在原处；全搬完了就把空目录拿掉
    if [ "$vm_left" -eq 0 ]; then rmdir "$vm_sd" 2>/dev/null; fi
    vm_fix_ext4_perms "$vm_dd"
    if [ "$vm_moved" -eq 0 ] && [ "$vm_left" -gt 0 ]; then vm_last failed off "$VM_CUR" 0 "$vm_left" copyfail "$vm_mb"; return 1; fi
    vm_on_set "$VM_CUR" del || { vm_last failed off "$VM_CUR" "$vm_moved" "$vm_left" conf "$vm_mb"; return 1; }
    [ "$vm_left" -gt 0 ] && vm_r=partial || vm_r=ok
    vm_last "$vm_r" off "$VM_CUR" "$vm_moved" "$vm_left" "" "$vm_mb"
    return 0
}

# 开机前、容器起来之前：把用户点过的开关落实（veradroid.sh 在 storage_mount 之后、container_start 之前调）。没有待办就什么都不做。
media_prepare() {
    [ -f "$VM_WANT" ] || return 0
    vm_applicable || { vm_log "prepare: not applicable here, dropping the pending changes"; rm -f "$VM_WANT"; vm_last refused set - 0 0 notapplicable 0; return 0; }
    grep -q " ${SYS:-/nonexistent} " /proc/mounts 2>/dev/null || [ -n "${VM_TEST_FS:-}" ] || { vm_log "prepare: system image not mounted, keeping the pending changes"; return 0; }
    for vm_d in $VM_DIRS; do
        vm_w=$(vm_want_get "$vm_d"); [ -n "$vm_w" ] || continue
        case "$vm_w" in
        on)  if vm_is_on "$vm_d"; then vm_want_set "$vm_d" ""; continue; fi
             ( vm_move on "$vm_d" ); vm_rc=$? ;;
        off) if ! vm_is_on "$vm_d"; then vm_want_set "$vm_d" ""; continue; fi
             ( vm_move off "$vm_d" ); vm_rc=$? ;;
        *)   vm_want_set "$vm_d" ""; continue ;;
        esac
        # 做完（成功，或明确拒绝 / 失败并写了结果：返回 0 或 1）就划掉；被打断（子 shell 被杀、断电）时待办留着，下次启动接着做
        if [ "$vm_rc" = 0 ] || [ "$vm_rc" = 1 ]; then vm_want_set "$vm_d" ""; else vm_log "$vm_w $vm_d interrupted (rc=$vm_rc), will continue at the next start"; return 0; fi
        # 空间不够就不用再试别的目录了（别的目录多半也不够）
        [ "$(sed -n 's/^reason=//p' "$VM_LAST" 2>/dev/null)" = nospace ] && break
    done
    return 0
}

# ---- 命令（cmd.sh 的 media 命令；VeraHome 存储页）----
# media info | set <目录> on|off | cancel <目录>|all | dismiss
vm_info() {
    if ! vm_applicable; then
        echo "m.applicable=0"
        if [ ! -f "${SYSTEM_IMG:-$VM_TOP/veradroid-mini-sys.img}" ]; then echo "m.reason=shared"; elif ! vm_isvfat; then echo "m.reason=notvfat"; else echo "m.reason=nons"; fi
        return 0
    fi
    echo "m.applicable=1"; echo "m.style=$VM_STYLE"; echo "m.root=$VM_ROOT"
    set -- $(df -kP "$VM_TOP" 2>/dev/null | awk 'NR == 2 { printf "%d %d", $2 / 1024, $4 / 1024 }')
    vm_kt=${1:-0}; vm_kf=${2:-0}
    [ -z "${VM_TEST_FREE_KB:-}" ] || vm_kf=$((VM_TEST_FREE_KB / 1024))
    echo "m.ktotal=$vm_kt"; echo "m.kfree=$vm_kf"
    vm_fk=$(vm_free_kb "${SYS:-/nonexistent}"); vm_num "$vm_fk" && echo "m.imgfree=$((vm_fk / 1024))"
    vm_busy=0; [ -f "$VM_WANT" ] && vm_busy=1
    echo "m.pending=$vm_busy"
    for vm_d in $VM_DIRS; do
        vm_w=$(vm_want_get "$vm_d")
        if vm_is_on "$vm_d"; then
            vm_s=on; vm_src_ok "$vm_d" || vm_s=missing
            [ "$vm_w" = off ] && vm_s=pending-off
            echo "m.vsize.$vm_d=$(( $(vm_kb_of "$VM_ROOT/$vm_d") / 1024 ))"
        else
            vm_s=off; [ "$vm_w" = on ] && vm_s=pending-on
            echo "m.vsize.$vm_d=0"
        fi
        echo "m.dir.$vm_d=$vm_s"
        echo "m.isize.$vm_d=$(( $(vm_kb_of "${SYS:-/nonexistent}/data/media/0/$vm_d") / 1024 ))"
        [ -d "${SYS:-/nonexistent}/data/media/0/${vm_d}_in_image" ] && echo "m.inimage.$vm_d=1"
    done
    # 建议开启：用户还没表过态、Kindle 空闲够多、系统盘里的书 / 媒体很少（新装）。只是建议，不会自动做
    vm_sg=0
    if [ "$(vm_conf_val decided)" != 1 ] && [ -z "$(vm_enabled)" ] && [ "$vm_kf" -ge "$VM_SUGGEST_MB" ]; then
        vm_use=0; for vm_d in $VM_DIRS; do vm_use=$((vm_use + $(vm_kb_of "${SYS:-/nonexistent}/data/media/0/$vm_d"))); done
        [ "$vm_use" -lt 65536 ] && vm_sg=1
    fi
    echo "m.suggest=$vm_sg"
    [ -f "$VM_LAST" ] && sed -n 's/^\(time\|result\|op\|dir\|moved\|left\|reason\|mb\)=\([A-Za-z0-9 :._~-]*\)$/m.last.\1=\2/p' "$VM_LAST"
    return 0
}
vm_publish() { # 把 vm_info 交给桌面（ctl/media）
    [ -d "$X/ctl" ] || return 0
    vm_pt="$X/ctl/media.tmp.$$"
    vm_info > "$vm_pt" 2>/dev/null && chmod 644 "$vm_pt" && mv -f "$vm_pt" "$X/ctl/media"
    return 0
}
media_cmd() { # 整行参数
    vm_line=$1; set -f; set -- $vm_line; set +f
    case "$1" in
    info) vm_publish ;;
    set)  # set <目录> on|off：只记下来，要等下次启动 Android 时（开机前）才真正搬
        vm_dir_ok "$2" || { vm_log "set: refused name '$2'"; return 0; }
        case "$3" in on|off) ;; *) return 0 ;; esac
        vm_applicable || { vm_log "set $2 $3: not applicable on this model"; vm_publish; return 0; }
        if [ "$3" = on ] && vm_is_on "$2"; then vm_want_set "$2" ""; elif [ "$3" = off ] && ! vm_is_on "$2"; then vm_want_set "$2" ""; else vm_want_set "$2" "$3"; fi
        vm_conf_set decided 1
        vm_log "set $2 $3 (will be done the next time Android starts)"; vm_publish ;;
    cancel) if [ "$2" = all ]; then rm -f "$VM_WANT"; elif vm_dir_ok "$2"; then vm_want_set "$2" ""; fi; vm_publish ;;
    dismiss) vm_conf_set decided 1; vm_publish ;;
    esac
    return 0
}

# ---- 容器里的挂载（run_in_ns / chroot 的挂载阶段）----
# 开了的目录：$R$VM_MP/<目录> 先建好（根马上要只读）
media_mkmp() {
    vm_en=$(vm_enabled); [ -n "$vm_en" ] || return 0
    mkdir -p "$R$VM_MP" 2>/dev/null
    for vm_d in $vm_en; do mkdir -p "$R$VM_MP/$vm_d" 2>/dev/null; done
}
# 目标目录（$R/data/media/0/<目录>）整理成“空的真目录”：里面有东西（没挂时有人写过）就原样挪开，绝不删
vm_target_dir() {
    vm_tg=$1
    mkdir -p "${vm_tg%/*}" 2>/dev/null || return 1
    if [ -L "$vm_tg" ]; then rm -f "$vm_tg"
    elif [ -d "$vm_tg" ]; then
        if type mounts_under >/dev/null 2>&1 && mounts_under "$vm_tg" 1; then echo "veradroid: media: $vm_tg is still a mount point" >&2; return 1; fi
        if [ -n "$(ls -A "$vm_tg" 2>/dev/null)" ]; then
            mv "$vm_tg" "$vm_tg.stray-$(date +%Y%m%d-%H%M%S)" || return 1
            echo "veradroid: media: non-empty $vm_tg kept as ${vm_tg##*/}.stray-*" >&2
        fi
    elif [ -e "$vm_tg" ]; then mv "$vm_tg" "$vm_tg.stray-$(date +%Y%m%d-%H%M%S)" || return 1; fi
    mkdir -p "$vm_tg" 2>/dev/null; chmod 777 "$vm_tg" 2>/dev/null
    [ -d "$vm_tg" ] && [ ! -L "$vm_tg" ]
}
# 盖一层只读的空 tmpfs：Android 里看到的是空的只读目录，什么都写不进镜像
vm_guard_mount() { mount -t tmpfs -o ro,size=4k tmpfs "$1" 2>/dev/null; }
media_mount() {
    mkdir -p "$W" 2>/dev/null; rm -f "$W"/media.ok.* "$W"/media.drop.* 2>/dev/null
    for vm_d in $(vm_enabled); do
        vm_mpd=$R$VM_MP/$vm_d; vm_tg=$R/data/media/0/$vm_d
        [ -d "$vm_mpd" ] || mkdir -p "$vm_mpd" 2>/dev/null || { echo "veradroid: media: no mount point for $vm_d, not bound" >&2; continue; }
        vm_ok=
        if vm_src_ok "$vm_d" && mount --bind "$VM_ROOT/$vm_d" "$vm_mpd" 2>/dev/null; then vm_ok=1
        else
            echo "veradroid: media: $vm_d source not available (Kindle storage not mounted / not ours), guarding the empty directory" >&2
            vm_guard_mount "$vm_mpd" || echo "veradroid: media: cannot guard $vm_mpd" >&2
            echo "$(date +%s)" > "$W/media.drop.$vm_d"
        fi
        if [ "$VM_STYLE" = link ]; then
            # legacy：挂载点之外只放一个符号链接（installd 递归删除遇到链接只删链接本身）
            if vm_target_dir "$vm_tg" && rmdir "$vm_tg" 2>/dev/null && ln -s "$VM_MP/$vm_d" "$vm_tg"; then [ -n "$vm_ok" ] && : > "$W/media.ok.$vm_d"
            else echo "veradroid: media: link for $vm_d not in place" >&2; mkdir -p "$vm_tg" 2>/dev/null; fi
            continue
        fi
        if ! vm_target_dir "$vm_tg"; then echo "veradroid: media: $vm_tg not usable, $vm_d not bound" >&2; continue; fi
        if mount --bind "$vm_mpd" "$vm_tg" 2>/dev/null; then
            if ! mount -o remount,ro,bind "$vm_tg" 2>/dev/null; then
                umount "$vm_tg" 2>/dev/null; vm_guard_mount "$vm_tg"; vm_ok=; echo "veradroid: media: cannot bind $vm_d read-only, guarded instead" >&2
            fi
        else vm_guard_mount "$vm_tg"; vm_ok=; fi
        [ -n "$vm_ok" ] && : > "$W/media.ok.$vm_d"
    done
    return 0
}
# 开机完成后：可写层（afterboot.sh 在 klib_rw 之后调）。bind 风格才需要；链接风格挂载点本身就是可写的
media_rw() {
    [ "$VM_STYLE" = bind ] || return 0
    vm_en=$(vm_enabled); [ -n "$vm_en" ] || return 0
    rd vm_p "$W/pid"; [ -n "$vm_p" ] || return 1
    vm_ch=; fis "$W/mode" chroot && vm_ch=1
    vm_pref=; [ -n "$vm_ch" ] || vm_pref=$(vd_in)
    for vm_d in $vm_en; do
        [ -f "$W/media.ok.$vm_d" ] || continue
        vm_src_ok "$vm_d" || { vm_log "rw: $vm_d source went away, staying read-only"; continue; }
        if [ -n "$vm_ch" ]; then mount --bind "$VM_ROOT/$vm_d" "$R/data/media/0/$vm_d" 2>>"${LOG:-/dev/null}"; vm_tt=/proc/mounts vm_m=$R/data/media/0/$vm_d
        elif [ -n "$vm_pref" ]; then $vm_pref /system/bin/mount -o bind "$VM_MP/$vm_d" "/data/media/0/$vm_d" 2>>"${LOG:-/dev/null}"; vm_tt=/proc/$vm_p/mounts vm_m=/data/media/0/$vm_d
        else continue; fi
        if grep " $vm_m " "$vm_tt" 2>/dev/null | tail -n 1 | grep -q ' rw[,]'; then vm_log "rw: $vm_d writable (Kindle storage)"; else vm_log "!!! rw: $vm_d is still read-only in Android"; fi
    done
    return 0
}
# 开机前记下各目录里的文件个数，开机完成后核对：少了就大声记下来（不会自己删用户的文件，这里只是报警）
media_snapshot() {
    vm_en=$(vm_enabled); [ -n "$vm_en" ] || { rm -f "$W/media.before"; return 0; }
    : > "$W/media.before"
    for vm_d in $vm_en; do vm_src_ok "$vm_d" && echo "$vm_d $(find "$VM_ROOT/$vm_d" -type f 2>/dev/null | wc -l | tr -d ' ')" >> "$W/media.before"; done
    return 0
}
media_verify() {
    [ -s "$W/media.before" ] || return 0
    while read -r vm_d vm_n; do
        vm_m=$(find "$VM_ROOT/$vm_d" -type f 2>/dev/null | wc -l | tr -d ' ')
        if [ "${vm_m:-0}" -lt "${vm_n:-0}" ]; then
            vm_msg="!!! MEDIA LOSS: $VM_ROOT/$vm_d had $vm_n files before boot, $vm_m after"
            vm_log "$vm_msg"; echo "veradroid: $vm_msg" > /dev/kmsg 2>/dev/null
            echo "[$(date '+%F %T')] $vm_msg" >> "$VM_LOGDIR/MEDIA-LOSS.log" 2>/dev/null
        fi
    done < "$W/media.before"
    return 0
}
# 看门狗每个周期调一次：vfat 掉线了就把目录盖成只读空目录（不自动接回：恢复靠重启 Android）
media_guard() {
    # 不看 media.conf：vfat 掉线时它（在 vfat 上）也读不到了；只看开机时挂好的标记（tmpfs）
    ls "$W"/media.ok.* >/dev/null 2>&1 || return 0
    vm_pref=; vm_ch=; fis "$W/mode" chroot && vm_ch=1
    [ -n "$vm_ch" ] || vm_pref=$(vd_in) || return 0
    for vm_f in "$W"/media.ok.*; do
        vm_d=${vm_f##*/media.ok.}
        vm_dir_ok "$vm_d" || continue
        [ -f "$W/media.drop.$vm_d" ] && continue
        vm_src_ok "$vm_d" && continue
        # 掉线：在容器里的目标目录上盖只读 tmpfs（链接风格盖在挂载点上）
        if [ "$VM_STYLE" = link ]; then vm_at=$VM_MP/$vm_d; else vm_at=/data/media/0/$vm_d; fi
        if [ -n "$vm_ch" ]; then vm_gp=$R$vm_at; mount -t tmpfs -o ro,size=4k tmpfs "$vm_gp" 2>/dev/null
        else $vm_pref /system/bin/mount -t tmpfs -o ro,size=4k tmpfs "$vm_at" 2>/dev/null; fi
        echo "$(date +%s)" > "$W/media.drop.$vm_d"
        vm_log "!!! $vm_d: Kindle storage went away while Android is running, directory is now an empty read-only folder (restart Android to reconnect)"
        type notice >/dev/null 2>&1 && notice "Kindle 存储暂时不可用" "「$vm_d」文件夹放在 Kindle 空间里，现在读不到（可能正在连接电脑或在检查磁盘）。已暂时变成空的只读文件夹，里面的文件没有丢。重启 Android 后恢复。"
    done
    return 0
}
