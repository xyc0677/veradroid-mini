package com.veradroid.mini;

import java.util.ArrayList;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 推荐设置（R34）：assets/appreco.conf（和完整版 VeraHome 的同一份，一字不差）里按包名写的推荐组合。
 * Mini 面板“更多设置”里给单应用（微信读书）一键套用 / 撤销；Mini 的点屏翻页是全局设置，只套 TAPZONE / TAPZONE_SWAP / TAPZONE_KEY。
 * class 以下的代码和完整版 VeraHome 的 AppReco 一样（tests/appreco_test.sh 在给了 VD_REPO 时比对）；纯 Java，JVM 测试 tests-jvm/.../AppRecoTest.java。
 *
 * 表的格式：<pre>&lt;包名&gt;[*] KEY=v;KEY=v[ | 一句提示]</pre>
 * 末尾 * = 前缀匹配；精确的优先，其次最长的前缀。# 开头是注释。只认下面 VALID 里的键和值，不认的整行不用。
 * 快照："u" 或 "-" + "|" + KEY=旧值;KEY=（空 = 原来没有这个键）。
 */
final class AppReco {
    private AppReco() { }

    static final String ASSET = "appreco.conf";

    /** 能推荐的键和值（都是“应用优化”里已有的按应用设置） */
    static final String[][] VALID = {
        { "TAPZONE", "0|25|33|100" }, { "TAPZONE_SWAP", "0|1" }, { "TAPZONE_KEY", "0|1" },
        { "PKTAP", "0|1" }, { "OEC_PAGEKEY", "0|1|2" }, { "KFB_SMOOTH", "1|2|3|4" },
    };

    static final class Entry {
        final String pat, note;
        final Map<String, String> spec;
        Entry(String pat, Map<String, String> spec, String note) { this.pat = pat; this.spec = spec; this.note = note; }
    }

    static boolean validKv(String k, String v) {
        for (String[] e : VALID) if (e[0].equals(k)) return v != null && v.matches(e[1]);
        return false;
    }

    /** 一行的毛病（null = 没毛病，注释和空行也是 null） */
    static String check(String line) {
        if (line == null) return null;
        String l = line.trim();
        if (l.length() == 0 || l.startsWith("#")) return null;
        String note = null;
        int bar = l.indexOf(" | ");
        if (bar >= 0) { note = l.substring(bar + 3).trim(); l = l.substring(0, bar).trim(); }
        String[] a = l.split("\\s+");
        if (a.length != 2) return "需要“包名 KEY=v;KEY=v”两段";
        if (!a[0].matches("[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z0-9_]+)+(\\.\\*|\\*)?")) return "包名不对：" + a[0];
        Map<String, String> seen = new LinkedHashMap<String, String>();
        for (String kv : a[1].split(";")) {
            int eq = kv.indexOf('=');
            if (eq <= 0) return "不是 KEY=v：" + kv;
            String k = kv.substring(0, eq), v = kv.substring(eq + 1);
            if (!validKv(k, v)) return "不能推荐的键或值：" + kv;
            if (seen.put(k, v) != null) return "键重复：" + k;
        }
        if (note != null && (note.length() == 0 || note.length() > 60 || note.indexOf('|') >= 0 || note.indexOf('#') >= 0)) return "提示要 1–60 个字，不带 | #";
        return null;
    }

    static List<Entry> parse(List<String> lines) {
        List<Entry> out = new ArrayList<Entry>();
        if (lines == null) return out;
        for (String line : lines) {
            if (line == null) continue;
            String l = line.trim();
            if (l.length() == 0 || l.startsWith("#") || check(l) != null) continue;
            String note = null;
            int bar = l.indexOf(" | ");
            if (bar >= 0) { note = l.substring(bar + 3).trim(); l = l.substring(0, bar).trim(); }
            String[] a = l.split("\\s+");
            out.add(new Entry(a[0], kv(a[1]), note));
        }
        return out;
    }

    static Map<String, String> kv(String spec) {
        Map<String, String> m = new LinkedHashMap<String, String>();
        if (spec == null) return m;
        for (String p : spec.split(";")) {
            int eq = p.indexOf('=');
            if (eq > 0) m.put(p.substring(0, eq).trim(), p.substring(eq + 1).trim());
        }
        return m;
    }

    static String join(Map<String, String> m) {
        StringBuilder sb = new StringBuilder();
        for (Map.Entry<String, String> e : m.entrySet()) {
            if (sb.length() > 0) sb.append(';');
            sb.append(e.getKey()).append('=').append(e.getValue());
        }
        return sb.toString();
    }

    /** 这个包的推荐：精确 > 最长前缀；没有 = null */
    static Entry find(List<Entry> es, String pkg) {
        if (es == null || pkg == null || pkg.length() == 0) return null;
        Entry hit = null; int best = -1;
        for (Entry e : es) {
            if (e.pat.equals(pkg)) return e;
            if (e.pat.endsWith("*")) {
                String pre = e.pat.substring(0, e.pat.length() - 1);
                if (pkg.startsWith(pre) && pre.length() > best) { best = pre.length(); hit = e; }
            }
        }
        return hit;
    }

