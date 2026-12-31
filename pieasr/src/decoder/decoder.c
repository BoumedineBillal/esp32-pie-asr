// SPDX-FileCopyrightText: 2026 Boumedine Billal
// SPDX-License-Identifier: Apache-2.0

// The decoder: the embeddings of the last two tokens, the context convolution, ReLU, decoder_proj.
#include <string.h>
#include "model_internal.h"

static void decoder_conv(const pieasr_model_t *m, int c0, int c1, float *d)
{
    float e0[PIEASR_DIM], e1[PIEASR_DIM];
    for (int c = 0; c < PIEASR_DIM; c++) {
        e0[c] = pq_q8_at(m, m->emb, c0 * PIEASR_DIM + c);
        e1[c] = pq_q8_at(m, m->emb, c1 * PIEASR_DIM + c);
    }
    for (int o = 0; o < PIEASR_DIM; o++) {
        float a = 0.0f;
        for (int i = 0; i < 4; i++) {
            int c = 4 * (o / 4) + i;
            a += pq_h2f(m->dec_conv_w, (o * 4 + i) * 2 + 0) * e0[c] +
                 pq_h2f(m->dec_conv_w, (o * 4 + i) * 2 + 1) * e1[c];
        }
        d[o] = a > 0.0f ? a : 0.0f;
    }
}

void pq_decoder_batch(const pieasr_model_t *m, const int *c0, const int *c1, int n, float *d, float *dec)
{
    if (n <= 0) {
        return;
    }
    for (int k = 0; k < n; k++) {
        decoder_conv(m, c0[k], c1[k], d + (size_t)k * PIEASR_DIM);
    }
    if (pieasr_opt_q8 == 2 && m->dec_proj_q.w) {   // the released int8 matrix on the tile kernel (int8 input per row)
        pq_dense_apply(&m->dec_proj_q, d, n, PIEASR_DIM, dec, PIEASR_DIM, PQ_DENSE_POST_NONE);
        return;
    }
    // decoder_proj stored [in 512, out 512]
    for (int k = 0; k < n; k++) {
        const float *dk = d + (size_t)k * PIEASR_DIM;
        float *out = dec + (size_t)k * PIEASR_DIM;
        for (int o = 0; o < PIEASR_DIM; o++) {
            float a = 0.0f;
            for (int i = 0; i < PIEASR_DIM; i++) {
                a += pq_q8_at(m, m->dec_proj, i * PIEASR_DIM + o) * dk[i];
            }
            out[o] = a + pq_h2f(m->dec_proj_b, o);
        }
    }
}

void pq_update_decoder(pieasr_model_t *m)
{
    float d[PIEASR_DIM];
    pq_decoder_batch(m, &m->ctx[0], &m->ctx[1], 1, d, m->dec);
}

void pq_decoder_for(pieasr_model_t *m, int c0, int c1, float *dec)
{
    float d[PIEASR_DIM];
    pq_decoder_batch(m, &c0, &c1, 1, d, dec);
}
