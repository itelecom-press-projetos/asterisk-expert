# Projeto 10 — ConfBridge Multi-track

Companion code para o **Capítulo 35** de *Asterisk 22: Especialista*.

Sala ConfBridge com gravação multi-track (1 arquivo por participante via
`MixMonitor` por canal), pause/resume de gravação por DTMF (compliance
LGPD/PCI), upload S3 com lifecycle de 90 dias, e pipeline pós-call de
alinhamento (ffmpeg) + transcrição por canal (whisper.cpp) + diarização
agregadora gerando SRT final com `[Speaker N]`.

## Arquitetura

```
 SIPp / softphone                                 +--------------------+
       |                                          |  post_pipeline     |
       v                                          |  (ffmpeg + whisper)|
 +-------------+     /var/spool/asterisk/monitor  |                    |
 |  Asterisk   |---->  conf-<id>-<epoch>-<uid>.wav ----------------+   |
 |  ConfBridge |     mixdown: conf-<id>-mix.wav   |                |   |
 +-------------+                                  +------+---------+   |
       |                                                 |             |
       | DTMF #5/#6  -> Macro pause/resume               | SRT + tracks|
       |                                                 v             v
       |                                          +--------------------+
       |                                          |   MinIO / S3       |
       +-----------------------------------------> bucket + lifecycle  |
                                                  +--------------------+
```

## Estrutura

```
projeto-10-confbridge-multitrack/
├── etc/
│   ├── confbridge.conf       # bridge + user profiles (multi-track)
│   ├── extensions.conf       # context conf-entry + macros pause/resume
│   ├── features.conf         # DTMF #5 pause, #6 resume (self-scoped)
│   └── pjsip.conf            # 5 endpoints test + admin
├── src/
│   ├── post_call_pipeline.sh # orquestrador bash (detect + ffmpeg + whisper)
│   ├── diarization.py        # merge JSON whisper.cpp -> SRT speaker-labeled
│   ├── upload_s3.py          # aws s3 cp + put-object-tagging
│   └── Dockerfile.pipeline   # imagem do container post-pipeline
├── tests/
│   ├── smoke.sh              # 3 SIPp UAC + valida wavs + SRT no MinIO
│   ├── sipp-conf-participant.xml
│   └── lifecycle.json        # rule MinIO/S3 90 dias
├── docker-compose.yml        # asterisk + minio + post-pipeline
├── Makefile                  # up / down / smoke / cli
└── README.md
```

## Quick start

```bash
make up         # sobe asterisk + minio + post-pipeline
make smoke      # 3 SIPp UACs entram, falam, saem; valida pipeline + S3
make asterisk-cli   # asterisk -rvvv para inspeção
make mc-ls          # lista objetos no MinIO
make down       # derruba tudo (com volumes)
```

## Calibração do Whisper

O default usa o modelo `small` (~250 MB, CPU-only, multilíngue). Para
trocar:

| Modelo    | RAM  | Velocidade (CPU 4-core) | WER pt-BR aproximada |
|-----------|------|-------------------------|----------------------|
| `tiny`    | 75M  | ~10× realtime           | ~25%                 |
| `base`    | 142M | ~6× realtime            | ~18%                 |
| **`small`** | 466M | ~2× realtime          | **~12%**             |
| `medium`  | 1.5G | ~0.7× realtime          | ~8%                  |
| `large-v3`| 3.0G | ~0.2× realtime (precisa GPU) | ~5%             |

Para uso em produção com volume médio (~20 confs/dia, < 1h cada), `small` é
o ponto doce. Para entrega de transcrição ao cliente final, considerar
`medium` com batch noturno em GPU.

Variáveis relevantes em `docker-compose.yml`:

- `WHISPER_MODEL`: caminho do `ggml-*.bin`
- `WHISPER_LANG`: `pt`, `en`, `auto`
- `MIN_AGE_SEC`: heurística de "conferência encerrada" (default 5s)

## Cenários de teste manual

Com o stack rodando, abra um softphone (Linphone/Zoiper) registrado como
`conf-1` / `test-1234` apontando para `udp:localhost:5060`. Disque `9000`,
digite `1234#`. Você entra na sala como participante regular.

Durante a chamada:

- `#5` — pausa sua gravação (ouve um beep)
- `#6` — retoma (ouve beep-beep)

Outro endpoint pode entrar como admin com PIN `9999` e usar `##9` para
pausar todos.

## Licença

Código liberado sob **CC BY-NC 4.0** — uso livre para estudo e adaptação
não-comercial. Implementações comerciais derivadas exigem licenciamento
explícito.

Companion code do livro **Asterisk 22: Especialista** — iTelecom Press.
Detalhes do projeto e contexto editorial:
[itelecompress.com/asterisk-expert](https://itelecompress.com/asterisk-expert).
