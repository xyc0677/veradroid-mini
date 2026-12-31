# vdloop：老内核上没有重复页缓存的 loop（GPL-2.0）

3.0.35（PW2 / PW3 / KV / KT2 / Oasis 1）、3.10.53（KT3）、4.1.15（PW4 / KT4 / Oasis 2 / Oasis 3）的内核没有
`LOOP_SET_DIRECT_IO`（4.4 才有）。Mini 的系统盘是 vfat（`/mnt/base-us`）上的 ext4 / ext3 镜像，vfat 又挂在 loop0 上
（`/dev/mmcblk0p4` 或 `mmcblk1p10`，偏移 8192）。缓冲方式的 loop 让 Android 读过的每一页存三份：
ext4 自己的、vfat 上镜像文件的、loop0 下 eMMC 分区的。现在的对策是 `memory.sh dedup_start` 定时 `vdloopdio --drop`
（fadvise DONTNEED）把后两份丢掉。

vdloop 是一个块设备驱动（`/dev/loopdN`），做的事和 4.4 以后 loop 的 O_DIRECT 一样，只是方法适合这些内核
（3.19 以前没有 bvec iov_iter，内核缓冲区做不了 O_DIRECT）：

- 挂上时向 vfat 要镜像每个簇的位置（`bmap`，也就是 `fat_direct_IO` 内部用的同一个查询），合并成 extent 表；
  之后 Android 的 bio 只改设备和扇区号就转发下去（和 dm-linear 一样），不经过镜像文件的页缓存，也没有工作线程和内存拷贝。
  跨 extent 的 bio（很少：`merge_bvec_fn` 让正常的 bio 都落在一个 extent 里）交给每台设备一个的工作线程拆开。
- **模式 1**：发给 vfat 所在的块设备（loop0）。所有对 eMMC 的访问仍经过 loop0 和它的页缓存，和别的文件完全一致，
  语义等同 O_DIRECT。去掉第 2 份；第 3 份（分区的页缓存）仍由 dedup 丢（`dio` 显示 0，dedup_start 照常工作）。
- **模式 2**：给了 loop0 的后端分区和偏移时，镜像在分区上**整页**的部分直接发给分区：三份只剩 ext4 自己那一份，也不再经过
  loop0 的工作线程。每个 extent 首尾不满一页的那几个扇区和 vfat 的别的数据共用一页，loop0 可能对那一页做读改写，
  所以这几个扇区仍走 loop0（和它的缓存一致）。下面两条都成立才启用，否则留在模式 1（内核日志说明原因）：
  1. 经 loop0 读和直接读分区读到的抽样数据（最多 32 个整页段的首尾页，至少一处非零）完全一样；
  2. 分区页缓存里镜像整页部分的页都能丢掉（之后它们就是旧的）。
  `dio` 显示 1，dedup_start 不再轮询。flush 两个设备都发。
- 挂着的时候：驱动自己只读打开镜像，别人对它的写打开一律 ETXTBSY（和正在运行的程序文件一样），并标 `S_SWAPFILE`，
  截短、删除都不行：块位置不会在驱动底下变。挂上前先把镜像的脏页写回、页缓存丢掉；卸下时再丢一次（模式 2 连分区上那段也丢），
  之后 e2fsck、普通 loop 读到的都是 vdloop 写进去的内容。
- 已知限制：挂着时如果有人经 vfat **读**镜像文件（不是写），可能读到旧内容（O_DIRECT 写会顺手作废页缓存，这里没有）。
  Mini 只在系统盘没挂时读镜像（e2fsck、resize2fs、`st_sb`）。

## 接口（不需要新程序）

```
echo /mnt/base-us/veradroid-mini-sys.img > /sys/block/loopd0/loop/vd_attach                     # 模式 1
echo "/mnt/base-us/veradroid-mini-sys.img /dev/mmcblk0p4 8192" > /sys/block/loopd0/loop/vd_attach  # 试模式 2
cat /sys/block/loopd0/loop/{backing_file,dio,vd_mode,vd_extents}
losetup -d /dev/loopd0            # LOOP_CLR_FD：卸下（还挂着文件系统时 EBUSY）
```

