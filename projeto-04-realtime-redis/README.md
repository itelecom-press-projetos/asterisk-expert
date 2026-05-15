# projeto-04-realtime-redis

[![License: CC BY-NC 4.0](https://img.shields.io/badge/License-CC%20BY--NC%204.0-lightgrey.svg)](https://creativecommons.org/licenses/by-nc/4.0/)

Engine de **realtime backend custom** para Asterisk 22 usando **Redis**
como storage de configuração dinâmica (PJSIP `ps_endpoints`, `ps_auths`,
`ps_aors`, etc). Reduz a latência de lookup de endpoints de ~10 ms
(MySQL/ODBC) para sub-milissegundo, mantendo o mesmo `extconfig.conf`
mental model.

> Veja contexto, decisões de design e trade-offs no **Capítulo 29** do
> livro [*Asterisk 22 — Especialista*](https://itelecompress.com/livros/asterisk-expert)
> (iTelecom Press).

## Pré-requisitos

| Componente              | Versão mínima | Pacote Debian/Ubuntu          |
|-------------------------|---------------|-------------------------------|
| Asterisk (dev headers)  | 22.0          | `asterisk-dev`                |
| hiredis                 | 1.0           | `libhiredis-dev`              |
| Redis server            | 6.2           | `redis-server` (ou Docker)    |
| Docker + compose        | 24+           | `docker.io docker-compose-v2` |
| Python 3.10 + redis/pymysql | — | `pip install redis pymysql`         |

## Quickstart

```bash
# 1. Build out-of-tree (não precisa recompilar o Asterisk)
apt install libhiredis-dev asterisk-dev
make

# 2. Subir Redis 7-alpine + Asterisk 22
docker compose up -d

# 3. Popular Redis com 3 endpoints fake
./scripts/migrate-from-mysql.py --seed --redis-host localhost

# 4. Smoke test
./tests/smoke.sh
```

Instalação local (sem Docker):

```bash
make && sudo make install
sudo asterisk -rx "module load res_config_redis.so"
sudo asterisk -rx "pjsip reload"
sudo asterisk -rx "redis stats"
```

## Arquitetura

```
┌─────────────┐  INVITE 1001       ┌──────────────┐
│ chan_pjsip  │───────────────────▶│   Sorcery    │
└─────────────┘                    └──────┬───────┘
                                          │ ast_load_realtime("ps_endpoints", "id", "1001")
                                          ▼
                                   ┌──────────────┐
                                   │ Realtime core│
                                   │  (config.c)  │
                                   └──────┬───────┘
                          extconfig.conf  │  ps_endpoints → redis,asterisk-cluster
                                          ▼
                            ┌──────────────────────────┐
                            │   res_config_redis.so    │
                            │  thread-local pool:      │
                            │   1 redisContext/thread  │
                            └─────────────┬────────────┘
                                          │ TCP 6379
                                          ▼
                                  HGETALL pjsip:endpoints:1001
                                  → field=col, value=val (PJSIP variables)
```

## Configuração

**1. `etc/asterisk/res_config_redis.conf`** — host/port/db/password e timeouts.

| Chave                 | Default       | Descrição                            |
|-----------------------|---------------|--------------------------------------|
| `host`                | `127.0.0.1`   | Master Redis (Sentinel: aponte VIP)  |
| `port`                | `6379`        | Porta TCP                            |
| `db`                  | `0`           | Database lógico (stand-alone)        |
| `password`            | —             | AUTH; vazio = sem senha              |
| `prefix`              | `pjsip`       | Prefixo de keys                      |
| `connect_timeout_ms`  | `1500`        | Handshake TCP+AUTH                   |
| `command_timeout_ms`  | `500`         | Por comando (HGETALL/HSET)           |
| `pool_size`           | `16`          | Hint (pool real é thread-local)      |

**2. `etc/asterisk/extconfig.conf`** — roteia famílias para o engine `redis`:

```ini
[settings]
ps_endpoints     => redis,asterisk-cluster
ps_auths         => redis,asterisk-cluster
ps_aors          => redis,asterisk-cluster
ps_contacts      => redis,asterisk-cluster
```

**3. `etc/asterisk/sorcery.conf`** — diz ao PJSIP para usar realtime:

```ini
[res_pjsip]
endpoint = realtime,ps_endpoints
auth     = realtime,ps_auths
aor      = realtime,ps_aors
```

## Schema Redis

Cada linha realtime vira um **Hash** com fields = colunas:

```
pjsip:endpoints:1001   HASH   id, transport, aors, auth, context, allow, ...
pjsip:auths:auth1001   HASH   id, auth_type, username, password
pjsip:aors:1001        HASH   id, max_contacts, qualify_frequency
pjsip:contacts:<id>    HASH   gerenciado pelo registrar (não migrar manual)
```

Multi-tenant: prefixe — `pjsip:tenant42:endpoints:1001`.

## Popular o Redis

**Modo seed (sem MySQL, 3 endpoints fake para dev/test):**

```bash
./scripts/migrate-from-mysql.py --seed
```

**Modo migração (lê MySQL realtime existente):**

```bash
./scripts/migrate-from-mysql.py \
    --mysql-host db.local --mysql-user asterisk --mysql-password '***' \
    --mysql-db asterisk \
    --redis-host redis.local
```

Migra `ps_endpoints`, `ps_auths`, `ps_aors`, `ps_contacts`,
`ps_endpoint_id_ips`, `ps_registrations`. Idempotente — re-rodar
sobrescreve via `HSET`.

## Troubleshooting

| Sintoma | Causa provável | Fix |
|---------|---------------|-----|
| `pjsip show endpoint 1001` vazio | Engine não registrado | `module load res_config_redis.so` |
| `redis stats` mostra `lookups err` crescendo | Redis offline ou timeout | Verifique `redis-cli ping`, ajuste `command_timeout_ms` |
| Endpoint some sozinho do PJSIP | Você setou `EXPIRE` na key | **NUNCA** use TTL em `pjsip:endpoints:*` — TTL só em `contacts` |
| Reconnects subindo no `redis stats` | Rede ou Redis sob pressão | Cheque `INFO clients`, `INFO stats` no Redis |
| `HSET` funciona, lookup ainda falha | Sorcery cache | `pjsip reload` força re-busca |
| Mudou config mas Asterisk não percebeu | Reload parcial | `module reload res_config_redis.so` |

## Persistence vs Realtime — atenção

Asterisk realtime assume que o storage é **autoritativo e durável** (a
tabela é "fonte da verdade"). Redis em modo default (`appendfsync no`
ou sem AOF) é volátil — uma queda do nó perde writes recentes. Para
realtime em produção, configure **sempre**:

```
appendonly yes
appendfsync everysec      # perde no máximo 1 segundo em crash
save 300 10               # snapshot RDB a cada 5 min como backup
maxmemory-policy noeviction  # NUNCA evict — endpoint evict = chamada caída
```

`noeviction` é crítico: políticas como `allkeys-lru` podem **deletar
endpoints sob pressão de memória**, causando outage silencioso.

## License

CC BY-NC 4.0 — uso pessoal e educacional. Para uso comercial, contate
contato@itelecompress.com.

Saiba mais em [*Asterisk 22 — Especialista*](https://itelecompress.com/livros/asterisk-expert)
— Capítulo 29 cobre o desenho completo deste engine.
