/* SPDX-License-Identifier: GPL-3.0-or-later */
/*
 * vdswapin — swap the pages of a few (frozen) processes back in before they are thawed.
 *
 * Re-entering a frozen Android on a low-memory Kindle (VeraDroid Mini, PW5 512 MB): while the Kindle UI ran,
 * most of system_server / surfaceflinger / the reading app went to zram (swappiness 100, page-cluster 0).
 * After the thaw every touched page comes back with its own page fault, one 4 KB page at a time, while
 * system_server's threads wait on each other (PW5 emulator: system_server 3 MB resident / 24 MB in zram
 * before the thaw, 20 MB resident 20 s later; the first dumpsys after the thaw takes 2.5-4.5 s).
 * Here the swapped pages (from /proc/<pid>/pagemap, bit 62) are read once through /proc/<pid>/mem in one
 * tight loop, which brings them back in, before the processes run again.
 *
 * Usage: vdswapin [-m max_mb] [-f floor_mb] [-v] <pid | name> ...
 *   name   matches argv[0] in /proc/<pid>/cmdline (e.g. system_server, surfaceflinger, com.tencent.weread.eink)
 *   -m     stop after this many MB swapped in (default 96)
 *   -f     stop when MemAvailable would drop below this many MB (default 48)
 * Prints one line: "swapin: <pid>/<name> <pages> pages ... total <MB> MB in <ms> ms".
 */
#define _GNU_SOURCE
#define _FILE_OFFSET_BITS 64
#include <ctype.h>
#include <dirent.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define PAGE 4096UL
#define BATCH 512

static long mem_available_kb(void) {
    FILE *fp = fopen("/proc/meminfo", "r");
    char line[256];
    long v = -1, fr = 0, ca = 0;
    if (!fp) return -1;
    while (fgets(line, sizeof line, fp)) {
        if (!strncmp(line, "MemAvailable:", 13)) { v = strtol(line + 13, NULL, 10); break; }
        if (!strncmp(line, "MemFree:", 8)) fr = strtol(line + 8, NULL, 10);
        if (!strncmp(line, "Cached:", 7)) ca = strtol(line + 7, NULL, 10);
    }
    fclose(fp);
    return v >= 0 ? v : fr + ca;
}

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

static int argv0_is(int pid, const char *name) {
    char p[64], buf[256];
    snprintf(p, sizeof p, "/proc/%d/cmdline", pid);
    int fd = open(p, O_RDONLY);
    if (fd < 0) return 0;
    ssize_t n = read(fd, buf, sizeof buf - 1);
    close(fd);
    if (n <= 0) return 0;
    buf[n] = 0;
    const char *base = strrchr(buf, '/');
    return strcmp(buf, name) == 0 || (base && strcmp(base + 1, name) == 0);   /* /system/bin/surfaceflinger */
}

/* first pid whose argv[0] is name, 0 if none */
static int find_pid(const char *name) {
    DIR *d = opendir("/proc");
    struct dirent *e;
    int found = 0;
    if (!d) return 0;
    while ((e = readdir(d))) {
        if (!isdigit((unsigned char)e->d_name[0])) continue;
        int pid = atoi(e->d_name);
        if (argv0_is(pid, name)) { found = pid; break; }
    }
    closedir(d);
    return found;
}

static unsigned long budget_pages, done_pages;
static long floor_kb, avail_kb;

/* returns pages swapped in for this pid */
static unsigned long swapin_pid(int pid) {
    char p[64], line[512];
    static uint64_t pm[BATCH];
    static char page[PAGE];
    unsigned long got = 0;
    snprintf(p, sizeof p, "/proc/%d/maps", pid);
    FILE *maps = fopen(p, "r");
    snprintf(p, sizeof p, "/proc/%d/pagemap", pid);
    int pmfd = open(p, O_RDONLY);
    snprintf(p, sizeof p, "/proc/%d/mem", pid);
    int memfd = open(p, O_RDONLY);
    if (!maps || pmfd < 0 || memfd < 0) goto out;
    while (fgets(line, sizeof line, maps)) {
        unsigned long lo, hi;
        char perm[8] = "";
        if (sscanf(line, "%lx-%lx %7s", &lo, &hi, perm) != 3) continue;
        if (perm[0] != 'r') continue;                      /* PROT_NONE guards / reservations: nothing to read */
        if (strstr(line, "[vectors]")) continue;
        for (unsigned long a = lo; a < hi; a += BATCH * PAGE) {
            unsigned long n = (hi - a) / PAGE;
            if (n > BATCH) n = BATCH;
            ssize_t r = pread(pmfd, pm, n * sizeof pm[0], (off_t)(a / PAGE) * sizeof pm[0]);
            if (r <= 0) break;
            n = r / sizeof pm[0];
            for (unsigned long i = 0; i < n; i++) {
                if (!(pm[i] & (1ULL << 62))) continue;      /* not in swap */
                if (done_pages >= budget_pages) goto out;
                if ((done_pages & 255) == 0) {             /* every 1 MB: keep MemAvailable above the floor */
                    avail_kb = mem_available_kb();
                    if (avail_kb >= 0 && avail_kb < floor_kb) { budget_pages = done_pages; goto out; }
                }
                if (pread(memfd, page, PAGE, (off_t)(a + i * PAGE)) == (ssize_t)PAGE) { got++; done_pages++; }
            }
        }
    }
out:
    if (maps) fclose(maps);
    if (pmfd >= 0) close(pmfd);
    if (memfd >= 0) close(memfd);
    return got;
}

int main(int argc, char **argv) {
    long max_mb = 96, floor_mb = 48;
    int verbose = 0, i;
    for (i = 1; i < argc && argv[i][0] == '-'; i++) {
        if (!strcmp(argv[i], "-m") && i + 1 < argc) max_mb = atol(argv[++i]);
        else if (!strcmp(argv[i], "-f") && i + 1 < argc) floor_mb = atol(argv[++i]);
        else if (!strcmp(argv[i], "-v")) verbose = 1;
        else { fprintf(stderr, "usage: vdswapin [-m max_mb] [-f floor_mb] [-v] <pid|name> ...\n"); return 2; }
    }
    budget_pages = (unsigned long)max_mb * 256;
    floor_kb = floor_mb * 1024;
    double t0 = now_ms();
    char out[1024] = "";
    size_t ol = 0;
    for (; i < argc; i++) {
        int pid = isdigit((unsigned char)argv[i][0]) ? atoi(argv[i]) : find_pid(argv[i]);
        if (pid <= 0) { ol += snprintf(out + ol, sizeof out - ol, " %s:none", argv[i]); continue; }
        double t1 = now_ms();
        unsigned long g = swapin_pid(pid);
        if (ol < sizeof out) ol += snprintf(out + ol, sizeof out - ol, " %d/%s:%lu", pid, argv[i], g);
        if (verbose) fprintf(stderr, "vdswapin: pid %d (%s): %lu pages in %.0f ms\n", pid, argv[i], g, now_ms() - t1);
        if (ol >= sizeof out) ol = sizeof out - 1;
    }
    printf("swapin:%s pages, total %.1f MB in %.0f ms%s\n", out, done_pages / 256.0, now_ms() - t0,
           budget_pages == done_pages && avail_kb >= 0 && avail_kb < floor_kb ? " (stopped at the MemAvailable floor)" : "");
    return 0;
}
