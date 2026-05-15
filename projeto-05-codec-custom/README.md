# projeto-05-codec-custom

[![License: CC BY-NC 4.0](https://img.shields.io/badge/License-CC%20BY--NC%204.0-lightgrey.svg)](https://creativecommons.org/licenses/by-nc/4.0/)

Módulo C out-of-tree `codec_custom.so` que registra um codec demo
**`telco16`** (PCM linear 16-bit @ 16 kHz mono) no Asterisk 22, com
dois `ast_translator` (`telco16↔slin16`) integrados ao grafo de
transcoding via pivot SLINEAR.

> Contexto, decisões de design e trade-offs no **Capítulo 30** do
> livro [*Asterisk 22 — Especialista*](https://itelecompress.com/livros/asterisk-expert)
> (iTelecom Press) — projeto 05.

## Por que ler este projeto

- Esqueleto **idêntico** ao que você precisa para empacotar EVS,
  G.722.1, AMR-WB ou qualquer codec out-of-tree.
- Mostra o contrato real do `struct ast_translator` em Asterisk 22
  (mudou de Asterisk 16/18 — usa `src_codec`/`dst_codec` agora, não
  `srcfmt`/`dstfmt`).
- Documenta o caminho do core: `ast_codec_register` →
  `ast_register_translator` → core resolve via
  `ast_translator_build_path` (Dijkstra interno).

## Como `ast_translator` funciona

O Asterisk não traduz N×N. Cada codec implementa apenas
`codec ↔ slin*` (8/16/24/48 kHz) e o core escolhe o caminho mais
barato em runtime:

```
chan_A (telco16)                        chan_B (ulaw)
    │                                       │
    ▼ framein                                ▼ framein
 telco16toslin16                       ulawtoslin
    │                                       │
    └──────────► slin16 (pivot) ◄───────────┘
                    │
            bridge / mixagem
                    │
    ┌──────────────┴───────────────┐
    ▼ frameout                      ▼ frameout
 slin16totelco16                  slintoulaw
    │                                       │
    ▼ RTP                                   ▼ RTP
```

`framein` consome o frame do canal e empilha samples no `outbuf` do
translator. `frameout` é chamado pelo core e drena `outbuf` num
`ast_frame` `FRAME_VOICE` que volta pra árvore de bridges. A
separação permite buffering quando o frame de entrada tem tamanho
diferente do de saída — comum em codecs VBR (Opus, EVS).

## Estrutura

```
projeto-05-codec-custom/
├── Makefile                    # build out-of-tree (asterisk-dev headers)
├── README.md                   # este arquivo
├── docker-compose.yml          # Asterisk 22 + módulo compilado
├── src/
│   ├── codec_custom.c          # ~280L: translators + load_module
│   └── codec_custom.h          # tipos + constantes (frame size, sr)
├── etc/
│   ├── codec_custom.conf       # runtime config (frame_size_ms etc.)
│   └── extensions.conf.sample  # dialplan demo (Playback, Echo, Dial)
└── tests/
    ├── smoke.sh                # 5 passos: load → translation → call
    ├── sample-frame.raw        # 1 s 1 kHz @ 16 kHz mono (32 KB)
    └── sample-frame.README     # como regenerar com sox/ffmpeg
```

## Quickstart

```bash
# 1. Sobe o ambiente (debian:trixie + asterisk + módulo compilado)
docker compose up -d --build

# 2. Valida que o codec está registrado
docker compose exec asterisk asterisk -rx "module show like codec_custom"
docker compose exec asterisk asterisk -rx "core show translation recalc 5" \
    | grep telco16

# 3. Smoke test ponta-a-ponta
./tests/smoke.sh

# Saída esperada:
#  ✓ módulo carregado
#  ✓ telco16 listado em translation matrix
#  ✓ telco16 listado em codecs
#  ✓ originate aceito
#  ✓ sem canais pendentes
```

Build local sem Docker:

```bash
sudo apt-get install asterisk-dev pkg-config build-essential
make
sudo make install
sudo asterisk -rx "module load codec_custom.so"
sudo asterisk -rx "core show translation" | grep telco16
```

## Trade-offs: codec custom in-tree vs Opus padrão

| Aspecto                  | Codec custom (`codec_custom.so`)     | Opus já incluído              |
|--------------------------|--------------------------------------|-------------------------------|
| Tempo de implementação   | 1–3 dias (com lib pronta)            | Zero — `allow=opus` e pronto  |
| Latência de transcode    | Idêntica ao Opus se mesma sample rate| ~1 ms por hop                 |
| Risco de crash no core   | Alto — qualquer bug derruba Asterisk | Estável, testado em produção  |
| Bitrate adaptativo       | Você implementa                      | Nativo (6–510 kbps)           |
| FEC                      | Você implementa                      | Nativo                        |
| Licença/royalty          | Depende da lib (EVS = $$$$)          | BSD, sem royalty              |
| Interop VoLTE/3GPP       | Possível com EVS/AMR-WB              | Não — operadoras não aceitam  |
| Manutenção a cada major  | Risco de ABI break (22→23→24)        | Acompanha o release           |

**Regra prática:** só implemente codec custom se você precisa de **EVS
para VoLTE**, **G.722.1 sem mexer no core**, ou um codec interno num
appliance. Para qualquer caso de internet pública / WebRTC, Opus é
sempre a melhor escolha.

## Troubleshooting

### `core show translation` não lista o codec

Causas comuns, na ordem:

1. **`ast_codec_register` falhou** — verifique `/var/log/asterisk/full.log`
   para `codec_custom: ast_codec_register falhou`. Geralmente significa
   que outro módulo já registrou o mesmo nome. Renomeie em
   `TELCO16_CODEC_NAME` e recompile.
2. **Translator registrado antes do codec** — load_module respeita a
   ordem: codec primeiro, translators depois. Inverter quebra silenciosamente.
3. **Sample rate mismatch** — `src_codec.sample_rate` no translator tem
   que casar com `ast_codec.sample_rate`. Se você muda um, mude o outro.

### `Negotiation Failed` no INVITE

O endpoint PJSIP precisa permitir o codec explicitamente:

```ini
; pjsip.conf
[1001]
type = endpoint
allow = !all,telco16,slin16,ulaw
```

Sem isso, o `chan_pjsip` corta o codec da oferta SDP. Confirme com:

```bash
asterisk -rx "pjsip show endpoint 1001" | grep -i codec
```

### Módulo carrega mas SDP não oferece o codec

Falta `a=rtpmap` automático. O core monta `a=rtpmap` a partir do
`ast_codec.name` + `sample_rate`. Se seu codec usa fmtp parametrizado
(EVS: `br=13.2;bw=swb`), você precisa registrar uma `ast_format_def`
com hook `format_attr_format`, não só o `ast_codec`. Para o demo
`telco16`, o default basta.

### Crash em `frameout` com SIGSEGV

Quase sempre `desc_size` errado na struct do translator — você alocou
menos espaço do que `sizeof(struct codec_custom_pvt)` precisa. Confira
que `desc_size = sizeof(struct codec_custom_pvt)` está nas duas
structs (`telco16_to_slin16` e `slin16_to_telco16`).

### Codec aparece em `core show codecs` mas não em `core show translation`

`ast_codec_register` foi OK, mas algum `ast_register_translator`
retornou erro. Confira o `load_module` — ele reverte parcialmente em
caso de falha; rode `module reload codec_custom.so` e inspecione o
log com `core set verbose 5`.

## Próximos passos

- Trocar o "encode passthrough" pelos hooks reais da lib do
  fornecedor (`opus_encode`, `evs_encoder_process`, etc.).
- Implementar PLC nativo: setar `native_plc = 1` no `ast_translator`
  e adicionar callback `feedback()` para receber PLI/FIR do RTCP.
- Suportar fmtp parametrizado registrando `ast_format_def` com
  `format_attr_*` (bitrate, banda, FEC).
- Empacotar como `.deb` (cap. 22 do livro tem o pipeline pronto).

## Licença

Código sob **CC BY-NC 4.0** (Creative Commons Attribution-NonCommercial 4.0).
Uso comercial requer licença separada — entre em contato pela editora.

Repositório raiz: [github.com/itelecom-press-projetos/asterisk-expert](https://github.com/itelecom-press-projetos/asterisk-expert).
Livro: [*Asterisk 22 — Especialista*](https://itelecompress.com/livros/asterisk-expert) — iTelecom Press.
