/* =============================================================================
 *  cleanup.h  —  Lightweight vocal cleanup primitives (C11, header-only)
 * -----------------------------------------------------------------------------
 *  Original DSP implementation (<math.h>, <string.h>).
 *    1) De-plosive: 2-pole LF detector + dynamic crossfade to 2-pole HPF
 *    2) De-click:   2nd-derivative outlier detection + guarded linear interp
 *    3) De-bleed:   Adaptive NLMS cancellation with a reference track
 *    4) De-breath:  Contextual unvoiced/high-ZCR breath attenuator
 * ========================================================================== */
#ifndef VOCAL_DSP_CLEANUP_H
#define VOCAL_DSP_CLEANUP_H

#include <math.h>
#include <string.h>

/* ------------------------------------------------------------------ 1) DE-PLOSIVE */
typedef struct {
    float fs, lp_coef, lp1, lp2, env;
    float hp_x1, hp_y1, hp_x2, hp_y2, hp_R;
    float atk_c, rel_c;
    float thresh_lin;   /* umbral de energía LF (ej. db2lin(-22)) */
    float max_atten_db; /* atenuación máxima del pop (ej. 12 dB) */
} DePlosiveState;

static inline void deplosive_init (DePlosiveState* s, float fs, float cutoff_hz,
                                   float thresh_dB, float max_atten_dB)
{
    s->fs = fs;
    s->lp_coef = 1.0f - expf (-2.0f * 3.14159265359f * cutoff_hz / fs);
    s->hp_R    = expf (-2.0f * 3.14159265359f * cutoff_hz / fs);
    s->atk_c   = 1.0f - expf (-1.0f / (0.002f * fs));  /* 2 ms */
    s->rel_c   = 1.0f - expf (-1.0f / (0.060f * fs));  /* 60 ms */
    s->lp1 = 0.0f; s->lp2 = 0.0f; s->env = 0.0f;
    s->hp_x1 = 0.0f; s->hp_y1 = 0.0f; s->hp_x2 = 0.0f; s->hp_y2 = 0.0f;
    s->thresh_lin = powf (10.0f, thresh_dB * 0.05f);
    s->max_atten_db = max_atten_dB;
}

static inline float deplosive_process (DePlosiveState* s, float x)
{
    /* Detector LF (2 polos en cascada para ignorar consonantes/agudos) */
    s->lp1 += s->lp_coef * (x - s->lp1);
    s->lp2 += s->lp_coef * (s->lp1 - s->lp2);
    float a = fabsf (s->lp2);
    s->env += (a > s->env ? s->atk_c : s->rel_c) * (a - s->env);

    /* Camino HPF 2 polos (solo se mezcla durante el golpe plosivo) */
    float hp1 = s->hp_R * (s->hp_y1 + x - s->hp_x1);
    s->hp_x1 = x;   s->hp_y1 = hp1;
    float hp2 = s->hp_R * (s->hp_y2 + hp1 - s->hp_x2);
    s->hp_x2 = hp1; s->hp_y2 = hp2;

    float g = 1.0f;
    if (s->env > s->thresh_lin)
    {
        float ratio = s->thresh_lin / s->env; /* < 1 */
        float g_min = powf (10.0f, -s->max_atten_db * 0.05f);
        g = (ratio > g_min) ? ratio : g_min;
    }
    return g * x + (1.0f - g) * hp2;
}

/* ------------------------------------------------------------------ 2) DE-CLICK */
/* Detecta impulsos aislados (|d2x| >> RMS global) y los reemplaza por interpolación lineal.
 * En voz real, 8σ toca consonantes; usar ~16σ como default seguro.
 * Solo aplica el parche cuando el evento es corto (aislado) y reduce realmente la 2da derivada
 * local (nunca introduce escalones ni empeora transientes).
 * Devuelve la cantidad de muestras reparadas. */
static inline int declick_buffer (float* x, int n, float sensitivity_sigma)
{
    if (!x || n < 8) return 0;
    float thr_mul = (sensitivity_sigma > 0.0f) ? sensitivity_sigma : 16.0f;
    double sum = 0.0;
    for (int i = 1; i < n - 1; i++)
    {
        float d2 = x[i + 1] - 2.0f * x[i] + x[i - 1];
        sum += (double)d2 * d2;
    }
    float rms_d2 = (float)sqrt (sum / (double)(n - 2)) + 1e-6f;
    float thr = rms_d2 * thr_mul;

    int fixed = 0;
    for (int i = 1; i < n - 1; i++)
    {
        float d2 = fabsf (x[i + 1] - 2.0f * x[i] + x[i - 1]);
        if (d2 > thr)
        {
            int j = i;
            while (j < n - 2 && fabsf (x[j + 1] - 2.0f * x[j] + x[j - 1]) > thr * 0.5f && (j - i) < 12)
                j++;
            /* Si sigue por encima del umbral al tope, es una consonante/sibilante, no un clic aislado */
            if ((j - i) >= 12) { i = j; continue; }

            float v0 = x[i - 1], v1 = (j + 1 < n) ? x[j + 1] : v0;
            int span = (j - i) + 2;
            float saved[14];
            int count = j - i + 1;
            float before_max = 0.0f;
            int a0 = (i - 1 > 1) ? (i - 1) : 1;
            int a1 = (j + 1 < n - 2) ? (j + 1) : (n - 2);
            for (int k = a0; k <= a1; k++)
            {
                float dv = fabsf (x[k + 1] - 2.0f * x[k] + x[k - 1]);
                if (dv > before_max) before_max = dv;
            }
            for (int k = 0; k < count; k++)
            {
                saved[k] = x[i + k];
                float t = (float)(k + 1) / (float)span;
                x[i + k] = v0 + t * (v1 - v0);
            }
            float after_max = 0.0f;
            for (int k = a0; k <= a1; k++)
            {
                float dv = fabsf (x[k + 1] - 2.0f * x[k] + x[k - 1]);
                if (dv > after_max) after_max = dv;
            }
            if (after_max < before_max)
                fixed += count;
            else
                for (int k = 0; k < count; k++) x[i + k] = saved[k];
            i = j;
        }
    }
    return fixed;
}

