package com.veradroid.mini;

import android.content.Context;
import android.os.SystemClock;
import android.view.MotionEvent;
import android.view.ViewConfiguration;
import android.widget.ScrollView;

/**
 * 面板的竖向滚动区，带防误点（R59，#458，规则见 TapGuard）。
 * 手指的轨迹在 dispatchTouchEvent 里记（子控件 requestDisallowInterceptTouchEvent 以后也看得到）；
 * 只在抬手那一下（划过了）或按下那一下（刚滚过）拦截：按钮收到 ACTION_CANCEL，不触发点击。
 * 移动途中不拦横向移动，背光 / 色温滑块拖动不受影响（滑块开始拖动后会禁止父控件拦截，抬手也就不拦）。
 */
class GuardScrollView extends ScrollView {
    final TapGuard guard;

    GuardScrollView(Context c) {
        super(c);
        guard = new TapGuard(ViewConfiguration.get(c).getScaledTouchSlop(), TapGuard.SETTLE_MS);
    }

    @Override
    public boolean dispatchTouchEvent(MotionEvent e) {
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_DOWN: guard.down(e.getX(), e.getY(), SystemClock.uptimeMillis()); break;
            case MotionEvent.ACTION_MOVE: guard.move(e.getX(), e.getY()); break;
            case MotionEvent.ACTION_POINTER_DOWN: guard.scrolled(SystemClock.uptimeMillis()); break;   // 两指：不算点按
            default: break;
        }
        boolean r = super.dispatchTouchEvent(e);
        int a = e.getActionMasked();
        if (a == MotionEvent.ACTION_UP || a == MotionEvent.ACTION_CANCEL) guard.cancel();
        return r;
    }

    @Override
    public boolean onInterceptTouchEvent(MotionEvent e) {
        if (super.onInterceptTouchEvent(e)) return true;
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_DOWN: return guard.swiping();   // 刚滚过：整次触摸交给滚动区，按钮收不到
            case MotionEvent.ACTION_UP: return guard.up(e.getX(), e.getY());   // 划过了：按钮收到 CANCEL
            default: return false;
        }
    }

    @Override
    protected void onScrollChanged(int l, int t, int oldl, int oldt) {
        super.onScrollChanged(l, t, oldl, oldt);
        if (t != oldt) guard.scrolled(SystemClock.uptimeMillis());
    }
}
