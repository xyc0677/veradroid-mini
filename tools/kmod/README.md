# tools/kmod：老内核外挂模块（binder / uinput / zram）的扫描、编译、验证脚本

全部在 build host 上跑（路径写死在脚本里），亚马逊的源码包和固件包都当不可信输入：只解包、只在 docker 里编译。
覆盖结果见 `docs/kmod-coverage.md`；出包的模块在 `host/boot/kmod/`（`host/boot/lib/kmod.sh` 加载）。

| 脚本 | 作用 |
|---|---|
| `fwkscan.py <out> <versions.txt>` | 按 eink-emulator 的 FTVDB 列表逐个下载亚马逊固件，只留内核：banner（uname -r / -v）、IKCONFIG、MODVERSIONS 内核的全部导出 CRC。需要 kindletool（build host 上缺 libarchive.so.13，用 `LD_LIBRARY_PATH` 指到解开的 Debian 包） |
| `kimg2.py` | 从 uImage / zImage 取出内核映像和 config（gzip 的 3.0.35 也能处理；LZO 的交给 `kimage.py`） |
| `build-binder.sh` | 主线 `tools/kmod/build-binder.sh` 的副本，只改了容器里 chmod 失败不再中断（容器用户 uid 1000，树归 root） |
| `build-kt3-extra.sh` | KT3 3.10.53：uinput.ko，zram.ko（staging zram + zsmalloc 合成一个模块） |
| `build-fw.sh` / `build-amazon.sh` | 4.1.15：某固件的亚马逊源码 + 设备 config 编 binder / uinput，要求导入符号 CRC 与设备全部一致（主线同名脚本的副本：源码包里内核 tar 的路径可能套一层目录；`$AOSP_WORK` 是符号链接，不能 `readlink -f`） |
| `build30.sh` | 老 3.0.35 配置（5.6.x 无 DYNAMIC_DEBUG、PW2 5.4.x 无 PREEMPT）：亚马逊 5.16.2.1.1 的 3.0.35 树 + 设备配置编 binder / zram，并用 fieldcmp.py 对照原厂内核映像核对偏移 |
| `extendall.py` | 把配置和全部导出 CRC 与已有套件相同的新扫描内核追加进套件 uname-v |
| `modfix41.sh` | 亚马逊 5.12.2 – 5.12.4 的源码包与内核差 1750 个 CRC：binder 导入的几个符号在 `fieldcmp.py` 核对偏移后换成设备 CRC，uinput 不改 |
| `group41.py` / `extend41.py` / `assemble41.py` | 4.1.15 内核按“config + 全部导出 CRC”分组；把同组内核的 uname -v 加进已有 / 新编套件 |
| `smoke.sh` + `kmod-test.sh` | 模拟器里 insmod、`bindertest`（协议 7、context manager、事务往返）、zram 交换、rmmod；`kmod-test.sh` 也是给真机用户的测试脚本（只在内存里加载） |
| `kt3gate.sh` + `emu_lib_wd.sh` | 模拟器上用真实安装器装离线包、开机到 `sys.boot_completed`、截屏、退出。`emu_lib_wd.sh` 启动 QEMU 时带 `-action watchdog=debug`（build host 忙时模拟看门狗会把 Kindle 复位） |
| `diagev.sh` / `coverage.py` | 从用户诊断统计真机加载 / 开机记录；生成覆盖表 |
| `vdloop/` + `build-vdloop.sh` | vdloop.ko：没有重复页缓存的 loop（3.0 / 3.10 / 4.1 内核没有 LOOP_SET_DIRECT_IO），见 `vdloop/README.md`。每个套件一份，放在 `host/boot/kmod/extra/<uname -r>/[<套件>/]`；4.1.15 按设备 CRC 表挑构建。默认加载（`$VD/state/loop-kmod` 写 0 关掉）。打包后用 `tests/boot_pkg_kmod_test.sh <启动包>` 核对包里的 kmod 和仓库一致 |
| `zram-lz4/` | 3.0.35 / 3.10.53 的 staging zram（只有 LZO）加 lz4（亚马逊 4.1.15 的 lib/lz4 改名后编进 zram.ko），`comp_algorithm` 属性；`build-zram-lz4.sh` 出 `host/boot/kmod/extra/` 下的 zram.ko。`ZRAM_LZ4=1` 才用（kmod.sh 加 `vd_lz4=1`）；对比数据见 `zram-lz4/README.md` |
