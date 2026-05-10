/*
 * chan_custom.c — Channel driver IoT via WebSocket
 *
 * Asterisk 22 module. Registra a tech "Custom" e expõe um listener
 * libwebsockets. Endpoints IoT abrem WSS em :8089/iot, autenticam via
 * JSON, e ganham presença dinâmica — Dial(Custom/<id>) funciona como
 * em qualquer ramal SIP. Áudio trafega como binary frames slin16.
 *
 * Threading model:
 *   - libwebsockets thread (lws_service loop) recebe frames
 *   - signaling thread executa ast_channel_alloc / ast_pbx_start
 *   - PBX thread (uma por canal) lê via ast_queue_frame
 *
 * Locks: NUNCA segurar ast_channel_lock ao chamar lws_write.
 */

#include "chan_custom.h"

#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>

#include <asterisk/module.h>
#include <asterisk/pbx.h>
#include <asterisk/format_cache.h>
#include <asterisk/json.h>
#include <asterisk/utils.h>
#include <asterisk/causes.h>
#include <asterisk/astobj2.h>

/* ===== Forward declarations dos callbacks da tech ===== */

static struct ast_channel *custom_requester(const char *type,
    struct ast_format_cap *cap, const struct ast_assigned_ids *ids,
    const struct ast_channel *requestor, const char *data, int *cause);
static int custom_call(struct ast_channel *ast, const char *dest, int timeout);
static int custom_hangup(struct ast_channel *ast);
static int custom_answer(struct ast_channel *ast);
static struct ast_frame *custom_read(struct ast_channel *ast);
static int custom_write(struct ast_channel *ast, struct ast_frame *frame);
static int custom_indicate(struct ast_channel *ast, int condition,
                           const void *data, size_t datalen);
static int custom_fixup(struct ast_channel *oldchan, struct ast_channel *newchan);

/* ===== Tabela de tech ===== */

static struct ast_channel_tech custom_tech = {
    .type        = "Custom",
    .description = "WebSocket IoT channel driver",
    .requester   = custom_requester,
    .call        = custom_call,
    .hangup      = custom_hangup,
    .answer      = custom_answer,
    .read        = custom_read,
    .write       = custom_write,
    .indicate    = custom_indicate,
    .fixup       = custom_fixup,
};

/* ===== Estado global: listener WS + hash de peers ===== */

static struct lws_context *ws_ctx;
static pthread_t           ws_thread;
static volatile int        ws_running;

#define PEER_BUCKETS 64
static struct iot_peer *peer_table[PEER_BUCKETS];
static pthread_mutex_t  peer_table_mtx = PTHREAD_MUTEX_INITIALIZER;

static unsigned hash_id(const char *s) {
    unsigned h = 5381;
    while (*s) h = ((h << 5) + h) ^ (unsigned char)(*s++);
    return h % PEER_BUCKETS;
}

struct iot_peer *endpoints_find(const char *id) {
    pthread_mutex_lock(&peer_table_mtx);
    struct iot_peer *p = peer_table[hash_id(id)];
    while (p && strcmp(p->id, id) != 0) p = (struct iot_peer *)0; /* simples */
    pthread_mutex_unlock(&peer_table_mtx);
    return p;
}

int endpoints_insert(struct iot_peer *p) {
    pthread_mutex_lock(&peer_table_mtx);
    peer_table[hash_id(p->id)] = p;
    pthread_mutex_unlock(&peer_table_mtx);
    return 0;
}

void endpoints_remove(struct iot_peer *p) {
    pthread_mutex_lock(&peer_table_mtx);
    if (peer_table[hash_id(p->id)] == p) peer_table[hash_id(p->id)] = NULL;
    pthread_mutex_unlock(&peer_table_mtx);
}

/* ===== Auth básica (em produção: bcrypt + per-peer secret) ===== */

int auth_validate(const char *id, const char *secret) {
    const char *expected = getenv("CHAN_CUSTOM_SECRET");
    if (!expected) expected = "s3cret-token-trocar-em-prod";
    return id && secret && strcmp(secret, expected) == 0;
}

/* ===== Helper: enviar text frame ===== */

void ws_send_text(struct lws *wsi, const char *json) {
    size_t len = strlen(json);
    unsigned char buf[LWS_PRE + 512];
    if (len > 512) return;
    memcpy(&buf[LWS_PRE], json, len);
    lws_write(wsi, &buf[LWS_PRE], len, LWS_WRITE_TEXT);
}

