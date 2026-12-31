package com.veradroid.mini;

import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.PixelFormat;
import android.os.IBinder;
import android.util.DisplayMetrics;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;

/**
 * 顶部留白（设置 TOPGAP，反馈 #388；移植完整版 VeraHome TopGap）：宿主（appprof.sh appprof_topgap_*）用 overscan
 * 把屏幕顶上让出 N 像素，并把 N 写进 /dev/kfb/ctl/topgap（0 = 没让），值变了就拉起这个服务。
 * 让出来的那一截没有窗口，SurfaceFlinger 填黑，墨水屏上就是一条黑边：这里在那一截盖一条白的（不接触摸、不拿焦点）。
 */
public class TopGapService extends Service {
    private View mask;
    private int shown;

    /** 宿主写的 ctl/topgap：像素；读不到 / 不合理 = 0。 */
    static int read() {
        java.io.BufferedReader br = null;
        try {
            br = new java.io.BufferedReader(new java.io.FileReader("/dev/kfb/ctl/topgap"));
            String s = br.readLine();
            int v = s == null ? 0 : Integer.parseInt(s.trim());
            return v > 0 && v <= 600 ? v : 0;
        } catch (Throwable t) {
            return 0;
        } finally {
            if (br != null) try { br.close(); } catch (Throwable ignored) { }
        }
    }

    /** 桌面 / 面板起来时调：宿主说让了就确保白条在（MiniStub 进程被杀过时补上）。 */
    static void sync(Context c) {
        if (c == null || read() <= 0) return;
        try {
            c.startService(new Intent(c, TopGapService.class));
        } catch (Throwable ignored) {
        }
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        int px = read();
        apply(px);
        if (px <= 0) {
            stopSelf();
            return START_NOT_STICKY;
        }
        return START_STICKY;
    }

    @Override
    public void onDestroy() {
        apply(0);
        super.onDestroy();
    }

    private void apply(int px) {
        WindowManager wm = (WindowManager) getSystemService(WINDOW_SERVICE);
        if (wm == null) return;
        if (px <= 0) {
            if (mask != null) {
                try {
                    wm.removeViewImmediate(mask);
                } catch (Throwable ignored) {
                }
                mask = null;
            }
            shown = 0;
            return;
        }
        if (mask != null && shown == px) return;
        DisplayMetrics real = new DisplayMetrics();
        wm.getDefaultDisplay().getRealMetrics(real);
        WindowManager.LayoutParams lp = new WindowManager.LayoutParams(
                real.widthPixels, px,
                WindowManager.LayoutParams.TYPE_PHONE,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                        | WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                        | WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
                        | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
                        | WindowManager.LayoutParams.FLAG_LAYOUT_IN_OVERSCAN,   // 这一截已经让给 overscan，必须能画进去
                PixelFormat.OPAQUE);
        lp.gravity = Gravity.TOP | Gravity.LEFT;
        lp.x = 0;
        lp.y = 0;
        lp.windowAnimations = 0;
        lp.setTitle("MiniTopGap");
        try {
            if (mask != null) {
                wm.updateViewLayout(mask, lp);
            } else {
                View v = new View(this);
                v.setBackgroundColor(Color.WHITE);
                wm.addView(v, lp);
                mask = v;
            }
            shown = px;
        } catch (Throwable t) {
            mask = null;
            shown = 0;
        }
    }
}
