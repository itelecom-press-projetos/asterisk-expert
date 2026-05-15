/*
 * codec_custom.c — Codec custom "telco16" para Asterisk 22
 *
 * Registra um codec wideband demo e dois translators (telco16↔slin16)
 * usando o esquema canônico do core:
 *
 *     codec_A  ──┐                          ┌── codec_B
 *                ▼   ast_translator_path()  ▼
 *               slin16  ◄─── pivot SLINEAR ───►  slin16
 *                ▲                              ▲
 *     codec_C  ──┘                          └── codec_D
 *
 * O core usa Dijkstra interno (ast_translator_build_path / table_cost)
 * para escolher o caminho de menor custo entre dois formatos; cada
 * translator informa um custo na struct e o core soma. Implementando
 * só telco16→slin16 e slin16→telco16, o codec passa a coexistir com
 * G.711, G.722, Opus e qualquer outro registrado — sem N×N.
 *
 * Threading: o core chama framein/frameout serializados por instância
 * (uma por canal). Nada de lock interno — só não compartilhe pvt
 * entre threads. newpvt aloca, destroy libera.
 *
 * Refs:
 *   include/asterisk/translate.h    — struct ast_translator + helpers
 *   include/asterisk/format.h       — ast_format_def
 *   codecs/codec_g722.c (upstream)  — referência canônica de pivot wb
 *   codecs/codec_opus.c (upstream)  — referência de codec dinâmico
 *   RFC 3551                        — RTP A/V profile, payload types
 *   RFC 4566 §6 (a=rtpmap/a=fmtp)   — descrição SDP de codec dinâmico
 */

#include "codec_custom.h"

#include <string.h>

#include <asterisk/codec.h>
#include <asterisk/logger.h>
#include <asterisk/utils.h>
#include <asterisk/config.h>
#include <asterisk/cli.h>

#define AST_MODULE_SELF_SYM    __internal_codec_custom_self

/* ===== Helpers vendor (telco16 é trivial; lib real plugaria aqui) ==== */

/*! \brief Encode slin16 → telco16. Como o codec demo é PCM linear
 *  isomórfico ao pivot, apenas copia os bytes. Numa lib real (ex.
 *  libopus), aqui chamaria opus_encode() e devolveria o tamanho
 *  comprimido. */
int codec_custom_encode(struct codec_custom_pvt *pvt,
                        const int16_t *pcm_in, int samples,
                        uint8_t *out, int out_max)
{
    int need = samples * (int)sizeof(int16_t);
    if (need > out_max) {
        ast_log(LOG_WARNING, "telco16 encode: out buffer pequeno (%d < %d)\n",
                out_max, need);
        return -1;
    }
    memcpy(out, pcm_in, need);
    (void)pvt;
    return need;
}

/*! \brief Decode telco16 → slin16. Idem encode (passa-pra-cima). */
int codec_custom_decode(struct codec_custom_pvt *pvt,
                        const uint8_t *enc_in, int bytes,
                        int16_t *pcm_out, int pcm_max)
{
    int samples = bytes / (int)sizeof(int16_t);
    if (samples > pcm_max) {
        ast_log(LOG_WARNING, "telco16 decode: pcm buffer pequeno (%d < %d)\n",
                pcm_max, samples);
        return -1;
    }
    memcpy(pcm_out, enc_in, bytes);
    (void)pvt;
    return samples;
}

/* ===== Translator: telco16 → slin16 ================================ */

/*! \brief newpvt: aloca/inicializa state do translator. Chamado uma
 *  vez por instância (canal). Aqui só zeramos o buffer interno e
 *  inicializamos vendor_state se a lib real exigisse (opus_decoder_create
 *  por exemplo). */
static int telco16toslin16_newpvt(struct ast_trans_pvt *pvt)
{
    struct codec_custom_pvt *cpvt = pvt->pvt;
    memset(cpvt, 0, sizeof(*cpvt));
    cpvt->pt = TELCO16_DEFAULT_PT;
    return 0;
}

