-- ----------------------------------------------------------------------------
-- schema.sql — Mini Call Center metadata store
-- Postgres 16+. Run with: psql -U callcenter -d callcenter -f schema.sql
-- ----------------------------------------------------------------------------

-- ----------------------------------------------------------------------------
-- queue_log: events Asterisk writes to /var/log/asterisk/queue_log
-- Loaded via Logstash/Vector or a tail-and-COPY sidecar (out of scope here).
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS queue_log (
    id            BIGSERIAL PRIMARY KEY,
    ts            TIMESTAMPTZ NOT NULL,
    callid        TEXT,
    queue         TEXT,
    agent         TEXT,
    event         TEXT NOT NULL,           -- ENTERQUEUE, CONNECT, COMPLETECALLER, ABANDON, ...
    data1         TEXT,
    data2         TEXT,
    data3         TEXT,
    data4         TEXT,
    holdtime      INT,                      -- segundos de espera (CONNECT/ABANDON)
    duration      INT                       -- segundos de conversa (COMPLETE*)
);
CREATE INDEX IF NOT EXISTS idx_qlog_ts    ON queue_log (ts DESC);
CREATE INDEX IF NOT EXISTS idx_qlog_queue ON queue_log (queue, ts DESC);
CREATE INDEX IF NOT EXISTS idx_qlog_event ON queue_log (event, ts DESC);

-- ----------------------------------------------------------------------------
-- recordings: indexed by recorder.py via CEL APP_START + HANGUP
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS recordings (
    uniqueid          TEXT PRIMARY KEY,
    linkedid          TEXT,
    agent             TEXT,
    skill             TEXT NOT NULL,
    tenant            TEXT NOT NULL DEFAULT 'default',
    started_at        TIMESTAMPTZ NOT NULL,
    ended_at          TIMESTAMPTZ,
    duration_seconds  INT,
    path              TEXT NOT NULL,
    s3_key            TEXT,
    retention_days    INT NOT NULL DEFAULT 90
);
CREATE INDEX IF NOT EXISTS idx_rec_agent  ON recordings (agent, started_at DESC);
CREATE INDEX IF NOT EXISTS idx_rec_skill  ON recordings (skill, started_at DESC);
CREATE INDEX IF NOT EXISTS idx_rec_tenant ON recordings (tenant, started_at DESC);

-- ----------------------------------------------------------------------------
-- agent_states: snapshot table updated by wallboard.py (best-effort cache)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS agent_states (
    agent          TEXT PRIMARY KEY,
    state          TEXT NOT NULL,
    paused         BOOLEAN NOT NULL DEFAULT FALSE,
    pause_reason   TEXT,
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------------------
-- calls: high-level call summary (derived from queue_log after COMPLETE/ABANDON)
-- Could be a materialized view; left as a regular table for simplicity.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS calls (
    callid        TEXT PRIMARY KEY,
    queue         TEXT,
    agent         TEXT,
    enter_ts      TIMESTAMPTZ,
    answer_ts     TIMESTAMPTZ,
    hangup_ts     TIMESTAMPTZ,
    holdtime      INT,
    talktime      INT,
    disposition   TEXT
);
CREATE INDEX IF NOT EXISTS idx_calls_queue ON calls (queue, enter_ts DESC);

-- ----------------------------------------------------------------------------
-- View sla_5min: Service Level por fila, bucket de 1 minuto, janela de 5min
-- % atendidas em <= 20s sobre total que entrou na fila.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW sla_5min AS
SELECT
    queue,
    date_trunc('minute', ts) AS bucket,
    COUNT(*) FILTER (WHERE event = 'ENTERQUEUE')                                   AS entered,
    COUNT(*) FILTER (WHERE event = 'CONNECT')                                      AS connected,
    COUNT(*) FILTER (WHERE event = 'CONNECT' AND holdtime <= 20)                   AS within_sla,
    COUNT(*) FILTER (WHERE event = 'ABANDON')                                      AS abandoned,
    ROUND(
        100.0 *
        COUNT(*) FILTER (WHERE event = 'CONNECT' AND holdtime <= 20)::numeric /
        NULLIF(COUNT(*) FILTER (WHERE event = 'ENTERQUEUE'), 0),
        1
    ) AS sla_pct
FROM queue_log
WHERE ts > now() - interval '5 minutes'
GROUP BY queue, bucket
ORDER BY queue, bucket DESC;

-- ----------------------------------------------------------------------------
-- View abandonment_15min: taxa de abandono por fila em janela de 15min
-- ----------------------------------------------------------------------------
CREATE OR REPLACE VIEW abandonment_15min AS
SELECT
    queue,
    COUNT(*) FILTER (WHERE event = 'ENTERQUEUE')                              AS entered,
    COUNT(*) FILTER (WHERE event = 'ABANDON')                                 AS abandoned,
    ROUND(
        100.0 *
        COUNT(*) FILTER (WHERE event = 'ABANDON')::numeric /
        NULLIF(COUNT(*) FILTER (WHERE event = 'ENTERQUEUE'), 0),
        1
    ) AS abandonment_pct
FROM queue_log
WHERE ts > now() - interval '15 minutes'
GROUP BY queue;
