# VeraDroid Mini 使用指南

**VeraDroid Mini** 是专为 Kindle（特别是 **256 MB / 512 MB 老机型**）打造的**独立极简单应用 Android 运行环境**。  
它移除了完整桌面、应用商店与数十项与阅读无关的 Android 后台服务，开机或从书架启动后**直接进入微信读书墨水屏版**（也可自定义为任意单个阅读 App），将有限的物理内存和 CPU 全部留给阅读本身。

---

## 一、支持机型与硬件预期

| 系列 | 典型机型 | 物理内存 | 系统包代号 | 推荐模式 |
|---|---|---|---|---|
| **3.0 / 4.1 老机型** | KPW2 (256MB)、KPW3、KV、KO1、KPW4、KT4、KO2、KO3 | 256–512 MB | `legacy` | 极简冷启 / 开机直进（Direct-Boot） |
| **4.9 中代机型** | KPW5、KT5 (2022)、KT6 (2024)、Scribe 1/2 | 1 GB | `k49` | 冻结瞬回 / 开机直进 |
| **5.10 新款机型** | KPW6、KPW7、KT7 (2026)、Colorsoft、Scribe 3 / Colorsoft | 1–2 GB | `pw6` | 冻结瞬回 / 开机直进 |

> **与完整版 VeraDroid 完全独立，互不冲突**：  
> VeraDroid Mini 使用完全隔离的目录与镜像（`/mnt/base-us/veradroid-mini`、`/mnt/base-us/veradroid-mini-sys.img`、`/mnt/us/documents/VeraDroid-Mini.sh`），可以与完整版 VeraDroid 并存，也可以在未安装完整版的 Kindle 上单独安装。

---

## 二、安装前准备

1. **已完成越狱**（如 WinterBreak / LanguageBreak / AdBreak），并支持在书架运行 `.sh` 脚本或通过 KUAL / SSH 执行命令。
2. **剩余存储空间 ≥ 1.5 GB**（安装器会创建 1280 MB 的精简系统镜像，并预留下载/解压临时空间；安装完成后自动清理临时文件）。
3. **连接 Wi-Fi**（在线安装会自动下载系统与官方微信读书墨水屏版，**无需自己找 APK**；如需离线安装或换旧版/其他阅读 App，再把自定义 `.apk` 放入 `veradroid-mini-apks/` 即可）。

---

## 三、2 步傻瓜安装（推荐，零门槛）

> **拖一个脚本 → 点一下直接进微信读书**，全程无需手动建文件夹、无需自己找 APK！

1. **第 1 步：把唯一的安装脚本拖进 `documents/`**  
   下载 **`VeraDroid-Mini.zip`**（`https://veradroid.wenjin.jp/mini`），解压后**仅有一个文件 `VeraDroid-Mini-Install.sh`**（纯英文文件名，书架显示为「VeraDroid Mini 安装」）。用数据线连接 Kindle，把它拖进 Kindle 的 `documents/` 目录后安全弹出。
2. **第 2 步：连 Wi-Fi 点击它，直接进微信读书扫码**  
   确保 Kindle 已连接 Wi-Fi，在书架点击 **「VeraDroid Mini 安装」**（对应文件 `VeraDroid-Mini-Install.sh`）。安装器会自动下载对应机型系统 + 自动创建 1280 MB 系统盘（约 3–5 分钟，请勿断电）+ **自动下载官方微信读书墨水屏版** + 自动清理安装脚本并生成 `VeraDroid-Mini.sh`（书架显示为「VeraDroid Mini」），并在 **3 秒后自动进入微信读书**，扫码登录即可看书！

> **如需自定义 / 降级旧版 APK（可选）**：  
> 如果你想用更轻量的旧版微信读书（如 `1.5.4` / `1.9.7`）或其他单个阅读 App，只需把自定义 `.apk` 放进 Kindle 根目录的 `veradroid-mini-apks/` 文件夹即可：安装器检测到已有自定义 APK 时会自动跳过官方下载，优先安装你的版本。

### 离线整包安装（无 Wi-Fi 环境）

1. 在官网 `https://veradroid.wenjin.jp/mini` 下载：
   - 安装脚本包 `VeraDroid-Mini.zip`（解压后仅含 `VeraDroid-Mini-Install.sh`）
   - 对应机型的系统整包（`veradroid-mini-legacy-0.1.0.tar.gz` / `veradroid-mini-k49-0.1.0.tar.gz` / `veradroid-mini-pw6-0.1.0.tar.gz`）
