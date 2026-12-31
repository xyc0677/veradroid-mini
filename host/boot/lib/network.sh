# SPDX-License-Identifier: GPL-3.0-or-later
# 网络：Kindle 内核没有 veth，容器有自己的 net 命名空间，用 slirp4netns（用户态 NAT，官方静态二进制）经 /dev/net/tun
# 在里面造 eth0。容器内网段刻意避开常见的 10.0.2.0/24、198.18/15（Clash）、100.64/10（Tailscale）、172.17（Docker）、10.233（K8s）。
# 系统里的 Wi-Fi 是假的：真正的 Wi-Fi 连接由 Kindle 管，系统只看到一块 eth0。
# 读小文件不起进程（看门狗一轮里七成的外部命令是 $(cat 小文件)，走查 12-25）。每个用到的文件自己带一份定义：有的库会被单独引用。
# fis <文件> <值>：文件第一行等于这个值（代替 [ "$(cat f 2>/dev/null)" = v ]）；rd <变量> <文件>：第一行读进变量，读不了时变量为空并返回 1。
fis() { _fi=; [ -r "$1" ] && { read -r _fi < "$1"; } 2>/dev/null; [ "$_fi" = "$2" ]; }
rd() { eval "$1="; [ -r "$2" ] || return 1; { read -r "$1" < "$2"; } 2>/dev/null; return 0; }
NET=10.168.77
SLIRP=$VD/bin/slirp4netns

# 给安卓的上游 DNS：Kindle 自己现在用的（Wi-Fi 下发的，只要 IPv4、不要回环）在前，ANDROID_DNS（公共 DNS）在后兜底，去重。
# 以前公共 DNS 在前：slirp 只用第一个，hostnet 也只取前两个，校园网 / 公司网拦外部 DNS 时 Kindle 能上网、安卓里的应用
# 却解析不了域名（#245 KPW3：“Kindle 已联网，微信读书联网失败”，DNS 只剩 223.5.5.5 / 223.6.6.6）。
dns_upstream() {
    { sed -n 's/^nameserver[[:space:]]*\([0-9]\{1,3\}\.[0-9]\{1,3\}\.[0-9]\{1,3\}\.[0-9]\{1,3\}\)[[:space:]]*$/\1/p' "$(readlink -f /etc/resolv.conf)" 2>/dev/null | grep -v '^127\.'
      for d in $ANDROID_DNS; do echo "$d"; done; } | awk 'NF && !seen[$1]++'
}
net_setup() {
    rm -f $W/wifi.psna   # 网络重建（开机 / slirp 重启）后重新试一次能不能切 Wi-Fi 省电
    # DNS：Kindle 当前的在前，ANDROID_DNS 在后（dns_upstream）。只在 slirp 自己的 mount 命名空间里 bind，不动 Kindle 的 /etc
    dns_upstream | sed 's/^/nameserver /' > $W/resolv.conf
    # Wi-Fi 省电模式默认开着（电池优先）：WIFI_PS=off，或 auto 下有人在用 / 传书 / 下载时（wifi_ps_tick、action.sh poke）才关
    [ "${WIFI_PS:-auto}" = off ] && wifi_ps_off
    # Issue #7: chroot/hostnet devices must have $X/hostnet ready BEFORE container_start so VdHostNet never races net_start
    if type hostns >/dev/null 2>&1 && hostns; then
        hostnet_fix_rules
        hostnet_write
    fi
    return 0
}

