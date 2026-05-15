# Makefile raiz - convenience targets que delegam para subdirs
#
# Uso comum:
#   make           # builda o .so
#   make lint      # cppcheck + flake8
#   make smoke     # roda smoke.sh no .so recem-buildado
#   make docker    # docker compose up -d
#   make clean

.PHONY: all build lint test smoke docker docker-down clean help

all: build

build:
	$(MAKE) -C src

lint:
	$(MAKE) -C src lint
	flake8 --max-line-length=100 ari/handler.py || true

smoke: build
	./benchmarks/smoke.sh src/app_capstone.so

docker:
	docker compose up -d --build

docker-down:
	docker compose down -v

clean:
	$(MAKE) -C src clean
	rm -f asterisk-modules-capstone*.deb
	rm -rf deb/

help:
	@echo "Targets disponiveis:"
	@echo "  build       compila src/app_capstone.so"
	@echo "  lint        cppcheck no C + flake8 no Python"
	@echo "  smoke       roda benchmarks/smoke.sh"
	@echo "  docker      docker compose up -d (Asterisk + handler + Prometheus)"
	@echo "  docker-down docker compose down -v"
	@echo "  clean       remove artefatos"
