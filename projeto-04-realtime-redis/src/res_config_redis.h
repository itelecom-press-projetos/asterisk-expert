/*
 * res_config_redis.h — declarações públicas do engine realtime Redis.
 *
 * Parte do projeto-04 do livro Asterisk 22 — Especialista (iTelecom Press).
 * Licença: CC BY-NC 4.0
 */
#ifndef RES_CONFIG_REDIS_H
#define RES_CONFIG_REDIS_H

#include <stdint.h>
#include <hiredis/hiredis.h>

#define RES_CFG_REDIS_MOD_NAME    "res_config_redis"
#define RES_CFG_REDIS_CONF_FILE   "res_config_redis.conf"
#define RES_CFG_REDIS_ENGINE_NAME "redis"

/* Prefixo default das keys. Convenção: <prefix>:<family>:<id>.
 * Ex.: pjsip:endpoints:1001, pjsip:auths:auth1001 */
#define RES_CFG_REDIS_DEFAULT_PREFIX "pjsip"

/* Configuração efetiva do módulo (lida do .conf). */
struct res_cfg_redis_cfg {
	char  host[128];
	int   port;
	int   db;
	char  password[128];     /* vazio = sem AUTH */
	char  prefix[64];        /* default: "pjsip"  */
	int   connect_timeout_ms;
	int   command_timeout_ms;
	int   pool_size;         /* dica; pool é por thread, não cap rígido */
};

/* Métricas globais expostas via "redis stats". */
extern volatile uint64_t res_cfg_redis_lookups_ok;
extern volatile uint64_t res_cfg_redis_lookups_miss;
extern volatile uint64_t res_cfg_redis_lookups_err;
extern volatile uint64_t res_cfg_redis_writes_ok;
extern volatile uint64_t res_cfg_redis_writes_err;
extern volatile uint64_t res_cfg_redis_reconnects;

#endif /* RES_CONFIG_REDIS_H */
