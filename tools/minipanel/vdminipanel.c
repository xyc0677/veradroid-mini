/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * vdminipanel — Pure-C / FBInk ultra-fast native status bar & quick control
 * overlay panel for VeraDroid Mini (MINI_NATIVE_PANEL=1).
 *
 * Zero JVM RAM, 0ms open, zero external font dependencies.
 *
 * Usage:
 *   vdminipanel statusbar [--height <20..48>] [--invert] [--no-refresh]
 *   vdminipanel panel --touch <evdev> --cmd-fifo <fifo> [--timeout <sec>] [--no-restore] [--rotate 0|90|180|270]
 */

#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "fbink.h"
#include "touchmap.h"
#include "panelcfg.h"

/* icon: decode the cover and write a small grayscale PNG (Kindle library "live cover"). FBInk keeps its own
 * stb_image private (static), so this file carries its own static copy; stb is third-party code, its warnings
 * are not ours (-Werror). */
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wpragmas"
#pragma GCC diagnostic ignored "-Wunknown-pragmas"
#pragma GCC diagnostic ignored "-Wsign-compare"
#pragma GCC diagnostic ignored "-Wunused-parameter"
#pragma GCC diagnostic ignored "-Wunused-function"
#pragma GCC diagnostic ignored "-Wunused-but-set-variable"
#pragma GCC diagnostic ignored "-Wmissing-field-initializers"
#pragma GCC diagnostic ignored "-Wtype-limits"
#pragma GCC diagnostic ignored "-Wimplicit-fallthrough"
#pragma GCC diagnostic ignored "-Wshift-negative-value"
#pragma GCC diagnostic ignored "-Wmaybe-uninitialized"
#pragma GCC diagnostic ignored "-Wstrict-aliasing"
#pragma GCC diagnostic ignored "-Wold-style-declaration"
#pragma GCC diagnostic ignored "-Wclobbered"
#define STB_IMAGE_IMPLEMENTATION
#define STB_IMAGE_STATIC
#define STBI_NO_HDR
#define STBI_NO_LINEAR
#define STBI_NO_PSD
#define STBI_NO_PIC
#define STBI_NO_PNM
#define STBI_NO_TGA
#define STBI_NO_FAILURE_STRINGS
#define STBI_MAX_DIMENSIONS (1 << 13)
#include "stb_image.h"
#define STB_IMAGE_WRITE_IMPLEMENTATION
#define STB_IMAGE_WRITE_STATIC
#include "stb_image_write.h"
#pragma GCC diagnostic pop
/* gcc 5 reports unused static functions at the end of the file, after the pop: the unused stb writers. */
#pragma GCC diagnostic ignored "-Wunused-function"

#define DEFAULT_BAR_HEIGHT   28
#define DEFAULT_TIMEOUT_SEC  30
#define BORDER_PX            4
#define BTN_BORDER_PX        3

static volatile sig_atomic_t g_stop = 0;

static void handle_signal(int sig) {
    (void)sig;
    g_stop = 1;
}

static void install_signals(void) {
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_signal;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);
}

static int64_t monotonic_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0;
    }
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000L);
}

static bool read_small_file(const char *path, char *buf, size_t bufsz) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    ssize_t n = read(fd, buf, bufsz - 1);
    close(fd);
    if (n <= 0) return false;
    buf[n] = '\0';
    while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r' || buf[n - 1] == ' ')) {
        buf[--n] = '\0';
    }
    return true;
}

static int read_battery(bool *charging_out) {
    if (charging_out) *charging_out = false;

    DIR *dir = opendir("/sys/class/power_supply");
    if (!dir) return -1;

    int fallback_cap = -1;
    bool fallback_chg = false;
    int best_cap = -1;
    bool best_chg = false;

    struct dirent *de;
    while ((de = readdir(dir)) != NULL) {
        if (de->d_name[0] == '.') continue;

        char path[256];
        char val[64];

        int len = snprintf(path, sizeof(path), "/sys/class/power_supply/%s/capacity", de->d_name);
        if (len <= 0 || (size_t)len >= sizeof(path)) continue;
        if (!read_small_file(path, val, sizeof(val))) continue;

        char *endp = NULL;
        long cap = strtol(val, &endp, 10);
        if (endp == val || cap < 0 || cap > 100) continue;

        bool is_chg = false;
        len = snprintf(path, sizeof(path), "/sys/class/power_supply/%s/status", de->d_name);
        if (len > 0 && (size_t)len < sizeof(path) && read_small_file(path, val, sizeof(val))) {
            if (strncmp(val, "Charging", 8) == 0) {
                is_chg = true;
            }
        }

        bool is_bat_type = false;
        len = snprintf(path, sizeof(path), "/sys/class/power_supply/%s/type", de->d_name);
        if (len > 0 && (size_t)len < sizeof(path) && read_small_file(path, val, sizeof(val))) {
            if (strcmp(val, "Battery") == 0) {
                is_bat_type = true;
            }
        }

        if (is_bat_type) {
            best_cap = (int)cap;
            best_chg = is_chg;
            break;
        }
        if (fallback_cap < 0) {
            fallback_cap = (int)cap;
            fallback_chg = is_chg;
        }
    }
    closedir(dir);

    if (best_cap >= 0) {
        if (charging_out) *charging_out = best_chg;
        return best_cap;
    }
    if (fallback_cap >= 0) {
        if (charging_out) *charging_out = fallback_chg;
        return fallback_cap;
    }
    return -1;
}

static void format_time_str(char *buf, size_t bufsz) {
    time_t now = time(NULL);
    struct tm tmv;
    if (localtime_r(&now, &tmv) != NULL) {
        snprintf(buf, bufsz, "%02d:%02d", tmv.tm_hour, tmv.tm_min);
    } else {
        snprintf(buf, bufsz, "--:--");
    }
}

static void format_battery_str(char *buf, size_t bufsz) {
    bool chg = false;
    int cap = read_battery(&chg);
    if (cap >= 0) {
        snprintf(buf, bufsz, "BAT %d%%%s", cap, chg ? "+" : "");
    } else {
        snprintf(buf, bufsz, "BAT --%%");
    }
}

static void draw_rect_solid(int fbfd, const FBInkConfig *base_cfg,
                            uint16_t x, uint16_t y, uint16_t w, uint16_t h,
                            uint8_t gray) {
    if (w == 0 || h == 0) return;
    FBInkConfig c = *base_cfg;
    c.no_refresh = true;
    c.is_inverted = false;
    FBInkRect r = { x, y, w, h };
    fbink_fill_rect_gray(fbfd, &c, &r, false, gray);
}

static void draw_rect_border(int fbfd, const FBInkConfig *base_cfg,
                             uint16_t x, uint16_t y, uint16_t w, uint16_t h,
                             uint16_t thickness, uint8_t gray) {
    if (w == 0 || h == 0 || thickness == 0) return;
    if (thickness * 2U >= w || thickness * 2U >= h) {
        draw_rect_solid(fbfd, base_cfg, x, y, w, h, gray);
        return;
    }
    draw_rect_solid(fbfd, base_cfg, x, y, w, thickness, gray);
    draw_rect_solid(fbfd, base_cfg, x, (uint16_t)(y + h - thickness), w, thickness, gray);
    draw_rect_solid(fbfd, base_cfg, x, (uint16_t)(y + thickness), thickness,
                    (uint16_t)(h - 2U * thickness), gray);
    draw_rect_solid(fbfd, base_cfg, (uint16_t)(x + w - thickness), (uint16_t)(y + thickness),
                    thickness, (uint16_t)(h - 2U * thickness), gray);
}

static void draw_text_px(int fbfd, const FBInkConfig *base_cfg,
                         int x, int y, const char *text, bool white_on_black) {
    if (!text || !text[0]) return;
    FBInkConfig c = *base_cfg;
    c.row = 0;
    c.col = 0;
    c.hoffset = (short int)(x < 0 ? 0 : x);
    c.voffset = (short int)(y < 0 ? 0 : y);
    c.no_viewport = true;
    c.no_refresh = true;
    c.is_bgless = true;
    c.is_inverted = false;
    c.fg_color = white_on_black ? FG_WHITE : FG_BLACK;
    c.bg_color = white_on_black ? BG_BLACK : BG_WHITE;
    fbink_update_pen_colors(&c);
    fbink_print(fbfd, text, &c);
}

static int cmd_statusbar(int argc, char **argv) {
    int bar_h = DEFAULT_BAR_HEIGHT;
    bool invert = false;
    bool no_refresh = false;

    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--height") == 0 && i + 1 < argc) {
            int v = (int)strtol(argv[++i], NULL, 10);
            if (v >= 20 && v <= 48) bar_h = v;
        } else if (strcmp(argv[i], "--invert") == 0) {
            invert = true;
        } else if (strcmp(argv[i], "--no-refresh") == 0) {
            no_refresh = true;
        } else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
            printf("Usage: vdminipanel statusbar [--height <20..48>] [--invert] [--no-refresh]\n");
            return 0;
        } else {
            fprintf(stderr, "vdminipanel statusbar: unknown option '%s'\n", argv[i]);
            return 2;
        }
    }

    int fbfd = fbink_open();
    if (fbfd < 0) {
        fprintf(stderr, "vdminipanel: fbink_open failed\n");
        return 1;
    }

    FBInkConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.is_quiet = true;
    cfg.no_viewport = true;
    cfg.fontname = TERMINUSB;
    cfg.fontmult = 1;
    cfg.fg_color = invert ? FG_WHITE : FG_BLACK;
    cfg.bg_color = invert ? BG_BLACK : BG_WHITE;

    if (fbink_init(fbfd, &cfg) < 0) {
        fprintf(stderr, "vdminipanel: fbink_init failed\n");
        fbink_close(fbfd);
        return 1;
    }

    FBInkState st;
    fbink_get_state(&cfg, &st);
    uint16_t vw = (uint16_t)st.view_width;
    if (vw < 160) vw = 600;
    uint16_t bh = (uint16_t)bar_h;

    uint8_t bg_gray = invert ? 0x00 : 0xFF;
    uint8_t rule_gray = invert ? 0xFF : 0x00;

    draw_rect_solid(fbfd, &cfg, 0, 0, vw, bh, bg_gray);
    draw_rect_solid(fbfd, &cfg, 0, (uint16_t)(bh - 2), vw, 2, rule_gray);

    char time_buf[16];
    char bat_buf[32];
    format_time_str(time_buf, sizeof(time_buf));
    format_battery_str(bat_buf, sizeof(bat_buf));

    int text_y = ((int)(bh - 2) - (int)st.font_h) / 2;
    if (text_y < 1) text_y = 1;

    int pad_x = 16;
    draw_text_px(fbfd, &cfg, pad_x, text_y, time_buf, invert);

    int bat_w = (int)strlen(bat_buf) * (int)st.font_w;
    int bat_x = (int)vw - pad_x - bat_w;
    if (bat_x < pad_x + 80) bat_x = pad_x + 80;
    draw_text_px(fbfd, &cfg, bat_x, text_y, bat_buf, invert);

    if (!no_refresh) {
        FBInkConfig rcfg = cfg;
        rcfg.no_refresh = false;
        rcfg.wfm_mode = WFM_DU;
        FBInkRect r = { 0, 0, vw, bh };
        fbink_refresh_rect(fbfd, &r, &rcfg);
    }

    fbink_close(fbfd);
    return 0;
}

typedef struct {
    uint16_t x;
    uint16_t y;
    uint16_t w;
    uint16_t h;
    const char *label;
    const char *ascii_label;
    const char *cmd; /* NULL means close panel without writing FIFO */
    uint8_t fill_gray;
} PanelButton;

static bool g_ot_cjk_ready = false;

static bool init_cjk_ot_font(void) {
    static const char *const font_paths[] = {
        "/usr/java/lib/fonts/STHeitiMedium.ttf",
        "/usr/java/lib/fonts/STSongMedium.ttf",
        "/usr/java/lib/fonts/MHeiM18030_E.ttf",
        "/usr/java/lib/fonts/MYingHei_18030_C-Medium.ttf",
        "/mnt/base-us/system/veradroid-mini/rootfs/system/fonts/DroidSansFallback.ttf",
        "/mnt/base-us/system/veradroid-mini/rootfs/system/fonts/NotoSansCJK-Regular.ttc",
        "/mnt/base-us/system/veradroid/rootfs/system/fonts/DroidSansFallback.ttf",
        "/mnt/base-us/system/veradroid/rootfs/system/fonts/NotoSansCJK-Regular.ttc",
    };
    for (size_t i = 0; i < sizeof(font_paths) / sizeof(font_paths[0]); i++) {
        if (access(font_paths[i], R_OK) != 0) continue;
        if (fbink_add_ot_font(font_paths[i], FNT_REGULAR) == EXIT_SUCCESS) {
            g_ot_cjk_ready = true;
            return true;
        }
    }
    g_ot_cjk_ready = false;
    return false;
}

static bool draw_ot_text_box(int fbfd, const FBInkConfig *base_cfg, uint16_t vw,
                             uint16_t x, uint16_t y, uint16_t w, uint16_t h,
                             uint16_t px_size, const char *utf8,
                             bool white_on_black, bool centered) {
    FBInkConfig c = *base_cfg;
    c.no_refresh = true;
    c.is_bgless = true;
    c.is_inverted = false;
    c.fg_color = white_on_black ? FG_WHITE : FG_BLACK;
    c.bg_color = white_on_black ? BG_BLACK : BG_WHITE;
    /* CRITICAL: fbink_print_ot() reads global penFGColor/penBGColor updated by
     * fbink_update_pen_colors(). Without this call, a prior white-on-black header
     * draw leaves penFGColor=WHITE, rendering white text on white buttons! */
    fbink_update_pen_colors(&c);

    FBInkOTConfig ot;
    memset(&ot, 0, sizeof(ot));
    ot.size_px = px_size;
    int top_y = (int)y + ((int)h - (int)px_size) / 2;
    if (top_y < 0) top_y = 0;
    ot.margins.top = (short int)top_y;
    ot.margins.left = (short int)x;
    int right_m = (int)vw - ((int)x + (int)w);
    if (right_m < 0) right_m = 0;
    ot.margins.right = (short int)right_m;
    ot.margins.bottom = 0;

    /* 居中（2026-12-08）：FBInk 的 is_centered 在按钮框里不生效，字贴着左边框。先 compute_only 量出文字宽度，
     * 再把左边距设成 x + (w - 宽度) / 2 画（align: 0 左 / 1 居中 / 2 右）。量不出来时按原样左对齐。 */
    int align = centered ? 1 : 0;
    if (white_on_black && !centered && x > vw / 3U) align = 2;   /* 顶栏右半边的时间电量：右对齐 */
    if (align) {
        FBInkOTConfig m = ot;
        FBInkOTFit fit;
        memset(&fit, 0, sizeof(fit));
        m.compute_only = true;
        if (fbink_print_ot(fbfd, utf8, &m, &c, &fit) >= 0 && fit.bbox.width > 0 && fit.bbox.width < w) {
            int lx = align == 1 ? (int)x + ((int)w - (int)fit.bbox.width) / 2 : (int)x + (int)w - (int)fit.bbox.width;
            ot.margins.left = (short int)lx;
            right_m = (int)vw - (lx + (int)fit.bbox.width) - 2;
            ot.margins.right = (short int)(right_m < 0 ? 0 : right_m);
        }
    }

    int rc = fbink_print_ot(fbfd, utf8, &ot, &c, NULL);
    return (rc >= 0);
}

