/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * 极速面板触摸换算的本地测试（#385）：在电脑上 `make -C tools/minipanel test` 或
 *   cc -std=gnu99 -Wall -Wextra -Werror -o /tmp/touchmap_test tools/minipanel/touchmap_test.c && /tmp/touchmap_test
 *
 * 按 input/vinput.c rot_event 的公式把“手指在面板上的位置”转成 veradroid-touch 报的逻辑坐标（量程 0..W-1 / 0..H-1，
 * 90/270 时 W/H 对调），再用 touchmap.h 转回来，必须回到原来的面板像素；另外用 0.4.80 的旧换算演示横屏时会点错。
 */
#include <stdio.h>
#include <stdlib.h>

#include "touchmap.h"

static int fails = 0;

/* vinput.c rot_event（ROT_ON，触摸屏量程等于面板像素）：面板 (px, py) -> 逻辑 (lx, ly)，逻辑尺寸 *lw x *lh */
static void vinput_forward(int rot, int vw, int vh, int px, int py, int *lx, int *ly, int *lw, int *lh) {
    switch (rot) {
    case 90:  *lx = py;          *ly = vw - 1 - px; *lw = vh; *lh = vw; break;
    case 180: *lx = vw - 1 - px; *ly = vh - 1 - py; *lw = vw; *lh = vh; break;
    case 270: *lx = vh - 1 - py; *ly = px;          *lw = vh; *lh = vw; break;
    default:  *lx = px;          *ly = py;          *lw = vw; *lh = vh; break;
    }
}

/* 0.4.80 的换算：不管旋转，逻辑 x 按量程缩放到 vw、逻辑 y 缩放到 vh */
static int old_scale(int val, int max_v, int size) {
    return tm_scale(val, 0, max_v, size);
}

static void check_roundtrip(const char *dev, int vw, int vh) {
    static const int rots[] = { 0, 90, 180, 270 };
    for (int r = 0; r < 4; r++) {
        int rot = rots[r];
        int bad = 0;
        for (int py = 0; py < vh; py += 7) {
            for (int px = 0; px < vw; px += 7) {
                int lx, ly, lw, lh, ox, oy;
                vinput_forward(rot, vw, vh, px, py, &lx, &ly, &lw, &lh);
                tm_touch_to_panel(lx, ly, 0, lw - 1, 0, lh - 1, rot, vw, vh, &ox, &oy);
                if (ox != px || oy != py) {
                    if (bad < 3)
                        fprintf(stderr, "FAIL %s rot=%d panel(%d,%d) -> logical(%d,%d) -> (%d,%d)\n",
                                dev, rot, px, py, lx, ly, ox, oy);
                    bad++;
                }
            }
        }
        /* 四个角必须精确 */
        int corners[4][2] = { { 0, 0 }, { vw - 1, 0 }, { 0, vh - 1 }, { vw - 1, vh - 1 } };
        for (int c = 0; c < 4; c++) {
            int lx, ly, lw, lh, ox, oy;
            vinput_forward(rot, vw, vh, corners[c][0], corners[c][1], &lx, &ly, &lw, &lh);
            tm_touch_to_panel(lx, ly, 0, lw - 1, 0, lh - 1, rot, vw, vh, &ox, &oy);
            if (ox != corners[c][0] || oy != corners[c][1]) bad++;
        }
        printf("%-4s %4dx%-4d rot=%3d: %s\n", dev, vw, vh, rot, bad ? "FAIL" : "ok");
        if (bad) fails++;
    }
}

/* KS2（1860x2480）横屏 90 度，点面板上第一排右边的按钮（前光 +）中心：新换算命中，旧换算落到别处 */
static void check_ks2_button(void) {
    const int vw = 1860, vh = 2480;
    /* cmd_panel 的布局：panel_w = min(vw*82%, 760)，btn_h = clamp(vh/14, 68, 112) ... 这里只取一个按钮中心 */
    const int panel_w = 760, btn_h = 112;
    const int hdr_h = btn_h * 68 / 100, pad = panel_w / 28 < 14 ? 14 : panel_w / 28, gap = (pad * 2 / 3) < 10 ? 10 : pad * 2 / 3;
    const int rows = 6;
    const int panel_h = hdr_h + pad + rows * btn_h + (rows - 1) * gap + pad;
    const int panel_x = (vw - panel_w) / 2, panel_y = (vh - panel_h) / 2;
    const int col_w = (panel_w - 2 * pad - gap) / 2;
    const int bx = panel_x + pad + col_w + gap, by = panel_y + hdr_h + pad;  /* 前光 + */
    const int cx = bx + col_w / 2, cy = by + btn_h / 2;
    for (int rot = 90; rot <= 270; rot += 90) {
        int lx, ly, lw, lh, nx, ny;
        vinput_forward(rot, vw, vh, cx, cy, &lx, &ly, &lw, &lh);
        tm_touch_to_panel(lx, ly, 0, lw - 1, 0, lh - 1, rot, vw, vh, &nx, &ny);
        int ox = old_scale(lx, lw - 1, vw), oy = old_scale(ly, lh - 1, vh);
        int new_hit = nx >= bx && nx < bx + col_w && ny >= by && ny < by + btn_h;
        int old_hit = ox >= bx && ox < bx + col_w && oy >= by && oy < by + btn_h;
        printf("KS2 rot=%3d 点 前光+ 中心 (%d,%d): 新换算 (%d,%d) %s；旧换算 (%d,%d) %s\n",
               rot, cx, cy, nx, ny, new_hit ? "命中" : "未命中", ox, oy, old_hit ? "命中" : "未命中");
        if (!new_hit) fails++;
        if (rot != 180 && old_hit) fails++;  /* 横屏时旧换算应当点不中（证明测试测到了 bug） */
    }
}

/* 量程不是像素（veradroid-touch 没转、0 度时保留硬件量程）也要按比例缩放 */
static void check_scaled_range(void) {
    int x, y;
    tm_touch_to_panel(4095, 0, 0, 4095, 0, 4095, 0, 1072, 1448, &x, &y);
    if (x != 1071 || y != 0) { fprintf(stderr, "FAIL scaled range: (%d,%d)\n", x, y); fails++; }
    /* 量程无效：当已经是像素，越界夹住 */
    tm_touch_to_panel(5000, -3, 0, 0, 0, 0, 0, 1072, 1448, &x, &y);
    if (x != 1071 || y != 0) { fprintf(stderr, "FAIL no range: (%d,%d)\n", x, y); fails++; }
    /* 未知角度按 0 处理 */
    if (tm_norm_rot(45) != 0 || tm_norm_rot(-90) != 270 || tm_norm_rot(450) != 90) { fprintf(stderr, "FAIL norm_rot\n"); fails++; }
    printf("scaled/invalid range, norm_rot: %s\n", fails ? "see above" : "ok");
}

int main(void) {
    check_roundtrip("KS2", 1860, 2480);
    check_roundtrip("PW5", 1236, 1648);
    check_roundtrip("PW3", 1072, 1448);
    check_roundtrip("KS3", 1986, 2648);
    check_ks2_button();
    check_scaled_range();
    if (fails) {
        printf("touchmap_test: %d failure(s)\n", fails);
        return 1;
    }
    printf("touchmap_test: all ok\n");
    return 0;
}
