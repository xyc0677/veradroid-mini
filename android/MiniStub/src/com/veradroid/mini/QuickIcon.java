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
 * 面板顶上那排快捷开关的圆形图标（#430，参考 KOReader 的顶部图标行）：白底黑圈 + 线条图标，开着时整圈涂黑、图标反白。
 * 纯黑白、无动画，图标按 24 格画布用线画，粗细和圈线一样，不用图片资源。
 */
final class QuickIcon extends View {
    static final int WIFI = 0, ROTATE = 1, NIGHT = 2, FLASH = 3;

    private final int kind;
    private boolean on;
    private final Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path path = new Path();
    private final RectF r = new RectF();

    QuickIcon(Context c, int kind) {
        super(c);
        this.kind = kind;
        p.setStrokeCap(Paint.Cap.ROUND);
        p.setStrokeJoin(Paint.Join.ROUND);
    }

    void setOn(boolean v) {
        if (on == v) return;
        on = v;
        invalidate();
    }

    @Override protected void onDraw(Canvas c) {
        float w = getWidth(), h = getHeight(), d = Math.min(w, h);
        float density = getResources().getDisplayMetrics().density;
        float ring = Math.max(2f, Math.round(density));   // 和面板别的框一样粗（2 像素起）
        float cx = w / 2f, cy = h / 2f, rad = d / 2f - ring / 2f;
        // 圈
        p.setStyle(on ? Paint.Style.FILL_AND_STROKE : Paint.Style.STROKE);
        p.setStrokeWidth(ring);
        p.setColor(Color.BLACK);
        c.drawCircle(cx, cy, rad, p);
        if (!on) { p.setStyle(Paint.Style.FILL); p.setColor(Color.WHITE); c.drawCircle(cx, cy, rad - ring / 2f, p); }
        // 图标：24 格画布放在圈中间的 0.5 直径里
        float s = d * 0.5f / 24f;
        c.save();
        c.translate(cx - 12f * s, cy - 12f * s);
        c.scale(s, s);
        p.setColor(on ? Color.WHITE : Color.BLACK);
        p.setStyle(Paint.Style.STROKE);
        p.setStrokeWidth(Math.max(2f, ring) / s);
        drawGlyph(c);
        c.restore();
    }

    private void drawGlyph(Canvas c) {
        path.reset();
        switch (kind) {
            case WIFI:
                arc(c, 12, 19, 16, 225, 90);
                arc(c, 12, 19, 10.5f, 225, 90);
                arc(c, 12, 19, 5, 225, 90);
                p.setStyle(Paint.Style.FILL);
                c.drawCircle(12, 19, 1.8f, p);
                break;
            case ROTATE:
                // 竖着的书页 + 右上一道带箭头的弧
                c.drawRect(4, 8, 13, 21, p);
                arc(c, 13, 11, 7, 270, 90);
                path.moveTo(17.5f, 9.5f); path.lineTo(20f, 11.5f); path.lineTo(22.5f, 9f);
                c.drawPath(path, p);
                break;
            case NIGHT:
                // 半边涂黑的圆：反色
                c.drawCircle(12, 12, 9, p);
                r.set(3, 3, 21, 21);
                p.setStyle(Paint.Style.FILL);
                c.drawArc(r, 90, 180, true, p);
                break;
            case FLASH:
            default:
                // 两道首尾相接的弧箭头：整屏刷新
                arc(c, 12, 12, 8, 200, 140);
                arc(c, 12, 12, 8, 20, 140);
                // 箭头尖在两段弧的终点（340° 和 160°），两翼顺着切线往回收
                path.moveTo(16.1f, 7.3f); path.lineTo(19.5f, 9.3f); path.lineTo(20.8f, 5.6f);
                path.moveTo(7.9f, 16.7f); path.lineTo(4.5f, 14.7f); path.lineTo(3.2f, 18.4f);
                c.drawPath(path, p);
                break;
        }
    }

    private void arc(Canvas c, float x, float y, float rad, float start, float sweep) {
        r.set(x - rad, y - rad, x + rad, y + rad);
        c.drawArc(r, start, sweep, false, p);
    }
}
