// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import android.app.Dialog;
import android.os.Handler;
import android.os.SystemClock;
import android.text.InputType;
import android.widget.EditText;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.InputStreamReader;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * 面板里选 Wi-Fi（#734）：搜附近的网络 → 点一个 → 要密码就输入 → 等结果。不用先回 Kindle 设置里连。
 * 活都是宿主干的（host/boot/lib/cmd.sh 的 wifiscan / wificonnect，走 Kindle 自己的 wifid）；连不上时宿主会退回原来的网络。
 * 网络名以 UTF-8 十六进制发；密码不走命令通道（谁都能写、会进日志），用 HostReq 的 wifipsk 交给宿主，宿主用完就删。
 */
final class MiniWifi {
    private static final String CTL = "/dev/kfb/ctl/", OUT = "/dev/kfb/wa/";
    private static final int SCAN_MS = 20000, CONNECT_MS = 100000, PSK_MS = 15000;

    private final MiniPanelActivity a;
    private final Handler h = new Handler();
    private Dialog cur;        // 现在开着的那个框
    private int gen;           // 换了框 / 取消以后，旧的轮询作废

    MiniWifi(MiniPanelActivity a) { this.a = a; }

    /** wifiOn：面板上现在显示的开关状态 */
    void open(boolean wifiOn) {
        if (wifiOn) { scan(0); return; }
        put(new InkUi.Builder(a).title("Wi-Fi 是关着的").message("打开 Wi-Fi，再搜索附近的网络？")
                .negative("取消", null)
                .positive("打开并搜索", new Runnable() { @Override public void run() {
                    a.wifiTurnedOn();
                    KfbBridge.sendCmd("wifi 1");
                    scan(6000);          // 网卡起来要几秒，马上搜是空的
                } }));
    }

    void cancel() {
        gen++;
        h.removeCallbacksAndMessages(null);
        if (cur != null) { try { cur.dismiss(); } catch (Throwable ignored) { } cur = null; }
    }

    private void put(InkUi.Builder b) {
        cancel();
        cur = b.show();
        a.holdIdleWhile(cur);
        // 上一个框的“关掉了”通知排在后面才到，会把面板的 45 秒自动关闭重新打开：等它到了再停一次
        h.post(new Runnable() { @Override public void run() { if (cur != null && cur.isShowing()) a.holdIdleWhile(cur); } });
    }

    private interface Done { void done(boolean ok); }

    /** 等宿主写好 file（修改时间和 old 不同），最多 ms；框被关掉就不等了 */
    private void waitFile(final File file, final long old, final long ms, final Done d) {
        final int g = gen;
        final long end = SystemClock.uptimeMillis() + ms;
        h.postDelayed(new Runnable() { @Override public void run() {
            if (g != gen || a.isFinishing()) return;
            long m = file.lastModified();
            if (m != 0 && m != old) { d.done(true); return; }
            if (SystemClock.uptimeMillis() > end) { d.done(false); return; }
            h.postDelayed(this, 500);
        } }, 500);
    }

    // ------------------------------------------------------------------ 搜索

    private void scan(final long delay) {
        put(new InkUi.Builder(a).title("Wi-Fi 网络").message("正在搜索附近的网络…（几秒钟）").negative("取消", null));
        final int g = gen;
        h.postDelayed(new Runnable() { @Override public void run() {
            if (g != gen || a.isFinishing()) return;
            final File f = new File(CTL + "wifi.scan");
            long old = f.lastModified();
            KfbBridge.sendCmd("wifilist");
            KfbBridge.sendCmd("wifiscan");
            waitFile(f, old, SCAN_MS, new Done() { @Override public void done(boolean ok) { showScan(ok ? lines(f) : new ArrayList<String>()); } });
        } }, delay);
    }

