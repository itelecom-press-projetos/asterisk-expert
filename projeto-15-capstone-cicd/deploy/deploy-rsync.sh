#!/usr/bin/env bash
#
# deploy-rsync.sh - Deploy do app_capstone.so para hosts Asterisk via rsync
#
# Uso:
#   ./deploy/deploy-rsync.sh user@host1.exemplo.com user@host2.exemplo.com
#
# Pre-requisitos:
#   - chave SSH propagada (ssh-copy-id)
#   - sudo NOPASSWD para 'asterisk' no host alvo (ou rodar como root)
#
# Estrategia: copia .so, faz backup da versao anterior em
# /var/backups/capstone/, faz module reload, valida via core ping.
set -euo pipefail

SO="src/app_capstone.so"
REMOTE_MODDIR="/usr/lib/asterisk/modules"
BACKUP_DIR="/var/backups/capstone"

if [[ ! -f "$SO" ]]; then
    echo "FATAL: $SO nao existe - rode 'make -C src' antes."
    exit 1
fi

if [[ $# -lt 1 ]]; then
    echo "Uso: $0 user@host1 [user@host2 ...]"
    exit 1
fi

VERSION=$(date -u +%Y%m%d-%H%M%S)
echo "==> deploy version=$VERSION para $# host(s)"

for HOST in "$@"; do
    echo
    echo "==> [$HOST] iniciando"

    # 1. backup
    ssh "$HOST" "sudo mkdir -p $BACKUP_DIR && \
                  sudo cp -p $REMOTE_MODDIR/app_capstone.so \
                             $BACKUP_DIR/app_capstone-\$(date -u +%Y%m%d-%H%M%S).so \
                             2>/dev/null || true"

    # 2. rsync com --checksum para evitar copia se ja igual
    echo "==> [$HOST] rsync"
    rsync --checksum --progress \
          -e ssh \
          "$SO" \
          "$HOST:/tmp/app_capstone.so"

    # 3. mover para moddir + reload
    ssh "$HOST" "sudo install -m 0644 /tmp/app_capstone.so \
                                       $REMOTE_MODDIR/app_capstone.so && \
                  sudo asterisk -rx 'module reload app_capstone.so'"

    # 4. validar
    if ssh "$HOST" "sudo asterisk -rx 'module show like capstone'" \
         | grep -q 'app_capstone.so.*Running'; then
        echo "==> [$HOST] OK"
    else
        echo "==> [$HOST] FALHOU - investigue manualmente"
        exit 1
    fi
done

echo
echo "==> SUCCESS: $# host(s) atualizados para $VERSION"
echo "==> Rollback: ssh <host>; ls $BACKUP_DIR; sudo cp <backup> $REMOTE_MODDIR/"