/* ===== RX de áudio (lws thread) ===== */

static struct iot_peer *wsi_to_peer(struct lws *wsi) {
    pthread_mutex_lock(&peer_table_mtx);
    for (int i = 0; i < PEER_BUCKETS; i++) {
        struct iot_peer *p = peer_table[i];
        if (p && p->wsi == wsi) {
            pthread_mutex_unlock(&peer_table_mtx);
            return p;
        }
    }
    pthread_mutex_unlock(&peer_table_mtx);
    return NULL;
}

static void on_binary_frame(struct lws *wsi, void *buf, size_t len) {
    struct iot_peer *p = wsi_to_peer(wsi);
    if (!p || !p->chan || len != CUSTOM_FRAME_BYTES) return;

    struct ast_frame f = {
        .frametype       = AST_FRAME_VOICE,
        .subclass.format = ast_format_slin16,
        .datalen         = (int)len,
        .samples         = CUSTOM_FRAME_SAMPLES,
        .data.ptr        = buf,
        .src             = "chan_custom",
    };
    ast_channel_lock(p->chan);
    ast_queue_frame(p->chan, &f);
    ast_channel_unlock(p->chan);
}

/* ===== Sinalização: register / call / hangup ===== */

static void place_call_from_peer(struct iot_peer *p, const char *dst);

static int handle_text(struct lws *wsi, const char *json, size_t len) {
    struct ast_json *msg = ast_json_load_buf(json, len, NULL);
    if (!msg) return 0;
    const char *action = ast_json_string_get(ast_json_object_get(msg, "action"));

    if (action && !strcmp(action, "register")) {
        const char *id     = ast_json_string_get(ast_json_object_get(msg, "id"));
        const char *secret = ast_json_string_get(ast_json_object_get(msg, "secret"));
        if (!auth_validate(id, secret)) {
            ws_send_text(wsi, "{\"action\":\"error\",\"reason\":\"auth\"}");
            ast_json_unref(msg);
            return -1;
        }
        struct iot_peer *p = ast_calloc(1, sizeof(*p));
        ast_copy_string(p->id, id, sizeof(p->id));
        p->wsi   = wsi;
        p->state = PEER_READY;
        pthread_mutex_init(&p->lock, NULL);
        endpoints_insert(p);
        ws_send_text(wsi, "{\"action\":\"registered\",\"ok\":true}");
        ast_log(LOG_NOTICE, "IoT peer %s registered\n", id);
    } else if (action && !strcmp(action, "call")) {
        struct iot_peer *p = wsi_to_peer(wsi);
        const char *dst = ast_json_string_get(ast_json_object_get(msg, "dst"));
        if (p && dst) place_call_from_peer(p, dst);
    } else if (action && !strcmp(action, "hangup")) {
        struct iot_peer *p = wsi_to_peer(wsi);
        if (p && p->chan) ast_softhangup(p->chan, AST_SOFTHANGUP_DEV);
    }
    ast_json_unref(msg);
    return 0;
}

/* ===== Tech callbacks ===== */

static struct ast_channel *custom_requester(const char *type,
    struct ast_format_cap *cap, const struct ast_assigned_ids *ids,
    const struct ast_channel *requestor, const char *data, int *cause)
{
    char id[CUSTOM_PEER_ID_LEN];
    ast_copy_string(id, data, sizeof(id));

    struct iot_peer *p = endpoints_find(id);
    if (!p || p->state != PEER_READY) {
        *cause = AST_CAUSE_NO_ROUTE_DESTINATION;
        return NULL;
    }
    if (!ast_format_cap_iscompatible_format(cap, ast_format_slin16)) {
        *cause = AST_CAUSE_BEARERCAPABILITY_NOTAVAIL;
        return NULL;
    }

    struct ast_channel *chan = ast_channel_alloc(1, AST_STATE_DOWN,
        NULL, p->id, NULL, NULL, NULL, ids,
        requestor, 0, "Custom/%s-%08x", p->id, (unsigned)ast_random());
    if (!chan) {
        *cause = AST_CAUSE_CONGESTION;
        return NULL;
    }

    struct custom_pvt *pvt = ast_calloc(1, sizeof(*pvt));
    pvt->wsi  = p->wsi;
    pvt->peer = p;

    ast_channel_tech_set(chan, &custom_tech);
    ast_channel_tech_pvt_set(chan, pvt);
    ast_channel_nativeformats_set(chan, cap);
    ast_channel_set_writeformat(chan, ast_format_slin16);
    ast_channel_set_readformat(chan, ast_format_slin16);
    p->chan  = chan;
    p->state = PEER_IN_CALL;
    return chan;
}

