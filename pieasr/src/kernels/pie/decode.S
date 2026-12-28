// SPDX-FileCopyrightText: 2026 Boumedine Billal
// SPDX-License-Identifier: Apache-2.0

// The decode kernels on PIE: 2/4-bit weight codes to int8 levels through a table. C reference: ../c/decode.c.
#include "macros.inc"

    .text

// void pq_decode2(const uint8_t *codes, int nbytes, const uint32_t *lut, int8_t *out)
// nbytes a multiple of 16; each code byte b -> the 4 bytes of lut[b].
// Uses esp.vldext.u8.ip (single-instr u8->u16 zero-extend), software-pipelined prefetch of the next
// 16 code bytes behind the 4 stores, 4-way interleaved gathers, and esp.lp.setup zero-overhead loop.
FUNC pq_decode2
    .global pq_decode2_il
    .type   pq_decode2_il, @function
pq_decode2_il:
    srli    a1, a1, 4                   // blocks of 16 code bytes
    beqz    a1, 2f
    esp.vldext.u8.ip q4, q5, a0, 16     // q4: bytes 0..7 as u16, q5: bytes 8..15 as u16
    addi    a1, a1, -1
    beqz    a1, 1f
    esp.lp.setup    0, a1, 0f
        GATHER16_IL q0, q1, q2, q3, q4, q5, a2
        esp.vldext.u8.ip q4, q5, a0, 16 // prefetch next 16 code bytes behind stores
        esp.vst.128.ip  q0, a3, 16
        esp.vst.128.ip  q1, a3, 16
        esp.vst.128.ip  q2, a3, 16
    0:  esp.vst.128.ip  q3, a3, 16
1:
    GATHER16_IL q0, q1, q2, q3, q4, q5, a2
    esp.vst.128.ip  q0, a3, 16
    esp.vst.128.ip  q1, a3, 16
    esp.vst.128.ip  q2, a3, 16
    esp.vst.128.ip  q3, a3, 16
2:
    ret

// void pq_decode4(const uint8_t *codes, int nbytes, const uint32_t *lut, int8_t *out)
// nbytes a multiple of 16; each code byte b -> the 2 low bytes of lut[b]
FUNC pq_decode4
    srli    a1, a1, 4
    beqz    a1, 2f
    esp.vldext.u8.ip q4, q5, a0, 16
    addi    a1, a1, -1
    beqz    a1, 1f
    esp.lp.setup    0, a1, 0f
        GATHER16_IL q0, q1, q2, q3, q4, q5, a2
        esp.vldext.u8.ip q4, q5, a0, 16 // prefetch next 16 code bytes behind vunzip + stores
        esp.vunzip.16   q0, q1          // q0: the 16 levels of code bytes 0..7
        esp.vunzip.16   q2, q3          // q2: code bytes 8..15
        esp.vst.128.ip  q0, a3, 16
    0:  esp.vst.128.ip  q2, a3, 16
1:
    GATHER16_IL q0, q1, q2, q3, q4, q5, a2
    esp.vunzip.16   q0, q1
    esp.vunzip.16   q2, q3
    esp.vst.128.ip  q0, a3, 16
    esp.vst.128.ip  q2, a3, 16
2:
    ret
