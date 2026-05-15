// ----------------------------------------------------------------------------
// dashboard.js — wallboard live update via Server-Sent Events
//
// Connects to /events (backend wallboard.py), receives JSON snapshots and
// re-renders the cards. Reconnect is automatic (EventSource native behavior).
// ----------------------------------------------------------------------------

const SSE_URL = (window.SSE_URL || "/events");
const SLA_ALARM_THRESHOLD = 80;     // % atendidas <= 20s
const STALE_AFTER_MS = 10000;       // se nada chegar em 10s, marca desconectado

let lastEventMs = 0;

// ---------------------------------------------------------------------------
// Render helpers
// ---------------------------------------------------------------------------
function renderQueues(queues) {
    const root = document.getElementById("queues-cards");
    root.innerHTML = "";
    for (const [name, q] of Object.entries(queues)) {
        const card = document.createElement("div");
        card.className = "card queue";
        card.innerHTML = `
            <h3>${name.toUpperCase()}</h3>
            <div class="big">${q.waiting}</div>
            <div class="label">aguardando</div>
            <div class="metrics">
                <span>Atendidas (5m): <b>${q.answered_5m}</b></span>
                <span>Abandonadas (5m): <b>${q.abandoned_5m}</b></span>
                <span>Abandono: <b>${q.abandonment_rate.toFixed(1)}%</b></span>
            </div>
        `;
        if (q.waiting > 10) card.classList.add("alert");
        root.appendChild(card);
    }
}

function renderAgents(agents) {
    const root = document.getElementById("agents-grid");
    root.innerHTML = "";
    // 10 known agents
    for (let i = 100; i <= 109; i++) {
        const key = `PJSIP/agent-${i}`;
        const state = agents[key] || "OFFLINE";
        const el = document.createElement("div");
        el.className = `agent state-${state.toLowerCase().replace(/\s+/g, "-")}`;
        el.innerHTML = `<b>${i}</b><small>${state}</small>`;
        root.appendChild(el);
    }
}

function renderSLA(queues) {
    const root = document.getElementById("sla-cards");
    root.innerHTML = "";
    for (const [name, q] of Object.entries(queues)) {
        const slaCard = document.createElement("div");
        slaCard.className = "card sla";
        const sla = q.sla_pct;
        const value = (sla === null || sla === undefined) ? "--" : `${sla.toFixed(1)}%`;
        slaCard.innerHTML = `
            <h3>${name.toUpperCase()}</h3>
            <div class="big">${value}</div>
            <div class="label">SLA 5min</div>
        `;
        if (sla !== null && sla < SLA_ALARM_THRESHOLD) slaCard.classList.add("alert");
        root.appendChild(slaCard);
    }
}

function updateConn(connected) {
    const dot = document.getElementById("dot");
    const label = document.getElementById("conn-label");
    if (connected) {
        dot.className = "dot ok";
        label.textContent = "Conectado";
    } else {
        dot.className = "dot fail";
        label.textContent = "Desconectado / dados desatualizados";
    }
}

function updateTimestamp() {
    document.getElementById("ts").textContent =
        "Última atualização: " + new Date().toLocaleTimeString("pt-BR");
}

// ---------------------------------------------------------------------------
// SSE wiring
// ---------------------------------------------------------------------------
function connect() {
    const ev = new EventSource(SSE_URL);

    ev.onopen = () => {
        console.log("SSE open");
        updateConn(true);
    };

    ev.onerror = (e) => {
        console.warn("SSE error", e);
        updateConn(false);
        // EventSource reconnects automatically; nothing else to do
    };

    ev.onmessage = (msg) => {
        lastEventMs = Date.now();
        let payload;
        try {
            payload = JSON.parse(msg.data);
        } catch (err) {
            console.error("invalid SSE payload", msg.data);
            return;
        }
        if (payload.type === "ari_disconnected") {
            updateConn(false);
            return;
        }
        const data = payload.data || {};
        if (data.queues) {
            renderQueues(data.queues);
            renderSLA(data.queues);
        }
        if (data.agents) renderAgents(data.agents);
        updateTimestamp();
        updateConn(true);
    };
}

// Stale-check: even if EventSource thinks it's open, the backend might be
// silent. If we get no event in STALE_AFTER_MS, flip to disconnected.
setInterval(() => {
    if (lastEventMs && Date.now() - lastEventMs > STALE_AFTER_MS) {
        updateConn(false);
    }
}, 2000);

document.addEventListener("DOMContentLoaded", connect);
