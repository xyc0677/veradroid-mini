# 3.0.35 / 3.10.53 的 zram lz4

`build-zram-lz4.sh`（在 build host 上跑）把亚马逊 4.1.15 的 `lib/lz4` 编进 staging zram，产物在 `host/boot/kmod/extra/`。
`ZRAM_LZ4=1` 时 kmod.sh 才换用它，默认关。改开关后要重启 Kindle 才生效（模块不卸载）；没生效时日志会提示。

## 第 2 版（2026-12-22，`modinfo` 里 `vd_lz4_build=2`）

第 1 版和自带的 LZO 差不多快，换了等于没换：这两代内核的 ARM `get_unaligned()` 是逐字节拼的，lz4 靠的就是整字读写。

- `patch-zram.py` 把 `lz4defs.h` 的读写改成 packed 结构 + `-munaligned-access`，gcc 只生成单条 `ldr` / `str` / `ldrh` / `strh`。
  ARMv7 硬件支持这几种非对齐访问，前提是 SCTLR.A 清零：四棵源码树的 `alignment_init` 都会清。`ldm` / `ldrd` 不行，packed 能避免。
- 每压一页要先清哈希表：原来清 16 KB，现在一页用 2^11 项（4 KB），压缩率几乎不变。压缩格式不变。

PW3 5.16.2 模拟器跑 Mini、挤出 Android 的换出页，去掉全零页后 3808 页，`test/zbench` 逐页压缩 / 解压，在 PW2 / PW3 / KV / KT3 模拟器上共跑 7 次。
耗时随 build host 负载波动很大，只看同一次运行里和 lzo（3.0.35）的比值（小于 1 = 更快）：

| 算法 | 压缩后占比 | 压缩耗时比 | 解压耗时比 |
|---|---|---|---|
| lzo（3.0.35） | 33.1% | 1 | 1 |
| lz4 第 1 版 | 35.2% | 0.78–1.48 | 0.76–1.18 |
| lz4 第 2 版（2^11） | 35.3% | 0.26–0.56 | 0.30–0.49 |

这是 QEMU 指令翻译的结果，真机的缓存和流水线会改变倍数，没有真机数据。压缩率和机器无关。

真模块读回比对（`test/zmod.sh`）：PW2 5.12.2、PW3 5.16.2（都用 3.0.35 通用版）、KV 5.13.6、KT3 5.16.2.1（3.10 版）通过，对齐异常计数为 0。
整机：PW3 5.16.2 设 `ZRAM_LZ4=1` 开完整的 Android，zram0 用的是 lz4；加两轮内存压力（读回 8249 次、写入 13575 次）后
system_server 没重启，内核没有报错。以上都是模拟器。还没验证：pw2-5451 版（非 PREEMPT，没有对应的模拟器模板）和真机。

代价：lz4 每 100 MB 换出数据多占约 2 MB。

## 测试

- `test/build-zbench.sh <输出>`（build host）：各版本用内核自己的源码、编译器和代码生成参数编成静态 ARM 程序；`zbench <换出页文件> [轮数]`。
- `test/zmod.sh <标签> <zram.ko> [zbench 换出页文件]`：在 ld-hold 起的模拟器上过一遍真模块（lzo / lz4 写入读回比对、swapon），
  并对比 `/proc/cpu/alignment` 的计数（不应增加）。
- `tests/zram_lz4_test.sh`：仓库里的模块是第 2 版、提示逻辑正确。
