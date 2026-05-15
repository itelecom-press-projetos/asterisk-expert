/*
 * res_config_redis.c — Engine realtime do Asterisk 22 com backend Redis.
 *
 * Registra um ast_config_engine no core sob o nome "redis". A partir daí
 * extconfig.conf pode rotear famílias como ps_endpoints/ps_auths/ps_aors
 * para este engine, que traduz realtime_load/store/update/destroy em
 * comandos hiredis nativos (HGETALL/HMSET/HSET/DEL).
 *
 * Pool de conexões: 1 redisContext por thread via ast_threadstorage_t.
 * hiredis não é thread-safe; serializar com lock global mataria o ganho
 * de latência. TLS é o padrão idiomático.
 *
 * Mapping: cada linha realtime <family/id> vira um Hash Redis em
 * "<prefix>:<family>:<id>" com fields = colunas.
 *
 * Build: make (out-of-tree, contra /usr/include/asterisk/).
 * Carga: asterisk -rx "module load res_config_redis.so"
 *
 * Licença: CC BY-NC 4.0 — projeto educacional iTelecom Press.
 */

#include "asterisk.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <inttypes.h>
#include <unistd.h>

#include "asterisk/module.h"
#include "asterisk/config.h"
#include "asterisk/logger.h"
#include "asterisk/cli.h"
#include "asterisk/lock.h"
#include "asterisk/utils.h"
#include "asterisk/strings.h"
#include "asterisk/threadstorage.h"

#include <hiredis/hiredis.h>

#include "res_config_redis.h"

/* ───────────────── Estado global ───────────────── */

static struct res_cfg_redis_cfg g_cfg;
AST_MUTEX_DEFINE_STATIC(g_cfg_lock);
static int g_engine_registered;

volatile uint64_t res_cfg_redis_lookups_ok    = 0;
volatile uint64_t res_cfg_redis_lookups_miss  = 0;
volatile uint64_t res_cfg_redis_lookups_err   = 0;
volatile uint64_t res_cfg_redis_writes_ok     = 0;
volatile uint64_t res_cfg_redis_writes_err    = 0;
volatile uint64_t res_cfg_redis_reconnects    = 0;

/* ───────────────── Pool thread-local ─────────────────
 * AST_THREADSTORAGE garante 1 slot por thread + destructor automático
 * no fim de vida da thread. Wrapper sobre pthread_key_create. */

struct redis_ctx_holder {
	redisContext *ctx;
};

static void redis_ctx_holder_destroy(void *data)
{
	struct redis_ctx_holder *h = data;
	if (h && h->ctx) {
		redisFree(h->ctx);
		h->ctx = NULL;
	}
	ast_free(h);
}

AST_THREADSTORAGE_CUSTOM(redis_tls, NULL, redis_ctx_holder_destroy);

/* Backoff exponencial entre reconnect attempts, por thread. */
static __thread int reconnect_backoff_ms = 100;

static redisContext *redis_connect_locked(void)
{
	struct timeval ct = {
		g_cfg.connect_timeout_ms / 1000,
		(g_cfg.connect_timeout_ms % 1000) * 1000
	};
	struct timeval cmdt = {
		g_cfg.command_timeout_ms / 1000,
		(g_cfg.command_timeout_ms % 1000) * 1000
	};

	redisContext *c = redisConnectWithTimeout(g_cfg.host, g_cfg.port, ct);
	if (!c || c->err) {
		ast_log(LOG_WARNING, "res_config_redis: connect %s:%d falhou: %s\n",
				g_cfg.host, g_cfg.port,
				c ? c->errstr : "alloc failure");
		if (c) redisFree(c);
		return NULL;
	}
	redisSetTimeout(c, cmdt);

	if (g_cfg.password[0]) {
		redisReply *r = redisCommand(c, "AUTH %s", g_cfg.password);
		if (!r || c->err || (r->type == REDIS_REPLY_ERROR)) {
			ast_log(LOG_ERROR, "res_config_redis: AUTH falhou\n");
			if (r) freeReplyObject(r);
			redisFree(c);
			return NULL;
		}
		freeReplyObject(r);
	}
	if (g_cfg.db != 0) {
		redisReply *r = redisCommand(c, "SELECT %d", g_cfg.db);
		if (!r || c->err) {
			ast_log(LOG_ERROR, "res_config_redis: SELECT %d falhou\n", g_cfg.db);
			if (r) freeReplyObject(r);
			redisFree(c);
			return NULL;
		}
		freeReplyObject(r);
	}
	return c;
}

