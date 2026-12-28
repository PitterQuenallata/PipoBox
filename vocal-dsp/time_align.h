/* =============================================================================
 *  time_align.h  —  Time-only vocal alignment (banded DTW + WSOLA, C11)
 * -----------------------------------------------------------------------------
 *  Original header-only implementation (<math.h>, <stdlib.h>, <string.h>).
 *    1) Vocal-band analysis filter (180 Hz - 3.8 kHz)
 *    2) Singer-invariant features: z-scored log-RMS envelope + onset derivative
 *    3) Sakoe-Chiba banded DTW using 2 DP rows (O(N * band) memory)
 *    4) 5-tap triangular path smoothing + pitch-preserving WSOLA synthesis
 * ========================================================================== */
#ifndef VOCAL_DSP_TIME_ALIGN_H
#define VOCAL_DSP_TIME_ALIGN_H

#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    int frame_len;      /* ej. 1024 (~21 ms @ 48 kHz) */
    int hop;            /* ej. 256  (~5.3 ms @ 48 kHz) */
    int band_frames;    /* banda Sakoe-Chiba (ej. 80 frames ≈ ±426 ms) */
    float tightness;    /* 0 = sin mover, 1 = calce exacto al DTW */
    int search_radius;  /* radio de correlación WSOLA (ej. 128 muestras) */
    float onset_weight; /* peso de derivada de ataque/sílabas (ej. 0.85) */
    float zcr_weight;   /* peso ZCR (0.0 recomendado entre cantantes distintas) */
    float step_penalty; /* costo extra de pasos no diagonales (evita warping brusco) */
    float sample_rate;  /* Hz para el pasa-banda vocal de análisis (default 48000) */
} TaParams;

static inline TaParams ta_defaults (void)
{
    TaParams p;
    p.frame_len = 1024;
    p.hop = 256;
    p.band_frames = 80;
    p.tightness = 1.0f;
    p.search_radius = 128;
    p.onset_weight = 0.20f;
    p.zcr_weight = 0.0f;
    p.step_penalty = 0.0f;
    p.sample_rate = 48000.0f;
    return p;
}

static inline void ta_zscore (float* v, int n)
{
    if (n <= 1) return;
    double s = 0.0, s2 = 0.0;
    for (int i = 0; i < n; i++) { s += v[i]; s2 += (double)v[i] * v[i]; }
    double mean = s / n;
    double var  = s2 / n - mean * mean;
    float inv_std = (var > 1e-8) ? (float)(1.0 / sqrt (var)) : 0.0f;
    for (int i = 0; i < n; i++) v[i] = (v[i] - (float)mean) * inv_std;
}

static inline void ta_extract_features (const float* x, int n, const TaParams* p,
                                        float* feat_env, float* feat_onset, float* feat_zcr, int n_frames)
{
    float fs = (p->sample_rate > 8000.0f) ? p->sample_rate : 48000.0f;
    float hp_r = expf (-2.0f * 3.14159265359f * 180.0f / fs);
    float lp_c = 1.0f - expf (-2.0f * 3.14159265359f * 3800.0f / fs);

    /* Filtro pasa-banda vocal ligero (solo para detección; la síntesis usa 'dub' intacto) */
    float* xb = (float*)malloc ((size_t)n * sizeof (float));
    const float* src = x;
    if (xb)
    {
        float x1 = 0.0f, y1 = 0.0f, lp = 0.0f;
        for (int i = 0; i < n; i++)
        {
            float hp = hp_r * (y1 + x[i] - x1);
            x1 = x[i]; y1 = hp;
            lp += lp_c * (hp - lp);
            xb[i] = lp;
        }
        src = xb;
    }

    float max_e = -1e30f;
    for (int f = 0; f < n_frames; f++)
    {
        int s = f * p->hop;
        double e = 0.0;
        int zc = 0;
        for (int i = 0; i < p->frame_len; i++)
        {
            float v = (s + i < n) ? src[s + i] : 0.0f;
            e += (double)v * v;
            if (p->zcr_weight > 0.0f && i > 0 && s + i < n)
            {
                float vp = src[s + i - 1];
                if ((v >= 0.0f && vp < 0.0f) || (v < 0.0f && vp >= 0.0f)) zc++;
            }
        }
        feat_env[f] = logf ((float)sqrt (e / p->frame_len) + 1e-4f);
        feat_zcr[f] = (float)zc / (float)p->frame_len;
        if (feat_env[f] > max_e) max_e = feat_env[f];
    }
    free (xb);

    /* Recorta piso a ~-40 dB respecto al pico para que el ruido de sala no distorsione el z-score */
    float floor_e = max_e - 4.6f; /* ln(10^(40/20)) ≈ 4.605 */
    for (int f = 0; f < n_frames; f++)
        if (feat_env[f] < floor_e) feat_env[f] = floor_e;

    /* Derivada temporal de envolvente (ataques/sílabas), con énfasis en transientes ascendentes */
    feat_onset[0] = 0.0f;
    for (int f = 1; f < n_frames; f++)
    {
        float d = feat_env[f] - feat_env[f - 1];
        feat_onset[f] = (d > 0.0f) ? d : (0.25f * d);
    }

    ta_zscore (feat_env, n_frames);
    ta_zscore (feat_onset, n_frames);
    if (p->zcr_weight > 0.0f) ta_zscore (feat_zcr, n_frames);
}

