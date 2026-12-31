# VeraDroid Mini — Architecture

VeraDroid Mini is a **100% standalone, single-app Micro-AOSP runtime** for Kindle e-readers, engineered specifically for memory-constrained **256 MB and 512 MB** devices (KPW2, KPW3, KV, KPW4, KT4, Oasis 1/2/3) while remaining compatible with newer 1 GB+ Kindles (PW5/6/7, KT5/6/7, Scribe, Colorsoft).

---

## 1. Design Goals

1. **Zero Resident Launcher Overhead**: Replace the full `VeraHome` launcher (`-6.1 MB` disk, `-24.5 MB` PSS RAM) with `MiniStub.apk` (`~13 KB`, `com.veradroid.mini`), a `Theme.NoDisplay` `CATEGORY_HOME` trampoline that launches `SINGLE_APP` and immediately calls `finish()` (`0 MB` resident RAM).
2. **Micro-AOSP Rootfs**: Strip unused providers and daemons (`VeraHome`, `MediaProvider`, `DownloadProvider`, `WallpaperBackup`, `HTMLViewer`, `BackupRestoreConfirmation`, `StatementService`, `Bluetooth`, CTS shims, non-`en-us` hyphenation data, audio assets) and disable boot animation / strict mode / oversized logd buffers.
3. **100% Isolation from Full VeraDroid**: Separate filesystem paths, system image, runtime directory, and bookshelf entry so users can install or test Mini alongside full VeraDroid without overwriting data or settings.

---

## 2. Memory Budget

### 512 MB Standard Mode (KPW3 / KPW4 / KV / KT4 / Oasis 1·2·3)

| Layer / Component | Resident Physical RAM (approx.) | Notes |
| --- | ---: | --- |
| Linux kernel + Kindle frozen base (`powerd`/`wifid`/`lipc`) | ~95 MB | Kindle UI frozen (`KINDLE_UI=freeze`), 0.13s resume |
| Micro-AOSP core (`init`, `servicemanager`, `surfaceflinger`, `system_server`) | ~110 MB | `ro.vd.mini=1`, `ro.logd.size=16K`, `SINGLE_APP_AUDIO=0` |
| `MiniStub` (`com.veradroid.mini`) | **0 MB** | `KioskActivity` (`Theme.NoDisplay`) finishes immediately; `MiniPanelActivity` only lives while open |
| Target reading app (e.g. `com.tencent.weread.eink`) | ~160–220 MB | Protected via `vdkeep` + `oom_score_adj=-500` |
| Page cache + zram0 compressed backing | ~80–120 MB | Absorbs cold pages & ART dex/vdex spikes |
| **Total Peak Working Set** | **~445–512 MB** | Comfortably fits in 512 MB with `zram0` + `128 MB` disk swap fallback |

### 512 MB: Kindle UI parked, not stopped (`KINDLE_UI=park`, perf/kui-freeze)

On 512 MB devices (`> KUI_PARK_MIN_KB`, default 350000 kB) with a memory cgroup, `KINDLE_UI=auto` now resolves to **park**
instead of stop: the Java framework (`cvm`) keeps running (powerd must be able to query it), the library app is SIGSTOPped,
and both plus `pillowd` go into the memory cgroup `vdkui` (swappiness 100, soft limit 0). Once zram is on, the group is
squeezed once to 16 MB resident; the rest lives compressed in zram. Returning to Kindle only moves them back and resumes them.

PW5 emulator (pw5-51621, 512 MB, WeRead in front), Mini 0.4.x boot scripts:

| | stop (before) | park (after) |
| --- | ---: | ---: |
| return to Kindle -> library app answers | 161 / 182 / 214 s | 6.8 / 7.7 / 10.2 s |
| return -> KPP_HOME requested | — | 10.7 / 11.7 s |
| MemAvailable, Android in front | 294–302 MB | 238–250 MB |
| zram RAM / swap used, Android in front | 21–26 MB / 80–87 MB | 59–61 MB / 182–193 MB |
| power key -> screenSaver (Android in front) | 0.3 s | 1.9–4.2 s |
| OOM / LMK kills | 0 | 0 |

`KUI_PARK=0` (or `KINDLE_UI=stop`) restores the old behaviour; 256 MB devices always stop.

### 256 MB Extreme Mode (KPW2 / Early 256 MB Devices)

When total RAM is `<= 350 MB`, `KINDLE_UI=auto` automatically activates **256 MB Extreme Mode**:

1. **Stop Kindle Native UI (`KINDLE_UI=stop`)**: Stops Amazon's Java framework (`framework` / `pillow` / `booklet`) while Mini is active, reclaiming **50–80 MB of real physical RAM** (only `powerd`, `wifid`, and `lipc` stay alive). Returning to Kindle restarts the native UI cleanly.
2. **Single-Page & 16-bit Display Pipeline**: `KFB_ONEPAGE=1`, `KFB_RGB565=1`, `KFB_Y8=1`, `KFB_HWC=1` cut framebuffer/surface memory by 50–75%.
3. **No Audio/Media Daemons**: `SINGLE_APP_AUDIO=0` keeps `audioserver`, `mediaserver`, and `drmserver` stopped.
4. **Target App Pinning**: The single reading app process receives `oom_score_adj=-500` and `vdkeep` protection so `lmkd` never evicts the active reader during page turns or chapter loads.
5. **Aggressive Swap Backing**: `zram0` (`prio=100`) + `192 MB` disk `vdswap.img` (`prio=10`) prevents OOM kills during cold startup and ART compilation.

---

## 3. Tiered Swap Architecture

VeraDroid Mini uses a **two-tier priority swap hierarchy** so hot anonymous pages stay in compressed RAM while cold pages spill gracefully to flash only under extreme pressure:

| Tier | Device | Priority | Size Policy (`SWAPFILE_MB=auto`) | Purpose |
| --- | --- | ---: | --- | --- |
| **Tier 1 (Fast)** | `/dev/block/zram0` | **`100`** | `ZRAM_MB=auto` (256–512 MB compressed) | Absorbs working-set spikes in RAM with zero flash wear |
| **Tier 2 (Fallback)** | `/mnt/base-us/system/veradroid-mini/vdswap.img` | **`10`** | `<350 MB` RAM → `192 MB`<br>`<600 MB` RAM → `128 MB`<br>`>=600 MB` RAM → `0 MB` (disabled) | Safety net against OOM kills during heavy APK/book loads |

Because Linux swaps to the highest-priority device first, `vdswap.img` (`prio=10`) remains virtually untouched during normal reading and only absorbs cold pages when `zram0` (`prio=100`) is saturated.

---

## 4. `MiniStub` (`com.veradroid.mini`) & Host Protocol

`MiniStub.apk` (`<100 KB`, built without modifying AOSP `src/`) provides two minimal activities and **zero** background services, broadcast receivers, or `android:persistent` flags:

- **`KioskActivity`** (`MAIN` + `CATEGORY_HOME` + `CATEGORY_DEFAULT`, `Theme.NoDisplay`, `excludeFromRecents=true`):
  - Reads `SINGLE_APP` from `/dev/kfb/settings` (fallback: `com.tencent.weread.eink`).
  - Launches it via `PackageManager.getLaunchIntentForPackage(pkg)` with `FLAG_ACTIVITY_NEW_TASK` and calls `finish()`.
  - If the target APK is not installed yet, opens `InstallPromptActivity` (`请通过 USB/网页安装微信读书 APK` + button to open `MiniPanelActivity` + retry button) and finishes itself.
- **`MiniPanelActivity`** (exported, invoked by top-edge swipe via host `action.sh` → `am start -n com.veradroid.mini/.MiniPanelActivity`):
  - High-contrast black-on-white e-ink floating bar with zero animations:
    - **全刷清残影**: writes `clear` to `/dev/kfb/ctl/cmd` (`epd_send FULL`).
    - **清晰 / 均衡 / 极速**: writes `KFB_SMOOTH=3|2|4` to `/dev/kfb/ctl/settings.new` + `apply` to `/dev/kfb/ctl/cmd`.
    - **对比度 - / +**: steps `KFB_CONTRAST` (`1.0–2.5`, step `0.1`) via `settings.new` + `apply`.
    - **Wi-Fi 开关**: reads `wifi=0|1` from `/dev/kfb/ctl/status`, writes `wifi 0|1` to `/dev/kfb/ctl/cmd`.
    - **自动重力翻转**: shown only when `ACCEL_HW=1` in `/dev/kfb/settings`; toggles `KFB_AUTO_ROTATE=0|1`.
    - **重新打开阅读应用**: relaunches `SINGLE_APP`.
    - **返回 Kindle 书架**: writes `exit` to `/dev/kfb/ctl/cmd`.

---

## 5. Coexistence with Full VeraDroid

VeraDroid Mini shares **zero mutable paths** with full VeraDroid:

| Resource | Full VeraDroid | VeraDroid Mini |
| --- | --- | --- |
| Install directory | `/mnt/base-us/veradroid/` | `/mnt/base-us/veradroid-mini/` |
| System image | `/mnt/base-us/veradroid-sys.img` | `/mnt/base-us/veradroid-mini-sys.img` |
| User data & config | `/mnt/base-us/system/veradroid/` | `/mnt/base-us/system/veradroid-mini/` |
| Runtime tmpfs | `/dev/shm/veradroid/` | `/dev/shm/veradroid-mini/` |
| Bookshelf entry | `/mnt/us/documents/VeraDroid.sh` | `/mnt/us/documents/VeraDroid-Mini.sh` |

At launch, `mini-start.sh` checks whether full VeraDroid is currently active (`/dev/shm/veradroid/pid`) and cleanly stops or refuses concurrent execution so both environments never contend for `/dev/fb0`, input devices, or loop mounts.