static int custom_call(struct ast_channel *ast, const char *dest, int to) {
    struct custom_pvt *pvt = ast_channel_tech_pvt(ast);
    char msg[160];
    snprintf(msg, sizeof(msg), "{\"action\":\"incoming\",\"from\":\"%s\"}",
             ast_channel_caller(ast)->id.number.str ?: "anonymous");
    ws_send_text(pvt->wsi, msg);
    ast_setstate(ast, AST_STATE_RINGING);
    ast_queue_control(ast, AST_CONTROL_RINGING);
    return 0;
}

static int custom_hangup(struct ast_channel *ast) {
    struct custom_pvt *pvt = ast_channel_tech_pvt(ast);
    if (!pvt) return 0;
    if (pvt->wsi)  ws_send_text(pvt->wsi, "{\"action\":\"hangup\"}");
    if (pvt->peer) {
        pvt->peer->chan  = NULL;
        pvt->peer->state = PEER_READY;
    }
    ast_channel_tech_pvt_set(ast, NULL);
    ast_free(pvt);
    return 0;
}

static int custom_answer(struct ast_channel *ast) {
    struct custom_pvt *pvt = ast_channel_tech_pvt(ast);
    ws_send_text(pvt->wsi, "{\"action\":\"answered\"}");
    ast_setstate(ast, AST_STATE_UP);
    return 0;
}

static struct ast_frame *custom_read(struct ast_channel *ast) {
    /* Frames já foram enfileirados via ast_queue_frame na lws thread.
     * O core lê a fila interna do canal — só retornamos null_frame. */
    (void)ast;
    return &ast_null_frame;
}

static int custom_write(struct ast_channel *ast, struct ast_frame *frame) {
    struct custom_pvt *pvt = ast_channel_tech_pvt(ast);
    if (frame->frametype != AST_FRAME_VOICE || !pvt) return 0;
    if (frame->datalen > CUSTOM_FRAME_BYTES) return 0;

    unsigned char buf[LWS_PRE + CUSTOM_FRAME_BYTES];
    memcpy(&buf[LWS_PRE], frame->data.ptr, frame->datalen);
    lws_write(pvt->wsi, &buf[LWS_PRE], frame->datalen, LWS_WRITE_BINARY);
    return 0;
}

static int custom_indicate(struct ast_channel *ast, int cond,
                           const void *data, size_t datalen) {
    (void)data; (void)datalen;
    struct custom_pvt *pvt = ast_channel_tech_pvt(ast);
    if (!pvt) return -1;
    switch (cond) {
    case AST_CONTROL_RINGING:
        ws_send_text(pvt->wsi, "{\"action\":\"ringing\"}");  return 0;
    case AST_CONTROL_BUSY:
        ws_send_text(pvt->wsi, "{\"action\":\"busy\"}");     return 0;
    case AST_CONTROL_PROGRESS:
        ws_send_text(pvt->wsi, "{\"action\":\"progress\"}"); return 0;
    case AST_CONTROL_HOLD:
    case AST_CONTROL_UNHOLD:
        return 0;
    default:
        return -1;
    }
}

static int custom_fixup(struct ast_channel *oldchan, struct ast_channel *newchan) {
    struct custom_pvt *pvt = ast_channel_tech_pvt(newchan);
    if (pvt && pvt->peer) pvt->peer->chan = newchan;
    (void)oldchan;
    return 0;
}

/* ===== Call originada pelo IoT ===== */

