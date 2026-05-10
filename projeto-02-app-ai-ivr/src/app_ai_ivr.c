/*
 * app_ai_ivr.c — IVR conversacional: Whisper + Claude + Coqui XTTS
 *
 * iTelecom Press — Asterisk Expert (cap. 27)
 *
 * Sintaxe dialplan:
 *   AIIVR(prompt_id, model, voice, timeout_ms)
 *
 * Exporta para o dialplan:
 *   AIIVR_SESSION   UUID da sessão
 *   AIIVR_STATUS    OK | ERROR | FALLBACK | HANGUP
 *   AIIVR_INTENT    intent retornado pelo LLM (ex: "transferir")
 *   AIIVR_TURNS     número de turnos conversacionais
 *   AIIVR_LATENCY_AVG  latência média por turno em ms
 */

/*** MODULEINFO
    <support_level>extended</support_level>
    <depend>res_audiosocket</depend>
 ***/

#include "asterisk.h"

#include <netinet/in.h>
#include <sys/socket.h>
#include <arpa/inet.h>
#include <sys/time.h>
#include <unistd.h>
#include <string.h>

#include "asterisk/module.h"
#include "asterisk/channel.h"
#include "asterisk/pbx.h"
#include "asterisk/app.h"
#include "asterisk/config.h"
#include "asterisk/audiosocket.h"
#include "asterisk/format_cache.h"
#include "asterisk/uuid.h"
#include "asterisk/strings.h"
#include "asterisk/utils.h"

#include "app_ai_ivr.h"

static const char app[] = "AIIVR";

/* Config global (carregada de /etc/asterisk/ai_ivr.conf) */
static char g_orchestrator_host[128] = "127.0.0.1";
static int  g_orchestrator_port      = 9092;
static int  g_connect_timeout_ms     = AIIVR_DEFAULT_CONNECT_MS;
static char g_fallback_context[80]   = "fallback";

/* === Helpers ============================================================ */

static uint64_t now_ms(void)
{
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (uint64_t)tv.tv_sec * 1000ULL + tv.tv_usec / 1000ULL;
}

static int load_config(void)
{
    struct ast_config *cfg;
    struct ast_flags flags = { 0 };
    const char *v;

    cfg = ast_config_load(AIIVR_CONFIG_FILE, flags);
    if (!cfg || cfg == CONFIG_STATUS_FILEINVALID) {
        ast_log(LOG_NOTICE, "ai_ivr.conf não encontrado, usando defaults\n");
        return 0;
    }

    if ((v = ast_variable_retrieve(cfg, "general", "orchestrator_host")))
        ast_copy_string(g_orchestrator_host, v, sizeof(g_orchestrator_host));
    if ((v = ast_variable_retrieve(cfg, "general", "orchestrator_port")))
        g_orchestrator_port = atoi(v);
    if ((v = ast_variable_retrieve(cfg, "general", "connect_timeout_ms")))
        g_connect_timeout_ms = atoi(v);
    if ((v = ast_variable_retrieve(cfg, "general", "fallback_context")))
        ast_copy_string(g_fallback_context, v, sizeof(g_fallback_context));

    ast_config_destroy(cfg);
    ast_verb(2, "ai_ivr: orchestrator=%s:%d, connect_timeout=%dms\n",
             g_orchestrator_host, g_orchestrator_port, g_connect_timeout_ms);
    return 0;
}

/* === Conexão TCP ao orchestrator ======================================== */

static int connect_orchestrator(const char *host, int port, int timeout_ms)
{
    int fd, rc;
    struct sockaddr_in addr;
    struct timeval tv = {
        .tv_sec  = timeout_ms / 1000,
        .tv_usec = (timeout_ms % 1000) * 1000,
    };

    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;

    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    addr.sin_family = AF_INET;
    addr.sin_port   = htons(port);
    if (inet_pton(AF_INET, host, &addr.sin_addr) != 1) {
        close(fd);
        return -1;
    }

    rc = connect(fd, (struct sockaddr *)&addr, sizeof(addr));
    if (rc < 0) {
        ast_log(LOG_WARNING, "ai_ivr: connect %s:%d failed: %s\n",
                host, port, strerror(errno));
        close(fd);
        return -1;
    }
    return fd;
}

/* === App entry point ==================================================== */