    private void showScan(List<String> raw) {
        String on = null;
        for (String l : lines(new File(CTL + "wifi.list"))) if (l.length() > 1 && l.charAt(0) == '*') on = l.substring(1);
        final List<String[]> nets = parse(raw, on);
        final InkUi.Builder b = new InkUi.Builder(a).title("Wi-Fi 网络");
        final Runnable manual = new Runnable() { @Override public void run() { askName(); } };
        if (raw.isEmpty() || nets.isEmpty()) {
            put(b.message("附近没有搜到网络。靠近路由器再试一次；不广播名字的隐藏网络可以手动输入。").negative("手动输入", manual)
                    .positive("重新搜索", new Runnable() { @Override public void run() { scan(0); } }));
            return;
        }
        final String now = on;
        String[] items = new String[nets.size()];
        for (int i = 0; i < items.length; i++) items[i] = label(nets.get(i), now);
        put(b.items(items, now != null && now.equals(nets.get(0)[4]) ? 0 : -1, new InkUi.OnPick() { @Override public void pick(int w) {
            String[] n = nets.get(w);
            if (n[4].equals(now)) return;
            if ("y".equals(n[0]) || !"y".equals(n[1])) connect(n[4]);
            else askPassword(n[4], n[3], null);
        } }).negative("手动输入", manual).positive("关闭", null));
    }

    /** 宿主一行：已保存 y/n、加密 y/n、信号 0–5、加密方式、名字（制表符隔开）。连着的放最前，其次已保存的，同类保持信号强弱的顺序 */
    static List<String[]> parse(List<String> raw, String on) {
        List<String[]> first = new ArrayList<String[]>(), saved = new ArrayList<String[]>(), rest = new ArrayList<String[]>();
        for (String l : raw) {
            String[] f = l.split("\t", 5);
            if (f.length != 5 || f[4].length() == 0) continue;
            if (f[4].equals(on)) first.add(f); else if ("y".equals(f[0])) saved.add(f); else rest.add(f);
        }
        // 正连着的是隐藏网络（不广播名字，搜不到）：也要看得到自己连着谁。信号留空，label 就不写
        if (first.isEmpty() && on != null && on.length() > 0) first.add(new String[] {"y", "y", "", "", on});
        first.addAll(saved); first.addAll(rest);
        return first;
    }

    static String label(String[] n, String on) {
        if (n[2].length() == 0) return n[4] + "（已连接）";
        int s = 0;
        try { s = Math.max(0, Math.min(5, Integer.parseInt(n[2].trim()))); } catch (NumberFormatException ignored) { }
        String k = n[4].equals(on) ? "已连接" : "y".equals(n[0]) ? "已保存" : "y".equals(n[1]) ? "需要密码" : "不加密";
        return n[4] + "（" + k + "，信号 " + s + "/5）";
    }

    // ------------------------------------------------------------------ 输入

