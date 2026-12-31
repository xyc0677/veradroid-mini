package com.veradroid.mini;

import android.content.Context;
import android.content.SharedPreferences;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Calendar;
import java.util.Date;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;

/**
 * 面板“阅读与耗电统计”（功能清单 R16，反馈 #386）。数据只在本机：
 *  - 阅读时长由宿主记（host/boot/lib/readstat.sh）：/dev/kfb/reading.log 每行“开始时间(秒) 读了几秒”，
 *    /dev/kfb/reading.cur 是正在攒、还没写出去的一段。这里不起常驻服务、不轮询，只在打开统计时读一次。
 *    读到的新行按天并进 usage_stats（键和完整版 Stats 一样：read.yyyyMMdd.ms、read.total.ms、read.app.包名.*），
 *    宿主的记录截掉旧的也不丢；换成完整版时这份 usage_stats 可以直接带过去。
 *  - 耗电由宿主的电量记录算（energy.sh，/dev/kfb/battery.log，每行“秒 电量 充电0/1 run|frozen|saver”，最多 10 分钟一行），
 *    和完整版 R4 的算法一样：分读书 / 回到 Kindle / 休眠或屏保，两行隔了 25 分钟以上说明中间休眠了，充电和电量回升的段不算。
 */
final class ReadStats {
    private static final String P = "usage_stats";
    static String KFB = "/dev/kfb/";   // 测试里换成临时目录（tests/readstats_test.sh）
    private static final long MAX_CHUNK_S = 4 * 3600;   // 宿主最多 5 分钟一段；再大就是坏行
    private static final long MIN_EPOCH = 1500000000L;  // 时钟没对上（1970 年）记下的不要

    private ReadStats() { }

    private static String day(long ms) { return new SimpleDateFormat("yyyyMMdd", Locale.US).format(new Date(ms)); }

    static String dur(long s) {
        if (s < 60) return s > 0 ? "不到 1 分钟" : "0 分钟";
        long h = s / 3600, m = (s % 3600) / 60;
        return h > 0 ? h + " 小时" + (m > 0 ? " " + m + " 分" : "") : m + " 分钟";
    }

    /** 宿主的新记录并进 usage_stats（只并开始时间比上次大的行，重复打开不会重复加）。 */
    static void importLog(Context c, String pkg) {
        SharedPreferences sp = c.getSharedPreferences(P, Context.MODE_PRIVATE);
        long last = sp.getLong("mini.read.imported", 0);
        long max = last;
        HashMap<String, Long> acc = new HashMap<String, Long>();
        BufferedReader r = null;
        try {
            r = new BufferedReader(new FileReader(KFB + "reading.log"));
            String ln;
            while ((ln = r.readLine()) != null) {
                long[] v = parse(ln);
                if (v == null || v[0] <= last) continue;
                String d = day(v[0] * 1000L);
                long ms = v[1] * 1000L;
                add(acc, "read." + d + ".ms", ms);
                add(acc, "read.total.ms", ms);
                add(acc, "read.app." + pkg + "." + d + ".ms", ms);
                add(acc, "read.app." + pkg + ".total.ms", ms);
                if (v[0] > max) max = v[0];
            }
        } catch (Throwable ignored) {
        } finally {
            if (r != null) try { r.close(); } catch (Throwable ignored) { }
        }
        if (acc.isEmpty()) return;
        SharedPreferences.Editor e = sp.edit();
        for (Map.Entry<String, Long> en : acc.entrySet()) e.putLong(en.getKey(), sp.getLong(en.getKey(), 0) + en.getValue());
        String known = sp.getString("read.apps", "");
        if (!("," + known + ",").contains("," + pkg + ",")) e.putString("read.apps", known.length() == 0 ? pkg : known + "," + pkg);
        e.putLong("mini.read.imported", max);
        e.commit();
    }

    private static void add(HashMap<String, Long> m, String k, long ms) {
        Long cur = m.get(k);
        m.put(k, (cur != null ? cur : 0L) + ms);
    }

    static long[] parse(String ln) {
        if (ln == null) return null;
        String[] f = ln.trim().split("\\s+");
        if (f.length < 2) return null;
        try {
            long s = Long.parseLong(f[0]), n = Long.parseLong(f[1]);
            if (s < MIN_EPOCH || n <= 0 || n > MAX_CHUNK_S) return null;
            return new long[] { s, n };
        } catch (NumberFormatException ex) {
            return null;
        }
    }

