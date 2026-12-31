// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.mini;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.view.View;

/**
 * 阅读页角上的一行小字：时间、Wi-Fi 图标、电池图标和百分比（#719）。底色透明（话题 #66：白底块盖在书页角上很显眼），
 * 黑线外面先描一圈白边，压在正文上也看得清。只画黑白两色，不留灰边，刷新时不会拖残影。
 */
final class StatusClockView extends View {
    static final int WIFI_NONE = -1, WIFI_OFF = 0, WIFI_ON = 1;

    private final Paint text = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint line = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final RectF r = new RectF();
    private final Path bolt = new Path();
    private final float px;          // 字号
    private final float halo;        // 白边宽度
    private final float padX, padY;
    private String time = "";
    private int battery = -1;
    private boolean charging;
    private int wifi = WIFI_NONE;

    StatusClockView(Context c, float px) {
        super(c);
        this.px = px;
        halo = Math.max(2f, px / 8f);
        padX = px / 2f;
        padY = px / 4f;
        text.setTextSize(px);
        line.setStrokeCap(Paint.Cap.ROUND);
    }

    /** 有变化才重画；返回要不要重画。 */
    boolean set(String time, int battery, boolean charging, int wifi) {
        if (battery < 0 || battery > 100) { battery = -1; charging = false; }
        if (time.equals(this.time) && battery == this.battery && charging == this.charging && wifi == this.wifi) return false;
        boolean size = time.length() != this.time.length() || (battery < 0) != (this.battery < 0) || (wifi < 0) != (this.wifi < 0)
                || String.valueOf(battery).length() != String.valueOf(this.battery).length();
        this.time = time; this.battery = battery; this.charging = charging; this.wifi = wifi;
        if (size) requestLayout();
        invalidate();
        return true;
    }

    private float wifiW() { return px * 1.0f; }
    private float batW() { return px * 1.3f; }

    @Override protected void onMeasure(int ws, int hs) {
        float w = padX * 2 + text.measureText(time);
        if (wifi != WIFI_NONE) w += px * 0.55f + wifiW();
        if (battery >= 0) w += px * 0.45f + batW() + px * 0.25f + text.measureText(battery + "%");
        Paint.FontMetrics fm = text.getFontMetrics();
        setMeasuredDimension((int) Math.ceil(w), (int) Math.ceil(fm.descent - fm.ascent + padY));
    }

    @Override protected void onDraw(Canvas c) {
        Paint.FontMetrics fm = text.getFontMetrics();
        float base = padY / 2f - fm.ascent;
        float cap = px * 0.72f;                 // 数字的高度：图标和它一样高
        float x = padX;
        str(c, time, x, base);
        x += text.measureText(time);
        if (wifi != WIFI_NONE) { x += px * 0.55f; wifi(c, x, base, cap); x += wifiW(); }
        if (battery >= 0) {
            x += px * 0.45f; battery(c, x, base, cap); x += batW() + px * 0.25f;
            str(c, battery + "%", x, base);
        }
    }

    private void str(Canvas c, String s, float x, float y) {
        text.setStyle(Paint.Style.STROKE); text.setStrokeWidth(halo * 2); text.setStrokeJoin(Paint.Join.ROUND); text.setColor(Color.WHITE);
        c.drawText(s, x, y, text);
        text.setStyle(Paint.Style.FILL); text.setColor(Color.BLACK);
        c.drawText(s, x, y, text);
    }

    private void wifi(Canvas c, float x, float base, float h) {
        float cx = x + wifiW() / 2f, cy = base - px * 0.06f, sw = Math.max(2f, px / 11f);
        for (int pass = 0; pass < 2; pass++) {
            line.setColor(pass == 0 ? Color.WHITE : Color.BLACK);
            float grow = pass == 0 ? halo * 2 : 0;
            line.setStyle(Paint.Style.FILL);
            c.drawCircle(cx, cy, sw * 0.95f + grow / 2f, line);
            line.setStyle(Paint.Style.STROKE); line.setStrokeWidth(sw + grow);
            for (int i = 1; i <= 2; i++) {
                float rad = (h - sw) * i / 2f;
                r.set(cx - rad, cy - rad, cx + rad, cy + rad);
                c.drawArc(r, 225, 90, false, line);
            }
            if (wifi == WIFI_OFF) c.drawLine(x + sw, base - h, x + wifiW() - sw, base, line);
        }
    }

    private void battery(Canvas c, float x, float base, float h) {
        float sw = Math.max(2f, px / 12f), nub = px * 0.09f, bh = h * 0.86f, top = base - h / 2f - bh / 2f, w = batW() - nub;
        for (int pass = 0; pass < 2; pass++) {
            line.setColor(pass == 0 ? Color.WHITE : Color.BLACK);
            line.setStyle(Paint.Style.STROKE); line.setStrokeWidth(sw + (pass == 0 ? halo * 2 : 0));
            r.set(x + sw / 2, top + sw / 2, x + w - sw / 2, top + bh - sw / 2);
            c.drawRoundRect(r, sw, sw, line);
            line.setStyle(Paint.Style.FILL);
            c.drawRect(x + w, top + bh * 0.3f, x + w + nub, top + bh * 0.7f, line);
        }
        line.setColor(Color.WHITE);
        c.drawRect(x + sw, top + sw, x + w - sw, top + bh - sw, line);
        float in = sw * 1.7f, full = w - in * 2;
        line.setColor(Color.BLACK);
        c.drawRect(x + in, top + in, x + in + fill(full, battery), top + bh - in, line);
        if (!charging) return;
        // 充电：中间一道闪电，白边隔开电量块
        float mx = x + w / 2f, my = top + bh / 2f, bw = bh * 0.34f, bb = bh * 0.62f;
        bolt.reset();
        bolt.moveTo(mx + bw * 0.35f, my - bb); bolt.lineTo(mx - bw, my + bb * 0.15f); bolt.lineTo(mx, my + bb * 0.15f);
        bolt.lineTo(mx - bw * 0.35f, my + bb); bolt.lineTo(mx + bw, my - bb * 0.15f); bolt.lineTo(mx, my - bb * 0.15f); bolt.close();
        line.setColor(Color.WHITE); line.setStyle(Paint.Style.STROKE); line.setStrokeWidth(sw * 2); c.drawPath(bolt, line);
        line.setColor(Color.BLACK); line.setStyle(Paint.Style.FILL); c.drawPath(bolt, line);
    }

    /** 电量块的宽度：不是 0 就至少看得见一条。纯函数，JVM 可测。 */
    static float fill(float full, int pct) {
        if (pct <= 0) return 0;
        return Math.max(full * 0.08f, full * Math.min(100, pct) / 100f);
    }
}