static void draw_button(int fbfd, const FBInkConfig *cfg, const FBInkState *st,
                        const PanelButton *btn, bool pressed) {
    uint8_t fill = pressed ? 0x00 : btn->fill_gray;
    draw_rect_solid(fbfd, cfg, btn->x, btn->y, btn->w, btn->h, fill);
    draw_rect_border(fbfd, cfg, btn->x, btn->y, btn->w, btn->h, BTN_BORDER_PX, 0x00);

    if (g_ot_cjk_ready) {
        uint16_t vw = (uint16_t)(st->view_width > 0 ? st->view_width : 600);
        uint16_t px = (uint16_t)((btn->h * 38U) / 100U);
        if (px < 20) px = 20;
        if (px > 34) px = 34;
        if (draw_ot_text_box(fbfd, cfg, vw, btn->x, btn->y, btn->w, btn->h, px,
                             btn->label, pressed, true)) {
            return;
        }
    }

    const char *fallback = (btn->ascii_label && btn->ascii_label[0]) ? btn->ascii_label : btn->label;
    int text_w = (int)strlen(fallback) * (int)st->font_w;
    int tx = (int)btn->x + ((int)btn->w - text_w) / 2;
    int ty = (int)btn->y + ((int)btn->h - (int)st->font_h) / 2;
    draw_text_px(fbfd, cfg, tx, ty, fallback, pressed);
}

/* #434（Oasis）：前光 / 暖光旁边显示当前数值。宿主的 fl_up / fl_down / wm_up / wm_down（nativepanel.sh native_panel_fl_step /
 * native_panel_wm_step）也是问 powerd 要数，这里同样用 lipc-get-prop 读。面板先画出来再读（不拖慢打开），读不到返回 -1。 */
static int lipc_powerd_int(const char *prop) {
    char cmd[128];
    snprintf(cmd, sizeof(cmd), "lipc-get-prop com.lab126.powerd %s 2>/dev/null", prop);
    FILE *fp = popen(cmd, "r");
    if (!fp) return -1;
    char buf[32];
    int v = -1;
    if (fgets(buf, sizeof(buf), fp)) {
        char *end = NULL;
        long l = strtol(buf, &end, 10);
        if (end != buf && l >= 0 && l <= 1000) v = (int)l;
    }
    pclose(fp);
    return v;
}

/* 和宿主一样一次 ±2、夹在 0..max（max 读不到按 24），面板上先按这个算出新值显示 */
static int light_step_value(int cur, int delta, int max) {
    if (cur < 0) return cur;
    if (max <= 0) max = 24;
    int n = cur + delta;
    if (n < 0) n = 0;
    if (n > max) n = max;
    return n;
}

static void format_level(char *buf, size_t bufsz, const char *name, int v) {
    if (v >= 0) snprintf(buf, bufsz, "%s %d", name, v);
    else snprintf(buf, bufsz, "%s", name);
}

/* 数值格：白底、不加框，字和按钮一样居中（#434） */
static void draw_value_cell(int fbfd, const FBInkConfig *cfg, const FBInkState *st, const PanelButton *btn) {
    draw_rect_solid(fbfd, cfg, btn->x, btn->y, btn->w, btn->h, 0xFF);
    if (g_ot_cjk_ready) {
        uint16_t vw = (uint16_t)(st->view_width > 0 ? st->view_width : 600);
        uint16_t px = (uint16_t)((btn->h * 38U) / 100U);
        if (px < 20) px = 20;
        if (px > 34) px = 34;
        if (draw_ot_text_box(fbfd, cfg, vw, btn->x, btn->y, btn->w, btn->h, px, btn->label, false, true)) return;
    }
    const char *t = (btn->ascii_label && btn->ascii_label[0]) ? btn->ascii_label : btn->label;
    int text_w = (int)strlen(t) * (int)st->font_w;
    draw_text_px(fbfd, cfg, (int)btn->x + ((int)btn->w - text_w) / 2, (int)btn->y + ((int)btn->h - (int)st->font_h) / 2, t, false);
}

static bool write_cmd_fifo(const char *fifo_path, const char *cmd) {
    if (!fifo_path || !fifo_path[0] || !cmd || !cmd[0]) return false;

    int fd = open(fifo_path, O_WRONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        fprintf(stderr, "vdminipanel: cannot open cmd fifo '%s': %s\n",
                fifo_path, strerror(errno));
        return false;
    }

    char line[128];
    int len = snprintf(line, sizeof(line), "%s\n", cmd);
    if (len <= 0 || (size_t)len >= sizeof(line)) {
        close(fd);
        return false;
    }

    size_t off = 0;
    while (off < (size_t)len) {
        ssize_t n = write(fd, line + off, (size_t)len - off);
        if (n < 0) {
            if (errno == EINTR) continue;
            fprintf(stderr, "vdminipanel: write to '%s' failed: %s\n",
                    fifo_path, strerror(errno));
            close(fd);
            return false;
        }
        off += (size_t)n;
    }

    close(fd);
    return true;
}

typedef struct {
    int min_x, max_x;
    int min_y, max_y;
    bool valid;
} AxisRange;

static void query_abs_range(int fd, unsigned int code_x, unsigned int code_y, AxisRange *out) {
    struct input_absinfo ax, ay;
    memset(out, 0, sizeof(*out));
    if (ioctl(fd, EVIOCGABS(code_x), &ax) == 0 &&
        ioctl(fd, EVIOCGABS(code_y), &ay) == 0 &&
        ax.maximum > ax.minimum && ay.maximum > ay.minimum) {
        out->min_x = ax.minimum;
        out->max_x = ax.maximum;
        out->min_y = ay.minimum;
        out->max_y = ay.maximum;
        out->valid = true;
    }
}

/*
 * Wait for a single touch tap (press + release) on touch_path, up to timeout_sec.
 * Supports MT Protocol B, MT Protocol A, and Single-Touch (ABS_X/Y + BTN_TOUCH).
 * Returns true if a tap was captured and writes panel (framebuffer) (x, y) to *out_x / *out_y.
 * rot: the screen rotation veradroid-input applies to the virtual touch screen (see touchmap.h, #385).
 */
static bool wait_single_tap_fd(int tfd, int timeout_sec, int rot,
                               int view_w, int view_h, int *out_x, int *out_y) {
    int64_t deadline = monotonic_ms() + (int64_t)timeout_sec * 1000LL;

    if (tfd < 0) {
        /* No touch device specified: simply idle until timeout or signal */
        while (!g_stop) {
            int64_t rem = deadline - monotonic_ms();
            if (rem <= 0) break;
            struct timespec ts;
            ts.tv_sec = (time_t)(rem / 1000LL);
            ts.tv_nsec = (long)((rem % 1000LL) * 1000000L);
            if (ts.tv_sec > 1) {
                ts.tv_sec = 1;
                ts.tv_nsec = 0;
            }
            nanosleep(&ts, NULL);
        }
        return false;
    }

    AxisRange mt_range, st_range;
    query_abs_range(tfd, ABS_MT_POSITION_X, ABS_MT_POSITION_Y, &mt_range);
    query_abs_range(tfd, ABS_X, ABS_Y, &st_range);

    /* Drain any stale buffered events before waiting */
    struct input_event evs[32];
    while (read(tfd, evs, sizeof(evs)) > 0) {
        /* discard */
    }

    int cur_x = 0, cur_y = 0;
    bool has_x = false, has_y = false;
    bool is_mt = false;
    bool down = false;
    bool was_down = false;
    bool mt_a_seen = false;
    bool mt_a_frame_contact = false;
    bool got_tap = false;

    while (!g_stop && !got_tap) {
        int64_t rem = deadline - monotonic_ms();
        if (rem <= 0) break;

        struct pollfd pfd;
        pfd.fd = tfd;
        pfd.events = POLLIN;
        pfd.revents = 0;

        int wait_ms = (rem > 250) ? 250 : (int)rem;
        int pr = poll(&pfd, 1, wait_ms);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (pr == 0) continue;
        if (!(pfd.revents & POLLIN)) {
            if (pfd.revents & (POLLERR | POLLHUP | POLLNVAL)) break;
            continue;
        }

        ssize_t n = read(tfd, evs, sizeof(evs));
        if (n < 0) {
            if (errno == EAGAIN || errno == EINTR) continue;
            break;
        }
        size_t count = (size_t)n / sizeof(struct input_event);
        for (size_t i = 0; i < count; i++) {
            const struct input_event *e = &evs[i];
            if (e->type == EV_ABS) {
                switch (e->code) {
                case ABS_MT_POSITION_X:
                    cur_x = e->value;
                    has_x = true;
                    is_mt = true;
                    mt_a_frame_contact = true;
                    break;
                case ABS_MT_POSITION_Y:
                    cur_y = e->value;
                    has_y = true;
                    is_mt = true;
                    mt_a_frame_contact = true;
                    break;
                case ABS_MT_TRACKING_ID:
                    is_mt = true;
                    if (e->value >= 0) {
                        down = true;
                        was_down = true;
                        deadline = monotonic_ms() + (int64_t)timeout_sec * 1000LL;
                    } else {
                        down = false;
                    }
                    break;
                case ABS_X:
                    if (!is_mt) {
                        cur_x = e->value;
                        has_x = true;
                    }
                    break;
                case ABS_Y:
                    if (!is_mt) {
                        cur_y = e->value;
                        has_y = true;
                    }
                    break;
                default:
                    break;
                }
            } else if (e->type == EV_KEY && e->code == BTN_TOUCH) {
                if (e->value != 0) {
                    down = true;
                    was_down = true;
                    deadline = monotonic_ms() + (int64_t)timeout_sec * 1000LL;
                } else {
                    down = false;
                }
            } else if (e->type == EV_SYN) {
                if (e->code == SYN_MT_REPORT) {
                    mt_a_seen = true;
                    if (mt_a_frame_contact) {
                        down = true;
                        was_down = true;
                    }
                } else if (e->code == SYN_REPORT) {
                    if (mt_a_seen && !mt_a_frame_contact) {
                        down = false;
                    }
                    mt_a_frame_contact = false;

                    if (was_down && !down && has_x && has_y) {
                        const AxisRange *rng = (is_mt && mt_range.valid)
                                                   ? &mt_range
                                                   : (st_range.valid ? &st_range : NULL);
                        /* 横屏 / 倒过来时虚拟触摸屏报的是 Android 逻辑坐标，面板却按帧缓冲方向画：转回去（#385） */
                        tm_touch_to_panel(cur_x, cur_y,
                                          rng ? rng->min_x : 0, rng ? rng->max_x : 0,
                                          rng ? rng->min_y : 0, rng ? rng->max_y : 0,
                                          rot, view_w, view_h, out_x, out_y);
                        got_tap = true;
                        break;
                    }
                }
            }
        }
    }

    return got_tap;
}

static bool detect_wifi_on(void) {
    /* Primary: host-maintained status file (wifi=1 / wifi=0) */
    static const char *const st_paths[] = {
        "/dev/shm/veradroid-mini/kfb/status",
        "/dev/kfb/status",
    };
    for (size_t i = 0; i < sizeof(st_paths) / sizeof(st_paths[0]); i++) {
        FILE *fp = fopen(st_paths[i], "r");
        if (!fp) continue;
        char line[128];
        while (fgets(line, sizeof(line), fp) != NULL) {
            if (strncmp(line, "wifi=", 5) == 0) {
                bool on = (line[5] == '1');
                fclose(fp);
                return on;
            }
        }
        fclose(fp);
    }
    /* Fallback: sysfs wireless interface operstate */
    static const char *const ifaces[] = { "wlan0", "mlan0" };
    for (size_t i = 0; i < sizeof(ifaces) / sizeof(ifaces[0]); i++) {
        char p[96];
        snprintf(p, sizeof(p), "/sys/class/net/%s/operstate", ifaces[i]);
        FILE *fp = fopen(p, "r");
        if (!fp) continue;
        char buf[32];
        bool up = (fgets(buf, sizeof(buf), fp) != NULL && strncmp(buf, "up", 2) == 0);
        fclose(fp);
        if (up) return true;
    }
    return false;
}

