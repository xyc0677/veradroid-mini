# SPDX-License-Identifier: GPL-3.0-or-later
# 设置：默认值 + 用户的 $SYS/settings.conf（shell 变量赋值，一行一个）
settings_defaults() {
    RETURN_MODE=freeze     # 返回 Kindle 时：freeze = 冻结留在内存（再打开几秒），off = 关掉
    ZRAM_MB=512            # 运行期间的压缩内存（MB），0 = 不开
    ZRAM_EXTRA=auto        # zram0 已在用、比 ZRAM_MB 小时再加一块 zram：auto（>= 700 MB 机型）| on | off
    ZRAM_LZ4=0             # 3.0 / 3.10 内核（PW2 / PW3 / KV / KT3）的 zram 用 lz4 压缩（kmod.sh 换带 lz4 的 zram.ko）；实验开关，默认关
    LMK_MINFREE=auto       # lmkd 杀进程门槛：auto（按内存，见 memkeep.sh）| stock（原厂大屏表）| "页数:adj ..."（最多 6 对）
    MEM_KEEP=auto          # 桌面 / 输入法不换出（memory cgroup swappiness 0）：auto（>= 700 MB 机型）| on | off
    MEM_KEEP_APPS=         # 另外也不换出的应用（逗号分隔的包名）
    MEM_SQUEEZE=1          # 512 MB 机型读书时反复重读文件页：把闲着的面板 / 输入法 / 后台程序压进 zram；0 = 关
    MEM_SQUEEZE_FG=1       # 上面那样还不够时，把微信读书自己长期不碰的内存也压掉，最多三分之一（一次最多 3 回）；0 = 关
    BG_FREEZE=0            # 切换应用冻结后台第三方应用（实验开关，默认关，见诊断 4330943330AB）
    IDLE_FREEZE_EXCLUDE=de.danoeh.antennapod,org.y20k.transistor,org.y20k.escapepod,com.github.ashutoshgngwr.noice,org.connectbot,com.termoneplus,com.gianlu.aria2app,org.secuso.privacyfriendlyintervaltimer,org.secuso.privacyfriendlyboardgameclock   # 音频/播客/白噪音/SSH/下载/棋钟应用默认不冻结
    BG_STOP_MIN=0          # 后台应用定时停止：BG_STOP_APPS 里的应用离开前台超过这么多分钟就 force-stop，0 = 关
    BG_STOP_APPS=          # 逗号分隔的包名（桌面 / 输入法 / 前台应用永远不停）
    BOOT_BLOCK=1           # 1 = 第三方应用不许开机自启（pm disable 它们的开机广播接收器，闹钟 / 日历 / 待办类除外）；0 = 恢复（memkeep.sh）
    APP_SLIM=auto          # 应用瘦身（appslim.sh / appslim.conf）：auto = 按每个应用的选择（“应用优化”的“后台瘦身”，跟随 = 清单默认）；0 = 全部恢复原样
    BOOT_ALLOW=            # 允许开机自启的第三方应用（逗号分隔的包名）
    WIFI_IDLE_OFF_MIN=0    # Android 在前台时 Wi-Fi 空闲（收发 < WIFI_IDLE_BPS 字节/秒）超过这么多分钟就关，换应用时再开；0 = 不关
    WIFI_IDLE_BPS=512
    KLIB_BIND=0            # 实验机型 Kindle 书库挂载：0 = 不挂载（默认安全）| ro = 只读挂载（可看原机书，零删书风险）| 1 = 读写挂载
    SLIM=1                 # 系统瘦身（lib/slim.sh）：1 = 停掉用不上的系统服务，0 = 原样
    HIDE_SU=1              # 1 = 应用看不到 su（lib/slim.sh su_hide：/system/xbin/su 改名 vdsu；加固应用见到 su 就自杀），0 = 原样
    LOWMEM=auto            # 低内存模式：auto = 内存不到约 700 MB 的机型自动开，on / off = 强制开 / 关（见下面 lowmem 的说明）
    KSM=auto               # 内核同页合并（KSM）：auto = 关（老机型实测省 ~4 MB、ksmd 每小时 50–120 s CPU，不值）| on | off
    KINDLE_UI=auto         # Android 在前台时 Kindle 自己的界面怎么处置（lib/framework.sh）：keep 只暂停 | freeze 再把后台进程冻住 |
                           # park 框架不停、页挤进 zram（返回几秒）| stop 把 Java 框架和书库程序停掉腾内存（返回 Kindle 约一分钟）|
                           # auto = 低内存模式用 park（256 MB 机型、没有 memory cgroup 或 KUI_PARK=0 时 stop），否则 freeze
    KUI_PARK=1             # 0 = 低内存机型不用 park，照以前停框架（KINDLE_UI=auto 时）
    SYSTEM_APP=home        # 启动后打开什么：home 或包名
    THAW_HOME=0            # 从冻结恢复（返回 Kindle 后再进来）：0 = 留在冻结前的界面，1 = 回桌面
    SINGLE_APP=com.tencent.weread.eink   # VeraDroid Mini 默认单应用直达目标（可通过 mini-config.conf 或 settings.conf 覆盖）
    PANEL_COMPONENT=com.veradroid.mini/.MiniPanelActivity
    SINGLE_APP_AUDIO=1     # 单应用模式下是否保留音频服务（1 = 保留 audioserver 避免 WeRead media.audio_policy 死锁，0 = 停掉省内存）
    SINGLE_APP_AUTOWIFI=1  # 单应用模式下无网络传输时积极开启 Wi-Fi 省电（1 = 开，0 = 按 WIFI_PS）
    SWAPFILE_MB=auto       # 磁盘二级交换文件（MB）：auto = 低内存自动（单应用 <350MB=256、350..600MB=128，桌面 <400MB=256），0 = 关，1..256 = 指定大小
    ANDROID_DNS="223.5.5.5 223.6.6.6"
    KFB_CONTRAST=1.3       # 显示：对比度曲线 gamma 1.0~2.5
    KFB_DITHER=3           # 硬件抖动：0 关，1/2/3 开（硬件只有开 / 关）。只用在有图片的刷新上，文字不抖动（epd.c text_no_dither）
    KFB_FLASH=8            # 显示：每翻 N 页（大面积变化）整屏闪刷一次，0 = 不按页数（和 Kindle 的页面刷新一样，清残影）
    KFB_INVERT=0           # 显示：反色
    KFB_LIGHTF=0           # 显示：浅色过滤 0 关 1 弱 2 中 3 强：比阈值浅的颜色（浅灰 / 米色 / 浅绿底、半透明的灰色蒙层）直接变纯白，
                           # 少了抖动噪点和大面积变化，闪刷少（epd.c build_lut：弱 235 / 中 220 / 强 200，按原始亮度）。紧挨着深色笔画的浅色像素不滤，
                           # 字边缘的灰阶留着（lightf_pass，docs/text-sharpness.md）
    KFB_DARKEN=0           # 显示：深色加深 1 = 没被滤成白的部分再压深一档（浅灰字变黑）；和对比度合起来的指数最多 2.5，不把字边缘的灰阶压没
    KFB_SETTLE=40          # 显示：滑动 / 动画时合并中间帧，静止这么多毫秒后才刷（0 = 每帧都刷）
    KFB_MODE=0             # 显示：刷新方式 0 均衡（16 级 REAGL 灰度）1 灰度最准 2 快速（1-bit DU）
    KFB_HOLD=70            # 显示：小于屏幕 3% 的首个变化（按钮高亮）暂缓这么多毫秒，和随后的整页变化合成一次刷新（0 = 不暂缓）
    KFB_SMOOTH=3           # 显示：统一刷新模式（0 自定义 / 1 快速 / 2 均衡 / 3 高清 / 4 极速 A2），0.4.59 起默认 3 清晰（均衡档在老机型上翻页走 DU，字发虚）
    KFB_PACE=0
    KFB_CLEAN=0
    # 图片质量补刷（显示桥 QPASS，毫秒；0 = 关）。显示桥默认 300：画面里“像图片”的块（32x32 格子大多是中灰）静止后
    # 用 GL16 整块重刷一次。在微信读书里它把想法列表的头像 / 配图、输入法键盘的灰色按键当成图片，每次停下都整块重刷：
    # KV 真机诊断里一次重刷 992x1120（大半屏），用户反馈“打开想法一直半屏闪烁、写想法也闪、打字闪”（#78 等）。
    # 0.4.12 以前默认快速档（MODE 2），显示桥在快速档不做这一步，所以那时没有；改成均衡档以后才出现。Mini 默认关。
    KFB_QPASS=0
    KFB_REAGL_MIN=35
    KFB_SCROLLDU=0
    KFB_IMG=0
    KFB_GCN=0
    KFB_NEWWIN=0           # 显示：1 = 换了前台应用后，新应用的第一屏整屏闪刷一次（GC16）
    KFB_ANIM_MODE=0        # 显示：翻页动画 0 关 1 跟随手势 2 左 3 右 4 上 5 下
    KFB_ANIM_DIR=2         # 动画方向：0 下 1 上 2 左 3 右（翻下一页通常用左）
    KFB_ANIM_STEPS=12      # 动画步数：越大越慢越细腻（MTK 驱动要求 <= 刷新区域宽/高）
    KFB_ANIM_MIN=45        # 变化面积超过百分之多少才动画（微信读书翻页约 60%，给别的 App 留余量）
    KFB_ROTATE=0           # 屏幕旋转 0 竖 / 90 / 180 倒过来 / 270（度，画面顺时针转；docs/rotation.md）。180 可即时切换，90/270 要重启 Android
    KFB_AUTO_ROTATE=1      # 重力自动翻转（0°↔180° / 90°↔270° 同轴即时切换，有加速度计的机型生效）
    G_TL=none; G_TR=none; G_BL=kindle; G_BR=none   # 四角长按的动作。左下角默认“回到 Kindle”（2026-11-14 主人定：Android / 应用卡住时总有一个宿主手势能出去，
                           # 手势提示的“没有响应”会说这个）；其余默认不做（握机器时大拇指压在角上 2 秒容易误触发）。只有配了动作的角才吞掉长按（G_CORNERS）
    BOOST_MS=350           # 触摸加速：手指按下瞬时拉满主频，抬手后保持 350ms（单核机型自动 450ms）覆盖书架/菜单渲染再降频。0 = 关
    IDLE_FREEZE=0          # 阅读空闲自动冻结（秒；0 = 关，避免 KT5/KT6 等 512MB 机型解冻卡顿/误吞首击）
    IDLE_WAKE=120          # 空闲冻结定时唤醒周期（秒）
    BOOST_KHZ=0            # 触摸加速提到的频率（kHz）；0 = 当前允许的最高频率
    KFB_SCROLLDELAY=240    # 触摸滚动（docs/legacy-perf.md）：手指拖动时每帧立刻用快刷跟手，停下这么多毫秒后整块补刷 16 级灰度。0 = 关
    KFB_SCROLLSTYLE=1      # 1 拖动时跟手快刷；2 拖动时不刷，停下后刷一次（按应用设）
    KFB_SCROLLWFM=0        # 拖动/划词时的波形：0 = DU（PW6/MTK 默认，更清晰且免换波形组卡顿），1 = A2（极速 A2）
    FAST_DRAG=1            # 单指一动（超过拖动阈值）就马上交给 Android，不等双指判定窗口（G_WINDOW）走完
    KFB_EPD_NICE=-8        # 显示桥的优先级（nice）：单核老机型上应用画图时显示桥不再排在 Android 的界面线程后面。重启 Android 生效
    BG_NICE=10             # 后台应用（oom_score_adj >= 500）所有线程的 nice：老内核没有 cpu cgroup，Android 的后台组不生效（bgnice.sh）。0 = 关
    INPUT_RT=20            # 触摸前端的实时优先级（SCHED_FIFO 1-25；0 = 不改）。重启 Android 生效
    KFB_GESTURES=1         # 全局手势总开关（底边上滑返回总是有效）
    KFB_EDGE_BACK=1        # 底边上滑返回：阅读类 App 自己也用底部上滑（微信读书：上滑显示工具栏），冲突时设 0
    # 每个手势单独的开关（veradroid-input 下一次触摸就读到，不用重启）
    G_EDGE_BACK=1          # 从最下边往上划：返回
    G_EDGE_PANEL=1         # 从最上边往下划：面板
    G_TWO_TAP=1            # 双指轻点：默认触发全刷去残影（单指点击仍为 0ms 直通，零延迟；社区反馈 #36）
    G_TWO_LONG=0           # 双指长按 2 秒：Mini 默认关闭
    G_TWO_BACK=0           # 双指左右滑：Mini 默认关闭
    G_TWO_SLIDE=0          # 双指上下滑：Mini 默认关闭
    G_EDGE_SENS=2          # 边缘滑动灵敏度：0 低 1 标准 2 高（条宽、滑一点即出面板，Mini 默认高灵敏度）
    G_BACK_EXCLUDE=com.tencent.weread.eink,com.tencent.weread   # 这些 App 在前台时不做底边上滑手势（逗号分隔；none = 不排除）。微信读书上滑 = 阅读工具栏
    G_EDGE_THIRDS=1        # 底边分三段：1 = 左/中/右三分之一上划分别做 G_EB_L / G_EB_M / G_EB_R，停住做 G_EB_HOLD；0 = 整条底边返回
    G_EB_L=appopt          # 左段上划
    G_EB_M=home            # 中段上划
    G_EB_R=back            # 右段上划
    G_EB_HOLD=switch       # 上划停住
    G_EB_HOLD_MS=500       # 停住多久算上划停住（毫秒）
    G_TAP=1                # 敲机壳翻页开关
    G_TAP_KEY=voldown      # 敲机壳发的键
    PASS_PX=12             # 单指移动超过这么多像素马上放给 Android
    UPDATE_BACKUP=full     # 更新前备份（安装器读，backup.sh）：full 设置、阅读进度和书 | light 只备份设置和阅读进度 | off 不备份。
                           # 只能经管理请求 updatebackup 改（不在下面 settings_apply 的键里：别的应用不能悄悄把备份关掉）
    UPDATE_CHANNEL=stable  # 更新通道：stable 正式版（默认）| beta 测试版（只能经管理请求 updatechannel 改）
    DNS_MODE=auto          # DNS：auto（Wi-Fi 自动）| aliyun | tencent | google
    G_WINDOW=0             # 双指判定窗口（毫秒）：0 = 全关双指手势时直通 0ms，开启任意双指手势时由 input.sh 自动用 30ms 识别双指
    G_DIAG_SHOT=1          # 两根手指同时点两个对角：截图（和 Kindle 自己的手势一样，#753）；0 = 关
    G_TWO_TAP_ACT=clear    # 双指轻点做什么（动作名同四角长按，见 action.sh / docs/host-settings.md）
    G_TWO_LONG_ACT=invert  # 双指长按 2 秒做什么
    SAVER_EXIT_H=0         # 锁屏（屏保）超过这么多小时，醒来时直接退出 Android 回到 Kindle（不解冻）；0 = 不退出（freeze.sh saver_exit_check）
    CLOCK_OVERLAY=0        # 阅读时右上角显示时间和电量（MiniStub 的 StatusOverlayService，一分钟更新一次；#131）
    CLOCK_INSET=0          # 时间电量从角上往里挪几档：0..3（#435）
    CLOCK_POS=tr           # 时间电量放在哪个角：tr 右上 | tl 左上 | br 右下 | bl 左下（#188）
    APP_SCALE=0            # 显示大小（%）：0 标准 | 87 小 | 113 大 | 127 特大。单应用（微信读书）按 系统密度 × 这个百分比 显示，面板“更多设置”里调，关面板时重开微信读书生效（appprof.sh appdpi_*；#414）
    TAPZONE=0              # 点屏幕两侧翻页（#414–416）：0 = 关，25 / 33 = 左右各 25% / 33%，100 = 全屏（R55 #442：点哪里都下一页，左边 15% 上一页）：微信读书在前台时短按两侧 = 上 / 下一页（veradroid-input，gestures_write 的 G_TZ*_APPS）
    TAPZONE_SWAP=0         # 点屏翻页左右对调（1 = 左侧下一页）
    TAPZONE_KEY=1          # 点屏翻页发的键：1 = 音量键（微信读书认），0 = 翻页键
    TOPGAP=0               # 顶部留白（dp）：微信读书在前台时把屏幕顶上让出这么高（overscan），搜索栏不再贴着屏幕顶（#388）；0 = 关。面板“更多设置”里调（appprof.sh appprof_topgap_*）
    KFB_SAVER_TRANS=0      # 透明息屏：1 = 自定义透明 PNG 息屏时不清屏，直接叠加在当前阅读画面上；0 = 先清白底再画（默认）
    KFB_HWC=1              # 系统合成：1 = hwcomposer.kindle（不缩放的图层按行原样拷贝；去掉 libagl 两个三角形之间 1-2 像素的斜线错位）；0 = 软件 GLES。重启 Android 生效
    KFB_HZ=60              # KFB_HWC=1 时的界面帧率 12 / 15 / 20 / 30 / 60（默认 60：触摸到出帧少等 ~17ms，空闲0唤醒）。重启 Android 生效
    KFB_PWRDOWN=1000       # EPDC PMIC 掉电延迟（毫秒）：连翻/菜单期间保持供电省去 30-60ms 唤醒，静止 1s 后断电（0 续航损耗）
    KFB_DIM=20             # 对话框背后的遮罩压暗百分之几（0-100，hwcomposer 画；off = 交给 GLES）。重启 Android 生效
    KFB_ONEPAGE=0          # framework 项目：1 = 系统合成（KFB_HWC=1 且 hwcomposer.kindle 真的装着）时共享缓冲只用一页；512 MB 及以下机型由 lowmem_ram 自动开，1 GB 机型默认 0 避免弹窗双倍重绘。没有 hwc 时不生效（三角花屏，见 container.sh hwc_prepare）
    KFB_RGB565=0           # framework 项目：1 = 不透明的应用窗口用 RGB565 缓冲；512 MB 及以下机型由 lowmem_ram 自动开，1 GB 机型默认 0 保持文字灰阶细腻与省 CPU
    KFB_Y8=1               # 非彩屏 Y8 (1B/px) 灰度直通：HWC 直接 NEON 写入 /dev/kfb/fb.y8，显示桥零转换 NEON 比对，省 75% 共享显存与带宽；0 = 回退原路径
    KFB_FASTIO=1           # fsync 策略（libvdshim.so 探测 /dev/kfb/fastio）：1 = 折中（默认）：只对缓存/临时/日志/dex 输出等可丢文件跳过 fsync，数据库（sqlite/leveldb）、系统与包状态、设置、书和进度文件仍真 fsync；2 = 全部 no-op（旧行为，最快，强制重启/断电可能丢最近约 60 秒数据或损坏数据库）；0 = 全部透传真实 fsync
    USB_ASK=1              # Android 在前台时插上 USB 线：1 = 问要不要切到 USB 传输（回到 Kindle），0 = 不问（usb.sh）
    WIFI_PS=auto           # Wi-Fi 省电：auto（平时省电，传书 / 大量下载时临时关）| on（一直省电）| off（Android 运行时关）
    APP_COMPILE=auto       # 应用预编译（compile.sh）：auto | speed | off
    COMPILE_RUNNING=auto   # 没有能用编译代码的应用（更新后失效 / 刚装好）在用着也编：auto | 0 = 以前那样等它退出（compile.sh compile_nocode）
    COMPILE_LOCK=1         # 微信读书要预编译时盖一层全屏锁、马上用全部线程编，显示进度和剩余时间，编完自动打开微信读书（compile.sh compile_lock_*）；0 = 以前那样等空闲在后台编
    STORAGE_AUTO=1         # 系统盘快满时自动扩大（storage.sh；只对镜像机型有意义）
    TIME_12_24=24          # 12 / 24 小时制：24（默认，#171：群里都要 24 小时制；Kindle 自己常是 12 小时）| 12 | auto（跟 Kindle）
    TZ_OVERRIDE=auto       # 时区：auto（跟 Kindle）| 手动选的时区（地区,城市：Asia,Shanghai；Kindle 没有时区信息、或没登录时用）
    GESTURE_HINT=all       # 手势提示（宿主画的小方块，action.sh / docs/gesture-hint.md）：all 每个手势都提示 | stuck 只在 Android 没有响应时提示 | off 不提示。action.sh 每次手势都重读，立即生效
    SYSTEM_FONT=           # 所有应用的默认字体：Android 里的字体文件路径（/data/media/0/Fonts/…、KindleFonts/…、/system/fonts/…），空 = 原样。
                           # 重启 Android 生效（container.sh 的 sysfont_prepare / sysfont_mount）。settings.conf 里带单引号存
    SYSTEM_FONT_MODE=fallback  # 系统字体怎么用（#424 R54）：fallback = 补字（默认：只加在回退链最后，原来的字体和外观不变，缺的字才用它）| replace = 整体替换默认字体
    EPD_IMX_WAITLOCK=0     # 显示桥 i.MX 屏（PW2–PW4 / KV / KO / KT4…）的等待线程：1 = 改回旧做法（“老机型刷新兼容模式”，#413 按一次不翻、
                           # 第二次跳两页时的兜底开关；完整版 2.0.151 起就有，Mini 12-23 补上）。改了当场重启显示桥
    HAS_WARMTH=1           # 默认支持暖光；单冷光 / 无前光机型由 models/<id>.conf 置 0
    PANEL_LIGHT_STEP=2     # 极速面板前光 / 暖光单次点击步进幅度（#490）：1 | 2（默认）| 3
}
# ---- 低内存模式（一个开关）-------------------------------------------------------------------------------
# 512 MB 的机型（PW5、Kindle 2022 / KT5、KT6 和老机型）上 Kindle 自己的界面和 Android 抢同一块内存。低内存模式把相关做法收在一起：
#   1. Android 运行期间 Kindle 的书库程序（KPPMainApp）停掉；KINDLE_UI=auto 在这个模式下取 stop：连 Java 框架（cvm）也停掉
#      （KT5 模拟器实测：只停框架一项，可用内存 +50 MB、交换区空出 70 MB，见 docs/slim-android.md）；
#   2. 返回 Kindle = 完全退出 Android（不冻结留在内存里）；框架停过的话要等它重新启动，约一分钟，屏幕上有提示；
#   3. 可选的重功能默认关：翻页动画（KFB_ANIM_MODE=0）、窗口动画、几个用不上的系统应用。
# 下面这些是 512 MB 的内核上跑起来的前提，不是“模式”，只看实际内存，LOWMEM=off 也照做：
#   overcommit_memory=1、内核 LMK / lmkd 阈值、zram 扩到 256 MB、Java 堆 128m / 192m（lib/memory.sh）。
# 状态写在 /dev/kfb/ctl/status 里（lowmem= / lowmem_setting= / kindleui=），桌面可以显示；LOWMEM 和 KINDLE_UI 也能从桌面的设置改。
# MemTotal 开机后不变：一个进程里只读一次（性能：settings_load / 冷启动路径上要问好几次，每次一个 awk）
lowmem_ram() { [ -n "$_vd_mt" ] || _vd_mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo); _mt=$_vd_mt; [ -n "$_mt" ] && [ "$_mt" -le 614400 ]; }
# settings_load 读的文件（大小 + 修改时间）+ 系统盘挂载：veradroid.sh 用它判断第二次 settings_load 能不能省。
# 没有 stat -c（一个文件都没报出来）时输出带上 uptime，保证和上一次不同、照旧再读一遍
settings_sig() {
    _ssg=$(stat -c '%n %s %Y' "$SYS/settings.conf" "$SYS/settings.app" "$SYS/model" "$VD/slim" "$VD/settings.test" "$VD/boot/mini-config.conf" "$VD/models" "$VD/models/$(cat "$SYS/model" 2>/dev/null).conf" 2>/dev/null)
    [ -n "$_ssg" ] || _ssg="nostat $(cat /proc/uptime 2>/dev/null) $(date +%s)"
    echo "$_ssg"; grep -c " $SYS " /proc/mounts 2>/dev/null
}
lowmem() {
    case "${LOWMEM:-auto}" in on|1) return 0 ;; off|0) return 1 ;; esac
    lowmem_ram
}
# ---- 具体机型（legacy 包）--------------------------------------------------------------------------------
# 先看主板号（3.0 内核的 /proc/board_id，前三位是机型：亚马逊源码 include/boardid.h），没有或认不出再按硬件特征：
#   3.0：有 fsr_keypad（PagePress）= Voyage；zforce / 短边 600 = KT2；面板短边 758 = PW2，1072 = PW3（Oasis 1 只认主板号）
#   4.1：设备树 imx7d-zelda = Oasis 2 / 3（Oasis 2 的 5.16 内核没有 PID 命名空间）；imx6sll（rex）短边 600 = 入门款 2019，否则 PW4
# 测试 / 排障：$VD/submodel 里写机型名强制指定。结果缓存在 $W/submodel（一次运行内硬件不会变）。
fb_short_side() {
    awk -F'[:x p]' '/^U:/ { w=$2; h=$3; if (w+0 > 0) { print (w < h ? w : h); exit } }' /sys/class/graphics/fb0/modes 2>/dev/null
}
# Oasis 2 / 3 的设备树兼容串一样（imx7d-zelda）。以前只看内核有没有 PID 命名空间，固件较老的 Oasis 3 也没有，会被当成 Oasis 2，
# 冷暖光就调不了（#783）。先看序列号第 4–6 位的机型码，再看背光芯片，都认不出才看命名空间。
zelda_sub() {
    case "$(cut -c4-6 "${VD_USID:-/proc/usid}" 2>/dev/null)" in
        11L|0WL|0WM|0WN|0WP|0WQ) echo ko3; return 0 ;;
        0LM|0LN|0LP|0LQ|0P1|0P2|0P6|0P7|0P8|0S1|0S2|0S3|0S4|0S7|0SA) echo oa2; return 0 ;;
    esac
    _zb=${VD_BLDIR:-/sys/class/backlight}
    if [ -e "$_zb/lm3697-bl0" ]; then echo ko3
    elif [ -e "$_zb/max77796-bl" ]; then echo oa2
    elif [ -e "${VD_NSPID:-/proc/self/ns/pid}" ]; then echo ko3
    else echo oa2; fi
}
model_sub() {
    [ -s "$VD/submodel" ] && { tr -cd 'a-z0-9' < "$VD/submodel"; return 0; }
    [ -n "$W" ] && [ -s "$W/submodel" ] && { cat "$W/submodel"; return 0; }
    _ms=
    case "$(uname -r)" in
        3.*)
            case "$(cut -c1-3 /proc/board_id 2>/dev/null)" in
                027|02A|02E|02F) _ms=pw2 ;;
                01A|01B|025|026|047|048) _ms=kv ;;
                051|052|053|054|055|056) _ms=kt2 ;;
                091|092|093|094|095|096) _ms=kt3 ;;
                067|068|13G) _ms=pw3 ;;
                078|079|07F) _ms=oa1 ;;
            esac
            if [ -z "$_ms" ]; then
                _ms_mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)
                if grep -q 'Name="fsr_keypad"' /proc/bus/input/devices 2>/dev/null; then _ms=kv
                elif grep -qi 'zforce' /proc/bus/input/devices 2>/dev/null; then
                    if [ -n "$_ms_mt" ] && [ "$_ms_mt" -ge 350000 ] 2>/dev/null; then _ms=kt3; else _ms=kt2; fi
                else case "$(fb_short_side)" in
                    600) if [ -n "$_ms_mt" ] && [ "$_ms_mt" -ge 350000 ] 2>/dev/null; then _ms=kt3; else _ms=kt2; fi ;;
                    758) _ms=pw2 ;;
                    1072) _ms=pw3 ;;
                esac; fi
            fi ;;
        4.1.*)
            case "$(tr '\0' ' ' < /proc/device-tree/compatible 2>/dev/null)" in
                *imx7d-zelda*) _ms=$(zelda_sub) ;;
                *imx6sll*) case "$(fb_short_side)" in 600) _ms=kt4 ;; *) _ms=pw4 ;; esac ;;
            esac
            if [ -z "$_ms" ]; then
                _sn6=$(cut -c1-6 /proc/usid 2>/dev/null || true)
                [ -n "$_sn6" ] || _sn6=$(idme -g serial 2>/dev/null | cut -c1-6 || true)
                case "$_sn6" in
                    G000P1|G000S1|G000SA|G000S2) _ms=oa2 ;;
                    G000PP) _ms=pw4 ;;
                    G000WL|G000WM|G000WN|G000WP|G000WQ|G0011L) _ms=ko3 ;;   # Oasis 3（同完整版 tester.sh 的 11L / 0WL-0WQ）
                esac
            fi ;;
        4.9.*|5.*|6.*)
            _dt=$(tr '\0' ' ' < /proc/device-tree/compatible 2>/dev/null)
            case "$_dt" in
                *sangria*) _ms=pw6 ;;
                *seabreeze*) _ms=cs ;;
                *pw7*) _ms=pw7 ;;
                *po8*|*prosecco*|*platpo8*|*kt7*|*kc2026*|*basic6*) _ms=kt7 ;;
                *paloma*|*pa6*) _ms=ks3 ;;
                *calvados*|*cs8*) _ms=ksc ;;
                *malbec*) _ms=pw5 ;;
                *rossini*) _ms=kt6 ;;
                *cava*) _ms=kt5 ;;
                *barolo*) _ms=ks ;;
                *pisco*) _ms=ks2 ;;
            esac
            _sn3=$(cut -c4-6 /proc/usid 2>/dev/null || true)
            [ -n "$_sn3" ] || _sn3=$(idme -g serial 2>/dev/null | cut -c4-6 || true)
            case "$_sn3" in
                6HQ|6HR|6HN|6HP|5W6|5W5|56T|56S|56U|56V) _ms=kt7 ;;
                33W|33X) _ms=pw6 ;;
                5R0|5R1|5R2|5R3|5R4|5R5|65N|65P|65Q) _ms=pw7 ;;
                4PG|4PE|4PL|4F8|4FA|454) _ms=ks3 ;;
                4VX|4PF|4PH|4F9|4FB|46P) _ms=ksc ;;
            esac
            if [ -z "$_ms" ]; then
                _res=$(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null || true)
                case "$_dt" in
                    *mt8110*)
                        case "${_res%%,*}" in
                            1236|1248) _ms=pw5 ;;
                            1860|1872|2480)
                                case "$_sn3" in
                                    27J|2BL|263|227|2BM|23L|23M|270) _ms=ks ;;
                                    3V0|3V1|3X5|3UV|3X4|3X3|41E|410|3XE) _ms=ks2 ;;
                                    *) [ "${_res%%,*}" = 1872 ] && _ms=ks2 || _ms=ks ;;
                                esac ;;
                            1072) case "$(stat -f -c %T /mnt/base-us 2>/dev/null)" in
                                      vfat|msdos) _ms=kt5 ;;
                                      *) _ms=kt6 ;;
                                  esac ;;
                        esac ;;
                esac
            fi
            if [ -z "$_ms" ] && [ "${_res%%,*}" = 1272 ]; then
                if [ "$(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null)" = 32 ] || grep -q '^cfa ' /proc/modules 2>/dev/null; then _ms=cs; fi
            fi
            if [ -z "$_ms" ]; then
                case "$(uname -r)" in
                    5.*|6.*)
                        case "$_res" in
                            1272,*) _ms=pw6 ;;
                            1072,*|1088,*) _ms=kt7 ;;
                            *) _ms=pw7 ;;
                        esac ;;
                esac
            fi ;;
    esac
    [ -n "$_ms" ] && [ -n "$W" ] && [ -d "$W" ] && echo "$_ms" > "$W/submodel" 2>/dev/null
    echo "$_ms"
}
# Kindle 界面这次怎么处置：keep / freeze / park / stop（旧值 normal = keep，nofw = stop）
# park（perf/kui-freeze）：低内存机型上 auto 以前取 stop（Java 框架停掉，回 Kindle 要冷启动：PW5 模拟器 91 秒）。
# 现在内存 > KUI_PARK_MIN_KB（默认 350000，256 MB 机型照旧 stop）、内核有 memory cgroup 时取 park：框架不停，
# 放进单独的 memory cgroup 把它的页一次性挤进 zram（framework.sh kui_park），回 Kindle 只要解冻 + 回主页（几秒）。
# KUI_PARK=0 或 KINDLE_UI=stop 回到以前的做法。
kui_park_ok() {
    [ "${KUI_PARK:-1}" != 0 ] || return 1
    [ ! -f "$SYS/kui-park.bad" ] || return 1   # 这台机器上 park 时微信读书反复 ANR 被杀过（memkeep.sh kui_park_watch，完整版 #421）
    [ -f "${KUI_CG_ROOT:-/sys/fs/cgroup/memory}/memory.swappiness" ] || return 1
    _kp_mt=$(awk '/^MemTotal:/{print $2; exit}' "${VD_MEMINFO:-/proc/meminfo}" 2>/dev/null)
    [ -n "$_kp_mt" ] && [ "$_kp_mt" -gt "${KUI_PARK_MIN_KB:-350000}" ] 2>/dev/null
}
kindle_ui_mode() {
    # “回 Kindle 更快”在这台低内存机器上让前台应用反复 ANR 过（memkeep.sh kui_fast_watch 记的 kui-fast.bad）：不再照用户选的
    # keep / freeze，回到下面 auto 的选法；用户在面板里重新选一次就清掉标记再试
    _km_ui=${KINDLE_UI:-auto}
    # libfreeze=…：回 Kindle 后书库程序被它自己的卡死检测杀掉过两次（framework.sh fw_home_check），和内存档无关，一样退回
    case "$_km_ui" in keep|normal|pause|freeze) [ -f "$SYS/kui-fast.bad" ] && { lowmem 2>/dev/null || grep -q libfreeze "$SYS/kui-fast.bad" 2>/dev/null; } && _km_ui=auto ;; esac
    case "$_km_ui" in
        keep|normal|pause) echo keep ;;
        freeze) echo freeze ;;
        park) if kui_park_ok; then echo park; else echo stop; fi ;;
        stop|nofw) echo stop ;;
        *)
            if single_app_active; then
                _km_mt=$(awk '/^MemTotal:/{print $2}' "${VD_MEMINFO:-/proc/meminfo}" 2>/dev/null)
                if [ -n "$_km_mt" ] && [ "$_km_mt" -le 614400 ] 2>/dev/null; then
                    if kui_park_ok; then echo park; else echo stop; fi; return 0
                fi
            fi
            if lowmem; then
                if kui_park_ok; then echo park; else echo stop; fi
            else echo freeze; fi ;;
    esac
}
# Mini 低内存机型返回 Kindle 时冻结（不完全退出）可不可以：单应用、内存 > FREEZE_RETURN_MIN_KB（默认 350000，256 MB 机型除外）、
# LOWMEM_FREEZE_RETURN 没关（=0 回到以前的完全退出）。用户自己在 settings.conf 里写的 RETURN_MODE=off 照旧优先（上面只在没写时改）
mini_freeze_return_ok() {
    [ "${LOWMEM_FREEZE_RETURN:-1}" != 0 ] || return 1
    single_app_active || return 1
    _mf_mt=$(awk '/^MemTotal:/{print $2; exit}' "${VD_MEMINFO:-/proc/meminfo}" 2>/dev/null)
    [ -n "$_mf_mt" ] && [ "$_mf_mt" -gt "${FREEZE_RETURN_MIN_KB:-350000}" ] 2>/dev/null
}
single_app_active() {
    case "${SINGLE_APP:-}" in
        ''|none|default) return 1 ;;
        [A-Za-z]*)
            case "$SINGLE_APP" in *[!A-Za-z0-9_.]*) return 1 ;; esac
            return 0 ;;
        *) return 1 ;;
    esac
}
single_app_shortcut_sync() {
    # VeraDroid Mini uses /mnt/us/documents/VeraDroid-Mini.sh exclusively.
    # Never create VeraDroid-WeRead.sh so Mini never collides with full VeraDroid.
    return 0
}

