/*
 * codec_custom.h — Codec custom "telco16" (Asterisk 22)
 *
 * Header compartilhado entre codec_custom.c, eventuais helpers de
 * empacotamento RTP e código de teste. O codec demo "telco16" é um
 * PCM linear 16-bit signed @ 16 kHz mono, frame de 20 ms (320 samples,
 * 640 bytes). A intenção é didática: o esqueleto de translator
 * (newpvt / framein / frameout / destroy) é idêntico ao que você usa
 * para EVS, G.722.1, AMR-WB ou qualquer codec out-of-tree. O encode
 * real seria simplesmente "passa-pra-cima" o buffer slin16 (telco16 é
 * isomórfico a slin16); para um codec não trivial você plugaria a lib
 * vendor (libopus, opencore-amrwb, lib3gpp-evs, etc.) nos hooks
 * encode_frame() / decode_frame() abaixo.
 *
 * Refs:
 *   RFC 3551 §4.5.11   — payload type para PCM linear (L16)
 *   RFC 4566 §6        — atributos rtpmap / fmtp
 *   include/asterisk/translate.h   — contrato do ast_translator
 *   include/asterisk/format.h      — ast_format_def / sample_rate
 */

#ifndef CODEC_CUSTOM_H
#define CODEC_CUSTOM_H

#include <stdint.h>

#include <asterisk.h>
#include <asterisk/frame.h>
#include <asterisk/translate.h>
#include <asterisk/format.h>
#include <asterisk/format_cache.h>
#include <asterisk/module.h>

/* ===== Parâmetros do codec demo "telco16" ===== */

/* Nome curto exposto ao core (aparece em `core show translation`) */
#define TELCO16_CODEC_NAME      "telco16"

/* Sample rate em Hz. Wideband, casa com slin16 pivot. */
#define TELCO16_SAMPLE_RATE     16000

/* Frame padrão = 20 ms. 20 ms @ 16 kHz = 320 samples. */
#define TELCO16_FRAME_MS        20
#define TELCO16_FRAME_SAMPLES   320                /* 16000 * 0.02 */
#define TELCO16_FRAME_BYTES     (TELCO16_FRAME_SAMPLES * 2) /* int16 LE */

/* Faixa de payload type RFC. Codec novo SEMPRE dinâmico (96..127). */
#define TELCO16_DEFAULT_PT      96

/* Limites operacionais — buffer pvt do translator. Aceitamos até 60 ms
 * por trip do core, mas o default fica em 20 ms. Frames maiores que
 * isso são raros (links satellite) e o core agrega via framein(). */
#define TELCO16_BUF_SAMPLES     (TELCO16_FRAME_SAMPLES * 3)
#define TELCO16_BUF_BYTES       (TELCO16_BUF_SAMPLES * 2)

/* ===== Estado privado do translator =====
 *
 * Asterisk aloca um pvt por instância de translator (uma por canal).
 * `outbuf` reservado para acumular saída quando framein consome menos
 * samples do que frameout drena. `samples` é o write-cursor em samples
 * (não bytes) para encaixar com ast_frame.samples. */
struct codec_custom_pvt {
    int16_t outbuf[TELCO16_BUF_SAMPLES];
    int     samples;        /* samples válidos em outbuf */
    int     pt;             /* payload type negociado (debug) */
    /* Hook para state da lib vendor. Em telco16 não usamos —
     * mas é onde libopus_state_t* ou ev_state_t* viveria. */
    void   *vendor_state;
};

/* Hooks "vendor" — em codec real chamam a lib do fornecedor.
 * Telco16 é isomorfo a slin16, então essas funções viram memcpy. */
int  codec_custom_encode(struct codec_custom_pvt *pvt,
                         const int16_t *pcm_in, int samples,
                         uint8_t *out, int out_max);
int  codec_custom_decode(struct codec_custom_pvt *pvt,
                         const uint8_t *enc_in, int bytes,
                         int16_t *pcm_out, int pcm_max);

#endif /* CODEC_CUSTOM_H */
