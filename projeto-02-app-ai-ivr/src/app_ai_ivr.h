/*
 * app_ai_ivr.h — Tipos e constantes da application AIIVR
 *
 * iTelecom Press — Asterisk Expert (cap. 27)
 */

#ifndef APP_AI_IVR_H
#define APP_AI_IVR_H

#include <stdint.h>

/* AudioSocket protocol kinds (compat. com res_audiosocket Asterisk 22) */
#define AS_KIND_HANGUP    0x00
#define AS_KIND_ID        0x01
#define AS_KIND_SLIN      0x10
#define AS_KIND_ERROR     0xFF

/* Frame de header AudioSocket: 1 byte kind + 2 bytes length (big-endian) */
#define AS_HEADER_LEN     3

/* Tamanho do frame slin16 em 20ms: 16000 Hz * 2 bytes * 0.02s = 640 bytes */
#define SLIN16_FRAME_BYTES 640

/* Status retornados via variável AIIVR_STATUS no dialplan */
#define AIIVR_STATUS_OK       "OK"
#define AIIVR_STATUS_ERROR    "ERROR"
#define AIIVR_STATUS_FALLBACK "FALLBACK"
#define AIIVR_STATUS_HANGUP   "HANGUP"

/* Defaults */
#define AIIVR_DEFAULT_TIMEOUT_MS  30000
#define AIIVR_DEFAULT_CONNECT_MS    500
#define AIIVR_DEFAULT_MODEL       "claude-sonnet-4"
#define AIIVR_DEFAULT_VOICE       "xtts-pt-default"
#define AIIVR_CONFIG_FILE         "ai_ivr.conf"

/* Argumentos parseados do dialplan: AIIVR(prompt_id,model,voice,timeout) */
struct ai_ivr_args {
    char *prompt_id;
    char *model;
    char *voice;
    char *timeout_str;
};

/* Estado de uma sessão para correlação com orchestrator log */
struct ai_ivr_session {
    char     uuid[40];     /* AST_UUID_STR_LEN */
    int      sock_fd;
    uint64_t start_ms;
    uint32_t turns;
    uint32_t latency_avg_ms;
};

#endif /* APP_AI_IVR_H */
