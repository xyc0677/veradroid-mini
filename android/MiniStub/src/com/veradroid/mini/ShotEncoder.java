package com.veradroid.mini;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;

import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.zip.CRC32;
import java.util.zip.Deflater;
import java.util.zip.DeflaterOutputStream;

/**
 * 截图（#753）：安卓自己的 screencap 在这个系统上只出 0 字节，Kindle 那边又没有能写 PNG 的程序。
 * 宿主（cmd.sh shot_take）把屏幕当前的一帧写成 ctl/shot.raw（一行“fb 宽 高 行距”+ 原始像素，彩色屏是 fb32），
 * 这里逐行压成 PNG 放进自己的 files/shot.png；宿主拿走放到 Kindle 的 screenshots 文件夹，再写 ctl/shot.done，这里弹提示。
 * 逐行读、逐行压：Scribe 也只多占压缩后的大小，不整帧放进内存。
 */
final class ShotEncoder {
    static final String RAW = "shot.raw", DONE = "shot.done";
    private static final String TAG = "VeraDroidMini";

    private ShotEncoder() {}

    static void onRaw(final Context app, final File raw) {
        new Thread(new Runnable() {
            @Override public void run() {
                File tmp = new File(app.getFilesDir(), "shot.tmp"), out = new File(app.getFilesDir(), "shot.png");
                try {
                    InputStream in = new BufferedInputStream(new FileInputStream(raw), 65536);
                    try {
                        FileOutputStream fo = new FileOutputStream(tmp);
                        try { encode(in, fo); } finally { fo.close(); }
                    } finally { in.close(); }
                    if (!tmp.renameTo(out)) throw new IOException("rename");
                } catch (Throwable t) {
                    tmp.delete();
                    Log.w(TAG, "shot: cannot encode", t);   // 宿主等不到 shot.png，会记日志并写 shot.done = fail
                }
            }
        }, "mini-shot").start();
    }

    static void onDone(final Context app, File done) {
        String s = "";
        try {
            FileInputStream in = new FileInputStream(done);
            try { byte[] b = new byte[16]; int n = in.read(b); if (n > 0) s = new String(b, 0, n, "US-ASCII").trim(); } finally { in.close(); }
        } catch (Throwable t) { return; }
        final String msg = "ok".equals(s) ? "已截图，存在 Kindle 的 screenshots 文件夹"
            : "full".equals(s) ? "没存下来：Kindle 空间不够" : "截图失败，请再试一次";
        new Handler(Looper.getMainLooper()).post(new Runnable() { @Override public void run() { InkUi.toast(app, msg, false); } });
    }

    static void encode(InputStream in, OutputStream to) throws IOException {
        StringBuilder h = new StringBuilder();
        for (int c; (c = in.read()) != '\n'; ) {
            if (c < 0 || h.length() > 60) throw new IOException("bad header");
            h.append((char) c);
        }
        String[] p = h.toString().split(" ");
        boolean c32 = "fb32".equals(p[0]);
        if (p.length < 4 || !(c32 || "fb".equals(p[0]))) throw new IOException("bad header");
        int w = Integer.parseInt(p[1]), hh = Integer.parseInt(p[2]), stride = Integer.parseInt(p[3]);
        if (w <= 0 || hh <= 0 || w > 4096 || hh > 4096 || stride > 32768 || w * (c32 ? 4 : 1) > stride) throw new IOException("bad size");

        ByteArrayOutputStream id = new ByteArrayOutputStream(Math.max(4096, w * hh / 16));
        Deflater def = new Deflater(6);
        DeflaterOutputStream z = new DeflaterOutputStream(id, def, 32768);
        DataInputStream di = new DataInputStream(in);
        byte[] src = new byte[stride], row = new byte[1 + w * (c32 ? 3 : 1)];
        try {
            for (int y = 0; y < hh; y++) {
                di.readFully(src);
                if (c32) for (int x = 0, s = 0, q = 1; x < w; x++, s += 4) { row[q++] = src[s + 2]; row[q++] = src[s + 1]; row[q++] = src[s]; }
                else System.arraycopy(src, 0, row, 1, w);
                z.write(row);
            }
            z.finish();
        } finally { def.end(); }

        DataOutputStream d = new DataOutputStream(to);
        d.write(new byte[] { (byte) 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' });
        ByteArrayOutputStream ih = new ByteArrayOutputStream();
        DataOutputStream i = new DataOutputStream(ih);
        i.writeInt(w); i.writeInt(hh); i.write(8); i.write(c32 ? 2 : 0); i.write(0); i.write(0); i.write(0);
        chunk(d, "IHDR", ih.toByteArray());
        chunk(d, "IDAT", id.toByteArray());
        chunk(d, "IEND", new byte[0]);
        d.flush();
    }

    private static void chunk(DataOutputStream d, String type, byte[] data) throws IOException {
        byte[] t = type.getBytes("US-ASCII");
        CRC32 c = new CRC32();
        c.update(t); c.update(data);
        d.writeInt(data.length); d.write(t); d.write(data); d.writeInt((int) c.getValue());
    }
}
