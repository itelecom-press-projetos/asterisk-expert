/*
 * bench.c — Benchmark standalone do core de lookup do func_geoip
 *
 * Faz N lookups contra o .mmdb e reporta:
 *   - throughput (lookups/s)
 *   - latência média
 *   - p50, p95, p99, p99.9
 *
 * Build:
 *   make bench
 *
 * Uso:
 *   ./benchmarks/bench data/GeoLite2-City.mmdb 100000
 *   ./benchmarks/bench data/GeoLite2-City.mmdb 100000 --threads 4
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
#include <maxminddb.h>

#define DEFAULT_N 10000
#define MAX_THREADS 16

/* Pool de IPs sintéticos — varredura simples para forçar working set */
static const char *test_ips[] = {
    "200.221.2.45", "8.8.8.8", "1.1.1.1", "189.6.1.1",
    "208.67.222.222", "200.219.255.30", "177.54.144.10",
    "186.222.7.1", "190.2.180.20", "199.85.126.10",
    "151.101.1.69", "52.84.150.39", "13.107.21.200",
    "162.159.36.1", "23.235.32.5", "104.16.132.229"
};
static const size_t NIPS = sizeof(test_ips) / sizeof(test_ips[0]);

static long timespec_ns(struct timespec *a, struct timespec *b)
{
    return (b->tv_sec - a->tv_sec) * 1000000000L + (b->tv_nsec - a->tv_nsec);
}

static int cmp_long(const void *a, const void *b)
{
    long la = *(const long *)a, lb = *(const long *)b;
    return (la > lb) - (la < lb);
}

struct worker_ctx {
    MMDB_s *mmdb;
    long n;
    long *latencies;
};

static void *worker(void *arg)
{
    struct worker_ctx *ctx = arg;
    struct timespec t0, t1;
    int gai_err, mmdb_err;

    for (long i = 0; i < ctx->n; i++) {
        const char *ip = test_ips[i % NIPS];
        clock_gettime(CLOCK_MONOTONIC, &t0);
        MMDB_lookup_result_s r = MMDB_lookup_string(ctx->mmdb, ip, &gai_err, &mmdb_err);
        if (r.found_entry) {
            MMDB_entry_data_s data;
            MMDB_get_value(&r.entry, &data, "country", "iso_code", NULL);
        }
        clock_gettime(CLOCK_MONOTONIC, &t1);
        ctx->latencies[i] = timespec_ns(&t0, &t1);
    }
    return NULL;
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "Uso: %s <path.mmdb> [N] [--threads K]\n", argv[0]);
        return 1;
    }
    const char *db_path = argv[1];
    long N = argc > 2 ? atol(argv[2]) : DEFAULT_N;
    int threads = 1;
    for (int i = 3; i < argc - 1; i++)
        if (!strcmp(argv[i], "--threads")) threads = atoi(argv[i+1]);
    if (threads < 1) threads = 1;
    if (threads > MAX_THREADS) threads = MAX_THREADS;

    MMDB_s mmdb;
    int rc = MMDB_open(db_path, MMDB_MODE_MMAP, &mmdb);
    if (rc != MMDB_SUCCESS) {
        fprintf(stderr, "MMDB_open(%s) falhou: %s\n", db_path, MMDB_strerror(rc));
        return 2;
    }
    printf("DB: %s  threads=%d  N=%ld (por thread)\n", db_path, threads, N);

    long total = N * threads;
    long *all = calloc(total, sizeof(long));
    pthread_t tids[MAX_THREADS];
    struct worker_ctx ctxs[MAX_THREADS];

    struct timespec ts_start, ts_end;
    clock_gettime(CLOCK_MONOTONIC, &ts_start);

    for (int t = 0; t < threads; t++) {
        ctxs[t].mmdb = &mmdb;
        ctxs[t].n    = N;
        ctxs[t].latencies = all + (t * N);
        pthread_create(&tids[t], NULL, worker, &ctxs[t]);
    }
    for (int t = 0; t < threads; t++) pthread_join(tids[t], NULL);
    clock_gettime(CLOCK_MONOTONIC, &ts_end);

    long elapsed = timespec_ns(&ts_start, &ts_end);
    double secs = elapsed / 1e9;
    qsort(all, total, sizeof(long), cmp_long);

    long sum = 0;
    for (long i = 0; i < total; i++) sum += all[i];

    printf("\n=== Resultados ===\n");
    printf("Total lookups   : %ld\n", total);
    printf("Tempo total     : %.3f s\n", secs);
    printf("Throughput      : %.0f lookups/s\n", total / secs);
    printf("Latência média  : %ld ns (%.2f µs)\n", sum / total, (sum / total) / 1000.0);
    printf("Latência p50    : %ld ns (%.2f µs)\n", all[total / 2], all[total / 2] / 1000.0);
    printf("Latência p95    : %ld ns (%.2f µs)\n", all[total * 95 / 100], all[total * 95 / 100] / 1000.0);
    printf("Latência p99    : %ld ns (%.2f µs)\n", all[total * 99 / 100], all[total * 99 / 100] / 1000.0);
    printf("Latência p99.9  : %ld ns (%.2f µs)\n", all[total * 999 / 1000], all[total * 999 / 1000] / 1000.0);

    free(all);
    MMDB_close(&mmdb);
    return 0;
}
