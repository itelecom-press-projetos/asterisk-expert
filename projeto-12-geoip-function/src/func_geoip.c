/*
 * func_geoip.c — Dialplan function GEOIP() para Asterisk 22
 *
 * Uso no dialplan:
 *   ${GEOIP(country,1.2.3.4)}       → "BR"
 *   ${GEOIP(city,1.2.3.4)}          → "São Paulo"
 *   ${GEOIP(asn,1.2.3.4)}           → "AS28573"
 *
 * Build:
 *   make
 *   sudo cp func_geoip.so /usr/lib/asterisk/modules/
 *   asterisk -rx "module load func_geoip.so"
 *
 * Licença: CC BY-NC 4.0
 */

/*** MODULEINFO
    <support_level>extended</support_level>
 ***/

#include "asterisk.h"
#include "asterisk/module.h"
#include "asterisk/pbx.h"
#include "asterisk/logger.h"
#include "asterisk/utils.h"
#include "asterisk/config.h"
#include "asterisk/app.h"
#include "asterisk/cli.h"

#include "func_geoip.h"

#include <string.h>
#include <stdlib.h>
#include <stdatomic.h>
#include <time.h>

#define GEOIP_CONFIG_FILE   "func_geoip.conf"
#define GEOIP_CACHE_TTL_SEC 300

static _Atomic(struct geoip_state *) g_state = NULL;

/* ---------------- helpers ---------------- */

enum geoip_tier geoip_parse_tier(const char *s)
{
    if (!s) return GEOIP_TIER_INVALID;
    if (!strcasecmp(s, "country")) return GEOIP_TIER_COUNTRY;
    if (!strcasecmp(s, "city"))    return GEOIP_TIER_CITY;
    if (!strcasecmp(s, "asn"))     return GEOIP_TIER_ASN;
    return GEOIP_TIER_INVALID;
}

static unsigned int hash_key(const char *ip, enum geoip_tier tier)
{
    /* djb2 — barato e bom o suficiente para cache LRU pequeno */
    unsigned int h = 5381;
    while (*ip) { h = ((h << 5) + h) + (unsigned char)*ip++; }
    return h ^ (unsigned int)tier;
}

static int cache_get(struct geoip_state *st, const char *ip,
                     enum geoip_tier tier, char *out, size_t outlen)
{
    if (st->cache_size == 0) return -1;
    unsigned int slot = hash_key(ip, tier) % st->cache_size;

    pthread_rwlock_rdlock(&st->cache_lock);
    struct geoip_cache_entry *e = &st->cache[slot];
    int hit = 0;
    if (e->tier == tier && strcmp(e->ip, ip) == 0 && e->expires_at > time(NULL)) {
        ast_copy_string(out, e->value, outlen);
        hit = 1;
    }
    pthread_rwlock_unlock(&st->cache_lock);

    if (hit) { __atomic_fetch_add(&st->hits, 1, __ATOMIC_RELAXED); return 0; }
    return -1;
}

static void cache_put(struct geoip_state *st, const char *ip,
                      enum geoip_tier tier, const char *value)
{
    if (st->cache_size == 0) return;
    unsigned int slot = hash_key(ip, tier) % st->cache_size;

    pthread_rwlock_wrlock(&st->cache_lock);
    struct geoip_cache_entry *e = &st->cache[slot];
    ast_copy_string(e->ip, ip, sizeof(e->ip));
    e->tier = tier;
    ast_copy_string(e->value, value, sizeof(e->value));
    e->expires_at = time(NULL) + GEOIP_CACHE_TTL_SEC;
    pthread_rwlock_unlock(&st->cache_lock);
}

/* ---------------- lookup ---------------- */

int geoip_lookup(struct geoip_state *st, enum geoip_tier tier,
                 const char *ip, char *out, size_t outlen)
{
    int gai_err = 0, mmdb_err = 0;
    MMDB_lookup_result_s r = MMDB_lookup_string(st->mmdb, ip, &gai_err, &mmdb_err);

    if (gai_err != 0 || mmdb_err != MMDB_SUCCESS || !r.found_entry) {
        ast_copy_string(out, st->default_country, outlen);
        __atomic_fetch_add(&st->errors, 1, __ATOMIC_RELAXED);
        return -1;
    }

    MMDB_entry_data_s data;
    int status;

    switch (tier) {
    case GEOIP_TIER_COUNTRY:
        status = MMDB_get_value(&r.entry, &data, "country", "iso_code", NULL);
        break;
    case GEOIP_TIER_CITY:
        status = MMDB_get_value(&r.entry, &data, "city", "names", "en", NULL);
        break;
    case GEOIP_TIER_ASN:
        status = MMDB_get_value(&r.entry, &data, "autonomous_system_number", NULL);
        if (status == MMDB_SUCCESS && data.has_data && data.type == MMDB_DATA_TYPE_UINT32) {
            snprintf(out, outlen, "AS%u", data.uint32);
            return 0;
        }
        ast_copy_string(out, "", outlen);
        return -1;
    default:
        ast_copy_string(out, "", outlen);
        return -1;
    }

    if (status != MMDB_SUCCESS || !data.has_data || data.type != MMDB_DATA_TYPE_UTF8_STRING) {
        ast_copy_string(out, st->default_country, outlen);
        return -1;
    }
    size_t n = data.data_size < outlen - 1 ? data.data_size : outlen - 1;
    memcpy(out, data.utf8_string, n);
    out[n] = '\0';
    return 0;
}

/* ---------------- dialplan function ---------------- */

