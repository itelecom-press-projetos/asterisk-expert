# Makefile — Projeto 11 (otimizacao softmix)
#
# Alvos:
#   make up        — sobe stack docker-compose
#   make down      — derruba
#   make baseline  — roda bench baseline
#   make tuned     — roda bench tuned
#   make compare   — gera tabela markdown + chart PNG
#   make perf      — perf stat -d 60s no PID do asterisk (host)
#   make clean     — limpa resultados

.PHONY: up down baseline tuned compare perf clean all

RESULTS := benchmarks/results

up:
	docker compose up -d
	@echo "[ok] stack pronta — aguardando Asterisk healthy..."
	@sleep 5
	@docker compose ps

down:
	docker compose down -v

baseline:
	@echo "== BENCH BASELINE =="
	./benchmarks/run-baseline.sh

tuned:
	@echo "== BENCH TUNED =="
	./benchmarks/run-tuned.sh

compare:
	@if [ ! -f $(RESULTS)/baseline-pidstat.txt ] || [ ! -f $(RESULTS)/tuned-pidstat.txt ]; then \
		echo "[fatal] rode 'make baseline' e 'make tuned' antes"; exit 1; \
	fi
	python3 benchmarks/compare.py $(RESULTS)
	@echo "[ok] resultado em $(RESULTS)/comparison.md e .png"

perf:
	sudo ./scripts/perf-collect.sh manual 60

clean:
	rm -rf $(RESULTS)/*
	rm -f etc/confbridge.conf

all: up baseline tuned compare
	@echo "[ok] pipeline completo — ver $(RESULTS)/comparison.md"
