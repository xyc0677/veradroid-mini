package com.veradroid.mini;

/**
 * 面板防误点（R59，反馈 #458 KT6）：判断一次触摸是“点按”还是“划动”。纯 Java（tests/tapguard_test.sh 的 JVM 部分）。
 *
 * 标准 ScrollView 只在竖向移动超过 touchSlop 时把按钮的点按收回（ACTION_CANCEL）；下面三种情况它不管，抬手照样算点了按钮：
 *  1. 横向 / 斜着划：ScrollView 只看竖向，面板的按钮又几乎整行宽，手指一直在按钮里，View 自己也不取消；
 *  2. 刚滚完（甩动停下、墨水屏还没刷到新位置）：手指照着屏幕上的旧画面点，点到的是滚上来的另一个按钮；
 *  3. 宿主 veradroid-input 的点按死区（TAP_PX，KT6 上约 22 px）：手指落下后移动不到这么多就抬起，Android 只收到原地的
 *     按下 + 抬起，App 看不出来动过（这一种 App 管不了，只能靠把容易误点的按钮挪开，见 MiniPanelActivity 的推荐设置按钮）。
 * 这里管 1 和 2：从按下点起任一方向移动超过 slop，或者按下时离上次滚动不到 settleMs，这次触摸就不算点按。
 */
final class TapGuard {
    /** 滚动停下后这么久里落下的手指不算点按（墨水屏 DU 刷新 + 宿主滚动收尾大约要这么久） */
    static final long SETTLE_MS = 300L;

    private final int slop;
    private final long settleMs;
    private float x0, y0;
    private boolean down, swipe;
    private long lastScrollAt = Long.MIN_VALUE / 2;

    TapGuard(int slopPx, long settleMs) {
        this.slop = Math.max(1, slopPx);
        this.settleMs = settleMs;
    }

    /** 按下；返回 true = 这次触摸一开始就不算点按（刚滚过） */
    boolean down(float x, float y, long t) {
        x0 = x;
        y0 = y;
        down = true;
        swipe = t - lastScrollAt < settleMs;
        return swipe;
    }

    /** 移动；返回这次触摸现在是不是划动 */
    boolean move(float x, float y) {
        if (down && !swipe && (Math.abs(x - x0) > slop || Math.abs(y - y0) > slop)) swipe = true;
        return swipe;
    }

    /** 抬手；返回 true = 不能触发点击 */
    boolean up(float x, float y) {
        boolean s = move(x, y);
        down = false;
        return s;
    }

    void cancel() { down = false; }

    /** 内容滚动了（ScrollView.onScrollChanged） */
    void scrolled(long t) {
        lastScrollAt = t;
        if (down) swipe = true;
    }

    boolean swiping() { return swipe; }
}
