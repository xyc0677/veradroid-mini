// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import android.content.Context;
import android.util.Log;

import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;

/**
 * 给宿主发“需要 root 的请求”（host/boot/lib/webadmin.sh 的 wa 通道）。
 * 命令 FIFO（/dev/kfb/ctl/cmd）谁都能写，所以卸载这类动作宿主只认这条路：
 * 请求写进本应用私有目录 files/hostreq/<32 位十六进制>.req（别的应用进不去，宿主核对属主是本应用），
 * FIFO 里只传“wa <编号>”。宿主读完就删请求文件。
 */
final class HostReq {
    private static final String TAG = "VeraDroidMini";
    private static final SecureRandom RNG = new SecureRandom();

    private HostReq() {}

    /**
     * line 是“动词 参数”（例如 "uninstall" / "uninstall purge"）。写好请求文件并通知宿主后返回请求文件，失败返回 null。
     * 宿主读到请求就删掉它：调用方过几秒看它还在不在，就知道宿主收到没有（FIFO 是异步写的，写失败这里看不出来）。
     */
    static File send(Context c, String line) { return send(c, line, null); }

    /** data 是第二行（例如 wifipsk 的密码）：不进命令通道、不进日志。 */
    static File send(Context c, String line, String data) {
        if (c == null || line == null || line.indexOf('\n') >= 0 || (data != null && data.indexOf('\n') >= 0)) return null;
        File dir = new File(c.getFilesDir(), "hostreq");
        if (!dir.isDirectory() && !dir.mkdirs()) {
            Log.w(TAG, "HostReq: cannot create " + dir);
            return null;
        }
        byte[] rnd = new byte[16];
        RNG.nextBytes(rnd);
        StringBuilder id = new StringBuilder(32);
        for (byte b : rnd) id.append(String.format("%02x", b & 0xff));
        File req = new File(dir, id + ".req");
        File tmp = new File(dir, id + ".tmp");
        FileOutputStream fos = null;
        boolean ok = false;
        try {
            fos = new FileOutputStream(tmp);
            fos.write((line + "\n" + (data == null ? "" : data + "\n")).getBytes(StandardCharsets.UTF_8));
            fos.flush();
            ok = true;
        } catch (Throwable e) {
            Log.w(TAG, "HostReq: write failed: " + e);
        } finally {
            if (fos != null) {
                try { fos.close(); } catch (Throwable ignored) {}
            }
        }
        if (!ok || !tmp.renameTo(req)) {
            tmp.delete();
            return null;
        }
        KfbBridge.sendCmd("wa " + id);
        return req;
    }
}
