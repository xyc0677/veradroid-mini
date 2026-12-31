# 全机型 × 固件 × 内核 binder 覆盖表

更新：2026-12-08（0.4.45 起随在线更新下发；5.12 以前的固件见提交 2d990f4）。VeraDroid Mini 和主线 legacy 系列共用这些模块。

## 怎么得来的

- **固件清单**：eink-emulator 读 FTVDB 的固件列表，10 个老机型（PW2、KT2、Voyage、PW3、KT3、Oasis 1、Oasis 2、PW4、KT4、Oasis 3）
  FTVDB 收录的全部 407 个正式固件（5.4 – 5.18）逐个从亚马逊下载，只取内核：`uname -r` / `uname -v`、内核配置（IKCONFIG）、导出符号的 CRC
  （build host `$WORK/binder-all/fwscan/`，扫描脚本 `fwkscan.py`）。
- **源码**：亚马逊 GPL 包 `Kindle_src_<固件>_<固件编号>.tar.gz`（`kindledownloads.s3.amazonaws.com`，编号 = 固件更新包编号），
  放在 build host `$WORK/tools/kindle-gpl/`（KT3）和 `…/kindle-gpl/legacy41/`（4.1.15 各版）。
- **真机证据**：`$CLOUD_DIR/diagnostics/` 771 份用户诊断里，按 `uname -v` 统计“kmod 已加载 binder”和“Android 开机完成”。
- **模拟器**（QEMU 带 `-action watchdog=debug`，否则 build host 忙时模拟看门狗会在装机途中复位 Kindle）：本次新建 KT3 5.16.2.1.1 / 5.14.1 / 5.12.1 / 5.9.7、PW4 5.12.4 / 5.13.3、Oasis 2 5.11.2 / 5.12.1 / 5.12.3 / 5.12.4 / 5.13.3 等机器，
  在原厂内核上 insmod + `bindertest`（协议版本 7、context manager、跨进程事务往返）+ rmmod；KT3 5.16.2.1.1 和 PW4 5.12.4 跑完整安装到 Android 开机。

## 各内核的情况

| 内核 | 机型 / 固件 | 自带 binder | 模块怎么配 |
|---|---|---|---|
| 3.0.35 | PW2、KT2（≤5.12.2.2）、Voyage（≤5.13.6）、PW3、Oasis 1（≤5.16.2.1.1） | 无 | 没有 MODVERSIONS，只认 vermagic。5.7 – 5.11 的配置与参考配置一致；5.6.x（无 DYNAMIC_DEBUG）和 PW2 5.4.x（无 PREEMPT）本次单独编了 `boot/kmod/3.0.35-lab126/{kv-565,pw2-5451}`。`binder.ko`（PW3 配置）/ `binder-compatbrk.ko`（开了 `COMPAT_BRK` 的内核：Voyage 全部、PW2 / KT2 / PW3 / Oasis 1 的 5.12.1 – 5.13.7），kmod.sh 按 `/proc/config.gz` 选。离线包里已有。 |
| 3.10.53 | **KT3 全部固件（5.8.2.1 – 5.16.2.1.1，44 个）** | 无（也没有 uinput / zram / 命名空间） | **本次新编** `boot/kmod/3.10.53-lab126/kt3-5162/{binder,uinput,zram}.ko`。43 个内核配置完全相同（5.8.2.1 只多 IPv6），无 MODVERSIONS。 |
| 4.1.15 | PW4、KT4、Oasis 2、Oasis 3 | 无（也没有 uinput；5.16 前没有 zram） | 开了 MODVERSIONS：每个导入符号的 CRC 都要和内核一致，按“配置 + 全部导出 CRC”分组，每组一套，`uname-v` 精确匹配。 |
| 4.9.77 / 5.10 / 5.15.41 / 6.6.77 | PW5、KT5、KT6、PW6、Colorsoft、Scribe 系列、PW7、KT7 | **有**（`ANDROID_BINDER_IPC=y`，binder / hwbinder / vndbinder 或 binderfs） | 不需要模块。PW5 的 29 个固件内核此前已逐个核对（`docs/k49-oldfw.md`）；诊断里 4.9 / 5.15 / 6.6 都有大量开机完成记录。 |

## 需要说明的几点

1. **KT3（#77、诊断 #780）**：亚马逊 `Kindle_src_5.16.2.1.1_4097490002`（linux-3.10.53）+ 设备 config 编；binder 设备名 vndbinder，
   `put_user/get_user` 改走 `copy_to/from_user`（亚马逊改了 `__put_user_N` 的调用约定）。用户 #77 设备上那份手放的 `kt3-5162` 模块
   BINDER_VERSION 一直返回 -22，正是这个原因。结构体偏移用 `fieldcmp.py` 对 21 个固件内核逐个核对，binder 用到的字段全部一致。
2. **4.1.15 的 5.12.2 – 5.12.4**：亚马逊这三个版本的 GPL 包里放的是同一份更旧的源码，编出来与内核差 1750 个 CRC（全在网络结构上）。
   binder 只因类型闭包被牵连到 3 个导入符号（`task_tgid_nr_ns`、`task_active_pid_ns`、`set_user_nice`）：先用 `fieldcmp.py` 核对 binder
   用到的 task_struct / files_struct / mm / vma 偏移全部一致，再只把这 3 个符号的 CRC 换成设备值（`modcrc.py set`，`docs/imx41.md` 第 3 节的办法）；
   uinput 不用改。这三套（`pw4-5124`、`oa2-5123`、`oa2-5124`）都在对应固件的模拟器上加载并通过 bindertest。
3. **Oasis 1** 的内核是 2G/2G 地址划分（`VMSPLIT_2G`），其余差别是驱动；binder 里的虚实地址换算走 p2v 运行时修补、用户空间边界走运行时
   addr_limit，不受影响。真机证据：5.16.2.1.1 上 24 份诊断全部加载成功、开机完成。
4. **模拟器跑不起来的老固件**：KT4 5.12 – 5.13 原厂内核开机 panic；Oasis 2 5.9.5 / 5.10.3、PW4 5.10.1.2 原厂系统开机后自己重启；
   KT3 5.8.2.1、Voyage / PW2 / KT2 的 5.6.x 和 5.4.x 固件包里没有 U-Boot，建不了机器。这些固件只能靠 CRC 全一致（4.1.15）或偏移核对（3.x）+ 真机验证。
5. **5.12 以前的 3.0.35**：5.6.x 和 PW2 5.4.x 的亚马逊源码包已下架（403），用 5.16.2.1.1 的 3.0.35 源码 + 设备配置编，`fieldcmp.py` 核对偏移一致。
   PW2 5.4.x 是 2014 年的固件，Mini 宿主脚本在那么老的系统上没有验证过，binder 有了不等于整个 Mini 能跑。
6. **固件下限**：5.10.1.x 及以前的固件带 BusyBox 1.17（shell 没有 `command`，`dd` 不认 `conv=`，`grep` 不认 `-E`），
   Mini 的安装器和启动脚本跑不起来（模拟器 KT3 5.9.7 实测在建系统盘时失败）。它们的 binder 模块都备好了，但安装器现在会在第一步
   提示“请先更新固件到 5.10.2 或更新”并退出、不改动设备。5.10.2 起是 BusyBox 1.28.3（与 5.12 – 5.16 相同）：
   Oasis 2 5.11.2 模拟器上 Mini 开机完成。
7. **模块放哪**：新套件和扩充了 `uname-v` 的套件都在 `boot/kmod/`，随 Mini 在线更新（boot.tgz）下发；`kmod.sh` 先找 `$VD/boot/kmod`，
   再找离线包的 `$VD/kmod`。主线 legacy 包（`veradroid-legacy-*`）要用时把 `boot/kmod/` 里的套件并进它的 `kmod/` 即可（布局相同）。

## 图例

- **已有**：现行离线包 `kmod/` 里本来就有的模块。
- **本次新编**：这次用亚马逊源码编的新套件。
- **本次追加**：模块文件不变，只把“配置和全部导出 CRC 与套件内核完全相同”的内核加进套件的 `uname-v`。
- 验证列：“模拟器：…”是本次在该固件原厂内核上实测；“真机：…”来自用户诊断；其余标“需真机验证”。

更新 2026-12-22：用 build host 上现存的 362 份老内核诊断补了真机证据。原来写“需真机验证”、“推断”或“—”的固件，有真机成功记录的已改成实证（原来的说明放在括号里）；原来已是“真机”的不动（诊断目录清理过，现在的份数会比当时少）。

## 覆盖表（407 个固件）

