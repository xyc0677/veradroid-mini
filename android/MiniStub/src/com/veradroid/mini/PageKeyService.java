// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.media.AudioManager;
import android.media.VolumeProvider;
import android.media.session.MediaSession;
import android.media.session.PlaybackState;
import android.os.IBinder;
import android.util.Log;

import java.io.BufferedReader;
import java.io.FileReader;

/**
 * 实体翻页键在书架、文件夹浮窗这类页面里没反应（#196，KO2 等）。
 *
 * 翻页键在 Mini 里是当音量键发给微信读书的（veradroid-input --ptmap volume）：阅读页和目录自己接住翻页；
 * 书架、文件夹浮窗不接，按键落到窗口默认处理（PhoneWindow.onKeyDown）里当成调音量吃掉了。
 * 那条默认处理把音量调节交给 MediaSessionService：有一个“正在播放”的远程音量会话时，调节发给这个会话的
 * VolumeProvider，而不是去改系统音量（MediaSessionService.dispatchAdjustVolumeLocked）。
 * 这里就挂这样一个会话：收到的调节 = 应用没接住的翻页键，交给 ScrollA11yService 把当前最上面的列表滚一屏。
 * 应用自己接住的（阅读页翻页）根本到不了这里，所以阅读页照旧。
 *
 * 只在宿主说这台有实体翻页键时开（/dev/kfb/ctl/pagekeys = 1，input.sh 起 veradroid-input 时写）；
 * 有声音在放（微信读书听书）时照旧调音乐音量，不抢音量键。
 */
public class PageKeyService extends Service {
    private static final String TAG = "VeraDroidMini";
    static final String CTL = "/dev/kfb/ctl/pagekeys";

    private MediaSession mSession;
    private long mLastScroll;

    static boolean wanted() {
        BufferedReader br = null;
        try {
            br = new BufferedReader(new FileReader(CTL));
            return PageScroll.wanted(br.readLine());
        } catch (Throwable t) {
            return false;
        } finally {
            if (br != null) try { br.close(); } catch (Throwable ignored) { }
        }
    }

    /** 桌面起来时调：要开就拉起（MiniStub 进程被杀过时补上）。 */
    static void sync(Context c) {
        if (c == null || !wanted()) return;
        try {
            c.startService(new Intent(c, PageKeyService.class));
        } catch (Throwable ignored) {
        }
    }

    @Override
    public void onCreate() {
        super.onCreate();
        if (!wanted()) return;
        try {
            MediaSession s = new MediaSession(this, "VeraDroidPageKeys");
            // 音量调节是经会话的回调线程转给 VolumeProvider 的（MediaSession.postToCallback）：没设回调就收不到
            s.setCallback(new MediaSession.Callback() { });
            s.setPlaybackToRemote(new VolumeProvider(VolumeProvider.VOLUME_CONTROL_RELATIVE, 100, 50) {
                @Override
                public void onAdjustVolume(int direction) {
                    onUnhandledVolume(direction);
                }
            });
            // 只有“正在播放”的会话才拿得到音量调节（MediaSessionStack.getDefaultVolumeSession）；远程会话不出声
            s.setPlaybackState(new PlaybackState.Builder()
                    .setState(PlaybackState.STATE_PLAYING, 0, 0f).build());
            s.setActive(true);
            mSession = s;
            Log.i(TAG, "page keys: unhandled volume keys scroll the list in front");
        } catch (Throwable t) {
            Log.w(TAG, "page keys: no media session: " + t);
        }
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (mSession == null || !wanted()) {
            stopSelf();
            return START_NOT_STICKY;
        }
        return START_STICKY;
    }

    void onUnhandledVolume(int direction) {
        if (direction == 0) return;   // 松键（ADJUST_SAME）
        try {
            AudioManager am = (AudioManager) getSystemService(Context.AUDIO_SERVICE);
            if (am != null && am.isMusicActive()) {   // 在听书：音量键照旧调音量
                am.adjustStreamVolume(AudioManager.STREAM_MUSIC, direction, AudioManager.FLAG_SHOW_UI);
                return;
            }
        } catch (Throwable ignored) {
        }
        long now = android.os.SystemClock.uptimeMillis();
        if (!PageScroll.due(now, mLastScroll)) return;   // 按住不放时系统每 50 ms 重复一次，别一口气滚出去好几屏
        mLastScroll = now;
        ScrollA11yService.request(this, PageScroll.forward(direction));
    }

    @Override
    public void onDestroy() {
        if (mSession != null) {
            try { mSession.setActive(false); mSession.release(); } catch (Throwable ignored) { }
            mSession = null;
        }
        ScrollA11yService.turnOff(this);
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}
