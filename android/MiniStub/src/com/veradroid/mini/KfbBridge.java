package com.veradroid.mini;

import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.BatteryManager;
import android.os.Process;
import android.util.Log;
import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ThreadFactory;

final class KfbBridge {
    private static final String TAG = "KfbBridge";
    static final String DEFAULT_SINGLE_APP = "com.tencent.weread.eink";

    private static final File KFB_DIR = new File("/dev/kfb");
    private static final File HOME_DIR = new File(KFB_DIR, "home");
    private static final File CTL_DIR = new File(KFB_DIR, "ctl");
    private static final File SETTINGS_FILE = new File(KFB_DIR, "settings");
    private static final File STATUS_FILE = new File(CTL_DIR, "status");
    private static final File CMD_FIFO = new File(CTL_DIR, "cmd");
    private static final File DIAG_RES_FILE = new File(CTL_DIR, "diag.res");
    private static final File UPDATE_RES_FILE = new File(CTL_DIR, "mini-update.result");
    private static final File CLEAN_RES_FILE = new File(CTL_DIR, "mini-clean.result");
    private static final File BACK_FILE = new File(CTL_DIR, "mini-back");
    private static final File FONTS_FILE = new File(CTL_DIR, "fonts");   // 系统字体候选（宿主 sysfont_list，#424）

    private static final ExecutorService SENDER = Executors.newSingleThreadExecutor(new ThreadFactory() {
        @Override
        public Thread newThread(Runnable r) {
            Thread t = new Thread(r, "kfb-sender");
            t.setDaemon(true);
            return t;
        }
    });

    private KfbBridge() {}

    static Map<String, String> readSettings() {
        return readKv(SETTINGS_FILE);
    }

    static Map<String, String> readKvFile(File f) {
        return readKv(f);
    }

    static Map<String, String> readStatus() {
        return readKv(STATUS_FILE);
    }

    static long getDiagResultMtime() {
        return DIAG_RES_FILE.isFile() ? DIAG_RES_FILE.lastModified() : 0L;
    }

    static String readDiagResult() {
        if (!DIAG_RES_FILE.isFile() || !DIAG_RES_FILE.canRead()) return null;
        byte[] b = readBytes(DIAG_RES_FILE, 4096);
        if (b == null || b.length == 0) return null;
        String s = new String(b, StandardCharsets.UTF_8).trim();
        return s.isEmpty() ? null : s;
    }

    static long getUpdateResultMtime() {
        return UPDATE_RES_FILE.isFile() ? UPDATE_RES_FILE.lastModified() : 0L;
    }

    static String readUpdateResult() {
        if (!UPDATE_RES_FILE.isFile() || !UPDATE_RES_FILE.canRead()) return null;
        byte[] b = readBytes(UPDATE_RES_FILE, 4096);
        if (b == null || b.length == 0) return null;
        String s = new String(b, StandardCharsets.UTF_8).trim();
        return s.isEmpty() ? null : s;
    }

    static long getCleanResultMtime() {
        return CLEAN_RES_FILE.isFile() ? CLEAN_RES_FILE.lastModified() : 0L;
    }

    static String readCleanResult() {
        if (!CLEAN_RES_FILE.isFile() || !CLEAN_RES_FILE.canRead()) return null;
        byte[] b = readBytes(CLEAN_RES_FILE, 4096);
        if (b == null || b.length == 0) return null;
        String s = new String(b, StandardCharsets.UTF_8).trim();
        return s.isEmpty() ? null : s;
    }

    /** #675：系统盘里能还给 Kindle 的 MB（宿主清完缓存时算的），没有就是 0。 */
    static int readGiveBackMb() {
        if (!BACK_FILE.isFile() || !BACK_FILE.canRead()) return 0;
        byte[] b = readBytes(BACK_FILE, 16);
        if (b == null) return 0;
        try {
            return Math.max(0, Integer.parseInt(new String(b, StandardCharsets.UTF_8).trim()));
        } catch (NumberFormatException e) {
            return 0;
        }
    }

    static long getFontsMtime() {
        return FONTS_FILE.isFile() ? FONTS_FILE.lastModified() : 0L;
    }

    static String readFonts() {
        if (!FONTS_FILE.isFile() || !FONTS_FILE.canRead()) return null;
        byte[] b = readBytes(FONTS_FILE, 32768);
        return b == null ? null : new String(b, StandardCharsets.UTF_8);
    }