设备叫 `loopdN`，宿主脚本里遍历 `/sys/block/loop*/loop/backing_file` 的地方（`img_loops`、`storage_umount`、
卸载、修复脚本）把它当普通 loop 一样找到、摘掉。

## 宿主

**默认开**（3.0 / 4.1 从 0.4.58，3.10 从 0.4.59）。`$VD/state/loop-kmod` 写 0（或环境变量 `LOOP_KMOD=0`，优先）关掉。

`host/boot/lib/common.sh vdloop_mount`：没关掉时，`loop_mount`
先 insmod `boot/kmod/extra/<uname -r>/[<套件>/]vdloop.ko`、挂上镜像（自动试模式 2，`LOOP_KMOD_DIRECT=0` 只用模式 1），
失败就照旧走普通 loop。挂了 vdloop 却连续两次没开到 boot completed（`state/loop-kmod.pending`，afterboot 清）就自动关掉开关（写 0）。
模块不卸载：更新启动包后要重启 Kindle 才换成新的。

## 编译

`tools/kmod/build-vdloop.sh`（build host 上）：3.0.35 三份（PW3 配置 / KV 5.6.5 / PW2 5.4.5 无 PREEMPT）、3.10.53 一份、
4.1.15 每个套件按设备内核的 CRC 表挑导入符号全一致的那份（5.12.2 – 5.12.4 一组只差 `wake_up_process`，改成设备的 CRC）。
测试：`vdt1.sh`（测试镜像上挂载、写、卸、fsck、普通 loop 重读）和 `ldstress.sh`（整机）在 build host `scratch/ld-build/`。

## system.sqsh 也走 vdloop

Android 的 `/system` 是 system.sqsh（squashfs），原来由普通 loop 挂载，读得最多的就是它。开关打开时
`squashfs.sh sqsh_loop_mount` 先用 `vdloop_attach` 把它挂到第二个 loopdN（只读）：
- 安装器的布局 `$SYS/system.sqsh`（在系统盘里）：模式 1，bio 转给系统盘所在的设备（loopd0，再直通分区），ext4 里那份压缩数据的缓存也省了；
- 旧布局 `$VD/system.sqsh`（vfat 上）：模式 2。
更新时 `sqsh_apply_pending` 照常找到它（`sqsh_find_loop` 也认 loopdN）、先摘再换文件；停止时 `img_release_nested` 按 backing_file 摘。

## 实测（2026-12-09，build host 上的 eink 模拟器，Mini 模板 + 本分支启动包）

读系统盘镜像 40 MB（Mini 已停、镜像已卸，同一镜像依次只读挂载，`test/ldcopy.sh`），页缓存增长 / 读取数据量、冷读耗时：

| | PW4 5.18.1（4.1.15） | PW3 5.16.2（3.0.35） |
|---|---|---|
| 普通 loop | 3.05 倍，2.9 – 3.0 s | 3.03 倍，3.2 – 4.9 s |
| vdloop 模式 1 | 2.02 倍，2.8 s | 2.02 倍，3.0 s |
| vdloop 模式 2 | 1.01 倍，1.7 s | 1.01 倍，1.7 s |

数据完整性（`test/ldstress.sh`，PW3 和 PW4 各一遍，系统盘走 vdloop 模式 2）：Mini 开机 → 在 /data 写 304 MB（44 个随机文件）→
丢缓存后经 vdloop 读回校验 → 停 Android → 直接重启模拟器 → 再开机（e2fsck -p：clean）再校验 → 干净停止、卸下 →
`e2fsck -fn` rc=0 → 普通 loop 只读挂载再校验：每一步 44/44 一致，dmesg 无 I/O / 文件系统错误。

