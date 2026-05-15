# Topologia — Projeto 14: Alta Carga 5k CPS

Três nós dedicados, isolando signaling, media e application logic.

```
                        ┌──────────────────────────────┐
                        │       Carrier SIP (PSTN)     │
                        │       OperadoraX trunk       │
                        └──────────────┬───────────────┘
                                       │ SIP/UDP 5060
                                       ▼
            ┌──────────────────────────────────────────────────┐
            │  asterisk-sip  (signaling node)                  │
            │  c6i.xlarge — 4 vCPU, 8 GB                       │
            │  PJSIP + dialplan slim; sem RTP local            │
            │  rtp_engine = rtpengine -> 10.0.1.20             │
            └────────────┬───────────────────────┬─────────────┘
                         │ ng-protocol           │ AMI/ARI
                         │ (offer/answer)        │
                         │ UDP 2223              ▼
                         ▼                ┌──────────────────────┐
              ┌────────────────────┐      │  asterisk-app        │
              │  rtpengine         │◀────▶│  (business logic)    │
              │  c6i.2xlarge       │ ARI  │  c6i.large — 2 vCPU  │
              │  8 vCPU, 16 GB     │      │  Stasis apps,        │
              │  NIC 10G dedicada  │      │  external CDR        │
              │  xt_RTPENGINE      │      └──────────────────────┘
              │  modo kernel       │
              └─────────┬──────────┘
                        │ RTP 30000-60000
                        ▼
                 ┌──────────────┐
                 │  Endpoints   │
                 │  UA / GW     │
                 └──────────────┘
```

## Por que três nós?

- **asterisk-sip** só fala SIP. CPU dedicada para parser + dialplan, sem
  competição com fluxos RTP. Aguenta 5k CPS folgado com 4 vCPU.
- **rtpengine** absorve toda a mídia. Em modo kernel (`xt_RTPENGINE`), o
  pacote nunca sobe pro userland — latência adicional < 0,2 ms. Aguenta
  ~20k chamadas concorrentes com 8 vCPU + NIC 10G.
- **asterisk-app** roda Stasis/ARI para integrações pesadas (CDR custom,
  fraude, billing realtime). Crash aqui não derruba sinalização.

## Falha de cada nó

| Nó              | Crash isolado                                        |
|-----------------|------------------------------------------------------|
| asterisk-sip    | Para de aceitar INVITE — chamadas vivas continuam    |
| rtpengine       | Mídia das chamadas vivas é cortada (1-2s) — sinaliz. segue |
| asterisk-app    | Lógica de negócio degrada — telefonia básica segue   |

## Networking

- VPC interna: signaling node e media node no mesmo AZ, RTT < 0,5 ms.
- ng-protocol em VLAN privada — nunca exposto à internet.
- Mídia node com IP público (carrier RTP P2P) + IP privado (controle).
- Security Group: signaling 5060 público; rtpengine 30000-60000 público;
  ng-protocol 2223 só interno.