static int cmd_panel(int argc, char **argv) {
    const char *touch_path = NULL;
    const char *cmd_fifo = NULL;
    int timeout_sec = DEFAULT_TIMEOUT_SEC;
    bool no_restore = false;
    bool require_grab = false;
    bool has_warm = false;   /* --warm: the Kindle has an adjustable warm light, add a 暖光 -/+ row */
    int rot = 0;             /* --rotate: KFB_ROTATE in effect ($W/rotate); the touch device reports Android coordinates */
    int cli_light_step = 0;  /* --light-step 1|2|3: optional override for #490 PANEL_LIGHT_STEP */

    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--touch") == 0 && i + 1 < argc) {
            touch_path = argv[++i];
        } else if (strcmp(argv[i], "--cmd-fifo") == 0 && i + 1 < argc) {
            cmd_fifo = argv[++i];
        } else if (strcmp(argv[i], "--timeout") == 0 && i + 1 < argc) {
            int v = (int)strtol(argv[++i], NULL, 10);
            if (v >= 1 && v <= 300) timeout_sec = (v == 15) ? DEFAULT_TIMEOUT_SEC : v;
        } else if (strcmp(argv[i], "--no-restore") == 0) {
            no_restore = true;
        } else if (strcmp(argv[i], "--require-grab") == 0) {
            require_grab = true;
        } else if (strcmp(argv[i], "--warm") == 0) {
            has_warm = true;
        } else if (strcmp(argv[i], "--rotate") == 0 && i + 1 < argc) {
            rot = tm_norm_rot((int)strtol(argv[++i], NULL, 10));
        } else if (strcmp(argv[i], "--light-step") == 0 && i + 1 < argc) {
            cli_light_step = pcfg_parse_light_step_str(argv[++i]);
        } else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
            printf("Usage: vdminipanel panel --touch <evdev> --cmd-fifo <fifo> "
                   "[--timeout <sec>] [--no-restore] [--require-grab] [--warm] [--rotate 0|90|180|270] [--light-step 1|2|3]\n");
            return 0;
        } else {
            fprintf(stderr, "vdminipanel panel: unknown option '%s'\n", argv[i]);
            return 2;
        }
    }

    static const char *const cfg_paths[] = {
        "/dev/shm/veradroid-mini/kfb/settings",
        "/dev/kfb/settings",
        "/mnt/base-us/system/veradroid-mini/settings.conf",
    };
    const int light_step = pcfg_resolve_light_step(
        cli_light_step, getenv("PANEL_LIGHT_STEP"), cfg_paths,
        (int)(sizeof(cfg_paths) / sizeof(cfg_paths[0])));

    /* Acquire touch device + EVIOCGRAB BEFORE drawing to fb0 so taps never pass through */
    int tfd = -1;
    bool grabbed = false;
    if (touch_path && touch_path[0]) {
        tfd = open(touch_path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (tfd < 0) {
            fprintf(stderr, "vdminipanel: cannot open touch '%s': %s\n",
                    touch_path, strerror(errno));
            if (require_grab) return 3;
        } else {
            grabbed = (ioctl(tfd, EVIOCGRAB, (void *)1) == 0);
            if (!grabbed) {
                fprintf(stderr, "vdminipanel: EVIOCGRAB failed on '%s': %s\n",
                        touch_path, strerror(errno));
                if (require_grab) {
                    close(tfd);
                    return 3;
                }
            }
        }
    } else if (require_grab) {
        fprintf(stderr, "vdminipanel: --require-grab set but no --touch device\n");
        return 3;
    }

    int fbfd = fbink_open();
    if (fbfd < 0) {
        fprintf(stderr, "vdminipanel: fbink_open failed\n");
        if (tfd >= 0) {
            if (grabbed) ioctl(tfd, EVIOCGRAB, (void *)0);
            close(tfd);
        }
        return 1;
    }

    FBInkConfig probe_cfg;
    memset(&probe_cfg, 0, sizeof(probe_cfg));
    probe_cfg.is_quiet = true;
    probe_cfg.no_viewport = true;
    probe_cfg.fontname = TERMINUSB;
    probe_cfg.fontmult = 1;

    if (fbink_init(fbfd, &probe_cfg) < 0) {
        fprintf(stderr, "vdminipanel: fbink_init failed\n");
        fbink_close(fbfd);
        return 1;
    }

    FBInkState st;
    fbink_get_state(&probe_cfg, &st);
    uint16_t vw = (uint16_t)st.view_width;
    uint16_t vh = (uint16_t)st.view_height;
    if (vw < 300) vw = 600;
    if (vh < 400) vh = 800;

    /* Pick crisp native bitmap font based on screen width */
    FBInkConfig cfg = probe_cfg;
    if (vw >= 900) {
        cfg.fontname = SPLEEN; /* 16x32 native */
        cfg.fontmult = 1;
    } else {
        cfg.fontname = TERMINUSB; /* 8x16 native */
        cfg.fontmult = 1;
    }
    if (fbink_init(fbfd, &cfg) < 0) {
        fprintf(stderr, "vdminipanel: fbink_init (panel font) failed\n");
        fbink_close(fbfd);
        return 1;
    }
    fbink_get_state(&cfg, &st);

    /* Compute responsive centered panel geometry */
    uint16_t panel_w = (uint16_t)((vw * 82U) / 100U);
    if (panel_w > 760) panel_w = 760;
    if (panel_w > vw - 20) panel_w = (uint16_t)(vw - 20);

    uint16_t btn_h = (uint16_t)(vh / 14U);
    if (btn_h < 68) btn_h = 68;
    if (btn_h > 112) btn_h = 112;

    uint16_t hdr_h = (uint16_t)((btn_h * 68U) / 100U);
    if (hdr_h < st.font_h + 18U) hdr_h = (uint16_t)(st.font_h + 18U);

    uint16_t pad = (uint16_t)(panel_w / 28U);
    if (pad < 14) pad = 14;
    uint16_t gap = (uint16_t)((pad * 2U) / 3U);
    if (gap < 10) gap = 10;

    const unsigned rows = has_warm ? 6U : 5U;   /* + 反色 / 关闭（#184） */
    uint16_t panel_h = (uint16_t)(hdr_h + pad + rows * btn_h + (rows - 1U) * gap + pad);
    if (panel_h > vh - 20) panel_h = (uint16_t)(vh - 20);

    uint16_t panel_x = (uint16_t)((vw - panel_w) / 2U);
    uint16_t panel_y = (uint16_t)((vh - panel_h) / 2U);
    FBInkRect panel_rect = { panel_x, panel_y, panel_w, panel_h };

    /* Save underlying framebuffer region for clean restore on close */
    FBInkDump saved_bg;
    memset(&saved_bg, 0, sizeof(saved_bg));
    bool has_dump = false;
    if (!no_restore) {
        if (fbink_rect_dump(fbfd, &panel_rect, &saved_bg) == EXIT_SUCCESS) {
            has_dump = true;
        }
    }

    /* Draw panel background, thick outer border, and inverted header bar */
    draw_rect_solid(fbfd, &cfg, panel_x, panel_y, panel_w, panel_h, 0xFF);
    draw_rect_solid(fbfd, &cfg, panel_x, panel_y, panel_w, hdr_h, 0x00);
    draw_rect_border(fbfd, &cfg, panel_x, panel_y, panel_w, panel_h, BORDER_PX, 0x00);

    char time_buf[16];
    char bat_buf[32];
    char hdr_right[48];
    format_time_str(time_buf, sizeof(time_buf));
    format_battery_str(bat_buf, sizeof(bat_buf));
    snprintf(hdr_right, sizeof(hdr_right), "%s  %s", time_buf, bat_buf);

    bool has_cjk = init_cjk_ot_font();

    int hdr_ty = (int)panel_y + ((int)hdr_h - (int)st.font_h) / 2;
    if (has_cjk) {
        uint16_t hdr_px = (uint16_t)((hdr_h * 46U) / 100U);
        if (hdr_px < 18) hdr_px = 18;
        if (hdr_px > 30) hdr_px = 30;
        if (!draw_ot_text_box(fbfd, &cfg, vw, (uint16_t)(panel_x + pad), panel_y,
                              (uint16_t)(panel_w / 2U), hdr_h, hdr_px,
                              "极速控制面板", true, false)) {
            draw_text_px(fbfd, &cfg, (int)panel_x + (int)pad, hdr_ty, "VeraDroid Panel", true);
        }
    } else {
        draw_text_px(fbfd, &cfg, (int)panel_x + (int)pad, hdr_ty, "VeraDroid Panel", true);
    }
    int hr_w = (int)strlen(hdr_right) * (int)st.font_w;
    int hr_x = (int)panel_x + (int)panel_w - (int)pad - hr_w;
    bool hr_done = false;
    if (has_cjk) {
        /* 顶栏右边用中文：“18:30  电量 85%”（充电中加“充电中”）。以前是点阵字体的 “BAT 85%”（用户：面板怎么是英文） */
        char hdr_cn[64];
        bool chg = false;
        int cap = read_battery(&chg);
        if (cap >= 0) snprintf(hdr_cn, sizeof(hdr_cn), "%s  电量 %d%%%s", time_buf, cap, chg ? " 充电中" : "");
        else snprintf(hdr_cn, sizeof(hdr_cn), "%s", time_buf);
        uint16_t hr_px = (uint16_t)((hdr_h * 40U) / 100U);
        if (hr_px < 16) hr_px = 16;
        if (hr_px > 26) hr_px = 26;
        uint16_t half = (uint16_t)(panel_w / 2U);
        hr_done = draw_ot_text_box(fbfd, &cfg, vw, (uint16_t)(panel_x + half), panel_y,
                                   (uint16_t)(half - pad), hdr_h, hr_px, hdr_cn, true, false);
    }
    if (!hr_done && hr_x > (int)panel_x + (int)pad + 12 * (int)st.font_w) {
        draw_text_px(fbfd, &cfg, hr_x, hdr_ty, hdr_right, true);
    }

    /* Build 2-column button grid (5 rows x 2 cols = 10 buttons, 12 with warmth, + 前光 / 暖光 value cells; tap outside closes) */
    bool wifi_on = detect_wifi_on();
    uint16_t col_w = (uint16_t)((panel_w - 2U * pad - gap) / 2U);
    uint16_t x0 = (uint16_t)(panel_x + pad);
    uint16_t x1 = (uint16_t)(x0 + col_w + gap);
    uint16_t y0 = (uint16_t)(panel_y + hdr_h + pad);
    uint16_t y1 = (uint16_t)(y0 + btn_h + gap);
    uint16_t y2 = (uint16_t)(y1 + btn_h + gap);
    uint16_t y3 = (uint16_t)(y2 + btn_h + gap);
    uint16_t y4 = (uint16_t)(y3 + btn_h + gap);
    uint16_t y5 = (uint16_t)(y4 + btn_h + gap);
    /* with a warm light the 暖光 row sits right under 前光, the other rows move down one */
    uint16_t r1 = has_warm ? y2 : y1, r2 = has_warm ? y3 : y2, r3 = has_warm ? y4 : y3, r4 = has_warm ? y5 : y4;

    /* #434：前光 / 暖光那一排分三格：[前光 -] [亮度 N] [前光 +]，中间一格只显示数值（点它不关面板） */
    uint16_t row_w = (uint16_t)(2U * col_w + gap);
    uint16_t w3 = (uint16_t)((row_w - 2U * gap) / 3U);
    uint16_t xm = (uint16_t)(x0 + w3 + gap);
    uint16_t xr = (uint16_t)(x0 + row_w - w3);
    char fl_txt[32], fl_ascii[32], wm_txt[32], wm_ascii[32];
    format_level(fl_txt, sizeof(fl_txt), "亮度", -1);
    format_level(fl_ascii, sizeof(fl_ascii), "FL", -1);
    format_level(wm_txt, sizeof(wm_txt), "暖光", -1);
    format_level(wm_ascii, sizeof(wm_ascii), "Warm", -1);

    PanelButton buttons[14] = {
        { x0, y0, w3,    btn_h, "前光 -",      "Frontlight -",  "fl_down",       0xFF },
        { xr, y0, w3,    btn_h, "前光 +",      "Frontlight +",  "fl_up",         0xFF },
        { x0, r1, col_w, btn_h, "全屏刷新",    "Full Refresh",  "full",          0xFF },
        /* #757：两个模式放同一排，不然像是一个按钮在几档之间切换 */
        { x0, r2, col_w, btn_h, "模式：极速",  "Mode: Fast",    "mode_fast",     0xFF },
        { x1, r2, col_w, btn_h, "模式：清晰",  "Mode: Clear",   "mode_clear",    0xFF },
        /* #191 #193：卡顿时容易误触“返回 Kindle”，误触后要等很久重新开机；换成一键开关背光。
         * 返回 Kindle 仍在完整面板里，长按左下角也能回去 */
        { x1, r1, col_w, btn_h, "背光 开/关",  "Light On/Off",  "fl_toggle",     0xFF },
        { x0, r3, col_w, btn_h, "完整面板",    "Full Panel",    "panel_android", 0xFF },
        { x1, r3, col_w, btn_h,
          wifi_on ? "Wi-Fi：开" : "Wi-Fi：关",
          wifi_on ? "Wi-Fi: ON" : "Wi-Fi: OFF",
          wifi_on ? "wifi 0" : "wifi 1", 0xFF },
        /* 反色（#184：极速面板里加反色），宿主的 invert 命令（cmd.sh，切换 KFB_INVERT）；关闭：只收起面板 */
        { x0, r4, col_w, btn_h, "反色",        "Invert",        "invert",        0xFF },
        { x1, r4, col_w, btn_h, "息屏",        "Sleep",         "sleepnow",      0xFF },   /* 群反馈：面板加熄屏；点空白处照样关面板 */
        { x0, y1, w3,    btn_h, "暖光 -",      "Warmth -",      "wm_down",       0xFF },
        { xr, y1, w3,    btn_h, "暖光 +",      "Warmth +",      "wm_up",         0xFF },
        /* 数值格（cmd "value"：点了什么都不做）：12 = 前光，13 = 暖光 */
        { xm, y0, w3,    btn_h, fl_txt,        fl_ascii,        "value",         0xFF },
        { xm, y1, w3,    btn_h, wm_txt,        wm_ascii,        "value",         0xFF },
    };
    const int nbtn = has_warm ? 12 : 10;
    const int IDX_FL_VAL = 12, IDX_WM_VAL = 13;
    const int nall = 14;
    bool show_btn[14];
    for (int i = 0; i < nall; i++) show_btn[i] = i < nbtn || i == IDX_FL_VAL || (has_warm && i == IDX_WM_VAL);

    for (int i = 0; i < nall; i++) {
        if (!show_btn[i]) continue;
        if (i >= 12) draw_value_cell(fbfd, &cfg, &st, &buttons[i]);
        else draw_button(fbfd, &cfg, &st, &buttons[i], false);
    }

    /* Single atomic e-ink refresh for the whole panel */
    FBInkConfig rcfg = cfg;
    rcfg.no_refresh = false;
    rcfg.wfm_mode = WFM_AUTO;
    fbink_refresh_rect(fbfd, &panel_rect, &rcfg);

    /* 面板已经出来了，再问 powerd 现在的亮度 / 暖光（lipc 在老机型上一次几十毫秒，不放在打开之前） */
    int fl_cur = lipc_powerd_int("flIntensity");
    int fl_max = lipc_powerd_int("flMaxIntensity");
    int wm_cur = -1, wm_max = -1;
    if (has_warm) {
        wm_cur = lipc_powerd_int("currentAmberLevel");
        wm_max = lipc_powerd_int("maxAmberLevel");
        if (wm_max <= 0) wm_max = fl_max;
    }
    format_level(fl_txt, sizeof(fl_txt), "亮度", fl_cur);
    format_level(fl_ascii, sizeof(fl_ascii), "FL", fl_cur);
    format_level(wm_txt, sizeof(wm_txt), "暖光", wm_cur);
    format_level(wm_ascii, sizeof(wm_ascii), "Warm", wm_cur);
    if (fl_cur >= 0) {
        draw_value_cell(fbfd, &cfg, &st, &buttons[IDX_FL_VAL]);
        FBInkRect vr = { buttons[IDX_FL_VAL].x, buttons[IDX_FL_VAL].y, buttons[IDX_FL_VAL].w, buttons[IDX_FL_VAL].h };
        fbink_refresh_rect(fbfd, &vr, &rcfg);
    }
    if (has_warm && wm_cur >= 0) {
        draw_value_cell(fbfd, &cfg, &st, &buttons[IDX_WM_VAL]);
        FBInkRect vr = { buttons[IDX_WM_VAL].x, buttons[IDX_WM_VAL].y, buttons[IDX_WM_VAL].w, buttons[IDX_WM_VAL].h };
        fbink_refresh_rect(fbfd, &vr, &rcfg);
    }

    /*
     * Interactive touch loop:
     * - Frontlight -/+ (fl_down / fl_up) dispatch immediately and keep the panel open
     *   so the user can adjust brightness multiple steps in one pull-down!
     * - All other buttons, outside taps, or idle timeout close the panel cleanly.
     */
    int tap_x = -1, tap_y = -1;
    const char *selected_cmd = NULL;
    int hit_idx = -1;

    while (!g_stop) {
        tap_x = -1;
        tap_y = -1;
        selected_cmd = NULL;
        hit_idx = -1;

        if (!wait_single_tap_fd(tfd, timeout_sec, rot, (int)vw, (int)vh, &tap_x, &tap_y)) {
            break; /* idle timeout or signal */
        }

        for (int i = 0; i < nall; i++) {
            if (!show_btn[i]) continue;
            if (tap_x >= (int)buttons[i].x &&
                tap_x < (int)(buttons[i].x + buttons[i].w) &&
                tap_y >= (int)buttons[i].y &&
                tap_y < (int)(buttons[i].y + buttons[i].h)) {
                hit_idx = i;
                selected_cmd = buttons[i].cmd;
                break;
            }
        }

        /* 点在数值格上：什么都不做，面板照旧开着 */
        if (hit_idx >= 0 && selected_cmd != NULL && strcmp(selected_cmd, "value") == 0) {
            selected_cmd = NULL;
            hit_idx = -1;
            continue;
        }

        /* Keep panel open for repeatable frontlight adjustments */
        if (hit_idx >= 0 && selected_cmd != NULL &&
            (strcmp(selected_cmd, "fl_up") == 0 || strcmp(selected_cmd, "fl_down") == 0 ||
             strcmp(selected_cmd, "wm_up") == 0 || strcmp(selected_cmd, "wm_down") == 0)) {
            if (cmd_fifo != NULL) {
                write_cmd_fifo(cmd_fifo, selected_cmd);
            }
            FBInkRect br = { buttons[hit_idx].x, buttons[hit_idx].y,
                             buttons[hit_idx].w, buttons[hit_idx].h };
            draw_button(fbfd, &cfg, &st, &buttons[hit_idx], true);
            fbink_refresh_rect(fbfd, &br, &rcfg);
            struct timespec ts = { 0, 60000000L }; /* 60ms tactile flash */
            nanosleep(&ts, NULL);
            draw_button(fbfd, &cfg, &st, &buttons[hit_idx], false);
            fbink_refresh_rect(fbfd, &br, &rcfg);
            /* #434 / #490：数值跟着改（和宿主同样 ±light_step、夹在 0..max） */
            int vi = -1;
            if (strcmp(selected_cmd, "fl_up") == 0 || strcmp(selected_cmd, "fl_down") == 0) {
                int nv = light_step_value(fl_cur, selected_cmd[3] == 'u' ? light_step : -light_step, fl_max);
                if (nv != fl_cur) {
                    fl_cur = nv;
                    format_level(fl_txt, sizeof(fl_txt), "亮度", fl_cur);
                    format_level(fl_ascii, sizeof(fl_ascii), "FL", fl_cur);
                    vi = IDX_FL_VAL;
                }
            } else {
                int nv = light_step_value(wm_cur, selected_cmd[3] == 'u' ? light_step : -light_step, wm_max);
                if (nv != wm_cur) {
                    wm_cur = nv;
                    format_level(wm_txt, sizeof(wm_txt), "暖光", wm_cur);
                    format_level(wm_ascii, sizeof(wm_ascii), "Warm", wm_cur);
                    vi = IDX_WM_VAL;
                }
            }
            if (vi >= 0) {
                draw_value_cell(fbfd, &cfg, &st, &buttons[vi]);
                FBInkRect vr = { buttons[vi].x, buttons[vi].y, buttons[vi].w, buttons[vi].h };
                fbink_refresh_rect(fbfd, &vr, &rcfg);
            }
            selected_cmd = NULL; /* already dispatched */
            hit_idx = -1;
            continue;
        }

        break;
    }

    if (tfd >= 0) {
        if (grabbed) ioctl(tfd, EVIOCGRAB, (void *)0);
        close(tfd);
    }

    fprintf(stderr, "vdminipanel: panel touch=%s grabbed=%d view=%ux%u rot=%d tap=(%d,%d) hit=%d cmd=%s\n",
            touch_path ? touch_path : "none", grabbed ? 1 : 0, (unsigned)vw, (unsigned)vh, rot,
            tap_x, tap_y, hit_idx, selected_cmd ? selected_cmd : "none");

    /* Brief tactile invert feedback on the closing tapped button */
    if (hit_idx >= 0) {
        draw_button(fbfd, &cfg, &st, &buttons[hit_idx], true);
        FBInkRect br = { buttons[hit_idx].x, buttons[hit_idx].y,
                         buttons[hit_idx].w, buttons[hit_idx].h };
        fbink_refresh_rect(fbfd, &br, &rcfg);
        struct timespec ts = { 0, 80000000L }; /* 80ms */
        nanosleep(&ts, NULL);
    }

    /* Restore underlying screen with a clean flashing GC16 pass over the panel box
     * so closing the panel never leaves menu ghosting over book text (e.g. K7/PW2/PW3). */
    if (has_dump) {
        FBInkConfig rest_cfg = cfg;
        rest_cfg.no_refresh = false;
        rest_cfg.wfm_mode = WFM_GC16;
        rest_cfg.is_flashing = true;
        fbink_restore(fbfd, &rest_cfg, &saved_bg);
        fbink_free_dump_data(&saved_bg);
    }

    if (has_cjk) {
        fbink_free_ot_fonts();
        g_ot_cjk_ready = false;
    }

    fbink_close(fbfd);

    if (selected_cmd != NULL && cmd_fifo != NULL && strcmp(selected_cmd, "close") != 0) {
        write_cmd_fifo(cmd_fifo, selected_cmd);
    }

    return 0;
}

