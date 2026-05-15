# projeto-06-geo-routing

[![CI](https://github.com/itelecom-press-projetos/asterisk-expert/actions/workflows/ci.yml/badge.svg)](https://github.com/itelecom-press-projetos/asterisk-expert/actions)
[![License: CC BY-NC 4.0](https://img.shields.io/badge/License-CC%20BY--NC%204.0-lightgrey.svg)](https://creativecommons.org/licenses/by-nc/4.0/)

Cluster Asterisk 22 multi-região (us-east-1, sa-east-1, eu-west-1) com
**OpenSIPS 3.5 dispatcher** na borda fazendo roteamento por geolocalização
(GeoIP2 / MaxMind) e **failover automático cross-region** quando uma
região cai. Inclui Terraform para provisionar AWS, Ansible para configurar
os nós, e `docker-compose.yml` para rodar tudo localmente sem nuvem.

> Veja contexto, decisões de design (Route 53 GSLB vs Anycast, dispatcher
> weights, LGPD para gravação) e trade-offs no **Capítulo 31** do livro
> [*Asterisk 22 — Especialista*](https://itelecompress.com/livros/asterisk-expert)
> (iTelecom Press).

## Pré-requisitos

| Componente   | Versão mínima | Pacote / como instalar                     |
|--------------|---------------|--------------------------------------------|
| Terraform    | 1.5           | `brew install terraform`                   |
| Ansible      | 2.15          | `pipx install ansible-core`                |
| AWS CLI v2   | 2.13          | `brew install awscli`                      |
| Docker + compose | 24+        | `docker.io docker-compose-v2`              |
| SIPp (opcional) | 3.6        | `apt install sip-tester`                   |
| jq (opcional) | -            | `brew install jq`                          |

E uma conta AWS com permissões `ec2:*`, `s3:*`, `iam:*` nas 3 regiões.

## Arquitetura

```
   Caller (BR)                Caller (US)               Caller (EU)
        │                          │                         │
        └────────────┬─────────────┴────────────┬────────────┘
                     │                          │
                     ▼                          ▼
            ┌────────────────────────────────────────┐
            │   OpenSIPS Edge (LB)                   │
            │   geoip2_country() → setid             │
            │   ds_select_dst(setid, RR, failover)   │
            └─┬──────────────┬───────────────┬───────┘
              │ setid=1      │ setid=2       │ setid=3
              ▼              ▼               ▼
        ┌──────────┐   ┌──────────┐    ┌──────────┐
        │ Asterisk │   │ Asterisk │    │ Asterisk │
        │ us-east-1│   │ eu-west-1│    │ sa-east-1│
        └────┬─────┘   └────┬─────┘    └────┬─────┘
             │              │               │
             ▼              ▼               ▼
        ┌──────────┐   ┌──────────┐    ┌──────────┐
        │ S3 rec   │   │ S3 rec   │    │ S3 rec   │
        │ us       │   │ eu       │    │ sa       │
        └─────┬────┘   └─────┬────┘    └─────┬────┘
              └──── replicação async ────────┘
                         ▼
                ┌────────────────┐
                │ S3 global      │
                │ (auditoria)    │
                └────────────────┘
```

## Quickstart — AWS (produção)

```bash
# 1. Importar chave SSH para as 3 regiões
for r in us-east-1 sa-east-1 eu-west-1; do
  aws ec2 import-key-pair --region $r --key-name geo-routing-key \
    --public-key-material fileb://~/.ssh/id_ed25519.pub
done

# 2. Provisionar infra (Terraform)
cd terraform/
terraform init
terraform apply -var "key_name=geo-routing-key"
# (Outputs mostram IPs públicos das 3 EC2 + LB OpenSIPS)

# 3. Gerar inventory a partir dos outputs
terraform output -raw ansible_inventory_snippet > ../ansible/inventory

# 4. Provisionar serviços (Ansible)
cd ../ansible/
ansible-playbook -i inventory site.yml --private-key ~/.ssh/id_ed25519

# 5. Validar
ssh admin@<opensips-lb-ip> sudo opensips-cli -x mi ds_list
```

## Quickstart — local (sem AWS)

```bash
# Sobe 3 Asterisks + 1 OpenSIPS num único host
docker compose up -d

# Smoke test
sipp -sf tests/sipp-scenario.xml -s test 127.0.0.1:5060 -m 5

# Logs do dispatcher
docker compose logs -f opensips | grep "Dispatch country"
```

## Teste de failover

```bash
export OPENSIPS_LB_HOST=$(terraform -chdir=terraform output -raw opensips_lb_ip)

# Derruba sa-east-1 e cronometra detecção do dispatcher
./tests/failover-test.sh sa-east-1
# Saída esperada: "PASS: failover detectado em ~60-90s"

# Restaura
./tests/failover-test.sh --restore sa-east-1
```

## Estrutura

```
projeto-06-geo-routing/
├── README.md
├── docker-compose.yml
├── terraform/
│   ├── main.tf                # 3 EC2 + LB + S3 + replicação cross-region
│   ├── variables.tf
│   └── outputs.tf
├── ansible/
│   ├── site.yml               # Playbook principal
│   ├── inventory.example
│   └── roles/
│       ├── asterisk/tasks/main.yml
│       └── opensips/tasks/main.yml
├── opensips/
│   ├── opensips.cfg           # Routing logic + geoip2 dispatch
│   ├── dispatcher.list        # 3 setids com backup cross-region
│   └── geoip2.cfg
├── asterisk/
│   ├── pjsip.conf             # Base genérica
│   ├── pjsip-us-east-1.conf   # Override regional (external_*)
│   ├── pjsip-sa-east-1.conf
│   ├── pjsip-eu-west-1.conf
│   └── extensions.conf        # Dialplan idêntico nos 3 nós
└── tests/
    ├── failover-test.sh       # Stop EC2 + cronometra dispatcher
    └── sipp-scenario.xml      # INVITE BR vs US para validar geo
```

## Custo estimado AWS (mês)

| Recurso                   | Qtd | Preço unit/mês | Subtotal |
|---------------------------|-----|----------------|----------|
| EC2 t3.medium spot        | 3   | ~$10           | $30      |
| EC2 t3.small (LB OpenSIPS)| 1   | ~$8            | $8       |
| S3 Standard-IA (50 GB/mês)| 4   | ~$0.5          | $2       |
| S3 Cross-Region Replication| -  | ~$2 (transfer) | $2       |
| Data transfer out         | -   | ~$5            | $5       |
| **Total**                 |     |                | **~$47** |

Pode subir para ~$100-150 se houver tráfego real significativo (RTP egress
cobra por GB e RTP de chamada SIP é ~80 kbps).

## Boas práticas embutidas

- **OpenSIPS é router SIP, Asterisk é endpoint SIP** — separação rígida.
- **Dispatcher com backup cross-region** — failover sem script externo.
- **Gravação local + replicação async** — LGPD/GDPR compliance arquitetural.
- **Spot instances para nós Asterisk** — corta 60–70% do custo de compute.
- **Probe OPTIONS a cada 30 s** — detecta nó morto em ~60 s.
- **S3 versioning + IAM separado de replicação** — auditoria à prova de
  deleção acidental.

## Licenciamento

Código sob CC BY-NC 4.0. Uso comercial requer licença separada — veja `LICENSE`
no repositório raiz.
