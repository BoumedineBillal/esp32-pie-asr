// SPDX-FileCopyrightText: 2026 Boumedine Billal
// SPDX-License-Identifier: Apache-2.0

// The tile kernels on PIE: 16 output rows x G int8 inputs into int32 sums. C reference: ../c/tile.c.
#include "macros.inc"

    .text

// void pq_tile16(const int8_t *w, const int8_t *x, int xstride, int T, int G, int32_t *acc)
// acc[t*16 + i] = sum_k w[k*16 + i] * x[t*xstride + k]; G a multiple of 16. Reads up to 32 bytes past the end of
// w and 16 past each x row (the scratch has the slack).
// Weight vectors alternate between q0 (even k) and q1 (odd k), each loaded 2 instructions before its use; the
// inputs alternate between q2 and q3 per 16 k. The walking pointers are s0 (weights) and s1 (inputs), PIE address
// registers, saved on the stack.
FUNC pq_tile16
    beqz    a3, .Lt_empty
    addi    sp, sp, -16
    sw      s0, 0(sp)
    sw      s1, 4(sp)
    srli    t5, a4, 5                   // G / 32 double-blocks (0 iff G == 16)
    andi    t2, a4, 16                  // odd trailing 16-k block (e.g. G = 48, 80, ...)
    beqz    t5, .Lt_g16
    bnez    t2, .Lt_frame_odd
.Lt_frame:
    mv      s0, a0
    mv      s1, a1
    esp.zero.qacc
    esp.vld.128.ip  q0, s0, 16
    esp.vld.128.ip  q1, s0, 16
    esp.vld.128.ip  q2, s1, 16
    esp.lp.setup    0, t5, 0f
        esp.vld.128.ip  q3, s1, 16      // the next 16 inputs
        MAC16   q2
        esp.vld.128.ip  q2, s1, 16
        MAC16_END q3, 0
    ST_QACC a5
    add     a1, a1, a2
    addi    a3, a3, -1
    bnez    a3, .Lt_frame
    j       .Lt_ret

.Lt_frame_odd:
    mv      s0, a0
    mv      s1, a1
    esp.zero.qacc
    esp.vld.128.ip  q0, s0, 16
    esp.vld.128.ip  q1, s0, 16
    esp.vld.128.ip  q2, s1, 16
    esp.lp.setup    0, t5, 0f
        esp.vld.128.ip  q3, s1, 16
        MAC16   q2
        esp.vld.128.ip  q2, s1, 16
        MAC16_END q3, 0
    MAC16   q2                          // q2 already holds the final 16 inputs
    ST_QACC a5
    add     a1, a1, a2
    addi    a3, a3, -1
    bnez    a3, .Lt_frame_odd
    j       .Lt_ret

.Lt_g16:
    esp.lp.setup    0, a3, 0f
        mv      s0, a0
        mv      s1, a1
        esp.zero.qacc
        esp.vld.128.ip  q0, s0, 16
        esp.vld.128.ip  q1, s0, 16
        esp.vld.128.ip  q2, s1, 16
        MAC16   q2
        add     a1, a1, a2
        esp.st.qacc.l.l.128.ip  a5, 16
        esp.st.qacc.l.h.128.ip  a5, 16
        esp.st.qacc.h.l.128.ip  a5, 16
    0:  esp.st.qacc.h.h.128.ip  a5, 16

.Lt_ret:
    lw      s0, 0(sp)
    lw      s1, 4(sp)
    addi    sp, sp, 16
.Lt_empty:
    ret

// void pq_tile16_n(const int8_t *w, const int8_t *x, int xstride, int T, int G, const int16_t *n16,
//                  const uint8_t *sar, int32_t *y32)
// The integer product's tile (kernels.h): for t < T, i < 16:
//   acc = 32 + sum_k w[k*16 + i] x[t*xstride + k];  y32[t*16 + i] = sat32(y32 + (((acc >> 6) * n16[i]) >> sar[t]))
// QACC starts at 32 via esp.vldbc.8.ip (from SRAM stack) + esp.mov.s8.qacc (zero .rodata access);
// inner G/32 loop uses esp.lp.setup; read-out acc >> 6 as int16 = srcmb.s8 (raw low byte, QACC := acc >> 6)
// + srcmb.s8 (>> 8, saturated high byte) + vzip.8 (exact at CFG[7:4] = 0); then vmul.s32.s16xs16 by the norms
// (>> SAR = sar[t], floor) and fused vadd.s32.ld/st.incp into y32. CFG[7:4] is set to 0 (floor) and restored.
// Registers: q6, q7 = n16; q0-q3 = the MAC loop, then the products; q4, q5 = read-out, then y32.
// a4 = &c32_byte on stack, a5 = y32 read ptr, t6 = y32 store ptr, a6 = sar; t5 = G/32, t2 = G&16; t3 = 6, t4 = 8.
FUNC pq_tile16_n
    beqz    a3, .Ln_empty
    addi    sp, sp, -16
    sw      s0, 0(sp)
    sw      s1, 4(sp)
    esp.movx.r.cfg  s0
    sw      s0, 8(sp)
    andi    s0, s0, -241                // CFG[7:4] = 0: floor
    esp.movx.w.cfg  s0
    li      s0, 32
    sw      s0, 12(sp)                  // int8(32) in internal SRAM stack
    esp.vld.128.ip  q6, a5, 16
    esp.vld.128.ip  q7, a5, 16
    mv      a5, a7
    srli    t5, a4, 5                   // G / 32 double-blocks (0 iff G == 16)
    andi    t2, a4, 16                  // odd trailing 16-k block
    addi    a4, sp, 12                  // &c32_byte (SRAM)
    li      t3, 6
    li      t4, 8
    beqz    t5, .Ln_g16