static int geoip_read(struct ast_channel *chan, const char *cmd,
                      char *parse, char *buffer, size_t len)
{
    AST_DECLARE_APP_ARGS(args,
        AST_APP_ARG(tier);
        AST_APP_ARG(ip);
    );

    if (ast_strlen_zero(parse)) {
        ast_log(LOG_WARNING, "GEOIP requer 2 argumentos: GEOIP(tier,IP)\n");
        return -1;
    }
    AST_STANDARD_APP_ARGS(args, parse);
    if (ast_strlen_zero(args.tier) || ast_strlen_zero(args.ip)) {
        ast_log(LOG_WARNING, "GEOIP requer tier e IP não vazios\n");
        return -1;
    }

    enum geoip_tier tier = geoip_parse_tier(args.tier);
    if (tier == GEOIP_TIER_INVALID) {
        ast_log(LOG_WARNING, "GEOIP tier inválido: %s (use country|city|asn)\n",
                args.tier);
        return -1;
    }

    struct geoip_state *st = atomic_load(&g_state);
    if (!st || !st->mmdb) {
        ast_log(LOG_WARNING, "GEOIP: módulo não carregado/sem db\n");
        return -1;
    }

    if (cache_get(st, args.ip, tier, buffer, len) == 0) return 0;
    __atomic_fetch_add(&st->misses, 1, __ATOMIC_RELAXED);

    if (geoip_lookup(st, tier, args.ip, buffer, len) == 0) {
        cache_put(st, args.ip, tier, buffer);
        return 0;
    }
    return -1;
}

static struct ast_custom_function geoip_function = {
    .name = "GEOIP",
    .read = geoip_read,
};

/* ---------------- config / load / unload ---------------- */

static struct geoip_state *state_new_from_config(int reload_flag)
{
    struct ast_config *cfg;
    struct ast_flags flags = { reload_flag ? CONFIG_FLAG_FILEUNCHANGED : 0 };
    cfg = ast_config_load(GEOIP_CONFIG_FILE, flags);
    if (!cfg || cfg == CONFIG_STATUS_FILEINVALID) {
        ast_log(LOG_ERROR, "func_geoip: não foi possível carregar %s\n",
                GEOIP_CONFIG_FILE);
        return NULL;
    }

    struct geoip_state *st = ast_calloc(1, sizeof(*st));
    if (!st) { ast_config_destroy(cfg); return NULL; }

    const char *path = ast_variable_retrieve(cfg, "general", "db_path");
    const char *def  = ast_variable_retrieve(cfg, "general", "default_country");
    const char *csz  = ast_variable_retrieve(cfg, "general", "cache_size");

    ast_copy_string(st->db_path, path ? path : "/var/lib/asterisk/geoip/GeoLite2-City.mmdb",
                    sizeof(st->db_path));
    ast_copy_string(st->default_country, def ? def : "BR",
                    sizeof(st->default_country));
    st->cache_size = csz ? (size_t)atoi(csz) : 1024;
    ast_config_destroy(cfg);

    st->mmdb = ast_calloc(1, sizeof(*st->mmdb));
    int rc = MMDB_open(st->db_path, MMDB_MODE_MMAP, st->mmdb);
    if (rc != MMDB_SUCCESS) {
        ast_log(LOG_ERROR, "func_geoip: MMDB_open(%s) falhou: %s\n",
                st->db_path, MMDB_strerror(rc));
        ast_free(st->mmdb); ast_free(st);
        return NULL;
    }

    if (st->cache_size > 0) {
        st->cache = ast_calloc(st->cache_size, sizeof(*st->cache));
        pthread_rwlock_init(&st->cache_lock, NULL);
    }
    ast_log(LOG_NOTICE, "func_geoip: db=%s cache=%zu default=%s\n",
            st->db_path, st->cache_size, st->default_country);
    return st;
}

static void state_free(struct geoip_state *st)
{
    if (!st) return;
    if (st->mmdb) { MMDB_close(st->mmdb); ast_free(st->mmdb); }
    if (st->cache) { pthread_rwlock_destroy(&st->cache_lock); ast_free(st->cache); }
    ast_free(st);
}

static int load_module(void)
{
    struct geoip_state *st = state_new_from_config(0);
    if (!st) return AST_MODULE_LOAD_DECLINE;
    atomic_store(&g_state, st);
    return ast_custom_function_register(&geoip_function);
}

static int unload_module(void)
{
    int rc = ast_custom_function_unregister(&geoip_function);
    struct geoip_state *st = atomic_load(&g_state);
    atomic_store(&g_state, NULL);
    state_free(st);
    return rc;
}

static int reload_module(void)
{
    /* Abre o novo antes de fechar o antigo — janela zero de indisponibilidade */
    struct geoip_state *new_st = state_new_from_config(1);
    if (!new_st) {
        ast_log(LOG_WARNING, "func_geoip reload falhou; mantendo estado atual\n");
        return 0;
    }
    struct geoip_state *old = atomic_exchange(&g_state, new_st);
    state_free(old);
    ast_log(LOG_NOTICE, "func_geoip: hot reload concluído\n");
    return 0;
}

AST_MODULE_INFO(ASTERISK_GPL_KEY, AST_MODFLAG_LOAD_ORDER, "GeoIP dialplan function",
    .support_level = AST_MODULE_SUPPORT_EXTENDED,
    .load          = load_module,
    .unload        = unload_module,
    .reload        = reload_module,
    .load_pri      = AST_MODPRI_REALTIME_DEPEND,
);
