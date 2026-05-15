# Projeto 11 — Otimização de Bridge Mixing (`softmix` tuning)

> Companion repo do **Capítulo 36** do livro *Asterisk 22 Especialista*
> (iTelecom Press). Demonstra como reduzir 60–75% do CPU em servidor com
> 50+ conferências `ConfBridge` simultâneas usando apenas tuning de
> configuração — sem patch no core do Asterisk.

## O que este projeto entrega

- Bench reproducível baseline vs tuned (pidstat + perf stat)
- Configs `confbridge.conf` antes/depois lado a lado
- Drop-in systemd com `CPUAffinity`, `IOSchedulingClass`, `OOMScoreAdjust`
- Script de pinning manual (`taskset`) para validação interativa
- Comparador Python que gera tabela markdown + chart PNG
- Sipp scenario para carga sustentada G.711 em sala ConfBridge

## Estrutura

```
projeto-11-otimizacao-softmix/
├── docker-compose.yml             # asterisk + sipp containers
├── Makefile                       # up/baseline/tuned/compare/clean
├── etc/
│   ├── confbridge-baseline.conf   # config default Asterisk 22
│   ├── confbridge-tuned.conf      # config após tuning
│   └── asterisk.service.override  # systemd drop-in (CPU/IO affinity)
├── benchmarks/
│   ├── sipp-conf-stress.xml       # UAC G.711 entra em conf, pacing 60s
│   ├── run-baseline.sh            # sobe carga, mede pidstat 60s
│   ├── run-tuned.sh               # idem com tuned config
│   ├── compare.py                 # parse pidstat → md + matplotlib PNG
│   └── results/                   # gerado pelos benchmarks
└── scripts/
    ├── perf-collect.sh            # perf stat -d 60s no PID asterisk
    └── numa-pin.sh                # pinning manual via taskset + /sys/numa
```

## Como reproduzir

### Pré-requisitos

- Docker + docker compose v2
- Python 3.10+ com `matplotlib` (opcional, para chart)
- Linux x86_64 (perf, pidstat, taskset)
- 4+ vCPUs livres no host

### Fluxo padrão

```bash
# 1. Sobe stack
make up

# 2. Roda bench baseline (confbridge default)
make baseline

# 3. Roda bench tuned (internal_sample_rate=8000 + talker=no)
make tuned

# 4. Gera tabela markdown + chart PNG
make compare

# 5. Inspecionar resultado
cat benchmarks/results/comparison.md
open benchmarks/results/comparison.png

# 6. Limpar
make down
make clean
```

Ou pipeline inteiro:

```bash
make all
```

## Baseline esperado em **AWS t3.large** (2 vCPU, 8 GB)

Servidor de referência: t3.large com Asterisk 22.x, Debian 12, kernel 6.1.
Carga reduzida: 5 salas × 10 participantes = 50 chamadas G.711 ulaw.

| Métrica            | Baseline | Tuned   | Variação |
|--------------------|----------|---------|----------|
| CPU%% avg (60s)    | ~38%     | ~16%    | −58%     |
| CPU%% p95          | ~45%     | ~22%    | −51%     |
| RSS (MB)           | 142      | 138     | −3%      |
| Salas ativas       | 5        | 5       | =        |
| Canais ativos      | 50       | 50      | =        |

Em servidor **8 vCPU** (m5.2xlarge) com carga completa (50 salas × 10 = 500
canais), os números do livro (45% → 18%) são reprodutíveis.

## Tuning aplicado (resumo)

| Mudança                              | Onde                              | Ganho |
|--------------------------------------|-----------------------------------|-------|
| `internal_sample_rate=auto → 8000`   | `confbridge-tuned.conf`           | −38%  |
| `talker_detection=yes → no`          | `confbridge-tuned.conf`           | −15%  |
| `video_mode=none` explícito          | `confbridge-tuned.conf`           | −2%   |
| `CPUAffinity=0-7`                    | `asterisk.service.override`       | −5%   |
| `OOMScoreAdjust=-500`                | `asterisk.service.override`       | resiliência |

## Validações operacionais

### Confirmar perfil ativo

```bash
docker compose exec asterisk asterisk -rx \
    'confbridge show profile bridge default' | grep -i sample
# Esperado: Internal Sample Rate: 8000
```

### Identificar hot function durante carga

```bash
sudo perf top -p $(pgrep -f /usr/sbin/asterisk) --call-graph dwarf
# Baseline: softmix_mixing_loop 45%+
# Tuned:    softmix_mixing_loop 12-15%
```

### Inspecionar tipo de bridge

```bash
docker compose exec asterisk asterisk -rx 'bridge show all'
# Bridges 2-party: native_rtp (se dialplan promover)
# Bridges 3+:      softmix
```

## Troubleshooting

| Sintoma                           | Causa provável                          | Fix                                   |
|-----------------------------------|------------------------------------------|----------------------------------------|
| `module reload` mantém config antiga | Salas em curso não migram automaticamente | Aguardar último participante sair      |
| `perf` sem símbolos               | `kptr_restrict=1`                        | `sysctl -w kernel.kptr_restrict=0`     |
| pidstat vazio                     | Asterisk não está no container           | `docker compose ps` + check healthcheck |
| `internal_sample_rate=8000` ignorado | Algum endpoint força Opus 48k          | Remover `allow=opus` ou usar perfil `hd` |

## Licença

Este projeto é distribuído sob **Creative Commons BY-NC 4.0**
(Atribuição – Uso Não Comercial). Você pode copiar, modificar e
redistribuir para fins educacionais e profissionais internos. Uso
comercial requer autorização do autor.

## Sobre o livro

Capítulo 36 do livro **Asterisk 22 Especialista** — guia profissional
para PBX em produção. O livro completo cobre dialplan avançado, módulos
C custom, codecs, NUMA, observability e WebRTC.

[itelecompress.com/livros/asterisk-expert](https://itelecompress.com/livros/asterisk-expert)

---

*iTelecom Press — referência técnica em telecom open source.*