# PW4：硬件抖动默认改成关（models/old-base.conf，PxP 有序抖动把深灰纯色块画成竖条纹）。桌面的设置页一保存就把当时的
# KFB_DITHER=3 也写进了 settings.conf，默认值改了老用户收不到：每台机器只做一次，删掉 settings.conf 里的 KFB_DITHER=3
# （回到机型默认 0）。之后用户在 设置 → 显示 里再选“有序点阵”，就照用户的。
dither_migrate() {
    [ -f "$SYS/settings.conf" ] && [ ! -f "$SYS/.dither-default-0" ] || return 0
    if grep -q '^KFB_DITHER=3$' "$SYS/settings.conf"; then
        grep -v '^KFB_DITHER=3$' "$SYS/settings.conf" > "$SYS/settings.conf.dm" && mv -f "$SYS/settings.conf.dm" "$SYS/settings.conf" &&
            { type t >/dev/null 2>&1 && t "settings: KFB_DITHER=3 dropped once (PW4 hardware dithering now off by default)"; }
    fi
    touch "$SYS/.dither-default-0" 2>/dev/null
    return 0
}
# 一次性迁移（fix/input-display-1126）：2026-11-23 ~ 11-25 的开箱引导（834989c3 .. 50086841）在“小白模式”里写了 IDLE_FREEZE=30，
# 之后默认改回 0，但已经写进 settings.conf 的那一行一直留着（KT6 用户：点书没反应、翻页跳页时机器上正开着空闲冻结）。
# 只改引导写的那一行。引导一次发 7 个键，那时的 settings_apply（834989c3 / 9c385cab 的键表，按版本实跑过）逐个删旧行、按键表顺序
# 追加，文件里是连着的 KFB_CONTRAST=1.3、KFB_FLASH=6、KFB_LIGHTF=0、KFB_DARKEN=0、KFB_SMOOTH=2、IDLE_FREEZE=30、SAVER_EXIT_H=8。
# 认前六行（不看后面的 SAVER_EXIT_H：fix/legacy-field-1126 的 settings_migrate_saverexit 可能已经删了它）。用户之后自己选过
# 空闲冻结，这一行会挪到文件末尾；改过那五项显示设置里的任何一项，块也断了——都不动。只删块里这一行。做过一次留标记。
# 要在 settings_migrate_saverexit 之前跑：删掉这一行以后 SAVER_EXIT_H=8 才紧跟在 KFB_SMOOTH=2 后面，它的规则才认得出来。
settings_migrate_idle() {
    [ -n "$SYS" ] && [ -f "$SYS/settings.conf" ] && [ ! -f "$SYS/.migr-idle1126" ] || return 0
    if awk '{ l[NR] = $0 } END { for (i = 6; i <= NR; i++) if (l[i] == "IDLE_FREEZE=30" && l[i-1] == "KFB_SMOOTH=2" && l[i-2] == "KFB_DARKEN=0" && l[i-3] == "KFB_LIGHTF=0" && l[i-4] == "KFB_FLASH=6" && l[i-5] == "KFB_CONTRAST=1.3") exit 0; exit 1 }' "$SYS/settings.conf" 2>/dev/null; then
        mi_n=$(awk '!(prev == "KFB_SMOOTH=2" && $0 == "IDLE_FREEZE=30") { n++ } { prev = $0 } END { print n + 0 }' "$SYS/settings.conf" 2>/dev/null)
        if awk '!(prev == "KFB_SMOOTH=2" && $0 == "IDLE_FREEZE=30") { print } { prev = $0 }' "$SYS/settings.conf" > "$SYS/settings.conf.migr" 2>/dev/null &&
            [ "$(wc -l < "$SYS/settings.conf.migr" 2>/dev/null | tr -d ' ')" = "$mi_n" ] &&
            mv -f "$SYS/settings.conf.migr" "$SYS/settings.conf"; then
            type t >/dev/null 2>&1 && t "settings: IDLE_FREEZE=30 from the 11-23..11-25 setup wizard removed (back to the default)"
        else
            rm -f "$SYS/settings.conf.migr"
            return 0
        fi
    fi
    : > "$SYS/.migr-idle1126" 2>/dev/null
    return 0
}
settings_load() {
    settings_migrate_idle
    settings_defaults
    # Resolve model ID: prefer $SYS/model written by installer, fall back to runtime model_sub() so OTA users get full model parity.
    m=$(cat "$SYS/model" 2>/dev/null)
    MODEL_SUB=$(model_sub)
    case "$m" in ''|legacy|imx41|k49) [ -n "$MODEL_SUB" ] && m="$MODEL_SUB" ;; esac
    # First-install default only.  It must be applied before settings.conf:
    # otherwise every settings_apply() reset the user's animation choice to 0.
    case "$m" in
        kt5|kt6|pw6|cs|ks|ks2|pw7|kt7|ks3|ksc) KFB_ANIM_MODE=0 ;;
    esac
    [ "$m" = kt6 ] && KFB_SWIPE=2
    case "$m" in
        pw5|ks|ks2) KFB_DITHER=0; KFB_REAGL_MIN=50; KFB_CLEAN=600 ;;
        ko3) KUI_PARK=0 ;;         # #485：KO3 仅 493 MB，默关 park 改走 stop（models/ko3.conf 同步设置，用户 settings.conf 仍可覆盖）
        kt5) KFB_SWIPE=soft ;;     # #486：KT5 MT8110 4.9.77 硬件 swipe 无效，开动画时走软件分条
    esac
    # 512 MB 及以下机型默认启用单页共享缓冲 + RGB565 窗口缓冲（立省 16–30 MB 显存），机型文件与 settings.conf 仍可覆盖
    if lowmem_ram; then KFB_ONEPAGE=1; KFB_RGB565=1; fi
    lowmem_ram || ZRAM_MB=768
    # legacy 3.*/4.1.* 共用层 old-base.conf 先于具体机型 conf 加载
    case "$(uname -r)" in
        3.*|4.1.*) [ -f "$VD/models/old-base.conf" ] && . "$VD/models/old-base.conf" ;;
    esac
    if [ -n "$m" ] && [ -f "$VD/models/$m.conf" ]; then
        . "$VD/models/$m.conf"
    fi
    # Colorsoft / Scribe Colorsoft (32bpp CFA) auto-detect if model=pw6
    if [ "$m" != cs ] && [ "$m" != ksc ] && [ "$(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null)" = 32 ] && [ -f "$VD/models/cs.conf" ]; then
        . "$VD/models/cs.conf"
    fi
    [ "$m" = pw4 ] && dither_migrate
    settings_migrate_saverexit
    [ -f "$VD/boot/mini-config.conf" ] && . "$VD/boot/mini-config.conf"
    # Auto-detect CPU_CORES when model conf did not set it (e.g. k49 kt5/kt6/pw5)
    if [ -z "${CPU_CORES:-}" ] || [ "${CPU_CORES:-0}" -le 0 ] 2>/dev/null; then
        CPU_CORES=$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 1)
        case "$CPU_CORES" in ''|0|*[!0-9]*) CPU_CORES=1 ;; esac
    fi
    # Single-core Kindles (KV/PW3/PW4/OA1/KT5/KT6): 180-350ms boost drops CPU mid-frame during WeRead bookshelf/menu layout;
    # raise default boost to 450ms unless the user explicitly configured BOOST_MS in settings.conf.
    if [ "${CPU_CORES:-1}" -le 1 ] 2>/dev/null && ! grep -qs '^BOOST_MS=' "$SYS/settings.conf" 2>/dev/null; then
        case "${BOOST_MS:-0}" in 180|280|350) BOOST_MS=450 ;; esac
    fi
    # Cap default HWC VSync to <=30Hz on single-core or <700MB RAM Kindles (preserve model-lowered 20Hz on 256MB PW2/KT2)
    _sc_mt=$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null)
    if { [ "${CPU_CORES:-1}" -le 1 ] 2>/dev/null || { [ -n "$_sc_mt" ] && [ "$_sc_mt" -lt 700000 ] 2>/dev/null; }; } && [ "${KFB_HZ:-60}" -gt 30 ] 2>/dev/null && ! grep -qs '^KFB_HZ=' "$SYS/settings.conf" 2>/dev/null; then
        KFB_HZ=30
    fi
    # Color Kindles (e.g. Colorsoft / KSC) keep CFA color pipeline unless explicitly overridden in settings.conf
    if [ "${KFB_COLOR:-0}" = 1 ]; then KFB_Y8=0; KFB_RGB565=0; fi
    [ -f "$SYS/settings.conf" ] && . "$SYS/settings.conf"
    case "${UPDATE_CHANNEL:-stable}" in beta) UPDATE_CHANNEL=beta ;; *) UPDATE_CHANNEL=stable ;; esac
    # 排障 / 测试用的覆盖：系统盘没挂上时也能改（settings.conf 在系统盘里）
    [ -f "$VD/slim" ] && SLIM=$(cat "$VD/slim" 2>/dev/null)
    # 同上，任意设置（KEY=value 行，比如测试时 LOWMEM=off / KINDLE_UI=keep）：程序目录在用户分区上，不用先挂系统盘
    [ -f "$VD/settings.test" ] && . "$VD/settings.test"
    # Low-memory mode: page-turn animation is an optional heavy feature, off unless the user chose one.
    if lowmem && ! grep -qs '^KFB_ANIM_MODE=' "$SYS/settings.conf"; then KFB_ANIM_MODE=0; fi
    # 先按全局 KFB_SMOOTH 展开再记下全局值：面板 / 设置页显示和修改的是全局实际生效设置，
    # 既不能把“当前应用的单独设置”当成全局值发布出去，也不能把被 smooth_apply 覆盖掉的旧 KFB_MODE 假回显为已生效。
    # 档位展开前的原值：应用自己有 KFB_SMOOTH 时按原值重新展开。以前两次展开叠在一起，全局档位里有、应用档位里没有的键
    # 漏进应用（全局 3 高清 + 番茄的均衡：KFB_SETTLE=100；全局 4：GCN 15 而不是 20），1.43 只展开一次没有这个问题
    for k in $SMOOTH_KEYS; do eval "RAW_$k=\$$k"; done
    smooth_apply
    for k in KFB_CONTRAST KFB_DITHER KFB_FLASH KFB_INVERT KFB_LIGHTF KFB_DARKEN KFB_MODE KFB_SETTLE KFB_HOLD KFB_SMOOTH KFB_NEWWIN KFB_SCROLLDELAY KFB_SCROLLSTYLE KFB_SCROLLWFM KFB_ANIM_MODE KFB_ANIM_DIR KFB_ANIM_STEPS KFB_ANIM_MIN; do eval "GLOB_$k=\$$k"; done
    _am=; _as=
    if [ -f "$SYS/settings.app" ]; then
        _am=$(sed -n 's/^KFB_MODE=//p' "$SYS/settings.app" 2>/dev/null)
        _as=$(sed -n 's/^KFB_SMOOTH=//p' "$SYS/settings.app" 2>/dev/null)
        if [ -n "$_as" ]; then
            for k in $SMOOTH_KEYS; do eval "$k=\$RAW_$k"; done
            . "$SYS/settings.app"
            smooth_apply
            . "$SYS/settings.app"
        else
            if [ -n "$_am" ]; then
                for k in $SMOOTH_KEYS; do eval "$k=\$RAW_$k"; done
            fi
            . "$SYS/settings.app"       # 当前前台应用的显示参数（cmd.sh appdisp 写，已校验）
            [ -n "$_am" ] && KFB_SMOOTH=0
        fi
    fi
    # 512 MB devices: default to full exit when returning to Kindle, unless the
    # user already set RETURN_MODE. A frozen WeRead + Home sits on ~200 MB and
    # is what LMK then shoots (adj 0) when the user re-opens it.
    # Mini（单应用，> 350 MB 的 512 MB 机型）例外（perf/mini）：以前这里一律 off，PW5 / KT5 / KT6 / PW4 / PW3 上每次从 Kindle
    # 回来都是 Android + 微信读书整个冷启动（PW4 用户诊断：点图标到微信读书出来约 1 分钟，之后后台还要忙 2 分钟）。
    # Mini 没有常驻桌面，冻着的只有系统和微信读书（-500 钉住，lmkd / 内核 LMK 不挑它），冻结时 vdkeep 的 swappiness 放开、
    # 让 Kindle 框架起来时把冻着的页换进 zram（freeze.sh fz_mem_park）。解冻约几秒；万一冻着时系统进程被杀，
    # 解冻时 android_unusable 会整套重启（和以前一样的冷启动）。256 MB 机型（<= 350 MB）照旧完全退出。
    if ! grep -q '^RETURN_MODE=' "$SYS/settings.conf" 2>/dev/null; then
        lowmem && ! mini_freeze_return_ok && RETURN_MODE=off
    fi
    # Kindle framework stopped: freezing Android and restarting the framework next to it would put both back in memory
    # (Mini single-app > 350 MB: see above, frozen pages are parked in zram instead).
    [ "$(kindle_ui_mode)" = stop ] && ! mini_freeze_return_ok && RETURN_MODE=off
    # 3.0 内核没有 PID 命名空间，也没有 freezer（冻结只能逐个发 SIGSTOP）：非单应用模式返回 Kindle 一律完全退出；
    # VeraDroid Mini（512 MB+ 单应用模式）允许使用信号冻结（fz_signal）实现 0.3s 冻结 / 0.13s 秒恢复。
    if ! single_app_active && [ ! -e /proc/self/ns/pid ] && [ "$RETURN_MODE" != off ]; then RETURN_MODE=off; RETURN_MODE_FORCED=hostns; fi
}

