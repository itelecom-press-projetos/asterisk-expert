/*
 * func_capstone.c - Funcao custom CAPSTONE(metric) do Projeto 15 Capstone
 *
 * Le contadores expostos por app_capstone.c (mesmo .so, simbolos extern).
 * Retorna a metrica solicitada como string no buffer fornecido pelo core.
 *
 * Uso no dialplan:
 *    exten => 9001,1,NoOp(total=${CAPSTONE(calls_total)} err=${CAPSTONE(error)})
 *
 * Compilado junto com app_capstone.c via src/Makefile - vira simbolos no
 * mesmo app_capstone.so. capstone_func_register/unregister sao chamados
 * por load_module/unload_module em app_capstone.c.
 *
 * Licenca: CC BY-NC 4.0
 */

#include "asterisk.h"

#include "asterisk/module.h"
#include "asterisk/pbx.h"
#include "asterisk/channel.h"
#include "asterisk/strings.h"

#include <stdatomic.h>
#include <stdio.h>

/* contadores definidos em app_capstone.c */
extern atomic_long capstone_calls_total;
extern atomic_long capstone_calls_error;
extern atomic_long capstone_calls_fallback;

/*! \brief Documentacao XML exposta via core show function CAPSTONE. */
/*** DOCUMENTATION
    <function name="CAPSTONE" language="en_US">
        <synopsis>Le metrica do modulo capstone.</synopsis>
        <syntax>
            <parameter name="metric" required="true">
                <para>Uma de: calls_total, error, fallback, error_rate.</para>
            </parameter>
        </syntax>
        <description>
            <para>Expoe contadores acumulados desde o load do modulo. Util
            para alimentar dialplan condicional (ex.: rate limit por erro)
            sem precisar de AGI.</para>
            <para>error_rate retorna numero entre 0 e 1 com 4 casas decimais.</para>
        </description>
    </function>
 ***/

/*!
 * \brief Implementacao da leitura.
 *
 * O core garante que buf tem tamanho len; truncar com snprintf evita
 * estouro mesmo se um valor inesperado vier (overflow de long imprime
 * mais bytes que esperado).
 */
static int capstone_read(struct ast_channel *chan, const char *cmd,
                         char *parse, char *buffer, size_t buflen)
{
    if (ast_strlen_zero(parse)) {
        ast_log(LOG_WARNING, "CAPSTONE: argumento metric obrigatorio\n");
        buffer[0] = '\0';
        return -1;
    }

    long total = atomic_load(&capstone_calls_total);
    long err   = atomic_load(&capstone_calls_error);
    long fb    = atomic_load(&capstone_calls_fallback);

    if (!strcasecmp(parse, "calls_total")) {
        snprintf(buffer, buflen, "%ld", total);
    } else if (!strcasecmp(parse, "error")) {
        snprintf(buffer, buflen, "%ld", err);
    } else if (!strcasecmp(parse, "fallback")) {
        snprintf(buffer, buflen, "%ld", fb);
    } else if (!strcasecmp(parse, "error_rate")) {
        double rate = total > 0 ? ((double)err / (double)total) : 0.0;
        snprintf(buffer, buflen, "%.4f", rate);
    } else {
        ast_log(LOG_WARNING, "CAPSTONE: metric '%s' desconhecida\n", parse);
        buffer[0] = '\0';
        return -1;
    }
    return 0;
}

/*! Funcao apenas-leitura: nao implementa write. */
static struct ast_custom_function capstone_function = {
    .name = "CAPSTONE",
    .read = capstone_read,
};

/* Chamadas por app_capstone.c durante load_module/unload_module. */
int capstone_func_register(void)
{
    return ast_custom_function_register(&capstone_function);
}

int capstone_func_unregister(void)
{
    return ast_custom_function_unregister(&capstone_function);
}