static bool probe_image_dims(const char *path, int *w_out, int *h_out) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;

    uint8_t buf[8192];
    ssize_t n = read(fd, buf, sizeof(buf));
    if (n < 24) {
        close(fd);
        return false;
    }

    /* PNG: 8-byte signature + IHDR chunk */
    static const uint8_t png_sig[8] = { 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A };
    if (memcmp(buf, png_sig, 8) == 0 && memcmp(buf + 12, "IHDR", 4) == 0) {
        uint32_t w = ((uint32_t)buf[16] << 24) | ((uint32_t)buf[17] << 16) |
                     ((uint32_t)buf[18] << 8) | (uint32_t)buf[19];
        uint32_t h = ((uint32_t)buf[20] << 24) | ((uint32_t)buf[21] << 16) |
                     ((uint32_t)buf[22] << 8) | (uint32_t)buf[23];
        close(fd);
        if (w > 0 && w <= 16384 && h > 0 && h <= 16384) {
            *w_out = (int)w;
            *h_out = (int)h;
            return true;
        }
        return false;
    }

    /* JPEG: SOI (FF D8) followed by segments until SOF0..SOF15 */
    if (buf[0] == 0xFF && buf[1] == 0xD8) {
        off_t file_pos = 2;
        size_t pos = 2;
        size_t avail = (size_t)n;
        int guard = 0;

        while (guard++ < 128 && file_pos < 65536) {
            if (pos + 9 > avail) {
                if (lseek(fd, file_pos, SEEK_SET) < 0) break;
                n = read(fd, buf, sizeof(buf));
                if (n < 9) break;
                pos = 0;
                avail = (size_t)n;
            }
            if (buf[pos] != 0xFF) {
                pos++;
                file_pos++;
                continue;
            }
            while (pos < avail && buf[pos] == 0xFF) {
                pos++;
                file_pos++;
            }
            if (pos >= avail) continue;
            uint8_t marker = buf[pos++];
            file_pos++;

            if (marker == 0x00 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) {
                continue;
            }
            if (marker == 0xD9 || marker == 0xDA) {
                break; /* EOI or SOS before SOF */
            }
            if (pos + 7 > avail) {
                if (lseek(fd, file_pos, SEEK_SET) < 0) break;
                n = read(fd, buf, sizeof(buf));
                if (n < 7) break;
                pos = 0;
                avail = (size_t)n;
            }
            uint16_t seg_len = (uint16_t)(((uint16_t)buf[pos] << 8) | buf[pos + 1]);
            if (seg_len < 2) break;

            bool is_sof = (marker >= 0xC0 && marker <= 0xCF &&
                           marker != 0xC4 && marker != 0xC8 && marker != 0xCC);
            if (is_sof && seg_len >= 7) {
                uint16_t h = (uint16_t)(((uint16_t)buf[pos + 3] << 8) | buf[pos + 4]);
                uint16_t w = (uint16_t)(((uint16_t)buf[pos + 5] << 8) | buf[pos + 6]);
                close(fd);
                if (w > 0 && h > 0) {
                    *w_out = (int)w;
                    *h_out = (int)h;
                    return true;
                }
                return false;
            }

            pos += seg_len;
            file_pos += seg_len;
        }
    }

    close(fd);
    return false;
}

static bool find_standby_in_root(const char *root, char *out_path, size_t out_sz) {
    if (!root || !root[0]) return false;
    static const char *const rels[] = {
        "data/misc/standby.png",
        "data/misc/standby-1.png",
        "data/media/0/Android/data/com.tencent.weread.eink/files/standby.png",
        "data/media/0/Android/data/com.tencent.weread.eink/files/standby-1.png",
    };
    for (size_t i = 0; i < sizeof(rels) / sizeof(rels[0]); i++) {
        char p[512];
        int len = snprintf(p, sizeof(p), "%s/%s", root, rels[i]);
        if (len <= 0 || (size_t)len >= sizeof(p)) continue;
        struct stat st;
        if (stat(p, &st) != 0 || !S_ISREG(st.st_mode)) continue;
        if (st.st_size < 4096 || st.st_size > 16 * 1024 * 1024) continue;
        int w = 0, h = 0;
        if (probe_image_dims(p, &w, &h) && w >= 120 && h >= 120) {
            snprintf(out_path, out_sz, "%s", p);
            return true;
        }
    }
    return false;
}

typedef struct {
    char path[512];
    time_t mtime;
    off_t size;
    bool found;
    int scanned;
    int imgs;
    int webps;
} CoverPick;

static bool is_webp_header(const char *path) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    uint8_t h[12];
    ssize_t n = read(fd, h, sizeof(h));
    close(fd);
    return (n == 12 && memcmp(h, "RIFF", 4) == 0 && memcmp(h + 8, "WEBP", 4) == 0);
}

/* Minimal pure-C SHA-256 (FIPS 180-4) for Glide DataCacheKey lookup: SHA-256(url) + ".0" */
static void sha256_hex(const uint8_t *msg, size_t len, char out_hex[65]) {
    static const uint32_t k[64] = {
        0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
        0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
        0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
        0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
        0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
        0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
        0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
        0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
    };
    uint32_t h[8] = {
        0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
        0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u
    };
    uint8_t blk[64];
    size_t off = 0;
    uint64_t bitlen = (uint64_t)len * 8ULL;
    bool pad_started = false;
    bool done = false;

    while (!done) {
        size_t take = 0;
        if (off < len) {
            take = len - off;
            if (take > 64) take = 64;
            memcpy(blk, msg + off, take);
            off += take;
        }
        if (take < 64) {
            memset(blk + take, 0, 64 - take);
            if (!pad_started) {
                blk[take] = 0x80;
                pad_started = true;
            }
            if (take < 56) {
                for (int i = 0; i < 8; i++) {
                    blk[56 + i] = (uint8_t)(bitlen >> (56 - i * 8));
                }
                done = true;
            }
        }

        uint32_t w[64];
        for (int i = 0; i < 16; i++) {
            w[i] = ((uint32_t)blk[i * 4] << 24) | ((uint32_t)blk[i * 4 + 1] << 16) |
                   ((uint32_t)blk[i * 4 + 2] << 8) | (uint32_t)blk[i * 4 + 3];
        }
        for (int i = 16; i < 64; i++) {
            uint32_t s0 = ((w[i - 15] >> 7) | (w[i - 15] << 25)) ^
                          ((w[i - 15] >> 18) | (w[i - 15] << 14)) ^ (w[i - 15] >> 3);
            uint32_t s1 = ((w[i - 2] >> 17) | (w[i - 2] << 15)) ^
                          ((w[i - 2] >> 19) | (w[i - 2] << 13)) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16] + s0 + w[i - 7] + s1;
        }
        uint32_t a = h[0], b = h[1], c = h[2], d = h[3];
        uint32_t e = h[4], f = h[5], g = h[6], hh = h[7];
        for (int i = 0; i < 64; i++) {
            uint32_t S1 = ((e >> 6) | (e << 26)) ^ ((e >> 11) | (e << 21)) ^ ((e >> 25) | (e << 7));
            uint32_t ch = (e & f) ^ ((~e) & g);
            uint32_t temp1 = hh + S1 + ch + k[i] + w[i];
            uint32_t S0 = ((a >> 2) | (a << 30)) ^ ((a >> 13) | (a << 19)) ^ ((a >> 22) | (a << 10));
            uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint32_t temp2 = S0 + maj;
            hh = g; g = f; f = e; e = d + temp1;
            d = c; c = b; b = a; a = temp1 + temp2;
        }
        h[0] += a; h[1] += b; h[2] += c; h[3] += d;
        h[4] += e; h[5] += f; h[6] += g; h[7] += hh;
    }

    static const char hex[] = "0123456789abcdef";
    for (int i = 0; i < 8; i++) {
        for (int j = 0; j < 8; j++) {
            out_hex[i * 8 + j] = hex[(h[i] >> (28 - j * 4)) & 0xFu];
        }
    }
    out_hex[64] = '\0';
}

