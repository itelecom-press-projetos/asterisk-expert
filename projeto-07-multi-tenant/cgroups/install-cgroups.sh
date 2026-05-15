#!/usr/bin/env bash
# =====================================================================
# install-cgroups.sh — instala slices systemd por tenant e vincula PIDs.
#
# Premissas:
#   - kernel >= 5.2 (cgroups v2 unified hierarchy)
#   - systemd >= 244 (CPUQuota/MemoryMax em slice unit)
#   - libcgroup-tools (cgclassify) — opcional, mas recomendado
#
# Para distros mais antigas (Debian 10, CentOS 7), o caminho e' cgroup v1
# + /sys/fs/cgroup/asterisk-tenant-<id>/tasks. Ver README troubleshooting.
#
# Uso:
#   sudo ./cgroups/install-cgroups.sh                # instala todos
#   sudo TENANTS="acme contoso" ./cgroups/install-cgroups.sh
# =====================================================================

set -euo pipefail

if [[ "$EUID" -ne 0 ]]; then
    echo "Rode com sudo (precisa criar units em /etc/systemd/system/)" >&2
    exit 1
fi

TENANTS="${TENANTS:-acme contoso initech}"
SLICE_DIR="/etc/systemd/system"
SRC_PARENT="$(dirname "$0")/asterisk-tenant.slice"

# ---------------------------------------------------------------------
# 1) Instalar dependencias
# ---------------------------------------------------------------------
if ! command -v cgclassify >/dev/null 2>&1; then
    echo "==> instalando libcgroup-tools (cgroup-tools)"
    if command -v apt-get >/dev/null 2>&1; then
        apt-get update && apt-get install -y cgroup-tools
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y libcgroup-tools
    else
        echo "    [warn] gerenciador de pacotes nao reconhecido — instale manual."
    fi
fi

# ---------------------------------------------------------------------
# 2) Slice pai
# ---------------------------------------------------------------------
echo "==> instalando ${SLICE_DIR}/asterisk-tenant.slice"
install -m 0644 "$SRC_PARENT" "${SLICE_DIR}/asterisk-tenant.slice"

# ---------------------------------------------------------------------
# 3) Slice filha por tenant
# ---------------------------------------------------------------------
for TID in $TENANTS; do
    if ! [[ "$TID" =~ ^[a-z0-9-]{3,32}$ ]]; then
        echo "    [skip] TENANT_ID invalido: $TID" >&2
        continue
    fi

    CHILD="${SLICE_DIR}/asterisk-tenant-${TID}.slice"
    echo "==> gerando ${CHILD}"

    # Default tiers:
    case "$TID" in
        acme)    CPU="400%"; MEM="4G";  TASKS="2048" ;;  # premium
        contoso) CPU="200%"; MEM="2G";  TASKS="1024" ;;  # standard
        initech) CPU="100%"; MEM="1G";  TASKS="512"  ;;  # free
        *)       CPU="200%"; MEM="2G";  TASKS="1024" ;;
    esac

    cat > "$CHILD" <<EOF
[Unit]
Description=Asterisk slice — tenant ${TID}
Before=slices.target
DefaultDependencies=no

[Slice]
Slice=asterisk-tenant.slice
CPUAccounting=yes
MemoryAccounting=yes
IOAccounting=yes
TasksAccounting=yes

CPUQuota=${CPU}
MemoryMax=${MEM}
TasksMax=${TASKS}

# Hardening leve — restringe escrita fora do esperado.
ProtectSystem=full
ProtectHome=yes
EOF
done

# ---------------------------------------------------------------------
# 4) Reload + start
# ---------------------------------------------------------------------
echo "==> systemctl daemon-reload"
systemctl daemon-reload

for TID in $TENANTS; do
    systemctl start "asterisk-tenant-${TID}.slice" || true
    echo "    [up] asterisk-tenant-${TID}.slice"
done

# ---------------------------------------------------------------------
# 5) Vincular PIDs do Asterisk a' slice certa.
#
# Heuristica: Asterisk tem 1 processo unico que serve TODOS os tenants
# (single-instance). Para isolar recursos por tenant precisamos de uma
# das estrategias abaixo — escolha conforme o cenario:
#
#  (a) ABT-based:    multiplos workers Asterisk com chan_pjsip transport
#                    em portas distintas + cgclassify por PID worker.
#                    Funciona se voce roda 1 Asterisk por tenant
#                    (modelo "1 instance per tenant").
#
#  (b) thread-based: Asterisk gera 1 thread por canal; cgroups v2 com
#                    cgroup.threads pode classificar threads.
#                    Funciona em kernel >= 4.14, mas o mapeamento
#                    thread -> tenant precisa ser feito via app
#                    auxiliar (cap. 32 trata isso fora-escopo).
#
#  (c) SBC-based:    enforce rate/concurrency no SBC (Kamailio) ANTES
#                    do INVITE chegar ao Asterisk. Mais simples,
#                    cobre o caso 95%. Recomendado no livro.
#
# Aqui colocamos o esqueleto (a) para tenants que rodam em proc isolado.
# ---------------------------------------------------------------------
echo "==> dica: para isolar PIDs por tenant, rode (modelo (a)):"
for TID in $TENANTS; do
    echo "    cgclassify -g cpu,memory:asterisk-tenant-${TID}.slice \$(pgrep -f 'asterisk.*tenant=${TID}')"
done

echo "==> cgroups instalados. Verifique com: systemctl status asterisk-tenant.slice"
