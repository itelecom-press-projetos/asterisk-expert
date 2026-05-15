# projeto-15-capstone-cicd

[![CI](https://github.com/itelecom-press-projetos/asterisk-expert/actions/workflows/ci.yml/badge.svg)](https://github.com/itelecom-press-projetos/asterisk-expert/actions)
[![License: CC BY-NC 4.0](https://img.shields.io/badge/License-CC%20BY--NC%204.0-lightgrey.svg)](https://creativecommons.org/licenses/by-nc/4.0/)

**Capstone** do livro [*Asterisk 22 — Especialista*](https://itelecompress.com/livros/asterisk-expert)
da [iTelecom Press](https://itelecompress.com). Reúne, num único projeto
executável, todo o ciclo industrial discutido no **Capítulo 40**:

- Módulo nativo único (`app_capstone.so`) com uma **aplicação de dialplan**
  (`Capstone(playback,...)`) **e** uma **função custom** (`CAPSTONE(metric)`)
- Bridge **ARI customizada** em FastAPI: `POST /capstone/playback/{channel}`
  + consumidor de eventos Stasis via WebSocket
- Pipeline **GitHub Actions** com matrix Asterisk 22 + 21, lint, build,
  smoke test em container e release semântico
- Três estratégias de **deploy**: `rsync`, pacote `.deb`, imagem OCI
- **Observabilidade** Prometheus com regras de alerta prontas

> Contexto completo, arquitetura e decisões de design no **Capítulo 40** do
> livro. Este repositório é a parte executável.

## Arquitetura (TL;DR)

```
        ┌─────────────────────────────────────────────────────────┐
        │            Asterisk 22 + app_capstone.so                │
        │   ┌──────────────┐  ┌──────────────┐  ┌──────────────┐  │
        │   │ App Capstone │  │ Func CAPSTONE│  │ CLI capstone │  │
        │   │   playback   │  │  metrics     │  │  show stats  │  │
        │   └──────┬───────┘  └──────────────┘  └──────────────┘  │
        │          │ stasis_publish "capstone:events"             │
        └──────────┼─────────────────────────────────────────────┘
                   │ res_ari WebSocket
                   ▼
        ┌─────────────────────────────────────────────────────────┐
        │           handler.py (FastAPI + aioari)                 │
        │   POST /capstone/playback/{ch}  ──►  client.channels.play│
        │   /metrics  (Prometheus)        /healthz                │
        └─────────────────────────────────────────────────────────┘
```

## Pré-requisitos

| Componente              | Versão mínima | Pacote Debian/Ubuntu                |
|-------------------------|---------------|--------------------------------------|
| Asterisk (dev headers)  | 22.0          | `asterisk-dev`                       |
| Python                  | 3.10          | `python3 python3-pip`                |
| Docker + compose        | 24+           | `docker.io docker-compose-v2`        |
| cppcheck (lint)         | 2.7           | `cppcheck`                           |
| SIPp (load test)        | 3.6           | `sip-tester`                         |
| rasterisk (smoke)       | incluso       | (vem com `asterisk`)                 |

## Quickstart

```bash
# 1. build do .so + lint
make build && make lint

# 2. stack completa local: Asterisk + handler + Prometheus
make docker

# 3. smoke test (CI roda o mesmo script)
make smoke

# 4. teardown
make docker-down
```

Validações rápidas após `make docker`:

```bash
curl http://localhost:8000/healthz
# {"status":"ok","ari_connected":true}

curl -X POST http://localhost:8000/capstone/playback/SIP-100-00abc \
  -H 'Content-Type: application/json' \
  -d '{"defaultPrompt":"welcome","fallbackPrompt":"vm-goodbye"}'
```

## Fluxo dev → CI → deploy

```
[dev local]                      [GH Actions]                  [produção]
git push  ────────────────►  lint → build matrix ─────►  rsync hosts
                              ↳ smoke test                .deb apt install
                              ↳ artifact .so              docker pull tag
                              ↳ release semantic          k8s rollout
```

A pipeline tem **três gates obrigatórios** antes do release:

1. **lint** — cppcheck + flake8 (falha hard com `--error-exitcode=2`)
2. **build matrix** — gcc out-of-tree contra Asterisk 22 **e** 21
3. **smoke** — rasterisk carrega `.so`, `originate`, valida counters

Apenas commits que passam todos os três geram artefato e (em `main`) imagem
OCI/`.deb`. Tags `v*` disparam `release.yml` com semantic-release.

## Estratégias de deploy disponíveis

| Estratégia | Comando                                          | Quando preferir              |
|------------|--------------------------------------------------|------------------------------|
| rsync      | `./deploy/deploy-rsync.sh user@host1 user@host2` | 1–3 hosts, sem orquestrador  |
| `.deb`     | `apt install asterisk-modules-capstone`          | frota Debian/Ubuntu via Apt  |
| OCI/Docker | `docker pull ghcr.io/.../capstone:vX.Y.Z`        | já em K8s/Nomad/compose      |

Todas as três são geradas pelo `release.yml`. Você escolhe qual usar — não
precisa adotar Docker se sua operação não usa.

## Métricas e alertas

O handler expõe `/metrics` (Prometheus):

- `capstone_playback_total{decision="..."}` — counter por decisão
- `capstone_playback_seconds_bucket` — histogram p50/p95/p99
- `capstone_calls_total` / `capstone_calls_error` — exportados via funcão
  `CAPSTONE()` lida pelo `asterisk_exporter`

Regras de alerta em `prometheus/rules.yml`:

- `CapstoneErrorRate` — erro > 1% por 5 min (warning)
- `CapstonePlaybackSlow` — p99 > 500 ms por 10 min (warning)
- `CapstoneHandlerDown` — handler ausente por 1 min (critical)

## Playbook de incidente

Quando o alerta `CapstoneErrorRate` dispara, três comandos resolvem 80% dos
casos:

```bash
# 1. handler está vivo?
curl http://capstone-handler:8000/healthz

# 2. módulo carregado e healthy no Asterisk?
asterisk -rx 'module show like capstone'
asterisk -rx 'capstone show stats'

# 3. log do módulo dos últimos 100 eventos
grep 'Capstone:' /var/log/asterisk/full | tail -100
```

Se for problema do handler: `docker compose restart handler`. Se for o
módulo: `asterisk -rx 'module reload app_capstone.so'`. Se ambos OK e
erro persiste: o módulo está vendo argumentos inválidos no dialplan —
inspecionar `CAPSTONE(error_rate)` em runtime e o `extensions.conf`.

## Troubleshooting

| Sintoma                                | Causa provável                                  |
|----------------------------------------|--------------------------------------------------|
| `module load`: *Symbol not found*      | `AST_MODULE_SELF_SYM` ausente — recompilar      |
| `Declined` no boot                     | `res_stasis` ainda não carregado — checar `load_pri` |
| `capstone show stats` zero apos call   | dialplan não chama a app — `dialplan show`      |
| `CAPSTONE()` retorna vazio             | métrica desconhecida — ver `core show function` |
| Handler `503` no playback              | Asterisk fora — `core ping` no container        |

## Licença

- **Código** (`src/`, `ari/`, scripts): **CC BY-NC 4.0** — uso pessoal e
  educacional livre, uso comercial requer licença iTelecom Press
- O **Asterisk** referenciado é GPL-2.0 (não distribuído neste repo)

## Agradecimentos

A leitores que reportaram bugs e melhorias nos 14 projetos anteriores —
suas issues moldaram o que virou este capstone. Em especial à comunidade
brasileira de telecom, sempre primeira a achar os edge cases.

E ao Mark Spencer, criador original do Asterisk: 25 anos depois, ainda é
o software open-source mais completo da telefonia. Sem o trabalho dele
e da comunidade Digium/Sangoma, não haveria livro.

---

**Veja também:**
- Capítulo 40 do livro (contexto completo)
- Apêndices A–E (referências rápidas de API)
- [github.com/itelecom-press-projetos/asterisk-expert](https://github.com/itelecom-press-projetos/asterisk-expert)
  — todos os 15 projetos do livro

**Comprou o livro?** Você apoia produção de conteúdo técnico em português.
Obrigado.