static bool is_bookid_char(unsigned char c) {
    return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') ||
           (c >= 'a' && c <= 'z') || c == '_' || c == '-';
}

static bool is_url_char(unsigned char c) {
    return c >= 0x21 && c <= 0x7E && c != '"' && c != '\'' && c != '<' && c != '>' && c != '\\';
}

static bool is_plausible_bookid(const char *s, size_t n) {
    if (n < 5 || n > 40) return false;
    bool has_digit = false;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!is_bookid_char(c)) return false;
        if (c >= '0' && c <= '9') has_digit = true;
    }
    return has_digit;
}

static uint16_t read_be16(const uint8_t *p) {
    return (uint16_t)(((uint16_t)p[0] << 8) | (uint16_t)p[1]);
}

static uint32_t read_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static int sqlite_int_serial_size(uint8_t st) {
    switch (st) {
    case 0: case 8: case 9: return 0;
    case 1: return 1;
    case 2: return 2;
    case 3: return 3;
    case 4: return 4;
    case 5: return 6;
    case 6: return 8;
    default: return -1;
    }
}

/* Decode 1..9 byte SQLite big-endian varint; returns bytes consumed or 0 on error */
static size_t decode_sqlite_varint(const uint8_t *p, size_t avail, uint64_t *val_out) {
    uint64_t v = 0;
    for (size_t i = 0; i < 9 && i < avail; i++) {
        if (i == 8) {
            v = (v << 8) | p[i];
            *val_out = v;
            return 9;
        }
        v = (v << 7) | (uint64_t)(p[i] & 0x7Fu);
        if ((p[i] & 0x80u) == 0) {
            *val_out = v;
            return i + 1;
        }
    }
    return 0;
}

/*
 * Walk ONLY the LIVE cells in a SQLite3 Table B-Tree Leaf Page (page type 0x0D)
 * via its cell pointer array, matching Setting(id INT, key TEXT, accountid INT, val TEXT).
 *
 * CRITICAL: WeRead updates Setting via `INSERT OR REPLACE`, which leaves the old
 * deleted cell intact as a freeblock at a higher byte offset on the page while placing
 * the new live cell at a lower byte offset. Walking only live cell pointers guarantees
 * dead freeblocks from previous books are NEVER read!
 *
 * Returns: 1 if non-empty bookId found, 0 if key found with empty/NULL val, -1 if not found.
 */
static int extract_sqlite_setting_from_page(const uint8_t *page, size_t page_sz, bool is_page1,
                                            const char *key, char *out_id, size_t out_sz) {
    size_t hdr_off = is_page1 ? 100U : 0U;
    if (hdr_off + 8U > page_sz) return -1;
    if (page[hdr_off] != 0x0Du) return -1; /* Not a table B-tree leaf page */

    uint16_t cell_count = read_be16(page + hdr_off + 3U);
    if (cell_count == 0 || hdr_off + 8U + (size_t)cell_count * 2U > page_sz) return -1;

    size_t klen = strlen(key);
    if (klen == 0 || klen > 50) return -1;
    uint8_t st_key_expected = (uint8_t)(2U * klen + 13U);
    int status = -1;

    for (uint16_t c = 0; c < cell_count; c++) {
        size_t pos = (size_t)read_be16(page + hdr_off + 8U + (size_t)c * 2U);
        if (pos < hdr_off + 8U + (size_t)cell_count * 2U || pos >= page_sz) continue;

        uint64_t payload_len = 0, rowid = 0;
        size_t n1 = decode_sqlite_varint(page + pos, page_sz - pos, &payload_len);
        if (n1 == 0) continue;
        pos += n1;
        size_t n2 = decode_sqlite_varint(page + pos, page_sz - pos, &rowid);
        if (n2 == 0) continue;
        pos += n2;
        (void)payload_len;
        (void)rowid;

        if (pos + 5U > page_sz) continue;
        uint8_t rec_hdr_len = page[pos];
        if (rec_hdr_len != 5 && rec_hdr_len != 6) continue;
        if (pos + (size_t)rec_hdr_len > page_sz) continue;

        int sz_id = sqlite_int_serial_size(page[pos + 1U]);
        if (sz_id < 0) continue;
        if (page[pos + 2U] != st_key_expected) continue;
        int sz_acc = sqlite_int_serial_size(page[pos + 3U]);
        if (sz_acc < 0) continue;

        uint64_t st_val = 0;
        size_t vbytes = decode_sqlite_varint(page + pos + 4U, (size_t)rec_hdr_len - 4U, &st_val);
        if (vbytes != (size_t)rec_hdr_len - 4U) continue;

        size_t key_off = pos + (size_t)rec_hdr_len + (size_t)sz_id;
        if (key_off + klen + (size_t)sz_acc > page_sz) continue;
        if (memcmp(page + key_off, key, klen) != 0) continue;

        if (st_val == 0 || st_val == 13) {
            out_id[0] = '\0';
            status = 0;
            continue;
        }
        if (st_val >= 15 && (st_val & 1ULL) == 1ULL) {
            size_t val_len = (size_t)((st_val - 13ULL) / 2ULL);
            size_t val_off = key_off + klen + (size_t)sz_acc;
            if (val_len < out_sz && val_off + val_len <= page_sz &&
                is_plausible_bookid((const char *)(page + val_off), val_len)) {
                memcpy(out_id, page + val_off, val_len);
                out_id[val_len] = '\0';
                status = 1;
            }
        }
    }
    return status;
}

