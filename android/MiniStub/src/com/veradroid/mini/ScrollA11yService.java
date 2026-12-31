// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import android.accessibilityservice.AccessibilityService;
import android.content.ComponentName;
import android.content.ContentResolver;
import android.content.Context;
import android.graphics.Rect;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.provider.Settings;
import android.util.Log;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityWindowInfo;

import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.List;

/**
 * 把最上面那个列表滚一屏（#196，PageKeyService 收到应用没接住的翻页键时叫）。
 *
 * 用无障碍的 ACTION_SCROLL_FORWARD / BACKWARD：列表自己按可见高度滚一屏（RecyclerView 直接跳过去，没有惯性），
 * 浮窗、对话框、同一窗口里盖上来的一层都找得到，不用猜它在屏幕哪儿（模拟手指滑可能落在浮窗外面把它关掉）。
 *
 * Android 7 上开着无障碍服务时，每个应用的界面事件都要同步报给系统，墨水屏机器上不想一直开着：
 * 平时关着，第一次要滚时才写 Settings.Secure 打开（MiniStub 是平台签名，有 WRITE_SECURE_SETTINGS），
 * 连上后补做那一下；连续 IDLE_MS 没再用就自己关掉。
 */
public class ScrollA11yService extends AccessibilityService {
    private static final String TAG = "VeraDroidMini";
    private static final long IDLE_MS = 3 * 60 * 1000L;
    private static final long PENDING_MS = 5000L;

    private static ScrollA11yService sInstance;
    private static boolean sPendingFwd;
    private static long sPendingAt;

    private final Handler mHandler = new Handler(Looper.getMainLooper());
    private final Runnable mIdleOff = new Runnable() {
        @Override
        public void run() {
            Log.i(TAG, "page keys: scroll helper idle, turning it off");
            turnOff(ScrollA11yService.this);
        }
    };

    static String component(Context c) {
        return new ComponentName(c, ScrollA11yService.class).flattenToString();
    }

    /** 主线程调（VolumeProvider 回调）。服务连着就直接滚，没连着就打开它，连上后补做。 */
    static void request(Context c, boolean fwd) {
        ScrollA11yService s = sInstance;
        if (s != null) {
            s.scroll(fwd);
            return;
        }
        sPendingFwd = fwd;
        sPendingAt = SystemClock.uptimeMillis();
        turnOn(c);
    }