    /** 正在攒的一段（还没写进 reading.log）：今天的数字要加上它。 */
    private static long[] pending() {
        BufferedReader r = null;
        try {
            r = new BufferedReader(new FileReader(KFB + "reading.cur"));
            return parse(r.readLine());
        } catch (Throwable ignored) {
            return null;
        } finally {
            if (r != null) try { r.close(); } catch (Throwable ignored) { }
        }
    }

    static String report(Context c, String pkg) {
        StringBuilder sb = new StringBuilder();
        try {
            synchronized (ReadStats.class) { importLog(c, pkg); }
            reading(c, sb);
        } catch (Throwable t) {
            sb.append("阅读时长：读不到记录\n");
        }
        sb.append('\n');
        try {
            battery(c, sb);
        } catch (Throwable t) {
            sb.append("耗电：读不到电量记录\n");
        }
        sb.append("\n数据只存在这台 Kindle 上。");
        return sb.toString();
    }

    private static void reading(Context c, StringBuilder sb) {
        SharedPreferences sp = c.getSharedPreferences(P, Context.MODE_PRIVATE);
        long now = System.currentTimeMillis();
        String today = day(now);
        long[] pend = pending();
        long pendS = pend != null && day(pend[0] * 1000L).equals(today) ? pend[1] : 0;
        long pendAll = pend != null ? pend[1] : 0;

        Calendar cal = Calendar.getInstance();
        cal.setTimeInMillis(now);
        String[] wk = { "周日", "周一", "周二", "周三", "周四", "周五", "周六" };
        long[] secs = new long[7];
        String[] labels = new String[7];
        long max = 0, week = 0;
        // 本周从周一算起
        int dow = cal.get(Calendar.DAY_OF_WEEK);
        int sinceMon = (dow + 5) % 7;
        for (int i = 0; i < 7; i++) {
            String d = day(cal.getTimeInMillis());
            secs[i] = sp.getLong("read." + d + ".ms", 0) / 1000L + (i == 0 ? pendS : 0);
            labels[i] = new SimpleDateFormat("MM-dd", Locale.US).format(cal.getTime()) + " " + (i == 0 ? "今天" : wk[cal.get(Calendar.DAY_OF_WEEK) - 1]);
            if (i <= sinceMon) week += secs[i];
            if (secs[i] > max) max = secs[i];
            cal.add(Calendar.DAY_OF_MONTH, -1);
        }
        long last7 = 0;
        for (long s : secs) last7 += s;
        long total = sp.getLong("read.total.ms", 0) / 1000L + pendAll;

        sb.append("【阅读时长】\n");
        sb.append("今天 ").append(dur(secs[0])).append(" · 本周 ").append(dur(week)).append('\n');
        sb.append("最近 7 天 ").append(dur(last7)).append("，平均每天 ").append(dur(last7 / 7)).append('\n');
        for (int i = 0; i < 7; i++) {
            sb.append(labels[i]).append("  ");
            int bars = max > 0 ? (int) Math.round(secs[i] * 10.0 / max) : 0;
            if (secs[i] > 0 && bars == 0) bars = 1;
            for (int k = 0; k < bars; k++) sb.append('—');
            sb.append(bars > 0 ? " " : "").append(dur(secs[i])).append('\n');
        }
        // 近 4 周（每周从周一起）
        sb.append("近 4 周：");
        Calendar w = Calendar.getInstance();
        w.setTimeInMillis(now);
        w.add(Calendar.DAY_OF_MONTH, -sinceMon);
        for (int k = 0; k < 4; k++) {
            long ws = 0;
            Calendar d = (Calendar) w.clone();
            for (int i = 0; i < 7; i++) {
                if (k == 0 && i > sinceMon) break;
                ws += sp.getLong("read." + day(d.getTimeInMillis()) + ".ms", 0) / 1000L;
                d.add(Calendar.DAY_OF_MONTH, 1);
            }
            if (k == 0) ws += pendS;
            sb.append(k == 0 ? "本周 " : (k == 1 ? " · 上周 " : " · " + k + " 周前 ")).append(dur(ws));
            w.add(Calendar.DAY_OF_MONTH, -7);
        }
        sb.append('\n');
        sb.append("累计 ").append(dur(total)).append('\n');
        if (total == 0) sb.append("（在阅读应用里翻页后开始记录；5 分钟不碰屏幕、回到 Kindle、休眠时不算）\n");
    }

    // ------------------------------------------------------------------ 耗电

