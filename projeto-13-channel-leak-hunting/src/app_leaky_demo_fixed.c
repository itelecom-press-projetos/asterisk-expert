/*
 * app_leaky_demo_fixed.c — Versão CORRIGIDA do app_leaky_demo.c.
 *
 * O fix usa RAII_VAR (macro idiomática do Asterisk) para garantir que
 * ast_channel_cleanup() seja chamado em qualquer caminho de saída da
 * função — sucesso, erro de ast_call, ou qualquer return adicionado
 * no futuro.
 *
 * Comparar com app_leaky_demo.c lado a lado:
 *   diff -u app_leaky_demo.c app_leaky_demo_fixed.c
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
#include "asterisk/utils.h"     /* RAII_VAR */

static const char app_name[] = "LeakyDemo";

/*
 * Versão correta. Três mudanças vs. app_leaky_demo.c:
 *
 *   1) Declaração com RAII_VAR(...): o cleanup é registrado no instante
 *      da declaração e roda ao sair do escopo, qualquer que seja o path.
 *   2) Atribuição direta (sem if (aux) duplicado): RAII_VAR aceita
 *      NULL inicial e só chama cleanup se o valor for não-NULL.
 *   3) Returns no error path NÃO precisam mais lembrar do unref —
 *      é o ganho central da macro.
 *
 * Resultado: o canal é liberado em 100% dos paths, inclusive em paths
 * que possam ser adicionados no futuro. Leak = 0.
 */
static int leaky_exec(struct ast_channel *chan, const char *data)
{
	RAII_VAR(struct ast_channel *, aux, NULL, ast_channel_cleanup);
	int cause = 0;
	struct ast_format_cap *caps;

	if (!chan) {
		return -1;
	}

	caps = ast_channel_nativeformats(chan);
	if (!caps) {
		ast_log(LOG_WARNING, "LeakyDemo[fix]: sem formats no canal de entrada\n");
		return -1;
	}

	aux = ast_request("Local", caps, NULL, chan, "leak@internal", &cause);
	if (!aux) {
		ast_log(LOG_WARNING, "LeakyDemo[fix]: ast_request falhou cause=%d\n",
		        cause);
		return -1;       /* RAII_VAR: cleanup roda mesmo aqui (aux=NULL, no-op) */
	}

	if (ast_call(aux, "leak@internal", 0)) {
		ast_log(LOG_WARNING, "LeakyDemo[fix]: ast_call falhou — limpando canal\n");
		return -1;       /* RAII_VAR: ast_channel_cleanup(aux) chamado aqui */
	}

	/* Caminho feliz: RAII_VAR também chama o cleanup automaticamente.
	 * Não é necessário (nem correto) chamar ast_channel_unref() explícito. */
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
                         "Channel Leak Demo (versão CORRIGIDA com RAII_VAR)");

/*
 * Sobre ast_channel_cleanup() vs ast_channel_unref():
 *
 *   - ast_channel_unref(c) decrementa refcount em -1 e exige c != NULL.
 *   - ast_channel_cleanup(c) é wrapper: testa c != NULL e chama unref.
 *
 * Por isso RAII_VAR usa cleanup: é seguro mesmo se a variável ficou em
 * NULL (caminho onde ast_request falhou e jamais escreveu aux). Tentar
 * ast_channel_unref(NULL) crasha — cleanup não.
 *
 * Verificação rápida do fix (após instalar o módulo):
 *
 *   asterisk -rx "module unload app_leaky_demo.so"
 *   asterisk -rx "module load app_leaky_demo_fixed.so"
 *   ./benchmarks/run-leak-test.sh fixed
 *   asterisk -rx "core show channels count"
 *   # Saída esperada: 0 active channels após 100 chamadas
 *
 * Validação no bpftrace (script tools/bpftrace/channel-create-vs-destroy.bt):
 *   diff sempre próximo de 0, oscilando apenas com canais legítimos em
 *   curso. Sem crescimento monotônico.
 */