2. 将 **`VeraDroid-Mini-Install.sh`** 放入 Kindle 的 `documents/` 目录；将下载的 `veradroid-mini-*.tar.gz` **原样（不要解压）** 放入 Kindle 根目录（或 `documents/`）。
3. 将微信读书 `.apk` 放入 Kindle 根目录的 `veradroid-mini-apks/` 文件夹。
4. 弹出 Kindle，在书架点击 **「VeraDroid Mini 安装」**（`VeraDroid-Mini-Install.sh`），安装器会自动识别本地整包与 APK、完成离线安装，并在 3 秒后自动进入微信读书。

---

## 四、日常使用指南

### 1. 启动与首次自动安装微信读书
- 安装完成后会自动进入；日后随时可在 Kindle 书架点击 **「VeraDroid Mini」**（对应文件 `VeraDroid-Mini.sh`）。
- 首次启动会自动安装 `veradroid-mini-apks/` 中的微信读书 APK，并自动开启针对老机型的底层优化（`xlog` 内存盘减写、Zygote 723 类精简预载、`services-mini` 服务裁剪、分层 `zram0 + vdswap.img` 虚拟内存与微信读书后台编译优化）。
- 启动完成后直接进入微信读书界面，无多余桌面常驻（`MiniStub` 仅 13 KB，跳板完成后自动退出，占 0 MB 内存）。

### 2. 顶部下拉极简控制条（`MiniPanel`）
在阅读界面**从屏幕顶部边缘向下滑动**，即可呼出极简控制条，提供以下高频操作：
- **立即全刷**：清除残影；
- **刷新模式切换**：极速 / 均衡 / 高清；
- **背光调节**：直接控制 Kindle 原生前光；
- **屏幕旋转**：支持 0° / 90° / 180° / 270° 旋转（Oasis 实体翻页键自动对调）；
- **返回原生 Kindle**：
  - 512 MB 及以上机型默认使用**冻结返回**（约 0.3 秒回到原生书架，再次点击「VeraDroid Mini」约 0.13 秒瞬回上次阅读页）；
  - 256 MB 极限内存机型可选择**彻底关闭容器**以释放全部内存。

### 3. 更换默认启动的单个阅读 App
默认目标包名为 `com.tencent.weread.eink`（微信读书墨水屏版）。如需改为其他单个阅读 App（如静读天下、KOReader 安卓版、多看等）：
1. 将目标 `.apk` 放入 `veradroid-mini-apks/` 并启动一次自动安装；
2. 编辑 `/mnt/base-us/veradroid-mini/boot/mini-config.conf`，将 `SINGLE_APP=` 改为目标应用包名，重新启动即可。

### 4. 卸载 / 降级微信读书版本（如 2.x 降到 1.5.4 / 1.9.7）
老机型若觉得微信读书 2.0 以上版本偏卡，建议降级到轻量的旧版墨水屏 APK（如 `1.5.4` 或 `1.9.7`）：
- **免命令行自动降级覆盖**：返回原生 Kindle 连接电脑，删除 `veradroid-mini-apks/` 中原来的高版本 APK，放入低版本 `.apk`，弹出后点击 **`VeraDroid Mini`** 启动。系统检测到版本降级或签名不一致时会自动先卸载高版本、再安装低版本并重新做 AOT 编译，安装完毕自动清理 APK。
- **SSH 手动卸载命令**（在 VeraDroid Mini 运行状态下执行）：
  ```sh
  sh /mnt/base-us/veradroid-mini/boot/ashell.sh pm uninstall com.tencent.weread.eink
  ```
  卸载后将低版本 APK 放入 `veradroid-mini-apks/` 重启即可。

### 5. 锁屏密码（4–6 位数字）
在控制条里点“更多 - 锁屏密码”可以开启、修改、关闭（修改和关闭都要先输入当前密码）。开启后，从 Kindle 屏保醒来、从原生 Kindle 回到 Mini、Mini 重新启动以后，都要先输对密码才能看到微信读书。
- 连续输错 5 次要等 30 秒，之后每再错一次等待时间翻倍，最多 1 小时；输对清零。
- 锁屏上的“回到 Kindle”不需要密码；Kindle 自带的锁屏密码 / 家长控制不受影响。
- 密码只以加盐哈希保存在 Mini 自己的私有目录里，不会出现在日志和诊断包中。
- **忘了密码**：点“回到 Kindle”，用 USB 连电脑，在 Kindle 存储的 `veradroid-mini` 文件夹里放一个名为 `reset-pin.txt` 的文件（内容随意），再进入 Mini（或从屏保醒来）即清除；装了 KUAL 的也可以点 **`VeraDroid Mini → 清除 Android 锁屏密码`**。

