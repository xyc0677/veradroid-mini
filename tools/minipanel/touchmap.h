/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * touchmap.h — 极速面板的触摸坐标换算（#385）。
 *
 * 面板用 FBInk 直接画在帧缓冲上，坐标永远是面板（墨水屏）本身的方向：竖着的 vw x vh。
 * 但触摸读的是 veradroid-input 造的虚拟触摸屏 veradroid-touch，屏幕转过（KFB_ROTATE / 自动旋转）时
 * 它报的是 Android 的逻辑坐标（input/vinput.c rot_event）：
 *    90:  逻辑 x = 面板 y,          逻辑 y = vw-1 - 面板 x     （逻辑尺寸 vh x vw）
 *   180:  逻辑 x = vw-1 - 面板 x,   逻辑 y = vh-1 - 面板 y     （逻辑尺寸 vw x vh）
 *   270:  逻辑 x = vh-1 - 面板 y,   逻辑 y = 面板 x            （逻辑尺寸 vh x vw）
 * 以前直接把逻辑 x/y 按比例缩放到 vw/vh，横屏时两个轴整个对调，点到的是别的按钮或面板外（面板就关了）。
 * 这里先把原始值按设备量程缩放到逻辑像素，再反着转回面板坐标，和画出来的按钮对上。
 * 只依赖 stdint，便于在电脑上单独编译测试（touchmap_test.c）。
 */
#ifndef VD_TOUCHMAP_H
#define VD_TOUCHMAP_H

#include <stdint.h>

static inline int tm_norm_rot(int rot) {
    rot %= 360;
    if (rot < 0) rot += 360;
    return (rot == 90 || rot == 180 || rot == 270) ? rot : 0;
}

/* 原始值 val（量程 min_v..max_v；量程无效时当已经是像素）缩放到 0..size-1 */
static inline int tm_scale(int val, int min_v, int max_v, int size) {
    if (size <= 0) return 0;
    int res;
    if (max_v <= min_v) {
        res = val;
    } else {
        int64_t num = (int64_t)(val - min_v) * (int64_t)(size - 1);
        int64_t den = (int64_t)(max_v - min_v);
        res = (int)(num / den);
    }
    if (res < 0) res = 0;
    if (res >= size) res = size - 1;
    return res;
}

/*
 * 虚拟触摸屏上的一个点 (raw_x, raw_y)，量程 [min_x..max_x] x [min_y..max_y]，屏幕旋转 rot 度，
 * 面板（帧缓冲视区）vw x vh -> 面板像素坐标 (*px, *py)。
 */
static inline void tm_touch_to_panel(int raw_x, int raw_y,
                                     int min_x, int max_x, int min_y, int max_y,
                                     int rot, int vw, int vh, int *px, int *py) {
    rot = tm_norm_rot(rot);
    int swap = (rot == 90 || rot == 270);
    int lw = swap ? vh : vw;   /* 逻辑宽 */
    int lh = swap ? vw : vh;   /* 逻辑高 */
    int lx = tm_scale(raw_x, min_x, max_x, lw);
    int ly = tm_scale(raw_y, min_y, max_y, lh);
    int x, y;
    switch (rot) {
    case 90:  x = vw - 1 - ly; y = lx;          break;
    case 180: x = vw - 1 - lx; y = vh - 1 - ly; break;
    case 270: x = ly;          y = vh - 1 - lx; break;
    default:  x = lx;          y = ly;          break;
    }
    if (x < 0) x = 0;
    if (x >= vw) x = vw - 1;
    if (y < 0) y = 0;
    if (y >= vh) y = vh - 1;
    *px = x;
    *py = y;
}

#endif /* VD_TOUCHMAP_H */
