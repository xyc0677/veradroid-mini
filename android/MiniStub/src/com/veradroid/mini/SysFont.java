// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * 面板“系统字体”（反馈 #424，R54）：纯 Java，不碰 android.*（tests-jvm 里直接测）。
 * 候选列表由宿主写（container.sh 的 sysfont_list → /dev/kfb/ctl/fonts，每行“Android 路径|字节数”），
 * 选好后写设置 SYSTEM_FONT（路径）和 SYSTEM_FONT_MODE（fallback = 补字，默认 | replace = 整体替换），重启 Mini 生效。
 */
final class SysFont {
    private SysFont() {}

    static final String MODE_FALLBACK = "fallback";
    static final String MODE_REPLACE = "replace";

    /** 宿主 sysfont_host 认的三个目录（和 settings_apply 的校验一致）；别的路径一律不收 */
    static final String DIR_USER = "/data/media/0/Fonts";
    static final String DIR_KINDLE_USER = "/data/media/0/KindleUserFonts";
    static final String DIR_KINDLE = "/data/media/0/KindleFonts";

    static final class Entry {
        final String path;
        final long size;
        Entry(String path, long size) { this.path = path; this.size = size; }
    }

    /** 解析 ctl/fonts。不认的目录、子目录、带 .. / 引号 / $ / ` / \ 的路径都丢掉；同一路径只留一次 */
    static List<Entry> parse(String text) {
        List<Entry> out = new ArrayList<Entry>();
        if (text == null) return out;
        for (String line : text.split("\n")) {
            line = line.trim();
            if (line.isEmpty()) continue;
            int bar = line.lastIndexOf('|');
            String p = bar >= 0 ? line.substring(0, bar) : line;
            long sz = -1;
            if (bar >= 0) {
                try { sz = Long.parseLong(line.substring(bar + 1).trim()); } catch (NumberFormatException e) { sz = -1; }
            }
            if (!valid(p)) continue;
            boolean dup = false;
            for (Entry e : out) if (e.path.equals(p)) { dup = true; break; }
            if (!dup) out.add(new Entry(p, sz));
        }
        return out;
    }

    static boolean valid(String p) {
        if (p == null) return false;
        int slash = p.lastIndexOf('/');
        if (slash <= 0) return false;
        String dir = p.substring(0, slash);
        String name = p.substring(slash + 1);
        if (!(DIR_USER.equals(dir) || DIR_KINDLE_USER.equals(dir) || DIR_KINDLE.equals(dir))) return false;
        if (name.isEmpty() || name.startsWith(".") || name.contains("..")) return false;
        for (int i = 0; i < p.length(); i++) {
            char c = p.charAt(i);
            if (c == '\'' || c == '"' || c == '$' || c == '`' || c == '\\' || c == '|' || c < 0x20) return false;
        }
        String low = name.toLowerCase(java.util.Locale.ROOT);
        return low.endsWith(".ttf") || low.endsWith(".otf") || low.endsWith(".ttc");
    }

    static String fileName(String p) {
        if (p == null || p.isEmpty()) return "";
        int s = p.lastIndexOf('/');
        return s >= 0 ? p.substring(s + 1) : p;
    }

    /** 字体来源，给用户看 */
    static String source(String p) {
        if (p == null) return "";
        if (p.startsWith(DIR_USER + "/")) return "veradroid-mini/fonts";
        if (p.startsWith(DIR_KINDLE_USER + "/")) return "Kindle 的 fonts 文件夹";
        if (p.startsWith(DIR_KINDLE + "/")) return "Kindle 自带";
        return "";
    }

    static String label(Entry e) {
        String s = fileName(e.path) + "（" + source(e.path);
        if (e.size > 0) {
            long kb = (e.size + 1023) / 1024;
            s += kb >= 1024 ? "，" + (kb * 10 / 1024) / 10.0 + " MB" : "，" + kb + " KB";
        }
        return s + "）";
    }

    static String mode(String v) { return MODE_REPLACE.equals(v) ? MODE_REPLACE : MODE_FALLBACK; }

    static String modeName(String v) { return MODE_REPLACE.equals(mode(v)) ? "整体替换" : "补字"; }

    /** 设置里存的当前字体（空 = 原样） */
    static String cur(Map<String, String> s) {
        String v = s == null ? null : s.get("SYSTEM_FONT");
        if (v == null) return "";
        v = v.trim();
        if (v.length() >= 2 && v.startsWith("'") && v.endsWith("'")) v = v.substring(1, v.length() - 1);
        return "default".equals(v) || "none".equals(v) ? "" : v;
    }

    /** 选了但还没生效（要重启 Mini）：设置和这次开机实际用的（SYSTEM_FONT_LIVE / _LIVE_MODE）不一样 */
    static boolean pending(Map<String, String> s) {
        String want = cur(s);
        String live = s == null || s.get("SYSTEM_FONT_LIVE") == null ? "" : s.get("SYSTEM_FONT_LIVE").trim();
        if (!want.equals(live)) return true;
        if (want.isEmpty()) return false;
        String lm = s.get("SYSTEM_FONT_LIVE_MODE");
        return !mode(s.get("SYSTEM_FONT_MODE")).equals(mode(lm == null ? null : lm.trim()));
    }

    /** 宿主的保险生效了：带着这个字体连续两次没开机完成，现在用的是原样字体（SYSTEM_FONT_BAD = $SYS/sysfont.bad），重新选一次才再试 */
    static boolean bad(Map<String, String> s) {
        String c = cur(s);
        String b = s == null || s.get("SYSTEM_FONT_BAD") == null ? "" : s.get("SYSTEM_FONT_BAD").trim();
        return !c.isEmpty() && c.equals(b);
    }

    /** 按钮上显示的名字：去掉扩展名（按钮窄，长名字会被截断） */
    static String shortName(String p) {
        String n = fileName(p);
        int dot = n.lastIndexOf('.');
        return dot > 0 ? n.substring(0, dot) : n;
    }

    /** 按钮上的字（选了以后、重启前也用 pendingText） */
    static String pendingText(String path) { return "系统字体（重启后生效）：" + (path == null || path.isEmpty() ? "原样" : shortName(path)); }

    /** 按钮上的字 */
    static String buttonText(Map<String, String> s) {
        String c = cur(s);
        // 状态写在名字前面：按钮窄，长字体名会被截掉后半截
        String n = c.isEmpty() ? "原样" : shortName(c);
        if (bad(s)) return "系统字体（没能开机，已退回原样）：" + n;
        return pending(s) ? "系统字体（重启后生效）：" + n : "系统字体：" + n;
    }

    /** 选择框里的条目：第一项“原样”，后面是候选；checked 返回在 out[0] */
    static String[] items(List<Entry> list, String cur, int[] checked) {
        String[] it = new String[list.size() + 1];
        it[0] = "不用（原样字体）";
        int ck = cur == null || cur.isEmpty() ? 0 : -1;
        for (int i = 0; i < list.size(); i++) {
            it[i + 1] = label(list.get(i));
            if (list.get(i).path.equals(cur)) ck = i + 1;
        }
        if (checked != null && checked.length > 0) checked[0] = ck;
        return it;
    }
}
