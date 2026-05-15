# Projeto 09 — Mini Call Center (Asterisk 22 + Wallboard Real-time)

Plataforma ACD mínima viável com 10 agentes, 3 filas (vendas, suporte,
financeiro), skill-routing via `penalty`, gravação seletiva por skill,
wallboard event-driven (ARI WebSocket → SSE → JS) e métricas SLA em
Postgres alimentadas pelo `queue_log`.

> Companion do capítulo 34 do livro **Asterisk 22 Especialista**
> (iTelecom Press). O capítulo discute as decisões; este repo entrega
> o código pronto para rodar.

---

## Arquitetura

```
[ trunk SIP / sipp ]
        │ INVITE 4000
        ▼
   ┌─────────────────────────┐       ┌──────────────────┐
   │   Asterisk 22           │──ARI─▶│ wallboard.py     │──SSE─▶ frontend
   │   queues.conf           │  WS   │ (FastAPI + Redis)│
   │   extensions.conf       │       └──────────────────┘
   │   pjsip.conf (10 PAs)   │
   │   MixMonitor seletivo   │──AMI─▶┌──────────────────┐
   │   queue_log + CEL       │ CEL   │ recorder.py      │──INSERT─▶ Postgres
   └─────────────────────────┘       └──────────────────┘
```

## Quickstart

```bash
git clone https://github.com/itelecom-press-projetos/asterisk-expert
cd asterisk-expert/projeto-09-call-center-mini

make build               # builda imagens wallboard + recorder
make up                  # docker-compose up -d
make logs                # acompanha logs

# acesso:
#   wallboard UI:  http://localhost:8080
#   wallboard API: http://localhost:8000/snapshot
#   asterisk CLI:  docker exec -it cc-asterisk asterisk -rvvv
#   postgres:      psql -h localhost -U callcenter -d callcenter
```

Registrar um softphone (Zoiper, Linphone, MicroSIP) em
`agent-100 / changeme-100` para o servidor `localhost:5060`. Discar `*551`
faz login na fila vendas; `*56` desloga; `*57` pausa; `*58` despausa.

Para simular tráfego inbound:

```bash
./tests/load-test.sh             # 50 chamadas em 2 minutos
```

## Estrutura

```
projeto-09-call-center-mini/
├── etc/                   # configuração do Asterisk
│   ├── queues.conf        # 3 filas + skill routing por penalty
│   ├── extensions.conf    # dialplan inbound + IVR + login/pausa
│   ├── pjsip.conf         # 10 endpoints PJSIP (agent-100..109)
│   ├── queue_rules.conf   # escalation (priority bump)
│   └── cel.conf           # eventos CEL para recorder.py
├── backend/
│   ├── wallboard.py       # FastAPI + ARI WS + Redis + SSE
│   ├── recorder.py        # CEL APP_START → Postgres
│   ├── schema.sql         # tabelas + view sla_5min
│   ├── requirements.txt
│   ├── Dockerfile.wallboard
│   └── Dockerfile.recorder
├── frontend/
│   ├── index.html         # wallboard estático
│   ├── dashboard.js       # cliente SSE + render
│   └── style.css          # tema dark, alarme visual
├── tests/
│   ├── sipp-caller.xml    # UAC simulando inbound
│   └── load-test.sh       # 50 calls / 2min com sipp
├── nginx.conf             # serve front + proxy SSE
├── docker-compose.yml
├── Makefile
└── README.md
```

## Troubleshooting

### ARI WebSocket: 401 Unauthorized

O `wallboard.py` usa `ariuser:aripass` por padrão. Configure no Asterisk:

```ini
; /etc/asterisk/ari.conf
[general]
enabled = yes
pretty = yes

[ariuser]
type = user
read_only = no
password = aripass

; /etc/asterisk/http.conf
[general]
enabled = yes
bindaddr = 0.0.0.0
bindport = 8088
```

Recarregue: `asterisk -rx "module reload res_ari.so res_http_websocket.so"`.

### WebSocket caiu e wallboard não recupera

O `wallboard.py` tem reconnect com backoff exponencial (1s → 30s). Se você
vê o dot vermelho permanente no front, cheque:

```bash
docker logs cc-wallboard | tail -50
docker exec cc-asterisk asterisk -rx "ari show status"
```

### Agente não consegue logar (`*551`)

1. Verifique se o ramal está registrado: `pjsip show contacts`
2. Verifique se a fila aceita o membro: `queue show vendas`
3. `AddQueueMember` falha silenciosamente se a fila não existe — confira
   `queues.conf` carregou: `queue show`

### `recorder.py` não indexa gravações

1. Confirme que o CEL está habilitado: `cel show status`
2. Confirme que o AMI aceita login do user `recorder`: cheque
   `manager.conf` e que tem `read = cel,call,manager`
3. Olhe logs: `docker logs cc-recorder`

### Performance

- Mais de 100 PAs → considere mover Redis para instância separada e
  usar `RedisCluster` no `wallboard.py`.
- SSE em escala (1k+ clientes simultâneos) → trocar `asyncio.Queue` por
  fan-out via Redis pub/sub.

## Licença

CC BY-NC 4.0 — Use e modifique livremente para fins não-comerciais.
Atribuição: iTelecom Press, livro **Asterisk 22 Especialista**.

Para uso comercial, contate iTelecom Press: <https://itelecompress.com>.