加载 + 测试镜像（`test/vdt1.sh`：两种模式下挂载、写、卸、fsck、普通 loop 和 vdloop 各重读一遍）：PW3、KV、PW4、KT3、OA2 全部通过；
PW3 / KV / KT3 的 vfat 数据区在分区上不按页对齐，模式 2 首尾拆分（拆分路径也走到了）。

## 3.10（KT3）开机卡死：原地转发 bio 在 3.14 以前不安全（2026-12-09 修）

现象：KT3 5.16.2.1 模拟器上 Mini 开机卡在 45%，`sync` / `mount` / `opkg` 进 D 状态，`Writeback` 一直留着 4 kB（bdi 254:0 = loopd0）。
调试版（`-DVD_DEBUG`，`/sys/block/loopdN/loop/vd_debug` 列出每个在途 bio）显示 vdloop 收到的 bio 全部完成了，卡住的是系统盘里
`props.orig` 那一页：它的 bio 完成了，页的写回标志却没清。

原因：3.14 以前 bio 的 bvec 数组是可变的，完成 bio 的驱动（这里是 mmc 分段完成请求，`bio_advance`）会改动它的 `bv_offset` /
`bv_len`。原来的快速路径把调用者的 bio 原样改了扇区就发下去，完成时 ext4（3.10 `ext4_finish_bio`）按改过的 `bv_offset` /
`bv_len` 判断页里哪些块写完了，判断错就永远不结束这一页的写回。3.0 上系统盘是 ext3（按 buffer_head 完成，不看 bvec），
4.1 的 bvec 不可变，所以只有 3.10 + ext4 出事。用 `-DVD_FORCE_INPLACE` 的调试版在同一次开机里数到 211 个完成后被改过 bvec 的 bio。

修法：3.14 以前（3.0 / 3.10）快速路径发下去的是克隆（`__bio_clone`，私有 bio_set），克隆完成后再结束原 bio，原 bio 一字不动
（3.x 的 device-mapper 也是这样）。4.1 仍原地改写（bvec 不可变）。`loopdio_on`（memory.sh）跳过 loopdN（它本来就没有 dio 开关，
只是会打一行误导的 “loop dio: system image (loopd0) direct”）。

## 2026-12-22：离线包独有的 7 个 4.1.15 套件，attach 失败的原因

- 用户诊断（12-10 以后，3.x / 4.1 真机）：系统盘普遍在模式 2，sqsh 在系统盘里走模式 1，没有挂起记录。唯一拿不到模块的是
  PW4 5.17.1（`#1 SMP PREEMPT Sun Oct 6 01:20:36 UTC 2024`）：它的 binder 套件 `pw4-5171003` 只在离线包的 `$VD/kmod` 里，
  vdloop 只给 OTA 的 `boot/kmod` 套件编过。离线包独有的 7 个套件（ko3 / kt4 / pw4 的 5161001、5171003，oa2-5162）现在也有
  vdloop.ko（按设备 CRC 表挑的现成构建），uname-v 存在 `offline-sets/`；`vdloop_ko` 也在 `$VD/kmod/<uname -r>/<套件>/uname-v` 里找。
- 一位 PW4 用户诊断里 “attach …system.sqsh failed” 后面只跟着很早以前的 loopd0 日志：那次失败内核没打日志。现在每条拒绝路径
  （设备忙、打不开、不是普通文件、大小不是 4 KB 整数倍）都打一行原因。那次的系统盘损坏（ext4_mb_generate_buddy）发生在
  vdloop 加载之前、普通 loop 挂着的时候，不是 vdloop 造成的。
- `build-vdloop.sh` 加了 `SERIAL=1 CPUS=1`：build host 上有门禁时逐个小编译。

## 2026-12-23：仓库这版 kmod 的整机验证（`test/ldfull.sh`，6 台模拟器）