    private EditText input(String hint) {
        EditText e = new EditText(a);
        e.setSingleLine(true);
        // 墨水屏上看不清小黑点，输错了也不知道：密码直接显示（Kindle 自己也有“显示密码”）
        e.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD);
        e.setTextColor(0xFF000000);
        e.setHintTextColor(0xFF606060);
        e.setTextSize(18);
        e.setHint(hint);
        e.setBackground(InkUi.box(a, false, 2));
        int p = InkUi.dp(a, 10);
        e.setPadding(p, p, p, p);
        return e;
    }

    private void askName() {
        final EditText in = input("网络名（区分大小写）");
        put(new InkUi.Builder(a).title("手动输入网络").message("输入隐藏网络的名字，下一步输入密码。").view(in).negative("取消", null)
                .positive("下一步", new Runnable() { @Override public void run() {
                    String n = in.getText().toString().trim();
                    if (hex(n, 32) == null) { fail("网络名是空的、太长，或者有特殊字符。"); return; }
                    askPassword(n, "WPA", null);
                } }));
    }

    private void askPassword(final String name, final String mgmt, String why) {
        if (mgmt != null && mgmt.toUpperCase(Locale.US).contains("WEP")) { fail(name + " 用的是老式的 WEP 加密，请在 Kindle 设置里连接。"); return; }
        final EditText in = input("密码");
        put(new InkUi.Builder(a).title("连接 " + name).message((why == null ? "" : why + "\n\n") + "输入这个网络的密码。连上以后 Kindle 会记住它，密码不会上传。")
                .view(in).negative("取消", null).positive("连接", new Runnable() { @Override public void run() {
                    String pw = in.getText().toString(), bad = badPassword(pw);
                    if (bad != null) { askPassword(name, mgmt, bad); return; }
                    sendPassword(name, pw);
                } }));
    }

    static String badPassword(String pw) {
        String x = hex(pw, 63);
        if (x == null || x.length() < 16) return "密码要 8–63 个字符。";
        if (pw.indexOf('"') >= 0 || pw.indexOf('\\') >= 0) return "密码里有英文引号或反斜杠，请在 Kindle 设置里连接。";
        return null;
    }

    private void sendPassword(final String name, String pw) {
        busy(name);
        File req = HostReq.send(a, "wifipsk " + hex(name, 32), hex(pw, 63));
        if (req == null) { fail("密码没能交给系统，请再试一次。"); return; }
        final File out = new File(OUT + req.getName().replace(".req", ".out"));
        waitFile(out, 0, PSK_MS, new Done() { @Override public void done(boolean ok) {
            if (ok && lines(out).contains("ok=1")) go(name);
            else fail("密码没能交给系统，请再试一次。");
        } });
    }

    // ------------------------------------------------------------------ 连接

    private void busy(String name) {
        put(new InkUi.Builder(a).title("Wi-Fi 网络").message("正在连接 " + name + "…（最多 40 秒，请稍等）").negative("在后台继续", null));
    }

    private void connect(String name) {
        if (hex(name, 32) == null) { fail("这个网络名有特殊字符，请在 Kindle 设置里连接。"); return; }
        busy(name);
        go(name);
    }

    private void go(final String name) {
        final File f = new File(CTL + "wifi.result");
        long old = f.lastModified();
        KfbBridge.sendCmd("wificonnect " + hex(name, 32));
        waitFile(f, old, CONNECT_MS, new Done() { @Override public void done(boolean ok) {
            Map<String, String> m = KfbBridge.readKvFile(f);
            a.wifiChanged();
            if (ok && "1".equals(m.get("ok"))) {
                cancel();
                InkUi.toast(a, "已连接：" + name, false);
            } else if (ok && "auth".equals(m.get("error"))) {
                askPassword(name, null, "密码不对，路由器没有让连接。");
            } else if (ok && "needpsk".equals(m.get("error"))) {
                askPassword(name, null, null);
            } else fail(why(ok ? m.get("error") : "") + back(m));
        } });
    }

    static String why(String e) {
        return "timeout".equals(e) ? "40 秒内没有连上：可能信号太弱，或者密码不对。"
                : "notfound".equals(e) ? "附近没有找到这个网络，靠近路由器再试。"
                : "wifioff".equals(e) ? "Wi-Fi 没能打开，请看看 Kindle 的飞行模式是不是开着。"
                : "create".equals(e) ? "Kindle 没有接受这个网络，请在 Kindle 设置里连接。"
                : "bad name".equals(e) ? "这个网络名有特殊字符，请在 Kindle 设置里连接。"
                : "没有连上，请再试一次。";
    }

    private static String back(Map<String, String> m) {
        String b = unhex(m.get("restored")), k = unhex(m.get("kept"));
        return b.length() > 0 ? "\n\n已经连回原来的网络 " + b + "。" : k.length() > 0 ? "\n\n仍然连着原来的网络 " + k + "。" : "";
    }

    private void fail(String msg) {
        InkUi.Builder b = new InkUi.Builder(a).title("没有连上 Wi-Fi").message(msg).negative("关闭", null);
        put(b.positive("重新选择", new Runnable() { @Override public void run() { scan(0); } }));
    }

    // ------------------------------------------------------------------ 小工具

    /** UTF-8 小写十六进制；空、超过 max 字节、有控制字符 = null */
    static String hex(String s, int max) {
        try {
            byte[] b = s.getBytes("UTF-8");
            if (b.length == 0 || b.length > max) return null;
            StringBuilder sb = new StringBuilder();
            for (byte x : b) {
                int v = x & 0xff;
                if (v < 0x20 || v == 0x7f) return null;
                sb.append(Character.forDigit(v >> 4, 16)).append(Character.forDigit(v & 15, 16));
            }
            return sb.toString();
        } catch (Exception e) { return null; }
    }

    static String unhex(String h) {
        if (h == null || h.length() == 0 || h.length() % 2 != 0) return "";
        try {
            byte[] b = new byte[h.length() / 2];
            for (int i = 0; i < b.length; i++) b[i] = (byte) Integer.parseInt(h.substring(2 * i, 2 * i + 2), 16);
            return new String(b, "UTF-8");
        } catch (Exception e) { return ""; }
    }

    private static List<String> lines(File f) {
        List<String> r = new ArrayList<String>();
        try {
            BufferedReader in = new BufferedReader(new InputStreamReader(new FileInputStream(f), "UTF-8"));
            try { String l; while ((l = in.readLine()) != null && r.size() < 100) r.add(l); } finally { in.close(); }
        } catch (Exception ignored) { }
        return r;
    }
}