| 机型 | 固件 | 内核 | uname -v | binder 来源 | 验证 |
|---|---|---|---|---|---|
| PW2（6 代） | 5.12.2.2 | 3.0.35 | `#2 PREEMPT Fri Dec 3 04:41:57 UTC 2021` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 相同） | 真机：15 份诊断里模块已加载、14 份开机完成 |
| PW2（6 代） | 5.12.2.1.1 | 3.0.35 | `#2 PREEMPT Tue Mar 2 17:21:29 UTC 2021` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：1 份诊断里模块已加载、1 份开机完成 |
| PW2（6 代） | 5.12.2.1 | 3.0.35 | `#2 PREEMPT Wed Jan 13 15:02:49 UTC 2021` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.12.2 | 3.0.35 | `#2 PREEMPT Wed Sep 25 00:44:40 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：4 份诊断里模块已加载、3 份开机完成 |
| PW2（6 代） | 5.12.1 | 3.0.35 | `#2 PREEMPT Sat Jun 29 10:35:45 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.11.2 | 3.0.35 | `#2 PREEMPT Wed May 22 22:20:20 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：1 份诊断里模块已加载、1 份开机完成 |
| PW2（6 代） | 5.11.1.1 | 3.0.35 | `#2 PREEMPT Fri Mar 22 18:08:46 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.10.3 | 3.0.35 | `#2 PREEMPT Wed Feb 6 22:47:02 PST 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.10.2.1 | 3.0.35 | `#2 PREEMPT Thu Jan 17 01:45:37 PST 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.10.2 | 3.0.35 | `#2 PREEMPT Tue Dec 4 17:14:27 PST 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.10.1.1 | 3.0.35 | `#2 PREEMPT Fri Oct 12 06:16:25 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.9.7 | 3.0.35 | `#2 PREEMPT Tue Jul 24 06:43:56 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.9.6.1 | 3.0.35 | `#2 PREEMPT Thu Jun 7 13:29:36 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.9.6 | 3.0.35 | `#2 PREEMPT Thu May 24 09:17:54 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.9.5.1 | 3.0.35 | `#2 PREEMPT Thu Apr 19 09:48:57 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.9.5 | 3.0.35 | `#2 PREEMPT Sun Mar 25 16:36:27 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.9.4 | 3.0.35 | `#2 PREEMPT Wed Jan 24 12:54:43 PST 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.9.2.0.1 | 3.0.35 | `#2 PREEMPT Wed Nov 29 11:25:56 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.11 | 3.0.35 | `#2 PREEMPT Wed Oct 4 23:32:42 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.10 | 3.0.35 | `#2 PREEMPT Sun Jul 2 01:50:33 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.9.2 | 3.0.35 | `#2 PREEMPT Thu May 4 10:07:10 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.9 | 3.0.35 | `#2 PREEMPT Tue Mar 28 07:51:29 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.8 | 3.0.35 | `#2 PREEMPT Tue Feb 28 10:55:49 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.7.0.1 | 3.0.35 | `#2 PREEMPT Mon Jan 16 03:49:25 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.7 | 3.0.35 | `#2 PREEMPT Fri Nov 25 06:52:32 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.5.0.2 | 3.0.35 | `#2 PREEMPT Fri Nov 4 12:03:52 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.5.0.1 | 3.0.35 | `#2 PREEMPT Fri Oct 21 14:34:54 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.5 | 3.0.35 | `#2 PREEMPT Wed Aug 31 23:15:39 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.2.1 | 3.0.35 | `#1 PREEMPT Sun Aug 28 23:11:15 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.2 | 3.0.35 | `#1 PREEMPT Tue Jul 26 06:10:59 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.8.1 | 3.0.35 | `#1 PREEMPT Fri Jun 3 00:56:12 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.7.4 | 3.0.35 | `#1 PREEMPT Mon Apr 4 08:33:38 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.7.3 | 3.0.35 | `#1 PREEMPT Fri Feb 26 00:03:50 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.7.2.1 | 3.0.35 | `#1 PREEMPT Sun Feb 7 22:33:21 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.7.2 | 3.0.35 | `#1 PREEMPT Thu Jan 28 04:19:04 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW2（6 代） | 5.6.5 | 3.0.35 | `#1 PREEMPT Fri Jul 31 15:04:21 PDT 2015` | 本次新编：3.0.35/kv-565（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| PW2（6 代） | 5.4.5.1 | 3.0.35 | `#1 Tue Aug 5 05:01:21 PDT 2014` | 本次新编：3.0.35/pw2-5451（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| PW2（6 代） | 5.4.5 | 3.0.35 | `#1 Thu Jul 10 20:20:00 PDT 2014` | 本次新编：3.0.35/pw2-5451（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| PW2（6 代） | 5.4.3.2 | 3.0.35 | `#1 Wed Apr 23 01:26:01 PDT 2014` | 本次新编：3.0.35/pw2-5451（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| PW2（6 代） | 5.4.3.1 | 3.0.35 | `#1 Fri Apr 4 21:56:59 PDT 2014` | 本次新编：3.0.35/pw2-5451（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| PW2（6 代） | 5.4.3 | 3.0.35 | `#1 Thu Feb 27 16:02:19 PST 2014` | 本次新编：3.0.35/pw2-5451（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| PW2（6 代） | 5.4.2 | 3.0.35 | `#1 Mon Dec 30 11:12:29 PST 2013` | 本次新编：3.0.35/pw2-5451（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| KT2（入门款 7 代） | 5.12.2.2 | 3.0.35 | `#2 PREEMPT Fri Dec 3 04:41:57 UTC 2021` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 相同） | 真机：15 份诊断里模块已加载、14 份开机完成 |
| KT2（入门款 7 代） | 5.12.2.1.1 | 3.0.35 | `#2 PREEMPT Tue Mar 2 17:21:29 UTC 2021` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：1 份诊断里模块已加载、1 份开机完成 |
| KT2（入门款 7 代） | 5.12.2.1 | 3.0.35 | `#2 PREEMPT Wed Jan 13 15:02:49 UTC 2021` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.12.2 | 3.0.35 | `#2 PREEMPT Wed Sep 25 00:44:40 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：4 份诊断里模块已加载、3 份开机完成 |
| KT2（入门款 7 代） | 5.12.1 | 3.0.35 | `#2 PREEMPT Sat Jun 29 10:35:45 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.11.2 | 3.0.35 | `#2 PREEMPT Wed May 22 22:20:20 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：1 份诊断里模块已加载、1 份开机完成 |
| KT2（入门款 7 代） | 5.11.1.1 | 3.0.35 | `#2 PREEMPT Fri Mar 22 18:08:46 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.10.3 | 3.0.35 | `#2 PREEMPT Wed Feb 6 22:47:02 PST 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.10.2 | 3.0.35 | `#2 PREEMPT Tue Dec 4 17:14:27 PST 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.10.1.1 | 3.0.35 | `#2 PREEMPT Fri Oct 12 06:16:25 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.9.7 | 3.0.35 | `#2 PREEMPT Tue Jul 24 06:43:56 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.9.6.1 | 3.0.35 | `#2 PREEMPT Thu Jun 7 13:29:36 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.9.6 | 3.0.35 | `#2 PREEMPT Thu May 24 09:17:54 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.9.5.1 | 3.0.35 | `#2 PREEMPT Thu Apr 19 09:48:57 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.9.5 | 3.0.35 | `#2 PREEMPT Sun Mar 25 16:36:27 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.9.4 | 3.0.35 | `#3 PREEMPT Wed Jan 24 14:10:58 PST 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.9.2.0.1 | 3.0.35 | `#3 PREEMPT Wed Nov 29 12:31:59 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.11 | 3.0.35 | `#3 PREEMPT Thu Oct 5 00:22:32 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.10 | 3.0.35 | `#3 PREEMPT Sun Jul 2 02:36:34 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.9.2 | 3.0.35 | `#3 PREEMPT Thu May 4 11:17:33 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.9 | 3.0.35 | `#3 PREEMPT Tue Mar 28 08:58:28 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.8 | 3.0.35 | `#3 PREEMPT Tue Feb 28 12:02:16 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.7.0.1 | 3.0.35 | `#3 PREEMPT Mon Jan 16 04:39:05 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.7 | 3.0.35 | `#3 PREEMPT Fri Nov 25 07:45:13 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.5.0.2 | 3.0.35 | `#3 PREEMPT Fri Nov 4 12:52:26 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.5.0.1 | 3.0.35 | `#3 PREEMPT Fri Oct 21 15:26:38 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.5 | 3.0.35 | `#3 PREEMPT Thu Sep 1 00:08:34 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.2.1 | 3.0.35 | `#1 PREEMPT Sun Aug 28 23:11:15 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.2 | 3.0.35 | `#1 PREEMPT Tue Jul 26 06:10:59 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.8.1 | 3.0.35 | `#1 PREEMPT Fri Jun 3 00:56:12 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.7.4 | 3.0.35 | `#1 PREEMPT Mon Apr 4 08:33:38 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.7.3 | 3.0.35 | `#1 PREEMPT Fri Feb 26 00:03:50 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.7.2.1 | 3.0.35 | `#1 PREEMPT Sun Feb 7 22:33:21 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.7.2 | 3.0.35 | `#1 PREEMPT Thu Jan 28 04:19:04 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| KT2（入门款 7 代） | 5.6.5 | 3.0.35 | `#1 PREEMPT Fri Jul 31 15:04:21 PDT 2015` | 本次新编：3.0.35/kv-565（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| KT2（入门款 7 代） | 5.6.2.1 | 3.0.35 | `#1 PREEMPT Wed Apr 15 11:43:56 PDT 2015` | 本次新编：3.0.35/kv-565（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| KT2（入门款 7 代） | 5.6.1.0.6 | 3.0.35 | `#1 PREEMPT Tue Feb 17 15:18:09 PST 2015` | 本次新编：3.0.35/kv-565（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| KT2（入门款 7 代） | 5.6.1.0.2 | 3.0.35 | `#1 PREEMPT Wed Dec 10 13:49:16 PST 2014` | 本次新编：3.0.35/kv-565（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| KT2（入门款 7 代） | 5.6.1 | 3.0.35 | `#1 PREEMPT Sun Nov 2 01:45:40 PDT 2014` | 本次新编：3.0.35/kv-565（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| Voyage | 5.13.6 | 3.0.35 | `#2 PREEMPT Thu Apr 8 09:39:57 UTC 2021` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：51 份诊断里模块已加载、50 份开机完成 |
| Voyage | 5.13.5 | 3.0.35 | `#2 PREEMPT Wed Feb 17 16:32:48 UTC 2021` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.13.4 | 3.0.35 | `#2 PREEMPT Thu Nov 12 00:00:52 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：4 份诊断里模块已加载、4 份开机完成 |
| Voyage | 5.13.3 | 3.0.35 | `#2 PREEMPT Fri Sep 25 23:12:57 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：2 份诊断里模块已加载、2 份开机完成 |
| Voyage | 5.13.2 | 3.0.35 | `#2 PREEMPT Wed Aug 19 23:07:18 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机（截至 12-22）：1 份诊断（1 台设备）里模块已加载、1 份开机完成 |
| Voyage | 5.13.1 | 3.0.35 | `#2 PREEMPT Fri Jun 26 13:19:17 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.12.5 | 3.0.35 | `#2 PREEMPT Thu Mar 19 22:41:02 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.12.4 | 3.0.35 | `#2 PREEMPT Tue Feb 4 08:13:40 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.12.3 | 3.0.35 | `#2 PREEMPT Fri Nov 15 00:20:46 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.12.2 | 3.0.35 | `#2 PREEMPT Wed Sep 25 00:44:40 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：4 份诊断里模块已加载、3 份开机完成 |
| Voyage | 5.12.1 | 3.0.35 | `#2 PREEMPT Sat Jun 29 10:35:45 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.11.2 | 3.0.35 | `#2 PREEMPT Wed May 22 22:20:20 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：1 份诊断里模块已加载、1 份开机完成 |
| Voyage | 5.11.1.1 | 3.0.35 | `#2 PREEMPT Fri Mar 22 18:08:46 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.10.3 | 3.0.35 | `#2 PREEMPT Wed Feb 6 22:47:02 PST 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.10.2 | 3.0.35 | `#2 PREEMPT Tue Dec 4 17:14:27 PST 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.10.1.1 | 3.0.35 | `#2 PREEMPT Fri Oct 12 06:16:25 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.9.7 | 3.0.35 | `#2 PREEMPT Tue Jul 24 06:43:56 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.9.6.1 | 3.0.35 | `#2 PREEMPT Thu Jun 7 13:29:36 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.9.6 | 3.0.35 | `#2 PREEMPT Thu May 24 09:17:54 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.9.5.1 | 3.0.35 | `#2 PREEMPT Thu Apr 19 09:48:57 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.9.5 | 3.0.35 | `#2 PREEMPT Sun Mar 25 16:36:27 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.9.4 | 3.0.35 | `#3 PREEMPT Wed Jan 24 14:10:58 PST 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.9.2.0.1 | 3.0.35 | `#3 PREEMPT Wed Nov 29 12:31:59 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.11 | 3.0.35 | `#3 PREEMPT Thu Oct 5 00:22:32 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.10 | 3.0.35 | `#3 PREEMPT Sun Jul 2 02:36:34 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.9.2 | 3.0.35 | `#3 PREEMPT Thu May 4 11:17:33 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.9 | 3.0.35 | `#3 PREEMPT Tue Mar 28 08:58:28 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.8 | 3.0.35 | `#3 PREEMPT Tue Feb 28 12:02:16 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.7.0.1 | 3.0.35 | `#3 PREEMPT Mon Jan 16 04:39:05 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.7 | 3.0.35 | `#3 PREEMPT Fri Nov 25 07:45:13 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.5.0.2 | 3.0.35 | `#3 PREEMPT Fri Nov 4 12:52:26 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.5.0.1 | 3.0.35 | `#3 PREEMPT Fri Oct 21 15:26:38 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.5 | 3.0.35 | `#3 PREEMPT Thu Sep 1 00:08:34 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.2.1 | 3.0.35 | `#1 PREEMPT Sun Aug 28 23:11:15 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.2 | 3.0.35 | `#1 PREEMPT Tue Jul 26 06:10:59 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.8.1 | 3.0.35 | `#1 PREEMPT Fri Jun 3 00:56:12 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.7.4 | 3.0.35 | `#1 PREEMPT Mon Apr 4 08:33:38 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.7.3 | 3.0.35 | `#1 PREEMPT Fri Feb 26 00:03:50 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.7.2.1 | 3.0.35 | `#1 PREEMPT Sun Feb 7 22:33:21 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.7.2 | 3.0.35 | `#1 PREEMPT Thu Jan 28 04:19:04 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| Voyage | 5.6.5 | 3.0.35 | `#1 PREEMPT Fri Jul 31 15:04:21 PDT 2015` | 本次新编：3.0.35/kv-565（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| Voyage | 5.6.2.1 | 3.0.35 | `#1 PREEMPT Wed Apr 15 11:43:56 PDT 2015` | 本次新编：3.0.35/kv-565（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| Voyage | 5.6.1.0.1 | 3.0.35 | `#1 PREEMPT Wed Dec 10 13:44:25 PST 2014` | 本次新编：3.0.35/kv-565（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| Voyage | 5.6.1 | 3.0.35 | `#1 PREEMPT Sun Nov 2 01:45:40 PDT 2014` | 本次新编：3.0.35/kv-565（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| PW3（7 代） | 5.16.2.1.1 | 3.0.35 | `#8 PREEMPT Tue Aug 1 12:49:59 UTC 2023` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 相同） | 真机：53 份诊断里模块已加载、62 份开机完成 |
| PW3（7 代） | 5.16.2.1 | 3.0.35 | `#8 PREEMPT Sat Jun 10 02:35:08 UTC 2023` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 相同） | — |
| PW3（7 代） | 5.15.1.1 | 3.0.35 | `#2 PREEMPT Fri Feb 10 04:02:50 UTC 2023` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 相同） | — |
| PW3（7 代） | 5.15.1 | 3.0.35 | `#2 PREEMPT Wed Sep 21 17:12:47 UTC 2022` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 相同） | — |
| PW3（7 代） | 5.14.3.2 | 3.0.35 | `#2 PREEMPT Wed Jul 27 16:36:45 UTC 2022` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 相同） | — |
| PW3（7 代） | 5.14.3.0.1 | 3.0.35 | `#2 PREEMPT Wed May 4 18:14:12 UTC 2022` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 相同） | — |
| PW3（7 代） | 5.14.3 | 3.0.35 | `#2 PREEMPT Sat Apr 9 01:11:42 UTC 2022` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 相同） | — |
| PW3（7 代） | 5.14.2 | 3.0.35 | `#2 PREEMPT Tue Feb 1 01:29:54 UTC 2022` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 相同） | 真机：1 份诊断里模块已加载、1 份开机完成 |
| PW3（7 代） | 5.14.1 | 3.0.35 | `#2 PREEMPT Thu Sep 23 01:26:19 UTC 2021` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 相同） | — |
| PW3（7 代） | 5.13.7 | 3.0.35 | `#2 PREEMPT Sat Jul 31 01:22:30 UTC 2021` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.13.6 | 3.0.35 | `#2 PREEMPT Thu Apr 8 09:39:57 UTC 2021` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：51 份诊断里模块已加载、50 份开机完成 |
| PW3（7 代） | 5.13.5 | 3.0.35 | `#2 PREEMPT Wed Feb 17 16:32:48 UTC 2021` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.13.4 | 3.0.35 | `#2 PREEMPT Thu Nov 12 00:00:52 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：4 份诊断里模块已加载、4 份开机完成 |
| PW3（7 代） | 5.13.3 | 3.0.35 | `#2 PREEMPT Fri Sep 25 23:12:57 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：2 份诊断里模块已加载、2 份开机完成 |
| PW3（7 代） | 5.13.2 | 3.0.35 | `#2 PREEMPT Wed Aug 19 23:07:18 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机（截至 12-22）：1 份诊断（1 台设备）里模块已加载、1 份开机完成 |
| PW3（7 代） | 5.12.3 | 3.0.35 | `#2 PREEMPT Fri Nov 15 00:20:46 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.12.2 | 3.0.35 | `#2 PREEMPT Wed Sep 25 00:44:40 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：4 份诊断里模块已加载、3 份开机完成 |
| PW3（7 代） | 5.12.1 | 3.0.35 | `#2 PREEMPT Sat Jun 29 10:35:45 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.11.2 | 3.0.35 | `#2 PREEMPT Wed May 22 22:20:20 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | 真机：1 份诊断里模块已加载、1 份开机完成 |
| PW3（7 代） | 5.11.1.1 | 3.0.35 | `#2 PREEMPT Fri Mar 22 18:08:46 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.10.3 | 3.0.35 | `#2 PREEMPT Wed Feb 6 22:47:02 PST 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.10.2 | 3.0.35 | `#2 PREEMPT Tue Dec 4 17:14:27 PST 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.10.1.1 | 3.0.35 | `#2 PREEMPT Fri Oct 12 06:16:25 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.9.7 | 3.0.35 | `#2 PREEMPT Tue Jul 24 06:43:56 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.9.6.1 | 3.0.35 | `#2 PREEMPT Thu Jun 7 13:29:36 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.9.6 | 3.0.35 | `#2 PREEMPT Thu May 24 09:17:54 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.9.5.1 | 3.0.35 | `#2 PREEMPT Thu Apr 19 09:48:57 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.9.5 | 3.0.35 | `#2 PREEMPT Sun Mar 25 16:36:27 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.9.4 | 3.0.35 | `#3 PREEMPT Wed Jan 24 14:10:58 PST 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.9.2.0.1 | 3.0.35 | `#3 PREEMPT Wed Nov 29 12:31:59 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.9.2 | 3.0.35 | `#3 PREEMPT Tue Oct 24 13:22:56 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.8.10 | 3.0.35 | `#3 PREEMPT Sun Jul 2 02:36:34 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.8.9.2 | 3.0.35 | `#3 PREEMPT Thu May 4 11:17:33 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.8.9 | 3.0.35 | `#3 PREEMPT Tue Mar 28 08:58:28 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.8.8 | 3.0.35 | `#3 PREEMPT Tue Feb 28 12:02:16 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.8.7.0.1 | 3.0.35 | `#3 PREEMPT Mon Jan 16 04:39:05 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.8.7 | 3.0.35 | `#3 PREEMPT Fri Nov 25 07:45:13 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.8.5.0.2 | 3.0.35 | `#3 PREEMPT Fri Nov 4 12:52:26 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.8.5.0.1 | 3.0.35 | `#3 PREEMPT Fri Oct 21 15:26:38 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.8.5 | 3.0.35 | `#3 PREEMPT Thu Sep 1 00:08:34 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.7.4.1 | 3.0.35 | `#1 PREEMPT Sun Apr 17 11:46:34 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.7.4 | 3.0.35 | `#1 PREEMPT Mon Apr 4 08:33:38 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.7.3.1 | 3.0.35 | `#1 PREEMPT Fri Mar 11 10:10:57 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.7.3 | 3.0.35 | `#1 PREEMPT Fri Feb 26 00:03:50 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.7.2.1 | 3.0.35 | `#1 PREEMPT Sun Feb 7 22:33:21 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.7.2 | 3.0.35 | `#1 PREEMPT Thu Jan 28 04:19:04 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 相同） | — |
| PW3（7 代） | 5.6.5 | 3.0.35 | `#1 PREEMPT Fri Jul 31 15:04:21 PDT 2015` | 本次新编：3.0.35/kv-565（该固件配置单独编，偏移已核对） | 固件包无 U-Boot，模拟器建不了；需真机验证 |
| KT3（入门款 8 代） | 5.16.2.1.1 | 3.10.53 | `#8 PREEMPT Tue Aug 1 12:47:03 UTC 2023` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | 真机（截至 12-22）：7 份诊断（4 台设备）里模块已加载、7 份开机完成（原：模拟器：安装 + Android 开机完成 + 三模块） |
| KT3（入门款 8 代） | 5.16.2.1 | 3.10.53 | `#8 PREEMPT Sat Jun 10 02:31:33 UTC 2023` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.15.1.1 | 3.10.53 | `#2 PREEMPT Fri Feb 10 03:51:38 UTC 2023` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.15.1 | 3.10.53 | `#2 PREEMPT Wed Sep 21 17:13:50 UTC 2022` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.14.3.2 | 3.10.53 | `#2 PREEMPT Wed Jul 27 16:43:27 UTC 2022` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.14.3.0.1 | 3.10.53 | `#2 PREEMPT Wed May 4 18:41:35 UTC 2022` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.14.3 | 3.10.53 | `#2 PREEMPT Sat Apr 9 01:10:36 UTC 2022` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.14.2 | 3.10.53 | `#2 PREEMPT Tue Feb 1 01:28:30 UTC 2022` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.14.1 | 3.10.53 | `#2 PREEMPT Thu Sep 23 01:50:27 UTC 2021` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | 模拟器：insmod + bindertest + zram |
| KT3（入门款 8 代） | 5.13.7 | 3.10.53 | `#2 PREEMPT Sat Jul 31 01:12:03 UTC 2021` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.13.6 | 3.10.53 | `#2 PREEMPT Thu Apr 8 10:04:59 UTC 2021` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.13.5 | 3.10.53 | `#2 PREEMPT Wed Feb 17 16:43:49 UTC 2021` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.13.4 | 3.10.53 | `#2 PREEMPT Wed Nov 11 23:49:51 UTC 2020` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.13.3 | 3.10.53 | `#2 PREEMPT Fri Sep 25 23:10:22 UTC 2020` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.13.2 | 3.10.53 | `#2 PREEMPT Wed Aug 19 23:17:19 UTC 2020` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.13.1 | 3.10.53 | `#2 PREEMPT Fri Jun 26 13:17:00 UTC 2020` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.12.5 | 3.10.53 | `#2 PREEMPT Thu Mar 19 22:40:36 UTC 2020` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.12.4 | 3.10.53 | `#2 PREEMPT Tue Feb 4 08:24:45 UTC 2020` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.12.3 | 3.10.53 | `#2 PREEMPT Fri Nov 15 00:14:29 UTC 2019` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.12.2 | 3.10.53 | `#2 PREEMPT Wed Sep 25 00:45:08 UTC 2019` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | 真机（截至 12-22）：1 份诊断（1 台设备）里模块已加载、1 份开机完成（原：config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证） |
| KT3（入门款 8 代） | 5.12.1 | 3.10.53 | `#2 PREEMPT Sat Jun 29 10:31:01 UTC 2019` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | 模拟器：insmod + bindertest + zram |
| KT3（入门款 8 代） | 5.11.2 | 3.10.53 | `#2 PREEMPT Wed May 22 22:15:07 UTC 2019` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.11.1.1 | 3.10.53 | `#2 PREEMPT Fri Mar 22 18:01:36 UTC 2019` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.10.3 | 3.10.53 | `#2 PREEMPT Wed Feb 6 15:48:38 PST 2019` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.10.2 | 3.10.53 | `#2 PREEMPT Tue Dec 4 15:30:51 PST 2018` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.10.1.1 | 3.10.53 | `#2 PREEMPT Fri Oct 12 06:22:23 PDT 2018` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.9.7 | 3.10.53 | `#2 PREEMPT Tue Jul 24 06:48:09 PDT 2018` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | 模拟器：insmod + bindertest + zram |
| KT3（入门款 8 代） | 5.9.6.1 | 3.10.53 | `#2 PREEMPT Thu Jun 7 13:12:41 PDT 2018` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.9.6 | 3.10.53 | `#2 PREEMPT Thu May 24 09:15:20 PDT 2018` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.9.5.1 | 3.10.53 | `#2 PREEMPT Thu Apr 19 09:49:43 PDT 2018` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.9.5 | 3.10.53 | `#2 PREEMPT Sun Mar 25 16:34:54 PDT 2018` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.9.4 | 3.10.53 | `#2 PREEMPT Wed Jan 24 12:47:05 PST 2018` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.9.2.0.1 | 3.10.53 | `#2 PREEMPT Wed Nov 29 11:28:27 PST 2017` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.8.11 | 3.10.53 | `#2 PREEMPT Wed Oct 4 23:33:45 PDT 2017` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.8.10 | 3.10.53 | `#2 PREEMPT Sun Jul 2 01:50:09 PDT 2017` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.8.9.2 | 3.10.53 | `#2 PREEMPT Thu May 4 10:09:07 PDT 2017` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.8.9 | 3.10.53 | `#2 PREEMPT Tue Mar 28 07:51:28 PDT 2017` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.8.8 | 3.10.53 | `#2 PREEMPT Tue Feb 28 11:06:51 PST 2017` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.8.7.0.1 | 3.10.53 | `#2 PREEMPT Mon Jan 16 03:51:14 PST 2017` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.8.7 | 3.10.53 | `#2 PREEMPT Fri Nov 25 06:54:41 PST 2016` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.8.5.0.2 | 3.10.53 | `#2 PREEMPT Fri Nov 4 12:09:55 PDT 2016` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.8.5.0.1 | 3.10.53 | `#2 PREEMPT Fri Oct 21 14:37:45 PDT 2016` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.8.5 | 3.10.53 | `#2 PREEMPT Wed Aug 31 16:03:38 PDT 2016` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| KT3（入门款 8 代） | 5.8.2.1 | 3.10.53 | `#1 PREEMPT Sun Aug 28 23:13:16 PDT 2016` | 本次新编：boot/kmod/3.10.53-lab126/kt3-5162（亚马逊 5.16.2.1.1 源码，config 全同） | config（5.8.2.1 只多 IPv6）+ 偏移与已验证固件一致；同一套模块已在模拟器（KT3 5.16.2.1.1、KT3 5.14.1）验证；本固件需真机验证 |
| Oasis 1 | 5.16.2.1.1 | 3.0.35 | `#6 PREEMPT Tue Aug 1 12:57:50 UTC 2023` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 仅驱动 / VMSPLIT_2G 不同，见说明） | 真机：24 份诊断里模块已加载、24 份开机完成 |
| Oasis 1 | 5.16.2.1 | 3.0.35 | `#7 PREEMPT Sat Jun 10 02:34:02 UTC 2023` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.15.1.1 | 3.0.35 | `#2 PREEMPT Fri Feb 10 03:55:42 UTC 2023` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.15.1 | 3.0.35 | `#2 PREEMPT Wed Sep 21 17:08:02 UTC 2022` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.14.3.2 | 3.0.35 | `#2 PREEMPT Wed Jul 27 16:24:27 UTC 2022` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.14.3.0.1 | 3.0.35 | `#2 PREEMPT Wed May 4 18:09:21 UTC 2022` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.14.3 | 3.0.35 | `#2 PREEMPT Sat Apr 9 01:10:50 UTC 2022` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.14.2 | 3.0.35 | `#2 PREEMPT Tue Feb 1 01:27:09 UTC 2022` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.14.1 | 3.0.35 | `#2 PREEMPT Thu Sep 23 01:25:26 UTC 2021` | 已有：3.0.35 binder.ko（配置与 PW3 5.16.2.1.1 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.13.7 | 3.0.35 | `#2 PREEMPT Sat Jul 31 01:22:55 UTC 2021` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.13.6 | 3.0.35 | `#2 PREEMPT Thu Apr 8 09:40:48 UTC 2021` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.13.5 | 3.0.35 | `#2 PREEMPT Wed Feb 17 16:35:17 UTC 2021` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.13.4 | 3.0.35 | `#2 PREEMPT Wed Nov 11 23:51:39 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.13.3 | 3.0.35 | `#2 PREEMPT Fri Sep 25 23:13:37 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.13.2 | 3.0.35 | `#2 PREEMPT Wed Aug 19 23:11:20 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.13.1 | 3.0.35 | `#2 PREEMPT Fri Jun 26 13:19:17 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.12.5 | 3.0.35 | `#2 PREEMPT Thu Mar 19 22:48:49 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.12.4 | 3.0.35 | `#2 PREEMPT Tue Feb 4 08:00:19 UTC 2020` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.12.3 | 3.0.35 | `#2 PREEMPT Fri Nov 15 00:14:44 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.12.2 | 3.0.35 | `#2 PREEMPT Wed Sep 25 00:54:19 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.12.1 | 3.0.35 | `#2 PREEMPT Sat Jun 29 10:35:24 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.11.2 | 3.0.35 | `#2 PREEMPT Wed May 22 22:20:26 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.11.1.1 | 3.0.35 | `#2 PREEMPT Fri Mar 22 17:59:47 UTC 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.10.3 | 3.0.35 | `#2 PREEMPT Wed Feb 6 15:58:23 PST 2019` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.10.2 | 3.0.35 | `#2 PREEMPT Tue Dec 4 15:45:24 PST 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.9.7 | 3.0.35 | `#2 PREEMPT Tue Jul 24 06:45:16 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.9.6.1 | 3.0.35 | `#2 PREEMPT Thu Jun 7 13:11:16 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.9.6 | 3.0.35 | `#2 PREEMPT Thu May 24 09:15:57 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.9.5.1 | 3.0.35 | `#2 PREEMPT Thu Apr 19 09:46:59 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.9.5 | 3.0.35 | `#2 PREEMPT Sun Mar 25 16:33:41 PDT 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.9.4 | 3.0.35 | `#2 PREEMPT Wed Jan 24 12:52:49 PST 2018` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.8.10 | 3.0.35 | `#2 PREEMPT Sun Jul 2 01:49:49 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.8.9.2 | 3.0.35 | `#2 PREEMPT Thu May 4 10:12:29 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.8.9 | 3.0.35 | `#2 PREEMPT Tue Mar 28 07:56:17 PDT 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.8.8 | 3.0.35 | `#2 PREEMPT Tue Feb 28 10:57:34 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.8.7.0.1 | 3.0.35 | `#2 PREEMPT Mon Jan 16 03:59:15 PST 2017` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.8.7 | 3.0.35 | `#2 PREEMPT Fri Nov 25 06:52:46 PST 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.8.5.0.2 | 3.0.35 | `#2 PREEMPT Fri Nov 4 12:03:24 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.8.5.0.1 | 3.0.35 | `#2 PREEMPT Fri Oct 21 14:37:33 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.8.5 | 3.0.35 | `#2 PREEMPT Wed Aug 31 21:13:34 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.8.2 | 3.0.35 | `#1 PREEMPT Tue Jul 26 03:20:50 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.8.1.0.1 | 3.0.35 | `#1 PREEMPT Tue Jun 21 23:57:54 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.8.1 | 3.0.35 | `#1 PREEMPT Fri Jun 3 00:58:13 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 1 | 5.7.4 | 3.0.35 | `#1 PREEMPT Mon Apr 4 08:37:23 PDT 2016` | 已有：3.0.35 binder-compatbrk.ko（COMPAT_BRK，配置与 Voyage 5.13.6 仅驱动 / VMSPLIT_2G 不同，见说明） | — |
| Oasis 2 | 5.16.2.1.1 | 4.1.15 | `#1 SMP PREEMPT Tue Aug 1 11:50:12 UTC 2023` | 已有：4.1.15/oa2-5162 | 真机：25 份诊断里模块已加载、25 份开机完成 |
| Oasis 2 | 5.16.2.1 | 4.1.15 | `#1 SMP PREEMPT Sat Jun 10 01:56:56 UTC 2023` | 已有：4.1.15/ko3-5161001 | — |
| Oasis 2 | 5.15.1.1 | 4.1.15 | `#1 SMP PREEMPT Fri Feb 10 03:42:48 UTC 2023` | 已有：4.1.15/ko3-5151 | 真机（截至 12-22）：1 份诊断（1 台设备）里模块已加载、1 份开机完成 |
| Oasis 2 | 5.15.1 | 4.1.15 | `#1 SMP PREEMPT Wed Sep 21 16:53:02 UTC 2022` | 已有：4.1.15/ko3-5151 | 真机：1 份诊断里模块已加载、1 份开机完成 |
| Oasis 2 | 5.14.3.2 | 4.1.15 | `#1 SMP PREEMPT Wed Jul 27 16:18:57 UTC 2022` | 已有：4.1.15/ko3-5151 | — |
| Oasis 2 | 5.14.3.0.1 | 4.1.15 | `#1 SMP PREEMPT Wed May 4 17:57:25 UTC 2022` | 已有：4.1.15/ko3-5151 | 真机：1 份诊断里模块已加载、1 份开机完成 |
| Oasis 2 | 5.14.3 | 4.1.15 | `#1 SMP PREEMPT Sat Apr 9 01:19:24 UTC 2022` | 已有：4.1.15/ko3-5151 | — |
| Oasis 2 | 5.14.2 | 4.1.15 | `#1 SMP PREEMPT Tue Feb 1 01:31:42 UTC 2022` | 已有：4.1.15/ko3-5151 | 真机：4 份诊断里模块已加载、4 份开机完成 |
| Oasis 2 | 5.14.1 | 4.1.15 | `#1 SMP PREEMPT Thu Sep 23 01:14:43 UTC 2021` | 已有：4.1.15/ko3-5151 | — |
| Oasis 2 | 5.13.7 | 4.1.15 | `#1 SMP PREEMPT Sat Jul 31 01:05:46 UTC 2021` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.13.6 | 4.1.15 | `#1 SMP PREEMPT Thu Apr 8 09:27:28 UTC 2021` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.13.5 | 4.1.15 | `#1 SMP PREEMPT Wed Feb 17 16:21:53 UTC 2021` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.13.4 | 4.1.15 | `#1 SMP PREEMPT Wed Nov 11 23:36:17 UTC 2020` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.13.3 | 4.1.15 | `#1 SMP PREEMPT Fri Sep 25 23:01:49 UTC 2020` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 模拟器：insmod + bindertest |
| Oasis 2 | 5.13.2 | 4.1.15 | `#1 SMP PREEMPT Wed Aug 19 22:56:31 UTC 2020` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.13.1 | 4.1.15 | `#1 SMP PREEMPT Fri Jun 26 13:26:49 UTC 2020` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.12.5 | 4.1.15 | `#1 SMP PREEMPT Fri Mar 20 08:01:56 UTC 2020` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.12.4 | 4.1.15 | `#1 SMP PREEMPT Tue Feb 4 08:37:16 UTC 2020` | 本次新编：4.1.15/oa2-5124（CRC 修正：binder 3 个导入符号，偏移已核对） | 模拟器：insmod + bindertest |
| Oasis 2 | 5.12.3 | 4.1.15 | `#1 SMP PREEMPT Fri Nov 15 00:04:28 UTC 2019` | 本次新编：4.1.15/oa2-5123（CRC 修正：binder 3 个导入符号，偏移已核对） | 模拟器：insmod + bindertest |
| Oasis 2 | 5.12.2 | 4.1.15 | `#1 SMP PREEMPT Wed Sep 25 00:36:15 UTC 2019` | 本次新编：4.1.15/oa2-5123（CRC 修正：binder 3 个导入符号，偏移已核对） | 同一套模块已在模拟器（Oasis 2 5.12.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.12.1 | 4.1.15 | `#1 SMP PREEMPT Sat Jun 29 10:24:31 UTC 2019` | 本次新编：4.1.15/oa2-5121（亚马逊源码，全部 CRC 与设备一致） | 模拟器：insmod + bindertest |
| Oasis 2 | 5.11.2 | 4.1.15 | `#1 SMP PREEMPT Wed May 22 22:08:24 UTC 2019` | 本次新编：4.1.15/oa2-5112（亚马逊源码，全部 CRC 与设备一致） | 模拟器：insmod + bindertest |
| Oasis 2 | 5.11.1.1 | 4.1.15 | `#1 SMP PREEMPT Fri Mar 22 17:54:32 UTC 2019` | 本次新编：4.1.15/oa2-5112（亚马逊源码，全部 CRC 与设备一致） | 同一套模块已在模拟器（Oasis 2 5.11.2）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.10.3 | 4.1.15 | `#1 SMP PREEMPT Wed Feb 6 22:46:13 PST 2019` | 本次新编：4.1.15/oa2-5102（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.10.2 | 4.1.15 | `#1 SMP PREEMPT Tue Dec 4 15:30:48 PST 2018` | 本次新编：4.1.15/oa2-5102（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.10.1.1 | 4.1.15 | `#1 SMP PREEMPT Fri Oct 12 08:30:52 PDT 2018` | 本次新编：4.1.15/oa2-51011（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.9.7 | 4.1.15 | `#1 SMP PREEMPT Tue Jul 24 06:38:56 PDT 2018` | 本次新编：4.1.15/oa2-51011（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.9.6.1 | 4.1.15 | `#1 SMP PREEMPT Thu Jun 7 13:09:28 PDT 2018` | 本次新编：4.1.15/oa2-51011（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.9.6 | 4.1.15 | `#1 SMP PREEMPT Thu May 24 09:15:31 PDT 2018` | 本次新编：4.1.15/oa2-51011（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.9.5.2 | 4.1.15 | `#1 SMP PREEMPT Thu Apr 19 11:31:40 PDT 2018` | 本次新编：4.1.15/oa2-51011（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.9.5 | 4.1.15 | `#1 SMP PREEMPT Sun Mar 25 18:24:33 PDT 2018` | 本次新编：4.1.15/oa2-595（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.9.4 | 4.1.15 | `#1 SMP PREEMPT Wed Jan 24 12:51:43 PST 2018` | 本次新编：4.1.15/oa2-595（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.9.2.0.1 | 4.1.15 | `#1 SMP PREEMPT Tue Dec 5 16:19:50 PST 2017` | 本次新编：4.1.15/oa2-595（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| Oasis 2 | 5.9.2 | 4.1.15 | `#1 SMP PREEMPT Tue Oct 24 12:16:55 PDT 2017` | 本次新编：4.1.15/oa2-595（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.18.1.1.1 | 4.1.15 | `#1 SMP PREEMPT Thu May 21 05:14:34 UTC 2026` | 已有：4.1.15/pw4-5181 | 真机：53 份诊断里模块已加载、60 份开机完成 |
| PW4（10 代） | 5.18.1 | 4.1.15 | `#1 SMP PREEMPT Fri Mar 14 08:45:24 UTC 2025` | 本次追加：4.1.15/pw4-5181（config 和全部导出 CRC 与套件内核相同） | 真机：1 份诊断里模块已加载、1 份开机完成 |
| PW4（10 代） | 5.17.1.0.3 | 4.1.15 | `#1 SMP PREEMPT Thu Nov 28 11:38:31 UTC 2024` | 已有：4.1.15/pw4-5171003 | 真机：8 份诊断里模块已加载、10 份开机完成 |
| PW4（10 代） | 5.17.1 | 4.1.15 | `#1 SMP PREEMPT Sun Oct 6 01:20:36 UTC 2024` | 已有：4.1.15/pw4-5171003 | 真机（截至 12-22）：3 份诊断（1 台设备）里模块已加载、3 份开机完成 |
| PW4（10 代） | 5.16.21 | 4.1.15 | `#1 SMP PREEMPT Mon Aug 19 05:23:06 UTC 2024` | 已有：4.1.15/pw4-5171003 | 真机（截至 12-22）：1 份诊断（1 台设备）里模块已加载、1 份开机完成 |
| PW4（10 代） | 5.16.10.0.1 | 4.1.15 | `#1 SMP PREEMPT Thu Jul 18 04:03:56 UTC 2024` | 已有：4.1.15/pw4-5161001 | — |
| PW4（10 代） | 5.16.9 | 4.1.15 | `#1 SMP PREEMPT Fri May 31 08:28:03 UTC 2024` | 已有：4.1.15/pw4-5161001 | — |
| PW4（10 代） | 5.16.8 | 4.1.15 | `#1 SMP PREEMPT Wed Mar 20 09:52:38 UTC 2024` | 已有：4.1.15/pw4-5161001 | — |
| PW4（10 代） | 5.16.7 | 4.1.15 | `#1 SMP PREEMPT Sat Feb 10 01:27:01 UTC 2024` | 已有：4.1.15/pw4-5161001 | — |
| PW4（10 代） | 5.16.6 | 4.1.15 | `#1 SMP PREEMPT Wed Dec 20 01:34:18 UTC 2023` | 已有：4.1.15/pw4-5161001 | 真机：1 份诊断里模块已加载、1 份开机完成 |
| PW4（10 代） | 5.16.5 | 4.1.15 | `#1 SMP PREEMPT Wed Nov 1 10:04:01 UTC 2023` | 已有：4.1.15/pw4-5161001 | — |
| PW4（10 代） | 5.16.4 | 4.1.15 | `#1 SMP PREEMPT Fri Oct 6 10:08:05 UTC 2023` | 已有：4.1.15/pw4-5161001 | 真机（截至 12-22）：1 份诊断（1 台设备）里模块已加载、1 份开机完成 |
| PW4（10 代） | 5.16.3.1 | 4.1.15 | `#2 SMP PREEMPT Fri Sep 29 05:35:53 UTC 2023` | 已有：4.1.15/pw4-5161001 | — |
| PW4（10 代） | 5.16.3 | 4.1.15 | `#1 SMP PREEMPT Wed Aug 23 04:14:03 UTC 2023` | 已有：4.1.15/pw4-5161001 | — |
| PW4（10 代） | 5.16.2.1.1 | 4.1.15 | `#2 SMP PREEMPT Tue Aug 1 12:31:36 UTC 2023` | 已有：4.1.15/pw4-5161001 | 真机：16 份诊断里模块已加载、17 份开机完成 |
| PW4（10 代） | 5.16.2.1 | 4.1.15 | `#1 SMP PREEMPT Sat Jun 10 02:05:10 UTC 2023` | 已有：4.1.15/pw4-5161001 | 真机：3 份诊断里模块已加载、3 份开机完成 |
| PW4（10 代） | 5.15.1.1 | 4.1.15 | `#1 SMP PREEMPT Fri Feb 10 03:39:26 UTC 2023` | 已有：4.1.15/pw4-5151 | 真机：3 份诊断里模块已加载、3 份开机完成 |
| PW4（10 代） | 5.15.1 | 4.1.15 | `#1 SMP PREEMPT Wed Sep 21 17:03:05 UTC 2022` | 已有：4.1.15/pw4-5151 | — |
| PW4（10 代） | 5.14.3.2 | 4.1.15 | `#1 SMP PREEMPT Wed Jul 27 16:24:15 UTC 2022` | 已有：4.1.15/pw4-5151 | — |
| PW4（10 代） | 5.14.3.0.1 | 4.1.15 | `#1 SMP PREEMPT Wed May 4 18:23:15 UTC 2022` | 已有：4.1.15/pw4-5151 | — |
| PW4（10 代） | 5.14.3 | 4.1.15 | `#1 SMP PREEMPT Sat Apr 9 01:07:20 UTC 2022` | 已有：4.1.15/pw4-5151 | — |
| PW4（10 代） | 5.14.2 | 4.1.15 | `#1 SMP PREEMPT Tue Feb 1 01:27:23 UTC 2022` | 已有：4.1.15/pw4-5151 | — |
| PW4（10 代） | 5.14.1 | 4.1.15 | `#1 SMP PREEMPT Thu Sep 23 01:13:49 UTC 2021` | 已有：4.1.15/pw4-5151 | 真机：1 份诊断里模块已加载、1 份开机完成 |
| PW4（10 代） | 5.13.7 | 4.1.15 | `#1 SMP PREEMPT Sat Jul 31 01:05:30 UTC 2021` | 本次追加：4.1.15/pw4-5151（config 和全部导出 CRC 与套件内核相同） | 需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.13.6 | 4.1.15 | `#1 SMP PREEMPT Thu Apr 8 09:28:53 UTC 2021` | 本次追加：4.1.15/pw4-5151（config 和全部导出 CRC 与套件内核相同） | 需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.13.5 | 4.1.15 | `#1 SMP PREEMPT Wed Feb 17 16:29:21 UTC 2021` | 本次新编：4.1.15/pw4-5135（亚马逊源码，全部 CRC 与设备一致） | 同一套模块已在模拟器（PW4 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.13.4 | 4.1.15 | `#1 SMP PREEMPT Wed Nov 11 23:40:16 UTC 2020` | 本次新编：4.1.15/pw4-5135（亚马逊源码，全部 CRC 与设备一致） | 同一套模块已在模拟器（PW4 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.13.3 | 4.1.15 | `#1 SMP PREEMPT Fri Sep 25 22:58:45 UTC 2020` | 本次新编：4.1.15/pw4-5135（亚马逊源码，全部 CRC 与设备一致） | 模拟器：insmod + bindertest |
| PW4（10 代） | 5.13.2 | 4.1.15 | `#1 SMP PREEMPT Wed Aug 19 22:53:46 UTC 2020` | 本次新编：4.1.15/pw4-5135（亚马逊源码，全部 CRC 与设备一致） | 同一套模块已在模拟器（PW4 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.13.1 | 4.1.15 | `#1 SMP PREEMPT Fri Jun 26 13:27:46 UTC 2020` | 本次新编：4.1.15/pw4-5135（亚马逊源码，全部 CRC 与设备一致） | 同一套模块已在模拟器（PW4 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.12.5 | 4.1.15 | `#1 SMP PREEMPT Thu Mar 19 22:35:13 UTC 2020` | 本次新编：4.1.15/pw4-5135（亚马逊源码，全部 CRC 与设备一致） | 同一套模块已在模拟器（PW4 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.12.4 | 4.1.15 | `#1 SMP PREEMPT Tue Feb 4 08:35:11 UTC 2020` | 本次新编：4.1.15/pw4-5124（CRC 修正：binder 3 个导入符号，偏移已核对） | 模拟器：insmod + bindertest；安装 + Android 开机完成 |
| PW4（10 代） | 5.12.3 | 4.1.15 | `#1 SMP PREEMPT Fri Nov 15 00:05:58 UTC 2019` | 本次新编：4.1.15/pw4-5124（CRC 修正：binder 3 个导入符号，偏移已核对） | 同一套模块已在模拟器（PW4 5.12.4）验证；本固件需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.12.2 | 4.1.15 | `#1 SMP PREEMPT Wed Sep 25 00:39:34 UTC 2019` | 本次新编：4.1.15/pw4-5124（CRC 修正：binder 3 个导入符号，偏移已核对） | 同一套模块已在模拟器（PW4 5.12.4）验证；本固件需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.12.1 | 4.1.15 | `#1 SMP PREEMPT Sat Jun 29 10:22:36 UTC 2019` | 本次新编：4.1.15/pw4-5121（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.11.2 | 4.1.15 | `#1 SMP PREEMPT Wed May 22 22:08:03 UTC 2019` | 本次新编：4.1.15/pw4-5121（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.11.1 | 4.1.15 | `#1 SMP PREEMPT Wed Mar 20 01:53:16 UTC 2019` | 本次新编：4.1.15/pw4-5121（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| PW4（10 代） | 5.10.3 | 4.1.15 | `#1 SMP PREEMPT Wed Feb 6 22:53:11 PST 2019` | 本次新编：4.1.15/pw4-5121（亚马逊源码，全部 CRC 与设备一致） | 真机（截至 12-22）：1 份诊断（1 台设备）里模块已加载、1 份开机完成（原：需真机验证（CRC 已逐个核对）） |
| PW4（10 代） | 5.10.2 | 4.1.15 | `#1 SMP PREEMPT Tue Dec 4 15:27:56 PST 2018` | 本次新编：4.1.15/pw4-5121（亚马逊源码，全部 CRC 与设备一致） | 真机（截至 12-22）：19 份诊断（1 台设备）里模块已加载、19 份开机完成（原：需真机验证（CRC 已逐个核对）） |
| PW4（10 代） | 5.10.1.2 | 4.1.15 | `#1 SMP PREEMPT Tue Oct 16 15:54:38 PDT 2018` | 本次新编：4.1.15/pw4-51012（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.18.1.1.1 | 4.1.15 | `#1 SMP PREEMPT Thu May 21 05:15:30 UTC 2026` | 已有：4.1.15/kt4-5181 | 真机：20 份诊断里模块已加载、20 份开机完成 |
| KT4（入门款 2019） | 5.18.1 | 4.1.15 | `#1 SMP PREEMPT Fri Mar 14 08:41:04 UTC 2025` | 本次追加：4.1.15/kt4-5181（config 和全部导出 CRC 与套件内核相同） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.17.1.0.3 | 4.1.15 | `#1 SMP PREEMPT Thu Nov 28 11:37:06 UTC 2024` | 已有：4.1.15/kt4-5171003 | — |
| KT4（入门款 2019） | 5.17.1 | 4.1.15 | `#1 SMP PREEMPT Sun Oct 6 01:20:33 UTC 2024` | 已有：4.1.15/kt4-5171003 | — |
| KT4（入门款 2019） | 5.16.21 | 4.1.15 | `#1 SMP PREEMPT Mon Aug 19 05:28:51 UTC 2024` | 已有：4.1.15/kt4-5171003 | — |
| KT4（入门款 2019） | 5.16.10.0.1 | 4.1.15 | `#1 SMP PREEMPT Thu Jul 18 04:04:56 UTC 2024` | 已有：4.1.15/kt4-5161001 | — |
| KT4（入门款 2019） | 5.16.9 | 4.1.15 | `#1 SMP PREEMPT Fri May 31 08:26:15 UTC 2024` | 已有：4.1.15/kt4-5161001 | — |
| KT4（入门款 2019） | 5.16.8 | 4.1.15 | `#1 SMP PREEMPT Wed Mar 20 09:49:09 UTC 2024` | 已有：4.1.15/kt4-5161001 | — |
| KT4（入门款 2019） | 5.16.7 | 4.1.15 | `#1 SMP PREEMPT Sat Feb 10 01:28:47 UTC 2024` | 已有：4.1.15/kt4-5161001 | — |
| KT4（入门款 2019） | 5.16.6 | 4.1.15 | `#1 SMP PREEMPT Wed Dec 20 01:31:50 UTC 2023` | 已有：4.1.15/kt4-5161001 | — |
| KT4（入门款 2019） | 5.16.5 | 4.1.15 | `#2 SMP PREEMPT Wed Nov 1 10:19:37 UTC 2023` | 已有：4.1.15/kt4-5161001 | — |
| KT4（入门款 2019） | 5.16.4 | 4.1.15 | `#2 SMP PREEMPT Fri Oct 6 10:24:28 UTC 2023` | 已有：4.1.15/kt4-5161001 | — |
| KT4（入门款 2019） | 5.16.3.1 | 4.1.15 | `#1 SMP PREEMPT Fri Sep 29 05:26:48 UTC 2023` | 已有：4.1.15/kt4-5161001 | — |
| KT4（入门款 2019） | 5.16.3 | 4.1.15 | `#1 SMP PREEMPT Wed Aug 23 04:14:02 UTC 2023` | 已有：4.1.15/kt4-5161001 | — |
| KT4（入门款 2019） | 5.16.2.1.1 | 4.1.15 | `#1 SMP PREEMPT Tue Aug 1 11:50:21 UTC 2023` | 已有：4.1.15/kt4-5161001 | — |
| KT4（入门款 2019） | 5.16.2.1 | 4.1.15 | `#1 SMP PREEMPT Sat Jun 10 01:58:12 UTC 2023` | 已有：4.1.15/kt4-5161001 | — |
| KT4（入门款 2019） | 5.15.1.1 | 4.1.15 | `#1 SMP PREEMPT Fri Feb 10 03:42:49 UTC 2023` | 已有：4.1.15/kt4-5151 | — |
| KT4（入门款 2019） | 5.15.1 | 4.1.15 | `#1 SMP PREEMPT Wed Sep 21 16:56:32 UTC 2022` | 已有：4.1.15/kt4-5151 | — |
| KT4（入门款 2019） | 5.14.3.2 | 4.1.15 | `#1 SMP PREEMPT Wed Jul 27 16:12:20 UTC 2022` | 已有：4.1.15/kt4-5151 | — |
| KT4（入门款 2019） | 5.14.3.0.1 | 4.1.15 | `#1 SMP PREEMPT Wed May 4 17:58:56 UTC 2022` | 已有：4.1.15/kt4-5151 | — |
| KT4（入门款 2019） | 5.14.3 | 4.1.15 | `#1 SMP PREEMPT Sat Apr 9 01:21:39 UTC 2022` | 已有：4.1.15/kt4-5151 | — |
| KT4（入门款 2019） | 5.14.2 | 4.1.15 | `#1 SMP PREEMPT Tue Feb 1 01:31:59 UTC 2022` | 已有：4.1.15/kt4-5151 | — |
| KT4（入门款 2019） | 5.14.1 | 4.1.15 | `#1 SMP PREEMPT Thu Sep 23 01:27:40 UTC 2021` | 已有：4.1.15/kt4-5151 | — |
| KT4（入门款 2019） | 5.13.7 | 4.1.15 | `#1 SMP PREEMPT Sat Jul 31 01:06:00 UTC 2021` | 本次追加：4.1.15/kt4-5151（config 和全部导出 CRC 与套件内核相同） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.13.6 | 4.1.15 | `#1 SMP PREEMPT Thu Apr 8 09:26:23 UTC 2021` | 本次追加：4.1.15/kt4-5151（config 和全部导出 CRC 与套件内核相同） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.13.5 | 4.1.15 | `#1 SMP PREEMPT Wed Feb 17 16:21:20 UTC 2021` | 本次新编：4.1.15/kt4-5135（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.13.4 | 4.1.15 | `#1 SMP PREEMPT Wed Nov 11 23:33:35 UTC 2020` | 本次新编：4.1.15/kt4-5135（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.13.3 | 4.1.15 | `#1 SMP PREEMPT Fri Sep 25 23:01:26 UTC 2020` | 本次新编：4.1.15/kt4-5135（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.13.2 | 4.1.15 | `#1 SMP PREEMPT Wed Aug 19 22:58:29 UTC 2020` | 本次新编：4.1.15/kt4-5135（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.13.1 | 4.1.15 | `#1 SMP PREEMPT Fri Jun 26 14:11:48 UTC 2020` | 本次新编：4.1.15/kt4-5135（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.12.5 | 4.1.15 | `#1 SMP PREEMPT Thu Mar 19 22:35:25 UTC 2020` | 本次新编：4.1.15/kt4-5125（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.12.4 | 4.1.15 | `#1 SMP PREEMPT Tue Feb 4 08:36:32 UTC 2020` | 本次新编：4.1.15/kt4-5125（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.12.3 | 4.1.15 | `#1 SMP PREEMPT Fri Nov 15 00:09:16 UTC 2019` | 本次新编：4.1.15/kt4-5125（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.12.2 | 4.1.15 | `#1 SMP PREEMPT Wed Sep 25 00:39:29 UTC 2019` | 本次新编：4.1.15/kt4-5125（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.12.1 | 4.1.15 | `#1 SMP PREEMPT Sat Jun 29 10:24:43 UTC 2019` | 本次新编：4.1.15/kt4-5121（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.11.2 | 4.1.15 | `#1 SMP PREEMPT Wed May 22 22:05:28 UTC 2019` | 本次新编：4.1.15/kt4-5121（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| KT4（入门款 2019） | 5.11.1 | 4.1.15 | `#1 SMP PREEMPT Wed Mar 20 02:00:34 UTC 2019` | 本次新编：4.1.15/kt4-5121（亚马逊源码，全部 CRC 与设备一致） | 需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.18.3 | 4.1.15 | `#1 SMP PREEMPT Thu Apr 24 01:42:55 UTC 2025` | 本次追加：4.1.15/ko3-5182（推断：亚马逊没有公开 5.18.3 固件，CRC 无法逐个核对；5.18.1、5.18.2、5.18.2.1.1 三个内核 config 和全部 8200 个导出 CRC 完全相同，5.18.3 的内核编译日期落在其间。CRC 对不上时 insmod 会直接拒绝，不会带病加载） | 需真机验证（用户诊断 mgr-08GL） |
| Oasis 3 | 5.18.2.1.1 | 4.1.15 | `#1 SMP PREEMPT Fri Jul 17 06:31:29 UTC 2026` | 已有：4.1.15/ko3-5182 | 真机：77 份诊断里模块已加载、78 份开机完成 |
| Oasis 3 | 5.18.2 | 4.1.15 | `#1 SMP PREEMPT Thu Apr 10 01:17:06 UTC 2025` | 已有：4.1.15/ko3-5182 | 真机：5 份诊断里模块已加载、4 份开机完成 |
| Oasis 3 | 5.18.1 | 4.1.15 | `#1 SMP PREEMPT Fri Mar 14 08:44:30 UTC 2025` | 本次追加：4.1.15/ko3-5182（config 和全部导出 CRC 与套件内核相同） | 需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.17.1.0.3 | 4.1.15 | `#1 SMP PREEMPT Thu Nov 28 11:50:55 UTC 2024` | 已有：4.1.15/ko3-5171003 | — |
| Oasis 3 | 5.17.1 | 4.1.15 | `#1 SMP PREEMPT Sun Oct 6 01:36:55 UTC 2024` | 已有：4.1.15/ko3-5171003 | — |
| Oasis 3 | 5.16.21 | 4.1.15 | `#1 SMP PREEMPT Mon Aug 19 05:25:03 UTC 2024` | 已有：4.1.15/ko3-5171003 | — |
| Oasis 3 | 5.16.10.0.1 | 4.1.15 | `#1 SMP PREEMPT Thu Jul 18 03:57:00 UTC 2024` | 已有：4.1.15/ko3-5161001 | — |
| Oasis 3 | 5.16.9 | 4.1.15 | `#1 SMP PREEMPT Fri May 31 08:29:12 UTC 2024` | 已有：4.1.15/ko3-5161001 | — |
| Oasis 3 | 5.16.8 | 4.1.15 | `#1 SMP PREEMPT Wed Mar 20 09:54:47 UTC 2024` | 已有：4.1.15/ko3-5161001 | — |
| Oasis 3 | 5.16.7 | 4.1.15 | `#1 SMP PREEMPT Sat Feb 10 01:31:13 UTC 2024` | 已有：4.1.15/ko3-5161001 | — |
| Oasis 3 | 5.16.6 | 4.1.15 | `#1 SMP PREEMPT Wed Dec 20 01:30:35 UTC 2023` | 已有：4.1.15/ko3-5161001 | — |
| Oasis 3 | 5.16.5 | 4.1.15 | `#1 SMP PREEMPT Wed Nov 1 10:08:51 UTC 2023` | 已有：4.1.15/ko3-5161001 | — |
| Oasis 3 | 5.16.4 | 4.1.15 | `#1 SMP PREEMPT Fri Oct 6 09:51:36 UTC 2023` | 已有：4.1.15/ko3-5161001 | — |
| Oasis 3 | 5.16.3.1 | 4.1.15 | `#1 SMP PREEMPT Fri Sep 29 05:27:04 UTC 2023` | 已有：4.1.15/ko3-5161001 | — |
| Oasis 3 | 5.16.3 | 4.1.15 | `#1 SMP PREEMPT Wed Aug 23 04:04:05 UTC 2023` | 已有：4.1.15/ko3-5161001 | — |
| Oasis 3 | 5.16.2.1.1 | 4.1.15 | `#1 SMP PREEMPT Tue Aug 1 11:50:12 UTC 2023` | 已有：4.1.15/oa2-5162 | 真机：25 份诊断里模块已加载、25 份开机完成 |
| Oasis 3 | 5.16.2.1 | 4.1.15 | `#1 SMP PREEMPT Sat Jun 10 01:56:56 UTC 2023` | 已有：4.1.15/ko3-5161001 | — |
| Oasis 3 | 5.15.1.1 | 4.1.15 | `#1 SMP PREEMPT Fri Feb 10 03:42:48 UTC 2023` | 已有：4.1.15/ko3-5151 | 真机（截至 12-22）：1 份诊断（1 台设备）里模块已加载、1 份开机完成 |
| Oasis 3 | 5.15.1 | 4.1.15 | `#1 SMP PREEMPT Wed Sep 21 16:53:02 UTC 2022` | 已有：4.1.15/ko3-5151 | 真机：1 份诊断里模块已加载、1 份开机完成 |
| Oasis 3 | 5.14.3.2 | 4.1.15 | `#1 SMP PREEMPT Wed Jul 27 16:18:57 UTC 2022` | 已有：4.1.15/ko3-5151 | — |
| Oasis 3 | 5.14.3.0.1 | 4.1.15 | `#1 SMP PREEMPT Wed May 4 17:57:25 UTC 2022` | 已有：4.1.15/ko3-5151 | 真机：1 份诊断里模块已加载、1 份开机完成 |
| Oasis 3 | 5.14.3 | 4.1.15 | `#1 SMP PREEMPT Sat Apr 9 01:19:24 UTC 2022` | 已有：4.1.15/ko3-5151 | — |
| Oasis 3 | 5.14.2 | 4.1.15 | `#1 SMP PREEMPT Tue Feb 1 01:31:42 UTC 2022` | 已有：4.1.15/ko3-5151 | 真机：4 份诊断里模块已加载、4 份开机完成 |
| Oasis 3 | 5.14.1 | 4.1.15 | `#1 SMP PREEMPT Thu Sep 23 01:14:43 UTC 2021` | 已有：4.1.15/ko3-5151 | — |
| Oasis 3 | 5.13.7 | 4.1.15 | `#1 SMP PREEMPT Sat Jul 31 01:05:46 UTC 2021` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.13.6 | 4.1.15 | `#1 SMP PREEMPT Thu Apr 8 09:27:28 UTC 2021` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.13.5 | 4.1.15 | `#1 SMP PREEMPT Wed Feb 17 16:21:53 UTC 2021` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.13.4 | 4.1.15 | `#1 SMP PREEMPT Wed Nov 11 23:36:17 UTC 2020` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.13.3 | 4.1.15 | `#1 SMP PREEMPT Fri Sep 25 23:01:49 UTC 2020` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.13.2 | 4.1.15 | `#1 SMP PREEMPT Wed Aug 19 22:56:31 UTC 2020` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.13.1 | 4.1.15 | `#1 SMP PREEMPT Fri Jun 26 13:26:49 UTC 2020` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.12.5 | 4.1.15 | `#1 SMP PREEMPT Fri Mar 20 08:01:56 UTC 2020` | 本次追加：4.1.15/ko3-5151（config 和全部导出 CRC 与套件内核相同） | 同一套模块已在模拟器（Oasis 2 5.13.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.12.4 | 4.1.15 | `#1 SMP PREEMPT Tue Feb 4 08:37:16 UTC 2020` | 本次新编：4.1.15/oa2-5124（CRC 修正：binder 3 个导入符号，偏移已核对） | 同一套模块已在模拟器（Oasis 2 5.12.4）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.12.3 | 4.1.15 | `#1 SMP PREEMPT Fri Nov 15 00:04:28 UTC 2019` | 本次新编：4.1.15/oa2-5123（CRC 修正：binder 3 个导入符号，偏移已核对） | 同一套模块已在模拟器（Oasis 2 5.12.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.12.2 | 4.1.15 | `#1 SMP PREEMPT Wed Sep 25 00:36:15 UTC 2019` | 本次新编：4.1.15/oa2-5123（CRC 修正：binder 3 个导入符号，偏移已核对） | 同一套模块已在模拟器（Oasis 2 5.12.3）验证；本固件需真机验证（CRC 已逐个核对） |
| Oasis 3 | 5.12.1.1 | 4.1.15 | `#1 SMP PREEMPT Wed Jul 17 18:15:40 UTC 2019` | 本次新编：4.1.15/oa2-5121（亚马逊源码，全部 CRC 与设备一致） | 同一套模块已在模拟器（Oasis 2 5.12.1）验证；本固件需真机验证（CRC 已逐个核对） |

统计：已有模块 275，本次新编 109，本次追加 23
