# Dockerfile - Projeto 15 Capstone iTelecom Press
#
# Multi-stage:
#   1) build  - asterisk-dev (~600 MB) compila o .so e roda cppcheck
#   2) runtime - asterisk slim (~280 MB) so com o .so e configs

# -------- stage 1: build --------
FROM ghcr.io/asterisk/asterisk-dev:22 AS build

WORKDIR /work
COPY src/ ./src/

RUN apt-get update \
 && apt-get install -y --no-install-recommends cppcheck \
 && rm -rf /var/lib/apt/lists/* \
 && cppcheck --enable=warning,performance --error-exitcode=2 \
             --inline-suppr src/ \
 && make -C src

# -------- stage 2: runtime --------
FROM ghcr.io/asterisk/asterisk:22 AS runtime

LABEL org.opencontainers.image.source="https://github.com/itelecom-press-projetos/asterisk-expert" \
      org.opencontainers.image.description="Asterisk 22 + capstone module (Projeto 15)" \
      org.opencontainers.image.licenses="GPL-2.0 AND CC-BY-NC-4.0"

COPY --from=build /work/src/app_capstone.so /usr/lib/asterisk/modules/
COPY etc/extensions.conf.sample /etc/asterisk/extensions.conf
COPY etc/ari.conf.sample        /etc/asterisk/ari.conf

EXPOSE 5060/udp 5060/tcp 8088/tcp 10000-10100/udp

HEALTHCHECK --interval=30s --timeout=5s --retries=3 \
  CMD asterisk -rx 'core ping' || exit 1

CMD ["asterisk", "-fvvvg"]
