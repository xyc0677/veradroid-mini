package com.veradroid.mini;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** 推荐设置（R34，Mini）：表格式、按包名找、只套这台机器有的键、套用 / 撤销。参数 = assets/appreco.conf 的路径。 */
public class AppRecoTest {
    static int fails = 0;
    static void eq(Object want, Object got, String what) {
        if (want == null ? got != null : !want.equals(got)) { System.out.println("FAIL " + what + ": want " + want + " got " + got); fails++; }
    }
    static void ok(boolean b, String what) { if (!b) { System.out.println("FAIL " + what); fails++; } }

    public static void main(String[] a) throws Exception {
        // ---- 真表：每一行都合法，找得到该有的，找不到不该有的
        List<String> lines = Files.readAllLines(Paths.get(a[0]), StandardCharsets.UTF_8);
        int n = 0;
        for (int i = 0; i < lines.size(); i++) {
            String err = AppReco.check(lines.get(i));
            if (err != null) { System.out.println("FAIL appreco.conf:" + (i + 1) + ": " + err); fails++; }
        }
        List<AppReco.Entry> es = AppReco.parse(lines);
        for (String l : lines) if (l.trim().length() > 0 && !l.trim().startsWith("#")) n++;
        eq(n, es.size(), "every data line parsed");
        for (String p : new String[] { "com.tencent.weread.eink", "com.tencent.weread.einl", "com.tencent.weread" }) {
            AppReco.Entry e = AppReco.find(es, p);
            ok(e != null && "25".equals(e.spec.get("TAPZONE")) && "1".equals(e.spec.get("TAPZONE_KEY")), "weread entry " + p);
            ok(e != null && e.note != null && e.note.contains("音量键翻页"), "weread note " + p);
        }
        eq("com.zhangyue.*", AppReco.find(es, "com.zhangyue.iReader.Eink").pat, "prefix match");
        eq("com.chaozh.iReader", AppReco.find(es, "com.chaozh.iReader").pat, "exact match");
        eq("com.chaozh.iReader.dj", AppReco.find(es, "com.chaozh.iReader.dj").pat, "exact beats nothing");
        ok(AppReco.find(es, "com.tencent.mm") == null, "not in table: wechat");
        ok(AppReco.find(es, "com.example.none") == null, "not in table: random");
        ok(AppReco.find(es, "") == null && AppReco.find(es, null) == null, "empty pkg");

        // ---- 格式校验
        ok(AppReco.check("# x") == null && AppReco.check("") == null, "comments ok");
        ok(AppReco.check("com.a.b TAPZONE=25") == null, "simple ok");
        ok(AppReco.check("com.a.* TAPZONE_KEY=1 | 提示一句") == null, "prefix + note ok");
        ok(AppReco.check("com.a.b TAPZONE=50") != null, "bad value");
        ok(AppReco.check("com.a.b KFB_FLASH=6") != null, "key not allowed");
        ok(AppReco.check("com.a.b TAPZONE=25;TAPZONE=33") != null, "dup key");
        ok(AppReco.check("com.a.b") != null, "no spec");
        ok(AppReco.check("com/a TAPZONE=25") != null, "bad pkg");
        ok(AppReco.check("com.a.b TAPZONE=25 | ") != null, "empty note");
        ok(AppReco.check("com.a.b TAPZONE=25 # 注释") != null, "inline comment not allowed");
        eq(0, AppReco.parse(Arrays.asList("com.a.b TAPZONE=50", "bad")).size(), "bad lines dropped");

        // ---- 只套这台机器有的键（没有系统镜像 = 没有 OEC_PAGEKEY）
        AppReco.Entry zy = AppReco.find(es, "com.chaozh.iReader");
        Set<String> noOec = new HashSet<String>(Arrays.asList("KFB_SMOOTH", "TAPZONE", "TAPZONE_SWAP", "TAPZONE_KEY", "PKTAP"));
        eq("TAPZONE_KEY=1", AppReco.join(AppReco.only(zy.spec, noOec)), "drop OEC_PAGEKEY without oec");
        ok(AppReco.only(zy.spec, new HashSet<String>(Arrays.asList("KFB_SMOOTH"))).isEmpty(), "old host: nothing to apply -> row hidden");

        // ---- 套用 / 撤销：原来有用户的一行
        Map<String, String> rec = AppReco.kv("TAPZONE=25;TAPZONE_KEY=1");
        Map<String, String> cur = AppReco.kv("KFB_SMOOTH=2;TAPZONE_KEY=0;KEEPALIVE=1");
        ok(!AppReco.applied(cur, rec), "not applied yet");
        String snap = AppReco.snapshot(true, cur, rec.keySet());
        eq("u|TAPZONE=;TAPZONE_KEY=0", snap, "snapshot");
        Map<String, String> after = AppReco.apply(cur, rec);
        eq("KFB_SMOOTH=2;TAPZONE_KEY=1;KEEPALIVE=1;TAPZONE=25", AppReco.join(after), "apply keeps other keys");
        ok(AppReco.applied(after, rec), "applied");
        eq("KFB_SMOOTH=2;TAPZONE_KEY=0;KEEPALIVE=1", AppReco.undoSpec(after, snap, AppReco.join(cur)), "undo restores old values");
        // 套用以后用户又改了别的键：撤销只回推荐的那几个
        after.put("KFB_SMOOTH", "3");
        eq("KFB_SMOOTH=3;TAPZONE_KEY=0;KEEPALIVE=1", AppReco.undoSpec(after, snap, AppReco.join(cur)), "undo leaves other edits");

        // ---- 原来没有用户的一行（内置推荐）：撤销后一模一样 = 删掉那一行
        Map<String, String> builtin = AppReco.kv("KFB_SMOOTH=2;KFB_FLASH=10");
        String snap2 = AppReco.snapshot(false, builtin, rec.keySet());
        ok(!AppReco.snapHadUser(snap2), "snap2 no user line");
        Map<String, String> after2 = AppReco.apply(builtin, rec);
        eq(null, AppReco.undoSpec(after2, snap2, AppReco.join(builtin)), "undo back to builtin = delete user line");
        after2.put("KFB_FLASH", "6");
        eq("KFB_SMOOTH=2;KFB_FLASH=6", AppReco.undoSpec(after2, snap2, AppReco.join(builtin)), "undo with other edits keeps a user line");
        // 什么都没有（跟随全局）
        String snap3 = AppReco.snapshot(false, AppReco.kv(""), rec.keySet());
        eq(null, AppReco.undoSpec(AppReco.apply(AppReco.kv(""), rec), snap3, ""), "undo from nothing");

        // ---- 说明文字
        eq("点屏翻页左右各 25% · 点屏翻页发音量键", AppReco.summary(rec), "summary");
        eq("翻页键当音量键 · 点屏翻页发音量键", AppReco.summary(AppReco.kv("OEC_PAGEKEY=1;TAPZONE_KEY=1")), "summary oec");

        // ---- Mini：只认三个全局键，默认值跟宿主 settings.sh 一样
        Map<String, String> mr = MiniReco.rec(lines, "com.tencent.weread.eink");
        eq("TAPZONE=25;TAPZONE_KEY=1", AppReco.join(mr), "mini weread rec");
        ok(MiniReco.rec(lines, "com.chaozh.iReader").keySet().equals(new HashSet<String>(Arrays.asList("TAPZONE_KEY"))), "mini drops OEC_PAGEKEY");
        ok(MiniReco.rec(lines, "com.example.none").isEmpty(), "mini: not in table -> nothing shown");
        Map<String, String> mc = MiniReco.cur(new java.util.HashMap<String, String>());
        eq("TAPZONE=0;TAPZONE_SWAP=0;TAPZONE_KEY=1", AppReco.join(mc), "mini defaults");
        ok(!AppReco.applied(mc, mr), "mini default not applied");
        String ms = AppReco.snapshot(true, mc, mr.keySet());
        Map<String, String> ma = AppReco.apply(mc, mr);
        eq("TAPZONE=25;TAPZONE_SWAP=0;TAPZONE_KEY=1", AppReco.join(ma), "mini apply");
        eq("TAPZONE=0;TAPZONE_SWAP=0;TAPZONE_KEY=1", AppReco.join(AppReco.undo(ma, ms)), "mini undo");
        java.util.HashMap<String, String> st = new java.util.HashMap<String, String>();
        st.put("TAPZONE", "33"); st.put("TAPZONE_KEY", "default");
        eq("TAPZONE=33;TAPZONE_SWAP=0;TAPZONE_KEY=1", AppReco.join(MiniReco.cur(st)), "mini 'default' value");

        if (fails > 0) { System.out.println(fails + " failures"); System.exit(1); }
        System.out.println("AppRecoTest: ok (" + es.size() + " entries)");
    }
}