/* Scan a SQLite WAL file (validating generation salts) for Setting keys; takes LAST valid frame. */
static bool extract_bookid_from_wal(const char *wal_path, char *out_id, size_t out_sz,
                                    bool *cleared_reading_out) {
    *cleared_reading_out = false;
    int fd = open(wal_path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;

    uint8_t hdr[32];
    if (read(fd, hdr, sizeof(hdr)) != (ssize_t)sizeof(hdr)) {
        close(fd);
        return false;
    }
    uint32_t magic = read_be32(hdr);
    if (magic != 0x377f0682u && magic != 0x377f0683u) {
        close(fd);
        return false;
    }
    uint32_t page_sz = read_be32(hdr + 8);
    if (page_sz < 512 || page_sz > 65536 || (page_sz & (page_sz - 1u)) != 0) {
        close(fd);
        return false;
    }
    uint32_t salt1 = read_be32(hdr + 16);
    uint32_t salt2 = read_be32(hdr + 20);

    uint8_t *frame = (uint8_t *)malloc(24U + (size_t)page_sz);
    if (!frame) {
        close(fd);
        return false;
    }

    char reading_id[64];
    char last_id[64];
    reading_id[0] = '\0';
    last_id[0] = '\0';
    int reading_st = -1;
    int last_st = -1;

    const size_t frame_sz = 24U + (size_t)page_sz;
    const size_t max_bytes = 16 * 1024 * 1024;
    size_t scanned = 0;

    while (scanned + frame_sz <= max_bytes) {
        ssize_t n = read(fd, frame, frame_sz);
        if (n != (ssize_t)frame_sz) break;
        scanned += frame_sz;

        /* Stop at first frame whose salt does not match the current WAL generation */
        if (read_be32(frame + 8) != salt1 || read_be32(frame + 12) != salt2) {
            break;
        }

        uint32_t pgno = read_be32(frame);
        bool is_page1 = (pgno == 1u);

        char tmp[64];
        int rs = extract_sqlite_setting_from_page(frame + 24, page_sz, is_page1, "Reading_book_id", tmp, sizeof(tmp));
        if (rs == 1) {
            snprintf(reading_id, sizeof(reading_id), "%s", tmp);
            reading_st = 1;
        } else if (rs == 0) {
            reading_id[0] = '\0';
            reading_st = 0;
        }

        int ls = extract_sqlite_setting_from_page(frame + 24, page_sz, is_page1, "Last_Read_Book", tmp, sizeof(tmp));
        if (ls == 1) {
            snprintf(last_id, sizeof(last_id), "%s", tmp);
            last_st = 1;
        }
    }

    free(frame);
    close(fd);

    if (reading_st == 1 && reading_id[0]) {
        snprintf(out_id, out_sz, "%s", reading_id);
        return true;
    }
    if (reading_st == 0) {
        *cleared_reading_out = true;
    }
    if (last_st == 1 && last_id[0]) {
        snprintf(out_id, out_sz, "%s", last_id);
        return true;
    }
    return false;
}

/* Scan a main SQLite WRReader DB file page-by-page (live B-tree leaf cells only) */
static bool extract_bookid_from_sqlite_db(const char *db_path, bool skip_reading_key,
                                          char *out_id, size_t out_sz) {
    int fd = open(db_path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;

    uint8_t hdr[100];
    if (read(fd, hdr, sizeof(hdr)) != (ssize_t)sizeof(hdr) ||
        memcmp(hdr, "SQLite format 3\0", 16) != 0) {
        close(fd);
        return false;
    }
    uint32_t page_sz = (uint32_t)read_be16(hdr + 16);
    if (page_sz == 1u) page_sz = 65536u;
    if (page_sz < 512u || page_sz > 65536u || (page_sz & (page_sz - 1u)) != 0) {
        close(fd);
        return false;
    }
    if (lseek(fd, 0, SEEK_SET) < 0) {
        close(fd);
        return false;
    }

    uint8_t *page = (uint8_t *)malloc(page_sz);
    if (!page) {
        close(fd);
        return false;
    }

    char reading_id[64];
    char last_id[64];
    reading_id[0] = '\0';
    last_id[0] = '\0';

    const size_t max_scan = 32 * 1024 * 1024;
    size_t total = 0;
    uint32_t pgno = 0;

    while (total + page_sz <= max_scan) {
        ssize_t n = read(fd, page, page_sz);
        if (n != (ssize_t)page_sz) break;
        total += page_sz;
        pgno++;
        bool is_page1 = (pgno == 1u);

        char tmp[64];
        if (!skip_reading_key) {
            if (extract_sqlite_setting_from_page(page, page_sz, is_page1, "Reading_book_id", tmp, sizeof(tmp)) == 1) {
                snprintf(reading_id, sizeof(reading_id), "%s", tmp);
            }
        }
        if (extract_sqlite_setting_from_page(page, page_sz, is_page1, "Last_Read_Book", tmp, sizeof(tmp)) == 1) {
            snprintf(last_id, sizeof(last_id), "%s", tmp);
        }
    }

    free(page);
    close(fd);

    if (!skip_reading_key && reading_id[0]) {
        snprintf(out_id, out_sz, "%s", reading_id);
        return true;
    }
    if (last_id[0]) {
        snprintf(out_id, out_sz, "%s", last_id);
        return true;
    }
    return false;
}

static bool extract_bookid_from_wrreader(const char *db_path, char *out_id, size_t out_sz) {
    char wal_path[528];
    int wl = snprintf(wal_path, sizeof(wal_path), "%s-wal", db_path);
    bool cleared_reading = false;
    if (wl > 0 && (size_t)wl < sizeof(wal_path)) {
        if (extract_bookid_from_wal(wal_path, out_id, out_sz, &cleared_reading)) {
            return true;
        }
    }
    return extract_bookid_from_sqlite_db(db_path, cleared_reading, out_id, out_sz);
}

static bool extract_bookid_from_file(const char *path, char *out_id, size_t out_sz) {
    static const char *const keys[] = {
        "Reading_book_id",
        "Last_Read_Book",
        "currentReadingBookId",
        "lastReadBookId",
        "readingBookId",
        "last_read_book_id",
        "curReadingBookId"
    };
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;

    uint8_t buf[65536];
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return false;
    buf[n] = '\0';

    for (size_t ki = 0; ki < sizeof(keys) / sizeof(keys[0]); ki++) {
        const char *key = keys[ki];
        size_t klen = strlen(key);
        for (size_t i = 0; i + klen + 6 < (size_t)n; i++) {
            if (memcmp(buf + i, key, klen) != 0) continue;
            /* Advance past XML/MMKV delimiters (", >, =, :, length varint, etc.) up to 24 bytes */
            size_t j = i + klen;
            size_t limit = j + 24;
            if (limit > (size_t)n) limit = (size_t)n;
            while (j < limit && !is_bookid_char(buf[j])) j++;
            /* In XML (<string name="currentReadingBookId">3300012345</string>), skip "> */
            size_t start = j;
            while (j < (size_t)n && is_bookid_char(buf[j])) j++;
            size_t idlen = j - start;
            if (is_plausible_bookid((const char *)(buf + start), idlen) && idlen < out_sz) {
                memcpy(out_id, buf + start, idlen);
                out_id[idlen] = '\0';
                return true;
            }
        }
    }
    return false;
}

static bool find_current_bookid_in_root(const char *root, char *out_id, size_t out_sz) {
    if (!root || !root[0]) return false;

    /* Primary: WeRead per-account SQLite DB databases/<userVid>/WRReader (+ WRReader-wal) */
    static const char *const db_roots[] = {
        "data/data/com.tencent.weread.eink/databases",
        "data/user/0/com.tencent.weread.eink/databases",
        "data/data/com.tencent.weread/databases",
        "data/user/0/com.tencent.weread/databases",
    };
    char best_db[512];
    best_db[0] = '\0';
    time_t best_db_mt = 0;

    for (size_t i = 0; i < sizeof(db_roots) / sizeof(db_roots[0]); i++) {
        char dpath[512];
        int len = snprintf(dpath, sizeof(dpath), "%s/%s", root, db_roots[i]);
        if (len <= 0 || (size_t)len >= sizeof(dpath)) continue;
        DIR *dir = opendir(dpath);
        if (!dir) continue;
        struct dirent *de;
        while ((de = readdir(dir)) != NULL) {
            if (de->d_name[0] == '.') continue;
            char cand_db[512];
            int clen = snprintf(cand_db, sizeof(cand_db), "%s/%s/WRReader", dpath, de->d_name);
            if (clen <= 0 || (size_t)clen >= sizeof(cand_db)) continue;
            struct stat st;
            if (stat(cand_db, &st) != 0 || !S_ISREG(st.st_mode)) continue;
            time_t eff_mt = st.st_mtime;
            char cand_wal[528];
            int wlen = snprintf(cand_wal, sizeof(cand_wal), "%s-wal", cand_db);
            struct stat wst;
            if (wlen > 0 && (size_t)wlen < sizeof(cand_wal) &&
                stat(cand_wal, &wst) == 0 && S_ISREG(wst.st_mode) && wst.st_mtime > eff_mt) {
                eff_mt = wst.st_mtime;
            }
            if (!best_db[0] || eff_mt >= best_db_mt) {
                snprintf(best_db, sizeof(best_db), "%s", cand_db);
                best_db_mt = eff_mt;
            }
        }
        closedir(dir);
    }
    if (best_db[0] && extract_bookid_from_wrreader(best_db, out_id, out_sz)) {
        return true;
    }

    /* Secondary fallback: shared_prefs / mmkv */
    static const char *const subdirs[] = {
        "data/data/com.tencent.weread.eink/shared_prefs",
        "data/data/com.tencent.weread.eink/files/mmkv",
        "data/user/0/com.tencent.weread.eink/shared_prefs",
        "data/user/0/com.tencent.weread.eink/files/mmkv",
        "data/data/com.tencent.weread/shared_prefs",
        "data/data/com.tencent.weread/files/mmkv",
        "data/user/0/com.tencent.weread/shared_prefs",
        "data/user/0/com.tencent.weread/files/mmkv",
    };
    time_t best_mt = 0;
    bool found = false;

    for (size_t i = 0; i < sizeof(subdirs) / sizeof(subdirs[0]); i++) {
        char dpath[512];
        int len = snprintf(dpath, sizeof(dpath), "%s/%s", root, subdirs[i]);
        if (len <= 0 || (size_t)len >= sizeof(dpath)) continue;
        DIR *dir = opendir(dpath);
        if (!dir) continue;
        struct dirent *de;
        while ((de = readdir(dir)) != NULL) {
            if (de->d_name[0] == '.') continue;
            if (strstr(de->d_name, ".crc") != NULL) continue;
            char fpath[512];
            int flen = snprintf(fpath, sizeof(fpath), "%s/%s", dpath, de->d_name);
            if (flen <= 0 || (size_t)flen >= sizeof(fpath)) continue;
            struct stat st;
            if (stat(fpath, &st) != 0 || !S_ISREG(st.st_mode)) continue;
            if (st.st_size < 16 || st.st_size > 2 * 1024 * 1024) continue;
            if (found && st.st_mtime < best_mt) continue;
            char cand[64];
            if (extract_bookid_from_file(fpath, cand, sizeof(cand))) {
                snprintf(out_id, out_sz, "%s", cand);
                best_mt = st.st_mtime;
                found = true;
            }
        }
        closedir(dir);
    }
    return found;
}

static int g_glide_webp_hits = 0;

static bool try_glide_hash_in_root(const char *root, const char *hash_hex,
                                   char *out_path, size_t out_sz) {
    if (!root || !root[0]) return false;
    static const char *const cdirs[] = {
        "data/data/com.tencent.weread.eink/cache/dataImage",
        "data/data/com.tencent.weread.eink/cache/resourceImage",
        "data/data/com.tencent.weread.eink/cache/image_manager_disk_cache",
        "data/data/com.tencent.weread.eink/cache/WR_DISK_CACHE",
        "data/user/0/com.tencent.weread.eink/cache/dataImage",
        "data/user/0/com.tencent.weread.eink/cache/resourceImage",
        "data/user/0/com.tencent.weread.eink/cache/image_manager_disk_cache",
        "data/user/0/com.tencent.weread.eink/cache/WR_DISK_CACHE",
        "data/media/0/Android/data/com.tencent.weread.eink/cache/dataImage",
        "data/media/0/Android/data/com.tencent.weread.eink/cache/resourceImage",
        "data/media/0/Android/data/com.tencent.weread.eink/cache/image_manager_disk_cache",
        "data/media/0/Android/data/com.tencent.weread.eink/cache/WR_DISK_CACHE",
        "data/data/com.tencent.weread/cache/dataImage",
        "data/data/com.tencent.weread/cache/resourceImage",
        "data/data/com.tencent.weread/cache/image_manager_disk_cache",
        "data/data/com.tencent.weread/cache/WR_DISK_CACHE",
        "data/user/0/com.tencent.weread/cache/dataImage",
        "data/user/0/com.tencent.weread/cache/resourceImage",
        "data/user/0/com.tencent.weread/cache/image_manager_disk_cache",
        "data/user/0/com.tencent.weread/cache/WR_DISK_CACHE",
    };
    for (size_t i = 0; i < sizeof(cdirs) / sizeof(cdirs[0]); i++) {
        char p[512];
        int len = snprintf(p, sizeof(p), "%s/%s/%s.0", root, cdirs[i], hash_hex);
        if (len <= 0 || (size_t)len >= sizeof(p)) continue;
        struct stat st;
        if (stat(p, &st) != 0 || !S_ISREG(st.st_mode)) continue;
        if (st.st_size < 3072 || st.st_size > 16 * 1024 * 1024) continue;
        int w = 0, h = 0;
        if (probe_image_dims(p, &w, &h) && w >= 100 && h >= 120) {
            snprintf(out_path, out_sz, "%s", p);
            return true;
        }
        if (is_webp_header(p)) {
            g_glide_webp_hits++;
        }
    }
    return false;
}

static bool try_cover_url_with_prefixes(const char *url, const char *root, const char *fallback_root,
                                        char *out_path, size_t out_sz) {
    char hash[65];
    /* Try higher-res WeRead cover prefixes first (Covers.getCoverLevel: t9/t8/t7/t6/s), then exact URL */
    const char *slash = strrchr(url, '/');
    if (slash && (strncmp(slash + 1, "s_", 2) == 0 || strncmp(slash + 1, "t6_", 3) == 0 ||
                  strncmp(slash + 1, "t7_", 3) == 0 || strncmp(slash + 1, "t8_", 3) == 0 ||
                  strncmp(slash + 1, "t9_", 3) == 0)) {
        const char *tail = strchr(slash + 1, '_');
        if (tail) {
            static const char *const pfxs[] = { "t9", "t8", "t7", "t6", "s" };
            size_t head_len = (size_t)((slash + 1) - url);
            for (size_t pi = 0; pi < sizeof(pfxs) / sizeof(pfxs[0]); pi++) {
                char var_url[512];
                int vl = snprintf(var_url, sizeof(var_url), "%.*s%s%s",
                                  (int)head_len, url, pfxs[pi], tail);
                if (vl <= 0 || (size_t)vl >= sizeof(var_url)) continue;
                sha256_hex((const uint8_t *)var_url, (size_t)vl, hash);
                if (try_glide_hash_in_root(root, hash, out_path, out_sz) ||
                    try_glide_hash_in_root(fallback_root, hash, out_path, out_sz)) {
                    return true;
                }
            }
        }
    }

    sha256_hex((const uint8_t *)url, strlen(url), hash);
    return try_glide_hash_in_root(root, hash, out_path, out_sz) ||
           try_glide_hash_in_root(fallback_root, hash, out_path, out_sz);
}

static bool try_cover_url_variants(const char *url, const char *root, const char *fallback_root,
                                   char *out_path, size_t out_sz) {
    if (try_cover_url_with_prefixes(url, root, fallback_root, out_path, out_sz)) {
        return true;
    }
    /* Also try http:// <-> https:// scheme swap (Book DB may store http:// while Glide fetches https://) */
    char alt[512];
    int al = 0;
    if (strncmp(url, "http://", 7) == 0) {
        al = snprintf(alt, sizeof(alt), "https://%s", url + 7);
    } else if (strncmp(url, "https://", 8) == 0) {
        al = snprintf(alt, sizeof(alt), "http://%s", url + 8);
    }
    if (al > 0 && (size_t)al < sizeof(alt)) {
        return try_cover_url_with_prefixes(alt, root, fallback_root, out_path, out_sz);
    }
    return false;
}

/* Pull the URL that starts at buf[j] (http:// or https://) into url[]; returns its length, 0 when there is none. */
static size_t extract_url_at(const uint8_t *buf, size_t j, size_t limit, char *url, size_t url_sz) {
    if (j + 16 >= limit || buf[j] != 'h') return 0;
    if (memcmp(buf + j, "https://", 8) != 0 && memcmp(buf + j, "http://", 7) != 0) return 0;
    size_t uend = j;
    while (uend < limit && is_url_char(buf[uend])) uend++;
    size_t ulen = uend - j;
    if (ulen < 20) return 0;
    if (ulen >= url_sz) ulen = url_sz - 1;
    memcpy(url, buf + j, ulen);
    url[ulen] = '\0';
    return ulen;
}

/* A book cover, not an avatar / banner / other picture the same rows may carry
 * (avatars: wx.qlogo.cn, res.weread.qq.com/wravatar). Covers: .../cover/..., wrepub (uploaded books). */
static bool is_cover_url(const char *url) {
    return strstr(url, "cover") != NULL || strstr(url, "wrepub") != NULL;
}

static bool try_url_str(const char *url, size_t ulen, const char *root, const char *fallback_root,
                        char *out_path, size_t out_sz) {
    /*
     * SQLite TEXT columns are NOT NUL-terminated: `cover` is immediately followed by `intro`
     * or the next B-tree cell's length varint (which may be printable ASCII!).
     * Trim right after standard image extensions (.jpg/.jpeg/.png/.webp) first.
     */
    /* Imported books (#579 / #595, PW6 2.0.194 log): the cover URL is ".../wrepub/CB_xxx_parsecover", with no image
     * extension to trim at. In the SQLite record the next column follows directly (one length byte, then the book
     * format: "tepub", "aepub", "%epub"...), and those bytes are URL characters too, so the URL came out as
     * "..._parsecovertepub" and its hash never matched the cached file. Cut right after "_parsecover". */
    {
        const char *pc = strstr(url, "_parsecover");
        if (pc != NULL) {
            size_t elen = (size_t)(pc - url) + strlen("_parsecover");
            if (elen < ulen && elen < 512) {
                char trimmed[512];
                memcpy(trimmed, url, elen);
                trimmed[elen] = '\0';
                if (try_cover_url_variants(trimmed, root, fallback_root, out_path, out_sz)) {
                    return true;
                }
            }
        }
    }
    static const char *const exts[] = { ".jpg", ".jpeg", ".png", ".webp", ".JPG", ".JPEG", ".PNG" };
    for (size_t ei = 0; ei < sizeof(exts) / sizeof(exts[0]); ei++) {
        const char *ep = strstr(url, exts[ei]);
        if (ep != NULL) {
            size_t elen = (size_t)(ep - url) + strlen(exts[ei]);
            if (elen < ulen) {
                char trimmed[512];
                memcpy(trimmed, url, elen);
                trimmed[elen] = '\0';
                if (try_cover_url_variants(trimmed, root, fallback_root, out_path, out_sz)) {
                    return true;
                }
            }
        }
    }
    return try_cover_url_variants(url, root, fallback_root, out_path, out_sz);
}

/*
 * #117 (Kindle 2024 basic: "the cover screensaver is not the book I am reading"). The old matcher took the
 * first cached picture whose URL contained "cover" / "weread" / "myqcloud" / "qqreader" within 1 KB after
 * ANY occurrence of the bookId bytes, and 256 bytes before it:
 *   - a short numeric id (465030) also matches inside longer numbers, URLs and other ids;
 *   - when this book's own cover was not in the Glide cache, the forward scan ran on into the NEXT row and
 *     took that book's cover (the backward scan took the previous row's);
 *   - avatars and other WeRead pictures counted as covers.
 * Field logs show the same picture for two different books on two devices (3b7b3cf2... for 40055543 and
 * CB_FpgDR2...), and two pictures alternating for one book.
 * Now a match has a score and the best one wins:
 *   3  the cover URL itself contains the bookId (cdn.weread.qq.com/.../YueWen_465030/s_YueWen_465030.jpg,
 *      wrepub/CB_xxx): certain;
 *   2  the FIRST URL after a clean occurrence of the bookId (see bookid_occurrence) is a cover and is cached
 *      (the Book row is bookId, author, title, cover: the first URL after the id is this row's cover). Only
 *      that first URL: if it is not a cached cover, nothing from this occurrence (never the next row's).
 * The backward scan is kept only for non-SQLite files (MMKV / XML prefs), where rows have no such order.
 * No match = no WeRead cover (the caller shows the normal screensaver): better than another book's cover.
 */
static int g_cover_score = 0;
/* #579 (PW6 2.0.190: covers of some imported CB_ books never found, another CB_ book of the same user works):
 * say WHY nothing was found, so the next diagnostics bundle tells which case it is:
 *   occ   clean occurrences of the bookId in the databases (0 = the id is not there at all);
 *   url   occurrences followed by a URL in the same row; nourl = followed by none (WeRead draws a text cover itself);
 *   other the first URL is not a cover URL by is_cover_url (kept in `last`, so the rule can be widened with evidence);
 *   miss  a cover URL that is not in the Glide cache (kept in `last`).
 * Only the URL of this book's own row is printed (a public CDN address; the bookId is already in the log).
 * occ counts every scanned file, the preferences file that names the current book included. */
static int g_cd_occ = 0, g_cd_url = 0, g_cd_nourl = 0, g_cd_other = 0, g_cd_miss = 0;
static char g_cd_last[161];
static void cd_note_url(const char *url) {
    size_t n = strlen(url); if (n > sizeof(g_cd_last) - 1) n = sizeof(g_cd_last) - 1;
    for (size_t k = 0; k < n; k++) { unsigned char c = (unsigned char)url[k]; g_cd_last[k] = (c > ' ' && c < 127 && c != ')' && c != '(' && c != '=') ? (char)c : '_'; }   /* no '=': the host parses "bookid=" out of this line (saver.sh) */
    g_cd_last[n] = '\0';
}

/* Where a numeric bookId occurrence sits: 0 = inside a longer number (a digit follows: never this book),
 * 1 = a digit right before it (a longer number, or just the low byte of the row's binary INTEGER id column:
 * only a URL that itself carries the id counts), 2 = clean. The bytes around a TEXT column in a SQLite record
 * are other columns, so letters next to it mean nothing (author "Dee..." right after a CB_ id).
 * CB_xxx ids (28 characters) do not occur by accident: always 2. */
static int bookid_occurrence(const uint8_t *buf, size_t i, size_t blen, size_t avail, bool numeric_id) {
    if (!numeric_id) return 2;
    if (i + blen < avail && buf[i + blen] >= '0' && buf[i + blen] <= '9') return 0;
    if (i > 0 && buf[i - 1] >= '0' && buf[i - 1] <= '9') return 1;
    return 2;
}
/* The id inside a URL (.../YueWen_465030/s_YueWen_465030.jpg): not a row's bookId column. Taking the "first URL
 * after it" from there would skip this row's own (uncached) cover and land on the next row's. */
static bool inside_url(const uint8_t *buf, size_t i) {
    size_t lo = i > 512 ? i - 512 : 0;
    for (size_t k = i; k > lo; k--) {
        if (!is_url_char(buf[k - 1])) return false;
        if (buf[k - 1] == 'h' && k - 1 + 7 <= i && (memcmp(buf + k - 1, "http://", 7) == 0 || memcmp(buf + k - 1, "https:/", 7) == 0)) return true;
    }
    return false;
}
/* The cover URL carries this bookId as a whole token (.../YueWen_465030/s_YueWen_465030.jpg, wrepub/CB_xxx...):
 * not 3465030, not 4650301. */
static bool url_has_bookid(const char *url, const char *book_id, bool numeric_id) {
    size_t blen = strlen(book_id);
    for (const char *p = strstr(url, book_id); p; p = strstr(p + 1, book_id)) {
        unsigned char b = p > url ? (unsigned char)p[-1] : '/';
        unsigned char a = (unsigned char)p[blen];
        if (numeric_id) {
            if ((b >= '0' && b <= '9') || (a >= '0' && a <= '9')) continue;
        } else {
            if (is_bookid_char(b) && b != '_' && b != '-') continue;
            if (is_bookid_char(a) && a != '_' && a != '-') continue;
        }
        return true;
    }
    return false;
}

/* #247 (KT6 Mini 0.4.70, "the cover screensaver is the wrong book again"): one CB_ book drew two different
 * pictures on different days, both match=2. The id also sits in rows that have no cover column (reading progress,
 * shelf order ...); the "first URL after the id" was then the cover in the NEXT row, i.e. another book's, and which
 * file / occurrence got scanned first decided the picture. A row's own cover comes before the next row's bookId:
 * when another bookId (CB_ + 20 id characters, or a standalone run of 6+ ASCII digits; SQLite stores integers in
 * binary, so a digit run in a record is a TEXT column such as another bookId) lies between this id and the URL,
 * the URL belongs to that other row and is not taken. */
static bool other_bookid_between(const uint8_t *buf, size_t from, size_t to, const char *book_id) {
    size_t blen = strlen(book_id);
    for (size_t k = from; k < to; k++) {
        if (k + 3 <= to && buf[k] == 'C' && buf[k + 1] == 'B' && buf[k + 2] == '_') {
            size_t e = k + 3;
            while (e < to && is_bookid_char(buf[e])) e++;
            if (e - k >= 20 && !(e - k == blen && memcmp(buf + k, book_id, blen) == 0)) return true;
            k = e;
            continue;
        }
        if (buf[k] >= '0' && buf[k] <= '9' && (k == from || buf[k - 1] < '0' || buf[k - 1] > '9')) {
            size_t e = k;
            while (e < to && buf[e] >= '0' && buf[e] <= '9') e++;
            if (e - k >= 6 && !(e - k == blen && memcmp(buf + k, book_id, blen) == 0)) return true;
            k = e;
        }
    }
    return false;
}

/* Scan one WeRead DB / WAL / MMKV / prefs file. Returns the best score found (0, 2, 3); out_path gets that cover. */
static int find_cover_for_bookid_in_file(const char *path, const char *book_id,
                                         const char *root, const char *fallback_root,
                                         char *out_path, size_t out_sz) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;

    size_t blen = strlen(book_id);
    bool numeric_id = true;
    for (size_t k = 0; k < blen; k++) if (book_id[k] < '0' || book_id[k] > '9') { numeric_id = false; break; }
    uint8_t *buf = (uint8_t *)malloc(65536 + 1536);
    if (!buf) {
        close(fd);
        return 0;
    }

    int best = 0;
    size_t carry = 0;
    size_t total = 0;
    bool first_chunk = true;
    bool sqlite_like = false;
    const size_t max_scan = 32 * 1024 * 1024;

    while (best < 3 && total < max_scan) {
        ssize_t n = read(fd, buf + carry, 65536);
        if (n <= 0) break;
        size_t avail = carry + (size_t)n;
        total += (size_t)n;
        if (first_chunk) {
            first_chunk = false;
            /* SQLite DB ("SQLite format 3") or WAL (magic 0x377f0682 / 0x377f0683) */
            if ((avail >= 16 && memcmp(buf, "SQLite format 3", 15) == 0) ||
                (avail >= 4 && buf[0] == 0x37 && buf[1] == 0x7f && buf[2] == 0x06 && (buf[3] == 0x82 || buf[3] == 0x83))) {
                sqlite_like = true;
            }
        }

        /* occurrences that end in the last 1536 bytes are handled in the next chunk (carried over) */
        size_t scan_end = (n == 65536 && avail > 1536) ? avail - 1536 : avail;
        for (size_t i = 0; i + blen <= scan_end && best < 3; i++) {
            if (buf[i] != (uint8_t)book_id[0] || memcmp(buf + i, book_id, blen) != 0) continue;
            int occ = bookid_occurrence(buf, i, blen, avail, numeric_id);
            if (occ == 0 || inside_url(buf, i)) continue;
            char url[512];
            char hit[512];
            size_t fwd_hi = (i + blen + 1024 < avail) ? (i + blen + 1024) : avail;
            g_cd_occ++;
            bool cd_seen = false;
            for (size_t j = i + blen; j + 16 < fwd_hi; j++) {
                size_t ul = extract_url_at(buf, j, fwd_hi, url, sizeof(url));
                if (ul == 0) continue;
                cd_seen = true; g_cd_url++;
                /* the first URL after the id belongs to this row: try it, then stop either way.
                 * Unless another bookId comes first: then this row had no cover and the URL is the next row's (#247). */
                if (is_cover_url(url) && (url_has_bookid(url, book_id, numeric_id) || !other_bookid_between(buf, i + blen, j, book_id))) {
                    int sc = url_has_bookid(url, book_id, numeric_id) ? 3 : (occ == 2 ? 2 : 0);
                    if (sc > best && try_url_str(url, ul, root, fallback_root, hit, sizeof(hit))) {
                        best = sc;
                        snprintf(out_path, out_sz, "%s", hit);
                    } else if (sc > best) { g_cd_miss++; cd_note_url(url); }
                } else if (!is_cover_url(url)) { g_cd_other++; if (!g_cd_miss) cd_note_url(url); }
                break;
            }
            if (!cd_seen) g_cd_nourl++;
            if (best >= 3 || sqlite_like) continue;
            /* MMKV / JSON / XML: the URL may come before the id; closest first */
            size_t bwd_lo = (i > 256) ? (i - 256) : 0;
            for (size_t j = i; j > bwd_lo; j--) {
                size_t ul = extract_url_at(buf, j - 1, i, url, sizeof(url));
                if (ul == 0) continue;
                if (is_cover_url(url) && (url_has_bookid(url, book_id, numeric_id) || !other_bookid_between(buf, j - 1 + ul, i, book_id))) {
                    int sc = url_has_bookid(url, book_id, numeric_id) ? 3 : (occ == 2 ? 2 : 0);
                    if (sc > best && try_url_str(url, ul, root, fallback_root, hit, sizeof(hit))) {
                        best = sc;
                        snprintf(out_path, out_sz, "%s", hit);
                    }
                }
                break;
            }
        }

        carry = (avail > 1536) ? 1536 : avail;
        if (n < 65536) break;
        memmove(buf, buf + avail - carry, carry);
    }

    free(buf);
    close(fd);
    return best;
}

/* Keep the better of two matches: a certain one (3) anywhere beats a row match (2); among row matches the
 * first file in search order wins (the per-account WRReader DB before the flat dirs). */
static bool cover_consider(int sc, const char *cand, char *out_path, size_t out_sz) {
    if (sc > g_cover_score) {
        g_cover_score = sc;
        snprintf(out_path, out_sz, "%s", cand);
    }
    return g_cover_score >= 3;
}

static bool find_cover_for_bookid(const char *book_id, const char *root, const char *fallback_root,
                                  char *out_path, size_t out_sz) {
    if (!book_id || !book_id[0]) return false;
    const char *roots[2] = { root, (fallback_root && root && strcmp(fallback_root, root) != 0) ? fallback_root : NULL };
    g_cover_score = 0;
    char cand[512];

    /* Primary: per-account WRReader DB (+ WRReader-wal) in databases/<userVid>/ */
    static const char *const db_roots[] = {
        "data/data/com.tencent.weread.eink/databases",
        "data/user/0/com.tencent.weread.eink/databases",
        "data/data/com.tencent.weread/databases",
        "data/user/0/com.tencent.weread/databases",
    };
    for (int ri = 0; ri < 2; ri++) {
        if (!roots[ri]) continue;
        for (size_t di = 0; di < sizeof(db_roots) / sizeof(db_roots[0]); di++) {
            char dpath[512];
            int len = snprintf(dpath, sizeof(dpath), "%s/%s", roots[ri], db_roots[di]);
            if (len <= 0 || (size_t)len >= sizeof(dpath)) continue;
            DIR *dir = opendir(dpath);
            if (!dir) continue;
            struct dirent *de;
            while ((de = readdir(dir)) != NULL) {
                if (de->d_name[0] == '.') continue;
                /* the WAL first: it holds the newest copy of a row that changed since the last checkpoint */
                static const char *const wr_names[] = { "WRReader-wal", "WRReader" };
                for (size_t wi = 0; wi < 2; wi++) {
                    char fpath[512];
                    int flen = snprintf(fpath, sizeof(fpath), "%s/%s/%s",
                                        dpath, de->d_name, wr_names[wi]);
                    if (flen <= 0 || (size_t)flen >= sizeof(fpath)) continue;
                    struct stat st;
                    if (stat(fpath, &st) != 0 || !S_ISREG(st.st_mode)) continue;
                    if (st.st_size < 32 || st.st_size > 64 * 1024 * 1024) continue;
                    int sc = find_cover_for_bookid_in_file(fpath, book_id, root, fallback_root, cand, sizeof(cand));
                    if (cover_consider(sc, cand, out_path, out_sz)) {
                        closedir(dir);
                        return true;
                    }
                }
            }
            closedir(dir);
        }
    }

    /* Secondary: flat databases / mmkv / shared_prefs */
    static const char *const db_dirs[] = {
        "data/data/com.tencent.weread.eink/databases",
        "data/data/com.tencent.weread.eink/files/mmkv",
        "data/data/com.tencent.weread.eink/shared_prefs",
        "data/user/0/com.tencent.weread.eink/databases",
        "data/user/0/com.tencent.weread.eink/files/mmkv",
        "data/user/0/com.tencent.weread.eink/shared_prefs",
        "data/data/com.tencent.weread/databases",
        "data/data/com.tencent.weread/files/mmkv",
        "data/user/0/com.tencent.weread/databases",
        "data/user/0/com.tencent.weread/files/mmkv",
    };
    for (int ri = 0; ri < 2; ri++) {
        if (!roots[ri]) continue;
        for (size_t di = 0; di < sizeof(db_dirs) / sizeof(db_dirs[0]); di++) {
            char dpath[512];
            int len = snprintf(dpath, sizeof(dpath), "%s/%s", roots[ri], db_dirs[di]);
            if (len <= 0 || (size_t)len >= sizeof(dpath)) continue;
            DIR *dir = opendir(dpath);
            if (!dir) continue;
            struct dirent *de;
            while ((de = readdir(dir)) != NULL) {
                if (de->d_name[0] == '.') continue;
                if (strstr(de->d_name, "-shm") != NULL || strstr(de->d_name, ".crc") != NULL) continue;
                char fpath[512];
                int flen = snprintf(fpath, sizeof(fpath), "%s/%s", dpath, de->d_name);
                if (flen <= 0 || (size_t)flen >= sizeof(fpath)) continue;
                struct stat st;
                if (stat(fpath, &st) != 0 || !S_ISREG(st.st_mode)) continue;
                if (st.st_size < 32 || st.st_size > 16 * 1024 * 1024) continue;
                int sc = find_cover_for_bookid_in_file(fpath, book_id, root, fallback_root, cand, sizeof(cand));
                if (cover_consider(sc, cand, out_path, out_sz)) {
                    closedir(dir);
                    return true;
                }
            }
            closedir(dir);
        }
    }
    return g_cover_score > 0;
}

static int cmd_cover(int argc, char **argv) {
    const char *root = NULL;
    const char *fallback_root = NULL;
    bool draw_fb = true;

    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--root") == 0 && i + 1 < argc) {
            root = argv[++i];
        } else if (strcmp(argv[i], "--fallback-root") == 0 && i + 1 < argc) {
            fallback_root = argv[++i];
        } else if (strcmp(argv[i], "--fb") == 0) {
            draw_fb = true;
        } else if (strcmp(argv[i], "--print-only") == 0) {
            draw_fb = false;
        } else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
            printf("Usage: vdminipanel cover [--root <dir>] [--fallback-root <dir>] [--fb | --print-only]\n");
            return 0;
        } else {
            fprintf(stderr, "vdminipanel cover: unknown option '%s'\n", argv[i]);
            return 2;
        }
    }

    if (!root || !root[0]) root = "/mnt/base-us/system/veradroid-mini";

    char chosen[512];
    chosen[0] = '\0';
    char cur_book_id[64];
    cur_book_id[0] = '\0';
    const char *tier = "none";
    g_glide_webp_hits = 0;
    g_cd_occ = g_cd_url = g_cd_nourl = g_cd_other = g_cd_miss = 0; g_cd_last[0] = '\0';

    /* Tier 1: native WeRead standby.png */
    if (find_standby_in_root(root, chosen, sizeof(chosen)) ||
        find_standby_in_root(fallback_root, chosen, sizeof(chosen))) {
        tier = "standby";
    } else {
        /* Tier 2: exact currently-reading bookId -> cover URL -> Glide SHA-256 cache.
         * Never blindly scan dataImage/resourceImage without a matched bookId, because
         * WeRead caches bookstore recommendation/ad covers there for books not in the user's library. */
        if (find_current_bookid_in_root(root, cur_book_id, sizeof(cur_book_id)) ||
            find_current_bookid_in_root(fallback_root, cur_book_id, sizeof(cur_book_id))) {
            if (find_cover_for_bookid(cur_book_id, root, fallback_root, chosen, sizeof(chosen))) {
                tier = "bookid";
            }
        }
    }

    if (!chosen[0]) {
        if (cur_book_id[0]) {
            fprintf(stderr, "no cover for current bookid=%s (root=%s webp_hit=%d occ=%d url=%d nourl=%d other=%d miss=%d last=%s)\n",
                    cur_book_id, root, g_glide_webp_hits, g_cd_occ, g_cd_url, g_cd_nourl, g_cd_other, g_cd_miss,
                    g_cd_last[0] ? g_cd_last : "-");
        } else {
            fprintf(stderr, "no current bookid (root=%s); skipping random cache scan\n", root);
        }
        return 1; /* No exact cover found; caller falls back to screensaver/ */
    }

    if (!draw_fb) {
        printf("%s (tier=%s bookid=%s match=%d)\n", chosen, tier, cur_book_id[0] ? cur_book_id : "none", g_cover_score);
        return 0;
    }

    int fbfd = fbink_open();
    if (fbfd < 0) {
        fprintf(stderr, "fbink_open failed\n");
        return 1;
    }

    FBInkConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.is_quiet = true;
    cfg.no_viewport = true;
    cfg.fg_color = FG_BLACK;
    cfg.bg_color = BG_WHITE;

    if (fbink_init(fbfd, &cfg) < 0) {
        fprintf(stderr, "fbink_init failed\n");
        fbink_close(fbfd);
        return 1;
    }

    /* Clear screen white first (no refresh), then draw centered dithered cover.
     * For normal portrait book covers within 20% of screen aspect ratio (e.g. 1:1.33..1:1.55
     * on 3:4 Kindles), stretch cleanly to exact screen dimensions (-1, -1) so there are zero
     * wide white sidebars and zero cropped edges; otherwise use strict aspect-fit (-2, -2). */
    FBInkState cst;
    fbink_get_state(&cfg, &cst);
    int cw = 0, ch = 0;
    bool fill_full = false;
    if (cst.view_width > 0 && cst.view_height > 0 && probe_image_dims(chosen, &cw, &ch) && cw > 0 && ch > 0) {
        int64_t lhs = (int64_t)cw * (int64_t)cst.view_height;
        int64_t rhs = (int64_t)ch * (int64_t)cst.view_width;
        /* 0.80 <= (cw/ch)/(vw/vh) <= 1.20  <=>  4*rhs <= 5*lhs  &&  5*lhs <= 6*rhs */
        if (lhs * 5LL >= rhs * 4LL && lhs * 5LL <= rhs * 6LL) {
            fill_full = true;
        }
    }

    FBInkConfig cls_cfg = cfg;
    cls_cfg.no_refresh = true;
    fbink_cls(fbfd, &cls_cfg, NULL, false);

    FBInkConfig icfg = cfg;
    icfg.scaled_width = fill_full ? -1 : -2;
    icfg.scaled_height = fill_full ? -1 : -2;
    icfg.halign = CENTER;
    icfg.valign = CENTER;
    icfg.sw_dithering = true;
    icfg.wfm_mode = WFM_AUTO; /* safe across i.MX & MTK (KT6/PW5/PW6) */
    icfg.is_flashing = true;
    icfg.no_refresh = false;

    int rc = fbink_print_image(fbfd, chosen, 0, 0, &icfg);
    fbink_close(fbfd);
    if (rc != EXIT_SUCCESS) {
        fprintf(stderr, "fbink_print_image failed rc=%d (%s)\n", rc, chosen);
        return 1;
    }
    printf("%s (tier=%s bookid=%s match=%d)\n", chosen, tier, cur_book_id[0] ? cur_book_id : "none", g_cover_score);
    return 0;
}

