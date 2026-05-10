/*
 * cdr_kafka.c — Backend de CDR para Asterisk 22 que publica em Kafka.
 *
 * Registra um backend via ast_cdr_register(). A cada chamada finalizada,
 * o core do Asterisk invoca cdr_kafka_log(), que serializa o struct
 * ast_cdr em JSON (cJSON) e enfileira no producer da librdkafka.
 *
 * O envio é totalmente assíncrono — rd_kafka_produce() retorna em
 * microssegundos. A entrega real é confirmada via dr_msg_cb().
 *
 * Build: make (out-of-tree, contra /usr/include/asterisk/).
 * Carga: asterisk -rx "module load cdr_kafka.so"
 *
 * Licença: CC BY-NC 4.0 — projeto educacional iTelecom Press.
 */

#include "asterisk.h"

#include <stdint.h>
#include <string.h>
#include <inttypes.h>

#include "asterisk/module.h"
#include "asterisk/cdr.h"
#include "asterisk/config.h"
#include "asterisk/logger.h"
#include "asterisk/cli.h"
#include "asterisk/utils.h"
#include "asterisk/strings.h"
#include "asterisk/lock.h"

#include <cjson/cJSON.h>
#include <librdkafka/rdkafka.h>

#include "cdr_kafka.h"

/* ───────────────── Estado global ───────────────── */

static struct cdr_kafka_cfg g_cfg;
static rd_kafka_t          *g_producer;
static rd_kafka_topic_t    *g_topic;
static int                  g_registered;
AST_MUTEX_DEFINE_STATIC(g_lock);

volatile uint64_t cdr_kafka_msg_ok  = 0;
volatile uint64_t cdr_kafka_msg_err = 0;

/* ───────────────── Delivery callback ─────────────────
 * Chamada pela thread interna da librdkafka quando o broker confirma
 * (ou rejeita) cada mensagem. Atualiza contadores atômicos. */
static void dr_msg_cb(rd_kafka_t *rk, const rd_kafka_message_t *msg, void *opaque)
{
	(void)rk; (void)opaque;
	if (msg->err) {
		__sync_fetch_and_add(&cdr_kafka_msg_err, 1);
		ast_log(LOG_WARNING, "cdr_kafka: delivery falhou key=%.*s err=%s\n",
				(int)msg->key_len, (const char *)msg->key,
				rd_kafka_err2str(msg->err));
	} else {
		__sync_fetch_and_add(&cdr_kafka_msg_ok, 1);
	}
}

/* ───────────────── Inicialização do producer ─────────────────
 * Cria handle global + topic. Chamado em load_module e em reload
 * quando o broker mudou. */
static int kafka_producer_init(void)
{
	char errstr[512];
	rd_kafka_conf_t *conf = rd_kafka_conf_new();

	rd_kafka_conf_set(conf, "bootstrap.servers", g_cfg.brokers, errstr, sizeof(errstr));
	rd_kafka_conf_set(conf, "queue.buffering.max.ms", g_cfg.batch_ms, errstr, sizeof(errstr));
	rd_kafka_conf_set(conf, "compression.codec", g_cfg.compression, errstr, sizeof(errstr));
	rd_kafka_conf_set(conf, "acks", g_cfg.acks, errstr, sizeof(errstr));
	rd_kafka_conf_set(conf, "message.send.max.retries", "5", errstr, sizeof(errstr));
	rd_kafka_conf_set(conf, "retry.backoff.ms", "200", errstr, sizeof(errstr));
	rd_kafka_conf_set_dr_msg_cb(conf, dr_msg_cb);

	g_producer = rd_kafka_new(RD_KAFKA_PRODUCER, conf, errstr, sizeof(errstr));
	if (!g_producer) {
		ast_log(LOG_ERROR, "cdr_kafka: rd_kafka_new falhou: %s\n", errstr);
		return -1;
	}

	g_topic = rd_kafka_topic_new(g_producer, g_cfg.topic, NULL);
	if (!g_topic) {
		ast_log(LOG_ERROR, "cdr_kafka: rd_kafka_topic_new falhou para '%s'\n", g_cfg.topic);
		rd_kafka_destroy(g_producer);
		g_producer = NULL;
		return -1;
	}

	ast_log(LOG_NOTICE, "cdr_kafka: producer pronto brokers=%s topic=%s\n",
			g_cfg.brokers, g_cfg.topic);
	return 0;
}

static void kafka_producer_shutdown(void)
{
	if (!g_producer) return;

	/* drena msgs em voo (até 5s) — sem isso, perde os últimos CDRs */
	rd_kafka_flush(g_producer, 5000);

	if (g_topic) {
		rd_kafka_topic_destroy(g_topic);
		g_topic = NULL;
	}
	rd_kafka_destroy(g_producer);
	g_producer = NULL;
}