# 统一 4 档刷新模式（KFB_SMOOTH）映射到显示桥参数（0 = 自定义，保持用户手动项）
# smooth_apply 会改的键（settings_load 用它们在应用有自己的档位时退回展开前的原值）
SMOOTH_KEYS="KFB_PACE KFB_HOLD KFB_CLEAN KFB_REAGL_MIN KFB_MODE KFB_SETTLE KFB_SCROLLWFM KFB_SCROLLDU KFB_SCROLLDELAY KFB_GCN KFB_IMG"
smooth_apply() {
    case "$(uname -r 2>/dev/null)" in
        3.*|4.1.*)
            case "$KFB_SMOOTH" in
                1) KFB_MODE=2; KFB_HOLD=0;  KFB_SETTLE=0;  KFB_CLEAN=260; KFB_REAGL_MIN=75; KFB_SCROLLWFM=0; KFB_SCROLLDU=0;   KFB_SCROLLDELAY=260; KFB_IMG=0 ;;
                2) KFB_MODE=0; KFB_HOLD=0;  KFB_SETTLE=15; KFB_CLEAN=240; KFB_REAGL_MIN=22; KFB_SCROLLWFM=0; KFB_SCROLLDU=240; KFB_SCROLLDELAY=240; KFB_IMG=0 ;;
                3) KFB_MODE=1; KFB_HOLD=35; KFB_SETTLE=45; KFB_CLEAN=0;   KFB_REAGL_MIN=20; KFB_SCROLLWFM=0; KFB_SCROLLDU=0;   KFB_IMG=25 ;;
                4) KFB_MODE=2; KFB_HOLD=0;  KFB_SETTLE=20; KFB_CLEAN=300; KFB_REAGL_MIN=85; KFB_SCROLLWFM=1; KFB_SCROLLDU=0;   KFB_SCROLLDELAY=260; KFB_IMG=0 ;;
                *) KFB_SMOOTH=0 ;;
            esac ;;
        *)
            # 4.9+/5.x/6.x (k49/pw6): full Mainline smooth presets (PACE + REAGL + CLEAN + SCROLLDU + GCN)
            case "$KFB_SMOOTH" in
                1) KFB_PACE=1; KFB_HOLD=0;  KFB_CLEAN=260; KFB_REAGL_MIN=75; KFB_MODE=2; KFB_SCROLLWFM=0; KFB_SCROLLDU=0;   KFB_SCROLLDELAY=260; KFB_IMG=0;  [ "${KFB_GCN:-0}" = 0 ] && [ "${KFB_FLASH:-8}" != 0 ] && KFB_GCN=15 ;;
                2) KFB_PACE=1; KFB_HOLD=0;  KFB_CLEAN=240; KFB_REAGL_MIN=22; KFB_MODE=0; KFB_SCROLLWFM=0; KFB_SCROLLDU=240; KFB_SCROLLDELAY=240; KFB_IMG=0;  [ "${KFB_GCN:-0}" = 0 ] && [ "${KFB_FLASH:-8}" != 0 ] && KFB_GCN=18 ;;
                3) KFB_PACE=0; KFB_HOLD=35; KFB_CLEAN=0;   KFB_REAGL_MIN=20; KFB_MODE=1; KFB_SETTLE=50;   KFB_SCROLLWFM=0; KFB_SCROLLDU=0;   KFB_IMG=25 ;;
                4) KFB_PACE=1; KFB_HOLD=0;  KFB_CLEAN=300; KFB_REAGL_MIN=85; KFB_MODE=2; KFB_SCROLLWFM=1; KFB_SCROLLDU=0;   KFB_SCROLLDELAY=260; KFB_IMG=0;  [ "${KFB_GCN:-0}" = 0 ] && [ "${KFB_FLASH:-8}" != 0 ] && KFB_GCN=12 ;;
                *) KFB_SMOOTH=0 ;;
            esac ;;
    esac
}

