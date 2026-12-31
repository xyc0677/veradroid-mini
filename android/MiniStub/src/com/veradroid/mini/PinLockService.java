// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.PixelFormat;
import android.os.FileObserver;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;

/**
 * 锁屏密码（反馈 #395，照完整版 VeraHome LockScreen 的做法）：从 Kindle 屏保醒来、从 Kindle 回到 Android、Android 冷启动以后，
 * 先盖一层全屏数字键盘，输对 4–6 位数字密码才露出下面的微信读书。默认关，在 Mini 面板“更多 - 锁屏密码”里开 / 改 / 关。
 *
 * 怎么知道要锁：宿主（host/boot/lib/lock.sh lock_request）在进屏保前、醒来 / 解冻后各写一次 /dev/kfb/ctl/act.lock；
 * 这里用 FileObserver 看着 ctl 目录（进屏保前写的那次就把锁屏盖好，醒来第一帧就是锁屏）；冷启动看“这次开机输对过没有”。
 * 本服务只在设了密码时常驻（START_STICKY），进程被杀重启后照样锁着（盖上时就清掉了“已解锁”记录）。
 *
 * 盖的是 TYPE_SYSTEM_ERROR 悬浮窗（和预编译锁一样，比状态栏、下拉通知、所有应用窗口都高），返回 / 菜单 / 搜索键都吃掉；
 * Home 键只会把桌面叫到下面，盖着的这层不动。宿主的手势（回 Kindle）和电源键不经过 Android，照常能用：回 Kindle 不要密码，
 * Kindle 自己的锁屏 / 家长控制照旧管着 Kindle 那边。
 *
 * 忘了密码：USB 连电脑，在 veradroid-mini 文件夹里放一个 reset-pin.txt（内容随意），再进 Android 或从屏保醒来：
 * 宿主删掉它并写 ctl/lock.reset，这里清掉密码。KUAL 里“清除 Android 锁屏密码”做的是同一件事。
 */
public class PinLockService extends Service {
    static final File CTL = new File("/dev/kfb/ctl");
    static final File ACT_LOCK = new File(CTL, "act.lock");
    static final File LOCK_RESET = new File(CTL, "lock.reset");
    static final File SLEEP = new File(CTL, "sleep");

    private static final Handler H = new Handler(Looper.getMainLooper());
    private static FileObserver observer;
    private static Pad pad;   // 正在显示的键盘（锁屏或设置），同一时间只有一个

    // ------------------------------------------------------------------ 存储 / 会话

    static PinStore store(Context c) {
        Context d = c.getApplicationContext();
        try { d = d.createDeviceProtectedStorageContext(); } catch (Throwable ignored) { }
        return new PinStore(new File(d.getFilesDir(), "pin.conf"));
    }

    /** 本次 Android 启动的标识：内核 boot_id + 宿主每次启动 Android 都重建的 ctl 目录的 inode。进程被杀重启不变，冷启动必变。 */
    static String session() {
        BufferedReader r = null;
        try {
            r = new BufferedReader(new FileReader("/proc/sys/kernel/random/boot_id"));
            String boot = r.readLine();
            if (boot == null || boot.trim().isEmpty()) return null;
            // android.system.Os 不在编译用的 framework classes.jar 里：反射调（运行时 libcore 里有）
            Object st = Class.forName("android.system.Os").getMethod("stat", String.class).invoke(null, CTL.getPath());
            return boot.trim() + ":" + st.getClass().getField("st_ino").getLong(st);
        } catch (Throwable t) {
            return null;
        } finally {
            if (r != null) try { r.close(); } catch (Throwable ignored) { }
        }
    }

    /** 桌面（KioskActivity）每次起来调：设了密码就把服务起来；这次开机还没输对过就马上盖上（先盖再打开微信读书）。 */
    static void ensure(Context c) {
        PinStore s = store(c);
        if (!s.enabled()) {
            // 没设密码时宿主写的重置请求没人收：顺手收掉，免得以后设了密码被它清掉
            if (LOCK_RESET.exists()) HostReq.send(c, "ctlack lock.reset");
            return;
        }
        if (fresh(LOCK_RESET, s)) { reset(c); return; }
        if (!s.unlockedIn(session()) || fresh(ACT_LOCK, s)) showLock(c);
        try { c.startService(new Intent(c, PinLockService.class)); } catch (Throwable ignored) { }
    }

    /** ctl 里的请求文件是设密码之后才写的（设密码之前留下的旧请求不算） */
    private static boolean fresh(File f, PinStore s) {
        return f.exists() && s.fresh(f.lastModified());
    }

    private static void reset(Context c) {
        store(c).clear();
        HostReq.send(c, "ctlack lock.reset");
        if (pad != null && pad.lock) pad.close();
        try { c.stopService(new Intent(c, PinLockService.class)); } catch (Throwable ignored) { }
        InkUi.toast(c, "锁屏密码已清除（USB 里的 reset-pin.txt）", true);
    }