测试包 = 0.4.114 启动包，只把 `boot/kmod` 换成仓库的。每台：开机完成 → 系统盘和 system.sqsh 走 vdloop（都是模式 2）→ 写入、丢缓存读回 →
回 Kindle → 再进来、再写再读 → 停止 → 确认内存里的模块是仓库这版（只有这版在拒绝挂载时打 `cannot open`）→ fsck → 普通 loop 读回 → 内核日志无报错。

| 模拟器 | 模块目录 | 写入量 | 结果 |
|---|---|---|---|
| tpl-pw3-5162 | 3.0.35 通用 | 128 MB | 全过 |
| tpl-kt3-51621 | kt3-5162 | 128 MB | 全过；vdloop 挂着时整机重启后核对 23/23，Android 开着时整机重启后 16/16（关掉 vdloop 对照也是 16/16） |
| tpl-pw4-5181 | pw4-5181 | 128 MB | 全过 |
| tpl-oa2-5162 | oa2-5162 | 96 MB | 全过 |
| ko3-5171-nas | ko3-5171003 | 64 MB | 全过（第二次；第一次中途整机重启，见下） |
| kt4-5171-nas | kt4-5171003 | 64 MB | 全过（第二次；第一次写入超过脚本的 300 秒时限） |

二进制和上面相同、没有单独开机的目录：kt4-5181；ko3-5151、ko3-5161001；pw4 / kt4 的 5135、5151、5161001 和 pw4-5171003。
其余 15 个目录这轮没有对应的模拟器整机结果。

看日志时容易误判的：
- 模拟器里 Kindle 的 `framework_setup` 会失败，满 3 次系统自己整机重启（KO3 上在加载 vdloop 之前就开始失败）。脚本定时清计数文件。
- 异常重启后 `e2fsck -fn` 的文件数、块数是超级块里没更新的旧值（KT3 显示 54，实际约 361：碎片率 74.1% = 40/54，40/361 = 11.1%）；
  这时只读 loop 挂不上是因为日志要回放。可写挂一次再核对。
- 闲置的 Kindle 会休眠，SSH 断开不等于卡死，看串口有没有 `PM: Entering mem sleep`。

### 2026-12-23 补测（run10 - run13，一次一台）

| 模拟器 | 模块目录 | 结果 |
|---|---|---|
| tpl-ko3-5182 | ko3-5182 | 全过（96 MB，13/13）。前两次读写校验 0/12 是测试的问题：这台用户盘只有 135 MB 空闲，跑的时候被写满，放在用户盘上的校验清单是 0 字节。清单挪到 /var/local 后通过 |
| pw4-5124 | pw4-5124 | 全过（64 MB，9/9） |
| kt4-5125 | kt4-5125 | 全过，跑了三次（64 MB 9/9 两次，32 MB 5/5 一次） |
| oa2-5112 | oa2-5112（和 oa2-5121 同一个二进制） | 全过，两次（64 MB，9/9） |
| oa2-5124 | oa2-5124（和 oa2-5123 同一个二进制） | 全过（64 MB，9/9） |
| pw4-51012、oa2-595、oa2-5103 | | 没跑到：这三个模拟器镜像自己开不了机（缺 DHA key 文件，filesystems_keys 失败，循环重启约 100 次），重试没用 |

到此 31 个目录里整机开过或和开过的是同一个二进制的有 23 个。剩下 8 个没有能开机的模拟器：
pw4-51012、oa2-595 / oa2-51011、oa2-5102、pw4-5121 / kt4-5121、kv-565、pw2-5451。

没查清的一件事（和 vdloop 无关的可能性大，但没做关掉 vdloop 的对照）：KT3 / PW4 / KT4 的模拟器上“回 Kindle”每次都是 Android 整个退出，
PW3 / OA2 / KO3 是冻结。回 Kindle 前 settings_load 的结果两边一样（RETURN_MODE=freeze、单应用、kindle_ui=stop、mini_freeze_return_ok 成立、
信号冻结），所以不是设置决定的；退出后 veradroid.log 里找不到 “return to kindle requested” 这一行。脚本现在会在这一步打出这些明细。
