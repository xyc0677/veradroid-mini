/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "panelcfg.h"
#include <assert.h>
#include <unistd.h>

static void write_file(const char *p, const char *body) {
    FILE *fp = fopen(p, "w");
    assert(fp != NULL);
    fputs(body, fp);
    fclose(fp);
}

int main(void) {
    /* 1. 基本范围校验与默认值 */
    assert(pcfg_norm_light_step(1) == 1);
    assert(pcfg_norm_light_step(2) == 2);
    assert(pcfg_norm_light_step(3) == 3);
    assert(pcfg_norm_light_step(0) == 2);
    assert(pcfg_norm_light_step(4) == 2);
    assert(pcfg_norm_light_step(-1) == 2);

    /* 2. 字符串解析 */
    assert(pcfg_parse_light_step_str("1") == 1);
    assert(pcfg_parse_light_step_str(" 3\n") == 3);
    assert(pcfg_parse_light_step_str("2\r\n") == 2);
    assert(pcfg_parse_light_step_str("") == 0);
    assert(pcfg_parse_light_step_str("0") == 0);
    assert(pcfg_parse_light_step_str("5") == 0);
    assert(pcfg_parse_light_step_str("2x") == 0);
    assert(pcfg_parse_light_step_str(NULL) == 0);

    /* 3. 设置文件读写与老配置兼容 */
    char p1[] = "/tmp/vd_pcfg_1_XXXXXX";
    char p2[] = "/tmp/vd_pcfg_2_XXXXXX";
    int fd1 = mkstemp(p1); assert(fd1 >= 0); close(fd1);
    int fd2 = mkstemp(p2); assert(fd2 >= 0); close(fd2);

    /* 老配置不含 PANEL_LIGHT_STEP -> 回退默认 2 */
    write_file(p1, "KFB_CONTRAST=1.3\nNATIVE_PANEL=1\n");
    assert(pcfg_read_light_step_file(p1) == 0);
    const char *paths[2] = { p1, p2 };
    assert(pcfg_resolve_light_step(0, NULL, paths, 1) == 2);

    /* p2 有合法值 1，p1 没有 -> 读到 1 */
    write_file(p2, "PANEL_LIGHT_STEP=1\n");
    assert(pcfg_resolve_light_step(0, NULL, paths, 2) == 1);

    /* 多条记录以最后一条合法值为准；非法值不影响前面合法值 */
    write_file(p1, "PANEL_LIGHT_STEP=3\nOTHER=1\nPANEL_LIGHT_STEP=99\n");
    assert(pcfg_read_light_step_file(p1) == 3);
    assert(pcfg_resolve_light_step(0, NULL, paths, 2) == 3);

    /* 优先级：CLI > ENV > FILE > DEFAULT */
    assert(pcfg_resolve_light_step(0, "1", paths, 2) == 1);
    assert(pcfg_resolve_light_step(2, "1", paths, 2) == 2);
    assert(pcfg_resolve_light_step(0, "invalid", paths, 2) == 3);

    unlink(p1);
    unlink(p2);
    printf("panelcfg_test: all ok\n");
    return 0;
}