/* ───────────────── Callback principal — CDR -> JSON -> Kafka ─────────────────
 * Invocado pelo core para CADA chamada finalizada. Deve retornar rápido —
 * NUNCA fazer I/O síncrono aqui. */
static int cdr_kafka_log(struct ast_cdr *cdr)
{
	if (!g_cfg.enabled || !g_producer || !g_topic) return 0;
	if (!cdr) return -1;

	cJSON *root = cJSON_CreateObject();
	if (!root) return -1;

	cJSON_AddStringToObject(root, "uniqueid",    cdr->uniqueid);
	cJSON_AddStringToObject(root, "linkedid",    cdr->linkedid);
	cJSON_AddStringToObject(root, "src",         cdr->src);
	cJSON_AddStringToObject(root, "dst",         cdr->dst);
	cJSON_AddStringToObject(root, "dcontext",    cdr->dcontext);
	cJSON_AddStringToObject(root, "channel",     cdr->channel);
	cJSON_AddStringToObject(root, "dstchannel",  cdr->dstchannel);
	cJSON_AddStringToObject(root, "lastapp",     cdr->lastapp);
	cJSON_AddStringToObject(root, "lastdata",    cdr->lastdata);
	cJSON_AddStringToObject(root, "disposition", ast_cdr_disp2str(cdr->disposition));
	cJSON_AddStringToObject(root, "accountcode", cdr->accountcode);
	cJSON_AddStringToObject(root, "userfield",   cdr->userfield);
	cJSON_AddNumberToObject(root, "duration",    cdr->duration);
	cJSON_AddNumberToObject(root, "billsec",     cdr->billsec);
	cJSON_AddNumberToObject(root, "amaflags",    cdr->amaflags);
	cJSON_AddNumberToObject(root, "start",       (double)cdr->start.tv_sec);
	cJSON_AddNumberToObject(root, "answer",      (double)cdr->answer.tv_sec);
	cJSON_AddNumberToObject(root, "end",         (double)cdr->end.tv_sec);

	char *payload = cJSON_PrintUnformatted(root);
	cJSON_Delete(root);
	if (!payload) return -1;

	size_t payload_len = strlen(payload);
	size_t key_len = strlen(cdr->uniqueid);

	/* envio assíncrono: librdkafka enfileira e retorna em ~µs.
	 * MSG_F_FREE transfere ownership do payload — librdkafka chama
	 * free() após entrega. NUNCA libere manualmente em sucesso. */
	int rc = rd_kafka_produce(g_topic,
							  RD_KAFKA_PARTITION_UA,
							  RD_KAFKA_MSG_F_FREE,
							  payload, payload_len,
							  cdr->uniqueid, key_len,
							  NULL);

	if (rc == -1) {
		ast_log(LOG_WARNING, "cdr_kafka: produce falhou key=%s err=%s\n",
				cdr->uniqueid, rd_kafka_err2str(rd_kafka_last_error()));
		free(payload);  /* MSG_F_FREE não foi acionado */
		__sync_fetch_and_add(&cdr_kafka_msg_err, 1);
		return -1;
	}

	/* drena delivery callbacks pendentes; timeout=0 = não bloqueia */
	rd_kafka_poll(g_producer, 0);
	return 0;
}

/* ───────────────── Loader de configuração ───────────────── */

static void cfg_set_default(void)
{
	memset(&g_cfg, 0, sizeof(g_cfg));
	g_cfg.enabled = 1;
	ast_copy_string(g_cfg.topic,       CDR_KAFKA_DEFAULT_TOPIC, sizeof(g_cfg.topic));
	ast_copy_string(g_cfg.batch_ms,    "100",     sizeof(g_cfg.batch_ms));
	ast_copy_string(g_cfg.compression, "snappy",  sizeof(g_cfg.compression));
	ast_copy_string(g_cfg.acks,        "1",       sizeof(g_cfg.acks));
}

static int cfg_load(int is_reload)
{
	struct ast_flags flags = { is_reload ? CONFIG_FLAG_FILEUNCHANGED : 0 };
	struct ast_config *cfg = ast_config_load(CDR_KAFKA_CONF_FILE, flags);

	if (cfg == CONFIG_STATUS_FILEMISSING || cfg == CONFIG_STATUS_FILEINVALID) {
		ast_log(LOG_ERROR, "cdr_kafka: %s ausente ou inválido\n", CDR_KAFKA_CONF_FILE);
		return -1;
	}
	if (cfg == CONFIG_STATUS_FILEUNCHANGED) return 0;

	cfg_set_default();

	const char *v;
	if ((v = ast_variable_retrieve(cfg, "general", "enabled")))
		g_cfg.enabled = ast_true(v);
	if ((v = ast_variable_retrieve(cfg, "general", "brokers")))
		ast_copy_string(g_cfg.brokers, v, sizeof(g_cfg.brokers));
	if ((v = ast_variable_retrieve(cfg, "general", "topic")))
		ast_copy_string(g_cfg.topic, v, sizeof(g_cfg.topic));
	if ((v = ast_variable_retrieve(cfg, "general", "batch_ms")))
		ast_copy_string(g_cfg.batch_ms, v, sizeof(g_cfg.batch_ms));
	if ((v = ast_variable_retrieve(cfg, "general", "compression")))
		ast_copy_string(g_cfg.compression, v, sizeof(g_cfg.compression));
	if ((v = ast_variable_retrieve(cfg, "general", "acks")))
		ast_copy_string(g_cfg.acks, v, sizeof(g_cfg.acks));

	ast_config_destroy(cfg);

	if (!g_cfg.brokers[0]) {
		ast_log(LOG_ERROR, "cdr_kafka: 'brokers' obrigatório em [general]\n");
		return -1;
	}
	return 0;
}

