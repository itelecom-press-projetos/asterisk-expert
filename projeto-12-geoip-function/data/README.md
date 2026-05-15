# Banco GeoLite2 — Download

Este projeto **não distribui** o banco GeoLite2 da MaxMind. Você precisa baixar
o `.mmdb` com sua própria chave de licença (gratuita).

## 1. Criar conta MaxMind (grátis)

1. Acesse <https://www.maxmind.com/en/geolite2/signup>
2. Confirme o e-mail
3. Em "Manage License Keys" → "Generate new license key"
4. Anote a `LICENSE_KEY` gerada (você não verá ela de novo)

## 2. Download via `curl`

```bash
export MAXMIND_LICENSE_KEY="SUA_CHAVE_AQUI"

# GeoLite2-City (~70 MB) — recomendado, cobre country/city/subdivisions
curl -L -o GeoLite2-City.tar.gz \
  "https://download.maxmind.com/app/geoip_download?edition_id=GeoLite2-City&license_key=${MAXMIND_LICENSE_KEY}&suffix=tar.gz"

tar -xzf GeoLite2-City.tar.gz --strip-components=1 --wildcards '*/GeoLite2-City.mmdb'
rm GeoLite2-City.tar.gz

# Opcional: GeoLite2-ASN (~8 MB) para lookups de ASN
curl -L -o GeoLite2-ASN.tar.gz \
  "https://download.maxmind.com/app/geoip_download?edition_id=GeoLite2-ASN&license_key=${MAXMIND_LICENSE_KEY}&suffix=tar.gz"

tar -xzf GeoLite2-ASN.tar.gz --strip-components=1 --wildcards '*/GeoLite2-ASN.mmdb'
rm GeoLite2-ASN.tar.gz
```

## 3. Atualizações periódicas

A MaxMind publica atualizações **terças e sextas**. Recomendamos um cron:

```cron
# /etc/cron.d/geolite2-update
0 3 * * 3,6 root /usr/local/bin/update-geolite2.sh && asterisk -rx "module reload func_geoip.so"
```

O `func_geoip` suporta **hot reload** — não derruba canais em flight.

## 4. Licença MaxMind

GeoLite2 é distribuído sob **Creative Commons Attribution-ShareAlike 4.0**.
Atribuição obrigatória ao usar em produto público:

> This product includes GeoLite2 data created by MaxMind, available from
> <https://www.maxmind.com>.
