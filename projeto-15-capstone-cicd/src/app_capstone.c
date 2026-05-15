/*
 * app_capstone.c - Projeto 15 (Capstone) iTelecom Press / Asterisk 22 Especialista
 *
 * Aplicação de dialplan "smart playback" + módulo único que também carrega
 * a função custom CAPSTONE() (compilada junto via func_capstone.c).
 *
 * Decisão de produto: app decide qual prompt tocar olhando o CDR do
 * uniqueid anterior daquele caller. Se a ultima chamada terminou em BUSY
 * ou CONGESTION, toca o fallback; senão toca o prompt default.
 *
 * Licenca: CC BY-NC 4.0 (codigo) - veja LICENSE no repositorio raiz.
 *
 * Build out-of-tree: ver src/Makefile.
 */

#include "asterisk.h"

#include "asterisk/module.h"
#include "asterisk/pbx.h"
#include "asterisk/channel.h"
#include "asterisk/cli.h"
#include "asterisk/app.h"
#include "asterisk/stasis.h"
#include "asterisk/json.h"
#include "asterisk/cdr.h"
#include "asterisk/lock.h"
#include "asterisk/strings.h"

#include <stdatomic.h>

/* nome registrado no dialplan: Capstone(playback, defaultPrompt[, fallback]) */
static const char app_name[] = "Capstone";

/* topic Stasis exposto via ARI: handler.py assina capstone:events */
static struct stasis_topic *capstone_topic;

/* contadores atomicos lidos pela função CAPSTONE(metric) e CLI capstone show stats.
 * extern porque func_capstone.c lê esses símbolos no mesmo .so. */
atomic_long capstone_calls_total   = 0;
atomic_long capstone_calls_error   = 0;
atomic_long capstone_calls_fallback = 0;

/*! \brief Documentação XML consumida por core show application Capstone. */
/*** DOCUMENTATION
    <application name="Capstone" language="en_US">
        <synopsis>Smart playback que decide prompt baseado em CDR anterior.</synopsis>
        <syntax>
            <parameter name="subcmd" required="true">
                <para>Apenas "playback" e suportado nesta versao.</para>
            </parameter>
            <parameter name="defaultPrompt" required="true" />
            <parameter name="fallbackPrompt" />
        </syntax>
        <description>
            <para>Olha o CDR mais recente do caller (CALLERID(num)) e toca
            o fallbackPrompt se a ultima chamada terminou em BUSY ou
            CONGESTION; caso contrario toca defaultPrompt.</para>
        </description>
    </application>
 ***/

/*!
 * Olha CDR anterior via CHANNEL/CDR helpers - retorna 1 se ultima
 * disposição foi BUSY ou CONGESTION, 0 caso contrario ou se nao houver
 * historico. Simplificacao didatica: producao deveria consultar Postgres
 * ou Redis com TTL.
 */
static int last_call_failed(struct ast_channel *chan)
{
    const char *cid = S_OR(ast_channel_caller(chan)->id.number.str, "");
    if (ast_strlen_zero(cid)) {
        return 0;
    }
    /* placeholder: integracao real consulta backend de CDR.
     * Para o capstone, usamos variavel de canal CAPSTONE_PREV_DISP
     * setada por um AGI/AMI anterior, ou simplesmente 0. */
    const char *prev = pbx_builtin_getvar_helper(chan, "CAPSTONE_PREV_DISP");
    if (!ast_strlen_zero(prev) &&
        (!strcasecmp(prev, "BUSY") || !strcasecmp(prev, "CONGESTION"))) {
        return 1;
    }
    return 0;
}

/*! \brief Publica evento no topic Stasis - handler.py recebe via WebSocket. */
static void publish_event(const char *type, const char *uniqueid, const char *prompt)
{
    if (!capstone_topic) {
        return;
    }
    struct ast_json *body = ast_json_pack("{s:s, s:s, s:s}",
        "type", type, "uniqueid", uniqueid, "prompt", prompt);
    if (!body) return;

    struct stasis_message *msg = stasis_message_create(
        ast_channel_snapshot_type(), body);
    if (msg) {
        stasis_publish(capstone_topic, msg);
        ao2_cleanup(msg);
    }
    ast_json_unref(body);
}