# 把当前设置写给桌面看（/dev/kfb/settings）
settings_publish() {
    if type _vd_uniq >/dev/null 2>&1; then _vd_uniq sp_u; else sp_u="$$"; fi
    sp_t="$X/settings.tmp.$sp_u"
    # 有 Kindle 蓝牙栈（可接蓝牙翻页器）：面板据此显示“翻页键 / 蓝牙翻页器”方向按钮（#387 KS/KT6/KS2 没有实体翻页键）。
    # bt_supported 最后一步会调 lipc，结果只算一次
    if [ -z "$_sp_bthw" ] && type bt_supported >/dev/null 2>&1; then
        _sp_bthw=0; bt_supported && _sp_bthw=1
    fi
    { for k in KFB_CONTRAST KFB_DITHER KFB_FLASH KFB_INVERT KFB_LIGHTF KFB_DARKEN KFB_MODE KFB_SETTLE KFB_HOLD KFB_SMOOTH KFB_NEWWIN KFB_HWC KFB_HZ KFB_DIM KFB_ANIM_MODE KFB_ANIM_DIR KFB_ANIM_STEPS KFB_ANIM_MIN KFB_GESTURES KFB_ROTATE KFB_AUTO_ROTATE RETURN_MODE LOWMEM KINDLE_UI SINGLE_APP SINGLE_APP_AUDIO SINGLE_APP_AUTOWIFI SWAPFILE_MB DNS_MODE G_TL G_TR G_BL G_BR G_EDGE_BACK G_EDGE_PANEL G_TWO_TAP G_TWO_LONG G_TWO_BACK G_TWO_SLIDE G_EDGE_SENS STORAGE_AUTO G_BACK_EXCLUDE G_EDGE_THIRDS G_EB_L G_EB_M G_EB_R G_EB_HOLD G_EB_HOLD_MS G_TWO_TAP_ACT G_TWO_LONG_ACT G_DIAG_SHOT G_TAP G_TAP_KEY WIFI_PS APP_COMPILE TIME_12_24 TZ_OVERRIDE BG_FREEZE SAVER_EXIT_H KFB_SAVER_TRANS CLOCK_OVERLAY CLOCK_POS CLOCK_INSET TOPGAP TAPZONE TAPZONE_SWAP TAPZONE_KEY APP_SCALE GESTURE_HINT BOOST_MS BOOST_KHZ SCROLL_PX PASS_PX KFB_SCROLLDELAY KFB_SCROLLSTYLE KFB_SCROLLWFM FAST_DRAG UPDATE_BACKUP UPDATE_CHANNEL USB_ASK KLIB_BIND PAGE_KEYS_MAP PAGE_KEYS_SWAP SYSTEM_FONT_MODE PANEL_LIGHT_STEP NATIVE_PANEL EPD_IMX_WAITLOCK; do eval "echo $k=\${GLOB_$k:-\$$k}"; done; echo "PAGE_KEYS_HW=$([ -n "$PAGE_KEYS" ] && echo 1 || echo 0)"; echo "BT_HW=${_sp_bthw:-0}"; echo "ACCEL_HW=$(if [ "${ACCEL_HW:-0}" = 1 ] || [ "${HAS_ACCEL:-0}" = 1 ] || [ -n "$(type input_find_accel >/dev/null 2>&1 && input_find_accel)" ]; then echo 1; else echo 0; fi)"; } > "$sp_t" \
        && printf 'SYSTEM_FONT=%s\nSYSTEM_FONT_LIVE=%s\nSYSTEM_FONT_LIVE_MODE=%s\nSYSTEM_FONT_BAD=%s\n' "$SYSTEM_FONT" "$(cat $W/sysfont/android 2>/dev/null)" "$(cat $W/sysfont/mode 2>/dev/null)" "$(cat $SYS/sysfont.bad 2>/dev/null)" >> "$sp_t" \
        && mv -f "$sp_t" $X/settings \
        || rm -f "$sp_t"
    type ub_mirror >/dev/null 2>&1 && ub_mirror      # 安装器读的副本（backup.sh）
    _sp_st=
    [ -r "$SYS/saver-trans" ] && read -r _sp_st < "$SYS/saver-trans" 2>/dev/null
    case "$_sp_st" in 0|1) ;; *) _sp_st=${KFB_SAVER_TRANS:-0} ;; esac
    printf '%s\n' "$_sp_st" > "$X/saver-trans" 2>/dev/null && chmod 644 "$X/saver-trans" 2>/dev/null || true
    mkdir -p /mnt/base-us/veradroid-mini/state 2>/dev/null
    if [ "${STORAGE_AUTO:-1}" = 0 ]; then echo 0; else echo 1; fi > /mnt/base-us/veradroid-mini/state/storage.auto 2>/dev/null
    return 0
}
# 桌面写了 ctl/settings.new（KEY=value 行）：只接受已知的键和简单的值，合并进 settings.conf，立即生效的推给显示桥
settings_apply() {
    SL_FRESH=0      # 只认这次 apply 里 appprof_send 读的那一遍（别的地方早先读的不算）
    # 先把文件挪走再读：看门狗和命令监听会同时调到这里（桌面发 apply 的同时看门狗看到 settings.new），
    # 以前两个一起读同一个文件，一个读完删掉，另一个满屏 "sed: settings.new: No such file"，那次设置可能没存上（用户诊断）
    if type _vd_uniq >/dev/null 2>&1; then _vd_uniq sa_u; else sa_u="$$.$(cut -d' ' -f1 /proc/uptime 2>/dev/null | tr -d .)"; fi
    sfile=$W/settings.apply.$sa_u
    mv -f $X/home/settings.new "$sfile" 2>/dev/null || mv -f $X/ctl/settings.new "$sfile" 2>/dev/null || return 0
    if [ -s "$sfile" ]; then
        sa_raw=" $(tr '\n' ' ' < "$sfile") "
        : > "$sfile.upd"
        for k in KFB_CONTRAST KFB_DITHER KFB_FLASH KFB_INVERT KFB_LIGHTF KFB_DARKEN KFB_MODE KFB_SETTLE KFB_HOLD KFB_SMOOTH KFB_NEWWIN KFB_HWC KFB_HZ KFB_DIM KFB_ANIM_MODE KFB_ANIM_DIR KFB_ANIM_STEPS KFB_ANIM_MIN KFB_GESTURES KFB_ROTATE KFB_AUTO_ROTATE RETURN_MODE LOWMEM KINDLE_UI SINGLE_APP SINGLE_APP_AUDIO SINGLE_APP_AUTOWIFI SWAPFILE_MB DNS_MODE G_TL G_TR G_BL G_BR G_EDGE_BACK G_EDGE_PANEL G_TWO_TAP G_TWO_LONG G_TWO_BACK G_TWO_SLIDE G_EDGE_SENS STORAGE_AUTO G_BACK_EXCLUDE G_EDGE_THIRDS G_EB_L G_EB_M G_EB_R G_EB_HOLD G_EB_HOLD_MS G_TWO_TAP_ACT G_TWO_LONG_ACT G_DIAG_SHOT G_TAP G_TAP_KEY WIFI_PS APP_COMPILE TIME_12_24 TZ_OVERRIDE BG_FREEZE SAVER_EXIT_H KFB_SAVER_TRANS CLOCK_OVERLAY CLOCK_POS CLOCK_INSET TOPGAP TAPZONE TAPZONE_SWAP TAPZONE_KEY APP_SCALE GESTURE_HINT BOOST_MS BOOST_KHZ SCROLL_PX PASS_PX KFB_SCROLLDELAY KFB_SCROLLSTYLE KFB_SCROLLWFM FAST_DRAG USB_ASK KLIB_BIND PAGE_KEYS_MAP PAGE_KEYS_SWAP SYSTEM_FONT_MODE PANEL_LIGHT_STEP EPD_IMX_WAITLOCK; do
            case "$sa_raw" in *" $k="*) ;; *) continue ;; esac
            v=$(sed -n "s/^$k=//p" "$sfile" | tail -1)
            [ -n "$v" ] || { [ "$k" = SINGLE_APP ] && v=default || continue; }
            case "$v" in *[!0-9A-Za-z._,]*) continue ;; esac
            case "$k=$v" in
                LOWMEM=auto|LOWMEM=on|LOWMEM=off|LOWMEM=default) ;; LOWMEM=*) continue ;;
                KINDLE_UI=auto|KINDLE_UI=keep|KINDLE_UI=freeze|KINDLE_UI=park|KINDLE_UI=stop|KINDLE_UI=default) ;; KINDLE_UI=*) continue ;;
                SINGLE_APP=none|SINGLE_APP=default) v=default ;;
                SINGLE_APP=[A-Za-z]*) case "$v" in *[!A-Za-z0-9_.]*) continue ;; esac ;;
                SINGLE_APP=*) continue ;;
                SINGLE_APP_AUDIO=0|SINGLE_APP_AUDIO=1|SINGLE_APP_AUDIO=default) ;; SINGLE_APP_AUDIO=*) continue ;;
                SINGLE_APP_AUTOWIFI=0|SINGLE_APP_AUTOWIFI=1|SINGLE_APP_AUTOWIFI=default) ;; SINGLE_APP_AUTOWIFI=*) continue ;;
                SWAPFILE_MB=auto|SWAPFILE_MB=default) ;;
                SWAPFILE_MB=[0-9]*) case "$v" in *[!0-9]*) continue ;; esac; [ "$v" -gt 256 ] && v=256 ;;
                SWAPFILE_MB=*) continue ;;
                GESTURE_HINT=all|GESTURE_HINT=stuck|GESTURE_HINT=off|GESTURE_HINT=default) ;; GESTURE_HINT=*) continue ;;
                PAGE_KEYS_MAP=volume|PAGE_KEYS_MAP=page|PAGE_KEYS_MAP=dpad|PAGE_KEYS_MAP=default) ;; PAGE_KEYS_MAP=*) continue ;;
                PAGE_KEYS_SWAP=0|PAGE_KEYS_SWAP=1|PAGE_KEYS_SWAP=default) ;; PAGE_KEYS_SWAP=*) continue ;;
                SYSTEM_FONT_MODE=fallback|SYSTEM_FONT_MODE=replace|SYSTEM_FONT_MODE=default) ;; SYSTEM_FONT_MODE=*) continue ;;
                KLIB_BIND=0|KLIB_BIND=ro|KLIB_BIND=1|KLIB_BIND=default) ;; KLIB_BIND=*) continue ;;
                BG_FREEZE=0|BG_FREEZE=1|BG_FREEZE=default) ;; BG_FREEZE=*) continue ;;
                KFB_SAVER_TRANS=0|KFB_SAVER_TRANS=1|KFB_SAVER_TRANS=default) ;; KFB_SAVER_TRANS=*) continue ;;
                CLOCK_OVERLAY=0|CLOCK_OVERLAY=1|CLOCK_OVERLAY=default) ;; CLOCK_OVERLAY=*) continue ;;
                CLOCK_POS=tr|CLOCK_POS=tl|CLOCK_POS=br|CLOCK_POS=bl|CLOCK_POS=default) ;; CLOCK_POS=*) continue ;;
                CLOCK_INSET=[0-3]|CLOCK_INSET=default) ;; CLOCK_INSET=*) continue ;;
                APP_SCALE=0|APP_SCALE=87|APP_SCALE=113|APP_SCALE=127|APP_SCALE=default) ;; APP_SCALE=*) continue ;;
                TAPZONE=0|TAPZONE=25|TAPZONE=33|TAPZONE=100|TAPZONE=default) ;; TAPZONE=*) continue ;;
                TAPZONE_SWAP=0|TAPZONE_SWAP=1|TAPZONE_SWAP=default) ;; TAPZONE_SWAP=*) continue ;;
                TAPZONE_KEY=0|TAPZONE_KEY=1|TAPZONE_KEY=default) ;; TAPZONE_KEY=*) continue ;;
                TOPGAP=0|TOPGAP=8|TOPGAP=16|TOPGAP=24|TOPGAP=32|TOPGAP=40|TOPGAP=48|TOPGAP=64|TOPGAP=default) ;; TOPGAP=*) continue ;;
                KFB_AUTO_ROTATE=0|KFB_AUTO_ROTATE=1|KFB_AUTO_ROTATE=default) ;; KFB_AUTO_ROTATE=*) continue ;;
                PANEL_LIGHT_STEP=1|PANEL_LIGHT_STEP=2|PANEL_LIGHT_STEP=3|PANEL_LIGHT_STEP=default) ;; PANEL_LIGHT_STEP=*) continue ;;
                EPD_IMX_WAITLOCK=0|EPD_IMX_WAITLOCK=1|EPD_IMX_WAITLOCK=default) ;; EPD_IMX_WAITLOCK=*) continue ;;
            esac
            printf '%s=%s\n' "$k" "$v" >> "$sfile.upd"
        done
        if [ -s "$sfile.upd" ]; then
            if { { grep -q '^KFB_MODE=' "$sfile.upd" && ! grep -q '^KFB_MODE=default$' "$sfile.upd"; } ||
                 { grep -q '^KFB_SETTLE=' "$sfile.upd" && ! grep -q '^KFB_SETTLE=default$' "$sfile.upd"; }; } &&
               ! grep -q '^KFB_SMOOTH=' "$sfile.upd"; then
                printf 'KFB_SMOOTH=0\n' >> "$sfile.upd"
            fi
            # KEY=default：删掉用户的设置，回到默认值（机型默认 / models/<id>.conf / settings_defaults）——桌面“恢复默认设置”用
            # 纯 POSIX + 同文件系统临时文件原子替换（避免老固件 BusyBox awk 兼容性差异与跨分区 mv 静默失败）
            sa_lk=0
            type vd_file_lock >/dev/null 2>&1 && vd_file_lock "$SYS/settings.conf" && sa_lk=1
            touch "$SYS/settings.conf" 2>/dev/null
            sa_tmp="$SYS/.settings.conf.tmp.$sa_u"
            # 复制没成 / 写到一半没空间了就放弃这次保存：以前复制失败当成空文件继续，最后用只有这几个键的新文件盖掉 settings.conf（丢掉所有设置）
            sa_ok=1
            sa_in=$(awk 'END { print NR + 0 }' "$SYS/settings.conf" 2>/dev/null)
            awk '{ print }' "$SYS/settings.conf" > "$sa_tmp" 2>/dev/null &&
                [ "$(wc -l < "$sa_tmp" 2>/dev/null | tr -d ' ')" = "$sa_in" ] || sa_ok=0
            while [ "$sa_ok" = 1 ] && IFS='=' read -r sa_k sa_v; do
                [ -n "$sa_k" ] || continue
                sa_exp=$(awk -v k="$sa_k" 'index($0, k "=") != 1 { n++ } END { print n + 0 }' "$sa_tmp" 2>/dev/null)
                [ "$sa_v" = default ] || sa_exp=$((sa_exp + 1))
                grep -v "^${sa_k}=" "$sa_tmp" > "$sa_tmp.n" 2>/dev/null
                [ $? -le 1 ] || { sa_ok=0; break; }
                [ "$sa_v" = default ] || printf '%s=%s\n' "$sa_k" "$sa_v" >> "$sa_tmp.n" 2>/dev/null || { sa_ok=0; break; }
                [ "$(wc -l < "$sa_tmp.n" 2>/dev/null | tr -d ' ')" = "$sa_exp" ] || { sa_ok=0; break; }
                mv -f "$sa_tmp.n" "$sa_tmp" || { sa_ok=0; break; }
            done < "$sfile.upd"
            if [ "$sa_ok" = 1 ] && mv -f "$sa_tmp" "$SYS/settings.conf"; then :
            else rm -f "$sa_tmp" "$sa_tmp.n"; t "settings: failed to update $SYS/settings.conf"; fi
            [ "$sa_lk" = 1 ] && vd_file_unlock "$SYS/settings.conf"
        fi
    fi
    # 系统字体：值是路径（有 /、-、空格、中文），不走上面那条只认 [0-9A-Za-z._,] 的规则。只收三个字体目录里的文件（sysfont_host），
    # 不收引号、$、`、\；带单引号写进 settings.conf（root 会 source 它）。default / none = 删掉（原样字体）。重启 Android 生效。
    if grep -q '^SYSTEM_FONT=' "$sfile"; then
        v=$(sed -n 's/^SYSTEM_FONT=//p' "$sfile" | tail -1)
        case "$v" in
            ''|default|none) v= ;;
            *[\'\"\$\`\\]*) v=bad ;;
            *) sysfont_host "$v" >/dev/null || v=bad ;;
        esac
        if [ "$v" != bad ]; then
            if [ -n "$v" ]; then vd_conf_set $SYS/settings.conf SYSTEM_FONT "'$v'"; else vd_conf_set $SYS/settings.conf SYSTEM_FONT; fi \
                || t "settings: could not save SYSTEM_FONT (disk full?), settings.conf left as it was"
            rm -f $SYS/sysfont.bad $SYS/sysfont.try      # 用户重新选过：之前“开不了机”的记录作废
            t "settings: SYSTEM_FONT=${v:-stock} (restart Android to apply)"
        else
            t "settings: SYSTEM_FONT rejected"
        fi
    fi
    # 换了补字 / 整体替换：之前“开不了机”的记录作废（#424）
    grep -q '^SYSTEM_FONT_MODE=' "$sfile.upd" 2>/dev/null && rm -f $SYS/sysfont.bad $SYS/sysfont.try
    sa_dns_ch=0
    grep -q '^DNS_MODE=' "$sfile.upd" 2>/dev/null && sa_dns_ch=1
    sa_wl_ch=0; grep -q '^EPD_IMX_WAITLOCK=' "$sfile.upd" 2>/dev/null && sa_wl_ch=1
    # 用户在面板里重新选了“回 Kindle 的方式”：清掉“上次这台机器吃不消”的标记，照这次选的再试（memkeep.sh kui_fast_watch）
    grep -q '^KINDLE_UI=' "$sfile.upd" 2>/dev/null && rm -f "$SYS/kui-fast.bad" "$SYS/kui-fast.freeze"
    sa_flash_ch=0
    grep -qE '^KFB_(FLASH|INVERT|SMOOTH|CONTRAST|LIGHTF|DARKEN|MODE)=' "$sfile.upd" 2>/dev/null && sa_flash_ch=1
    sa_gap_ch=0
    grep -q '^TOPGAP=' "$sfile.upd" 2>/dev/null && sa_gap_ch=1
    # 这次真的改了哪些“要额外动作”的键：按这次收到的键判断，不和本 shell 里上一次的变量比。看门狗和命令监听是两个 shell，
    # 谁先拿到 settings.new 谁做；看门狗 shell 里的 PAGE_KEYS_SWAP 等可能还是很久以前的值，旧值碰巧等于新值时对调就漏了
    sa_pk_ch=0
    grep -qE '^PAGE_KEYS_(MAP|SWAP)=' "$sfile.upd" 2>/dev/null && sa_pk_ch=1
    sa_tz_ch=0
    grep -qE '^(TZ_OVERRIDE|TIME_12_24)=' "$sfile.upd" 2>/dev/null && sa_tz_ch=1
    if grep -q '^KFB_ANIM_MODE=0$' "$sfile.upd" 2>/dev/null && [ -f "$SYS/settings.app" ]; then
        grep -v '^KFB_ANIM_MODE=' "$SYS/settings.app" > "$SYS/settings.app.tmp" 2>/dev/null \
            && mv -f "$SYS/settings.app.tmp" "$SYS/settings.app" 2>/dev/null || rm -f "$SYS/settings.app.tmp" 2>/dev/null
    fi
    rm -f "$sfile" "$sfile.upd" "$sfile.conf"
    pk_before=$PAGE_KEYS_MAP
    pks_before=${PAGE_KEYS_SWAP:-0}
    dns_before=$DNS_MODE
    if [ "$sa_flash_ch" = 1 ] && type appprof_fg >/dev/null 2>&1; then
        sa_pkg=$(cat $W/appprof.pkg 2>/dev/null)
        if [ -n "$sa_pkg" ]; then
            rm -f $W/appprof.pkg
            appprof_fg "$sa_pkg"
        fi
    fi
    # 上面 appprof_fg 换了显示参数时 appprof_send 刚 settings_load 过（settings.conf 之后没再动）：不再读第二遍（perf/mini）
    if [ "${SL_FRESH:-0}" = 1 ]; then SL_FRESH=0; else settings_load; fi
    # 显示参数先发给显示桥（用户在面板上点的多半是显示项，看得见的效果最先到），再写发布文件、手势、翻页键这些
    # ANIM 必须先于 SET：显示桥收到 SET 会立刻重绘，若 ANIM 在后面，这次重绘仍用旧步数，
    # 下一条 P/D 又可能先碰到旧缓冲，导致“设置里选了 6 步，日志还是 12”。
    # 一次写进 FIFO（一次 open、一个 vd_timeout 子进程）：以前一条一个 epd_send，12 条左右各 fork 一次 sh（老机型每次几十毫秒），
    # 显示桥照样一行一行按顺序处理
    sa_newbr=1; case "$(uname -r 2>/dev/null)" in 3.*|4.1.*) sa_newbr= ;; esac     # 3.x / 4.1 的显示桥没有 PACE 那几条
    epd_send_lines "$(echo "ANIM $KFB_ANIM_MODE $KFB_ANIM_DIR $KFB_ANIM_STEPS $KFB_ANIM_MIN"
        echo "SET $KFB_CONTRAST $KFB_DITHER $KFB_FLASH $KFB_INVERT $KFB_MODE $KFB_SETTLE ${KFB_LIGHTF:-0} ${KFB_DARKEN:-0}"
        echo "HOLD ${KFB_HOLD:-70}"
        echo "QPASS ${KFB_QPASS:-0}"
        [ -n "$sa_newbr" ] && { echo "PACE ${KFB_PACE:-0}"; echo "CLEAN ${KFB_CLEAN:-0}"; echo "REAGL ${KFB_REAGL_MIN:-35}"; echo "SCROLLDU ${KFB_SCROLLDU:-0}"; echo "IMG ${KFB_IMG:-0}"; echo "GCN ${KFB_GCN:-0}"; }
        epd_scroll_lines)"
    settings_publish
    # 顶部留白改了（#388）：Android 在跑、没冻着就马上让 / 复原（appprof.sh）；冻着的话解冻时按新值让
    if [ "$sa_gap_ch" = 1 ] && [ ! -f $W/frozen ] && type appprof_topgap_thaw >/dev/null 2>&1 && alive $W/pid; then
        appprof_topgap_thaw
    fi
    # 手势开关：输入程序每次触摸前看这个标记文件（先写手势，不被 ndc / 显示桥阻塞）
    if [ "$KFB_GESTURES" = 0 ]; then touch $W/nogestures; else rm -f $W/nogestures; fi
    gestures_write
    single_app_shortcut_sync
    # 实体翻页键发成什么键（memory.sh）：改了就重写键位表，让 Android 重新打开这个设备（立即生效；page_keys_layout 内容没变就什么都不做）
    # #413 老机型刷新兼容模式：等待线程的做法只在显示桥启动时定（环境变量），改了就当场重启显示桥，起来后重画当前画面。
    # fd 3 是命令 FIFO，不让显示桥继承
    if [ "$sa_wl_ch" = 1 ] && alive $W/epd.pid && type display_start >/dev/null 2>&1; then
        t "settings: EPD_IMX_WAITLOCK -> ${EPD_IMX_WAITLOCK:-0}, restarting the display bridge"
        display_stop; display_start 3>&-; epd_send REDRAW
    fi
    { [ "$sa_pk_ch" = 1 ] || [ "$PAGE_KEYS_MAP" != "$pk_before" ] || [ "${PAGE_KEYS_SWAP:-0}" != "$pks_before" ]; } && type page_keys_apply >/dev/null 2>&1 && page_keys_apply
    # 面板里的“翻页键：对调”也管蓝牙翻页器（#371：Mini 没有蓝牙翻页器自己的方向开关，方向和 Kindle 原系统相反时没处改）。
    # 和存着的 BT_PT_SWAP 比（不和本 shell 的旧变量比）；bt_cmd swap 末尾同步跑一遍 status_write（十几次 lipc，老机型几秒），
    # 放后台，不堵命令监听（后面排着的设置要等它）
    if { [ "$sa_pk_ch" = 1 ] || [ "${PAGE_KEYS_SWAP:-0}" != "$pks_before" ]; } && [ "${PAGE_KEYS_SWAP:-0}" != "${BT_PT_SWAP:-0}" ] && type bt_cmd >/dev/null 2>&1; then
        ( bt_cmd swap "${PAGE_KEYS_SWAP:-0}" ) </dev/null >/dev/null 2>&1 3>&- &
    fi
    # 仅 DNS_MODE 改动时才进容器跑 ndc（避免每次改显示/手势都阻塞命令循环 1–3 秒）
    if [ "$sa_dns_ch" = 1 ] || [ "$DNS_MODE" != "$dns_before" ]; then dns_apply; fi
    # 新键（docs/host-settings.md）：立即生效的部分
    type wifi_ps_tick >/dev/null 2>&1 && [ ! -f $W/frozen ] && wifi_ps_tick
    # 12 / 24 小时制、时区：只在这次改了 TIME_12_24 / TZ_OVERRIDE 时做。以前每次 apply 都做：tz_sync_live 要进容器 getprop
    # （nsenter / chroot + 扫 tzdata，老机型几百毫秒），TIME_12_24=auto 时还要问一次 lipc，面板上每点一下都白等。
    # Kindle 那边改了时区由解冻（veradroid.sh）和开机完成（afterboot.sh）各同步一次
    if [ "$sa_tz_ch" = 1 ] && alive $W/pid; then
        type time_format_apply >/dev/null 2>&1 && time_format_apply
        type tz_sync_live >/dev/null 2>&1 && tz_sync_live      # 手动改了时区：马上告诉 Android
    fi
    [ "$APP_COMPILE" = off ] && rm -f $W/compile.queue
    [ "${BG_FREEZE:-0}" != 1 ] && type bg_thaw_all >/dev/null 2>&1 && bg_thaw_all
    t "settings applied: contrast=$KFB_CONTRAST dither=$KFB_DITHER flash=$KFB_FLASH invert=$KFB_INVERT lightf=${KFB_LIGHTF:-0} darken=${KFB_DARKEN:-0}"
    rotate_apply      # 旋转变了才有动作（cmd.sh）
}


