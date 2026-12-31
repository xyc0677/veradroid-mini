/* zbench <pages-file> [rounds]: ratio and time of the zram compressors, page by page, on dumped swap pages. GPL-2.0.
 * Every variant is the kernel's own source built with the kernel's compiler and flags (build-zbench.sh). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
typedef int (*cf)(const unsigned char *, size_t, unsigned char *, size_t *, void *);
typedef int (*df)(const unsigned char *, size_t, unsigned char *, size_t *);
#define V(n) int n##_c(const unsigned char *, size_t, unsigned char *, size_t *, void *); \
	int n##_d(const unsigned char *, size_t, unsigned char *, size_t *);
#include "variants.h"
#undef V
#define V(n) { #n, n##_c, n##_d },
static const struct { const char *name; cf c; df d; } v[] = {
#include "variants.h"
};
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }
int main(int ac, char **av)
{
	FILE *f = fopen(av[1], "rb");
	int rounds = ac > 2 ? atoi(av[2]) : 3, i, n = 0, k, r;
	static unsigned char wrk[65536], out[4096], tmp[8192];
	unsigned char *in, *z;
	size_t *l, m = 16384;
	if (!f) return 1;
	in = malloc(m * 4096); z = malloc(m * 8192); l = malloc(m * sizeof *l);
	while (n < (int)m && fread(in + n * 4096, 4096, 1, f) == 1) {	/* zram stores same-zero pages without compressing */
		for (i = 0; i < 4096 && !in[n * 4096 + i]; i++) ;
		if (i < 4096) n++;
	}
	printf("%d non-zero pages, best of %d rounds\n", n, rounds);
	for (k = 0; k < (int)(sizeof v / sizeof v[0]); k++) {
		double ct = 1e9, dt = 1e9, t;
		unsigned long long sum = 0;
		int raw = 0, bad = 0;
		for (r = 0; r < rounds; r++) {
			t = now();
			for (i = 0; i < n; i++) { l[i] = 8192; if (v[k].c(in + i * 4096, 4096, z + i * 8192, &l[i], wrk)) bad++; }
			t = now() - t; if (t < ct) ct = t;
			t = now();
			for (i = 0; i < n; i++) { size_t o = 4096; if (v[k].d(z + i * 8192, l[i], out, &o) || o != 4096) bad++; }
			t = now() - t; if (t < dt) dt = t;
		}
		for (i = 0; i < n; i++) {
			size_t o = 4096;
			memset(out, 0x5a, sizeof out);
			/* exactly sized, unaligned source: catches reads that depend on what follows the object */
			memset(tmp, 0xff, sizeof tmp); memcpy(tmp + (i & 3), z + i * 8192, l[i]);
			v[k].d(tmp + (i & 3), l[i], out, &o);
			if (o != 4096 || memcmp(out, in + i * 4096, 4096)) bad++;
			if (l[i] > 3072) { raw++; sum += 4096; } else sum += l[i];	/* max_zpage_size = 3/4 page */
		}
		printf("%-10s ratio %.3f (%.1f%%) raw %d  compress %.2f us/page  decompress %.2f us/page  %s\n", v[k].name,
			(double)n * 4096 / sum, 100.0 * sum / n / 4096, raw, ct / n * 1e6, dt / n * 1e6, bad ? "BAD" : "ok");
	}
	return 0;
}
