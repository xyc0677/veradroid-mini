// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.security.SecureRandom;
import java.util.Properties;

import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.PBEKeySpec;

/**
 * 锁屏密码（反馈 #395）的存储和核对，只用纯 Java（tests/pinlock_test.sh 在电脑上直接跑）。界面在 PinLockService。
 *
 * 存什么：随机 16 字节盐 + PBKDF2-HmacSHA1（10000 轮）的结果，从不存密码本身，也从不写日志。
 * 存在哪：本应用的设备加密区私有目录（/data/user_de/0/com.veradroid.mini/files/pin.conf，0600），别的应用读不到；
 * 诊断包只收 data/data 的目录大小，不收这里的文件。
 * 输错：连续错 5 次等 30 秒，之后每再错一次翻倍（1 分钟、2 分钟……），最多 1 小时；输对才清零。次数和到期时间也在文件里，
 * 重启 Android、进程被杀都不清零。4 位密码一万个组合，照这个速度试完要一年以上。
 */
class PinStore {
    static final int MIN = 4, MAX = 6, TRIES = 5;
    static final long WAIT_MS = 30000L, WAIT_MAX_MS = 3600000L;
    private static final int ITER = 10000;

    private final File file;
    private final Properties p = new Properties();

    PinStore(File file) {
        this.file = file;
        load();
    }

    /** 测试里换成假时钟 */
    long now() { return System.currentTimeMillis(); }

    private void load() {
        p.clear();
        if (!file.isFile()) return;
        FileInputStream in = null;
        try { in = new FileInputStream(file); p.load(in); } catch (Throwable ignored) { p.clear(); }
        finally { if (in != null) try { in.close(); } catch (Throwable ignored) { } }
    }

    private boolean save() {
        File dir = file.getParentFile();
        if (dir != null && !dir.isDirectory()) dir.mkdirs();
        File tmp = new File(file.getPath() + ".tmp");
        FileOutputStream out = null;
        try {
            out = new FileOutputStream(tmp);
            p.store(out, null);
            out.getFD().sync();
            out.close();
            out = null;
            tmp.setReadable(false, false); tmp.setReadable(true, true);
            tmp.setWritable(false, false); tmp.setWritable(true, true);
            return tmp.renameTo(file);
        } catch (Throwable e) {
            tmp.delete();
            return false;
        } finally {
            if (out != null) try { out.close(); } catch (Throwable ignored) { }
        }
    }

    static boolean valid(String pin) {
        if (pin == null || pin.length() < MIN || pin.length() > MAX) return false;
        for (int i = 0; i < pin.length(); i++) { char c = pin.charAt(i); if (c < '0' || c > '9') return false; }
        return true;
    }

    boolean enabled() { return p.getProperty("hash") != null && p.getProperty("salt") != null; }

    /** 设的密码有几位（键盘输够这么多位就直接核对，不用点“确定”）；没设 0 */
    int len() { return num("len", 0); }

    int fails() { return num("fails", 0); }

    /** 什么时候设的密码（毫秒）：比这早的宿主请求文件是设密码之前留下的，不算 */
    long since() { return numL("since", 0); }

    /**
     * 宿主写的请求文件（mtime 毫秒）要不要算：比设密码早的、已经处理过的都不算。收请求（ctlack）是异步的，
     * 万一没收掉，也不会每次回桌面都重锁一遍。
     */
    boolean fresh(long mtime) {
        return mtime > 0 && mtime + 2000 >= since() && mtime > numL("seen", 0);
    }

    /** 记下处理过的请求文件的 mtime */
    void seen(long mtime) {
        if (mtime <= numL("seen", 0)) return;
        p.setProperty("seen", String.valueOf(mtime));
        save();
    }

    /** 设新密码（调用方先核对过旧密码）。session 非空 = 这次开机已经算解锁过。 */
    boolean set(String pin, String session) {
        if (!valid(pin)) return false;
        byte[] salt = new byte[16];
        new SecureRandom().nextBytes(salt);
        String h = hash(pin, salt);
        if (h == null) return false;
        p.clear();
        p.setProperty("salt", hex(salt));
        p.setProperty("hash", h);
        p.setProperty("len", String.valueOf(pin.length()));
        p.setProperty("since", String.valueOf(now()));
        if (session != null) p.setProperty("unlocked", session);
        return save();
    }