# 可选 DNS：Android 的 netd 里把当前活跃网络（动态解析 netId，回退 100）的解析器换掉；不碰 Kindle 的 /etc/resolv.conf。
# auto = slirp 给的 10.168.77.3；其余是公共 DNS。兼容旧版方块设置写过的 ali / dnspod 别名。
dns_apply() {
    [ -f $W/frozen ] || [ -f $W/saver_frozen ] || [ -f $W/idlefz ] && return 0
    case "$DNS_MODE" in
        aliyun|ali)     d1=223.5.5.5; d2=223.6.6.6 ;;
        tencent|dnspod) d1=119.29.29.29; d2=182.254.116.116 ;;
        google)         d1=8.8.8.8; d2=8.8.4.4 ;;
        *)              d1=10.168.77.3; d2= ;;
    esac
    # hostnet（chroot，共用 Kindle 网络）没有 slirp，10.168.77.3 不存在：auto 时用写给系统的那份 DNS（Kindle 的在前 + ANDROID_DNS）
    case "$DNS_MODE" in
        aliyun|ali|tencent|dnspod|google) ;;
        *)
            if [ -s $X/hostnet ]; then
                # 最多给四个（netd 的上限）：只给前两个时 Kindle 自己的 DNS 会被挤掉（#245）
                d1=$(sed -n "s/^dns=//p" $X/hostnet | sed -n 1p); d2=$(sed -n "s/^dns=//p" $X/hostnet | sed -n '2,4p' | tr '\n' ' ')
                [ -n "$d1" ] || return 0
            fi ;;
    esac
    pid=$(cat $W/pid 2>/dev/null)   # 以前读 $X/pid（从来没人写），DNS 选择一直没生效
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null || return 0
    P=$pid
    nid=$(vd_timeout 15 $(vd_in) /system/bin/sh -c "
        export ANDROID_DATA=/data ANDROID_ROOT=/system PATH=/system/bin
        nid=\$(dumpsys connectivity 2>/dev/null | sed -n 's/.*Active default network: *\([0-9][0-9]*\).*/\1/p' | head -n 1)
        [ -n \"\$nid\" ] || nid=\$(dumpsys connectivity 2>/dev/null | sed -n '/NetworkAgentInfo.* - \([0-9][0-9]*\)/s/.* - \([0-9][0-9]*\).*/\1/p' | tail -n 1)
        if [ -z \"\$nid\" ] && [ -r /data/misc/net/rt_tables ]; then
            while read -r tn nm _; do
                case \"\$nm\" in eth0|wlan0)
                    case \"\$tn\" in *[!0-9]*|'') ;; *) [ \"\$tn\" -ge 1100 ] && { nid=\$((tn - 1000)); break; } ;; esac ;;
                esac
            done < /data/misc/net/rt_tables
        fi
        case \"\$nid\" in ''|*[!0-9]*) nid=100 ;; esac
        ndc resolver setnetdns \"\$nid\" '' $d1 $d2 >/dev/null 2>&1
        echo \"\$nid\"
    " 2>/dev/null | tr -d '\r\n')
    t "dns $DNS_MODE ($d1 $d2, netId=${nid:-100})"
}

# 触摸滚动的几条（显示桥 SCROLLDELAY / SCROLLSTYLE / SCROLLWFM 等，docs/legacy-perf.md）。appprof.sh 切换应用时也发
# （那份文件三个宿主相同：它看到 epd_scroll_lines 才发）。display/epd.c SCROLLWFM 只认 0/1，兼容旧设置里的 a2/du。
epd_scroll_lines() {
    case "${KFB_SCROLLWFM:-0}" in 1|a2) _sw=1 ;; *) _sw=0 ;; esac
    echo "SCROLLDELAY ${KFB_SCROLLDELAY:-500}"; echo "SCROLLSTYLE ${KFB_SCROLLSTYLE:-1}"; echo "SCROLLWFM $_sw"
    echo "MONO ${KFB_MONO:-0}"; echo "MAXDEFER ${KFB_MAXDEFER:-1200}"; echo "FLIPINPUT ${KFB_FLIPINPUT:-2000}"
    case "${KFB_PWRDOWN:-1000}" in off) echo "PWRDOWN -1" ;; ''|*[!0-9]*) ;; *) echo "PWRDOWN ${KFB_PWRDOWN:-1000}" ;; esac
}
# 多行一次写给显示桥（每行一条命令）；显示桥没在跑就什么都不做
epd_send_lines() {
    [ -n "$1" ] && [ -p $X/epd.fifo ] && alive $W/epd.pid || return 0
    vd_timeout 3 sh -c 'printf "%s\n" "$1" > "$2"' sh "$1" $X/epd.fifo
}
epd_send_scroll() {
    [ -p $X/epd.fifo ] && alive $W/epd.pid || return 0
    vd_timeout 3 sh -c 'printf "%s\n" "$1" > "$2"' sh "$(epd_scroll_lines)" $X/epd.fifo
}