/* Alinea 'dub' (n_dub muestras) al timing de 'guide' (n_guide muestras).
 * Escribe exactamente n_guide muestras en 'out'. Devuelve 0 en éxito, -1 en error. */
static inline int ta_align_time (const TaParams* p,
                                 const float* guide, int n_guide,
                                 const float* dub,   int n_dub,
                                 float* out)
{
    if (!p || !guide || !dub || !out || n_guide <= p->frame_len || n_dub <= p->frame_len) return -1;
    int ng = (n_guide - p->frame_len) / p->hop + 1;
    int nd = (n_dub   - p->frame_len) / p->hop + 1;
    if (ng < 2 || nd < 2) return -1;

    int B = (p->band_frames > 0) ? p->band_frames : 80;
    if (B >= nd) B = nd - 1;
    int W = 2 * B + 1;

    float* g_env = (float*)malloc ((size_t)ng * sizeof (float));
    float* g_ons = (float*)malloc ((size_t)ng * sizeof (float));
    float* g_zcr = (float*)malloc ((size_t)ng * sizeof (float));
    float* d_env = (float*)malloc ((size_t)nd * sizeof (float));
    float* d_ons = (float*)malloc ((size_t)nd * sizeof (float));
    float* d_zcr = (float*)malloc ((size_t)nd * sizeof (float));
    float* Dprev = (float*)malloc ((size_t)nd * sizeof (float));
    float* Dcur  = (float*)malloc ((size_t)nd * sizeof (float));
    unsigned char* bt = (unsigned char*)calloc ((size_t)ng * (size_t)W, 1);
    int* map_g2d = (int*)malloc ((size_t)ng * sizeof (int));
    float* map_t = (float*)malloc ((size_t)ng * sizeof (float));
    float* map_s = (float*)malloc ((size_t)ng * sizeof (float));
    if (!g_env || !g_ons || !g_zcr || !d_env || !d_ons || !d_zcr ||
        !Dprev || !Dcur || !bt || !map_g2d || !map_t || !map_s)
    {
        free (g_env); free (g_ons); free (g_zcr);
        free (d_env); free (d_ons); free (d_zcr);
        free (Dprev); free (Dcur); free (bt);
        free (map_g2d); free (map_t); free (map_s);
        return -1;
    }

    ta_extract_features (guide, n_guide, p, g_env, g_ons, g_zcr, ng);
    ta_extract_features (dub,   n_dub,   p, d_env, d_ons, d_zcr, nd);

    /* 1) DTW en banda Sakoe-Chiba: solo 2 filas de costo (O(N*B) memoria) */
    const float INF = 1e30f;
    const float wo = p->onset_weight;
    const float wz = p->zcr_weight;
    const float sp = p->step_penalty;

    for (int j = 0; j < nd; j++) Dprev[j] = INF;
    for (int i = 0; i < ng; i++)
    {
        int center = (int)((long long)i * (nd - 1) / (ng - 1));
        int j0 = center - B; if (j0 < 0) j0 = 0;
        int j1 = center + B; if (j1 >= nd) j1 = nd - 1;
        for (int j = 0; j < nd; j++) Dcur[j] = INF;

        unsigned char* bt_row = bt + (size_t)i * (size_t)W;
        for (int j = j0; j <= j1; j++)
        {
            int bj = j - center + B;
            if (bj < 0 || bj >= W) continue;
            if (i == 0 && j == 0) { Dcur[0] = 0.0f; bt_row[bj] = 0; continue; }

            float de = g_env[i] - d_env[j];
            float do_ = (g_ons[i] - d_ons[j]) * wo;
            float dz = (g_zcr[i] - d_zcr[j]) * wz;
            float cost = de * de + do_ * do_ + dz * dz;

            float best = INF; unsigned char dir = 0;
            if (i > 0 && j > 0 && Dprev[j - 1] < best) { best = Dprev[j - 1]; dir = 1; }
            if (i > 0 && Dprev[j] + sp < best)         { best = Dprev[j] + sp; dir = 2; }
            if (j > 0 && Dcur[j - 1] + sp < best)      { best = Dcur[j - 1] + sp; dir = 3; }

            Dcur[j] = cost + best;
            bt_row[bj] = dir;
        }
        float* tmp = Dprev; Dprev = Dcur; Dcur = tmp;
    }

    /* 2) Backtracking dentro de la banda -> map_g2d[guide_frame] = dub_frame */
    for (int i = 0; i < ng; i++) map_g2d[i] = (int)((long long)i * (nd - 1) / (ng - 1));
    int ci = ng - 1, cj = nd - 1;
    while (ci >= 0 && cj >= 0)
    {
        map_g2d[ci] = cj;
        if (ci == 0 && cj == 0) break;
        int center = (int)((long long)ci * (nd - 1) / (ng - 1));
        int bj = cj - center + B;
        if (bj < 0 || bj >= W) { ci--; if (cj > 0) cj--; continue; }
        unsigned char dir = bt[(size_t)ci * (size_t)W + (size_t)bj];
        if (dir == 1)      { ci--; cj--; }
        else if (dir == 2) { ci--; }
        else if (dir == 3) { cj--; }
        else break;
    }

    /* 3) Tightness + suavizado triangular de 5 taps sobre el mapa */
    for (int i = 0; i < ng; i++)
    {
        float lin = (float)i * (float)(nd - 1) / (float)(ng - 1);
        map_t[i] = lin + p->tightness * ((float)map_g2d[i] - lin);
    }
    for (int i = 0; i < ng; i++)
    {
        float acc = 0.0f, wsum = 0.0f;
        const float kw[5] = {1.0f, 2.0f, 3.0f, 2.0f, 1.0f};
        for (int k = -2; k <= 2; k++)
        {
            int idx = i + k;
            if (idx >= 0 && idx < ng) { acc += kw[k + 2] * map_t[idx]; wsum += kw[k + 2]; }
        }
        map_s[i] = acc / wsum;
    }

    /* 4) Síntesis WSOLA (ventana Hann, solapamiento 75%) preservando pitch */
    memset (out, 0, (size_t)n_guide * sizeof (float));
    float* wsum = (float*)calloc ((size_t)n_guide, sizeof (float));
    float* win  = (float*)malloc ((size_t)p->frame_len * sizeof (float));
    if (!wsum || !win)
    {
        free (wsum); free (win);
        free (g_env); free (g_ons); free (g_zcr);
        free (d_env); free (d_ons); free (d_zcr);
        free (Dprev); free (Dcur); free (bt);
        free (map_g2d); free (map_t); free (map_s);
        return -1;
    }
    for (int k = 0; k < p->frame_len; k++)
        win[k] = 0.5f * (1.0f - cosf (2.0f * 3.14159265359f * (float)k / (float)(p->frame_len - 1)));

    int prev_end = 0;
    for (int i = 0; i < ng; i++)
    {
        int out_pos = i * p->hop;
        int target  = (int)(map_s[i] * (float)p->hop + 0.5f);
        int best_pos = target;
        if (i > 0 && prev_end + p->hop < n_dub)
        {
            double best_corr = -1e30;
            for (int off = -p->search_radius; off <= p->search_radius; off += 4)
            {
                int cand = target + off;
                if (cand < 0 || cand + p->frame_len > n_dub) continue;
                double c = 0.0;
                for (int k = 0; k < p->hop; k += 2)
                    c += (double)dub[cand + k] * (double)out[out_pos + k];
                if (c > best_corr) { best_corr = c; best_pos = cand; }
            }
        }
        if (best_pos < 0) best_pos = 0;
        if (best_pos + p->frame_len > n_dub) best_pos = n_dub - p->frame_len;
        for (int k = 0; k < p->frame_len && out_pos + k < n_guide; k++)
        {
            out[out_pos + k]  += dub[best_pos + k] * win[k];
            wsum[out_pos + k] += win[k];
        }
        prev_end = best_pos;
    }
    for (int k = 0; k < n_guide; k++)
        if (wsum[k] > 1e-4f) out[k] /= wsum[k];

    free (wsum); free (win);
    free (g_env); free (g_ons); free (g_zcr);
    free (d_env); free (d_ons); free (d_zcr);
    free (Dprev); free (Dcur); free (bt);
    free (map_g2d); free (map_t); free (map_s);
    return 0;
}