/* Find the cover the same way `cover` does (standby.png first, then the currently-reading bookId). */
static const char *find_cover_any(const char *root, const char *fallback_root, char *chosen, size_t csz,
                                  char *book_id, size_t bsz) {
    chosen[0] = '\0';
    book_id[0] = '\0';
    if (find_standby_in_root(root, chosen, csz) || find_standby_in_root(fallback_root, chosen, csz)) return "standby";
    if ((find_current_bookid_in_root(root, book_id, bsz) || find_current_bookid_in_root(fallback_root, book_id, bsz)) &&
        find_cover_for_bookid(book_id, root, fallback_root, chosen, csz))
        return "bookid";
    chosen[0] = '\0';
    return "none";
}

/*
 * vdminipanel icon: the Kindle library "live cover" (the VeraDroid entry shows the book being read).
 * Writes a W x H 8-bit grayscale PNG: the cover scaled to fill (centre crop), a thin black frame and, in the
 * lower right corner, a small black tag with a white "continue" triangle, so the entry still reads as VeraDroid.
 * Prints "key=<bookid or picture>:<size>:<mtime> tier=... src=..." on success (the host writes the entry only
 * when the key changed). rc 1 = no cover / cannot decode (the caller keeps the normal icon).
 */
static int cmd_icon(int argc, char **argv) {
    const char *root = NULL, *fallback_root = NULL, *out = NULL;
    int W = 360, H = 480;
    for (int i = 0; i < argc; i++) {
        if (strcmp(argv[i], "--root") == 0 && i + 1 < argc) root = argv[++i];
        else if (strcmp(argv[i], "--fallback-root") == 0 && i + 1 < argc) fallback_root = argv[++i];
        else if (strcmp(argv[i], "--out") == 0 && i + 1 < argc) out = argv[++i];
        else if (strcmp(argv[i], "--size") == 0 && i + 1 < argc) {
            if (sscanf(argv[++i], "%dx%d", &W, &H) != 2) W = 0;
        } else {
            fprintf(stderr, "Usage: vdminipanel icon --out <png> [--root <dir>] [--fallback-root <dir>] [--size WxH]\n");
            return 2;
        }
    }
    if (!out || W < 64 || H < 64 || W > 1200 || H > 1600) {
        fprintf(stderr, "vdminipanel icon: need --out and a size between 64x64 and 1200x1600\n");
        return 2;
    }
    if (!root || !root[0]) root = "/mnt/base-us/system/veradroid-mini";

    char chosen[512], book_id[64];
    const char *tier = find_cover_any(root, fallback_root, chosen, sizeof(chosen), book_id, sizeof(book_id));
    if (!chosen[0]) {
        fprintf(stderr, "no cover (bookid=%s)\n", book_id[0] ? book_id : "none");
        return 1;
    }
    struct stat st;
    if (stat(chosen, &st) != 0 || st.st_size <= 0 || st.st_size > 16 * 1024 * 1024) {
        fprintf(stderr, "cover unreadable: %s\n", chosen);
        return 1;
    }
    int sw = 0, sh = 0, sn = 0;
    unsigned char *src = stbi_load(chosen, &sw, &sh, &sn, 1);
    if (!src || sw < 16 || sh < 16) {
        if (src) stbi_image_free(src);
        fprintf(stderr, "cannot decode %s (only JPEG / PNG / GIF / BMP)\n", chosen);
        return 1;
    }
    unsigned char *dst = malloc((size_t)W * (size_t)H);
    if (!dst) { stbi_image_free(src); return 1; }

    /* Fill: crop the source to the target aspect (centred), then box-average down (or nearest up). */
    int cw = sw, ch = sh, cx = 0, cy = 0;
    if ((int64_t)sw * H > (int64_t)sh * W) { cw = (int)((int64_t)sh * W / H); cx = (sw - cw) / 2; }
    else { ch = (int)((int64_t)sw * H / W); cy = (sh - ch) / 2; }
    if (cw < 1) cw = 1;
    if (ch < 1) ch = 1;
    for (int y = 0; y < H; y++) {
        int y0 = cy + (int)((int64_t)y * ch / H), y1 = cy + (int)((int64_t)(y + 1) * ch / H);
        if (y1 <= y0) y1 = y0 + 1;
        if (y1 > sh) y1 = sh;
        for (int x = 0; x < W; x++) {
            int x0 = cx + (int)((int64_t)x * cw / W), x1 = cx + (int)((int64_t)(x + 1) * cw / W);
            if (x1 <= x0) x1 = x0 + 1;
            if (x1 > sw) x1 = sw;
            uint32_t sum = 0, n = 0;
            for (int yy = y0; yy < y1; yy++) {
                const unsigned char *row = src + (size_t)yy * (size_t)sw;
                for (int xx = x0; xx < x1; xx++) { sum += row[xx]; n++; }
            }
            dst[(size_t)y * W + x] = (unsigned char)(n ? sum / n : 255);
        }
    }
    stbi_image_free(src);

    /* Thin black frame: covers with a white background still have an edge in the library grid. */
    int fr = W / 120 + 1;
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            if (x < fr || y < fr || x >= W - fr || y >= H - fr) dst[(size_t)y * W + x] = 0;

    /* Tag: black square, white ring, white right-pointing triangle ("continue"). */
    int t = W / 6, m = W / 24, tx = W - m - t, ty = H - m - t, ring = t / 14 + 1;
    for (int y = ty - ring; y < ty + t + ring; y++)
        for (int x = tx - ring; x < tx + t + ring; x++) {
            if (x < 0 || y < 0 || x >= W || y >= H) continue;
            bool inside = x >= tx && x < tx + t && y >= ty && y < ty + t;
            dst[(size_t)y * W + x] = inside ? 0 : 255;
        }
    int ax = tx + t * 36 / 100, bx = tx + t * 72 / 100, top = ty + t * 27 / 100, bot = ty + t * 73 / 100, mid = (top + bot) / 2;
    for (int y = top; y <= bot; y++) {
        int half = mid - top;
        int dy = y < mid ? y - top : bot - y;              /* 0 at the tips, half at the middle */
        int xe = ax + (int)((int64_t)(bx - ax) * dy / (half ? half : 1));
        for (int x = ax; x <= xe && x < W; x++) dst[(size_t)y * W + x] = 255;
    }

    char tmp[600];
    int tl = snprintf(tmp, sizeof(tmp), "%s.tmp", out);
    if (tl <= 0 || (size_t)tl >= sizeof(tmp)) { free(dst); return 1; }
    stbi_write_png_compression_level = 9;
    int ok = stbi_write_png(tmp, W, H, 1, dst, W);
    free(dst);
    if (!ok || rename(tmp, out) != 0) {
        unlink(tmp);
        fprintf(stderr, "cannot write %s\n", out);
        return 1;
    }
    printf("key=%s:%lld:%lld tier=%s src=%s\n", book_id[0] ? book_id : "standby", (long long)st.st_size,
           (long long)st.st_mtime, tier, chosen);
    return 0;
}