/* Retorna context quente da thread. Reconnecta com backoff se necessário. */
static redisContext *redis_get_ctx(void)
{
	struct redis_ctx_holder *h = ast_threadstorage_get(&redis_tls, sizeof(*h));
	if (!h) return NULL;

	if (h->ctx && !h->ctx->err) {
		reconnect_backoff_ms = 100;     /* sucesso → reseta backoff */
		return h->ctx;
	}
	if (h->ctx) {
		redisFree(h->ctx);
		h->ctx = NULL;
		__sync_fetch_and_add(&res_cfg_redis_reconnects, 1);
	}

	ast_mutex_lock(&g_cfg_lock);
	h->ctx = redis_connect_locked();
	ast_mutex_unlock(&g_cfg_lock);

	if (!h->ctx) {
		usleep(reconnect_backoff_ms * 1000);
		if (reconnect_backoff_ms < 5000)
			reconnect_backoff_ms *= 2;  /* 100→200→400→…→5000 cap */
		return NULL;
	}
	return h->ctx;
}

/* ───────────────── Key helpers ─────────────────
 * Convenção: <prefix>:<family>:<id>
 * Ex.: pjsip:endpoints:1001, pjsip:auths:auth1001 */

static void make_key(char *dst, size_t dstlen,
					 const char *family, const char *id)
{
	snprintf(dst, dstlen, "%s:%s:%s", g_cfg.prefix, family, id);
}

/* ───────────────── ast_config_engine ops ───────────────── */

/* realtime_load: SELECT por chave-única.
 * fields são pares (col, val, col, val, …, NULL) — só nos importa o primeiro,
 * que é a "lookup column" (geralmente "id"). */
static struct ast_variable *redis_realtime_load(const char *database,
												const char *table,
												const struct ast_variable *fields)
{
	(void)database;
	if (!fields || !fields->name || !fields->value) return NULL;

	/* família = tabela (ps_endpoints → endpoints; remove prefix opcional) */
	const char *family = table;
	if (!strncmp(family, "ps_", 3)) family += 3;

	redisContext *c = redis_get_ctx();
	if (!c) {
		__sync_fetch_and_add(&res_cfg_redis_lookups_err, 1);
		return NULL;
	}

	char key[256];
	make_key(key, sizeof(key), family, fields->value);

	redisReply *r = redisCommand(c, "HGETALL %s", key);
	if (!r || c->err) {
		ast_log(LOG_WARNING, "res_config_redis: HGETALL %s falhou\n", key);
		if (r) freeReplyObject(r);
		__sync_fetch_and_add(&res_cfg_redis_lookups_err, 1);
		return NULL;
	}
	if (r->type != REDIS_REPLY_ARRAY || r->elements == 0) {
		freeReplyObject(r);
		__sync_fetch_and_add(&res_cfg_redis_lookups_miss, 1);
		return NULL;
	}

	struct ast_variable *head = NULL, *tail = NULL;
	for (size_t i = 0; i + 1 < r->elements; i += 2) {
		const char *col = r->element[i]->str;
		const char *val = r->element[i+1]->str;
		if (!col || !val) continue;
		struct ast_variable *v = ast_variable_new(col, val, "");
		if (!v) continue;
		if (!head) head = v; else tail->next = v;
		tail = v;
	}
	freeReplyObject(r);

	__sync_fetch_and_add(&res_cfg_redis_lookups_ok, 1);
	return head;
}

/* realtime_store: INSERT — cria nova key + HMSET de todos os fields. */
static int redis_realtime_store(const char *database,
								const char *table,
								const struct ast_variable *fields)
{
	(void)database;
	if (!fields) return -1;

	const char *family = table;
	if (!strncmp(family, "ps_", 3)) family += 3;

	/* primeiro field deve ser o "id" */
	const char *id = NULL;
	for (const struct ast_variable *v = fields; v; v = v->next) {
		if (!strcasecmp(v->name, "id")) { id = v->value; break; }
	}
	if (!id) {
		ast_log(LOG_WARNING, "res_config_redis: store sem coluna 'id' em %s\n", table);
		__sync_fetch_and_add(&res_cfg_redis_writes_err, 1);
		return -1;
	}

	redisContext *c = redis_get_ctx();
	if (!c) {
		__sync_fetch_and_add(&res_cfg_redis_writes_err, 1);
		return -1;
	}

	char key[256];
	make_key(key, sizeof(key), family, id);

	/* monta HSET <key> f1 v1 f2 v2 … via argv para escapar valores binários */
	int argc = 2;
	for (const struct ast_variable *v = fields; v; v = v->next) argc += 2;

	const char **argv = ast_calloc(argc, sizeof(char *));
	size_t *argvlen   = ast_calloc(argc, sizeof(size_t));
	if (!argv || !argvlen) {
		ast_free((void *)argv); ast_free(argvlen);
		__sync_fetch_and_add(&res_cfg_redis_writes_err, 1);
		return -1;
	}
	argv[0] = "HSET";    argvlen[0] = 4;
	argv[1] = key;       argvlen[1] = strlen(key);
	int i = 2;
	for (const struct ast_variable *v = fields; v; v = v->next) {
		argv[i]   = v->name;  argvlen[i]   = strlen(v->name);
		argv[i+1] = v->value; argvlen[i+1] = strlen(v->value);
		i += 2;
	}

	redisReply *r = redisCommandArgv(c, argc, argv, argvlen);
	ast_free((void *)argv); ast_free(argvlen);

	if (!r || c->err) {
		if (r) freeReplyObject(r);
		__sync_fetch_and_add(&res_cfg_redis_writes_err, 1);
		return -1;
	}
	freeReplyObject(r);
	__sync_fetch_and_add(&res_cfg_redis_writes_ok, 1);
	return 1;
}