    static Map<String, String> readStatus(Context ctx) {
        Map<String, String> st = readKv(STATUS_FILE);
        if (ctx != null) {
            try {
                Intent b = ctx.getApplicationContext().registerReceiver(
                        null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
                if (b != null && b.getBooleanExtra(BatteryManager.EXTRA_PRESENT, true)) {
                    int lv = b.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
                    int sc = b.getIntExtra(BatteryManager.EXTRA_SCALE, 100);
                    if (lv >= 0 && sc > 0) {
                        int pct = Math.min(100, lv * 100 / sc);
                        int bs = b.getIntExtra(BatteryManager.EXTRA_STATUS, -1);
                        boolean chg = (bs == BatteryManager.BATTERY_STATUS_CHARGING
                                || (bs == BatteryManager.BATTERY_STATUS_FULL
                                && b.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0));
                        String hostBat = st.get("battery");
                        int hostPct = -1;
                        if (hostBat != null) {
                            try { hostPct = Integer.parseInt(hostBat.trim()); } catch (Exception ignored) {}
                        }
                        // Prefer fresh host powerd battery when available (>0); otherwise use Android healthd.
                        if (hostPct <= 0 && pct > 0) {
                            st.put("battery", String.valueOf(pct));
                            st.put("charging", chg ? "1" : "0");
                        } else if (!st.containsKey("battery")) {
                            st.put("battery", String.valueOf(pct));
                            st.put("charging", chg ? "1" : "0");
                        }
                    }
                }
            } catch (Throwable ignored) {
            }
        }
        return st;
    }

    static String getSingleApp(Map<String, String> settings) {
        String pkg = settings.get("SINGLE_APP");
        if (pkg == null) return DEFAULT_SINGLE_APP;
        pkg = pkg.trim();
        if (pkg.isEmpty() || "none".equals(pkg)) return DEFAULT_SINGLE_APP;
        return pkg;
    }

    static void sendCmd(final String cmd) {
        if (cmd == null || cmd.trim().isEmpty()) return;
        SENDER.execute(new Runnable() {
            @Override
            public void run() {
                writeCmd(cmd.trim());
            }
        });
    }

    static void applySetting(final String key, final String value) {
        if (key == null || value == null) return;
        final String line = key + "=" + value + "\n";
        SENDER.execute(new Runnable() {
            @Override
            public void run() {
                if (writeSettingsLine(line)) {
                    writeCmd("apply");
                } else {
                    Log.w(TAG, "applySetting failed to write settings.new for " + key);
                }
            }
        });
    }

    private static synchronized boolean writeSettingsLine(String line) {
        // /dev/kfb/ctl is 0755 root:root; /dev/kfb/home is 0700 owned by com.veradroid.mini.
        File target = (HOME_DIR.isDirectory() && HOME_DIR.canWrite())
                ? new File(HOME_DIR, "settings.new")
                : new File(CTL_DIR, "settings.new");
        String pending = "";
        if (target.isFile()) {
            byte[] prev = readBytes(target, 65536);
            if (prev != null && prev.length > 0) {
                pending = new String(prev, StandardCharsets.UTF_8);
                if (!pending.endsWith("\n")) pending += "\n";
            }
        }
        byte[] data = (pending + line).getBytes(StandardCharsets.UTF_8);
        return writeAtomic(target, data);
    }

    private static boolean writeAtomic(File target, byte[] data) {
        File parent = target.getParentFile();
        if (parent == null) return false;
        File tmp = new File(parent, target.getName() + ".tmp." + Process.myPid() + "." + System.nanoTime());
        FileOutputStream fos = null;
        boolean ok = false;
        try {
            fos = new FileOutputStream(tmp);
            fos.write(data);
            fos.flush();
            ok = true;
        } catch (Throwable e) {
            Log.w(TAG, "writeAtomic(" + target.getPath() + ") failed: " + e);
            return false;
        } finally {
            if (fos != null) {
                try { fos.close(); } catch (Throwable ignored) {}
            }
            if (!ok) tmp.delete();
        }
        if (!tmp.renameTo(target)) {
            tmp.delete();
            return false;
        }
        return true;
    }

    private static boolean writeCmd(String line) {
        byte[] b = (line + "\n").getBytes(StandardCharsets.UTF_8);
        FileOutputStream fos = null;
        try {
            fos = new FileOutputStream(CMD_FIFO);
            fos.write(b);
            fos.flush();
            return true;
        } catch (Throwable t) {
            Log.w(TAG, "writeCmd(" + line + ") failed: " + t);
            return false;
        } finally {
            if (fos != null) {
                try { fos.close(); } catch (Throwable ignored) {}
            }
        }
    }

    private static byte[] readBytes(File file, int maxLen) {
        FileInputStream fis = null;
        try {
            fis = new FileInputStream(file);
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[1024];
            int n;
            while ((n = fis.read(buf)) > 0) {
                out.write(buf, 0, n);
                if (out.size() >= maxLen) break;
            }
            return out.toByteArray();
        } catch (Exception ignored) {
            return null;
        } finally {
            if (fis != null) {
                try { fis.close(); } catch (Exception ignored) {}
            }
        }
    }

    private static Map<String, String> readKv(File file) {
        Map<String, String> map = new HashMap<String, String>();
        if (!file.isFile() || !file.canRead()) return map;
        BufferedReader br = null;
        try {
            br = new BufferedReader(new InputStreamReader(new FileInputStream(file), StandardCharsets.UTF_8));
            String line;
            while ((line = br.readLine()) != null) {
                int eq = line.indexOf('=');
                if (eq <= 0) continue;
                String k = line.substring(0, eq).trim();
                String v = line.substring(eq + 1).trim();
                if (!k.isEmpty()) map.put(k, v);
            }
        } catch (Exception ignored) {
        } finally {
            if (br != null) {
                try { br.close(); } catch (Exception ignored) {}
            }
        }
        return map;
    }
}
