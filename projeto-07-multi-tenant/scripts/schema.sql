-- =====================================================================
-- schema.sql — CDR multi-tenant Postgres.
--
-- Capitulo 32 / Projeto 07 — Asterisk 22 Especialista (iTelecom Press).
--
-- 1 tabela cdr unica + 1 view por tenant + 1 role por tenant.
-- A view usa CHECK OPTION + security_barrier (defense in depth).
--
-- Uso:
--   psql -U postgres -d asterisk -f scripts/schema.sql
--
-- Para adicionar tenant novo: ver scripts/provision-tenant.sh
-- =====================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------
-- Database / schema base
-- ---------------------------------------------------------------------
CREATE DATABASE asterisk;
\c asterisk

-- ---------------------------------------------------------------------
-- Tabela cdr (1 unica, tenant_id no row)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS cdr (
    id              BIGSERIAL PRIMARY KEY,
    calldate        TIMESTAMPTZ NOT NULL DEFAULT now(),
    clid            VARCHAR(80)  NOT NULL DEFAULT '',
    src             VARCHAR(80)  NOT NULL DEFAULT '',
    dst             VARCHAR(80)  NOT NULL DEFAULT '',
    dcontext        VARCHAR(80)  NOT NULL DEFAULT '',
    channel         VARCHAR(80)  NOT NULL DEFAULT '',
    dstchannel      VARCHAR(80)  NOT NULL DEFAULT '',
    lastapp         VARCHAR(80)  NOT NULL DEFAULT '',
    lastdata        VARCHAR(80)  NOT NULL DEFAULT '',
    duration        INTEGER      NOT NULL DEFAULT 0,
    billsec         INTEGER      NOT NULL DEFAULT 0,
    disposition     VARCHAR(45)  NOT NULL DEFAULT '',
    amaflags        INTEGER      NOT NULL DEFAULT 0,
    accountcode     VARCHAR(80)  NOT NULL DEFAULT '',
    uniqueid        VARCHAR(150) NOT NULL DEFAULT '',
    userfield       VARCHAR(255) NOT NULL DEFAULT '',
    -- coluna custom: anchor do tenant. Set(CDR(tenant_id)=acme) no dialplan.
    tenant_id       VARCHAR(32)  NOT NULL DEFAULT '',
    tenant_route    VARCHAR(255) NOT NULL DEFAULT '',
    tenant_id_legacy VARCHAR(80) NOT NULL DEFAULT ''
);

-- Indices ----------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_cdr_tenant_date ON cdr (tenant_id, calldate DESC);
CREATE INDEX IF NOT EXISTS idx_cdr_uniqueid    ON cdr (uniqueid);
CREATE INDEX IF NOT EXISTS idx_cdr_accountcode ON cdr (accountcode, calldate DESC);

-- ---------------------------------------------------------------------
-- Role writer (Asterisk grava via cdr_pgsql.conf)
-- ---------------------------------------------------------------------
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'cdr_writer') THEN
        CREATE ROLE cdr_writer LOGIN PASSWORD 'CHANGE_ME_cdr_writer';
    END IF;
END $$;

GRANT CONNECT ON DATABASE asterisk TO cdr_writer;
GRANT USAGE  ON SCHEMA public TO cdr_writer;
GRANT INSERT ON TABLE cdr TO cdr_writer;
GRANT USAGE, SELECT ON SEQUENCE cdr_id_seq TO cdr_writer;
-- Writer NAO recebe SELECT na cdr crua: ele so' grava.

-- ---------------------------------------------------------------------
-- VIEWs por tenant + roles por tenant (defense in depth)
--
-- security_barrier = true  → optimizer nao "vaza" predicado WHERE
--                            para funcoes user-defined.
-- WITH CHECK OPTION        → bloqueia INSERT/UPDATE que mudaria tenant.
-- ---------------------------------------------------------------------

-- TENANT acme
CREATE OR REPLACE VIEW cdr_acme
  WITH (security_barrier = true) AS
  SELECT * FROM cdr WHERE tenant_id = 'acme'
  WITH CHECK OPTION;

DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'cdr_reader_acme') THEN
        CREATE ROLE cdr_reader_acme LOGIN PASSWORD 'CHANGE_ME_acme_reader';
    END IF;
END $$;

GRANT CONNECT ON DATABASE asterisk TO cdr_reader_acme;
GRANT USAGE   ON SCHEMA public      TO cdr_reader_acme;
GRANT SELECT  ON cdr_acme           TO cdr_reader_acme;
-- Reader NAO recebe SELECT em `cdr` crua. Defense in depth.


-- TENANT contoso
CREATE OR REPLACE VIEW cdr_contoso
  WITH (security_barrier = true) AS
  SELECT * FROM cdr WHERE tenant_id = 'contoso'
  WITH CHECK OPTION;

DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'cdr_reader_contoso') THEN
        CREATE ROLE cdr_reader_contoso LOGIN PASSWORD 'CHANGE_ME_contoso_reader';
    END IF;
END $$;

GRANT CONNECT ON DATABASE asterisk TO cdr_reader_contoso;
GRANT USAGE   ON SCHEMA public      TO cdr_reader_contoso;
GRANT SELECT  ON cdr_contoso        TO cdr_reader_contoso;


-- TENANT initech
CREATE OR REPLACE VIEW cdr_initech
  WITH (security_barrier = true) AS
  SELECT * FROM cdr WHERE tenant_id = 'initech'
  WITH CHECK OPTION;

DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'cdr_reader_initech') THEN
        CREATE ROLE cdr_reader_initech LOGIN PASSWORD 'CHANGE_ME_initech_reader';
    END IF;
END $$;

GRANT CONNECT ON DATABASE asterisk TO cdr_reader_initech;
GRANT USAGE   ON SCHEMA public      TO cdr_reader_initech;
GRANT SELECT  ON cdr_initech        TO cdr_reader_initech;


-- ---------------------------------------------------------------------
-- (Opcional) Row-Level Security global — habilita se quiser eliminar
-- TODA query crua na tabela cdr. Roles `cdr_reader_*` continuam OK via
-- view, mas qualquer outra role precisa de policy explicito.
-- ---------------------------------------------------------------------
-- ALTER TABLE cdr ENABLE ROW LEVEL SECURITY;
-- CREATE POLICY cdr_tenant_isolation ON cdr
--     USING (tenant_id = current_setting('app.tenant_id', true));

-- ---------------------------------------------------------------------
-- Auditoria: detecta drift acidental — qualquer role com acesso direto
-- a `cdr` (alem de cdr_writer/postgres) e' suspeito.
-- ---------------------------------------------------------------------
-- SELECT grantee, privilege_type
--   FROM information_schema.role_table_grants
--  WHERE table_name = 'cdr';