/* ───────────────── CLI: cdr kafka stats ───────────────── */

static char *cli_kafka_stats(struct ast_cli_entry *e, int cmd, struct ast_cli_args *a)
{
	switch (cmd) {
	case CLI_INIT:
		e->command = "cdr kafka stats";
		e->usage   = "Usage: cdr kafka stats\n"
					 "       Mostra mensagens entregues, erros e fila do producer.\n";
		return NULL;
	case CLI_GENERATE:
		return NULL;
	}

	ast_cli(a->fd, "cdr_kafka — runtime stats\n");
	ast_cli(a->fd, "  brokers     : %s\n", g_cfg.brokers);
	ast_cli(a->fd, "  topic       : %s\n", g_cfg.topic);
	ast_cli(a->fd, "  enabled     : %s\n", g_cfg.enabled ? "yes" : "no");
	ast_cli(a->fd, "  delivered   : %" PRIu64 "\n", cdr_kafka_msg_ok);
	ast_cli(a->fd, "  errors      : %" PRIu64 "\n", cdr_kafka_msg_err);
	ast_cli(a->fd, "  outq_len    : %d\n", g_producer ? rd_kafka_outq_len(g_producer) : -1);
	return CLI_SUCCESS;
}

static struct ast_cli_entry cli_entries[] = {
	AST_CLI_DEFINE(cli_kafka_stats, "Estatísticas do backend Kafka de CDR"),
};

/* ───────────────── Module hooks ───────────────── */

static int load_module(void)
{
	cfg_set_default();
	if (cfg_load(0) != 0)
		return AST_MODULE_LOAD_DECLINE;

	if (!g_cfg.enabled) {
		ast_log(LOG_NOTICE, "cdr_kafka: desabilitado em config\n");
		return AST_MODULE_LOAD_SUCCESS;
	}

	if (kafka_producer_init() != 0)
		return AST_MODULE_LOAD_DECLINE;

	if (ast_cdr_register(CDR_KAFKA_MOD_NAME, "Kafka CDR backend", cdr_kafka_log)) {
		ast_log(LOG_ERROR, "cdr_kafka: ast_cdr_register falhou\n");
		kafka_producer_shutdown();
		return AST_MODULE_LOAD_DECLINE;
	}
	g_registered = 1;

	ast_cli_register_multiple(cli_entries, ARRAY_LEN(cli_entries));
	ast_log(LOG_NOTICE, "cdr_kafka: registrado, publicando em '%s'\n", g_cfg.topic);
	return AST_MODULE_LOAD_SUCCESS;
}

static int reload_module(void)
{
	ast_mutex_lock(&g_lock);
	char old_brokers[sizeof(g_cfg.brokers)];
	ast_copy_string(old_brokers, g_cfg.brokers, sizeof(old_brokers));

	if (cfg_load(1) != 0) {
		ast_mutex_unlock(&g_lock);
		return -1;
	}

	if (strcmp(old_brokers, g_cfg.brokers) != 0) {
		ast_log(LOG_NOTICE, "cdr_kafka: brokers mudaram, recriando producer\n");
		kafka_producer_shutdown();
		kafka_producer_init();
	}
	ast_mutex_unlock(&g_lock);
	return 0;
}

static int unload_module(void)
{
	if (g_registered) {
		ast_cdr_unregister(CDR_KAFKA_MOD_NAME);
		g_registered = 0;
	}
	ast_cli_unregister_multiple(cli_entries, ARRAY_LEN(cli_entries));
	kafka_producer_shutdown();
	ast_log(LOG_NOTICE, "cdr_kafka: descarregado\n");
	return 0;
}

AST_MODULE_INFO(ASTERISK_GPL_KEY, AST_MODFLAG_LOAD_ORDER, "Kafka CDR Backend",
	.support_level = AST_MODULE_SUPPORT_EXTENDED,
	.load          = load_module,
	.unload        = unload_module,
	.reload        = reload_module,
	.load_pri      = AST_MODPRI_CDR_DRIVER,
);
