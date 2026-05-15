# projeto-13-channel-leak-hunting

[![CI](https://github.com/itelecom-press-projetos/asterisk-expert/actions/workflows/ci.yml/badge.svg)](https://github.com/itelecom-press-projetos/asterisk-expert/actions)
[![License: CC BY-NC 4.0](https://img.shields.io/badge/License-CC%20BY--NC%204.0-lightgrey.svg)](https://creativecommons.org/licenses/by-nc/4.0/)

Laboratório executável para **reproduzir e corrigir um channel leak** em
Asterisk 22 — com módulo C de exemplo (dois arquivos lado a lado: leaky
e fixed), scripts `bpftrace`/`gdb`, dialplan de stress, métricas
Prometheus e benchmark SIPp end-to-end.

> Veja contexto, decisões de diagnóstico e padrões clássicos no
> **Capítulo 38** do livro
> [*Asterisk 22 — Especialista*](https://itelecompress.com/livros/asterisk-expert)
> (iTelecom Press).

## Pré-requisitos

| Componente              | Versão mínima | Pacote Debian/Ubuntu          |
|-------------------------|---------------|-------------------------------|
| Asterisk (dev headers)  | 22.0          | `asterisk-dev`                |
| GCC + make              | 11+           | `build-essential`             |
| bpftrace                | 0.13+         | `bpftrace`                    |
| sipp                    | 3.6+          | `sip-tester`                  |
| Docker + compose        | 24+           | `docker.io docker-compose-v2` |
| Kernel com BTF          | 4.9+          | Debian 12 / Ubuntu 22.04+ OK  |

**`bpftrace` requer kernel BTF habilitado.** Verifique com:
`ls /sys/kernel/btf/vmlinux`. Em Mac/Windows com Docker Desktop,
bpftrace NÃO funciona — use VM Linux ou WSL2.

## Quickstart

```bash
# 1. Build dos dois módulos (leaky + fixed)
make

# 2. Subir stack local (asterisk + bpftrace + sipp + prometheus)
docker compose up -d

# 3. Smoke test: valida que leaky vaza e fixed não
./tests/smoke.sh
# Saída esperada:
# OK: leak reproduzido com leaky (diff=30) e zerado com fixed (diff=0)
```

## Estrutura

```
.
├── src/
│   ├── app_leaky_demo.c           # módulo COM leak deliberado
│   └── app_leaky_demo_fixed.c     # versão corrigida (RAII_VAR)
├── Makefile                        # build out-of-tree
├── etc/extensions.conf.sample      # dialplan com 3 padrões clássicos
├── tools/
│   ├── bpftrace/
│   │   ├── channel-create-vs-destroy.bt   # conta alloc vs destroy
│   │   └── fd-leak.bt                     # monitora syscalls open/close
│   ├── gdb/channel-dump.gdb               # dump da lista de canais
│   └── scripts/show-channels-trend.sh     # CSV trend a cada 5s
├── prometheus/asterisk_exporter.yaml      # exporter + alert rules
├── benchmarks/run-leak-test.sh            # SIPp 100 chamadas (leaky vs fixed)
├── docker-compose.yml                     # stack local
├── tests/smoke.sh                         # valida leak + fix end-to-end
└── README.md
```

## Checklist de Debugging (do barato ao caro)

Reproduza a sequência abaixo na sua suspeita de leak — pular etapas
desperdiça tempo:

- [ ] **`core show channels count`** — confirma que active não zera.
- [ ] **`core show channels`** — identifica canais com idade > 10 min.
- [ ] **`tools/scripts/show-channels-trend.sh`** — série de 10 min em CSV.
- [ ] **`tools/bpftrace/channel-create-vs-destroy.bt`** — alloc vs destroy.
- [ ] **`tools/bpftrace/fd-leak.bt`** — se RSS estável mas fds crescem.
- [ ] **`tools/gdb/channel-dump.gdb`** — janela de manutenção, dump da lista.
- [ ] **`valgrind --leak-check=full asterisk -fcg`** — APENAS em lab.

## Padrões de leak demonstrados

| Padrão                            | Onde no repo                                       |
|-----------------------------------|----------------------------------------------------|
| `ast_request` sem `unref`         | `src/app_leaky_demo.c` (linha do `return -1` no error path) |
| `Goto` em loop sem saída          | `etc/extensions.conf.sample` contexto `[leak-loop]`         |
| `MixMonitor` sem `StopMixMonitor` | `etc/extensions.conf.sample` exten `9003`                   |
| `RAII_VAR` como fix idiomático    | `src/app_leaky_demo_fixed.c`                                |

## Troubleshooting

- **`bpftrace: ERROR: BTF not found`** — Kernel sem BTF. Em Debian 12
  use `apt install linux-image-amd64-dbg` ou kernel ≥ 6.1 padrão.
- **`gdb: Operation not permitted`** — Falta `cap_sys_ptrace`. Rode com
  `sudo` ou ajuste `/proc/sys/kernel/yama/ptrace_scope`.
- **`sipp: connection refused`** — Asterisk não está bindando 5060/UDP.
  Veja `pjsip.conf` ou `sip.conf` e confira que o transport está
  habilitado.
- **`module load app_leaky_demo.so: failed`** — Mismatch de ABI entre
  headers de build e binário em runtime. Garantir `asterisk-dev` na
  mesma versão do `asterisk`.
- **Smoke test passa mas em produção não reproduz** — Leak provavelmente
  em outro padrão (não no path do app_leaky). Adapte o dialplan de stress
  para refletir o tráfego real.

## Licença

Conteúdo deste repositório (código, scripts, configurações):
[CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/).

Uso comercial requer licença separada — entre em contato via
[itelecompress.com](https://itelecompress.com).

## Livro

O capítulo 38 de [*Asterisk 22 — Especialista*](https://itelecompress.com/livros/asterisk-expert)
detalha por que cada decisão de diagnóstico foi tomada, os trade-offs
de cada ferramenta e a prevenção contínua via code review e
monitoring Prometheus.