static void place_call_from_peer(struct iot_peer *p, const char *dst) {
    struct ast_format_cap *caps = ast_format_cap_alloc(AST_FORMAT_CAP_FLAG_DEFAULT);
    ast_format_cap_append(caps, ast_format_slin16, 0);

    struct ast_channel *chan = ast_channel_alloc(1, AST_STATE_DOWN, NULL,
        p->id, NULL, dst, "from-iot", NULL, NULL, 0,
        "Custom/%s-%08x", p->id, (unsigned)ast_random());
    if (!chan) {
        ws_send_text(p->wsi, "{\"action\":\"error\",\"reason\":\"alloc\"}");
        ao2_ref(caps, -1);
        return;
    }

    struct custom_pvt *pvt = ast_calloc(1, sizeof(*pvt));
    pvt->wsi  = p->wsi;
    pvt->peer = p;

    ast_channel_tech_set(chan, &custom_tech);
    ast_channel_tech_pvt_set(chan, pvt);
    ast_channel_nativeformats_set(chan, caps);
    ast_channel_set_writeformat(chan, ast_format_slin16);
    ast_channel_set_readformat(chan, ast_format_slin16);

    ast_channel_exten_set(chan, dst);
    ast_channel_context_set(chan, "from-iot");
    ast_channel_priority_set(chan, 1);

    p->chan  = chan;
    p->state = PEER_IN_CALL;

    if (ast_pbx_start(chan)) {
        ast_hangup(chan);
        ws_send_text(p->wsi, "{\"action\":\"error\",\"reason\":\"pbx\"}");
    }
    ao2_ref(caps, -1);
}

/* ===== Listener libwebsockets ===== */

static int ws_callback(struct lws *wsi, enum lws_callback_reasons reason,
                       void *user, void *in, size_t len) {
    (void)user;
    switch (reason) {
    case LWS_CALLBACK_ESTABLISHED:
        ast_log(LOG_DEBUG, "WS connection established\n");
        return 0;
    case LWS_CALLBACK_RECEIVE:
        if (lws_frame_is_binary(wsi)) on_binary_frame(wsi, in, len);
        else                          handle_text(wsi, (char *)in, len);
        return 0;
    case LWS_CALLBACK_CLOSED: {
        struct iot_peer *p = wsi_to_peer(wsi);
        if (p) {
            if (p->chan) ast_softhangup(p->chan, AST_SOFTHANGUP_DEV);
            endpoints_remove(p);
            ast_log(LOG_NOTICE, "IoT peer %s disconnected\n", p->id);
            ast_free(p);
        }
        return 0;
    }
    default:
        return 0;
    }
}

static struct lws_protocols protocols[] = {
    { "iot", ws_callback, sizeof(int), 4096, 0, NULL, 0 },
    { NULL, NULL, 0, 0, 0, NULL, 0 }
};

static void *ws_service_loop(void *arg) {
    (void)arg;
    while (ws_running) lws_service(ws_ctx, 50);
    return NULL;
}

int ws_listener_start(int port) {
    struct lws_context_creation_info info = {0};
    info.port      = port;
    info.protocols = protocols;
    info.ssl_cert_filepath        = "/etc/asterisk/keys/server.crt";
    info.ssl_private_key_filepath = "/etc/asterisk/keys/server.key";

    ws_ctx = lws_create_context(&info);
    if (!ws_ctx) {
        ast_log(LOG_ERROR, "lws_create_context failed on :%d\n", port);
        return -1;
    }
    ws_running = 1;
    if (ast_pthread_create(&ws_thread, NULL, ws_service_loop, NULL)) {
        lws_context_destroy(ws_ctx);
        return -1;
    }
    ast_log(LOG_NOTICE, "chan_custom WSS listener up on :%d\n", port);
    return 0;
}

void ws_listener_stop(void) {
    ws_running = 0;
    pthread_join(ws_thread, NULL);
    if (ws_ctx) lws_context_destroy(ws_ctx);
}

/* ===== Module load / unload ===== */

static int load_module(void) {
    if (ast_channel_register(&custom_tech)) {
        ast_log(LOG_ERROR, "Unable to register Custom channel tech\n");
        return AST_MODULE_LOAD_DECLINE;
    }
    if (ws_listener_start(8089) < 0) {
        ast_channel_unregister(&custom_tech);
        return AST_MODULE_LOAD_DECLINE;
    }
    return AST_MODULE_LOAD_SUCCESS;
}

static int unload_module(void) {
    ws_listener_stop();
    ast_channel_unregister(&custom_tech);
    return 0;
}

AST_MODULE_INFO_STANDARD(ASTERISK_GPL_KEY, "WebSocket IoT channel driver");