/* ------------------------------------------------------------------ VARIOS CANALES */
typedef int (*ta_progress_fn) (double done, void* context); /* 0 = cancelar */

#define TA_BANDS 4

/* Butterworth de 2.º orden en el lugar; high: pasa altos. */
static inline void ta_biquad (float* v, int n, double hz, double fs, int high)
{
    if (hz > 0.45 * fs) hz = 0.45 * fs;
    const double k = tan (3.14159265358979 * hz / fs), q = 1.0 / (1.0 + 1.41421356 * k + k * k);
    const double b0 = high ? q : k * k * q, b1 = high ? -2.0 * q : 2.0 * k * k * q;
    const double a1 = 2.0 * (k * k - 1.0) * q, a2 = (1.0 - 1.41421356 * k + k * k) * q;
    double z1 = 0.0, z2 = 0.0;
    for (int i = 0; i < n; i++)
    {
        const double x = v[i], y = b0 * x + z1;
        z1 = b1 * x - a1 * y + z2; z2 = b0 * x - a2 * y;
        v[i] = (float) y;
    }
}

/* Envolvente en cuatro bandas (log, recortada a 40 dB, z) y los ataques. feat: (TA_BANDS + 1) * nf.
 * level: RMS de cada marco; attack y noisy: marcos que no se pueden estirar. 0 si no hay memoria. */