/*! \brief destroy: libera state do translator. Pareada com newpvt. */
static void telco16toslin16_destroy(struct ast_trans_pvt *pvt)
{
    struct codec_custom_pvt *cpvt = pvt->pvt;
    /* Em codec real: opus_decoder_destroy(cpvt->vendor_state); etc. */
    (void)cpvt;
}

/*! \brief framein: recebe um ast_frame do canal e empilha no outbuf
 *  do translator. Não devolve frame — frameout drena depois. */
static int telco16toslin16_framein(struct ast_trans_pvt *pvt,
                                   struct ast_frame *f)
{
    struct codec_custom_pvt *cpvt = pvt->pvt;
    int16_t *pcm = (int16_t *)(pvt->outbuf.i16 + pvt->samples);
    int room    = TELCO16_BUF_SAMPLES - pvt->samples;

    int got = codec_custom_decode(cpvt, f->data.ptr, f->datalen,
                                  pcm, room);
    if (got < 0) {
        ast_log(LOG_WARNING, "telco16: drop frame (datalen=%d)\n",
                f->datalen);
        return -1;
    }
    pvt->samples  += got;
    pvt->datalen  += got * (int)sizeof(int16_t);
    return 0;
}

/* ===== Translator: slin16 → telco16 ================================ */

static int slin16totelco16_newpvt(struct ast_trans_pvt *pvt)
{
    struct codec_custom_pvt *cpvt = pvt->pvt;
    memset(cpvt, 0, sizeof(*cpvt));
    cpvt->pt = TELCO16_DEFAULT_PT;
    return 0;
}

static void slin16totelco16_destroy(struct ast_trans_pvt *pvt)
{
    (void)pvt;
}

/*! \brief framein no sentido encode: pega slin16 do core, comprime
 *  para telco16. Como o demo é "passthrough", custo é 0. */
static int slin16totelco16_framein(struct ast_trans_pvt *pvt,
                                   struct ast_frame *f)
{
    struct codec_custom_pvt *cpvt = pvt->pvt;
    uint8_t *out = (uint8_t *)pvt->outbuf.uc + pvt->datalen;
    int room = TELCO16_BUF_BYTES - pvt->datalen;

    int samples = f->samples > 0 ? f->samples : (f->datalen / 2);
    int wrote = codec_custom_encode(cpvt,
                                    (const int16_t *)f->data.ptr,
                                    samples, out, room);
    if (wrote < 0) {
        ast_log(LOG_WARNING, "telco16: encode dropou (samples=%d)\n",
                samples);
        return -1;
    }
    pvt->samples += samples;
    pvt->datalen += wrote;
    return 0;
}

/* ===== Structs de translator =======================================
 *
 * Campos chave:
 *   .src_codec/.dst_codec : tipo+nome+sample_rate (devem casar com
 *                           ast_codec registrado em codec_custom_codec)
 *   .format               : nome do format alvo (lookup em format_cache)
 *   .newpvt/.framein/...  : callbacks; sem framein → core pula
 *   .desc_size            : tamanho do struct privado (alocado pelo core
 *                           e exposto em pvt->pvt)
 *   .buffer_samples       : capacidade do outbuf em samples
 *   .buf_size             : capacidade do outbuf em bytes
 *   .native_plc           : 1 se o codec faz PLC interno (False aqui)
 */

static struct ast_translator telco16_to_slin16 = {
    .name           = "telco16toslin16",
    .src_codec      = {
        .name        = TELCO16_CODEC_NAME,
        .type        = AST_MEDIA_TYPE_AUDIO,
        .sample_rate = TELCO16_SAMPLE_RATE,
    },
    .dst_codec      = {
        .name        = "slin",
        .type        = AST_MEDIA_TYPE_AUDIO,
        .sample_rate = TELCO16_SAMPLE_RATE,
    },
    .format         = "slin16",
    .newpvt         = telco16toslin16_newpvt,
    .framein        = telco16toslin16_framein,
    .destroy        = telco16toslin16_destroy,
    .desc_size      = sizeof(struct codec_custom_pvt),
    .buffer_samples = TELCO16_BUF_SAMPLES,
    .buf_size       = TELCO16_BUF_BYTES,
};