# 每个手势的开关写给 veradroid-input（--gconf）：它在每次触摸开始时看文件有没有变，变了就重读，立即生效
gestures_write() {
    eb=${G_EDGE_BACK:-1}; [ "${KFB_EDGE_BACK:-1}" = 0 ] && eb=0   # 旧设置 KFB_EDGE_BACK=0 仍然有效
    gw_et=${G_EDGE_THIRDS:-1}
    gw_sa=0
    single_app_active && gw_sa=1
    if [ "$gw_sa" = 1 ]; then
        if [ ! -f "$SYS/settings.conf" ] || { ! grep -qs '^G_EDGE_BACK=' "$SYS/settings.conf" && ! grep -qs '^KFB_EDGE_BACK=' "$SYS/settings.conf"; }; then eb=0; fi
        if [ ! -f "$SYS/settings.conf" ] || ! grep -qs '^G_EDGE_THIRDS=' "$SYS/settings.conf"; then gw_et=0; fi
    fi
    if type _vd_uniq >/dev/null 2>&1; then _vd_uniq gw_u; else gw_u="$$"; fi
    gw_t="$W/gestures.tmp.$gw_u"
    { echo "G_EDGE_BACK=$eb"; echo "G_EDGE_PANEL=${G_EDGE_PANEL:-1}"; echo "G_TWO_TAP=${G_TWO_TAP:-0}"; echo "G_DIAG_SHOT=${G_DIAG_SHOT:-1}"; echo "G_TWO_LONG=${G_TWO_LONG:-0}"
      echo "G_TWO_BACK=${G_TWO_BACK:-0}"; echo "G_TWO_SLIDE=${G_TWO_SLIDE:-0}"; echo "G_EDGE_SENS=${G_EDGE_SENS:-2}"; echo "G_BACK_EXCLUDE=${G_BACK_EXCLUDE:-none}"
      echo "G_TAP=${G_TAP:-1}"; echo "G_TAP_KEY=${G_TAP_KEY:-voldown}"
      # 点屏幕两侧翻页（面板“更多设置”，TAPZONE*）：Mini 没人写 $X/fg（空 = 单应用在前台，veradroid-input 记作 "-"），所以名单里有 "-"
      gw_tz="-,com.tencent.weread.eink,com.tencent.weread"
      case "${TAPZONE:-0}" in 25) echo "G_TZ25_APPS=$gw_tz"; echo "G_TZ33_APPS=none"; echo "G_TZFULL_APPS=none" ;;
          33) echo "G_TZ25_APPS=none"; echo "G_TZ33_APPS=$gw_tz"; echo "G_TZFULL_APPS=none" ;;
          100) echo "G_TZ25_APPS=none"; echo "G_TZ33_APPS=none"; echo "G_TZFULL_APPS=$gw_tz" ;;
          *) echo "G_TZ25_APPS=none"; echo "G_TZ33_APPS=none"; echo "G_TZFULL_APPS=none" ;; esac
      if [ "${TAPZONE_SWAP:-0}" = 1 ]; then echo "G_TZ_SWAP_APPS=$gw_tz"; else echo "G_TZ_SWAP_APPS=none"; fi
      if [ "${TAPZONE_KEY:-1}" = 0 ]; then echo "G_TZ_VOL_APPS=none"; else echo "G_TZ_VOL_APPS=$gw_tz"; fi
      echo "G_EDGE_THIRDS=$gw_et"; echo "G_EB_L=${G_EB_L:-appopt}"; echo "G_EB_M=${G_EB_M:-home}"; echo "G_EB_R=${G_EB_R:-back}"
      echo "G_EB_HOLD=${G_EB_HOLD:-switch}"; echo "G_EB_HOLD_MS=${G_EB_HOLD_MS:-500}"
      cs=; for c in TL:tl TR:tr BL:bl BR:br; do
          ck=${c%%:*}
          eval "a=\${G_${ck}:-none}"
          if [ "$gw_sa" = 1 ] && [ "$ck" != BL ]; then
              if [ ! -f "$SYS/settings.conf" ] || ! grep -qs "^G_${ck}=" "$SYS/settings.conf"; then a=none; fi
          fi
          [ "$a" = none ] || cs="$cs${cs:+,}${c#*:}"
      done
      # 触摸加速和拖动信号（SCROLL 1 / 0 给显示桥的触摸滚动方式；KFB_SCROLLDELAY=0 时显示桥自己不理）
      _pp=${PASS_PX:-12}; [ "${FAST_DRAG:-1}" = 0 ] && _pp=0
      echo "BOOST_MS=${BOOST_MS:-150}"; echo "BOOST_KHZ=${BOOST_KHZ:-0}"; echo "SCROLL_PX=${SCROLL_PX:-20}"; echo "PASS_PX=$_pp"; echo "FAST_DRAG=${FAST_DRAG:-1}"
      echo "G_CORNERS=${cs:-none}"   # 只有配了动作的角才算手势，别的角的长按照样给 Android
      echo "G_HINT=$([ "${GESTURE_HINT:-all}" = off ] && echo 0 || echo 1)"
      # 实体翻页键（KO3 / KO2 / Voyage 等 PAGE_KEYS 机型）被 veradroid-input 独占（EVIOCGRAB）后再注入，Android 的 .kl 键位表管不到；
      # 输入程序每次按键都会 gconf_load 这份文件：不写 PT_MAP / PT_SWAP，设置里改方向 / 键值就要等重启（Wave 33，feedback #70 KO3）。主线三家族一直有这两行。
      echo "ROTATE=$(rot_deg)"; echo "AUTO_ROTATE=${KFB_AUTO_ROTATE:-1}"; echo "PT_MAP=${PAGE_KEYS_MAP:-volume}"; echo "PT_SWAP=${PAGE_KEYS_SWAP:-0}"; } > "$gw_t" \
        && mv -f "$gw_t" $W/gestures \
        || rm -f "$gw_t"
}

