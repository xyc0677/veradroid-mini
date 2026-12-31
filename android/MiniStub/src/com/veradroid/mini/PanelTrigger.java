// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import android.content.Context;
import android.content.Intent;
import android.os.FileObserver;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;

/**
 * 不起 am 就能打开完整面板（#613、QQ 群“Mini 下拉菜单等待时间久”）。
 *
 * 以前宿主每次都用 “am start” 打开 MiniPanelActivity：am 自己要先起一个 Java 进程，老机型上要好几秒（KV 模板实测最长 25 秒），
 * 用户下拉以后长时间没有任何反应。本应用的进程平时是活着的（它是桌面），所以改成：宿主往 /dev/kfb/ctl 里放一个 act.panel，
 * 这里用 FileObserver 看到就自己 startActivity，并回一句 “ctlack act.panel”（宿主收到会删掉这个文件）。宿主 0.8 秒内没等到
 * 文件被删（进程不在了、或者是没有这个类的旧版），照旧走 am。
 *
 * 由 MiniApp.onCreate 启动：进程不管是被哪个组件拉起来的都会开始看。observer 必须是静态强引用，否则会被回收、悄悄停掉。
 */
final class PanelTrigger {
    private static final String TAG = "VeraDroidMini";
    private static final String CTL = "/dev/kfb/ctl";
    private static final Handler H = new Handler(Looper.getMainLooper());
    private static FileObserver observer;

    private PanelTrigger() {}

    static synchronized void start(Context c) {
        if (observer != null || c == null) return;
        final Context app = c.getApplicationContext();
        try {
            observer = new FileObserver(CTL, FileObserver.CREATE | FileObserver.MOVED_TO | FileObserver.CLOSE_WRITE) {
                @Override
                public void onEvent(int ev, String name) {
                    if ((ev & FileObserver.MOVED_TO) != 0) {   // 截图（ShotEncoder）：宿主都是写好再改名
                        if (ShotEncoder.RAW.equals(name)) { ShotEncoder.onRaw(app, new java.io.File(CTL, name)); return; }
                        if (ShotEncoder.DONE.equals(name)) { ShotEncoder.onDone(app, new java.io.File(CTL, name)); return; }
                    }
                    if (!"act.panel".equals(name)) return;
                    H.post(new Runnable() {
                        @Override public void run() { open(app); }
                    });
                }
            };
            observer.startWatching();
        } catch (Throwable t) {
            observer = null;
            Log.w(TAG, "PanelTrigger: cannot watch " + CTL, t);
        }
    }

    private static void open(Context app) {
        try {
            Intent i = new Intent(app, MiniPanelActivity.class);
            i.setFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);   // 和宿主 am start -f 0x14000000 一样
            app.startActivity(i);
            KfbBridge.sendCmd("ctlack act.panel");
        } catch (Throwable t) {
            Log.w(TAG, "PanelTrigger: cannot open the panel", t);   // 不回确认：宿主等不到就走 am
        }
    }
}
