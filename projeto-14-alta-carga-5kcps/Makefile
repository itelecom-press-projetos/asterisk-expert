# Makefile — Projeto 14: Otimização de Alta Carga (5k CPS)
#
# Alvos principais:
#   make tune          — aplica todo o tuning (sysctl + NIC)
#   make install       — instala rtpengine + dependências
#   make bench         — roda SIPp a 5k CPS por 60s contra TARGET
#   make parse         — gera tabela markdown do último bench
#   make compose-up    — sobe stack local docker (escala reduzida)
#   make clean         — remove artefatos de bench

TARGET   ?= 127.0.0.1:5060
RATE     ?= 5000
DURATION ?= 60
IFACE    ?= eth0

.PHONY: help tune sysctl nic install bench parse compose-up compose-down clean

help:
	@echo "Projeto 14 — Alta Carga (5k CPS). Alvos:"
	@echo "  make tune       (root) sysctl + IRQ pinning + RSS"
	@echo "  make sysctl     (root) só kernel"
	@echo "  make nic        (root) só NIC (IRQ pin + RSS)  IFACE=$(IFACE)"
	@echo "  make install    (root) rtpengine + módulo kernel"
	@echo "  make bench      SIPp $(RATE)cps por $(DURATION)s contra $(TARGET)"
	@echo "  make parse      última run -> tabela markdown"
	@echo "  make compose-up docker compose local"
	@echo "  make clean      apaga artefatos"

tune: sysctl nic
	@echo "[OK] Tuning completo aplicado."

sysctl:
	@bash sysctl/apply.sh

nic:
	@bash nic/irq-pinning.sh $(IFACE)
	@bash nic/ethtool-rss.sh $(IFACE) media

install:
	@bash rtpengine/install.sh

bench:
	@cd benchmarks && RATE=$(RATE) DURATION=$(DURATION) bash run.sh $(TARGET)

parse:
	@cd benchmarks && \
	  latest=$$(ls -t highload_*_stat.csv 2>/dev/null | head -1); \
	  if [ -z "$$latest" ]; then echo "Nenhum bench encontrado."; exit 1; fi; \
	  python3 parse-results.py "$$latest"

compose-up:
	@docker compose up -d

compose-down:
	@docker compose down

clean:
	@rm -f benchmarks/highload_*.csv benchmarks/highload_*.log
	@echo "[OK] limpo."
