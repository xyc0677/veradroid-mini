/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * panelcfg.h — 极速面板配置项解析（#490：背光 / 暖光单次点击步进幅度 PANEL_LIGHT_STEP）。
 *
 * 允许值：1 | 2（默认）| 3。缺失或非法值一律回退 2，零破坏兼容老配置。
 * 只依赖标准 C 库，便于在电脑上通过 panelcfg_test.c 单独编译测试。
 */
#ifndef VD_PANELCFG_H
#define VD_PANELCFG_H

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PANEL_LIGHT_STEP_DEFAULT 2
#define PANEL_LIGHT_STEP_MIN     1
#define PANEL_LIGHT_STEP_MAX     3

static inline int pcfg_norm_light_step(int v) {
    if (v >= PANEL_LIGHT_STEP_MIN && v <= PANEL_LIGHT_STEP_MAX) return v;
    return PANEL_LIGHT_STEP_DEFAULT;
}

/* 解析文本为合法步进（1..3）；空串或非法值返回 0（表示未指定）。 */
static inline int pcfg_parse_light_step_str(const char *s) {
    if (!s) return 0;
    while (*s == ' ' || *s == '\t') s++;
    if (*s == '\0' || *s == '\r' || *s == '\n') return 0;
    char *end = NULL;
    long v = strtol(s, &end, 10);
    if (end == s) return 0;
    while (*end == ' ' || *end == '\t' || *end == '\r' || *end == '\n') end++;
    if (*end != '\0') return 0;
    if (v < PANEL_LIGHT_STEP_MIN || v > PANEL_LIGHT_STEP_MAX) return 0;
    return (int)v;
}

/* 从 KEY=VAL 设置文件读取最后一条有效的 PANEL_LIGHT_STEP=...；找不到或非法返回 0。 */
static inline int pcfg_read_light_step_file(const char *path) {
    if (!path || !path[0]) return 0;
    FILE *fp = fopen(path, "r");
    if (!fp) return 0;
    char line[256];
    int found = 0;
    while (fgets(line, sizeof(line), fp) != NULL) {
        if (strncmp(line, "PANEL_LIGHT_STEP=", 17) == 0) {
            int v = pcfg_parse_light_step_str(line + 17);
            if (v > 0) found = v;
        }
    }
    fclose(fp);
    return found;
}

/* 优先级：CLI 参数 > 环境变量 PANEL_LIGHT_STEP > 设置文件列表（按序） > 默认 2 */
static inline int pcfg_resolve_light_step(int cli_step, const char *env_val,
                                          const char *const *paths, int npaths) {
    if (cli_step >= PANEL_LIGHT_STEP_MIN && cli_step <= PANEL_LIGHT_STEP_MAX)
        return cli_step;
    int v = pcfg_parse_light_step_str(env_val);
    if (v > 0) return v;
    if (paths) {
        for (int i = 0; i < npaths; i++) {
            v = pcfg_read_light_step_file(paths[i]);
            if (v > 0) return v;
        }
    }
    return PANEL_LIGHT_STEP_DEFAULT;
}

#endif /* VD_PANELCFG_H */
