/*
 * app_leaky_demo.c — Demo deliberado de CHANNEL LEAK em Asterisk 22.
 *
 * NÃO USE EM PRODUÇÃO. Este módulo é didático e propositalmente bugado.
 * A versão corrigida vive em app_leaky_demo_fixed.c.
 *
 * Aplicação registrada:  LeakyDemo()
 * Uso no dialplan:        exten => 9001,1,LeakyDemo()
 *
 * O bug: a alocação de canal auxiliar via ast_request() incrementa o
 * refcount em +1; o error path (ast_call falhou) retorna sem o unref
 * correspondente. Cada falha vaza um ast_channel completo (~250 KB).
 *
 * Copyright (c) iTelecom Press — CC BY-NC 4.0.
 */

#include "asterisk.h"

#include "asterisk/module.h"
#include "asterisk/channel.h"
#include "asterisk/pbx.h"
#include "asterisk/app.h"
#include "asterisk/logger.h"
#include "asterisk/format_cache.h"

static const char app_name[] = "LeakyDemo";

/*
 * Application principal. Aloca um canal auxiliar Local/leak@internal
 * e tenta invocar ast_call() sobre ele.
 *
 * Caminhos:
 *   1) ast_request() falhou         -> retorna -1, nada a liberar
 *   2) ast_call() falhou            -> RETORNA SEM UNREF  <<< LEAK
 *   3) Caminho feliz                -> unref OK
 *
 * Sob carga sintética (SIPp com 100 chamadas inválidas no destino
 * "leak@internal"), o caminho 2 é exercitado em ~100% das execuções.
 */
static int leaky_exec(struct ast_channel *chan, const char *data)
{
	struct ast_channel *aux;
	int cause = 0;
	struct ast_format_cap *caps;

	if (!chan) {
		return -1;
	}

	caps = ast_channel_nativeformats(chan);
	if (!caps) {
		ast_log(LOG_WARNING, "LeakyDemo: sem formats no canal de entrada\n");
		return -1;
	}

	/* +1 refcount aqui */
	aux = ast_request("Local", caps, NULL, chan, "leak@internal", &cause);
	if (!aux) {
		ast_log(LOG_WARNING, "LeakyDemo: ast_request falhou cause=%d\n", cause);
		return -1;
	}

	if (ast_call(aux, "leak@internal", 0)) {
		/*
		 * ERROR PATH: ast_call() falhou. O canal foi alocado, refcount
		 * está em +1, mas saímos sem ast_channel_unref(). Cada execução
		 * deste path deixa um ast_channel pendurado em ast_channels_list.
		 *
		 * Diagnóstico esperado:
		 *   - "core show channels count" sobe a cada chamada
		 *   - bpftrace: alloc - destroy diff cresce monotonicamente
		 *   - lsof: fds de socket sobem (RTP do Local/ não fechou)
		 */
		ast_log(LOG_WARNING, "LeakyDemo: ast_call falhou — VAZANDO canal %s\n",
		        ast_channel_name(aux));
		return -1;       /* <<< LEAK: falta ast_channel_unref(aux) */
	}

	/* Caminho feliz — esse unref está correto */
	ast_channel_unref(aux);
	return 0;
}

static int unload_module(void)
{
	return ast_unregister_application(app_name);
}

static int load_module(void)
{
	return ast_register_application_xml(app_name, leaky_exec);
}

AST_MODULE_INFO_STANDARD(ASTERISK_GPL_KEY,
                         "Channel Leak Demo (DELIBERADAMENTE BUGADO)");

/*
 * Notas didáticas:
 *
 * 1. ast_request() é a forma "low-level" de pedir um canal. Em código
 *    real, applications normalmente usam ast_pbx_outgoing_app() ou
 *    ast_request_and_dial(), que fazem cleanup interno.
 *
 * 2. O bug é representativo: em códigos legados auditados em consultoria,
 *    >40% dos leaks são exatamente esta forma — alloc OK + error path
 *    que pula o unref. RAII_VAR resolve em 1 linha.
 *
 * 3. ast_channel_unref() decrementa o refcount; quando chega a 0, o
 *    destructor (__ast_channel_destructor) roda automaticamente,
 *    fechando fds RTP e liberando memória.
 *
 * 4. Para reproduzir em laboratório:
 *      asterisk -rx "module load app_leaky_demo.so"
 *      cd benchmarks && ./run-leak-test.sh leaky
 *      asterisk -rx "core show channels count"   # vê o leak
 *
 * 5. Para validar o fix, recompile com app_leaky_demo_fixed.c e repita.
 *    A diferença de uma linha (unref no error path) zera o leak.
 */
