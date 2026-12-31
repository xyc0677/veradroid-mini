package com.veradroid.mini;

import java.util.ArrayList;
import java.util.List;

/** #196：翻页键落空时挑哪个列表滚、方向、无障碍服务列表的增删、宿主开关。 */
public class PageScrollTest {
    static int fails = 0;
    static void eq(Object want, Object got, String what) {
        if (want == null ? got != null : !want.equals(got)) { System.out.println("FAIL " + what + ": want " + want + " got " + got); fails++; }
    }
    static PageScroll.Cand c(int win, int order, int top, int bottom) { return new PageScroll.Cand(win, order, top, bottom, true, true, false); }

    public static void main(String[] a) {
        final int H = 1696;
        List<PageScroll.Cand> cs = new ArrayList<PageScroll.Cand>();
        eq(-1, PageScroll.pick(cs, H), "nothing scrollable");
        cs.add(c(0, 5, 100, 1600));                       // 书架
        eq(0, PageScroll.pick(cs, H), "only the shelf");
        cs.add(c(0, 40, 400, 1300));                      // 同一窗口里后加的文件夹层
        eq(1, PageScroll.pick(cs, H), "overlay drawn later wins in the same window");
        cs.add(c(0, 50, 1400, 1500));                     // 太矮（底部一排按钮之类）
        eq(1, PageScroll.pick(cs, H), "too short is skipped");
        cs.add(new PageScroll.Cand(0, 60, 200, 900, true, true, true));   // 横向一排封面
        eq(1, PageScroll.pick(cs, H), "horizontal row is skipped");
        cs.add(new PageScroll.Cand(0, 70, 200, 1500, false, true, false)); // 看不见
        eq(1, PageScroll.pick(cs, H), "invisible is skipped");
        cs.add(c(1, 99, 100, 1600));                      // 下面的窗口（对话框后面的活动窗口）
        eq(1, PageScroll.pick(cs, H), "upper window beats lower window even with a later order");
        List<PageScroll.Cand> d = new ArrayList<PageScroll.Cand>();
        d.add(c(1, 3, 100, 1600));
        d.add(c(0, 2, 300, 1200));                        // 对话框窗口在上
        eq(1, PageScroll.pick(d, H), "dialog window on top");

        eq(true, PageScroll.forward(-1), "volume down = next page");
        eq(false, PageScroll.forward(1), "volume up = previous page");

        eq(true, PageScroll.due(1000, 0), "first press");
        eq(false, PageScroll.due(1050, 1000), "repeat 50 ms later is dropped");
        eq(true, PageScroll.due(1300, 1000), "300 ms later scrolls again");
        eq(true, PageScroll.due(10, 5000), "clock went back");

        String me = "com.veradroid.mini/com.veradroid.mini.ScrollA11yService";
        eq(me, PageScroll.addService(null, me), "add to empty");
        eq(me, PageScroll.addService("", me), "add to blank");
        eq("a/.B:" + me, PageScroll.addService("a/.B", me), "keep others");
        eq("a/.B:" + me, PageScroll.addService("a/.B:" + me, me), "no duplicate");
        eq("a/.B", PageScroll.removeService("a/.B:" + me, me), "remove keeps others");
        eq("", PageScroll.removeService(me, me), "remove last");
        eq("a/.B:c/.D", PageScroll.removeService("a/.B:" + me + ":c/.D", me), "remove from middle");
        eq("", PageScroll.removeService(null, me), "remove from null");

        eq(true, PageScroll.wanted("1"), "ctl 1");
        eq(true, PageScroll.wanted("1\n"), "ctl 1 newline");
        eq(false, PageScroll.wanted("0"), "ctl 0");
        eq(false, PageScroll.wanted(null), "no ctl");

        if (fails > 0) System.exit(1);
        System.out.println("PageScrollTest: ok");
    }
}