    // ------------------------------------------------------------------ 服务

    @Override public IBinder onBind(Intent i) { return null; }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        PinStore s = store(this);
        if (!s.enabled()) {
            stopWatch();
            stopSelf();
            return START_NOT_STICKY;
        }
        startWatch(getApplicationContext());
        if (fresh(LOCK_RESET, s)) reset(this);
        else if (!s.unlockedIn(session()) || fresh(ACT_LOCK, s)) showLock(this);
        return START_STICKY;
    }

    @Override
    public void onDestroy() {
        stopWatch();
        super.onDestroy();
    }

    private static void startWatch(final Context c) {
        if (observer != null) return;
        observer = new FileObserver(CTL.getPath(), FileObserver.CREATE | FileObserver.MOVED_TO | FileObserver.CLOSE_WRITE) {
            @Override
            public void onEvent(int ev, final String name) {
                if (!"act.lock".equals(name) && !"lock.reset".equals(name)) return;
                H.post(new Runnable() {
                    @Override public void run() {
                        PinStore s = store(c);
                        if (!s.enabled()) return;
                        if ("lock.reset".equals(name)) reset(c);
                        else showLock(c);
                    }
                });
            }
        };
        observer.startWatching();
    }

    private static void stopWatch() {
        if (observer != null) { observer.stopWatching(); observer = null; }
    }

    // ------------------------------------------------------------------ 锁屏

    /** 设了密码就盖上（已经盖着就只收掉宿主的请求）。只在主线程调。 */
    static void showLock(final Context ctx) {
        final Context c = ctx.getApplicationContext();
        final PinStore s = store(c);
        if (!s.enabled()) return;
        s.markLocked();
        if (ACT_LOCK.exists()) { s.seen(ACT_LOCK.lastModified()); HostReq.send(c, "ctlack act.lock"); }
        if (pad != null && pad.lock) return;
        if (pad != null) pad.close();   // 设置键盘开着时进了屏保：换成锁屏
        final Pad p = new Pad(c, true, "输入锁屏密码", s.len());
        p.onDone = new Pad.Done() {
            @Override public void done(final String pin) {
                p.busy = true;
                new Thread(new Runnable() {
                    @Override public void run() {
                        final PinStore st = store(c);
                        final boolean ok = st.check(pin, session());
                        H.post(new Runnable() {
                            @Override public void run() {
                                p.busy = false;
                                if (ok) { p.close(); KfbBridge.sendCmd("clear"); }
                                else p.status(st, null);
                            }
                        });
                    }
                }, "pin-check").start();
            }
        };
        p.show();
        p.status(s, null);
    }

    // ------------------------------------------------------------------ 设置（面板“锁屏密码”）

    /** 开 / 改 / 关：已经设了密码时先核对旧密码（输错同样计次、同样要等）。只在主线程调，面板先关掉再调。 */
    static void setup(final Context ctx, final boolean turnOff) {
        final Context c = ctx.getApplicationContext();
        if (pad != null) return;
        final PinStore s = store(c);
        if (s.enabled()) {
            final Pad p = new Pad(c, false, turnOff ? "关闭锁屏密码：先输入当前密码" : "修改锁屏密码：先输入当前密码", s.len());
            p.onDone = new Pad.Done() {
                @Override public void done(String pin) {
                    PinStore st = store(c);
                    if (!st.check(pin, session())) { p.status(st, null); return; }
                    p.close();
                    if (turnOff) {
                        st.clear();
                        c.stopService(new Intent(c, PinLockService.class));
                        InkUi.toast(c, "锁屏密码已关闭", false);
                    } else {
                        enterNew(c);
                    }
                }
            };
            p.show();
            p.status(s, null);
        } else if (!turnOff) {
            enterNew(c);
        }
    }

    private static void enterNew(final Context c) {
        final Pad p = new Pad(c, false, "设置锁屏密码（4–6 位数字）", 0);
        p.onDone = new Pad.Done() {
            @Override public void done(final String first) {
                if (!PinStore.valid(first)) { p.msg("要 4 到 6 位数字"); return; }
                p.close();
                final Pad q = new Pad(c, false, "再输一遍确认", first.length());
                q.onDone = new Pad.Done() {
                    @Override public void done(String again) {
                        q.close();
                        if (!first.equals(again)) { InkUi.toast(c, "两次输入不一样，密码没有设上", true); return; }
                        // 设密码前留在 ctl 里的旧请求先收掉（fresh 也会按时间忽略它们）
                        if (LOCK_RESET.exists()) HostReq.send(c, "ctlack lock.reset");
                        if (ACT_LOCK.exists()) HostReq.send(c, "ctlack act.lock");
                        if (store(c).set(first, session())) {
                            try { c.startService(new Intent(c, PinLockService.class)); } catch (Throwable ignored) { }
                            InkUi.toast(c, "锁屏密码已设置：从屏保醒来、从 Kindle 回来都要输入", true);
                        } else {
                            InkUi.toast(c, "保存失败，密码没有设上", true);
                        }
                    }
                };
                q.show();
                q.msg(" ");
            }
        };
        p.show();
        p.msg("忘了密码的办法：USB 连电脑，在 veradroid-mini 文件夹里放一个 reset-pin.txt，再进入 Mini；或用 KUAL“清除 Android 锁屏密码”");
    }

    static boolean showing() { return pad != null; }

    // ------------------------------------------------------------------ 键盘

    /**
     * 墨水屏数字键盘：白底黑框大按钮，没有按下效果和动画；每按一下只改“* * _ _”那一行字，提示只在真变了时改。
     * lock = 锁屏（吃掉返回键，底下是“回到 Kindle”）；否则是设置（返回键 / “取消”关掉）。
     */
    static final class Pad {
        interface Done { void done(String pin); }

        final Context c;
        final boolean lock;
        final String title;
        final int len;
        Done onDone;
        boolean busy;
        private final StringBuilder typed = new StringBuilder();
        private LinearLayout root;
        private TextView dots, msg;
        private String lastMsg = "";
        private final Runnable refresh = new Runnable() { @Override public void run() { if (lock || root != null) status(store(c), null); } };

        Pad(Context c, boolean lock, String title, int len) { this.c = c; this.lock = lock; this.title = title; this.len = len; }

        private int dp(float v) { return InkUi.dp(c, v); }

        void show() {
            int sw = c.getResources().getDisplayMetrics().widthPixels, sh = c.getResources().getDisplayMetrics().heightPixels;
            boolean land = sw > sh;
            root = new LinearLayout(c) {
                @Override public boolean dispatchKeyEvent(KeyEvent e) {
                    int k = e.getKeyCode();
                    if (k == KeyEvent.KEYCODE_BACK || k == KeyEvent.KEYCODE_MENU || k == KeyEvent.KEYCODE_SEARCH) {
                        if (!lock && k == KeyEvent.KEYCODE_BACK && e.getAction() == KeyEvent.ACTION_UP) close();
                        return true;
                    }
                    return super.dispatchKeyEvent(e);
                }
            };
            root.setOrientation(LinearLayout.VERTICAL);
            root.setGravity(Gravity.CENTER_HORIZONTAL);
            root.setBackgroundColor(Color.WHITE);
            root.setFocusable(true);
            root.setFocusableInTouchMode(true);
            int pd = dp(land ? 12 : 24);
            root.setPadding(pd, land ? dp(8) : Math.min(sh / 14, dp(48)), pd, dp(land ? 8 : 16));
            root.setOnTouchListener(new View.OnTouchListener() { @Override public boolean onTouch(View v, MotionEvent e) { return true; } });

            TextView t = InkUi.text(c, title, land ? 20 : 26, true);
            t.setGravity(Gravity.CENTER);
            t.setTextSize(TypedValue.COMPLEX_UNIT_DIP, land ? 20 : 26);
            root.addView(t, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));
            dots = InkUi.text(c, " ", land ? 26 : 36, true);
            dots.setGravity(Gravity.CENTER);
            dots.setTextSize(TypedValue.COMPLEX_UNIT_DIP, land ? 26 : 36);
            dots.setPadding(0, dp(land ? 4 : 14), 0, dp(4));
            root.addView(dots, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));
            msg = InkUi.text(c, " ", 15, false);
            msg.setGravity(Gravity.CENTER);
            msg.setTextSize(TypedValue.COMPLEX_UNIT_DIP, land ? 13 : 15);
            msg.setLines(3);
            msg.setPadding(0, 0, 0, dp(land ? 4 : 12));
            root.addView(msg, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));

            int bottomH = dp(land ? 44 : 56);
            int keyH = Math.max(dp(44), Math.min(dp(96), (sh - dp(land ? 150 : 260) - bottomH) / 4));
            int keyW = Math.min((sw - 2 * pd) / 3 - dp(12), dp(200));
            String[] keys = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "删除", "0", "确定" };
            for (int r = 0; r < 4; r++) {
                LinearLayout row = new LinearLayout(c);
                row.setGravity(Gravity.CENTER);
                for (int k = 0; k < 3; k++) {
                    final String key = keys[r * 3 + k];
                    TextView b = button(key, key.length() == 1 ? (land ? 22 : 30) : (land ? 16 : 20), key.equals("确定"));
                    b.setOnClickListener(new View.OnClickListener() { @Override public void onClick(View v) { press(key); } });
                    LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(keyW, keyH);
                    lp.setMargins(dp(6), dp(land ? 3 : 6), dp(6), dp(land ? 3 : 6));
                    row.addView(b, lp);
                }
                root.addView(row);
            }
            TextView bottom = button(lock ? "回到 Kindle" : "取消", land ? 16 : 19, false);
            bottom.setOnClickListener(new View.OnClickListener() {
                @Override public void onClick(View v) {
                    if (lock) KfbBridge.sendCmd("exit");   // 回 Kindle 不要密码：Kindle 那边有它自己的锁屏
                    else close();
                }
            });
            LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, bottomH);
            blp.topMargin = dp(land ? 6 : 16);
            root.addView(bottom, blp);

            WindowManager.LayoutParams lp = new WindowManager.LayoutParams(
                WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT,
                WindowManager.LayoutParams.TYPE_SYSTEM_ERROR,
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN | WindowManager.LayoutParams.FLAG_FULLSCREEN,
                PixelFormat.OPAQUE);
            lp.windowAnimations = 0;
            lp.gravity = Gravity.TOP | Gravity.LEFT;
            lp.setTitle(lock ? "VeraDroidMiniPinLock" : "VeraDroidMiniPinSetup");
            try {
                ((WindowManager) c.getSystemService(Context.WINDOW_SERVICE)).addView(root, lp);
                pad = this;
                TapZones.cover("pin", true);   // 点屏翻页：密码键盘两侧的数字不能变成翻页键
                root.requestFocus();
                render();
                // 醒着时盖上（冷启动 / 设置）：整屏刷一次，免得下面页面的残影留在键盘上；屏保里盖上的不用，醒来宿主会整屏重画
                if (!SLEEP.exists()) H.postDelayed(new Runnable() { @Override public void run() { if (pad == Pad.this) KfbBridge.sendCmd("clear"); } }, 800L);
            } catch (Throwable e) {
                root = null;
            }
        }

        private TextView button(String label, float size, boolean filled) {
            TextView b = InkUi.text(c, label, size, true);
            b.setTextSize(TypedValue.COMPLEX_UNIT_DIP, size);
            b.setGravity(Gravity.CENTER);
            b.setBackground(InkUi.box(c, filled, 2));
            if (filled) b.setTextColor(Color.WHITE);
            return b;
        }

        private void press(String key) {
            if (busy || root == null) return;
            if (lock && store(c).waitMs() > 0) { status(store(c), null); return; }
            if (key.equals("删除")) { if (typed.length() > 0) typed.setLength(typed.length() - 1); }
            else if (key.equals("确定")) { submit(); return; }
            else if (typed.length() < PinStore.MAX) typed.append(key);
            if (len > 0 && typed.length() == len) { submit(); return; }   // 和设的位数一样就直接核对
            render();
        }

        private void submit() {
            if (typed.length() < PinStore.MIN) { msg("至少 4 位"); return; }
            String pin = typed.toString();
            typed.setLength(0);
            render();
            if (onDone != null) onDone.done(pin);
        }

        private void render() {
            if (dots == null) return;
            StringBuilder d = new StringBuilder();
            int n = Math.max(len, typed.length());
            for (int i = 0; i < n; i++) { if (i > 0) d.append(' '); d.append(i < typed.length() ? '*' : '_'); }
            String s = d.length() == 0 ? " " : d.toString();
            if (!s.contentEquals(dots.getText())) dots.setText(s);
        }

        void msg(String m) {
            if (msg == null || m == null || m.equals(lastMsg)) return;
            lastMsg = m;
            msg.setText(m);
        }

        /** 错误次数 / 要等多久。不倒计时（墨水屏上每秒刷一次不值得）：到点只改一次字。 */
        void status(PinStore s, String fallback) {
            H.removeCallbacks(refresh);
            long w = s.waitMs();
            int f = s.fails();
            if (w > 0) {
                msg("已连续输错 " + f + " 次，请 " + PinStore.waitText(w) + "后再试");
                H.postDelayed(refresh, w + 200);
            } else if (f > 0) {
                msg("密码不对（已错 " + f + " 次；连续错 " + PinStore.TRIES + " 次起要等，越错等得越久）");
            } else {
                msg(fallback != null ? fallback : lock ? "忘了密码：点“回到 Kindle”，USB 里放 reset-pin.txt 或用 KUAL 清除，见面板“锁屏密码”说明" : " ");
            }
        }

        void close() {
            H.removeCallbacks(refresh);
            if (root != null) {
                try { ((WindowManager) c.getSystemService(Context.WINDOW_SERVICE)).removeViewImmediate(root); } catch (Throwable ignored) { }
            }
            root = null;
            if (pad == this) { pad = null; TapZones.cover("pin", false); }
        }
    }
}
