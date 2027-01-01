package com.veradroid.mini;

import java.io.File;
import java.io.FileOutputStream;
import java.util.HashSet;
import java.util.Set;

/**
 * 点屏幕两侧翻页（面板“更多设置”，宿主 TAPZONE，veradroid-input 的 tap zones，反馈 #414–416）：开着时微信读书在前台，
 * 屏幕左右两侧的短按变成翻页键。Mini 不写前台包名（/dev/kfb/fg 一直是空的），我们自己的界面盖在微信读书上面时
 * （下拉面板、安装提示、锁屏密码）两侧的按钮也会被吃掉：这些界面开着时放标记 /dev/kfb/home/tzoff（只有 MiniStub 能写），
 * veradroid-input 看到就不转换；30 分钟以上的旧标记它不认（进程死了留下的）。只在主线程调。
 * 0.3.21 起微信读书不在阅读页时也盖住（owner “page”，ReaderWatch）；停在书架上会超过 30 分钟，所以盖着的时候宿主每轮给
 * 记号续期，进程没了就删掉（watchdog.sh tz_mark_tick）。
 */
final class TapZones {
    private TapZones() { }
    private static final Set<String> OWNERS = new HashSet<String>();
    private static final File MARK = new File("/dev/kfb/home/tzoff");

    /** 返回 false = 记号没摆成（/dev/kfb/home 还没建好等）。调用的人要是关心（ReaderWatch），过一会儿再来一次。 */
    static synchronized boolean cover(String owner, boolean on) {
        if (on) OWNERS.add(owner); else OWNERS.remove(owner);
        try {
            if (!OWNERS.isEmpty()) {
                FileOutputStream o = new FileOutputStream(MARK);
                try { o.write(OWNERS.toString().getBytes()); } finally { o.close(); }
                return true;
            }
            return !MARK.exists() || MARK.delete() || !MARK.exists();
        } catch (Throwable ignored) {
            return false;
        }
    }
}