    static void turnOn(Context c) {
        try {
            ContentResolver cr = c.getContentResolver();
            String cur = Settings.Secure.getString(cr, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
            String want = PageScroll.addService(cur, component(c));
            if (!want.equals(cur)) Settings.Secure.putString(cr, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, want);
            if (Settings.Secure.getInt(cr, Settings.Secure.ACCESSIBILITY_ENABLED, 0) != 1)
                Settings.Secure.putInt(cr, Settings.Secure.ACCESSIBILITY_ENABLED, 1);
        } catch (Throwable t) {
            Log.w(TAG, "page keys: cannot enable scroll helper: " + t);
        }
    }

    /** 从已开的无障碍服务里去掉自己；别人的不动，列表空了才关总开关。 */
    static void turnOff(Context c) {
        try {
            ContentResolver cr = c.getContentResolver();
            String cur = Settings.Secure.getString(cr, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
            if (cur == null || cur.length() == 0) return;
            String want = PageScroll.removeService(cur, component(c));
            if (want.equals(cur)) return;
            Settings.Secure.putString(cr, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, want);
            if (want.length() == 0) Settings.Secure.putInt(cr, Settings.Secure.ACCESSIBILITY_ENABLED, 0);
        } catch (Throwable t) {
            Log.w(TAG, "page keys: cannot disable scroll helper: " + t);
        }
    }

    @Override
    protected void onServiceConnected() {
        super.onServiceConnected();
        sInstance = this;
        mHandler.removeCallbacks(mIdleOff);
        mHandler.postDelayed(mIdleOff, IDLE_MS);
        if (sPendingAt != 0 && SystemClock.uptimeMillis() - sPendingAt < PENDING_MS) {
            final boolean fwd = sPendingFwd;
            // 刚连上时窗口表可能还没给全，稍等一下再找列表
            mHandler.postDelayed(new Runnable() {
                @Override
                public void run() { scroll(fwd); }
            }, 150);
        }
        sPendingAt = 0;
    }

    @Override
    public boolean onUnbind(android.content.Intent intent) {
        if (sInstance == this) sInstance = null;
        mHandler.removeCallbacks(mIdleOff);
        return super.onUnbind(intent);
    }

    @Override
    public void onDestroy() {
        if (sInstance == this) sInstance = null;
        mHandler.removeCallbacks(mIdleOff);
        super.onDestroy();
    }

    @Override
    public void onAccessibilityEvent(AccessibilityEvent event) {
    }

    @Override
    public void onInterrupt() {
    }

    void scroll(boolean fwd) {
        mHandler.removeCallbacks(mIdleOff);
        mHandler.postDelayed(mIdleOff, IDLE_MS);
        int screenH = getResources().getDisplayMetrics().heightPixels;
        List<AccessibilityNodeInfo> roots = new ArrayList<AccessibilityNodeInfo>();
        try {
            List<AccessibilityWindowInfo> ws = new ArrayList<AccessibilityWindowInfo>(getWindows());
            Collections.sort(ws, new Comparator<AccessibilityWindowInfo>() {
                @Override
                public int compare(AccessibilityWindowInfo a, AccessibilityWindowInfo b) {
                    return b.getLayer() - a.getLayer();   // 上面的在前
                }
            });
            for (AccessibilityWindowInfo w : ws) {
                if (w.getType() != AccessibilityWindowInfo.TYPE_APPLICATION) continue;   // 输入法、系统浮层（时间小窗、白条）不算
                AccessibilityNodeInfo r = w.getRoot();
                if (r != null) roots.add(r);
            }
        } catch (Throwable t) {
            Log.w(TAG, "page keys: windows: " + t);
        }
        if (roots.isEmpty()) {
            AccessibilityNodeInfo r = getRootInActiveWindow();
            if (r != null) roots.add(r);
        }
        List<PageScroll.Cand> cs = new ArrayList<PageScroll.Cand>();
        List<AccessibilityNodeInfo> nodes = new ArrayList<AccessibilityNodeInfo>();
        Rect b = new Rect();
        for (int wi = 0; wi < roots.size(); wi++) {
            List<AccessibilityNodeInfo> stack = new ArrayList<AccessibilityNodeInfo>();
            stack.add(roots.get(wi));
            int order = 0;
            while (!stack.isEmpty() && order < 3000) {
                AccessibilityNodeInfo n = stack.remove(stack.size() - 1);
                if (n == null) continue;
                order++;
                if (n.isScrollable()) {
                    n.getBoundsInScreen(b);
                    AccessibilityNodeInfo.CollectionInfo ci = n.getCollectionInfo();
                    boolean row = ci != null && ci.getRowCount() == 1 && ci.getColumnCount() > 1;
                    cs.add(new PageScroll.Cand(wi, order, b.top, b.bottom, n.isVisibleToUser(), true, row));
                    nodes.add(n);
                }
                // 前序：子节点倒着压栈，先弹出第一个
                for (int i = n.getChildCount() - 1; i >= 0; i--) stack.add(n.getChild(i));
            }
        }
        int k = PageScroll.pick(cs, screenH);
        if (k < 0) {
            Log.i(TAG, "page keys: nothing to scroll (" + cs.size() + " scrollable)");
            return;
        }
        AccessibilityNodeInfo n = nodes.get(k);
        boolean ok = n.performAction(fwd ? AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
                : AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD);
        Log.i(TAG, "page keys: scroll " + (fwd ? "forward" : "backward") + " " + n.getClassName() + " -> " + ok);
    }
}