    /** 关掉密码 / 忘了密码被清掉 */
    boolean clear() {
        p.clear();
        file.delete();
        new File(file.getPath() + ".tmp").delete();
        return !file.exists();
    }

    /** 第 f 次连续输错以后要等多久：不到 5 次不等；第 5 次 30 秒，之后每多错一次翻倍，最多 1 小时。 */
    static long lockoutMs(int f) {
        if (f < TRIES) return 0;
        int k = Math.min(f - TRIES, 7);
        return Math.min(WAIT_MS << k, WAIT_MAX_MS);
    }

    /** 还要等多久（毫秒）。时钟被往回拨时最多只等这一档的时长，不会被“锁”上几年。 */
    long waitMs() {
        long until = numL("until", 0), t = now();
        if (until <= t) return 0;
        return Math.min(until - t, Math.max(WAIT_MS, lockoutMs(fails())));
    }

    /** 对：错误次数清零、记下这次开机已解锁；错：记一次（满 5 次开始等）。等待中一律算错、不去比对。没设密码算对。 */
    boolean check(String pin, String session) {
        if (!enabled()) return true;
        if (waitMs() > 0) return false;
        String got = valid(pin) ? hash(pin, unhex(p.getProperty("salt"))) : null;
        if (got != null && slowEquals(got, p.getProperty("hash"))) {
            p.setProperty("fails", "0");
            p.remove("until");
            if (session != null) p.setProperty("unlocked", session);
            save();
            return true;
        }
        int f = fails() + 1;
        p.setProperty("fails", String.valueOf(f));
        long w = lockoutMs(f);
        if (w > 0) p.setProperty("until", String.valueOf(now() + w));
        save();
        return false;
    }

    /** 这次开机（session）已经输对过：被杀重启的服务不再重锁；冷启动 session 必变，要重新输。 */
    boolean unlockedIn(String session) { return session != null && session.equals(p.getProperty("unlocked")); }

    /** 盖上锁屏时调：被杀重启以后也还是锁着 */
    void markLocked() {
        if (p.getProperty("unlocked") == null) return;
        p.remove("unlocked");
        save();
    }

    /** “30 秒” / “4 分钟” / “1 小时” */
    static String waitText(long ms) {
        long s = (ms + 999) / 1000;
        if (s < 60) return s + " 秒";
        long m = (s + 59) / 60;
        return m < 60 ? m + " 分钟" : "1 小时";
    }

    private int num(String k, int d) {
        try { return Integer.parseInt(p.getProperty(k, String.valueOf(d)).trim()); } catch (Throwable e) { return d; }
    }

    private long numL(String k, long d) {
        try { return Long.parseLong(p.getProperty(k, String.valueOf(d)).trim()); } catch (Throwable e) { return d; }
    }

    static String hash(String pin, byte[] salt) {
        if (salt == null || salt.length == 0) return null;
        try {
            SecretKeyFactory f = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA1");
            return hex(f.generateSecret(new PBEKeySpec(pin.toCharArray(), salt, ITER, 256)).getEncoded());
        } catch (Throwable e) {
            return null;
        }
    }

    private static boolean slowEquals(String a, String b) {
        if (a == null || b == null || a.length() != b.length()) return false;
        int d = 0;
        for (int i = 0; i < a.length(); i++) d |= a.charAt(i) ^ b.charAt(i);
        return d == 0;
    }

    static String hex(byte[] b) {
        StringBuilder s = new StringBuilder(b.length * 2);
        for (byte x : b) { s.append(Character.forDigit((x >> 4) & 15, 16)); s.append(Character.forDigit(x & 15, 16)); }
        return s.toString();
    }

    /** 文件被改坏：返回空数组，核对失败而不是崩溃 */
    static byte[] unhex(String s) {
        if (s == null || (s.length() & 1) != 0) return new byte[0];
        byte[] b = new byte[s.length() / 2];
        for (int i = 0; i < b.length; i++) {
            int hi = Character.digit(s.charAt(2 * i), 16), lo = Character.digit(s.charAt(2 * i + 1), 16);
            if (hi < 0 || lo < 0) return new byte[0];
            b[i] = (byte) ((hi << 4) | lo);
        }
        return b;
    }
}
