// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

/** ReaderPage.classify：微信读书的阅读页放开点屏翻页，别的界面盖住，不认识的应用保持整个应用生效，自己的界面不动。 */
public class ReaderPageTest {
    static int bad = 0;
    static void eq(String what, int got, int want) {
        if (got != want) { System.out.println("FAIL " + what + ": got " + got + ", want " + want); bad++; }
    }
    public static void main(String[] a) {
        String me = "com.veradroid.mini";
        eq("eink reader", ReaderPage.classify("com.tencent.weread.eink", "com.tencent.weread.ReaderFragmentActivity", me), ReaderPage.READER);
        eq("eink shelf", ReaderPage.classify("com.tencent.weread.eink", "com.tencent.weread.WeReadFragmentActivity", me), ReaderPage.OTHER);
        eq("eink launcher", ReaderPage.classify("com.tencent.weread.eink", "com.tencent.weread.LauncherActivity", me), ReaderPage.OTHER);
        eq("phone edition reader", ReaderPage.classify("com.tencent.weread", "com.tencent.weread.ReaderFragmentActivity", me), ReaderPage.READER);
        eq("another reading page (name contains reader) keeps the zones", ReaderPage.classify("com.tencent.weread.eink", "com.tencent.weread.ComicReaderFragmentActivity", me), ReaderPage.READER);
        eq("weread itself has 'read' in the package, not in the class", ReaderPage.classify("com.tencent.weread.eink", "com.tencent.weread.eink.SettingActivity", me), ReaderPage.OTHER);
        eq("eink, no class", ReaderPage.classify("com.tencent.weread.eink", null, me), ReaderPage.UNKNOWN);
        eq("our own panel", ReaderPage.classify(me, "com.veradroid.mini.MiniPanelActivity", me), ReaderPage.OURS);
        eq("another reader app", ReaderPage.classify("org.koreader.launcher", "org.koreader.launcher.MainActivity", me), ReaderPage.UNKNOWN);
        eq("no package", ReaderPage.classify(null, "x", me), ReaderPage.UNKNOWN);
        eq("empty package", ReaderPage.classify("", "x", me), ReaderPage.UNKNOWN);
        if (bad == 0) System.out.println("ReaderPageTest: PASS");
        System.exit(bad == 0 ? 0 : 1);
    }
}
