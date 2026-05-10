# Asterisk 22 — Projetos Práticos

Repo público com **15 projetos production-grade** que acompanham o livro
**Asterisk 22 — Especialista** ([iTelecom Press](https://itelecompress.com/livro/asterisk-expert)).

Cada projeto é uma pasta independente com código C real, Makefile, Docker
compose pra subir o stack de teste e cenários SIPp pra validação. Clone uma vez
e cada projeto roda standalone.

## Pré-requisitos gerais

- Asterisk 22 com headers de dev (`asterisk-dev`)
- GCC + make + libtool
- Docker + docker-compose v2
- SIPp (`apt install sipp` ou build do source)

## Projetos

| # | Projeto | Tema | Path |
|---|---------|------|------|
| 01 | CDR Kafka | Backend CDR custom em C, streaming pra Kafka via librdkafka | [`projeto-01-cdr-kafka/`](./projeto-01-cdr-kafka) |
| 02 | App AI IVR | Application em C + orchestrator Python (Whisper + Claude + Coqui XTTS) | [`projeto-02-app-ai-ivr/`](./projeto-02-app-ai-ivr) |
| 03 | Chan custom IoT | Channel driver via WebSocket binary frames pra dispositivos IoT | [`projeto-03-chan-custom-iot/`](./projeto-03-chan-custom-iot) |
| 04 | Realtime Redis | _(em construção)_ | — |
| 05 | Codec custom | _(em construção)_ | — |
| 06 | Geo-routing | _(em construção)_ | — |
| 07 | Multi-tenant | _(em construção)_ | — |
| 08 | IVR NLP local | _(em construção)_ | — |
| 09 | Call center mini | _(em construção)_ | — |
| 10 | ConfBridge multi-track + S3 | _(em construção)_ | — |
| 11 | Otimização softmix | _(em construção)_ | — |
| 12 | GEOIP function | _(em construção)_ | — |
| 13 | Channel leak hunting | _(em construção)_ | — |
| 14 | Otimização 5k cps | _(em construção)_ | — |
| 15 | Capstone CI/CD | _(em construção)_ | — |

## Como usar

```bash
git clone https://github.com/itelecom-press-projetos/asterisk-expert
cd asterisk-expert/projeto-01-cdr-kafka
cat README.md          # Instruções específicas do projeto
make                   # Build do módulo .so
docker-compose up      # Sobe stack de teste
./tests/smoke.sh       # Valida funcionamento
```

## Contexto e decisões de design

Cada projeto tem README próprio com **objetivo, pré-requisitos, quickstart,
troubleshoot**. As **decisões arquiteturais e trade-offs** estão explicadas
no capítulo correspondente do livro:

- Capítulo 26 → Projeto 01 (CDR Kafka)
- Capítulo 27 → Projeto 02 (App AI IVR)
- Capítulo 28 → Projeto 03 (Chan Custom IoT)
- ...
- Capítulo 40 → Projeto 15 (Capstone)

## Contribuições

PRs welcome — bug fixes, melhorias de teste, traduções. Features novas:
abrir issue antes pra discutir alinhamento com o livro.

## Licença

[CC BY-NC 4.0](./LICENSE) — uso educacional/pessoal livre. Uso comercial
direto (revenda do código como produto) requer permissão.

---

**Livro:** [Asterisk 22 — Especialista](https://itelecompress.com/livro/asterisk-expert) · iTelecom Press
