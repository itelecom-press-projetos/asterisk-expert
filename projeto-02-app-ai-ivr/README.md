# Projeto 02 — `app_ai_ivr`: IVR Conversacional para Asterisk 22

Application em C que substitui IVR DTMF tradicional por um IVR de voz com
**Whisper STT + Claude LLM + Coqui XTTS**, conectados via `res_audiosocket`.
Latência alvo por turno: **< 1.5 s**.

> Companion code do **Capítulo 27** do livro *Asterisk Expert — Desenvolvimento
> de Módulos em C* (iTelecom Press).

---

## Pré-requisitos

| Componente             | Versão mínima | Observação                                      |
|------------------------|---------------|-------------------------------------------------|
| Asterisk               | 22.0          | `res_audiosocket` precisa estar carregado       |
| GCC + autoconf + make  | qualquer 2024 | Para build out-of-tree do `app_ai_ivr.so`       |
| Python                 | 3.10+         | `asyncio.TaskGroup`, `except*`                  |
| GPU NVIDIA (opcional)  | RTX 3060+     | Sem GPU, fallback para `tiny` model + CPU       |
| Docker                 | 24+           | Stack via `docker-compose.yml`                  |
| Anthropic API key      | —             | `export ANTHROPIC_API_KEY=...`                  |

Sem GPU, o XTTS roda em CPU mas custa ~1.2s por chunk — o budget de latência
estoura. Para testes funcionais (sem latência real), `WHISPER_MODEL=tiny` e
`TTS_MODEL=tts_models/pt/cv/vits` mantêm o pipeline funcional.

---

## Quickstart

```bash
git clone https://github.com/itelecom-press-projetos/asterisk-expert
cd asterisk-expert/projeto-02-app-ai-ivr

# 1. Sobe orchestrator + asterisk em containers
export ANTHROPIC_API_KEY=sk-ant-...
docker-compose up -d

# 2. Verifica módulo carregado
docker exec asterisk asterisk -rx "module show like ai_ivr"

# 3. Liga 100 do softphone (extensão configurada em tests/dialplan-test.cfg)
# Ouve o welcome do orchestrator e fala "quero remarcar minha consulta"

# 4. Smoke test automatizado (SIPp + áudio sintético)
./tests/smoke.sh
```

---

## Arquitetura

```
SIP UA ─▶ Asterisk ─▶ AIIVR() ─▶ res_audiosocket ─TCP─▶ orchestrator
                          │                              │
                       dialplan                          ├─▶ silero VAD
                       fallback                          ├─▶ faster-whisper
                                                         ├─▶ Anthropic Claude
                                                         └─▶ Coqui XTTS-v2
```

App registra `AIIVR(prompt_id, model, voice, timeout)`. No exec, abre TCP
para o orchestrator; orchestrator faz STT → LLM → TTS e devolve áudio.
Crash do orchestrator ⇒ `AIIVR_STATUS=FALLBACK` ⇒ `Goto(fallback,s,1)`.

---

## Estrutura

```
projeto-02-app-ai-ivr/
├── README.md                (este arquivo)
├── Makefile                 build out-of-tree do app_ai_ivr.so
├── docker-compose.yml       orchestrator + asterisk 22
├── src/
│   ├── app_ai_ivr.c         application (~150 linhas)
│   └── app_ai_ivr.h
├── orchestrator/
│   ├── main.py              FastAPI + WS + Whisper + Claude + XTTS
│   ├── requirements.txt
│   └── Dockerfile
├── etc/
│   └── ai_ivr.conf          config do app
└── tests/
    ├── dialplan-test.cfg    extensão 100 de exemplo
    └── smoke.sh             SIPp call + áudio sintético
```

---

## Troubleshoot

| Sintoma                                     | Causa provável                       | Fix                                                  |
|---------------------------------------------|--------------------------------------|------------------------------------------------------|
| `module load ai_ivr.so: Symbol not found`   | `res_audiosocket` não carregou       | `module load res_audiosocket.so` em `modules.conf`  |
| `AIIVR_STATUS=FALLBACK` sempre              | orchestrator não escuta porta 9092   | `docker-compose ps`, checa logs `docker logs orch`  |
| Latência > 3s no primeiro turno             | Whisper/XTTS carregando do disco     | Pré-aquecer no boot (`MODEL_PRELOAD=1`)             |
| Voz cortada / glitches                      | `writer.drain()` bloqueando          | Verificar CPU saturada / queue cheia                |
| `slin16: format not supported`              | core sem CONFIG_BUILD_CODEC_SLIN     | Recompilar Asterisk com `make menuselect`           |
| `WER alto` em PT-BR                         | Modelo `tiny` ou ruído alto          | Trocar para `large-v3` + ativar denoiser            |

---

## Referência

Esse projeto é discutido em detalhe no Capítulo 27 do livro
**Asterisk Expert — Desenvolvimento de Módulos em C**
(iTelecom Press, 2026). O capítulo cobre as decisões de design
(AudioSocket vs ARI, stack local vs cloud, streaming vs batch,
failover) e o budget de latência fechado.

---

## License

MIT. Veja `LICENSE`. Sem garantia em produção — modelos LLM/TTS têm
licenças próprias (verifique antes de usar XTTS comercialmente).