/* ------------------------------------------------------------------ 3) DE-BLEED (NLMS) */
#define DEBLEED_MAX_TAPS 128
typedef struct {
    int taps;
    float mu;
    float w[DEBLEED_MAX_TAPS];
    float buf[DEBLEED_MAX_TAPS];
    int idx;
} DeBleedState;

static inline void debleed_init (DeBleedState* s, int taps, float mu)
{
    if (taps < 1) taps = 1;
    if (taps > DEBLEED_MAX_TAPS) taps = DEBLEED_MAX_TAPS;
    s->taps = taps;
    s->mu = (mu > 0.0f && mu < 1.5f) ? mu : 0.25f;
    memset (s->w, 0, sizeof (s->w));
    memset (s->buf, 0, sizeof (s->buf));
    s->idx = 0;
}

/* Resta de 'mic' la componente correlacionada con la pista 'ref' (clic/auricular). */
static inline float debleed_process (DeBleedState* s, float mic, float ref)
{
    s->buf[s->idx] = ref;
    float y = 0.0f, pwr = 1e-6f;
    for (int k = 0; k < s->taps; k++)
    {
        int bi = (s->idx - k + s->taps) % s->taps;
        float r = s->buf[bi];
        y += s->w[k] * r;
        pwr += r * r;
    }
    float err = mic - y;
    float step = (s->mu * err) / pwr;
    for (int k = 0; k < s->taps; k++)
    {
        int bi = (s->idx - k + s->taps) % s->taps;
        s->w[k] += step * s->buf[bi];
    }
    s->idx = (s->idx + 1) % s->taps;
    return err;
}

/* ------------------------------------------------------------------ 4) DE-BREATH */
/* Atenúa respiraciones/inhalaciones no sonoras (HF alta o ZCR alto + nivel moderado/bajo)
 * exigiendo persistencia mínima (evita comerse consonantes cortas como "t" o "s" aisladas).
 * Devuelve el porcentaje de frames atenuados (0..100). */
static inline float debreath_buffer (float* x, int n, float fs,
                                     float max_breath_dB, float max_atten_dB)
{
    if (!x || n < 512) return 0.0f;
    int hop = (int)(0.010f * fs); /* 10 ms */
    if (hop < 64) hop = 64;
    int nf = n / hop;
    if (nf < 3) return 0.0f;

    float hp_r = expf (-2.0f * 3.14159265359f * 2500.0f / fs);
    float x1 = 0.0f, y1 = 0.0f;
    float g_min = powf (10.0f, -fabsf (max_atten_dB) * 0.05f);
    float atk_c = 1.0f - expf (-1.0f / (0.012f * fs)); /* 12 ms bajada */
    float rel_c = 1.0f - expf (-1.0f / (0.075f * fs)); /* 75 ms subida */

    /* Detección por frame + pequeña histéresis de vecindad (3 frames) */
    int raw_flag_prev = 0, trig_frames = 0;
    float g = 1.0f;
    for (int f = 0; f < nf; f++)
    {
        int i0 = f * hop;
        double se = 0.0, shf = 0.0;
        int zc = 0;
        float prev = x[i0];
        float tx1 = x1, ty1 = y1;
        for (int i = 0; i < hop; i++)
        {
            float v = x[i0 + i];
            se += (double)v * v;
            float hp = hp_r * (ty1 + v - tx1);
            tx1 = v; ty1 = hp;
            shf += (double)hp * hp;
            if ((v >= 0.0f && prev < 0.0f) || (v < 0.0f && prev >= 0.0f)) zc++;
            prev = v;
        }
        x1 = tx1; y1 = ty1;

        float edb  = 10.0f * log10f ((float)(se / hop) + 1e-20f);
        float hfdb = 10.0f * log10f ((float)(shf / hop) + 1e-20f);
        float zcr  = (float)zc / (float)hop;

        int breath_now = (edb < max_breath_dB && edb > -68.0f &&
                          ((hfdb - edb) > -9.5f || zcr > 0.14f)) ? 1 : 0;
        int apply = (breath_now && raw_flag_prev) ? 1 : 0;
        raw_flag_prev = breath_now;
        if (apply) trig_frames++;

        float target = apply ? g_min : 1.0f;
        float coef = (target < g) ? atk_c : rel_c;
        for (int i = 0; i < hop; i++)
        {
            g += coef * (target - g);
            x[i0 + i] *= g;
        }
    }
    return 100.0f * (float)trig_frames / (float)nf;
}

#endif /* VOCAL_DSP_CLEANUP_H */
