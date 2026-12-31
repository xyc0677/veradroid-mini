package com.veradroid.mini;

/** R59（#458）：面板滚动区防误点——什么样的触摸抬手时不算点按。 */
public class TapGuardTest {
    static int fails = 0;
    static void eq(boolean want, boolean got, String what) {
        if (want != got) { System.out.println("FAIL " + what + ": want " + want + " got " + got); fails++; }
    }

    public static void main(String[] a) {
        final int slop = 15;   // KT6 上 8dp 左右
        TapGuard g = new TapGuard(slop, TapGuard.SETTLE_MS);

        // 原地点按、带一点抖动：照常点
        eq(false, g.down(500, 1300, 10000), "tap down");
        eq(false, g.move(505, 1296), "jitter inside slop");
        eq(false, g.up(503, 1298), "tap up -> click");

        // 竖着往上划（从按钮上起手）：不点
        g.down(500, 1300, 20000);
        g.move(500, 1290);
        eq(true, g.move(500, 1250), "vertical swipe past slop");
        eq(true, g.up(500, 1100), "vertical swipe -> no click");

        // 横着 / 斜着划，手指一直在整行宽的按钮里（ScrollView 不管横向）：不点
        g.down(200, 1300, 30000);
        eq(true, g.up(400, 1305), "horizontal move, no MOVE events, judged at UP");
        g.down(200, 1300, 31000);
        g.move(230, 1290);
        eq(true, g.up(230, 1290), "diagonal move past slop");

        // 走出去又回到原处（宿主死区把小动作吃掉以后，Android 看到的是跳一下再回来）：只要中途超过过 slop 就不算点按
        g.down(500, 1300, 40000);
        g.move(500, 1260);
        eq(true, g.up(500, 1300), "went out and came back -> no click");

        // 刚滚完（甩动停下 / 墨水屏还没刷到）：落下的手指不算点按
        g.scrolled(50000);
        eq(true, g.down(500, 1300, 50100), "down 100 ms after scroll");
        eq(true, g.up(500, 1300), "-> no click");
        eq(true, g.down(500, 1300, 50000 + TapGuard.SETTLE_MS - 1), "still settling");
        g.up(500, 1300);
        eq(false, g.down(500, 1300, 50000 + TapGuard.SETTLE_MS), "settled");
        eq(false, g.up(500, 1300), "-> click again");

        // 手指按着时内容滚了：不算点按
        g.down(500, 1300, 60000);
        g.scrolled(60050);
        eq(true, g.up(500, 1300), "content scrolled under the finger");

        // 上一次的划动不影响下一次点按
        g.down(500, 1300, 70000);
        g.up(500, 1000);
        eq(false, g.down(100, 200, 71000), "next touch starts clean");
        eq(false, g.up(101, 201), "next tap clicks");

        // 正好等于 slop 还算点按（超过才算划）
        g.down(0, 0, 80000);
        eq(false, g.up(slop, -slop), "exactly slop");

        if (fails > 0) { System.out.println("TapGuardTest: " + fails + " failed"); System.exit(1); }
        System.out.println("TapGuardTest: ok");
    }
}