static inline int ta_band_features (const float* x, int n, const TaParams* p, float* feat, int nf,
                                    float* level, unsigned char* attack)
{
    static const double edge[TA_BANDS + 1] = { 150, 500, 1200, 3000, 8000 };
    const int hop = p->hop, len = p->frame_len;
    float* v = (float*) malloc ((size_t) n * sizeof (float));
    float* raw = (float*) malloc ((size_t) nf * (TA_BANDS + 1) * sizeof (float));
    if (!v || !raw) { free (v); free (raw); return 0; }
    for (int b = 0; b < TA_BANDS; b++)
    {
        memcpy (v, x, (size_t) n * sizeof (float));
        ta_biquad (v, n, edge[b], p->sample_rate, 1); ta_biquad (v, n, edge[b + 1], p->sample_rate, 0);
        float top = -100.0f;
        for (int f = 0; f < nf; f++)
        {
            double e = 1e-12;
            for (int k = f * hop; k < f * hop + len && k < n; k++) e += (double) v[k] * v[k];
            raw[b * nf + f] = (float) (e / len);
            feat[b * nf + f] = 0.5f * logf ((float) (e / len));
            if (feat[b * nf + f] > top) top = feat[b * nf + f];
        }
        for (int f = 0; f < nf; f++) if (feat[b * nf + f] < top - 4.6f) feat[b * nf + f] = top - 4.6f;
    }
    float top = 0.0f;
    for (int f = 0; f < nf; f++)
    {
        double e = 0.0;
        for (int k = f * hop; k < f * hop + len && k < n; k++) e += (double) x[k] * x[k];
        level[f] = (float) sqrt (e / len);
        if (level[f] > top) top = level[f];
    }
    /* Ataques: el nivel o los agudos suben de golpe. Consonantes: mandan los agudos. */
    float* on = feat + TA_BANDS * nf;
    const int back = 5;
    for (int f = 0; f < nf; f++) { on[f] = 0.0f; attack[f] = 0; }
    for (int f = back; f < nf; f++)
    {
        const float rise = logf ((level[f] + 0.01f * top + 1e-9f) / (level[f - back] + 0.01f * top + 1e-9f));
        on[f] = rise > 0.0f ? rise : 0.0f;
    }
    for (int f = back; f < nf; f++)
    {
        const int noisy = level[f] > 0.02f * top && raw[3 * nf + f] > raw[nf + f] + raw[2 * nf + f];
        if (noisy) for (int k = f - 2; k <= f + 2; k++) { if (k >= 0 && k < nf) attack[k] = 1; }
        if (on[f] > 0.9f && level[f] > 0.04f * top && on[f] >= on[f - 1] && (f + 1 >= nf || on[f] >= on[f + 1]))
            for (int k = f - 7; k <= f + 12; k++) { if (k >= 0 && k < nf) attack[k] = 1; }
    }
    for (int b = 0; b <= TA_BANDS; b++) ta_zscore (feat + b * nf, nf);
    free (v); free (raw);
    return 1;
}

