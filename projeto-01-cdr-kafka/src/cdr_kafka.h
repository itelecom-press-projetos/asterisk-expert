/*
 * cdr_kafka.h — declarações públicas do backend Kafka de CDR.
 *
 * Parte do projeto-01 do livro Asterisk 22 — Especialista (iTelecom Press).
 * Licença: CC BY-NC 4.0
 */
#ifndef CDR_KAFKA_H
#define CDR_KAFKA_H

#include <stdint.h>
#include <librdkafka/rdkafka.h>

#define CDR_KAFKA_MOD_NAME      "cdr_kafka"
#define CDR_KAFKA_CONF_FILE     "cdr_kafka.conf"
#define CDR_KAFKA_DEFAULT_TOPIC "asterisk.cdrs"

/* Configuração efetiva do módulo (lida do .conf). */
struct cdr_kafka_cfg {
	int   enabled;
	char  brokers[512];
	char  topic[128];
	char  batch_ms[16];
	char  compression[16];
	char  acks[8];
};

/* Métricas globais expostas via "cdr kafka stats". */
extern volatile uint64_t cdr_kafka_msg_ok;
extern volatile uint64_t cdr_kafka_msg_err;

#endif /* CDR_KAFKA_H */