---

## 五、进阶：开启「开机直进微信读书」（Direct-Boot）

在 256 MB / 512 MB 老机型（KPW2 / KPW3 / KV / KO1）上，Kindle 原生桌面框架（`framework` / `cvm` / `kppmainapp`）自身就会吃掉 **80–110 MB** 宝贵物理内存。  
开启 **Direct-Boot** 后，Kindle 开机时会在 Amazon 原生桌面启动之前直接拉起 VeraDroid Mini 并进入微信读书，**把这 80–110 MB 物理内存完整释放给微信读书**！

### 开启方式（通过 SSH 或 KUAL 终端执行）
```sh
sh /mnt/base-us/veradroid-mini/direct-boot/enable-direct-boot.sh
```
重启 Kindle 后即可直接进入微信读书。

### 如何临时回到原生 Kindle？
- 在 `MiniPanel` 中点击 **「返回原生 Kindle」**（或运行 `sh /mnt/base-us/veradroid-mini/direct-boot/return-kindle.sh`），系统会自动写入一次性的 `boot-kindle-once` 标记并拉起原生 Kindle 书架；
- 连接电脑传书（USB 存储模式）时，先切回原生 Kindle 即可正常识别盘符。装了 KUAL 的也可以先点 **`VeraDroid Mini → 完全退出 VeraDroid Mini`**（运行中、已回到 Kindle 都能用），屏幕提示“已完全退出，可以放心插电脑”后再插线。

### 彻底关闭 Direct-Boot（恢复默认开机进原生 Kindle）
```sh
sh /mnt/base-us/veradroid-mini/direct-boot/disable-direct-boot.sh
```

### 三重防变砖安全机制（100% 可逆）
1. **开关文件控制**：仅当 `/mnt/base-us/veradroid-mini/direct-boot.on` 存在时才接管开机；插电脑删掉该文件即立刻恢复原生开机。
2. **连续失败自动熔断**：若 VeraDroid Mini 连续 2 次未能正常启动（`boot-fail-count >= 2`），引导脚本会自动禁用 Direct-Boot 并回退启动原生 Kindle，永不循环卡开机。
3. **一次性原生启动标记**：存在 `boot-kindle-once` 时本次跳过 Mini 直接进入原生 Kindle，并自动清除该标记。

---

## 六、常见问题（FAQ）

**Q1：安装时屏幕一直停在创建系统镜像，是不是卡死了？**  
A：不是。老机型 eMMC 写入速度较慢，安装器为防止抢占 I/O 触发 Kindle 看门狗重启，特意采用低优先级分块写入，创建 1280 MB 镜像约需 3–5 分钟，请耐心等待屏幕进度走完。

**Q2：启动后提示未检测到微信读书怎么办？**  
A：请确认已将微信读书 `.apk` 放入 Kindle 根目录的 `veradroid-mini-apks/`（或 `documents/veradroid-mini-apks/`），文件名以 `.apk` 结尾，再次点击「VeraDroid Mini」（`VeraDroid-Mini.sh`）即可自动安装。

**Q3：为什么在 VeraDroid Mini 里插数据线电脑识别不到 Kindle？**  
A：为了保护正在运行的系统镜像与数据安全，Android 容器运行期间会屏蔽 USB 大容量存储。请从顶部下拉 `MiniPanel` 点击返回原生 Kindle 后再连接电脑。

**Q4：微信读书在老机型上如何更流畅？**  
A：建议将常看书籍提前下载到本地后离线阅读，并关闭微信读书内置翻页动画；512 MB 及以下老机型强烈建议开启 **Direct-Boot 开机直进** 以释放原生框架占用的 80–110 MB 内存。

---

## 七、一键干净卸载

通过 `MiniPanel` 或 SSH 运行卸载脚本 `sh /mnt/base-us/veradroid-mini/boot/uninstall.sh`（书架不保留多余卸载入口，保持书库整洁）：
- 自动安全停止容器、卸载全部挂载点与 `vdswap.img`；
- 如已开启 Direct-Boot，自动清除 `/etc/upstart/veradroid-mini-boot.conf` 恢复原生开机；
- 删除 `/mnt/base-us/veradroid-mini`、`/mnt/base-us/veradroid-mini-sys.img` 与书架脚本，**不会影响原生 Kindle 书籍或完整版 VeraDroid**。
