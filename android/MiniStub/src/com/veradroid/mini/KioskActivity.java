package com.veradroid.mini;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.graphics.Color;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.UserManager;
import android.view.View;
import java.util.Map;

public class KioskActivity extends Activity {
    private final Handler mHandler = new Handler(Looper.getMainLooper());
    private BroadcastReceiver mUnlockReceiver;
    private boolean mLaunched = false;
    private final Runnable mRetryLaunch = new Runnable() {
        @Override
        public void run() {
            if (!mLaunched && !isFinishing() && launchTargetOrPrompt(false)) {
                mLaunched = true;
                finishSlim();
            }
        }
    };

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        overridePendingTransition(0, 0);
        View blank = new View(this);
        blank.setBackgroundColor(Color.WHITE);
        setContentView(blank);
        // 阅读时的时间 / 电量小窗（设置开着才起；开机时桌面先起来，这里是它最早能起的地方）
        if (StatusOverlayService.enabled()) StatusOverlayService.send(this, StatusOverlayService.ACTION_SHOW);
        TopGapService.sync(this);   // 顶部留白（#388）：宿主已经让了就盖上白条
        RotLockService.sync(this);  // 横屏（90 / 270）时锁住屏幕本来的方向，应用不能把画面转回竖屏（#542 / #310）
        PageKeyService.sync(this);  // 实体翻页键在书架 / 浮窗里滚列表（#196）：有翻页键才起
        tryLaunchNow(true);
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        mLaunched = false;
        mHandler.removeCallbacks(mRetryLaunch);
        tryLaunchNow(true);
    }

    @Override
    protected void onDestroy() {
        mHandler.removeCallbacks(mRetryLaunch);
        unregisterUnlockReceiver();
        super.onDestroy();
    }

    private void tryLaunchNow(boolean allowPrompt) {
        if (mLaunched) return;
        // 锁屏密码（#395）：设了密码而这次开机还没输对过，先盖上锁屏再打开微信读书（锁屏在所有应用窗口之上）
        try { PinLockService.ensure(this); } catch (Throwable ignored) { }
        // 微信读书正在预编译（宿主 COMPILE_LOCK）：先不打开它，盖上锁屏；编完锁屏服务会再叫一次桌面
        if (CompileLockService.locked()) {
            CompileLockService.start(this);
            return;
        }
        if (!isUserUnlockedSafe()) {
            registerUnlockReceiver();
            if (!isUserUnlockedSafe()) {
                return;
            }
            unregisterUnlockReceiver();
        }
        if (launchTargetOrPrompt(allowPrompt)) {
            mLaunched = true;
            finishSlim();
        }
    }

    private void finishSlim() {
        try {
            finishAndRemoveTask();
        } catch (Throwable ignored) {
            finish();
        }
        overridePendingTransition(0, 0);
    }

    private boolean isUserUnlockedSafe() {
        try {
            UserManager um = (UserManager) getSystemService(Context.USER_SERVICE);
            return um == null || um.isUserUnlocked();
        } catch (Exception ignored) {
            return true;
        }
    }

    private void registerUnlockReceiver() {
        if (mUnlockReceiver != null) return;
        mUnlockReceiver = new BroadcastReceiver() {
            @Override
            public void onReceive(Context context, Intent intent) {
                unregisterUnlockReceiver();
                if (mLaunched || isFinishing()) return;
                if (launchTargetOrPrompt(false)) {
                    mLaunched = true;
                    finishSlim();
                } else {
                    mHandler.removeCallbacks(mRetryLaunch);
                    mHandler.postDelayed(mRetryLaunch, 1000L);
                }
            }
        };
        try {
            registerReceiver(mUnlockReceiver, new IntentFilter(Intent.ACTION_USER_UNLOCKED));
        } catch (Exception ignored) {
            mUnlockReceiver = null;
        }
    }

    private void unregisterUnlockReceiver() {
        if (mUnlockReceiver != null) {
            try {
                unregisterReceiver(mUnlockReceiver);
            } catch (Exception ignored) {
            }
            mUnlockReceiver = null;
        }
    }

    private boolean launchTargetOrPrompt(boolean allowPrompt) {
        String pkg = KfbBridge.DEFAULT_SINGLE_APP;
        try {
            Map<String, String> settings = KfbBridge.readSettings();
            pkg = KfbBridge.getSingleApp(settings);
        } catch (Exception ignored) {
        }

        try {
            Intent launch = getPackageManager().getLaunchIntentForPackage(pkg);
            // 刚装好、编好的代码还没放进去：交给提示页等一会儿（它最多等 90 秒）
            if (launch != null && allowPrompt && new java.io.File("/dev/kfb/ctl/installing.apk").exists()) launch = null;
            if (launch != null) {
                launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                        | Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
                        | Intent.FLAG_ACTIVITY_NO_ANIMATION);
                startActivity(launch);
                overridePendingTransition(0, 0);
                return true;
            }
        } catch (Exception ignored) {
        }

        if (!allowPrompt) {
            return false;
        }

        try {
            Intent prompt = new Intent(this, InstallPromptActivity.class);
            prompt.putExtra(InstallPromptActivity.EXTRA_PKG, pkg);
            prompt.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TOP);
            startActivity(prompt);
            overridePendingTransition(0, 0);
            return true;
        } catch (Exception ignored) {
            return false;
        }
    }
}
