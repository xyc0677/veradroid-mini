package com.veradroid.mini;

import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Mini 的推荐设置（R34）：Mini 的点屏翻页是全局设置（settings.conf 的 TAPZONE / TAPZONE_SWAP / TAPZONE_KEY，宿主 settings.sh 的默认 0 / 0 / 1），
 * 只对面板管的那个单应用（微信读书）套用表里这三个键。纯 Java（tests/appreco_test.sh 的 JVM 部分）。
 */
final class MiniReco {
    private MiniReco() { }

    static final String[] KEYS = { "TAPZONE", "TAPZONE_SWAP", "TAPZONE_KEY" };
    /** 宿主 host/boot/lib/settings.sh 的默认值，和 KEYS 一一对应 */
    static final String[] DEFS = { "0", "0", "1" };

    /** 现在的值（设置里没有 = 宿主默认） */
    static Map<String, String> cur(Map<String, String> settings) {
        Map<String, String> m = new LinkedHashMap<String, String>();
        for (int i = 0; i < KEYS.length; i++) {
            String v = settings == null ? null : settings.get(KEYS[i]);
            m.put(KEYS[i], v == null || v.length() == 0 || "default".equals(v) ? DEFS[i] : v.trim());
        }
        return m;
    }

    /** 这个包在表里的推荐，只留 Mini 认的三个键；不在表里 / 没有这三个键 = 空 */
    static Map<String, String> rec(List<String> lines, String pkg) {
        AppReco.Entry e = AppReco.find(AppReco.parse(lines), pkg);
        if (e == null) return new LinkedHashMap<String, String>();
        return AppReco.only(e.spec, Arrays.asList(KEYS));
    }

    static String note(List<String> lines, String pkg) {
        AppReco.Entry e = AppReco.find(AppReco.parse(lines), pkg);
        return e == null ? null : e.note;
    }
}