    private static void battery(Context c, StringBuilder sb) {
        sb.append("【耗电】\n");
        try {
            Map<String, String> st = KfbBridge.readStatus(c);
            String b = st.get("battery");
            if (b != null && b.trim().length() > 0) {
                sb.append("当前电量 ").append(b.trim()).append('%');
                if ("1".equals(st.get("charging"))) sb.append("，正在充电");
                String dr = st.get("batdrain");
                String mins = st.get("batmins");
                if (dr != null && mins != null) sb.append("，这次开机（或上次充电）以来约 ").append(dr.trim()).append("% / 小时");
                sb.append('\n');
            }
        } catch (Throwable ignored) { }
        ArrayList<long[]> rows = new ArrayList<long[]>();
        BufferedReader r = null;
        try {
            r = new BufferedReader(new FileReader(KFB + "battery.log"));
            String ln;
            while ((ln = r.readLine()) != null) {
                long[] v = parseBat(ln);
                if (v != null) rows.add(v);
            }
        } catch (Throwable e) {
            sb.append("还没有电量记录（Mini 用一段时间后才有）\n");
            return;
        } finally {
            if (r != null) try { r.close(); } catch (Throwable ignored) { }
        }
        long now = System.currentTimeMillis() / 1000L;
        long[][] d24 = audit(rows, now - 86400);
        long[][] d7 = audit(rows, now - 7 * 86400);
        String[] names = { "读书时", "回到 Kindle 时", "休眠 / 屏保时" };
        boolean any = false;
        sb.append("过去 24 小时（不算充电）：\n");
        for (int k = 0; k < 3; k++) {
            if (d24[1][k] < 600) continue;
            any = true;
            sb.append(names[k]).append(' ').append(dur(d24[1][k])).append("，掉了 ").append(d24[0][k]).append('%');
            if (d24[1][k] >= 3600) sb.append("，每小时约 ").append(rate(d24, k)).append('%');
            sb.append('\n');
        }
        if (!any) sb.append("没有不插电的记录\n");
        StringBuilder w = new StringBuilder();
        for (int k = 0; k < 3; k++) {
            if (d7[1][k] < 3600) continue;
            w.append(w.length() > 0 ? " · " : "").append(names[k].replace("时", "")).append(' ').append(rate(d7, k)).append('%');
        }
        if (w.length() > 0) sb.append("近 7 天每小时掉电：").append(w).append('\n');
        // 提示（门槛和完整版 R4 一样）
        double sleepRate = d24[1][2] >= 7200 ? d24[0][2] * 3600.0 / d24[1][2] : 0;
        double runRate = d24[1][0] >= 3600 ? d24[0][0] * 3600.0 / d24[1][0] : 0;
        if (sleepRate > 1.0) sb.append("休眠时耗电偏高（正常每小时不到 0.5%）：休眠时 Android 是冻住的，多半是 Wi-Fi 没断或 Kindle 自己在同步，可以试试飞行模式\n");
        else if (d24[1][2] >= 7200) sb.append("休眠时耗电正常\n");
        if (runRate > 5.0) sb.append("读书时耗电偏快：可以调低背光\n");
    }

    private static String rate(long[][] d, int k) {
        return String.format(Locale.US, "%.1f", d[0][k] * 3600.0 / d[1][k]);
    }

    static long[] parseBat(String ln) {
        if (ln == null) return null;
        String[] f = ln.trim().split("\\s+");
        if (f.length < 4) return null;
        try {
            int st = "run".equals(f[3]) ? 0 : "frozen".equals(f[3]) ? 1 : 2;
            return new long[] { Long.parseLong(f[0]), Integer.parseInt(f[1]), Integer.parseInt(f[2]), st };
        } catch (NumberFormatException e) {
            return null;
        }
    }

    /** {掉了几个百分点[3], 秒数[3]}，下标 0 读书 / 1 回到 Kindle / 2 休眠或屏保。 */
    static long[][] audit(java.util.List<long[]> rows, long from) {
        long[] drop = new long[3], secs = new long[3];
        for (int i = 1; i < rows.size(); i++) {
            long[] a = rows.get(i - 1), b = rows.get(i);
            if (b[0] < from || a[0] < from - 3600) continue;
            if (a[2] == 1 || b[2] == 1) continue;              // 充电
            long dt = b[0] - a[0];
            long dp = a[1] - b[1];
            if (dt <= 0 || dt > 3 * 86400 || dp < 0) continue;  // 时间回拨 / 电量回升
            int st = dt > 1500 ? 2 : (int) a[3];
            drop[st] += dp; secs[st] += dt;
        }
        return new long[][] { drop, secs };
    }
}