# 一次性迁移（fix/legacy-field-1126）：2026-11-23 起开箱引导的“小白模式”（UiMode.setExpert，834989c3）往 settings.conf 写了
# SAVER_EXIT_H=8（锁屏 8 小时后醒来直接退回 Kindle）。宿主默认一直是 0；引导写的这一行让隔夜醒来变成“退出 Android、重启 Kindle
# 界面一两分钟”，PW4 用户以为死机。引导现在不再写它；已经写进去的只认引导的痕迹才删：
# 引导一次发 KFB_SMOOTH / KFB_CONTRAST / KFB_LIGHTF / KFB_DARKEN / KFB_FLASH / （IDLE_FREEZE）/ SAVER_EXIT_H，settings_apply 按键表顺序
# 逐个删旧行、追加到文件末尾（真跑 834989c3 的 settings_apply 核对过），所以文件里是连着的 KFB_CONTRAST=1.3、KFB_FLASH=6、
# KFB_LIGHTF=0、KFB_DARKEN=0、KFB_SMOOTH=2、（引导还写了 IDLE_FREEZE=30 / 后来是 0，可能在这里）、SAVER_EXIT_H=8。不依赖 IDLE_FREEZE 迁移先跑。用户之后在 设置 → 省电 里自己选过这一项（任何值），这一行会被挪到末尾、不再紧跟在这一块后面——
# 不动；之后单独改过这五项显示设置中的任何一项也不动（宁可漏删）。只删 SAVER_EXIT_H=8 这一行，别的不碰。做过一次留标记。
settings_migrate_saverexit() {
    [ -n "$SYS" ] && [ -f "$SYS/settings.conf" ] && [ ! -f "$SYS/.migr-saverexit1126" ] || return 0
    sx_k=$(awk '{ l[NR] = $0 } END {
            for (i = 6; i <= NR; i++) {
                if (l[i] != "SAVER_EXIT_H=8") continue
                j = i - 1; if (l[j] == "IDLE_FREEZE=30" || l[j] == "IDLE_FREEZE=0") j--   # 引导写的 IDLE_FREEZE（30 或后来的 0）可能夹在中间
                if (j >= 5 && l[j] == "KFB_SMOOTH=2" && l[j-1] == "KFB_DARKEN=0" && l[j-2] == "KFB_LIGHTF=0" && l[j-3] == "KFB_FLASH=6" && l[j-4] == "KFB_CONTRAST=1.3") { print i; exit }
            } }' "$SYS/settings.conf" 2>/dev/null)
    if [ -n "$sx_k" ]; then
        sx_n=$(awk -v k="$sx_k" 'NR != k { n++ } END { print n + 0 }' "$SYS/settings.conf" 2>/dev/null)
        if awk -v k="$sx_k" 'NR != k' "$SYS/settings.conf" > "$SYS/settings.conf.msx" 2>/dev/null &&
            [ "$(wc -l < "$SYS/settings.conf.msx" 2>/dev/null | tr -d ' ')" = "$sx_n" ] &&
            mv -f "$SYS/settings.conf.msx" "$SYS/settings.conf"; then
            type t >/dev/null 2>&1 && t "settings: SAVER_EXIT_H=8 written by the setup wizard removed once (back to the default 0)"
        else
            rm -f "$SYS/settings.conf.msx"
            return 0
        fi
    fi
    : > "$SYS/.migr-saverexit1126" 2>/dev/null
    return 0
}