# Wi-Fi 省电。设置 WIFI_PS：
#   on   = 一直保持 Kindle 自己的省电模式（省电，下载慢）
#   off  = Android 运行期间关掉省电（下载快、耗电多）；回到 Kindle / 屏保 / 停止时恢复
#   auto = 智能省电（默认）：有人在用（WIFI_ACTIVE_S 秒内摸过屏，默认 60）、传书开着、商店 / 字体 / OTA 在下载、
#          或 Wi-Fi 上正在大量收数据时关掉省电；放下超过 WIFI_ACTIVE_S 秒、静读（一直翻页但 WIFI_QUIET_S 秒没走网络，翻页不联网）、
#          屏保、冻结、回到 Kindle 时恢复（最近有大量下载时不恢复）。静读中看到网络流量（下一章 / 目录 / 书架）再关。
#          802.11 省电模式下网卡按 beacon / DTIM 间隔醒来收包，每个请求往返多 100–300 ms，微信读书开书架 / 封面 / 目录是一串小请求，
#          全叠在一起；摸屏那一下（action.sh poke）就关省电，不等看门狗（20 秒一轮）。WIFI_ACTIVE_S=0 回到只看传书 / 下载的旧行为。
#          判断只读 /sys 里网卡的收包字节数和触摸时间戳，不发包。驱动不支持切换（iw / iwconfig 都设不上）时记 $W/wifi.psna，以后跳过。
# 只恢复我们自己关掉的（$W/wifi.ps 标记）：用户或 Kindle 本来就关着省电时不去动它。
wifi_dev() { for d in wlan0 eth0; do [ -d ${NET_SYS:-/sys/class/net}/$d ] && { echo $d; return 0; }; done; echo wlan0; }
wifi_ps_state() { # 输出 on / off / 空（读不到）
    d=$(wifi_dev)
    if command -v iw >/dev/null 2>&1; then
        s=$(iw dev $d get power_save 2>/dev/null | sed -n 's/.*[Pp]ower save: *\(o[nf]*\).*/\1/p')
        [ -n "$s" ] && { echo $s; return 0; }
    fi
    iwconfig $d 2>/dev/null | sed -n 's/.*Power Management:\(o[nf]*\).*/\1/p'
}
wifi_ps_set() { # on|off
    d=$(wifi_dev)
    if command -v iw >/dev/null 2>&1 && iw dev $d set power_save $1 2>/dev/null; then return 0; fi
    iwconfig $d power $1 2>/dev/null
}
# 运行期间关 Wi-Fi 省电（回到 Kindle 时 stop.sh / do_exit 恢复）。$1 = 原因（只进日志）
wifi_ps_off() {
    [ -f $W/wifi.ps ] || [ -f $W/wifi.psna ] && return 0
    _wo_s=$(wifi_ps_state)
    if [ "$_wo_s" = on ]; then
        if wifi_ps_set off; then read -r _wo_u _ < ${NET_UPTIME:-/proc/uptime} 2>/dev/null; echo "${_wo_u%%.*}" > $W/wifi.ps; t "wifi: power saving off (${1:-${WIFI_PS:-auto}})"
        else : > $W/wifi.psna; t "wifi: power saving can not be switched on $(wifi_dev) (driver), auto mode skipped"; fi
    elif [ -z "$_wo_s" ] && ! command -v iw >/dev/null 2>&1 && ! command -v iwconfig >/dev/null 2>&1; then
        : > $W/wifi.psna   # 两个工具都没有：以后每轮 / 每次摸屏都不再试
    fi
    return 0
}
wifi_ps_restore() { [ -f $W/wifi.quiet ] && rm -f $W/wifi.quiet; [ -f $W/wifi.ps ] && { wifi_ps_set on || [ "$(wifi_ps_state)" = on ]; } && rm -f $W/wifi.ps && t "wifi: power saving restored"; return 0; }
# 有人在用：WIFI_ACTIVE_S 秒内摸过屏幕。时间戳：veradroid-input 每次按下写 $X/lasttouch（有的机型），
# action.sh 的 poke 最多 20 秒写一次 $W/lastinput（三条线都有）；取较新的。墙上时钟被 NTP 往回拨时差值为负，超过 5 秒不算。
wifi_ps_active() {
    _wpa_s=${WIFI_ACTIVE_S:-60}; case "$_wpa_s" in ''|*[!0-9]*) _wpa_s=60 ;; esac
    [ "$_wpa_s" -gt 0 ] || return 1
    _wpa_now=${1:-$(date +%s)}; _wpa_lt=0
    for _wpa_t in $(stat -c %Y $W/lastinput $X/lasttouch 2>/dev/null); do
        case "$_wpa_t" in ''|*[!0-9]*) continue ;; esac
        [ "$_wpa_t" -gt "$_wpa_lt" ] && _wpa_lt=$_wpa_t
    done
    [ "$_wpa_lt" -gt 0 ] || return 1
    _wpa_d=$((_wpa_now - _wpa_lt))
    [ "$_wpa_d" -ge -5 ] && [ "$_wpa_d" -lt "$_wpa_s" ]
}
# 看门狗每轮调一次（冻结 / 屏保时不调，那时已经恢复）
wifi_ps_tick() {
    case "${WIFI_PS:-auto}" in
        on)  wifi_ps_restore ;;
        off) wifi_ps_off ;;
        *)
            # 看门狗每轮都跑：uptime / 计数 / 上次的值用 read 读，不再开 cut / cat 子进程（GitHub #30）
            d=$(wifi_dev); read -r now _ < ${NET_UPTIME:-/proc/uptime}; now=${now%%.*}
            rx=; [ -r ${NET_SYS:-/sys/class/net}/$d/statistics/rx_bytes ] && read -r rx < ${NET_SYS:-/sys/class/net}/$d/statistics/rx_bytes
            case "$rx" in ''|*[!0-9]*) rx=0 ;; esac
            pt=; prx=; [ -r $W/wifi.rx ] && read -r pt prx _ < $W/wifi.rx
            prx=${prx:-$rx}; pt=${pt:-$now}
            echo "$now $rx" > $W/wifi.rx
            busy=
            [ -f $W/fwd.id ] && busy=fwd                                  # 传书网页开着
            if [ -f $W/dl.active ]; then
                dl_t=$(cat $W/dl.active 2>/dev/null)
                case "$dl_t" in
                    ''|*[!0-9]*)
                        dl_m=$(stat -c %Y $W/dl.active 2>/dev/null || echo 0)
                        set -- $(cat $W/wifi.dl 2>/dev/null)
                        if [ "$1" = "$dl_m" ] && [ -n "$2" ]; then dl_t=$2
                        else dl_t=$now; echo "$dl_m $now" > $W/wifi.dl; fi ;;
                esac
                [ $((now - dl_t)) -ge 0 ] && [ $((now - dl_t)) -lt 35 ] && busy=dl   # 弱网下载期间也关 Wi-Fi 省电（/proc/uptime 单调秒）
            fi
            dt=$((now - pt)); [ $dt -gt 0 ] && [ $(( (rx - prx) / dt )) -ge ${WIFI_BUSY_BPS:-16384} ] && busy=rx   # ≥ 16 KB/s 下载/同步时临时关省电，避免后台心跳误唤醒射频
            if [ -n "$busy" ]; then echo $now > $W/wifi.busy; wifi_ps_off $busy
            else
                # 默认 16 KB（12-27，以前 2 KB）：微信读书一边看一边每 40–60 秒同步一次进度 / 时长，几 KB，把省电一次次关掉——36 台真机的日志里
                # 使用中 59% 的时间省电是关着的，静读刚恢复省电、中位数 41 秒后又被关。真要等网络的（换章、书架、封面）都在几十 KB 以上
                # 有没有真的在走网络（不算上面的大量下载）：这一轮收了 ≥ WIFI_ACT_BYTES
                _wna=; [ $dt -gt 0 ] && [ $((rx - prx)) -ge ${WIFI_ACT_BYTES:-16384} ] && { echo $now > $W/wifi.net; _wna=1; }
                if wifi_ps_active; then
                    # 有人在用。省电关着：关了 WIFI_QUIET_S 秒（默认 45）一直没走网络 = 在一页页静读（翻页不联网），开回省电并记 wifi.quiet，
                    # 之后翻页（poke）不再每次去关，只有看到网络流量才关（下一章 / 开目录 / 回书架）。WIFI_QUIET_S=0：摸着屏就一直关
                    if [ -f $W/wifi.ps ]; then
                        _wq=${WIFI_QUIET_S:-45}; case "$_wq" in ''|*[!0-9]*) _wq=45 ;; esac
                        _wot=; read -r _wot _ < $W/wifi.ps 2>/dev/null; _wot=${_wot%%.*}; case "$_wot" in ''|*[!0-9]*) _wot=0 ;; esac
                        _wln=; [ -r $W/wifi.net ] && read -r _wln < $W/wifi.net; case "$_wln" in ''|*[!0-9]*) _wln=0 ;; esac
                        [ "$_wln" -gt "$_wot" ] && _wot=$_wln
                        wb=; [ -r $W/wifi.busy ] && read -r wb < $W/wifi.busy; case "$wb" in ''|*[!0-9]*) wb=0 ;; esac
                        if [ "$_wq" -gt 0 ] && [ $((now - _wot)) -ge "$_wq" ] && [ $((now - wb)) -ge 60 ]; then
                            wifi_ps_restore && [ ! -f $W/wifi.ps ] && echo $now > $W/wifi.quiet
                        fi
                    elif [ -n "$_wna" ]; then rm -f $W/wifi.quiet; wifi_ps_off net   # 静读中开始联网
                    elif [ ! -f $W/wifi.quiet ]; then wifi_ps_off touch                                              # 刚开始用（poke 没赶上）
                    fi
                else
                    # FB #427：看书一页超过 60 秒很常见，60 秒就清 wifi.quiet 会让下一秒翻页立刻关省电空跑 45 秒反复抖动。
                    # 仅在有真实网络流量或放下超过 WIFI_QUIET_CLEAR_S（默认 300 秒）后才清 wifi.quiet
                    if [ -f $W/wifi.quiet ]; then
                        # 不能写成 “WIFI_ACTIVE_S=300 wifi_ps_active”：老 BusyBox（kv 的 1.28.3）上函数前面的临时赋值会留下来，之后
                        # “有人在用”从 60 秒变成 300 秒，最后一次摸屏后约 300 秒才重新打开省电（走查 0.4.125 候选实测）。存旧值、调用后还原
                        _wqr=0
                        if [ -z "$_wna" ]; then
                            _wqs=${WIFI_ACTIVE_S-}; _wqh=${WIFI_ACTIVE_S+1}
                            WIFI_ACTIVE_S=${WIFI_QUIET_CLEAR_S:-300}; wifi_ps_active; _wqr=$?
                            if [ -n "$_wqh" ]; then WIFI_ACTIVE_S=$_wqs; else unset WIFI_ACTIVE_S; fi
                        fi
                        if [ -n "$_wna" ] || [ "$_wqr" != 0 ]; then
                            rm -f $W/wifi.quiet
                        fi
                    fi
                    if [ -f $W/wifi.ps ]; then
                        wb=; [ -r $W/wifi.busy ] && read -r wb < $W/wifi.busy; case "$wb" in ''|*[!0-9]*) wb=0 ;; esac
                        [ $((now - wb)) -ge 60 ] && wifi_ps_restore
                    fi
                fi
            fi ;;
    esac
}

