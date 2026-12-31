// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

/**
 * “最前面的界面是不是阅读页”的判断（纯 Java，不碰 Android，tests/reader_page_test.sh 在 JVM 上测）。
 *
 * 点屏幕两侧翻页（TapZones）以前对整个微信读书都生效：书架、书城、搜索结果上点两侧也被换成翻页键，书架跟着滚、点不开书
 * （反馈 #645 / #646 / #650，KPW4 Mini 0.4.122）。微信读书的阅读页是单独的 Activity（ReaderFragmentActivity，
 * 30 份真机诊断里它出现 1344 次），别的界面都在 WeReadFragmentActivity 里，所以按最前面的 Activity 分得开。
 */
final class ReaderPage {
    private ReaderPage() { }

    static final int READER = 1;     // 阅读页：点屏翻页照常
    static final int OTHER = 0;      // 这个应用的别的界面：盖住，点按原样交给应用
    static final int UNKNOWN = -1;   // 不认识这个应用的阅读页：和以前一样整个应用都生效
    static final int OURS = -2;      // 我们自己的界面在最前面（面板、安装提示、密码）：它们自己会盖，这里不动

    /** pkg / cls：最前面的 Activity；self：本应用包名。 */
    static int classify(String pkg, String cls, String self) {
        if (pkg == null || pkg.length() == 0) return UNKNOWN;
        if (pkg.equals(self)) return OURS;
        if (pkg.equals("com.tencent.weread.eink") || pkg.equals("com.tencent.weread")) {
            if (cls == null || cls.length() == 0) return UNKNOWN;
            // 不只认 ReaderFragmentActivity 这一个名字：类名里带 reader 的都算阅读页（和完整版 TapZoneRules.wereadPage 一样）。
            // 认错的方向要偏向旧行为：把别的页面当成阅读页 = 和以前一样；把另一种阅读页（漫画、PDF……）当成别的页面 = 点屏翻页在那里失效
            int dot = cls.lastIndexOf('.');
            String simple = (dot >= 0 ? cls.substring(dot + 1) : cls).toLowerCase(java.util.Locale.US);
            return simple.contains("reader") ? READER : OTHER;
        }
        return UNKNOWN;
    }
}
