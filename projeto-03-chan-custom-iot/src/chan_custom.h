/*
 * chan_custom.h — Channel driver IoT via WebSocket binary frames
 *
 * Asterisk 22 + libwebsockets. Header com tipos compartilhados entre
 * o tech (chan_custom.c), o listener WS e o registrador de endpoints.
 */

#ifndef CHAN_CUSTOM_H
#define CHAN_CUSTOM_H

#include <stdint.h>
#include <pthread.h>
#include <libwebsockets.h>

#include <asterisk.h>
#include <asterisk/channel.h>
#include <asterisk/linkedlists.h>

/* Tamanho fixo de áudio: PCM 16 kHz mono signed-16 LE, 20 ms. */
#define CUSTOM_FRAME_BYTES   320
#define CUSTOM_FRAME_SAMPLES 160
#define CUSTOM_PEER_ID_LEN   64

/* Estados do peer durante o ciclo de vida da conexão WS. */
enum peer_state {
    PEER_PENDING = 0,   /* WS aberto, aguardando register */
    PEER_READY,         /* registrado, pronto pra call */
    PEER_IN_CALL,       /* canal Asterisk alocado */
    PEER_DEAD           /* WS fechado, em GC */
};

/* Representação do dispositivo IoT no driver. Fica numa hash global
 * indexada por id; criada no register, removida no LWS_CALLBACK_CLOSED. */
struct iot_peer {
    char id[CUSTOM_PEER_ID_LEN];
    struct lws *wsi;                  /* conexão libwebsockets */
    enum peer_state state;
    struct ast_channel *chan;         /* NULL se não há call ativa */
    pthread_mutex_t lock;
};

/* Pvt do canal — apontado por ast_channel_tech_pvt. Contém referência
 * ao peer e à wsi para o write callback empurrar áudio rápido. */
struct custom_pvt {
    struct lws *wsi;
    struct iot_peer *peer;
};

/* API interna entre módulos. */
int  ws_listener_start(int port);
void ws_listener_stop(void);

struct iot_peer *endpoints_find(const char *id);
int  endpoints_insert(struct iot_peer *p);
void endpoints_remove(struct iot_peer *p);

void ws_send_text(struct lws *wsi, const char *json);
int  auth_validate(const char *id, const char *secret);

/* Tech callbacks (definidos em chan_custom.c). */
struct ast_channel *custom_requester(const char *type,
    struct ast_format_cap *cap, const struct ast_assigned_ids *ids,
    const struct ast_channel *requestor, const char *data, int *cause);

#endif /* CHAN_CUSTOM_H */