/*! \brief Implementacao principal da app de dialplan. */
static int capstone_exec(struct ast_channel *chan, const char *data)
{
    char *parse;
    AST_DECLARE_APP_ARGS(args,
        AST_APP_ARG(subcmd);
        AST_APP_ARG(default_prompt);
        AST_APP_ARG(fallback_prompt);
    );

    atomic_fetch_add(&capstone_calls_total, 1);

    if (ast_strlen_zero(data)) {
        ast_log(LOG_WARNING, "Capstone: argumentos ausentes\n");
        atomic_fetch_add(&capstone_calls_error, 1);
        return -1;
    }

    parse = ast_strdupa(data);
    AST_STANDARD_APP_ARGS(args, parse);

    if (strcasecmp(args.subcmd, "playback") != 0) {
        ast_log(LOG_WARNING, "Capstone: subcomando '%s' nao suportado\n",
                args.subcmd);
        atomic_fetch_add(&capstone_calls_error, 1);
        return -1;
    }

    if (ast_strlen_zero(args.default_prompt)) {
        ast_log(LOG_WARNING, "Capstone: defaultPrompt obrigatorio\n");
        atomic_fetch_add(&capstone_calls_error, 1);
        return -1;
    }

    const char *chosen = args.default_prompt;
    int decided_fallback = 0;
    if (last_call_failed(chan) && !ast_strlen_zero(args.fallback_prompt)) {
        chosen = args.fallback_prompt;
        decided_fallback = 1;
        atomic_fetch_add(&capstone_calls_fallback, 1);
    }

    const char *uid = ast_channel_uniqueid(chan);
    publish_event(decided_fallback ? "playback.fallback" : "playback.default",
                  uid, chosen);

    /* registra metrica acessivel via CDR(userfield) para debug end-to-end */
    char tag[128];
    snprintf(tag, sizeof(tag), "capstone:%s:%s",
             decided_fallback ? "fb" : "ok", chosen);
    ast_cdr_setuserfield(ast_channel_name(chan), tag);

    /* toca o arquivo - StreamFile sai do app no DTMF, voltamos -1 */
    int res = ast_streamfile(chan, chosen, ast_channel_language(chan));
    if (res) {
        ast_log(LOG_WARNING, "Capstone: ast_streamfile falhou para %s\n", chosen);
        atomic_fetch_add(&capstone_calls_error, 1);
        return -1;
    }
    res = ast_waitstream(chan, "");
    ast_stopstream(chan);
    return res;
}

/* ---------------------------------------------------------------------- */
/* CLI: capstone show stats                                                */
/* ---------------------------------------------------------------------- */
static char *cli_capstone_stats(struct ast_cli_entry *e, int cmd,
                                struct ast_cli_args *a)
{
    switch (cmd) {
    case CLI_INIT:
        e->command  = "capstone show stats";
        e->usage    = "Usage: capstone show stats\n"
                      "       Exibe contadores do modulo capstone.\n";
        return NULL;
    case CLI_GENERATE:
        return NULL;
    }

    ast_cli(a->fd, "Capstone counters\n");
    ast_cli(a->fd, "  calls_total    : %ld\n",
            atomic_load(&capstone_calls_total));
    ast_cli(a->fd, "  calls_error    : %ld\n",
            atomic_load(&capstone_calls_error));
    ast_cli(a->fd, "  calls_fallback : %ld\n",
            atomic_load(&capstone_calls_fallback));
    return CLI_SUCCESS;
}

static struct ast_cli_entry cli_entries[] = {
    AST_CLI_DEFINE(cli_capstone_stats, "Mostra contadores capstone"),
};

/* ---------------------------------------------------------------------- */
/* load_module / unload_module                                             */
/* ---------------------------------------------------------------------- */

/* declarada por func_capstone.c, registra a funcao CAPSTONE() no core */
extern int capstone_func_register(void);
extern int capstone_func_unregister(void);

static int load_module(void)
{
    capstone_topic = stasis_topic_create("capstone:events");
    if (!capstone_topic) {
        ast_log(LOG_ERROR, "Capstone: falha criando topic Stasis\n");
        return AST_MODULE_LOAD_DECLINE;
    }

    if (ast_register_application_xml(app_name, capstone_exec)) {
        ao2_cleanup(capstone_topic);
        capstone_topic = NULL;
        return AST_MODULE_LOAD_DECLINE;
    }

    if (capstone_func_register()) {
        ast_unregister_application(app_name);
        ao2_cleanup(capstone_topic);
        capstone_topic = NULL;
        return AST_MODULE_LOAD_DECLINE;
    }

    ast_cli_register_multiple(cli_entries, ARRAY_LEN(cli_entries));
    ast_log(LOG_NOTICE, "Capstone: app + funcao registradas\n");
    return AST_MODULE_LOAD_SUCCESS;
}

static int unload_module(void)
{
    ast_cli_unregister_multiple(cli_entries, ARRAY_LEN(cli_entries));
    capstone_func_unregister();
    ast_unregister_application(app_name);
    ao2_cleanup(capstone_topic);
    capstone_topic = NULL;
    return 0;
}

AST_MODULE_INFO(ASTERISK_GPL_KEY, AST_MODFLAG_LOAD_ORDER,
    "Capstone: app + funcao custom (Projeto 15 iTelecom Press)",
    .support_level = AST_MODULE_SUPPORT_EXTENDED,
    .load          = load_module,
    .unload        = unload_module,
    .load_pri      = AST_MODPRI_APP_DEPEND,
    .requires      = "res_stasis",
);
