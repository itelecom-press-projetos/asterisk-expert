#!/usr/bin/env python3
# scripts/migrate-from-mysql.py
#
# Migra endpoints/auths/aors do MySQL realtime do Asterisk para o Redis,
# no schema usado por res_config_redis (pjsip:<family>:<id> como HASH).
#
# Suporta também modo --seed (sem MySQL): popula 3 endpoints fake para
# os smoke tests deste repositório.
#
# Deps: pip install redis pymysql
# Licença: CC BY-NC 4.0 — projeto educacional iTelecom Press.

import argparse
import sys

import redis

# Famílias migradas. Mapping: tabela MySQL → "family" Redis (sem prefix ps_).
TABLES = [
    ("ps_endpoints",  "endpoints"),
    ("ps_auths",      "auths"),
    ("ps_aors",       "aors"),
    ("ps_contacts",   "contacts"),
    ("ps_endpoint_id_ips", "endpoint_id_ips"),
    ("ps_registrations",   "registrations"),
]

SEED_ENDPOINTS = [
    {"id": "1001", "transport": "transport-udp", "aors": "1001",
     "auth": "auth1001", "context": "from-internal",
     "disallow": "all", "allow": "ulaw,alaw,opus",
     "direct_media": "no", "dtmf_mode": "rfc4733",
     "rewrite_contact": "yes", "rtp_symmetric": "yes",
     "callerid": '"Alice" <1001>'},
    {"id": "1002", "transport": "transport-udp", "aors": "1002",
     "auth": "auth1002", "context": "from-internal",
     "disallow": "all", "allow": "ulaw,opus",
     "direct_media": "no", "dtmf_mode": "rfc4733",
     "callerid": '"Bob" <1002>'},
    {"id": "1003", "transport": "transport-udp", "aors": "1003",
     "auth": "auth1003", "context": "from-internal",
     "disallow": "all", "allow": "ulaw",
     "direct_media": "no", "dtmf_mode": "rfc4733",
     "callerid": '"Carol" <1003>'},
]
SEED_AUTHS = [
    {"id": f"auth100{i}", "auth_type": "userpass",
     "username": f"100{i}", "password": f"secret100{i}"}
    for i in (1, 2, 3)
]
SEED_AORS = [
    {"id": f"100{i}", "max_contacts": "1",
     "qualify_frequency": "60", "remove_existing": "yes"}
    for i in (1, 2, 3)
]


def seed(r: redis.Redis, prefix: str) -> None:
    pipe = r.pipeline()
    for ep in SEED_ENDPOINTS:
        pipe.hset(f"{prefix}:endpoints:{ep['id']}", mapping=ep)
    for au in SEED_AUTHS:
        pipe.hset(f"{prefix}:auths:{au['id']}", mapping=au)
    for ao in SEED_AORS:
        pipe.hset(f"{prefix}:aors:{ao['id']}", mapping=ao)
    pipe.execute()
    print(f"seed ok: 3 endpoints + 3 auths + 3 aors em '{prefix}:*'")


def migrate(r: redis.Redis, mysql_cfg: dict, prefix: str) -> None:
    import pymysql
    conn = pymysql.connect(**mysql_cfg, cursorclass=pymysql.cursors.DictCursor)
    total = 0
    try:
        with conn.cursor() as cur:
            for table, family in TABLES:
                cur.execute(f"SELECT * FROM {table}")
                rows = cur.fetchall()
                pipe = r.pipeline()
                for row in rows:
                    key = f"{prefix}:{family}:{row['id']}"
                    mapping = {k: ("" if v is None else str(v))
                               for k, v in row.items()}
                    pipe.hset(key, mapping=mapping)
                pipe.execute()
                print(f"  {table:30s} → {len(rows):6d} rows → {prefix}:{family}:*")
                total += len(rows)
    finally:
        conn.close()
    print(f"migração concluída: {total} registros em '{prefix}:*'")


def main() -> int:
    p = argparse.ArgumentParser(description="MySQL → Redis migration for res_config_redis")
    p.add_argument("--redis-host", default="127.0.0.1")
    p.add_argument("--redis-port", type=int, default=6379)
    p.add_argument("--redis-db",   type=int, default=0)
    p.add_argument("--redis-password", default=None)
    p.add_argument("--prefix",     default="pjsip")
    p.add_argument("--seed", action="store_true",
                   help="popula 3 endpoints fake (não usa MySQL)")
    p.add_argument("--mysql-host", default="127.0.0.1")
    p.add_argument("--mysql-port", type=int, default=3306)
    p.add_argument("--mysql-user", default="asterisk")
    p.add_argument("--mysql-password", default="asterisk")
    p.add_argument("--mysql-db",   default="asterisk")
    args = p.parse_args()

    r = redis.Redis(host=args.redis_host, port=args.redis_port,
                    db=args.redis_db, password=args.redis_password,
                    decode_responses=True)
    r.ping()

    if args.seed:
        seed(r, args.prefix)
        return 0

    migrate(r, dict(host=args.mysql_host, port=args.mysql_port,
                    user=args.mysql_user, password=args.mysql_password,
                    database=args.mysql_db), args.prefix)
    return 0


if __name__ == "__main__":
    sys.exit(main())