static inline float ta_cost (const float* g, const float* d, int i, int j, int nf, float onset_weight)
{
    float c = 0.0f;
    for (int b = 0; b < TA_BANDS; b++) { const float a = g[b * nf + i] - d[b * nf + j]; c += a * a; }
    const float o = (g[TA_BANDS * nf + i] - d[TA_BANDS * nf + j]) * onset_weight;
    return 0.25f * c + o * o;
}

static inline int ta_order (const void* a, const void* b)
{
    const float x = *(const float*) a, y = *(const float*) b;
    return x < y ? -1 : x > y;
}

/* Alinea `channels` canales de n muestras con un solo mapa de tiempo, sacado de la mezcla mono `dub`.
 * `guide` tiene n muestras; de ahí en más de `n_guide` no hay referencia. Escribe n muestras en cada `out`.
 * Solo mandan los tramos donde las dos cantan y se parecen; los ataques y consonantes se corren enteros, sin
 * estirarse, y lo que hay que estirar se reparte en lo sostenido. Donde no hay que mover, copia exacta.
 * Devuelve 0 en éxito, 1 si se canceló, -1 en error. */
static inline int ta_align_shared (const TaParams* p, const float* guide, int n_guide, const float* dub,
                                   const float* const* in, float* const* out, int channels, int n,
                                   ta_progress_fn progress, void* context)
{
    if (!p || !guide || !dub || !in || !out || channels < 1 || p->hop < 1 || p->frame_len < 2 * p->hop || n <= 2 * p->frame_len) return -1;
    const int hop = p->hop, len = p->frame_len, nf = (n - len) / hop + 1;
    int B = p->band_frames > 0 ? p->band_frames : 80;
    if (B >= nf) B = nf - 1;
    const int W = 2 * B + 1;
    int status = -1;

    float* feat = (float*)malloc ((size_t)nf * 2 * (TA_BANDS + 1) * sizeof (float));
    float* cost = (float*)malloc ((size_t)W * 2 * sizeof (float));
    unsigned char* bt = (unsigned char*)calloc ((size_t)nf * (size_t)W, 1);
    float* off = (float*)malloc ((size_t)nf * 5 * sizeof (float)); /* camino, suavizado y auxiliares */
    float* level = (float*)malloc ((size_t)nf * 2 * sizeof (float));
    unsigned char* attack = (unsigned char*)malloc ((size_t)nf * 3);
    float* win = (float*)malloc ((size_t)len * sizeof (float));
    float* wsum = (float*)calloc ((size_t)n, sizeof (float));
    if (!feat || !cost || !bt || !off || !level || !attack || !win || !wsum) goto done;

    {
        float *g = feat, *d = feat + (TA_BANDS + 1) * nf, *smooth = off + nf;
        float *match = off + 2 * nf, *work = off + 3 * nf, *glevel = level + nf;
        unsigned char *hold = attack + 2 * nf;
        if (!ta_band_features (guide, n, p, g, nf, glevel, attack + nf)) goto done;
        if (!ta_band_features (dub, n, p, d, nf, level, attack)) goto done;
        if (progress && !progress (0.15, context)) { status = 1; goto done; }

        /* DTW en banda alrededor de la diagonal: la celda b es dub = i + b - B. */
        float *prev = cost, *cur = cost + W;
        const float INF = 1e30f, sp = p->step_penalty;
        for (int i = 0; i < nf; i++)
        {
            unsigned char* row = bt + (size_t)i * (size_t)W;
            for (int b = 0; b < W; b++)
            {
                const int j = i + b - B;
                cur[b] = INF;
                if (j < 0 || j >= nf) continue;
                if (i == 0 && j == 0) { cur[b] = 0.0f; continue; }
                float best = INF; unsigned char dir = 0;
                if (i > 0 && prev[b] < best)                       { best = prev[b]; dir = 1; }
                if (i > 0 && b + 1 < W && prev[b + 1] + sp < best) { best = prev[b + 1] + sp; dir = 2; }
                if (b > 0 && cur[b - 1] + sp < best)               { best = cur[b - 1] + sp; dir = 3; }
                cur[b] = best + ta_cost (g, d, i, j, nf, p->onset_weight);
                row[b] = dir;
            }
            float* t = prev; prev = cur; cur = t;
            if (progress && (i & 4095) == 4095 && !progress (0.15 + 0.45 * i / nf, context)) { status = 1; goto done; }
        }
        for (int i = 0; i < nf; i++) off[i] = 0.0f;
        for (int i = nf - 1, b = B; i >= 0;)
        {
            off[i] = (float)(b - B);
            const unsigned char dir = bt[(size_t)i * (size_t)W + (size_t)b];
            if (dir == 1) i--;
            else if (dir == 2) { i--; b++; }
            else if (dir == 3) b--;
            else break;
        }

        /* Confianza: las dos cantan y alrededor se parecen. Entre tramos confiables, rampa. */
        float top = 0.0f, gtop = 0.0f;
        for (int f = 0; f < nf; f++) { if (level[f] > top) top = level[f]; if (glevel[f] > gtop) gtop = glevel[f]; }
        for (int i = 0; i < nf; i++)
        {
            const int j = i + (int)off[i];
            match[i] = j >= 0 && j < nf ? ta_cost (g, d, i, j, nf, p->onset_weight) : 10.0f;
        }
        int last = -1; float last_off = 0.0f;
        double around = 0.0; int count = 0;
        for (int i = 0; i <= nf; i++)
        {
            int sure = 0;
            if (i < nf)
            {
                for (int k = count ? i + 20 : 0; k <= i + 20; k++) if (k < nf) { around += match[k]; count++; }
                if (i - 21 >= 0) { around -= match[i - 21]; count--; }
                const int j = i + (int)off[i];
                sure = (long long)i * hop < n_guide && j >= 0 && j < nf && level[j] > 0.02f * top + 1e-6f
                       && glevel[i] > 0.02f * gtop + 1e-6f && around < 1.6 * count;
            }
            if (!sure && i < nf) continue;
            const float next = (i < nf) ? off[i] : 0.0f;
            for (int k = last + 1; k < i; k++)
                off[k] = last_off + (next - last_off) * (float)(k - last) / (float)(i - last);
            last = i; last_off = next;
        }
        /* Mediana (quita escalones sueltos) y triangular. */
        for (int i = 0; i < nf; i++)
        {
            float near[13];
            for (int k = -6; k <= 6; k++) near[k + 6] = off[i + k < 0 ? 0 : (i + k >= nf ? nf - 1 : i + k)];
            qsort (near, 13, sizeof (float), ta_order);
            work[i] = near[6];
        }
        for (int i = 0; i < nf; i++)
        {
            float acc = 0.0f, sum = 0.0f;
            for (int k = -5; k <= 5; k++)
            {
                const int q = i + k < 0 ? 0 : (i + k >= nf ? nf - 1 : i + k);
                const float w = (float)(6 - abs (k));
                acc += w * work[q]; sum += w;
            }
            smooth[i] = acc / sum;
        }
        /* En ataques y consonantes del doblaje el desplazamiento queda quieto: el del final del tramo. */
        for (int i = 0; i < nf; i++)
        {
            const int j = i + (int)lrintf (smooth[i]);
            hold[i] = j >= 0 && j < nf ? attack[j] : 0;
        }
        for (int i = 0; i < nf;)
        {
            if (!hold[i]) { i++; continue; }
            int k = i; while (k < nf && hold[k]) k++;
            const float v = smooth[i + (k - i) * 2 / 3];
            for (int q = i; q < k; q++) smooth[q] = v;
            i = k;
        }
        /* Estirar o apretar como mucho un 30 %, repartido hacia los dos lados. */
        float* fwd = match;
        for (int i = 0; i < nf; i++)
        {
            float v = smooth[i];
            if (i > 0 && !hold[i]) v = v > fwd[i - 1] + 0.3f ? fwd[i - 1] + 0.3f : (v < fwd[i - 1] - 0.3f ? fwd[i - 1] - 0.3f : v);
            fwd[i] = v;
        }
        for (int i = nf - 1; i >= 0; i--)
        {
            float v = smooth[i];
            if (i + 1 < nf && !hold[i]) v = v > work[i + 1] + 0.3f ? work[i + 1] + 0.3f : (v < work[i + 1] - 0.3f ? work[i + 1] - 0.3f : v);
            work[i] = v;
        }
        for (int i = 0; i < nf; i++) smooth[i] = p->tightness * 0.5f * (fwd[i] + work[i]);
    }

    /* WSOLA: sigue copiando de corrido mientras no se aleje del mapa; si no, salta donde mejor empalme.
     * Dentro de un ataque aguanta más antes de saltar, así no se duplica. */
    {
        const float* smooth = off + nf;
        const unsigned char* hold = attack + 2 * nf;
        for (int k = 0; k < len; k++) win[k] = 0.5f - 0.5f * cosf (2.0f * 3.14159265359f * (float)k / (float)len);
        for (int c = 0; c < channels; c++) memset (out[c], 0, (size_t)n * sizeof (float));
        const int radius = p->search_radius > 2 ? p->search_radius : 2;
        const int first = -(len / hop - 1);
        int before = 0;
        for (int i = first; i * hop < n; i++)
        {
            const int at = i * hop;
            float f = (float)at / (float)hop; /* mismo índice que el análisis */
            if (f < 0.0f) f = 0.0f;
            if (f > (float)(nf - 1)) f = (float)(nf - 1);
            const int k0 = (int)f, k1 = k0 + 1 < nf ? k0 + 1 : k0;
            const float shift = smooth[k0] + (f - (float)k0) * (smooth[k1] - smooth[k0]);
            const int target = at + (int)lrintf (shift * (float)hop);
            int pos = target;
            if (i > first)
            {
                const int natural = before + hop;
                const int room = hold[k0] ? radius * 2 : (fabsf (shift) < 0.02f ? 0 : radius * 3 / 4);
                if (abs (natural - target) <= room) pos = natural;
                else
                {
                    double best = -1e30;
                    for (int cand = target - radius; cand <= target + radius; cand++)
                    {
                        double xy = 0.0, yy = 1e-9;
                        for (int k = 0; k < len - hop; k += 2)
                        {
                            const int a = natural + k, b = cand + k;
                            const float y = (b >= 0 && b < n) ? dub[b] : 0.0f;
                            if (a >= 0 && a < n) xy += (double)dub[a] * y;
                            yy += (double)y * y;
                        }
                        const double score = xy / sqrt (yy);
                        if (score > best) { best = score; pos = cand; }
                    }
                }
            }
            before = pos;
            for (int k = 0; k < len; k++)
            {
                const int o = at + k, s = pos + k;
                if (o < 0 || o >= n) continue;
                wsum[o] += win[k];
                if (s >= 0 && s < n) for (int c = 0; c < channels; c++) out[c][o] += in[c][s] * win[k];
            }
            if (progress && i > 0 && (i & 4095) == 0 && !progress (0.6 + 0.4 * at / n, context)) { status = 1; goto done; }
        }
        for (int c = 0; c < channels; c++)
            for (int k = 0; k < n; k++)
                if (wsum[k] > 1e-4f) out[c][k] /= wsum[k];
    }
    status = 0;
done:
    free (feat); free (cost); free (bt); free (off); free (level); free (attack); free (win); free (wsum);
    return status;
}

#endif /* VOCAL_DSP_TIME_ALIGN_H */