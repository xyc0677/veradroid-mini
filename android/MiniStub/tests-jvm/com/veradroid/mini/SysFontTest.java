// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

/** 面板“系统字体”（#424）的纯 Java 部分：解析宿主列表、校验路径、按钮文字、是否待重启 */
public final class SysFontTest {
    static int fail = 0;
    static void check(boolean c, String what) { if (!c) { System.out.println("FAIL " + what); fail = 1; } }

    public static void main(String[] a) {
        String txt = "/data/media/0/Fonts/NotoSansSymbols2-Regular.ttf|654321\n"
                + "/data/media/0/KindleUserFonts/京华老宋体.ttf|12345678\n"
                + "/data/media/0/KindleFonts/STHeitiMedium.ttc|9000000\n"
                + "/data/media/0/Fonts/NotoSansSymbols2-Regular.ttf|654321\n"   // 重复
                + "/data/media/0/Fonts/sub/x.ttf|100000\n"                       // 子目录
                + "/data/media/0/Fonts/../etc.ttf|100000\n"
                + "/system/fonts/Roboto-Regular.ttf|100000\n"                    // 不认的目录
                + "/data/media/0/Fonts/a'b.ttf|100000\n"
                + "/data/media/0/Fonts/readme.txt|100\n"
                + "/data/media/0/Fonts/.hidden.ttf|100000\n"
                + "garbage\n\n";
        List<SysFont.Entry> l = SysFont.parse(txt);
        check(l.size() == 3, "parse keeps 3 valid entries, got " + l.size());
        check(l.get(0).path.equals("/data/media/0/Fonts/NotoSansSymbols2-Regular.ttf") && l.get(0).size == 654321, "first entry");
        check(SysFont.source(l.get(1).path).equals("Kindle 的 fonts 文件夹"), "kindle user fonts source");
        check(SysFont.source(l.get(2).path).equals("Kindle 自带"), "kindle builtin source");
        check(SysFont.label(l.get(0)).equals("NotoSansSymbols2-Regular.ttf（veradroid-mini/fonts，639 KB）"), "label: " + SysFont.label(l.get(0)));
        check(SysFont.label(l.get(1)).startsWith("京华老宋体.ttf（Kindle 的 fonts 文件夹，11.7 MB"), "label MB: " + SysFont.label(l.get(1)));
        check(SysFont.parse(null).isEmpty() && SysFont.parse("").isEmpty(), "empty input");

        check(SysFont.mode(null).equals("fallback") && SysFont.mode("x").equals("fallback") && SysFont.mode("replace").equals("replace"), "mode default fallback");
        check(SysFont.modeName(null).equals("补字") && SysFont.modeName("replace").equals("整体替换"), "mode names");

        Map<String, String> s = new HashMap<String, String>();
        check(SysFont.buttonText(s).equals("系统字体：原样"), "no font: " + SysFont.buttonText(s));
        s.put("SYSTEM_FONT", "/data/media/0/Fonts/NotoSansSymbols2-Regular.ttf");
        s.put("SYSTEM_FONT_MODE", "fallback");
        check(SysFont.pending(s), "chosen but not live -> pending");
        check(SysFont.buttonText(s).equals("系统字体（重启后生效）：NotoSansSymbols2-Regular"), "pending text");
        s.put("SYSTEM_FONT_LIVE", "/data/media/0/Fonts/NotoSansSymbols2-Regular.ttf");
        s.put("SYSTEM_FONT_LIVE_MODE", "fallback");
        check(!SysFont.pending(s), "live == chosen -> not pending");
        s.put("SYSTEM_FONT_MODE", "replace");
        check(SysFont.pending(s), "mode changed -> pending");
        s.put("SYSTEM_FONT_LIVE", "");
        s.put("SYSTEM_FONT_BAD", "/data/media/0/Fonts/NotoSansSymbols2-Regular.ttf");
        check(SysFont.bad(s) && SysFont.buttonText(s).equals("系统字体（没能开机，已退回原样）：NotoSansSymbols2-Regular"), "bad font shown: " + SysFont.buttonText(s));
        s.put("SYSTEM_FONT_BAD", "");
        check(!SysFont.bad(s), "no bad record");
        s.put("SYSTEM_FONT", "'default'");
        s.put("SYSTEM_FONT_LIVE", "");
        check(SysFont.cur(s).isEmpty() && !SysFont.pending(s), "default == stock, not pending");

        check(SysFont.pendingText("").equals("系统字体（重启后生效）：原样"), "pendingText stock");
        int[] ck = new int[1];
        String[] it = SysFont.items(l, "/data/media/0/KindleUserFonts/京华老宋体.ttf", ck);
        check(it.length == 4 && it[0].equals("不用（原样字体）") && ck[0] == 2, "items/checked");
        SysFont.items(l, "", ck);
        check(ck[0] == 0, "stock checked first");
        if (fail != 0) System.exit(1);
        System.out.println("SysFontTest OK");
    }
}
