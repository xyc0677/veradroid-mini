package com.veradroid.mini;

import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.graphics.PixelFormat;
import android.os.IBinder;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import java.util.Map;

/**
 * 横屏时别让应用把画面转回去（#542 KO3 Mini 0.4.108、#310 KT6：选了横屏，微信读书还是竖的，只有面板方向变了）。
 * 屏幕旋转（KFB_ROTATE=90 / 270）的做法是：Android 的逻辑屏幕按横向尺寸启动，显示桥把画面转 90 度。但微信读书这类应用
 * 声明了“只竖屏”，窗口管理器就在横向的逻辑屏幕上自己再转 270 度——两次抵消，用户看到的还是竖屏（诊断包里
 * SurfaceFlinger orientation=3）。
 * 窗口管理器决定方向时先看非应用窗口：这里放一个不接触摸、不拿焦点、在屏幕外的 1 像素窗口，要求 NOSENSOR（屏幕本来的方向），
 * 应用的方向要求就不起作用了。只在横屏（90 / 270）时放；竖屏时不放，应用自己要横屏的行为和原来一样。
 */
public class RotLockService extends Service {
    private View pin;

    /** 宿主的旋转设置要不要锁方向：只有 90 / 270。纯函数，JVM 可测。 */
    static boolean wanted(String kfbRotate) {
        if (kfbRotate == null) return false;
        String s = kfbRotate.trim();
        return s.equals("90") || s.equals("270");
    }

    static boolean wanted() {
        try {
            Map<String, String> s = KfbBridge.readSettings();
            return s != null && wanted(s.get("KFB_ROTATE"));
        } catch (Throwable t) {
            return false;
        }
    }

    /** 桌面 / 面板起来时调（改旋转会重启 Android，所以开机时看一次就够；进程被杀过时也在这里补上）。 */
    static void sync(Context c) {
        if (c == null) return;
        try {
            Intent i = new Intent(c, RotLockService.class);
            if (wanted()) c.startService(i); else c.stopService(i);
        } catch (Throwable ignored) {
        }
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (!wanted()) {
            remove();
            stopSelf();
            return START_NOT_STICKY;
        }
        add();
        return START_STICKY;
    }

    @Override
    public void onDestroy() {
        remove();
        super.onDestroy();
    }

    private void add() {
        if (pin != null) return;
        WindowManager wm = (WindowManager) getSystemService(WINDOW_SERVICE);
        if (wm == null) return;
        WindowManager.LayoutParams lp = new WindowManager.LayoutParams(
                1, 1,
                WindowManager.LayoutParams.TYPE_PHONE,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                        | WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
                        | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
                PixelFormat.TRANSLUCENT);
        lp.gravity = Gravity.TOP | Gravity.LEFT;
        lp.x = -8;                                   // 放在屏幕外：不参与合成，不多一个图层
        lp.y = -8;
        lp.windowAnimations = 0;
        lp.screenOrientation = ActivityInfo.SCREEN_ORIENTATION_NOSENSOR;
        lp.setTitle("MiniRotLock");
        try {
            View v = new View(this);
            wm.addView(v, lp);
            pin = v;
        } catch (Throwable t) {
            pin = null;
        }
    }

    private void remove() {
        if (pin == null) return;
        WindowManager wm = (WindowManager) getSystemService(WINDOW_SERVICE);
        try {
            if (wm != null) wm.removeViewImmediate(pin);
        } catch (Throwable ignored) {
        }
        pin = null;
    }
}