/* realtime_update: HSET pontual em fields específicos.
 * keyfield = nome da coluna-chave (geralmente "id"); entity = valor dela. */
static int redis_realtime_update(const char *database,
								 const char *table,
								 const char *keyfield,
								 const char *entity,
								 const struct ast_variable *fields)
{
	(void)database; (void)keyfield;
	if (!entity || !fields) return -1;

	const char *family = table;
	if (!strncmp(family, "ps_", 3)) family += 3;

	redisContext *c = redis_get_ctx();
	if (!c) {
		__sync_fetch_and_add(&res_cfg_redis_writes_err, 1);
		return -1;
	}

	char key[256];
	make_key(key, sizeof(key), family, entity);

	int updates = 0;
	for (const struct ast_variable *v = fields; v; v = v->next) {
		redisReply *r = redisCommand(c, "HSET %s %s %s", key, v->name, v->value);
		if (!r || c->err) {
			if (r) freeReplyObject(r);
			__sync_fetch_and_add(&res_cfg_redis_writes_err, 1);
			return -1;
		}
		freeReplyObject(r);
		updates++;
	}
	__sync_fetch_and_add(&res_cfg_redis_writes_ok, 1);
	return updates;
}

/* realtime_destroy: DEL da key inteira. */
static int redis_realtime_destroy(const char *database,
								  const char *table,
								  const char *keyfield,
								  const char *entity,
								  const struct ast_variable *fields)
{
	(void)database; (void)keyfield; (void)fields;
	if (!entity) return -1;

	const char *family = table;
	if (!strncmp(family, "ps_", 3)) family += 3;

	redisContext *c = redis_get_ctx();
	if (!c) return -1;

	char key[256];
	make_key(key, sizeof(key), family, entity);

	redisReply *r = redisCommand(c, "DEL %s", key);
	if (!r || c->err) {
		if (r) freeReplyObject(r);
		return -1;
	}
	int removed = (r->type == REDIS_REPLY_INTEGER) ? (int)r->integer : 0;
	freeReplyObject(r);
	return removed;
}

/* Engine descriptor — registrado no core via ast_config_engine_register. */
static struct ast_config_engine redis_engine = {
	.name             = RES_CFG_REDIS_ENGINE_NAME,
	.realtime_func    = redis_realtime_load,
	.store_func       = redis_realtime_store,
	.update_func      = redis_realtime_update,
	.destroy_func     = redis_realtime_destroy,
};

/* ───────────────── Loader de configuração ───────────────── */

static void cfg_set_default(void)
{
	memset(&g_cfg, 0, sizeof(g_cfg));
	ast_copy_string(g_cfg.host,   "127.0.0.1", sizeof(g_cfg.host));
	g_cfg.port = 6379;
	g_cfg.db   = 0;
	ast_copy_string(g_cfg.prefix, RES_CFG_REDIS_DEFAULT_PREFIX, sizeof(g_cfg.prefix));
	g_cfg.connect_timeout_ms = 1500;
	g_cfg.command_timeout_ms = 500;
	g_cfg.pool_size = 16;
}

