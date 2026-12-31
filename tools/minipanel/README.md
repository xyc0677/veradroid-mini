# vdminipanel

Pure-C / FBInk native status bar and quick control overlay panel for VeraDroid Mini (`MINI_NATIVE_PANEL=1`).
Zero JVM RAM, instant open, zero external font files required.

## Subcommands

### `vdminipanel statusbar`
Draws a crisp, ultra-thin (default 28px) top bar with current local time (`HH:MM`) and battery percentage (read directly from `/sys/class/power_supply/*/capacity`) using FBInk `WFM_DU` partial refresh.

```sh
vdminipanel statusbar [--height <20..48>] [--invert] [--no-refresh]
```

### `vdminipanel panel`
Renders a centered, high-contrast e-ink quick control panel via FBInk, waits for a single touch tap from evdev (with 15s idle auto-close, supporting MT Protocol B, MT Protocol A, and Single-Touch `ABS_X`/`ABS_Y`), restores the underlying framebuffer region, writes the selected command to the host command FIFO, and exits cleanly.

```sh
vdminipanel panel --touch <evdev> --cmd-fifo <fifo> [--timeout <sec>] [--no-restore] [--rotate 0|90|180|270]
```

亮度 / 暖光数值（#434）：面板画出来以后用 `lipc-get-prop com.lab126.powerd flIntensity / flMaxIntensity / currentAmberLevel / maxAmberLevel` 读一次，之后每点一下按宿主同样的规则（±2，夹在 0..max）更新显示。

`--rotate`（#385）：面板按墨水屏本身方向画，而 veradroid-touch 在屏幕转过时报 Android 逻辑坐标；宿主（nativepanel.sh）传当前旋转（`$W/rotate`），触摸按 `touchmap.h` 转回面板坐标。本地测试：`make test`。

| Button | FIFO Command |
|---|---|
| Frontlight - | `fl_down` |
| Frontlight + | `fl_up` |
| 亮度 N / 暖光 N（中间一格，只显示） | *(none, panel stays open)* |
| Full Refresh | `full` |
| Mode: Fast | `mode_fast` |
| Mode: Clear | `mode_clear` |
| Return Kindle | `exit` |
| Close / tap outside | *(none, closes cleanly)* |

## Cross-Compilation (build host `vdcross-legacy:gcc5-glibc219`)

**先备好屏幕库（libfbink.a）。** `rel-2025-build/fbink-build/Release/libfbink.a` 是 12-05 的旧库（版本串 `v1.25.0-git`，不认识 2026 款
KT7 / PW7），**不要直接链接它**：编出来的面板在新机型上会按 i.MX 发刷新、屏幕不动。线上在用的二进制（0.4.105 起）链接的是打过两个
补丁的库，版本串 `v1.25.0-543-g886f25f-vd-kt7pw7`。2026-12-23 按下面的步骤从未改动的源码重编，和线上那份逐字节相同（md5 940ee7bb…），
以后改了源码照这个做：

```sh
# 1. 源码树拷一份（不动原目录），打两个补丁（都在完整版仓库里）
cp -a $WORK/rel-2025-build/fbink-build <工作目录>/fbink      # 不必带 .git 和 Release
cd <工作目录>/fbink
patch -p1 < patches/fbink-kt7-2026.patch          # 第 2 段会被拒：那几行（QEMU 上名字为空时的兜底）原目录里已经有了，忽略
patch -p1 < tools/cross/fbink-state-dump.patch    # 不是 patches/fbink-state-dump-args.patch（那份只是说明，不是可用的补丁格式）
# 2. 编静态库（完整功能，不是显示桥用的 MINIMAL 版）
docker run --rm -v <工作目录>/fbink:/fbink -w /fbink vdcross-legacy:gcc5-glibc219 \
  make CROSS_TC=arm-linux-gnueabihf KINDLE=1 FBINK_VERSION=v1.25.0-543-g886f25f-vd-kt7pw7 staticlib
# 3. 编面板
docker run --rm -v <源码目录>:/src -v <工作目录>/fbink:/fbink:ro -w /src vdcross-legacy:gcc5-glibc219 \
  make FBINK_DIR=/fbink all check-idiv
```

改之前先用未改动的源码走一遍，确认 md5 和仓库里的 `host/bin/vdminipanel` 一样，再编改过的。现成的工作目录：
`qa/mp579/`（`fbink/` 已打好补丁并编好库）。
