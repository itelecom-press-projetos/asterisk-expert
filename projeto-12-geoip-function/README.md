# Projeto 12 — `func_geoip()` — GeoIP Dialplan Function

Companion code do **Capítulo 37** do livro
[Asterisk 22 Especialista](https://itelecompress.com/livros/asterisk-expert)
(iTelecom Press).

Módulo C nativo para Asterisk 22 que expõe `${GEOIP(tier,IP)}` no dialplan —
lookup MaxMind direto, sem AGI, sem fork, com latência de microssegundos.

```ini
exten => _X.,1,Set(PAIS=${GEOIP(country,${CHANNEL(rtpsource)})})
 same => n,GotoIf($["${PAIS}" != "BR"]?fraude,1)
 same => n,Dial(PJSIP/${EXTEN}@tronco-saida)
```

## Features

- `GEOIP(country,IP)` → ISO-3166 alpha-2 (`BR`, `US`, …)
- `GEOIP(city,IP)`    → nome em inglês (do GeoLite2-City)
- `GEOIP(asn,IP)`     → `ASnnnnn`
- Cache LRU configurável (hash + TTL 5 min)
- **Hot reload** do `.mmdb` (`asterisk -rx "module reload func_geoip.so"`)
- Failure mode silencioso — lookup falho não derruba chamada
- Thread-safe (lock-free read, rwlock só no cache)

## Estrutura

```
projeto-12-geoip-function/
├── src/
│   ├── func_geoip.c          # módulo principal
│   └── func_geoip.h
├── etc/
│   ├── func_geoip.conf       # configuração runtime
│   └── extensions.conf.sample
├── data/
│   ├── README.md             # como obter GeoLite2-*.mmdb da MaxMind
│   └── .gitkeep
├── tests/
│   ├── smoke.sh              # rasterisk + originate + lookup
│   └── sipp-test.xml
├── benchmarks/
│   └── bench.c               # 10k lookups, p50/p95/p99
├── Makefile
├── Dockerfile
└── docker-compose.yml
```

## Requisitos

- Asterisk 22 (build-deps: `asterisk-dev` no Debian/Ubuntu)
- `libmaxminddb-dev` (Debian/Ubuntu) ou `libmaxminddb-devel` (RHEL/Rocky)
- `make`, `gcc`
- Chave gratuita MaxMind (signup) para baixar GeoLite2

## Build & install (host)

```bash
sudo apt install asterisk-dev libmaxminddb-dev build-essential
make
sudo make install
asterisk -rx "module load func_geoip.so"
asterisk -rx "core show function GEOIP"
```

## Build & run (Docker)

```bash
# 1. Baixar GeoLite2-City.mmdb — veja data/README.md
# 2. Subir
docker-compose up --build -d

# 3. Smoke test
bash tests/smoke.sh
```

## Configuração

`etc/func_geoip.conf`:

```ini
[general]
db_path         = /var/lib/asterisk/geoip/GeoLite2-City.mmdb
default_country = BR
cache_size      = 1024
```

Recarga sem restart:

```bash
asterisk -rx "module reload func_geoip.so"
```

## Benchmark

```bash
make bench
./benchmarks/bench data/GeoLite2-City.mmdb 100000 --threads 4
```

Saída típica (laptop, 4 threads, 100k lookups):

```
Throughput     : ~280.000 lookups/s
Latência média : 3,2 µs
Latência p50   : 2,8 µs
Latência p99   : 8,1 µs
Latência p99.9 : 21,4 µs
```

## Troubleshooting

| Sintoma                                | Causa provável                              |
|----------------------------------------|---------------------------------------------|
| `module load failed: LOAD_DECLINE`     | `db_path` aponta para arquivo inexistente   |
| `GEOIP(...) = ""`                      | IP inválido ou não está no GeoLite2         |
| `GEOIP(country,...) = "BR"` sempre     | DB carregou só GeoLite2-Country (sem fields city/asn) |
| `core show function GEOIP` não exibe   | Módulo não carregou (`module show like geo`) |
| Erros em `dr_msg_cb`                   | Você está olhando o módulo errado — este não usa Kafka |

## Licença

- **Código deste repositório**: [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/)
  (uso não-comercial; produtizar exige autorização)
- **GeoLite2 da MaxMind**: CC BY-SA 4.0 — atribuição obrigatória
- **Asterisk**: GPLv2

## Links

- Capítulo no livro: [Asterisk 22 Especialista — Cap. 37](https://itelecompress.com/livros/asterisk-expert)
- Projeto irmão (cap. 26): [projeto-01-cdr-kafka](../projeto-01-cdr-kafka)
- Próximo projeto (cap. 38): [projeto-13-app-dial-aml](../projeto-13-app-dial-aml)
