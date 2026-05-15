# Projeto 14 — Asterisk Otimização de Alta Carga (5.000 CPS)

Pacote executável que acompanha o **capítulo 39** do livro
*Asterisk 22 Especialista* — iTelecom Press.

Tuning sistemático: kernel sysctl → app (Asterisk/PJSIP) → NIC (RSS, IRQ
pinning) → topologia (separação de mídia via RTPEngine). Bench com SIPp
e parser de resultados em Python.

## Estrutura

```
projeto-14-alta-carga-5kcps/
├── sysctl/
│   ├── 99-asterisk-highload.conf    # bloco sysctl comentado
│   └── apply.sh                     # sysctl -p + valida
├── asterisk/
│   ├── asterisk.conf                # maxcalls=10000, maxload=0.9
│   ├── pjsip.conf                   # transport pool dimensionado
│   └── extensions.conf              # Answer; Wait 1; Hangup
├── nic/
│   ├── irq-pinning.sh               # detecta NICs, distribui IRQs (NUMA-aware)
│   └── ethtool-rss.sh               # 8 queues + GRO/LRO conforme role
├── rtpengine/
│   ├── rtpengine.conf               # modo proxy kernel + interface
│   └── install.sh                   # apt install + módulo + start
├── benchmarks/
│   ├── sipp-5kcps.xml               # UAC scenario (INVITE → 200 → BYE)
│   ├── run.sh                       # sipp -r 5000 -d 60s
│   └── parse-results.py             # parser CSVs → markdown
├── topology/
│   ├── diagram.md                   # signaling/media/app separados
│   └── terraform-example.tf         # AWS 3 nós
├── prometheus/
│   └── asterisk-exporter.yml        # active_channels, cps, dropped_calls
├── docker-compose.yml               # local: asterisk + rtpengine + sipp
├── Makefile                         # tune, install, bench, parse
└── README.md
```

## Fluxo recomendado (passo a passo em produção)

```bash
# 1. Kernel
sudo make sysctl
# valida: sysctl net.netfilter.nf_conntrack_max  (deve ser 2000000)

# 2. NIC
sudo make nic IFACE=eth0
# valida: cat /proc/interrupts | grep eth0  (deve haver várias linhas)

# 3. Asterisk
sudo cp asterisk/*.conf /etc/asterisk/
sudo systemctl restart asterisk

# 4. RTPEngine (no nó de mídia separado)
sudo make install

# 5. Baseline antes de tuning
make bench TARGET=10.0.1.10:5060 RATE=1000 DURATION=60
make parse > baseline.md

# 6. Carga alvo
make bench TARGET=10.0.1.10:5060 RATE=5000 DURATION=60
make parse > tuned.md

# 7. Comparar baseline.md vs tuned.md
```

## Checklist de tuning

- [ ] `99-asterisk-highload.conf` aplicado e validado (`sysctl -a | grep rmem`).
- [ ] `nf_conntrack_count` < 70 % de `nf_conntrack_max` no pico.
- [ ] `ethtool -l eth0` mostra **8 combined queues** (ou =núcleos do socket).
- [ ] `cat /proc/interrupts | grep eth0` mostra IRQs distribuídas em CPUs distintas.
- [ ] `ethtool -k eth0` mostra `lro: off` (sempre) e `gro: off` em iface de mídia.
- [ ] `pjsip.conf [transport-udp] async_operations = 8` casando com RX queues.
- [ ] `asterisk -rx 'core show taskprocessors'` — nenhuma fila com depth > 500.
- [ ] RTPEngine respondendo no ng-protocol (`echo 'd:3:pingd1:1e' | nc -uw1 127.0.0.1 2223`).
- [ ] SIPp `make bench RATE=5000` com failure < 0,1 %, p99 < 200 ms.

## Troubleshooting

| Sintoma                                  | Causa provável                          | Onde olhar                                 |
|------------------------------------------|------------------------------------------|--------------------------------------------|
| Failure rate sobe, sem 5xx no Asterisk   | `nf_conntrack` cheio (drop silencioso)   | `dmesg \| grep conntrack`, `sysctl net.netfilter.nf_conntrack_count` |
| `%si` em uma CPU só                      | IRQs concentradas (sem RSS/pinning)      | `cat /proc/interrupts \| grep eth0`         |
| `rx_dropped` cresce em `ethtool -S`      | Ring buffer pequeno                      | `ethtool -g eth0` — subir `rx 4096`         |
| Jitter audível com CPU livre             | LRO ligado em iface de mídia             | `ethtool -k eth0 \| grep lro`               |
| p99 alto, CPU baixa                      | Threadpool subdimensionado               | `core show taskprocessors` (depth)         |
| Concurrent calls limitadas a ~10k        | Mídia consumindo NIC do nó SIP           | Separar com RTPEngine em outro host        |
| `Too many open files` no log             | `fs.file-max` ou ulimit baixos           | `ulimit -n`, `sysctl fs.file-max`           |
| 503 Service Unavailable do Asterisk      | `maxload` atingido (circuit breaker)     | `asterisk.conf [options] maxload`           |

## Métricas-alvo (cap-39 seção 6)

| Métrica                       | Alvo            |
|-------------------------------|-----------------|
| Failure rate                  | **< 0,1 %**     |
| p99 latência 100 → 200 (SDP)  | **< 200 ms**    |
| NoAnswer rate                 | **< 5 %**       |
| Retransmissions               | < 1 %           |
| `%sy` no pico                 | < 25 %          |
| `nf_conntrack_count / _max`   | < 70 %          |

## Licença

CC BY-NC 4.0 — uso pessoal e educacional livre, comercial requer autorização.

Material complementar do livro **Asterisk 22 Especialista**
([itelecompress.com](https://itelecompress.com)).