# 共用宿主网络（没有 net 命名空间的内核：3.0 的 PW2/PW3，4.9 的 KT6 5.17 等，走 chroot）：把 Kindle 现在的网卡、
# 地址、网关、DNS 写给系统（系统里的以太网服务直接用它注册一个已连接的网络，不跑 DHCP、不改网卡；见 VdHostNet.java）。
hostnet_write() {
    dev=$(ip route 2>/dev/null | awk '$1 == "default" { for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit } }')
    gw=$(ip route 2>/dev/null | awk '$1 == "default" { for (i = 1; i < NF; i++) if ($i == "via") { print $(i + 1); exit } }')
    [ -n "$dev" ] || dev=wlan0
    addr=$(ip -4 addr show dev "$dev" 2>/dev/null | awk '$1 == "inet" { print $2; exit }')
    {
        echo "iface=$dev"
        [ -n "$addr" ] && echo "addr=$addr"
        [ -n "$gw" ] && echo "gw=$gw"
        dns_upstream | sed 's/^/dns=/'
    } > $X/hostnet
    chmod 644 $X/hostnet
    t "net: host network for android: $(tr '\n' ' ' < $X/hostnet)"
}

# 0.79–0.81 在 chroot 模式下跑的是没打补丁的 netd：它清掉了 Kindle 的策略路由（连 32766 main 都删了），只留自己的规则，
# 其中 32000 unreachable 会让带 netId 标记的连接全部不通。发现这种残留就恢复成 Linux 默认的规则（只删 10000–32000 段）。
hostnet_fix_rules() {
    for v in -4 -6; do
        ip $v rule 2>/dev/null | grep -qE '^(1[0-9]{4}|2[0-9]{4}|3[01][0-9]{3}|32000):' || continue
        ip $v rule 2>/dev/null | grep -q '^32766:' || ip $v rule add pref 32766 lookup main 2>/dev/null
        ip $v rule 2>/dev/null | grep -q '^32767:' || ip $v rule add pref 32767 lookup default 2>/dev/null
        for p in $(ip $v rule 2>/dev/null | sed -n 's/^\([0-9]*\):.*/\1/p'); do
            [ "$p" -ge 10000 ] && [ "$p" -le 32000 ] && ip $v rule del pref "$p" 2>/dev/null
        done
        t "net: removed stale netd ip $v rules from the Kindle"
    done
    return 0
}

net_start() {
    # chroot 模式（内核没有 net 命名空间）：Android 和 Kindle 共用网络，不起 slirp，改走 hostnet
    if fis "$W/mode" chroot || hostns; then
        [ -s "$X/hostnet" ] || { hostnet_fix_rules; hostnet_write; }
        return 0
    fi
    [ -x "$SLIRP" ] || { t "net: $SLIRP missing, no network"; return 0; }
    rm -f $W/slirp.sock $W/slirp.log   # 旧日志也删：重启 slirp 时下面的等待会先读到上一个 slirp 的 "sent tapfd"（还没被截断），当成已经起来
    # 演示系统没有 DHCP 客户端，用 --configure 直接配好；真的 Android 自己 DHCP（slirp 发 .15）
    CONF=; [ -f $R/.demo ] && CONF=--configure
    target=$(readlink -f /etc/resolv.conf)
    unshare -m sh -c "{ mount --make-rprivate / 2>/dev/null || true; } &&
        { [ -e '$target' ] && mount --bind $W/resolv.conf '$target'; true; } &&
        exec $SLIRP --mtu=1500 --cidr=$NET.0/24 $CONF --api-socket $W/slirp.sock $P eth0" > $W/slirp.log 2>&1 &
    echo $! > $W/slirp.pid
    # 每 0.1 秒看一次（以前 0.5 秒），最多仍是 10 秒（同完整版）
    i=0; while [ $i -lt 100 ] && ! grep -q 'sent tapfd' $W/slirp.log 2>/dev/null; do usleep 100000; i=$((i + 1)); done
    t "net: slirp4netns $(grep -q 'sent tapfd' $W/slirp.log && echo up || echo 'NOT up'): $(tail -1 $W/slirp.log)"
}