static int cfg_load(int is_reload)
{
	struct ast_flags flags = { is_reload ? CONFIG_FLAG_FILEUNCHANGED : 0 };
	struct ast_config *cfg = ast_config_load(RES_CFG_REDIS_CONF_FILE, flags);

	if (cfg == CONFIG_STATUS_FILEMISSING || cfg == CONFIG_STATUS_FILEINVALID) {
		ast_log(LOG_ERROR, "res_config_redis: %s ausente ou inválido\n",
				RES_CFG_REDIS_CONF_FILE);
		return -1;
	}
	if (cfg == CONFIG_STATUS_FILEUNCHANGED) return 0;

	cfg_set_default();
	const char *v;
	if ((v = ast_variable_retrieve(cfg, "general", "host")))
		ast_copy_string(g_cfg.host, v, sizeof(g_cfg.host));
	if ((v = ast_variable_retrieve(cfg, "general", "port")))
		g_cfg.port = atoi(v);
	if ((v = ast_variable_retrieve(cfg, "general", "db")))
		g_cfg.db = atoi(v);
	if ((v = ast_variable_retrieve(cfg, "general", "password")))
		ast_copy_string(g_cfg.password, v, sizeof(g_cfg.password));
	if ((v = ast_variable_retrieve(cfg, "general", "prefix")))
		ast_copy_string(g_cfg.prefix, v, sizeof(g_cfg.prefix));
	if ((v = ast_variable_retrieve(cfg, "general", "connect_timeout_ms")))
		g_cfg.connect_timeout_ms = atoi(v);
	if ((v = ast_variable_retrieve(cfg, "general", "command_timeout_ms")))
		g_cfg.command_timeout_ms = atoi(v);
	if ((v = ast_variable_retrieve(cfg, "general", "pool_size")))
		g_cfg.pool_size = atoi(v);

	ast_config_destroy(cfg);
	return 0;
}

/* ───────────────── CLI: redis stats ───────────────── */

static char *cli_redis_stats(struct ast_cli_entry *e, int cmd, struct ast_cli_args *a)
{
	switch (cmd) {
	case CLI_INIT:
		e->command = "redis stats";
		e->usage   = "Usage: redis stats\n"
					 "       Mostra contadores de lookup, write e reconnect.\n";
		return NULL;
	case CLI_GENERATE:
		return NULL;
	}

	ast_cli(a->fd, "res_config_redis — runtime stats\n");
	ast_cli(a->fd, "  host           : %s:%d (db=%d)\n", g_cfg.host, g_cfg.port, g_cfg.db);
	ast_cli(a->fd, "  prefix         : %s\n", g_cfg.prefix);
	ast_cli(a->fd, "  lookups ok     : %" PRIu64 "\n", res_cfg_redis_lookups_ok);
	ast_cli(a->fd, "  lookups miss   : %" PRIu64 "\n", res_cfg_redis_lookups_miss);
	ast_cli(a->fd, "  lookups err    : %" PRIu64 "\n", res_cfg_redis_lookups_err);
	ast_cli(a->fd, "  writes ok      : %" PRIu64 "\n", res_cfg_redis_writes_ok);
	ast_cli(a->fd, "  writes err     : %" PRIu64 "\n", res_cfg_redis_writes_err);
	ast_cli(a->fd, "  reconnects     : %" PRIu64 "\n", res_cfg_redis_reconnects);
	return CLI_SUCCESS;
}

static struct ast_cli_entry cli_entries[] = {
	AST_CLI_DEFINE(cli_redis_stats, "Estatísticas do engine realtime Redis"),
};

/* ───────────────── Module hooks ───────────────── */

static int load_module(void)
{
	cfg_set_default();
	if (cfg_load(0) != 0)
		return AST_MODULE_LOAD_DECLINE;

	if (ast_config_engine_register(&redis_engine)) {
		ast_log(LOG_ERROR, "res_config_redis: ast_config_engine_register falhou\n");
		return AST_MODULE_LOAD_DECLINE;
	}
	g_engine_registered = 1;

	ast_cli_register_multiple(cli_entries, ARRAY_LEN(cli_entries));
	ast_log(LOG_NOTICE, "res_config_redis: engine 'redis' registrada (%s:%d)\n",
			g_cfg.host, g_cfg.port);
	return AST_MODULE_LOAD_SUCCESS;
}

static int reload_module(void)
{
	ast_mutex_lock(&g_cfg_lock);
	int rc = cfg_load(1);
	ast_mutex_unlock(&g_cfg_lock);
	if (rc == 0)
		ast_log(LOG_NOTICE, "res_config_redis: config recarregada\n");
	return rc;
}

static int unload_module(void)
{
	if (g_engine_registered) {
		ast_config_engine_deregister(&redis_engine);
		g_engine_registered = 0;
	}
	ast_cli_unregister_multiple(cli_entries, ARRAY_LEN(cli_entries));
	ast_log(LOG_NOTICE, "res_config_redis: descarregado\n");
	return 0;
}

AST_MODULE_INFO(ASTERISK_GPL_KEY, AST_MODFLAG_LOAD_ORDER, "Redis Realtime Engine",
	.support_level = AST_MODULE_SUPPORT_EXTENDED,
	.load          = load_module,
	.unload        = unload_module,
	.reload        = reload_module,
	.load_pri      = AST_MODPRI_REALTIME_DRIVER,
);
