# Asterisk 22 + func_geoip.so
#
# Build:
#   docker build -t itelecom-press/asterisk-geoip:22 .

FROM debian:bookworm-slim AS builder

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential \
        asterisk-dev \
        libmaxminddb-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build
COPY src/ src/
COPY Makefile ./
RUN make func_geoip.so

# ---- runtime ----
FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        asterisk \
        libmaxminddb0 \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /build/func_geoip.so /usr/lib/asterisk/modules/

# Carrega o módulo automaticamente
RUN echo "load => func_geoip.so" >> /etc/asterisk/modules.conf

# Include do dialplan de demo
RUN echo '#include "extensions_geoip.conf"' >> /etc/asterisk/extensions.conf

CMD ["asterisk", "-fvvv"]
