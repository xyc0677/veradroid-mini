// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

/** 面板对比度待生效值（#432）：javac + java 直接跑，全过退出 0 */
public final class ContrastPendingTest {
    private static int fail = 0;

    private static void eq(String what, float want, float got) {
        if (Math.abs(want - got) > 0.001f) { System.out.println("FAIL " + what + ": want " + want + " got " + got); fail++; }
    }

    public static void main(String[] a) {
        // 刚改成 1.4，宿主还发布着 1.3：重开面板显示 1.4
        eq("pending shown while host lags", 1.4f, ContrastPending.shown(1.3f, 1.4f, 1000L, 3000L));
        // 宿主发布了 1.4：显示发布的
        eq("published once caught up", 1.4f, ContrastPending.shown(1.4f, 1.4f, 1000L, 3000L));
        // 超过 15 秒宿主还是 1.3：以宿主实际生效的为准
        eq("host value after hold", 1.3f, ContrastPending.shown(1.3f, 1.4f, 1000L, 1000L + ContrastPending.HOLD_MS));
        // 没有待生效的值
        eq("no pending", 1.3f, ContrastPending.shown(1.3f, -1f, 0L, 5000L));
        // 宿主那边又被改成别的（比如恢复默认）且已过时限
        eq("other value later", 2.0f, ContrastPending.shown(2.0f, 1.4f, 0L, 20000L));
        if (!ContrastPending.same(1.4f, 1.4000001f) || ContrastPending.same(1.3f, 1.4f)) { System.out.println("FAIL same()"); fail++; }
        if (fail == 0) System.out.println("ContrastPendingTest OK");
        System.exit(fail == 0 ? 0 : 1);
    }
}
