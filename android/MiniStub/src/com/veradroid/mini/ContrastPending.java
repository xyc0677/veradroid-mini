// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

/**
 * 面板对比度显示哪个值（#432 KPW3：调了没效果、重开面板又是 1.3）。纯 Java（tests-jvm/ContrastPendingTest）。
 * 面板写了 KFB_CONTRAST 以后，宿主要存好、发给显示桥以后才在 /dev/kfb/settings 里发布新值；老机型上这要几秒。
 * 这期间重开面板读到的还是旧值，再点一下又从旧值算起。所以刚改过（HOLD_MS 内）、宿主还没发布出来时显示刚改的值。
 */
final class ContrastPending {
    private ContrastPending() {}

    static final long HOLD_MS = 15000L;

    /** 两个值算不算一样（都是一位小数） */
    static boolean same(float a, float b) { return Math.abs(a - b) < 0.05f; }

    /** pending < 0 = 没有待生效的值 */
    static float shown(float published, float pending, long pendingAt, long now) {
        if (pending >= 0f && now - pendingAt < HOLD_MS && !same(published, pending)) return pending;
        return published;
    }
}
