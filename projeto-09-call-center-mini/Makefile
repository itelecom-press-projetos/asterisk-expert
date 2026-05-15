# =============================================================================
# Makefile — Mini Call Center operações de dia-a-dia
# =============================================================================
.PHONY: help build up down restart logs ps psql redis-cli asterisk-cli \
        load-test clean fmt

help:
	@echo "Targets:"
	@echo "  build         Build wallboard + recorder images"
	@echo "  up            docker-compose up -d (all services)"
	@echo "  down          docker-compose down (keep volumes)"
	@echo "  restart       restart all services"
	@echo "  logs          tail logs of all services"
	@echo "  ps            list running containers"
	@echo "  psql          open psql in postgres container"
	@echo "  redis-cli     open redis-cli"
	@echo "  asterisk-cli  open Asterisk CLI"
	@echo "  load-test     run sipp 50 calls / 2min"
	@echo "  clean         down + remove volumes (DANGER)"

build:
	docker-compose build wallboard recorder

up:
	docker-compose up -d
	@echo
	@echo "Wallboard:  http://localhost:8080"
	@echo "Snapshot:   http://localhost:8000/snapshot"
	@echo "Asterisk:   docker exec -it cc-asterisk asterisk -rvvv"

down:
	docker-compose down

restart:
	docker-compose restart

logs:
	docker-compose logs -f --tail=100

ps:
	docker-compose ps

psql:
	docker exec -it cc-postgres psql -U callcenter -d callcenter

redis-cli:
	docker exec -it cc-redis redis-cli

asterisk-cli:
	docker exec -it cc-asterisk asterisk -rvvv

load-test:
	./tests/load-test.sh

clean:
	docker-compose down -v
	@echo "Volumes removidos."
