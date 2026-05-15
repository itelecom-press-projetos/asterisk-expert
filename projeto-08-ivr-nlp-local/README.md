# Projeto 08 — IVR Inteligente NLP Local

> Código complementar do livro **Asterisk 22 Especialista**
> ([iTelecom Press](https://itelecompress.com)).
> Licença: **CC BY-NC 4.0** — uso não-comercial. Compre o livro para
> licença comercial.

URA voz-only com ASR + NLU 100% local: o áudio do chamador nunca sai
do host. Pipeline Whisper.cpp + spaCy + Piper acoplado ao Asterisk 22
via **ARI + Stasis** (sem AGI, sem AMI, sem cloud).

## Stack

- **Asterisk 22** com ARI habilitado em `localhost:8088`
- **Python 3.11** — handler ARI assíncrono (`asyncio` + `aiohttp`)
- **whisper.cpp** — modelo `small` quantizado q5_0 (~466 MB)
- **spaCy** `pt_core_news_sm` — lematização + matcher de keywords
- **Piper** — TTS pt-BR `faber-medium`
- **SIPp** — smoke test UAC

## Arquitetura resumida

```
SIP IN → [ivr-nlp] dialplan → Stasis(ivr-handler)
                                     │
                                     ▼ ARI HTTP+WS
                  ┌────────────────────────────────────┐
                  │  ari_ivr_handler.py (Python async) │
                  │  1. answer + play prompt           │
                  │  2. record 5s                      │
                  │  3. whisper.cpp → transcript       │
                  │  4. spaCy → intent + slots         │
                  │  5. piper → resposta.wav           │
                  │  6. play + continue (INTENT_RESULT)│
                  └────────────────────────────────────┘
                                     │
                                     ▼
                          dialplan branches por intent
                          (saldo / segunda_via / atendente / ...)
```

Detalhes de decisão de arquitetura no **Capítulo 33** do livro.

## Instalação

### 1. Pré-requisitos

- Linux x86_64 (Debian 12+ ou Ubuntu 22.04+)
- Docker 24+ e Docker Compose plugin
- 16 GB RAM, 8 vCPU (mínimo para Whisper small em CPU)
- Porta SIP 5060/UDP livre

### 2. Clonar + baixar modelos

```bash
git clone https://github.com/itelecom-press-projetos/asterisk-expert.git
cd asterisk-expert/projeto-08-ivr-nlp-local
make models       # baixa whisper small (~466 MB) e piper pt_BR (~70 MB)
```

### 3. Subir a stack

```bash
make run          # docker compose up -d
docker compose logs -f ivr-handler
```

### 4. Testar

```bash
# Gere áudio de teste (ver tests/sample-audio.wav.README)
make test         # 1 chamada SIPp → verifica logs do handler
```

## Configuração

Os exemplos `etc/*.sample` viram `/etc/asterisk/{ari,extensions}.conf`
dentro do container Asterisk. Para usar fora do compose, copie e edite.

Variáveis de ambiente do handler estão documentadas no topo de
`src/ari_ivr_handler.py`.

## Troubleshooting

### Modelo Whisper não baixa (HTTP 403/timeout)

HuggingFace eventualmente rate-limita. Alternativas:

```bash
# Mirror via wget com retry
wget --tries=5 --waitretry=10 \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_0.bin \
  -O models/ggml-small-q5_0.bin
```

Ou baixe manualmente do release oficial em
`github.com/ggerganov/whisper.cpp/releases`.

### ARI Auth falhou (401 no log do handler)

- Senha em `etc/ari.conf.sample` não bate com `ARI_PASS` no compose.
  Edite os dois para o mesmo valor e `docker compose restart`.
- Em produção, **nunca** deixe `ivr-secret` — gere com `openssl rand
  -base64 32`.

### Whisper roda lento (> 1s por inferência)

- Verifique `docker stats` — handler está com CPU < 100%? Faltam threads.
- Confirme `OMP_NUM_THREADS=8` no environment do compose.
- Confirme que o binário `whisper-cli` tem suporte a AVX2:
  `whisper-cli --help | grep -i avx`. Sem AVX2, latência triplica.
- Em VPS noisy, p99 estoura. Mover para bare-metal ou GPU.

### Recording vazio / handler não acha o WAV

- Asterisk peer com `directmedia=yes`? O RTP não passa pelo PBX e
  `record` falha silenciosamente. Force `directmedia=no` no peer.
- Verifique permissões de `/var/spool/asterisk/recording` — container
  do handler precisa de read.

### Áudio cortado no playback

- Verifique se `tts-{uniqueid}.wav` está sendo gerado em 16 kHz mono
  PCM s16le (formato compatível com Asterisk). Piper já gera nesse
  formato por padrão.

## Estrutura

```
projeto-08-ivr-nlp-local/
├── src/
│   ├── ari_ivr_handler.py    # handler async ARI (~150L)
│   ├── intent_classifier.py  # spaCy + matcher (~80L)
│   └── tts_piper.py          # wrapper Piper (~40L)
├── etc/
│   ├── ari.conf.sample
│   ├── extensions.conf.sample
│   └── whisper-config.json
├── models/
│   └── README.md             # como baixar (Whisper + Piper)
├── tests/
│   ├── smoke.sh              # SIPp UAC + verificação de log
│   └── sample-audio.wav.README
├── docker-compose.yml
├── Makefile
└── README.md
```

## Licença

CC BY-NC 4.0 — código aberto para estudo e uso pessoal.
**Uso comercial** requer licença adquirida com o livro
[Asterisk 22 Especialista](https://itelecompress.com/livro/asterisk-expert).

Modelos (Whisper, Piper, spaCy) têm licenças próprias — verifique antes
de redistribuir.
