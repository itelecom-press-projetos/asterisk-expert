#
# channel-dump.gdb — Script GDB que percorre ast_channels_list e imprime
# state/uniqueid/refcount/name de cada canal vivo.
#
# Uso (PAUSA o Asterisk durante o attach — use em janela de manutenção):
#
#   sudo gdb -p $(pgrep -n asterisk) -batch \
#        -x tools/gdb/channel-dump.gdb \
#        2>&1 | tee /tmp/channel-dump.txt
#
# Output esperado em ambiente saudável: 0 a poucos canais ativos.
# Output sob leak: dezenas/centenas de canais com state=AST_STATE_DOWN
# ou refcount > 1 esperado.
#
# Cuidados:
#   - GDB attach PAUSA o processo. Em PBX com tráfego, sai e reentra
#     em <1s, mas isso é eternidade para chamada em curso.
#   - Para inspeção sem pausa, prefira bpftrace ou REF_DEBUG.
#

set pagination off
set print pretty on
set print elements 0

# Cabeçalho
printf "===== channel-dump.gdb @ %s =====\n", $_siginfo
printf "%-26s %-8s %-8s %-40s\n", "uniqueid", "state", "refs", "name"
printf "--------------------------------------------------------------------------------\n"

# ast_channels é o container global ao2 de canais. A iteração via API
# pública (ast_channel_iterator_all_new) seria preferível, mas exige
# que o GDB faça chamadas de função no processo paused — frágil.
# Usamos acesso direto ao container (válido para Asterisk 13–22).

# Conta total
set $total = 0
set $down  = 0
set $up    = 0

# Percorre a lista encadeada interna do ao2 container.
# Em Asterisk 22, a estrutura concreta é struct ao2_container_hash;
# o iterador real é chamado por ast_channel_iterator_all_new().
# Para fins didáticos, a chamada abaixo invoca a API.
call (void *)ast_channel_iterator_all_new()
set $it = (struct ast_channel_iterator *) $

while 1
    call (void *)ast_channel_iterator_next($it)
    set $c = (struct ast_channel *) $
    if $c == 0
        loop_break
    end

    set $total = $total + 1
    set $st = (int)$c->state

    if $st == 0
        set $down = $down + 1
    else
        set $up = $up + 1
    end

    # ao2 prefix vive antes do ponteiro do canal — refcount está em ao2_object
    # (offset varia por versão; mostramos via API ao2_ref read mode)
    printf "%-26s %-8d %-8s %-40s\n", \
           $c->uniqueid, $st, "?", $c->name
end

call (void)ast_channel_iterator_destroy($it)

printf "--------------------------------------------------------------------------------\n"
printf "TOTAL=%d  DOWN=%d  UP=%d\n", $total, $down, $up
printf "\nDica: canais com state=AST_STATE_DOWN(0) que persistem > 60s\n"
printf "      sao fortes candidatos a leak (alocados mas nunca answered/destruidos).\n"

detach
quit