static int ai_ivr_exec(struct ast_channel *chan, const char *data)
{
    struct ai_ivr_args args = { 0 };
    struct ai_ivr_session sess = { 0 };
    char *parse;
    AST_DECLARE_APP_ARGS(parsed,
        AST_APP_ARG(prompt_id);
        AST_APP_ARG(model);
        AST_APP_ARG(voice);
        AST_APP_ARG(timeout_str);
    );
    int rc;
    int timeout_ms = AIIVR_DEFAULT_TIMEOUT_MS;

    if (ast_strlen_zero(data)) {
        ast_log(LOG_ERROR, "AIIVR exige argumentos: prompt_id[,model,voice,timeout]\n");
        return -1;
    }

    parse = ast_strdupa(data);
    AST_STANDARD_APP_ARGS(parsed, parse);
    args.prompt_id   = parsed.prompt_id;
    args.model       = S_OR(parsed.model, AIIVR_DEFAULT_MODEL);
    args.voice       = S_OR(parsed.voice, AIIVR_DEFAULT_VOICE);
    args.timeout_str = parsed.timeout_str;
    if (!ast_strlen_zero(args.timeout_str))
        timeout_ms = atoi(args.timeout_str);

    /* slin16 é mandatório: Whisper foi treinado em 16 kHz, e res_audiosocket
     * espera frames de 320–640 bytes alinhados. */
    if (ast_set_read_format(chan, ast_format_slin16) < 0 ||
        ast_set_write_format(chan, ast_format_slin16) < 0) {
        ast_log(LOG_ERROR, "ai_ivr: falha ao setar slin16 em %s\n",
                ast_channel_name(chan));
        pbx_builtin_setvar_helper(chan, "AIIVR_STATUS", AIIVR_STATUS_ERROR);
        return -1;
    }

    /* UUID identifica essa sessão nos logs do orchestrator */
    ast_uuid_generate_str(sess.uuid, sizeof(sess.uuid));
    sess.start_ms = now_ms();
    pbx_builtin_setvar_helper(chan, "AIIVR_SESSION", sess.uuid);

    /* Se orchestrator estiver fora do ar, falha rápido pro fallback DTMF */
    sess.sock_fd = connect_orchestrator(g_orchestrator_host,
                                        g_orchestrator_port,
                                        g_connect_timeout_ms);
    if (sess.sock_fd < 0) {
        ast_verb(3, "ai_ivr: orchestrator down, fallback engaged on %s\n",
                 ast_channel_name(chan));
        pbx_builtin_setvar_helper(chan, "AIIVR_STATUS", AIIVR_STATUS_FALLBACK);
        return 0;  /* dialplan continua e cai no Goto(fallback,s,1) */
    }

    /* Envia HELLO/ID com argumentos para o orchestrator (JSON simples) */
    {
        char hello[512];
        int hlen = snprintf(hello, sizeof(hello),
            "{\"session\":\"%s\",\"prompt\":\"%s\",\"model\":\"%s\",\"voice\":\"%s\",\"timeout\":%d}",
            sess.uuid, args.prompt_id, args.model, args.voice, timeout_ms);
        uint8_t hdr[3] = { AS_KIND_ID, (hlen >> 8) & 0xFF, hlen & 0xFF };
        if (write(sess.sock_fd, hdr, 3) < 0 ||
            write(sess.sock_fd, hello, hlen) < 0) {
            ast_log(LOG_WARNING, "ai_ivr: write HELLO falhou\n");
            close(sess.sock_fd);
            pbx_builtin_setvar_helper(chan, "AIIVR_STATUS", AIIVR_STATUS_FALLBACK);
            return 0;
        }
    }

    /* res_audiosocket cuida do loop de framing slin16 bidirecional.
     * Bloqueia até hangup, fim de stream ou erro. */
    rc = ast_audiosocket_run(sess.sock_fd, sess.uuid, chan);
    close(sess.sock_fd);

    {
        char buf[32];
        uint64_t elapsed = now_ms() - sess.start_ms;
        snprintf(buf, sizeof(buf), "%u", sess.turns);
        pbx_builtin_setvar_helper(chan, "AIIVR_TURNS", buf);
        snprintf(buf, sizeof(buf), "%llu",
                 (unsigned long long)(sess.turns ? elapsed / sess.turns : 0));
        pbx_builtin_setvar_helper(chan, "AIIVR_LATENCY_AVG", buf);
    }
    pbx_builtin_setvar_helper(chan, "AIIVR_STATUS",
        rc == 0 ? AIIVR_STATUS_OK : AIIVR_STATUS_ERROR);
    return 0;
}

/* === Module load/unload ================================================= */

static int load_module(void)
{
    load_config();
    if (ast_register_application_xml(app, ai_ivr_exec))
        return AST_MODULE_LOAD_DECLINE;
    return AST_MODULE_LOAD_SUCCESS;
}

static int unload_module(void)
{
    return ast_unregister_application(app);
}

static int reload_module(void)
{
    return load_config();
}

AST_MODULE_INFO(ASTERISK_GPL_KEY, AST_MODFLAG_LOAD_ORDER,
    "AI Conversational IVR (iTelecom Press)",
    .support_level = AST_MODULE_SUPPORT_EXTENDED,
    .load          = load_module,
    .unload        = unload_module,
    .reload        = reload_module,
    .load_pri      = AST_MODPRI_DEFAULT,
    .requires      = "res_audiosocket",
);
