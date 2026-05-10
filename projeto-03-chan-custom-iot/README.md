# projeto-03-chan-custom-iot

[![CI](https://github.com/itelecom-press-projetos/asterisk-expert/actions/workflows/ci.yml/badge.svg)](https://github.com/itelecom-press-projetos/asterisk-expert/actions)
[![License: CC BY-NC 4.0](https://img.shields.io/badge/License-CC%20BY--NC%204.0-lightgrey.svg)](https://creativecommons.org/licenses/by-nc/4.0/)

Channel driver custom (`chan_custom.so`) para Asterisk 22 que aceita
endpoints IoT via **WebSocket binary frames** — alternativa enxuta a
`chan_pjsip` quando o protocolo não é SIP.

> Veja contexto, decisões de design e trade-offs no **Capítulo 28** do
> livro [*Asterisk 22 — Especialista*](https://itelecompress.com/livros/asterisk-expert)
> (iTelecom Press).

## Pré-requisitos

| Componente              | Versão mínima | Pacote Debian/Ubuntu       |
|-------------------------|---------------|----------------------------|
| Asterisk (dev headers)  | 22.0          | `asterisk-dev`             |
| libwebsockets           | 4.3           | `libwebsockets-dev`        |
| OpenSSL                 | 3.0           | `libssl-dev`               |
| pkg-config              | 0.29          | `pkg-config`               |
| Docker + compose        | 24+           | `docker.io docker-compose-v2` |

## Quickstart

```bash
# 1. Build out-of-tree
make

# 2. Subir Asterisk 22 com módulo + nginx servindo o cliente JS
docker compose up -d

# 3. Abrir no browser
open https://localhost:8443/test.html

# 4. (Opcional) rodar smoke test integrado
./tests/integration.sh
# Saída esperada: OK: peer registered + call setup + audio bridge
```

Build local sem Docker:
```bash
make && sudo make install
sudo asterisk -rx "module load chan_custom.so"
sudo asterisk -rx "core show channeltypes" | grep Custom
```

## Arquitetura resumida

```
device IoT (browser/firmware)
        │
        │ WSS :8089/iot
        ▼
┌───────────────────────────────┐
│  chan_custom.so (Asterisk 22) │
│  ┌──────────┐  ┌──────────┐   │
│  │ libws    │  │ tech     │   │
│  │ thread   │─▶│ callbacks│   │
│  └──────────┘  └────┬─────┘   │
└─────────────────────┼─────────┘
                      │ ast_queue_frame
                      ▼
              Asterisk core / dialplan
                      │
                      ▼
              Dial(SIP/100) → ramal
```

## Estrutura

```
projeto-03-chan-custom-iot/
├── Makefile
├── README.md
├── docker-compose.yml
├── src/
│   ├── chan_custom.c          # Implementação principal (~250L)
│   └── chan_custom.h
├── etc/
│   └── chan_custom.conf
├── client-js/
│   └── test.html              # Cliente browser (Web Audio API)
└── tests/
    └── integration.sh
```

## Configuração mínima

Adicione ao `/etc/asterisk/extensions.conf`:

```ini
[from-iot]
exten => 100,1,NoOp(Chamada vinda do IoT peer ${CALLERID(num)})
 same => n,Dial(PJSIP/100,30)
 same => n,Hangup()
```

E no `/etc/asterisk/chan_custom.conf` (template em `etc/`):

```ini
[general]
listen_port = 8089
tls_cert    = /etc/asterisk/keys/server.crt
tls_key     = /etc/asterisk/keys/server.key

[auth]
shared_secret = s3cret-token-trocar-em-prod
```

## Licenciamento

Código sob CC BY-NC 4.0. Uso comercial requer licença separada — veja `LICENSE`
no repositório raiz.