.Ln_frame:
    esp.vldbc.8.ip  q4, a4, 0           // q4 = [32, ..., 32] (16 x int8)
    mv      s0, a0
    mv      s1, a1
    esp.vld.128.ip  q0, s0, 16
    esp.vld.128.ip  q1, s0, 16
    esp.vld.128.ip  q2, s1, 16
    esp.mov.s8.qacc q4                  // QACC[0..15] = int32(32)
    esp.lp.setup    0, t5, 0f
        esp.vld.128.ip  q3, s1, 16
        MAC16   q2
        esp.vld.128.ip  q2, s1, 16
        MAC16_END q3, 0
    bnez    t2, .Ln_odd_mac
.Ln_done:
    esp.srcmb.s8.qacc   q4, t3, 0       // low bytes of acc >> 6; QACC := acc >> 6
    lbu     s0, 0(a6)                   // (s0 is free until the next frame)
    addi    a6, a6, 1
    esp.srcmb.s8.qacc   q5, t4, 1       // sat8((acc >> 6) >> 8)
    mv      t6, a5                      // store ptr
    esp.movx.w.sar  s0
    esp.vzip.8  q4, q5                  // int16: lanes 0-7 in q4, 8-15 in q5
    esp.vmul.s32.s16xs16    q0, q1, q4, q6  // rows 0-3 -> q0, 4-7 -> q1
    esp.vld.128.ip          q4, a5, 16      // y32[0..3]
    esp.vmul.s32.s16xs16    q2, q3, q5, q7  // rows 8-11 -> q2, 12-15 -> q3
    esp.vld.128.ip          q5, a5, 16      // y32[4..7]
    esp.vadd.s32            q0, q4, q0      // sum0 -> q0
    esp.vadd.s32.ld.incp    q4, a5, q1, q5, q1  // y32[8..11] -> q4; sum1 -> q1
    esp.vld.128.ip          q5, a5, 16      // y32[12..15] -> q5
    esp.vadd.s32.st.incp    q0, t6, q2, q4, q2  // store sum0; sum2 -> q2
    esp.vadd.s32.st.incp    q1, t6, q3, q5, q3  // store sum1; sum3 -> q3
    esp.vst.128.ip          q2, t6, 16
    esp.vst.128.ip          q3, t6, 16
    add     a1, a1, a2
    addi    a3, a3, -1
    bnez    a3, .Ln_frame
    j       .Ln_ret

.Ln_odd_mac:
    MAC16   q2
    j       .Ln_done

.Ln_g16:
    esp.vldbc.8.ip  q4, a4, 0
    mv      s0, a0
    mv      s1, a1
    esp.vld.128.ip  q0, s0, 16
    esp.vld.128.ip  q1, s0, 16
    esp.vld.128.ip  q2, s1, 16
    esp.mov.s8.qacc q4
    MAC16   q2
    esp.srcmb.s8.qacc   q4, t3, 0
    lbu     s0, 0(a6)
    addi    a6, a6, 1
    esp.srcmb.s8.qacc   q5, t4, 1
    mv      t6, a5
    esp.movx.w.sar  s0
    esp.vzip.8  q4, q5
    esp.vmul.s32.s16xs16    q0, q1, q4, q6
    esp.vld.128.ip          q4, a5, 16
    esp.vmul.s32.s16xs16    q2, q3, q5, q7
    esp.vld.128.ip          q5, a5, 16
    esp.vadd.s32            q0, q4, q0
    esp.vadd.s32.ld.incp    q4, a5, q1, q5, q1
    esp.vld.128.ip          q5, a5, 16
    esp.vadd.s32.st.incp    q0, t6, q2, q4, q2
    esp.vadd.s32.st.incp    q1, t6, q3, q5, q3
    esp.vst.128.ip          q2, t6, 16
    esp.vst.128.ip          q3, t6, 16
    add     a1, a1, a2
    addi    a3, a3, -1
    bnez    a3, .Ln_g16

.Ln_ret:
    lw      s0, 8(sp)
    esp.movx.w.cfg  s0
    lw      s0, 0(sp)
    lw      s1, 4(sp)
    addi    sp, sp, 16
.Ln_empty:
    ret
