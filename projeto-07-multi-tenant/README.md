# projeto-07-multi-tenant

[![License: CC BY-NC 4.0](https://img.shields.io/badge/License-CC%20BY--NC%204.0-lightgrey.svg)](https://creativecommons.org/licenses/by-nc/4.0/)

Esqueleto multi-tenant single-instance para Asterisk 22: **3 tenants
(acme, contoso, initech)** rodando na mesma instancia com isolamento
total em sinalizacao, dialplan, CDR, gravacoes e logs.

> Veja contexto, decisoes de design e trade-offs no **Capitulo 32** do
> livro [*Asterisk 22 — Especialista*](https://itelecompress.com/livros/asterisk-expert)
> (iTelecom Press).

## Pre-requisitos

| Componente              | Versao minima | Pacote Debian/Ubuntu       |
|-------------------------|---------------|----------------------------|
| Asterisk 22             | 22.0          | `asterisk asterisk-modules`|
| Postgres                | 16            | `postgresql-16`            |
| Docker + compose        | 24+           | `docker.io docker-compose-v2` |
| sip-tester (sipp)       | 3.6+          | `sip-tester`               |
| psql client             | 14+           | `postgresql-client`        |
| cgroup-tools (opcional) | 2.0+          | `cgroup-tools`             |
| kernel (para cgroups v2)| 5.2+          | —                          |

## Quickstart

```bash
# 1. Sobe Asterisk 22 + Postgres 16 + nginx-rtmp
docker compose up -d

# 2. Aplica schema (cria tabela cdr + views + roles)
docker compose exec -T postgres psql -U postgres \
    -f /docker-entrypoint-initdb.d/00-schema.sql

# 3. (Re)provisiona tenants — idempotente, ok rodar varias vezes
./scripts/provision-tenant.sh acme    100 5 5070
./scripts/provision-tenant.sh contoso 200 5 5071
./scripts/provision-tenant.sh initech 300 5 5072

# 4. (Opcional, host bare-metal) — limites por cgroup
sudo ./cgroups/install-cgroups.sh

# 5. Smoke test do isolamento (SIPp em paralelo)
./tests/multi-tenant-isolation.sh
# Saida esperada: RESULTADO: 8 PASS, 0 FAIL
```

## Arquitetura resumida

```
                ┌─────────────────────────────────────────────┐
                │  Asterisk 22 (single instance)              │
                │                                             │
                │  transport-tenant-acme    UDP :5070         │
                │  transport-tenant-contoso UDP :5071         │
                │  transport-tenant-initech UDP :5072         │
                │                                             │
                │  Dialplan:                                  │
                │    [acme-internal]    [contoso-internal]    │
                │    [initech-internal]                       │
                │    (sem includes cross-tenant)              │
                │                                             │
                │  set_var = TENANT_ID=<tenant>               │
                │  accountcode = <tenant>                     │
                └────┬─────────────┬────────────┬─────────────┘
                     │             │            │
                     ▼             ▼            ▼
              ┌────────────┐  ┌─────────┐  ┌───────────┐
              │ Postgres   │  │ /var/   │  │ /var/log/ │
              │ cdr (1tab) │  │ spool/  │  │ asterisk/ │
              │ + cdr_acme │  │ recor-  │  │  <tenant> │
              │ + cdr_*    │  │ dings/  │  │  /full    │
              │ + roles    │  │ <tenant>│  │           │
              └────────────┘  └─────────┘  └───────────┘
```

## Estrutura

```
projeto-07-multi-tenant/
├── README.md
├── docker-compose.yml
├── etc/
│   ├── pjsip.conf                    # 3 tenants, templates + 5 endpoints each
│   ├── extensions.conf               # contexts isolados, sub-call-handling
│   ├── cdr.conf                      # CDR engine
│   └── cdr_pgsql.conf                # backend Postgres (1 tabela cdr)
├── scripts/
│   ├── schema.sql                    # CREATE cdr + cdr_<tenant> views + roles
│   ├── provision-tenant.sh           # idempotente: add tenant
│   └── destroy-tenant.sh             # idempotente: remove tenant
├── cgroups/
│   ├── asterisk-tenant.slice         # slice systemd pai (cgroups v2)
│   └── install-cgroups.sh            # cria filhos por tenant + cgclassify
└── tests/
    ├── multi-tenant-isolation.sh     # smoke parallel SIPp 60s + assertions
    ├── sipp-acme.xml                 # UAC scenario para porta 5070
    └── sipp-contoso.xml              # UAC scenario para porta 5071
```

## Configuracao por tenant — o que muda

| Recurso          | acme              | contoso           | initech           |
|------------------|-------------------|-------------------|-------------------|
| Tier             | premium           | standard          | free              |
| Porta SIP UDP    | 5070              | 5071              | 5072              |
| Codecs           | opus,g722,ulaw,alaw | g722,ulaw,alaw  | ulaw,alaw         |
| Ramais           | 100..104          | 200..204          | 300..304          |
| Context dialplan | `acme-internal`   | `contoso-internal`| `initech-internal`|
| CPU (cgroup)     | 400%              | 200%              | 100%              |
| Memoria (cgroup) | 4G                | 2G                | 1G                |
| View Postgres    | `cdr_acme`        | `cdr_contoso`     | `cdr_initech`     |
| Role Postgres    | `cdr_reader_acme` | `cdr_reader_contoso` | `cdr_reader_initech` |

## Provisionamento — add/remove

```bash
# Tenant novo
./scripts/provision-tenant.sh foobar 400 5
#   1. acrescenta blocos em pjsip.conf + extensions.conf
#   2. cria view cdr_foobar + role cdr_reader_foobar no Postgres
#   3. mkdir /var/log/asterisk/foobar /var/spool/asterisk/recordings/foobar
#   4. asterisk -rx 'pjsip reload && dialplan reload'

# Remover tenant (preserva CDR historico)
./scripts/destroy-tenant.sh foobar

# Remover tenant + dados em disco (LGPD)
PURGE_DATA=1 ./scripts/destroy-tenant.sh foobar
#   gera tar.gz em /tmp/tenant-foobar-<timestamp>.tar.gz e apaga.
#   Para apagar linhas da tabela cdr, rode manual:
#     DELETE FROM cdr WHERE tenant_id = 'foobar';
```

## Validacao do isolamento — o que o teste prova

`tests/multi-tenant-isolation.sh` dispara SIPp em paralelo (60s) e valida:

| Assercao | Significado |
|----------|-------------|
| A | `cdr_acme` so' retorna `tenant_id='acme'`; reader_acme nao le' `cdr_contoso`. |
| B | `cdr_contoso` analogo — reader_contoso nao le' `cdr_acme`. |
| C | Gravacoes vivem em `recordings/<tenant>/`; sem cross-paths. Diretorio chmod 700. |
| D | `/var/log/asterisk/<tenant>/full` nao referencia outros tenants. |
| E | Tentativas cross-tenant (acme disca 200) aparecem como `BLOCKED cross-tenant` no log do tenant **origem**, nunca chegam ao tenant alvo. |

## Troubleshooting

### `cgroups precisa kernel >= 5.2`

Verifique:
```bash
uname -r                  # esperado >= 5.2
mount | grep cgroup2      # /sys/fs/cgroup tipo cgroup2
```

Em Debian 10 / CentOS 7, voce esta em cgroups v1 — use o fallback:
```bash
# Criar grupo manualmente em v1
sudo cgcreate -g cpu,memory:asterisk-tenant-acme
sudo cgset -r cpu.cfs_quota_us=200000 asterisk-tenant-acme
sudo cgset -r memory.limit_in_bytes=2G asterisk-tenant-acme
sudo cgclassify -g cpu,memory:asterisk-tenant-acme $(pgrep asterisk)
```

### `Postgres pool config`

O Asterisk 22 abre **1 conexao por canal ativo** com `cdr_pgsql` se nao
houver pool. Em alta concorrencia (>500 calls/s), o Postgres satura
`max_connections` (default 100). Solucoes:

1. Aumentar `max_connections` para 500+ em `postgresql.conf`.
2. Usar **PgBouncer** em modo `transaction` na frente — Asterisk fala
   com PgBouncer:6432, PgBouncer multiplexa contra Postgres:5432.
3. Migrar para `cdr_adaptive_odbc` com pool nativo (mais complexo de
   configurar mas com pool oficial).

Recomendacao: PgBouncer + 200 max_connections.

### `BLOCKED cross-tenant` nao aparece no log

Verifique:
- `logger.conf` esta gravando em `/var/log/asterisk/<tenant>/full`?
- O dialplan tem os patterns `_2XX`, `_3XX` etc. em **cada context** de
  tenant que NAO podem ser destinos validos? (Ver `extensions.conf`.)
- `asterisk -rvvvvv` durante o teste mostra o `BLOCKED`?

### `View Postgres retorna 0 rows`

A view depende de `tenant_id` na coluna `cdr`. Verifique se o dialplan
chama `Set(CDR(tenant_id)=<tenant>)` — sem isso, o `cdr_pgsql` grava
mas a coluna fica vazia. O grep:
```bash
grep -nE 'Set\(CDR\(tenant_id\)=' etc/extensions.conf
```
deve retornar 1+ linhas por context de tenant.

### Auditoria — checar ausencia de include cross-tenant

```bash
# Esta regra DEVE retornar zero linhas:
grep -nE '^include\s*=>' etc/extensions.conf | grep -iE 'tenant|acme|contoso|initech'
```

Se retornar algo, **e' bug critico** — significa que um context de
tenant inclui outro, vazando dialplan. Apague o `include` antes de
subir para producao.

## Licenciamento

Codigo sob **CC BY-NC 4.0**. Uso comercial requer licenca separada — veja
`LICENSE` no repositorio raiz.

Capitulo de referencia: **Capitulo 32 — Multi-tenant: 1 Asterisk, N
empresas, isolamento total** em
[*Asterisk 22 — Especialista*](https://itelecompress.com/livros/asterisk-expert).
