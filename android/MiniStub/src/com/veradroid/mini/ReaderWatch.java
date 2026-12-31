// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import android.app.ActivityManager;
import android.app.ActivityManagerNative;
import android.app.ITaskStackListener;
import android.content.ComponentName;
import android.content.Context;
import android.os.FileObserver;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;

import java.util.List;

/**
 * 点屏幕两侧翻页只在阅读页生效（#645 / #646 / #650）：最前面的 Activity 一变就看一眼，微信读书不在阅读页时
 * 让 TapZones 放上 tzoff 记号（veradroid-input 看到就不把点按换成翻页键），进了阅读页撤掉。判断在 ReaderPage。
 *
 * 用系统的任务栈监听（ITaskStackListener，平台签名才给 MANAGE_ACTIVITY_STACKS）：只有界面切换时才回调，平时不占任何东西；
 * 不用无障碍服务（开着时每个应用的界面事件都要同步报给系统，墨水屏机器上会拖慢）。
 * 任务栈监听有一种情况不通知：同一个任务里结束上面的界面（从阅读页按返回退回书架）。走查 0.4.125 候选两台模拟器 12 次全没通知，
 * 记号回不来，书架上点两侧又成了翻页键。所以再加一条：每次触摸（宿主触摸程序每次按下都更新 /dev/kfb/lasttouch 的修改时间）之后
 * 0.4 秒、1.5 秒、4 秒各看一次；只在最前面是认识的应用（微信读书）时才看，不触摸就不看。我们自己的界面在最前面时每 2 秒看一次，
 * 直到它下去（从安装提示页直接进书架那次也漏过通知）。
 * 由 MiniApp.onCreate 启动：进程被系统重新拉起来时也会重新登记，并马上按当前的界面把记号摆对。listener 必须是静态强引用。
 * 记号的续期和进程没了以后的清理在宿主（watchdog.sh tz_mark_tick）。
 */
final class ReaderWatch {
    private static final String TAG = "VeraDroidMini";
    private static final String OWNER = "page";
    private static final Handler H = new Handler(Looper.getMainLooper());
    private static ITaskStackListener listener;
    private static Context app;
    private static volatile int last = Integer.MIN_VALUE;   // 第一次一定摆一遍：进程重启前留下的记号要按现在的界面改对
    private static int page = Integer.MIN_VALUE;            // 上次告诉时间电量小窗的界面
    private static FileObserver touchObs;
    private static final Runnable CHECK = new Runnable() {
        @Override public void run() { check(); }
    };
    /** 触摸之后的那几次（单独一个 Runnable：任务栈通知来了只撤 CHECK，不把这几次也撤掉）。 */
    private static final Runnable TOUCH_CHECK = new Runnable() {
        @Override public void run() { check(); }
    };
    private static final Runnable OURS_CHECK = new Runnable() {
        @Override public void run() { check(); }
    };
    static final long[] TOUCH_DELAYS_MS = { 400L, 1500L, 4000L };

    private ReaderWatch() { }

    static synchronized void start(Context c) {
        if (listener != null || c == null) return;
        app = c.getApplicationContext();
        startTouchWatch();
        try {
            ITaskStackListener l = new ITaskStackListener.Stub() {
                @Override public void onTaskStackChanged() {
                    H.removeCallbacks(CHECK);
                    H.postDelayed(CHECK, 120);     // 一次切换会连着来几下：合成一次
                }
                @Override public void onActivityPinned() { }
                @Override public void onPinnedActivityRestartAttempt() { }
                @Override public void onPinnedStackAnimationEnded() { }
                @Override public void onActivityForcedResizable(String packageName, int taskId) { }
                @Override public void onActivityDismissingDockedStack() { }
            };
            ActivityManagerNative.getDefault().registerTaskStackListener(l);
            listener = l;
            Log.i(TAG, "tap zones: watching the top activity (reader page only)");
        } catch (Throwable t) {
            Log.w(TAG, "tap zones: cannot watch the top activity, zones stay app-wide: " + t);
            return;
        }
        H.post(CHECK);
    }

    /** 看 /dev/kfb/lasttouch（看目录：文件第一次触摸时才建）。任务栈监听登记不上时这条照样有用。observer 必须是静态强引用。 */
    private static void startTouchWatch() {
        if (touchObs != null) return;
        try {
            touchObs = new FileObserver("/dev/kfb", FileObserver.ATTRIB | FileObserver.CREATE) {
                @Override public void onEvent(int ev, String name) {
                    if (!"lasttouch".equals(name)) return;
                    int l = last;
                    if (l != ReaderPage.READER && l != ReaderPage.OTHER) return;    // 最前面不是认识的应用：换应用有任务栈通知
                    H.removeCallbacks(TOUCH_CHECK);
                    for (long d : TOUCH_DELAYS_MS) H.postDelayed(TOUCH_CHECK, d);
                }
            };
            touchObs.startWatching();
        } catch (Throwable t) {
            Log.w(TAG, "tap zones: cannot watch touches: " + t);
        }
    }

    /** 主线程。 */
    private static void check() {
        if (app == null) return;
        int r;
        try {
            ActivityManager am = (ActivityManager) app.getSystemService(Context.ACTIVITY_SERVICE);
            List<ActivityManager.RunningTaskInfo> t = am.getRunningTasks(1);
            ComponentName top = (t == null || t.isEmpty()) ? null : t.get(0).topActivity;
            r = top == null ? ReaderPage.UNKNOWN : ReaderPage.classify(top.getPackageName(), top.getClassName(), app.getPackageName());
        } catch (Throwable e) {
            r = ReaderPage.UNKNOWN;
        }
        if (r != page) { page = r; StatusOverlayService.onPage(r); }    // 时间电量小窗只在阅读页显示（#719）
        if (r == ReaderPage.OURS) {                 // 面板 / 安装提示 / 密码在最前面：它们自己盖。关掉以后不一定有通知，2 秒后再看
            H.removeCallbacks(OURS_CHECK); H.postDelayed(OURS_CHECK, 2000);
            return;
        }
        if (r == last) return;
        // 没摆成就不记“已经摆好”，2 秒后再来：全新安装后的第一次开机，/dev/kfb/home 要等宿主看到面板应用装好才建，这里已经先跑过一遍，
        // 以前失败被吞掉、last 却记上了，之后再也不写，书架上一直没有记号（走查 0.4.125：kv 第一次开机 3 次都没有）
        if (!TapZones.cover(OWNER, r == ReaderPage.OTHER)) {
            H.removeCallbacks(OURS_CHECK); H.postDelayed(OURS_CHECK, 2000);
            Log.w(TAG, "tap zones: could not update the off-mark, trying again in 2 s");
            return;
        }
        last = r;
        Log.i(TAG, "tap zones: " + (r == ReaderPage.OTHER ? "off (not the reader page)" : r == ReaderPage.READER ? "on (reader page)" : "app-wide (unknown app)"));
    }
}
