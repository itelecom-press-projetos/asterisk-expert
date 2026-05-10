# projeto-01-cdr-kafka

[![CI](https://github.com/itelecom-press-projetos/asterisk-expert/actions/workflows/ci.yml/badge.svg)](https://github.com/itelecom-press-projetos/asterisk-expert/actions)
[![License: CC BY-NC 4.0](https://img.shields.io/badge/License-CC%20BY--NC%204.0-lightgrey.svg)](https://creativecommons.org/licenses/by-nc/4.0/)

Backend de CDR para Asterisk 22 que publica cada chamada finalizada em
um topic Kafka, em JSON, de forma assíncrona via **librdkafka**.

> Veja contexto, decisões de design e trade-offs no **Capítulo 26** do
> livro [*Asterisk 22 — Especialista*](https://itelecompress.com/livros/asterisk-expert)
> (iTelecom Press).

## Pré-requisitos

| Componente              | Versão mínima | Pacote Debian/Ubuntu          |
|-------------------------|---------------|-------------------------------|
| Asterisk (dev headers)  | 22.0          | `asterisk-dev`                |
| librdkafka              | 2.3           | `librdkafka-dev`              |
| cJSON                   | 1.7           | `libcjson-dev`                |
| Docker + compose        | 24+           | `docker.io docker-compose-v2` |
| kcat (validação)        | 1.7           | `kcat`                        |

## Quickstart

```bash
# 1. Build out-of-tree (não precisa recompilar o Asterisk)
make

# 2. Subir Kafka KRaft + Asterisk 22 com o módulo carregado
docker compose up -d

# 3. Smoke test: gera 1 chamada SIPp e valida msg no topic
./tests/smoke.sh
# Saída esperada: OK: CDR publicado e schema válido
```

Build local (sem Docker): `make && sudo make install && sudo asterisk
-rx "module load cdr_kafka.so"`.

## Arquitetura

```
┌─────────────────┐   ast_cdr_register   ┌──────────────────┐
│  Asterisk core  │─────────────────────▶│  cdr_kafka_log   │
│  (chamada fim)  │                       │  (callback)      │
└─────────────────┘                       └────────┬─────────┘
                                                   │ cJSON
                                                   ▼
                                          ┌──────────────────┐
                                          │  rd_kafka_produce│
                                          │  (queue async)   │
                                          └────────┬─────────┘
                                                   │ TCP
                                                   ▼
                                          ┌──────────────────┐
                                          │  Kafka topic     │
                                          │  asterisk.cdrs   │
                                          └──────────────────┘
```

## Configuration — `etc/cdr_kafka.conf`

| Chave          | Default              | Descrição                          |
|----------------|----------------------|------------------------------------|
| `enabled`      | `yes`                | Liga/desliga o backend             |
| `brokers`      | —                    | Lista CSV `host:port,host:port`    |
| `topic`        | `asterisk.cdrs`      | Topic de destino                   |
| `batch_ms`     | `100`                | `queue.buffering.max.ms`           |
| `compression`  | `snappy`             | `snappy`/`lz4`/`zstd`/`none`       |
| `acks`         | `1`                  | `0` (fast), `1`, `all` (durable)   |

Reload em runtime: `asterisk -rx "module reload cdr_kafka.so"`.

## Troubleshooting

| Sintoma                                          | Causa provável                  | Fix                                    |
|--------------------------------------------------|---------------------------------|----------------------------------------|
| `cdr kafka stats` mostra `Queue len` crescendo  | Broker offline ou lento         | Verifique conectividade TCP/9092       |
| Nada chega ao topic                              | Backend não registrado          | `core show cdr backends` deve listar   |
| Erros `dr_msg_cb`: `Unknown topic`               | Topic não existe + auto.create off | Crie com `kafka-topics.sh --create`  |
| Memória crescendo lentamente                     | `MSG_F_FREE` ausente em produce | Confira flag em `cdr_kafka.c`          |
| Build falha: `asterisk/cdr.h: No such file`      | `asterisk-dev` não instalado    | `apt install asterisk-dev`             |

## License

CC BY-NC 4.0 — uso pessoal e educacional. Para uso comercial, contate
contato@itelecompress.com.
