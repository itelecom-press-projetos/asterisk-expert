# =============================================================================
# Makefile — Projeto 10: ConfBridge Multi-track
# =============================================================================

COMPOSE := docker compose
PROJECT := projeto-10-confbridge-multitrack

.PHONY: help up down restart logs smoke clean build asterisk-cli mc-ls

help:
	@echo "Targets disponíveis:"
	@echo "  make up           - Sobe stack (asterisk + minio + post-pipeline)"
	@echo "  make down         - Derruba stack e remove volumes"
	@echo "  make restart      - Restart completo"
	@echo "  make logs         - Tail dos logs do stack"
	@echo "  make smoke        - Roda smoke test (3 SIPp UAC + valida S3)"
	@echo "  make asterisk-cli - Abre 'asterisk -rvvv' no container"
	@echo "  make mc-ls        - Lista objetos no MinIO bucket"
	@echo "  make clean        - Remove tmp do post-pipeline"

up:
	$(COMPOSE) up -d
	@echo "stack up. SIP listening on udp/5060; MinIO console http://localhost:9001"

down:
	$(COMPOSE) down -v

restart: down up

logs:
	$(COMPOSE) logs -f --tail=50

build:
	$(COMPOSE) build --pull

smoke:
	bash tests/smoke.sh

asterisk-cli:
	docker exec -it conf-asterisk asterisk -rvvv

mc-ls:
	docker run --rm --network $(PROJECT)_conf-net \
		-e MC_HOST_local=http://minioadmin:minioadmin@minio:9000 \
		minio/mc:latest ls --recursive local/conf-recordings

clean:
	rm -rf /tmp/conf-pipeline