static void print_usage(void) {
    printf("vdminipanel — Native FBInk status bar, quick panel & WeRead cover screensaver\n"
           "Usage:\n"
           "  vdminipanel statusbar [--height <20..48>] [--invert] [--no-refresh]\n"
           "  vdminipanel panel --touch <evdev> --cmd-fifo <fifo> [--timeout <sec>] [--no-restore] [--rotate 0|90|180|270]\n"
           "  vdminipanel cover [--root <dir>] [--fallback-root <dir>] [--fb | --print-only]\n"
           "  vdminipanel icon --out <png> [--root <dir>] [--fallback-root <dir>] [--size WxH]\n");
}

int main(int argc, char **argv) {
    /* Only the interactive panel polls g_stop (it must release EVIOCGRAB and restore the screen before
     * exiting). statusbar / cover never check it, so swallowing SIGTERM there made the host's
     * `vd_timeout 4 vdminipanel cover` unkillable on slow devices (2026-12-07 audit): keep default
     * SIGTERM/SIGINT for them and only ignore SIGPIPE. */
    if (argc >= 2 && strcmp(argv[1], "panel") == 0) {
        install_signals();
    } else {
        signal(SIGPIPE, SIG_IGN);
    }

    if (argc < 2) {
        print_usage();
        return 2;
    }

    if (strcmp(argv[1], "statusbar") == 0) {
        return cmd_statusbar(argc - 2, argv + 2);
    }
    if (strcmp(argv[1], "panel") == 0) {
        return cmd_panel(argc - 2, argv + 2);
    }
    if (strcmp(argv[1], "cover") == 0) {
        return cmd_cover(argc - 2, argv + 2);
    }
    if (strcmp(argv[1], "icon") == 0) {
        return cmd_icon(argc - 2, argv + 2);
    }
    if (strcmp(argv[1], "-h") == 0 || strcmp(argv[1], "--help") == 0) {
        print_usage();
        return 0;
    }

    fprintf(stderr, "vdminipanel: unknown subcommand '%s'\n", argv[1]);
    print_usage();
    return 2;
}