    /** 只留这台机器上有的键（宿主没声明的键套了也没人认） */
    static Map<String, String> only(Map<String, String> rec, Collection<String> keys) {
        Map<String, String> m = new LinkedHashMap<String, String>();
        if (rec == null) return m;
        for (Map.Entry<String, String> e : rec.entrySet()) if (keys == null || keys.contains(e.getKey())) m.put(e.getKey(), e.getValue());
        return m;
    }

    /** 现在的设置已经是推荐的了 */
    static boolean applied(Map<String, String> cur, Map<String, String> rec) {
        if (rec == null || rec.isEmpty()) return true;
        for (Map.Entry<String, String> e : rec.entrySet()) if (cur == null || !e.getValue().equals(cur.get(e.getKey()))) return false;
        return true;
    }

    /** 套用：只改推荐里的键，别的原样 */
    static Map<String, String> apply(Map<String, String> cur, Map<String, String> rec) {
        Map<String, String> m = new LinkedHashMap<String, String>();
        if (cur != null) m.putAll(cur);
        if (rec != null) m.putAll(rec);
        return m;
    }

    /** 套用前的快照：hadUser = 这个应用原来有没有用户自己的那一行 */
    static String snapshot(boolean hadUser, Map<String, String> cur, Collection<String> keys) {
        StringBuilder sb = new StringBuilder(hadUser ? "u|" : "-|");
        boolean first = true;
        for (String k : keys) {
            if (!first) sb.append(';');
            first = false;
            String v = cur == null ? null : cur.get(k);
            sb.append(k).append('=').append(v == null ? "" : v);
        }
        return sb.toString();
    }

    static boolean snapHadUser(String snap) { return snap != null && snap.startsWith("u|"); }

    /** 快照里记的键（套用的是哪几个） */
    static Map<String, String> snapKeys(String snap) {
        if (snap == null) return new LinkedHashMap<String, String>();
        int bar = snap.indexOf('|');
        return kv(bar >= 0 ? snap.substring(bar + 1) : "");
    }

    /** 撤销：快照里的键回到旧值（旧值空 = 去掉这个键），这之后用户在页面上另改的别的键不动 */
    static Map<String, String> undo(Map<String, String> cur, String snap) {
        Map<String, String> m = new LinkedHashMap<String, String>();
        if (cur != null) m.putAll(cur);
        for (Map.Entry<String, String> e : snapKeys(snap).entrySet()) {
            if (e.getValue().length() == 0) m.remove(e.getKey()); else m.put(e.getKey(), e.getValue());
        }
        return m;
    }

    /**
     * 撤销后要存的 spec；null = 把用户那一行删掉：套用前这个应用没有用户自己的一行、撤销后又和套用前一模一样，
     * 就回到内置推荐 / 全局（不留一行抄过来的值，宿主照内置推荐处理全局设置，appprof.sh appprof_fg 的 b / ub）。
     */
    static String undoSpec(Map<String, String> cur, String snap, String prevSpec) {
        Map<String, String> m = undo(cur, snap);
        if (!snapHadUser(snap) && m.equals(kv(prevSpec))) return null;
        return join(m);
    }

    /** 一行说明，几项之间用“ · ”（界面查表按“ · ”逐段翻译） */
    static String summary(Map<String, String> rec) {
        List<String> l = new ArrayList<String>();
        if (rec == null) return "";
        for (Map.Entry<String, String> e : rec.entrySet()) {
            String k = e.getKey(), v = e.getValue(), s = null;
            if ("TAPZONE".equals(k)) s = "0".equals(v) ? "点屏翻页关" : "100".equals(v) ? "全屏点按下一页（左边 15% 上一页）" : "点屏翻页左右各 " + v + "%";
            else if ("TAPZONE_SWAP".equals(k)) s = "1".equals(v) ? "点屏翻页左右对调" : "点屏翻页不对调";
            else if ("TAPZONE_KEY".equals(k)) s = "1".equals(v) ? "点屏翻页发音量键" : "点屏翻页发翻页键";
            else if ("PKTAP".equals(k)) s = "1".equals(v) ? "翻页键改成点屏幕两侧" : "翻页键不改成点屏";
            else if ("OEC_PAGEKEY".equals(k)) s = "1".equals(v) ? "翻页键当音量键" : "2".equals(v) ? "翻页键模拟滑动" : "翻页键照常";
            else if ("KFB_SMOOTH".equals(k)) s = "3".equals(v) ? "刷新：高清" : "2".equals(v) ? "刷新：均衡" : "1".equals(v) ? "刷新：快速" : "刷新：极速";
            if (s != null) l.add(s);
        }
        StringBuilder b = new StringBuilder();
        for (String x : l) { if (b.length() > 0) b.append(" · "); b.append(x); }
        return b.toString();
    }
}