# ---- 网络自愈（fix/1105-net-resume，2026-11-21 社区：KT6“待机一夜回来网络没了、一直转圈，退出再进才好”，
#      KT5“读着读着断网、下一章加载不出来，只能退出”；用户诊断：解冻后几分钟用户自己点了重启 / 退出再进）----
# 待机（1.03 起 Kindle 真的会休眠）、关 / 开 Wi-Fi、换网络时，Kindle 的 wlan0 会被拆掉重建、DHCP 重新拿地址 / DNS。
#  - chroot（hostnet，没有 net 命名空间的内核）：根因在 netd（pw5-516211 模拟器复现）：wlan0 一拆，netd 卡死在 clearTetheringRules
#    的死循环里、占满一个核，之后所有命令超时，Android 的网络再也注册不回来。修法是换上修好的 netd（netd_hostnet_fix），下面的检查兜底。
#  - 命名空间（slirp4netns）：slirp 自己的 DNS 只读启动时那份 resolv.conf（ANDROID_DNS + 当时的 Kindle DNS）；外面的地址变了以后
#    还开着的连接全是死的。
# 做法：解冻 / 屏保醒来 / Kindle 的网络变了（地址、网关、DNS、wlan0 重建）时，等 Kindle 自己连上，再从 Android 里面试一次
# “解析域名 + 连 80 端口”（Android 自己的解析器和路由，toybox nc）。不通而 Kindle 通：先刷新 slirp 的 DNS 再试，还不通就重启
# slirp（Android 的 eth0 重建、重新 DHCP，旧连接全部断开重连）；chroot 模式下 netd 卡死就结束它（init 会拉起来）。每一步记日志。
# 用着的时候（没冻结、没屏保）每 NET_CHECK_S 秒（默认 600，0 = 不查）也查一次；平时看门狗只比较几个 /sys、/proc 里的值，不发包。
NET_PROBE_HOSTS=${NET_PROBE_HOSTS:-"connect.rom.miui.com www.baidu.com www.qq.com cp.cloudflare.com"}   # 最后一个不在国内：国外 / 屏蔽了国内站的网络上，前三个全不通不等于没网（每个最多 12 秒）
net_sig() { # Kindle 现在的网络：默认路由的网卡 + 它的 ifindex + IPv4 地址 + 网关 + DNS（变了就要查一次）
    set -- $(ip route 2>/dev/null | awk '$1 == "default" { d=""; g=""; for (i = 1; i < NF; i++) { if ($i == "dev") d = $(i + 1); else if ($i == "via") g = $(i + 1) } if (d != "") { print d, g; exit } }')
    ns_dev=$1; ns_gw=$2
    [ -n "$ns_dev" ] || { echo none; return 0; }
    ns_idx=; read -r ns_idx < "${NET_SYS:-/sys/class/net}/$ns_dev/ifindex" 2>/dev/null || true
    ns_ip=$(ip -4 addr show dev "$ns_dev" 2>/dev/null | awk '$1 == "inet" { print $2; exit }')
    ns_dns=$(awk '/^nameserver/ { printf "%s,", $2 }' "${NET_RESOLV:-/etc/resolv.conf}" 2>/dev/null)
    echo "$ns_dev $ns_idx $ns_ip $ns_gw $ns_dns"
}
net_host_up() { # Kindle 自己有默认路由和地址（不发包）。chroot：还得是 Android 跟踪的那块网卡（Wi-Fi 断着时可能只剩 USB 网络）
    nh_d=$(net_sig | cut -d' ' -f1); [ "$nh_d" != none ] || return 1
    if fis "$W/mode" chroot; then
        nh_i=$(sed -n 's/^iface=//p' $X/hostnet 2>/dev/null); [ -z "$nh_i" ] || [ "$nh_i" = "$nh_d" ] || return 1
    fi
    if [ -r "${NET_SYS:-/sys/class/net}/$nh_d/operstate" ]; then
        _nh_op=; read -r _nh_op < "${NET_SYS:-/sys/class/net}/$nh_d/operstate" 2>/dev/null
        case "$_nh_op" in down|dormant|notpresent) return 1 ;; esac
    fi
    ip -4 addr show dev "$nh_d" 2>/dev/null | awk '$1 == "inet" && $2 !~ /^(0\.|127\.|169\.254\.)/ { f=1; exit } END { exit !f }'
}
net_probe() { # 从 Android 里面：解析 + TCP 连 80。通了返回 0（$NP_OK = 通的那个域名）
    rd np_p "$W/pid"; [ -n "$np_p" ] && kill -0 "$np_p" 2>/dev/null || return 2
    for np_h in $NET_PROBE_HOSTS; do
        if fis "$W/mode" chroot; then
            vd_timeout 12 chroot /proc/$np_p/root /system/bin/toybox timeout 9 /system/bin/toybox nc -w 6 "$np_h" 80 </dev/null >/dev/null 2>&1
        else
            vd_timeout 12 nsenter -t $np_p -m -u -i -n -p -r -w /system/bin/toybox timeout 9 /system/bin/toybox nc -w 6 "$np_h" 80 </dev/null >/dev/null 2>&1
        fi && { NP_OK=$np_h; return 0; }
    done
    return 1
}
net_slirp_dns() { # slirp 的上游 DNS 换成 Kindle 现在的（同一个文件原地改写：bind 挂载认 inode，libslirp 看到修改时间变了就重读）
    [ -f $W/resolv.conf ] || return 0
    dns_upstream | sed 's/^/nameserver /' > $W/resolv.new
    cmp -s $W/resolv.new $W/resolv.conf || { cat $W/resolv.new > $W/resolv.conf; t "net: slirp dns now $(awk '{printf "%s ", $2}' $W/resolv.conf)"; }
    rm -f $W/resolv.new
}
net_slirp_restart() {
    type settings_load >/dev/null 2>&1 && settings_load
    rd sp "$W/slirp.pid"
    for p in $(pgrep -f "^[^ ]*slirp4netns .*--api-socket $W/slirp.sock" 2>/dev/null) $sp; do kill -CONT $p 2>/dev/null; kill $p 2>/dev/null; done
    i=0; while [ $i -lt 20 ] && [ -n "$(pgrep -f "^[^ ]*slirp4netns .*--api-socket $W/slirp.sock" 2>/dev/null)" ]; do usleep 100000; i=$((i + 1)); done
    for p in $(pgrep -f "^[^ ]*slirp4netns .*--api-socket $W/slirp.sock" 2>/dev/null) $sp; do kill -9 $p 2>/dev/null; done
    net_setup
    P=$(cat $W/pid 2>/dev/null) net_start
    # 传书和无线调试的端口转发在旧的 slirp 里：重新加（fwd_on / wa_adb_fwd_on 会自己清理旧记录）
    nf_port=$(cat $W/fwd.port 2>/dev/null)
    [ -n "$nf_port" ] || nf_port=$(cut -d: -f1 $W/fwd.ipt 2>/dev/null)
    [ -f $W/fwd.id ] && [ -n "$nf_port" ] && type fwd_on >/dev/null 2>&1 && { fwd_on "$nf_port"; t "net: transfer port $nf_port forwarded again"; }
    if [ -f $W/adbfwd.id ] || [ -f $X/ctl/adb.on ]; then
        type wa_adb_fwd_on >/dev/null 2>&1 || { [ -f "$VD/boot/lib/webadmin.sh" ] && . "$VD/boot/lib/webadmin.sh"; }
        type wa_adb_fwd_on >/dev/null 2>&1 && { wa_adb_fwd_on >/dev/null 2>&1 && t "net: adb port forwarded again"; }
    fi
    if [ "${DNS_MODE:-auto}" != auto ] && type dns_apply >/dev/null 2>&1; then
        (
            rd _dp "$W/pid"
            _di=0
            while [ $_di -lt 25 ] && [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null; do
                P=$_dp; $(vd_in) /system/bin/ip -4 addr show dev eth0 2>/dev/null | grep -q 'inet ' && break
                sleep 1; _di=$((_di + 1))
            done
            [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null || exit 0
            sleep 2
            [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null || exit 0
            dns_apply
        ) </dev/null >/dev/null 2>&1 &
    fi
}
netd_wedged() { # chroot 模式：netd 有线程一直在跑（老 netd 的 clearTetheringRules 死循环）
    np=$(chroot /proc/$(cat $W/pid)/root /system/bin/toybox pidof netd 2>/dev/null | cut -d' ' -f1)
    [ -n "$np" ] || np=$(for d in /proc/[0-9]*; do fis "$d/comm" netd && { echo ${d#/proc/}; break; }; done)
    [ -n "$np" ] || return 1
    a=$(awk '{ if (sub(/^.*\) +/, "")) s += $12 + $13 } END { print s + 0 }' /proc/$np/task/*/stat 2>/dev/null); sleep 2
    b=$(awk '{ if (sub(/^.*\) +/, "")) s += $12 + $13 } END { print s + 0 }' /proc/$np/task/*/stat 2>/dev/null)
    [ $((b - a)) -ge 150 ] 2>/dev/null   # 2 秒里用户态+内核态 ≥ 1.5 秒 = 在空转
}
net_frozen() { # Android 处于屏保或冻结态：不要做探测或重启 slirp（43313616300AD 诊断：锁屏 24s 后 net_heal 误判并重启 slirp）
    fis "$W/sleep.cur" saver && return 0
    if fis "$W/fzmode" signal; then
        fis "$FZ/state" FROZEN
    else
        rd _rdc "$FZ/freezer.state"; case "$_rdc" in FROZEN|FREEZING) return 0 ;; esac
        return 1
    fi
}
# $1 = 为什么查（resume / thaw / change / periodic / manual）。在后台跑；同时只有一个。
# 醒来 6 秒还没网（2026-12-08 反馈：mosquito、贰木木三、Wujie、你的避雷针，设备内反馈 433136e2 / GN433W / 001111e：
# “唤醒后 Wi-Fi 默认是关的、不会自动重连”）。Kindle 认为 Wi-Fi 开着：推一把 wifid / cmd。Kindle 认为关着（wirelessEnable=0 或
# disableInterfaces wifi=1），但进屏保前是开着的（$W/wifi.wason，sleep.sh 进屏保时记）、用户也没在 VeraDroid 里关过：是 Kindle 自己
# 醒来没把 Wi-Fi 开回去（Kindle 界面停着时没人管它），我们开回去。用户在 Kindle 里开的飞行模式 / 关的 Wi-Fi，进屏保前就是关的，不碰。
# S10（#367 真机统计：12% 的唤醒 6 秒后还没网，到第 6 秒推一把以后中位 12 秒、最长 39 秒才通）：以前一律等到第 6 秒才推。
# 现在醒来就看一眼 Kindle 自己是不是正在重连（wifi_reconn），没在连、已经断开就立刻推；正在扫描 / 认证 / 关联 / 握手 / 等地址时
# 不推（ensureConnection / enable 会让 cmd、wifid 从头再来，反而打断它），等它自己连，连着连着停住（变回断开）再推；
# 一直“在连”超过 WIFI_WAKE_BUSY_S（默认 10 秒）还没网，当它卡住，推一次。最多推两次（第二次要在第一次 10 秒以后、仍是断开）。
# 看状态：wpa_supplicant 的 wpa_state（wpa_cli status，真正在做什么）优先；没有 wpa_cli / 网卡还没建好时退到 wifid 的 cmState。
# 三样状态（Kindle 的 Wi-Fi 开关、wpa_state、cmState）并行去问，共用一个截止时间 WIFI_WAKE_Q_MS（默认 2500 ms，加上起进程、收尾，PW5 模拟器实测卡住时整段 3 秒以内）：以前一个一个问、
# 各自 3 秒超时，lipc / wpa_cli 卡住时最坏要 9 秒才推。截止时还没回答的记进 WQ_TO，按“没在重连”处理（推一把）。
# 结果：WQ_WS（1 / 0 / 空 = 超时）、WQ_WPA、WQ_CM、WQ_TO（超时的名字，空 = 都答了）。每个查询自己也带 vd_timeout，截止后留下的会自己结束。
wifi_wake_query() {
    _wq=$W/wifi.q; rm -f $_wq.ws $_wq.wpa $_wq.cm
    ( _v=$(wifi_state 2>/dev/null); echo "$_v" > $_wq.ws.t && mv -f $_wq.ws.t $_wq.ws ) </dev/null >/dev/null 2>&1 &
    _wq_p1=$!
    if command -v wpa_cli >/dev/null 2>&1; then
        ( _v=$(vd_timeout 3 wpa_cli -i "$(wifi_dev)" status 2>/dev/null | sed -n 's/^wpa_state=//p' | head -n 1)
          [ -n "$_v" ] || _v=$(vd_timeout 3 wpa_cli status 2>/dev/null | sed -n 's/^wpa_state=//p' | head -n 1)
          echo "$_v" > $_wq.wpa.t && mv -f $_wq.wpa.t $_wq.wpa ) </dev/null >/dev/null 2>&1 &
        _wq_p2=$!
    else : > $_wq.wpa; _wq_p2=; fi
    ( _v=$(vd_timeout 3 lipc-get-prop -s com.lab126.wifid cmState 2>/dev/null); echo "$_v" > $_wq.cm.t && mv -f $_wq.cm.t $_wq.cm ) </dev/null >/dev/null 2>&1 &
    _wq_p3=$!
    _wq_n=0; _wq_max=$(( ${WIFI_WAKE_Q_MS:-2500} / 100 ))
    while [ $_wq_n -lt $_wq_max ]; do
        [ -f $_wq.ws ] && [ -f $_wq.wpa ] && [ -f $_wq.cm ] && break
        usleep 100000 2>/dev/null || command sleep 1; _wq_n=$((_wq_n + 1))
    done
    WQ_TO=; WQ_WS=; WQ_WPA=; WQ_CM=
    if [ -f $_wq.ws ]; then read -r WQ_WS < $_wq.ws; else WQ_TO="$WQ_TO wifi"; fi
    if [ -f $_wq.wpa ]; then read -r WQ_WPA < $_wq.wpa; else WQ_TO="$WQ_TO wpa"; fi
    if [ -f $_wq.cm ]; then read -r WQ_CM < $_wq.cm; else WQ_TO="$WQ_TO cm"; fi
    kill $_wq_p1 $_wq_p2 $_wq_p3 2>/dev/null
    rm -f $_wq.ws $_wq.wpa $_wq.cm $_wq.ws.t $_wq.wpa.t $_wq.cm.t
    return 0
}
# 用 wifi_wake_query 的结果判断。WR = busy（在连，别打断）/ idle（断开、没在连，或查询超时）/ 空（看不出来：按以前的办法，第 6 秒推）
wifi_reconn() { # 结果放 WR（不用 $(...)：子 shell 里设的 WR_HOW 带不出来）
    case "$WQ_WPA" in
        SCANNING|AUTHENTICATING|ASSOCIATING|ASSOCIATED|4WAY_HANDSHAKE|GROUP_HANDSHAKE) WR_HOW="wpa=$WQ_WPA"; WR=busy; return 0 ;;
        COMPLETED) WR_HOW="wpa=$WQ_WPA"; WR=busy; return 0 ;;    # 已经关联上，在等 DHCP 拿地址
        DISCONNECTED|INACTIVE|INTERFACE_DISABLED) WR_HOW="wpa=$WQ_WPA"; WR=idle; return 0 ;;
    esac
    WR_HOW="wpa=${WQ_WPA:-?} cm=${WQ_CM:-?}${WQ_TO:+ timeout:$WQ_TO}"
    case "$WQ_CM" in
        NA|DISCONNECTED|IDLE) WR=idle; return 0 ;;
        CONNECTED) WR=; [ -n "$WQ_TO" ] && WR=idle; return 0 ;;   # 已连上而默认路由 / 地址还没有：在拿地址或状态是旧的，看不出来（wpa 卡住没答：当没在重连）
        '') WR=; [ -n "$WQ_TO" ] && WR=idle; return 0 ;;   # 卡住没答 = 当它没在重连；答了空 = 看不出来
        *) WR=busy ;;                  # CONNECTING / PENDING / SCANNING 之类：wifid 在连
    esac
}
wifi_wake_heal() { # [原因]：推一把（Wi-Fi 开着）或补开（Kindle 醒来没开回去）。WW_WS = 刚查到的开关状态（空 = 再问一次，超时按开着）
    _wh_ws=${WW_WS-$(wifi_state 2>/dev/null)}; unset WW_WS
    if [ "$_wh_ws" != 0 ]; then
        t "net check (resume): wifi still down ${1:-after 6s}, nudging wifid/cmd"
        vd_timeout 3 lipc-set-prop -i com.lab126.wifid enable 1 >/dev/null 2>&1 || true
        vd_timeout 3 lipc-set-prop com.lab126.cmd ensureConnection "wifi" >/dev/null 2>&1 || true
    elif [ -f $W/wifi.wason ] && [ ! -f $W/wifi.useroff ] && [ ! -f $W/wifi.idleoff ]; then
        t "net check (resume): kindle left wifi off after wake although it was on before sleep, turning it back on"
        type wifi_set >/dev/null 2>&1 && wifi_set 1 >/dev/null 2>&1 || true
        vd_timeout 5 lipc-set-prop -i com.lab126.wifid enable 1 >/dev/null 2>&1 || true
        vd_timeout 5 lipc-set-prop com.lab126.cmd ensureConnection "wifi" >/dev/null 2>&1 || true
        type status_write >/dev/null 2>&1 && status_write >/dev/null 2>&1 || true
    fi
    rm -f $W/wifi.wason
    return 0
}
# 唤醒后这一轮要不要推（net_heal 的等待循环每 2 秒调一次，i = 第几轮）。返回 0 = 现在推（$WW_WHY 是原因）
wifi_wake_due() {
    WW_WHY=; unset WW_WS
    [ "${_nh_nudged:-0}" -ge 2 ] && return 1
    # 冷却期内（第一次推后不足 5 轮）不可能触发二次推：直接返回，避免每轮再跑 wifi_wake_query 白等 2.5s 和挤压刚唤醒的 lipc
    [ "${_nh_nudged:-0}" -eq 1 ] && [ $(($1 - _nh_lastn)) -lt 5 ] && return 1
    # 一共最多 3 秒（WIFI_WAKE_Q_MS）。net_heal 开头刚问过（_nh_wq=1，第 0 轮）就直接用那一次的结果，不再等第二个 3 秒
    if [ "${_nh_wq:-0}" = 1 ]; then _nh_wq=0; else wifi_wake_query; fi
    WW_WS=$WQ_WS
    # Kindle 认为 Wi-Fi 关着：还是以前的办法，第 6 秒补开（醒来那一下 Kindle 自己可能正要开回去，没有状态可看）。
    # 开关状态查询超时（空）：按开着处理，往下看重连状态（多半也超时 = 推一把）
    if [ "$WQ_WS" = 0 ]; then
        [ "$_nh_nudged" = 0 ] && [ "$1" -ge 3 ] && { WW_WHY="after $(($1 * 2))s"; return 0; }
        return 1
    fi
    wifi_reconn
    case "$WR" in
        idle)
            _nh_busy=0
            if [ "$_nh_nudged" = 0 ]; then WW_WHY="at ${1}x2s, not reconnecting ($WR_HOW)"; return 0; fi
            [ $(($1 - _nh_lastn)) -ge 5 ] && { WW_WHY="again after $(($1 * 2))s, still not reconnecting ($WR_HOW)"; return 0; } ;;
        busy)
            _nh_busy=$((_nh_busy + 1))
            [ "$_nh_busy" = 1 ] && t "net check (resume): kindle is reconnecting by itself ($WR_HOW), not interrupting it"
            [ "$_nh_nudged" = 0 ] && [ $((_nh_busy * 2)) -gt "${WIFI_WAKE_BUSY_S:-10}" ] && { WW_WHY="after $(($1 * 2))s, reconnecting for too long ($WR_HOW)"; return 0; } ;;
        *)
            [ "$_nh_nudged" = 0 ] && [ "$1" -ge 3 ] && { WW_WHY="after $(($1 * 2))s ($WR_HOW)"; return 0; } ;;
    esac
    return 1
}
# 共用 Kindle 网络（chroot / hostnet）：唤醒时 Kindle 拆掉重建 wlan0（ifindex 变了，诊断里大多 IP 都没变），Android 的以太网服务
# 收到“网卡移除”以后重新跟踪这块网卡时把它当成 down，等一个“连接已就绪”的通知；hostnet 模式下 netd 不碰网卡，这个通知永远不来，
# Android 从此没有默认网络，Kindle 自己却好好的（#826 等；模拟器复现：补发 remove uevent 后 Link state: down、NetworkAgent: null，
# 补发 add / 改网卡属性都救不回来）。改一次以太网配置（UNASSIGNED 再改回 DHCP），服务停掉重来，按网卡当前状态（up）重新注册网络，
# 15 秒内恢复。不碰 Kindle 的网卡。只在确实卡住、配置本来就是 DHCP / 无代理时做。
hostnet_eth_stuck() {   # 0 = 现在没注册上网络（$hk_s = dumpsys ethernet）；只看一眼分不清是卡住还是正在连
    type adb_sh_t >/dev/null 2>&1 || return 1
    hk_s=$(adb_sh_t 15 'dumpsys ethernet' 2>/dev/null | tr -d '\r')
    printf '%s\n' "$hk_s" | grep -q 'Link state: down' || printf '%s\n' "$hk_s" | grep -q 'NetworkAgent: null'
}
# 重来以后等它注册上：多半两三秒就好，每 2 秒看一次，最多 14 秒（以前一律死等 12 秒）
hostnet_eth_wait() {
    he_i=0
    while [ $he_i -lt 7 ]; do
        sleep 2; he_i=$((he_i + 1))
        net_frozen && return 1
        hostnet_eth_stuck || return 0
    done
    return 1
}
# 醒来 / 网络变化后先看一眼跟踪状态（一次 dumpsys，不到 1 秒），不等联网检查超时：醒来时 Wi-Fi 连着断两次，以太网服务上一次的
# 连接线程还没退，新的一次被当成“正在连”丢掉，从此 Link state: up 但没有网络（模拟器用 down/up/down/up 稳定重现；用户诊断里
# 醒来后断网绝大多数是它，醒来约 17 秒才发现、再 17 秒修好）。正常重连 2 秒内就注册上，所以隔 3 秒连看两次都没有才算卡住。
hostnet_eth_early() {
    hostnet_eth_stuck || return 1
    sleep 3
    net_frozen && return 1
    net_host_up || return 1
    hostnet_eth_kick || return 1
    hostnet_eth_wait
}
hostnet_eth_kick() {
    hostnet_eth_stuck || return 1
    # .vd-ethkick：改成 UNASSIGNED 以后、改回 DHCP 以前被杀（锁屏冻结 / 停止）时留下的记号，配置停在 UNASSIGNED 也要能改回来
    if [ -f "$SYS/data/.vd-ethkick" ] && printf '%s\n' "$hk_s" | grep -q 'IP assignment: UNASSIGNED'; then :
    else printf '%s\n' "$hk_s" | grep -q 'IP assignment: DHCP' && printf '%s\n' "$hk_s" | grep -q 'Proxy settings: NONE' || return 1; fi
    : > "$SYS/data/.vd-ethkick" 2>/dev/null
    adb_sh_t 15 'service call ethernet 2 i32 1 s16 UNASSIGNED s16 NONE' >/dev/null 2>&1
    sleep 2
    adb_sh_t 15 'service call ethernet 2 i32 1 s16 DHCP s16 NONE' >/dev/null 2>&1 && rm -f "$SYS/data/.vd-ethkick" 2>/dev/null
    t "net: android's ethernet tracking was stuck ($(printf '%s\n' "$hk_s" | grep -m1 'Link state' | sed 's/^ *//')): restarted it"
    return 0
}
_net_ok() {
    _no_tag=${1:-ok}
    read -r _no_up _ < "${NET_UPTIME:-/proc/uptime}" 2>/dev/null
    [ -n "$_no_up" ] || _no_up=$(cut -d. -f1 /proc/uptime 2>/dev/null)
    echo "${_no_up%%.*} $_no_tag" > $W/net.last; rm -f $W/net.fail
    case "$nh_why" in resume|thaw|change|user) type status_write >/dev/null 2>&1 && ! net_frozen && status_write >/dev/null 2>&1 || true ;; esac
    return 0
}
net_heal() {
    [ -f $W/booted ] || return 0
    nh_why=$1
    net_frozen && { t "net check ($nh_why): android frozen/saver, skipping"; return 0; }
    # 醒来以后 Kindle 要几秒到几十秒才重新连上 Wi-Fi：等它（最多 90 秒）。Kindle 自己没网（Wi-Fi 关着、飞行模式）就不是我们的事
    # S10（同完整版）：resume 时从第 0 轮起就看要不要推（wifi_wake_due），不再固定等到第 6 秒
    # 用户在 VeraDroid 里主动关过 Wi-Fi（wifi.useroff）且当前无网：唤醒时不空等 90 秒也不推
    if [ "$nh_why" = resume ] && [ -f "$W/wifi.useroff" ] && ! net_host_up; then
        t "net check (resume): wifi turned off by user (wifi.useroff), skipping"
        type status_write >/dev/null 2>&1 && ! net_frozen && status_write >/dev/null 2>&1 || true
        return 0
    fi
    _nh_nudged=0; _nh_busy=0; _nh_lastn=0
    tm_now 2>/dev/null; _nh_t0=$TM_NOW; _nh_down=
    i=0; while ! net_host_up && ! net_frozen && [ $i -lt 45 ]; do
        _nh_down=1
        if [ "$nh_why" = resume ] && wifi_wake_due $i; then
            _nh_nudged=$((_nh_nudged + 1)); _nh_lastn=$i
            wifi_wake_heal "$WW_WHY"
        fi
        sleep 2; i=$((i + 1))
    done
    # 唤醒时断着网的那些回：醒来到 Kindle 重新有网用了多久、推了几次（timing.log）
    [ "$nh_why" = resume ] && [ -n "$_nh_down" ] && net_host_up && type tm_log >/dev/null 2>&1 && tm_log wifi "$_nh_t0" "resume: kindle back online, nudged=$_nh_nudged"
    net_frozen && { t "net check ($nh_why): android frozen/saver while waiting, skipping"; return 0; }
    if ! net_host_up; then
        t "net check ($nh_why): kindle has no network itself, nothing to do"
        case "$nh_why" in resume|thaw) echo none > $W/net.sig 2>/dev/null || true ;; esac
        type status_write >/dev/null 2>&1 && ! net_frozen && status_write >/dev/null 2>&1 || true
        return 0
    fi
    net_sig > $W/netheal.sig 2>/dev/null     # 这次检查开始时的网络：探测失败后和现在比，变了就是 Wi-Fi 在探测的时候被重建，不是真断网
    # chroot：给 Android 的那份（DNS 等）按 Kindle 现在的重写，但只在默认路由还在同一块网卡上时（Wi-Fi 断着、走 USB 网络的那一刻
    # 写进去的 iface=usb0 会让以太网服务一直等一块它不跟踪的网卡：模拟器实测）
    if fis "$W/mode" chroot; then
        [ "$(net_sig | cut -d' ' -f1)" = "$(sed -n 's/^iface=//p' $X/hostnet 2>/dev/null)" ] && hostnet_write >/dev/null
    else net_slirp_dns; fi
    _nh_early=
    case "$nh_why" in resume|thaw|change|user) fis "$W/mode" chroot && hostnet_eth_early && _nh_early=1 ;; esac
    [ -n "$_nh_early" ] || sleep ${NET_SETTLE_S:-3}
    net_frozen && { t "net check ($nh_why): android frozen/saver before probe, skipping"; return 0; }
    [ -n "$_nh_early" ] && net_probe && { t "net: repaired ($nh_why, early): ok ($NP_OK)"; _net_ok repaired; return 0; }
    net_probe; nh_pr=$?
    [ $nh_pr = 0 ] && { [ "$nh_why" = periodic ] || t "net check ($nh_why): ok ($NP_OK)"; _net_ok ok; return 0; }
    # 2 = Android 没在跑（崩溃 / 正在停止）：不是网络的问题，别去“修”（以前走到下面重启 slirp，$P 是空的）
    [ $nh_pr = 2 ] && { t "net check ($nh_why): android is not running, skipping"; return 0; }
    net_frozen && { t "net check ($nh_why): android frozen/saver during probe, skipping repair"; return 0; }
    net_host_up || { t "net check ($nh_why): kindle lost network during probe, skipping repair"; return 0; }
    # 探测的这十几秒里 Kindle 的网络又变了（醒来后 wlan0 被重建：用户诊断里“resume 检查失败、紧接着 change 检查通过”）：
    # 失败多半是探测打在了旧网卡上，重启 slirp / 杀 netd 只会把刚连上的网络再打断一次。不修，按新网络再查一次。
    if [ "$(net_sig)" != "$(cat $W/netheal.sig 2>/dev/null)" ]; then
        t "net check ($nh_why): the kindle network changed during the probe, checking again instead of repairing"
        echo change > $W/netheal.again; return 0
    fi
    # 同一个网络上已经修过一次还是不通（网页认证、只放行部分站点的网络）：定时检查不再每 10 分钟重启一次 slirp 把下载打断
    if [ "$nh_why" = periodic ] && [ "$(cat $W/net.fail 2>/dev/null)" = "$(net_sig)" ]; then
        echo "$(cut -d. -f1 /proc/uptime) fail" > $W/net.last
        return 1
    fi
    t "net check ($nh_why): android cannot reach the internet but the kindle is online ($(net_sig)): repairing"
    if fis "$W/mode" chroot; then
        hostnet_fix_rules
        [ "$(net_sig | cut -d' ' -f1)" = "$(sed -n 's/^iface=//p' $X/hostnet 2>/dev/null)" ] && hostnet_write >/dev/null
        type dns_apply >/dev/null 2>&1 && dns_apply
        if hostnet_eth_kick; then
            hostnet_eth_wait || true
        elif netd_wedged; then
            t "net: netd ($np) is spinning (old netd, wlan0 was removed): ending it, init restarts it"
            kill -9 "$np" 2>/dev/null; sleep 8
        else
            sleep 3
        fi
    else
        t "net: restarting slirp4netns (android's eth0 comes back and takes a new lease)"
        net_slirp_restart; sleep 12
    fi
    net_frozen && { t "net check ($nh_why): android frozen/saver during repair, skipping"; return 0; }
    if net_probe; then t "net: repaired ($nh_why): ok ($NP_OK)"; _net_ok repaired; return 0; fi
    sleep 15
    net_frozen && { t "net check ($nh_why): android frozen/saver during repair retry, skipping"; return 0; }
    if net_probe; then t "net: repaired ($nh_why, slow): ok ($NP_OK)"; _net_ok repaired; return 0; fi
    net_frozen && { t "net check ($nh_why): android frozen/saver after repair, skipping"; return 0; }
    net_host_up || { t "net check ($nh_why): kindle lost network during repair, skipping"; return 0; }
    net_sig > $W/net.fail 2>/dev/null
    if [ "$(net_sig)" != "$(cat $W/netheal.sig 2>/dev/null)" ]; then   # 修的时候网络又变了：不算这个网络修不好，换新网络再查
        t "net check ($nh_why): the kindle network changed during the repair, checking again"
        rm -f $W/net.fail; echo change > $W/netheal.again; return 0
    fi
    t "net: still no network in android after repair ($nh_why); kindle: $(net_sig)"
    echo "$(cut -d. -f1 /proc/uptime) fail" > $W/net.last
    vd_slog "network: android had no network after $nh_why and the automatic repair did not help (kindle: $(net_sig))"
    return 1
}
# 后台查一次（已经在查就不再起）。三个入口（看门狗、醒来、解冻）在不同进程里：以前先看 netheal.pid 再起、最后才写 pid，
# 两个同时进来会各起一份，先结束的删掉 netheal.pid，另一份 stop.sh 就杀不到了（GitHub #6）。现在 mkdir 锁，拿到锁才起。
# 锁在、进程不在：刚 mkdir 还没写 pid（10 秒内）当它在跑；更老的是被杀掉（freeze.sh / stop.sh）留下的，收回来。
net_heal_kick() {
    [ "${NET_CHECK:-1}" = 1 ] || return 0
    if ! mkdir $W/netheal.lock 2>/dev/null; then
        rd nk_p "$W/netheal.lock/pid"
        if [ -n "$nk_p" ] && kill -0 "$nk_p" 2>/dev/null; then
            # 正在查：Kindle 的网络和它开始时不一样了（换 Wi-Fi / wlan0 重建）就让它跑完后再查一次，别把这次变化丢掉
            # （以前直接返回：用户诊断里 resume 检查正在修的时候 change 被丢掉，要等 10 分钟后的定时检查才再看）
            [ "$(net_sig 2>/dev/null)" != "$(cat $W/netheal.sig 2>/dev/null)" ] && echo "$1" > $W/netheal.again
            return 0
        fi
        if [ -z "$nk_p" ]; then     # pid 还没写 / 正在写（空文件）
            nk_t=$(stat -c %Y $W/netheal.lock 2>/dev/null)
            case "$nk_t" in ''|*[!0-9]*) return 0 ;; esac
            [ $(( $(date +%s) - nk_t )) -lt 10 ] && return 0
        fi
        rm -f $W/netheal.lock/pid; rmdir $W/netheal.lock 2>/dev/null
        mkdir $W/netheal.lock 2>/dev/null || return 0
    fi
    ( net_heal "$1"; nk_r=0
      while [ -f $W/netheal.again ] && [ $nk_r -lt 2 ]; do nk_w=$(cat $W/netheal.again 2>/dev/null); rm -f $W/netheal.again; nk_r=$((nk_r + 1)); net_heal "${nk_w:-change}"; done
      rm -f $W/netheal.again $W/netheal.pid $W/netheal.lock/pid; rmdir $W/netheal.lock 2>/dev/null ) </dev/null >>$LOG 2>&1 &
    echo $! > $W/netheal.pid
    { echo $! > $W/netheal.lock/pid; } 2>/dev/null   # 已经查完、锁也删了：不要紧
}
# 看门狗每轮（没冻结时）调：Kindle 的网络变了 → 查；用着的时候每 NET_CHECK_S 秒查一次（屏保 / 冻结时不查）
# net_sig_cheap：不起进程的粗略网络签名（默认路由的网卡和网关、网卡序号、DNS），放在 NSC 里；读不了路由表返回 1。
# net_sig 每次要起 ip route、ip addr 和三个 awk，加上几层子 shell，一轮约 15 个进程（走查 12-25 Mini 按函数的表：net_watch_tick
# 占看门狗进程的 13%）。粗略签名和上一轮一样时沿用上一轮记下的完整签名；变了、或者每 NET_SIG_FULL（5）轮，才跑一次完整的
# （只有 IP 地址是粗略签名看不到的：同一个网卡、网关下只换了地址，最多晚 5 轮发现）。NET_SIG_FULL=1 = 每轮都跑完整的。
net_sig_cheap() {
    NSC=none; _nc_dev=; _nc_gw=
    [ -r "${NET_ROUTE_PROC:-/proc/net/route}" ] || { NSC=; return 1; }
    while read -r _nc_i _nc_d _nc_g _nc_rest; do
        [ "$_nc_d" = 00000000 ] && { _nc_dev=$_nc_i; _nc_gw=$_nc_g; break; }
    done < "${NET_ROUTE_PROC:-/proc/net/route}"
    [ -n "$_nc_dev" ] || return 0
    _nc_idx=; [ -r "${NET_SYS:-/sys/class/net}/$_nc_dev/ifindex" ] && { read -r _nc_idx < "${NET_SYS:-/sys/class/net}/$_nc_dev/ifindex"; } 2>/dev/null
    _nc_dns=
    if [ -r "${NET_RESOLV:-/etc/resolv.conf}" ]; then
        while read -r _nc_k _nc_v _nc_rest; do [ "$_nc_k" = nameserver ] && _nc_dns="$_nc_dns$_nc_v,"; done < "${NET_RESOLV:-/etc/resolv.conf}"
    fi
    NSC="$_nc_dev $_nc_idx $_nc_gw $_nc_dns"
    return 0
}
net_watch_tick() {
    [ -f $W/booted ] || return 0
    nw_now=; { read -r nw_now _ < "${NET_UPTIME:-/proc/uptime}"; } 2>/dev/null; nw_now=${nw_now%%.*}
    rd nw_old "$W/net.sig" || nw_old=
    NW_N=$(( ${NW_N:-0} + 1 ))
    _nw_full=${NET_SIG_FULL:-5}; case "$_nw_full" in ''|0|*[!0-9]*) _nw_full=5 ;; esac
    if net_sig_cheap && [ -f $W/net.sig ] && [ -n "${NW_CHEAP:-}" ] && [ "$NSC" = "$NW_CHEAP" ] && [ $((NW_N % _nw_full)) != 0 ]; then
        nw_s=$nw_old
    else
        nw_s=$(net_sig); NW_CHEAP=$NSC
    fi
    if [ "$nw_s" != "$nw_old" ]; then
        [ -f $W/net.sig ] || { echo "$nw_s" > $W/net.sig; echo "$nw_now start" > $W/net.last; return 0; }   # 这次运行的第一轮：只记下来
        echo "$nw_s" > $W/net.sig
        type status_write >/dev/null 2>&1 && ! net_frozen && status_write >/dev/null 2>&1 || true
        if [ "$nw_s" = none ]; then
            # 唤醒后短时间内检测到假连接转真实断连：若锁屏前/当前 Wi-Fi 开着且非用户主动关网，仅触发一次轻量非阻塞重连自愈（#367）
            if [ -r $W/sleep.wake_up ] && [ ! -f $W/wifi.useroff ] && [ ! -f $W/wifi.idleoff ] && [ ! -d $W/netheal.lock ] && ! net_frozen; then
                read -r _nw_wu2 < $W/sleep.wake_up 2>/dev/null
                rd _nw_wg "$W/wake.gen"
                _nw_wr=$(cat $W/wifi.wake_reheal 2>/dev/null)
                if [ -n "$_nw_wu2" ] && [ $((nw_now - ${_nw_wu2%%.*})) -ge 0 ] 2>/dev/null && [ $((nw_now - ${_nw_wu2%%.*})) -lt 60 ] 2>/dev/null && [ "${_nw_wg:-0}" != "$_nw_wr" ]; then
                    if [ -f $W/wifi.wason ] || { type wifi_state >/dev/null 2>&1 && [ "$(wifi_state 2>/dev/null)" = 1 ]; }; then
                        echo "${_nw_wg:-0}" > $W/wifi.wake_reheal 2>/dev/null || true
                        t "net: wifi dropped after wake, triggering one-shot reconnect self-heal"
                        net_heal_kick resume
                    fi
                fi
            fi
        else
            t "net: kindle network changed: $nw_s"; net_heal_kick change
        fi
        return 0
    fi
    [ "${NET_CHECK_S:-600}" -gt 0 ] 2>/dev/null || return 0
    fis "$W/sleep.cur" saver && return 0
    # 定期巡检在唤醒黄金窗口或用户活跃翻页阅读（15s 内）时礼让，网络变化（上面 change 分支）不受影响
    type wake_in_grace >/dev/null 2>&1 && wake_in_grace && return 0
    type reading_active_s >/dev/null 2>&1 && reading_active_s 15 && return 0
    nw_l=; [ -r "$W/net.last" ] && { read -r nw_l _ < "$W/net.last"; } 2>/dev/null
    [ $((nw_now - ${nw_l:-0})) -ge ${NET_CHECK_S:-600} ] || return 0
    echo "$nw_now pending" > $W/net.last
    [ "$nw_s" = none ] || net_heal_kick periodic
}
# chroot（hostnet）模式：系统镜像里的 netd 换成包里修好的那份（bin/netd-hostnet；clearTetheringRules 死循环，见上）。
# 内容一样就什么都不做；换不成只记日志（老 netd 还能用，只是断网后要靠上面的检查兜底）。
netd_hostnet_fix() {
    hostns || return 0
    [ -f $VD/bin/netd-hostnet ] && [ -f $R/system/bin/netd ] || return 0
    cmp -s $VD/bin/netd-hostnet $R/system/bin/netd && return 0
    if [ -f "$W/sqsh.mounted" ]; then
        mount --bind $VD/bin/netd-hostnet $R/system/bin/netd 2>/dev/null && t "hostns: netd bound (hostnet mode)" || t "hostns: could not bind netd on squashfs"
        return 0
    fi
    if cp $VD/bin/netd-hostnet $R/system/bin/netd.new && chmod 755 $R/system/bin/netd.new && mv -f $R/system/bin/netd.new $R/system/bin/netd; then
        t "hostns: netd replaced with the fixed hostnet netd (no more hang when wlan0 goes away)"
    else
        rm -f $R/system/bin/netd.new; t "hostns: could not replace netd (read-only system?): keeping the old one"
    fi
    return 0
}