static struct ast_translator slin16_to_telco16 = {
    .name           = "slin16totelco16",
    .src_codec      = {
        .name        = "slin",
        .type        = AST_MEDIA_TYPE_AUDIO,
        .sample_rate = TELCO16_SAMPLE_RATE,
    },
    .dst_codec      = {
        .name        = TELCO16_CODEC_NAME,
        .type        = AST_MEDIA_TYPE_AUDIO,
        .sample_rate = TELCO16_SAMPLE_RATE,
    },
    .format         = TELCO16_CODEC_NAME,
    .newpvt         = slin16totelco16_newpvt,
    .framein        = slin16totelco16_framein,
    .destroy        = slin16totelco16_destroy,
    .desc_size      = sizeof(struct codec_custom_pvt),
    .buffer_samples = TELCO16_BUF_SAMPLES,
    .buf_size       = TELCO16_BUF_BYTES,
};

/* ===== Codec registration ===========================================
 *
 * ast_codec é o "documento de identidade" do codec — nome, tipo, sample
 * rate, default ms, min/max ms. Sem registrar isso o translator nem
 * tem como ser encontrado: o lookup por nome (ast_codec_get) falha e o
 * SDP do chan_pjsip ignora o codec na negociação.
 */

static int telco16_samples_count(struct ast_frame *frame)
{
    /* 1 sample = 2 bytes (int16 LE). Resposta usada pelo core para
     * conta de duração / jitter buffer / RTP timestamp. */
    return frame->datalen / 2;
}

static struct ast_codec codec_custom_codec = {
    .name        = TELCO16_CODEC_NAME,
    .description = "Codec demo telco16 (PCM L16 16 kHz, RFC 3551 §4.5.11)",
    .type        = AST_MEDIA_TYPE_AUDIO,
    .sample_rate = TELCO16_SAMPLE_RATE,
    .minimum_ms  = TELCO16_FRAME_MS,
    .maximum_ms  = 60,
    .default_ms  = TELCO16_FRAME_MS,
    .minimum_bytes = TELCO16_FRAME_BYTES,
    .samples_count = telco16_samples_count,
};

/* ===== Load / unload ================================================
 *
 * Ordem importa:
 *   1. ast_codec_register     — codec entra no catálogo
 *   2. ast_register_translator (x2) — paths vira candidato no Dijkstra
 *
 * Unload faz o oposto. Se algum passo falhar, REVERTE os anteriores
 * antes de devolver AST_MODULE_LOAD_DECLINE — module leak destrói
 * o `module unload` mais tarde.
 */

static int load_module(void)
{
    if (ast_codec_register(&codec_custom_codec)) {
        ast_log(LOG_ERROR, "telco16: ast_codec_register falhou\n");
        return AST_MODULE_LOAD_DECLINE;
    }

    if (ast_register_translator(&telco16_to_slin16)) {
        ast_log(LOG_ERROR, "telco16: register telco16→slin16 falhou\n");
        return AST_MODULE_LOAD_DECLINE;
    }

    if (ast_register_translator(&slin16_to_telco16)) {
        ast_log(LOG_ERROR, "telco16: register slin16→telco16 falhou\n");
        ast_unregister_translator(&telco16_to_slin16);
        return AST_MODULE_LOAD_DECLINE;
    }

    ast_log(LOG_NOTICE,
            "codec_custom: telco16 registrado "
            "(%d Hz, %d-byte/%d-ms frame, pt dinâmico)\n",
            TELCO16_SAMPLE_RATE, TELCO16_FRAME_BYTES, TELCO16_FRAME_MS);
    return AST_MODULE_LOAD_SUCCESS;
}

static int unload_module(void)
{
    int res = 0;
    res |= ast_unregister_translator(&slin16_to_telco16);
    res |= ast_unregister_translator(&telco16_to_slin16);
    /* ast_codec não tem unregister explícito em runtime — o core
     * gerencia ciclo de vida do catálogo. */
    return res;
}

AST_MODULE_INFO_STANDARD(ASTERISK_GPL_KEY,
    "Codec custom telco16 (demo wideband 16 kHz)");
