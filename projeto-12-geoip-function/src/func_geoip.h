/*
 * func_geoip.h — Função custom de dialplan GEOIP()
 *
 * Parte do projeto 12 do livro "Asterisk 22 Especialista" (iTelecom Press).
 * Licença: CC BY-NC 4.0
 */

#ifndef FUNC_GEOIP_H
#define FUNC_GEOIP_H

#include <maxminddb.h>
#include <pthread.h>
#include <stdint.h>

/* Tiers suportados — alinhado com argumentos do dialplan ${GEOIP(<tier>,IP)} */
enum geoip_tier {
    GEOIP_TIER_COUNTRY = 0,
    GEOIP_TIER_CITY,
    GEOIP_TIER_ASN,
    GEOIP_TIER_INVALID
};

/* Entrada de cache LRU — fixed-size hash com TTL */
struct geoip_cache_entry {
    char ip[46];                /* INET6_ADDRSTRLEN */
    enum geoip_tier tier;
    char value[128];
    time_t expires_at;
};

struct geoip_state {
    MMDB_s *mmdb;               /* handle MaxMind; trocado atomicamente em reload */
    char db_path[512];
    char default_country[8];
    size_t cache_size;
    struct geoip_cache_entry *cache;
    pthread_rwlock_t cache_lock;
    uint64_t hits;
    uint64_t misses;
    uint64_t errors;
};

/* Conversão tier string → enum */
enum geoip_tier geoip_parse_tier(const char *s);

/* Lookup nativo (sem cache). Devolve 0 em sucesso, -1 em erro.
 * `out` deve ter pelo menos 128 bytes. */
int geoip_lookup(struct geoip_state *st, enum geoip_tier tier,
                 const char *ip, char *out, size_t outlen);

#endif /* FUNC_GEOIP_H */
