#!/usr/bin/env bash
###############################################################################
# failover-test.sh — derruba 1 região AWS e mede tempo até o OpenSIPS
# refletir a queda e redirecionar para a próxima região.
#
# Uso:
#   ./failover-test.sh <região-a-derrubar>     # us-east-1 | sa-east-1 | eu-west-1
#   ./failover-test.sh --restore <região>      # liga de volta
#
# Pré-requisitos:
#   - aws cli configurado (perfil default)
#   - tag instance_role=asterisk + tag region=<r>
#   - opensips-cli instalado no LB (acessível via SSH)
###############################################################################
set -euo pipefail

REGION="${1:?Uso: $0 <região>|--restore <região>}"
RESTORE=0
LB_HOST="${OPENSIPS_LB_HOST:-}"
LB_USER="${OPENSIPS_LB_USER:-admin}"

if [[ "$REGION" == "--restore" ]]; then
    RESTORE=1
    REGION="${2:?--restore exige região}"
fi

if [[ -z "$LB_HOST" ]]; then
    echo "ERRO: defina OPENSIPS_LB_HOST=<ip-do-lb>"
    exit 1
fi

# Descobre instance-id pelo tag region
INSTANCE_ID=$(aws ec2 describe-instances --region "$REGION" \
    --filters "Name=tag:region,Values=$REGION" \
              "Name=tag:role,Values=asterisk" \
              "Name=instance-state-name,Values=running,stopped" \
    --query 'Reservations[0].Instances[0].InstanceId' \
    --output text)

if [[ "$INSTANCE_ID" == "None" || -z "$INSTANCE_ID" ]]; then
    echo "Nenhuma instância encontrada na região $REGION"
    exit 1
fi

echo "==> Instance: $INSTANCE_ID (region=$REGION)"

if [[ "$RESTORE" -eq 1 ]]; then
    echo "==> Restaurando: starting $INSTANCE_ID"
    aws ec2 start-instances --region "$REGION" --instance-ids "$INSTANCE_ID"
    aws ec2 wait instance-running --region "$REGION" --instance-ids "$INSTANCE_ID"
    echo "==> Instância UP novamente. OpenSIPS detectará via OPTIONS ping em ~30 s."
    exit 0
fi

echo "==> Iniciando failover test: stop $INSTANCE_ID"
START_T=$(date +%s)
aws ec2 stop-instances --region "$REGION" --instance-ids "$INSTANCE_ID" >/dev/null

echo "==> Aguardando OpenSIPS detectar via OPTIONS probe (timeout: 90 s)"
DEADLINE=$((START_T + 90))

while [[ $(date +%s) -lt $DEADLINE ]]; do
    STATUS=$(ssh -o StrictHostKeyChecking=no "$LB_USER@$LB_HOST" \
        "sudo opensips-cli -x mi ds_list" 2>/dev/null \
        | grep -A2 "$REGION" | grep -oP 'state":\s*"\K[^"]+' | head -1 || true)

    if [[ "$STATUS" == "Inactive" || "$STATUS" == "Probing" ]]; then
        ELAPSED=$(($(date +%s) - START_T))
        echo "==> [t=${ELAPSED}s] Região $REGION marcada $STATUS no dispatcher OK"

        if [[ "$ELAPSED" -lt 90 ]]; then
            echo "==> PASS: failover detectado em ${ELAPSED}s (< 90s SLA)"
        else
            echo "==> WARN: failover demorou ${ELAPSED}s (acima do SLA de 90s)"
        fi

        echo ""
        echo "==> Próximo passo manual: rode um SIPP/INVITE e veja-o aterrissar"
        echo "    em outra região. Use tests/sipp-scenario.xml."
        echo ""
        echo "==> Para restaurar a região: $0 --restore $REGION"
        exit 0
    fi
    sleep 3
done

echo "==> FAIL: OpenSIPS não detectou queda em 90s. Verificar:"
echo "    - ds_probing_threshold no opensips.cfg"
echo "    - conectividade SG (5060/UDP) entre LB e EC2"
exit 2
