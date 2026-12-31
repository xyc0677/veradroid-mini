// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

/**
 * 应用没接的翻页键改成滚一屏（#196）里不碰 Android 的那部分，JVM 上能测（tests-jvm/PageScrollTest）。
 *
 * 挑哪个列表滚：候选 = 屏幕上看得见、能滚、高度不少于屏幕五分之一、不是横着的一排（RecyclerView 横向列表
 * 的 CollectionInfo 是 1 行 N 列）。窗口从上往下找（浮窗 / 对话框在上），同一个窗口里取遍历顺序最后的那个
 * （画在最上面：书架上弹出的文件夹层比后面的书架晚加进来）。
 */
final class PageScroll {
    private PageScroll() {}

    /** 一个候选：win = 所在窗口从上往下数第几个（0 = 最上面），order = 在该窗口里的前序遍历序号。 */
    static final class Cand {
        final int win, order, top, bottom;
        final boolean visible, scrollable, horizontalRow;
        Cand(int win, int order, int top, int bottom, boolean visible, boolean scrollable, boolean horizontalRow) {
            this.win = win; this.order = order; this.top = top; this.bottom = bottom;
            this.visible = visible; this.scrollable = scrollable; this.horizontalRow = horizontalRow;
        }
    }

    static boolean usable(Cand c, int screenH) {
        if (c == null || !c.visible || !c.scrollable || c.horizontalRow) return false;
        int min = screenH > 0 ? screenH / 5 : 0;
        return c.bottom - c.top >= min && c.bottom > c.top;
    }

    /** 返回要滚的那个在 cs 里的下标，没有合适的返回 -1。 */
    static int pick(java.util.List<Cand> cs, int screenH) {
        int best = -1;
        for (int i = 0; i < cs.size(); i++) {
            Cand c = cs.get(i);
            if (!usable(c, screenH)) continue;
            if (best < 0) { best = i; continue; }
            Cand b = cs.get(best);
            if (c.win < b.win || (c.win == b.win && c.order > b.order)) best = i;
        }
        return best;
    }

    /** 音量调节方向（AudioManager.ADJUST_LOWER = -1 是“音量-” = 下一页）→ true = 往后滚；0（松键时的 ADJUST_SAME）不处理，调用方先挡掉。 */
    static boolean forward(int direction) { return direction < 0; }

    /** 两次滚动至少隔这么久（毫秒）：实体翻页键一按一放是一下（veradroid-input 只发原子的按下 / 松开），按住时的系统重复被压住。 */
    static final long MIN_GAP_MS = 300;

    static boolean due(long now, long last) { return last == 0 || now - last >= MIN_GAP_MS || now < last; }

    /** Settings.Secure enabled_accessibility_services（冒号分隔）里加上 comp；已在就原样返回。 */
    static String addService(String list, String comp) {
        if (list == null || list.length() == 0) return comp;
        for (String s : list.split(":")) if (s.equalsIgnoreCase(comp)) return list;
        return list + ":" + comp;
    }

    /** 从列表里去掉 comp（别人的服务原样留着）；去完是空的返回 ""。 */
    static String removeService(String list, String comp) {
        if (list == null || list.length() == 0) return "";
        StringBuilder sb = new StringBuilder();
        for (String s : list.split(":")) {
            if (s.length() == 0 || s.equalsIgnoreCase(comp)) continue;
            if (sb.length() > 0) sb.append(':');
            sb.append(s);
        }
        return sb.toString();
    }

    /** 宿主写的 /dev/kfb/ctl/pagekeys 的内容：第一行是 "1" 才开（这台有实体翻页键）。 */
    static boolean wanted(String firstLine) {
        return firstLine != null && "1".equals(firstLine.trim());
    }
}
