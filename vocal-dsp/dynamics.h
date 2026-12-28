/* =============================================================================
 *  dynamics.h  —  Program-dependent vocal dynamics processor (C11, header-only)
 * -----------------------------------------------------------------------------
 *  Original DSP implementation with zero external dependencies (only <math.h>).
 *  Supports:
 *    - Progressive ratio knee or custom black-box gain-reduction LUTs (+ lerp)
 *    - Peak / RMS / |x| detectors with optional LF sidechain emphasis
 *    - Dual-branch attack/release smoothing in dB or linear-gain domain
 *    - Even-harmonic tube & FET waveshaping with 15 Hz DC blocker & 2x OS
 *    - Mono and stereo-linked processing helpers
 * ========================================================================== */
#ifndef VOCAL_DSP_DYNAMICS_H
#define VOCAL_DSP_DYNAMICS_H

#include <math.h>

/* ------------------------------------------------------------------ helpers */
static inline float db2lin (float dB)  { return powf (10.0f, dB * 0.05f); }
static inline float lin2db (float lin) { return 20.0f * log10f (lin + 1e-9f); }

static inline float onepole_coef (float tau_ms, float fs)
{
    if (tau_ms <= 0.0f) return 1.0f;
    return 1.0f - expf (-1.0f / (0.001f * tau_ms * fs));
}

/* ------------------------------------------------------------------ enums */
typedef enum { DET_PEAK = 0, DET_RMS = 1, DET_ABS = 2 } DetectorType;
typedef enum { SMOOTH_DB = 0, SMOOTH_LIN = 1 } SmoothDomain;
typedef enum {
    COLOR_OFF = 0,
    COLOR_TUBE = 1,
    COLOR_FET = 2,            /* H2 dominante (FET profile medido) */
    COLOR_TUBE_RATIONAL = 3,  /* asymmetric rational waveshaper */
    COLOR_TUBE_H2 = 4         /* H2 > H3 calibrado a measured optical profile + clip suave alto */
} ColorType;

/* ------------------------------------------------------------------ LUTs */
#define DYN_LUT_MAX 64
typedef struct { int n; float in_db[DYN_LUT_MAX]; float gr_db[DYN_LUT_MAX]; } DynCurve;

static inline float dyn_curve_gr (const DynCurve* c, float in_db)
{
    if (!c || c->n <= 0) return 0.0f;
    if (in_db <= c->in_db[0])      return c->gr_db[0];
    if (in_db >= c->in_db[c->n-1]) return c->gr_db[c->n-1];
    int k = 0; while (k < c->n - 1 && c->in_db[k+1] < in_db) ++k;
    float t = (in_db - c->in_db[k]) / (c->in_db[k+1] - c->in_db[k]);
    return c->gr_db[k] + t * (c->gr_db[k+1] - c->gr_db[k]);
}

/* Interpola suavemente la GR entre dos curvas medidas (ej. light and medium curves). */
static inline float dyn_curve_lerp_gr (const DynCurve* a, const DynCurve* b, float t, float in_db)
{
    if (t <= 0.0f) return dyn_curve_gr (a, in_db);
    if (t >= 1.0f) return dyn_curve_gr (b, in_db);
    float ga = dyn_curve_gr (a, in_db);
    float gb = dyn_curve_gr (b, in_db);
    return ga + t * (gb - ga);
}

/* Mapeo aproximado de knobs normalizados [0..1] medidos en FET profile (4:1).
 * 0.0 = más lento, 1.0 = más rápido (igual que el hardware real). */
static inline float dyn_fet_attack_ms (float knob01)
{
    if (knob01 < 0.0f) knob01 = 0.0f;
    if (knob01 > 1.0f) knob01 = 1.0f;
    /* 0.00 -> ~4.5 ms, 0.25 -> ~2.0 ms, 0.50 -> ~0.9 ms, 0.75 -> ~0.4 ms, 1.00 -> ~0.1 ms */
    return 4.5f * powf (0.0222f, knob01);
}

static inline float dyn_fet_release_ms (float knob01)
{
    if (knob01 < 0.0f) knob01 = 0.0f;
    if (knob01 > 1.0f) knob01 = 1.0f;
    /* 0.00 -> ~1900 ms, 0.50 -> ~900 ms, 0.666 -> ~550 ms, 0.85..1.00 -> ~80 ms */
    if (knob01 <= 0.666f)
        return 1900.0f * powf (550.0f / 1900.0f, knob01 / 0.666f);
    float t = (knob01 - 0.666f) / 0.334f;
    if (t > 0.55f) t = 0.55f; /* 0.85 y 1.00 midieron casi igual (~80 ms) */
    return 550.0f * powf (80.0f / 550.0f, t / 0.55f);
}

/* ------------------------------------------------------------------ parámetros */
typedef struct
{
    /* ley estática: si curve != NULL se usa la tabla medida; si no, la fórmula */
    const DynCurve* curve;
    const DynCurve* curve_b; /* opcional para interpolar entre dos curvas medidas */
    float curve_blend;        /* 0 = curve, 1 = curve_b */

    float threshold_dB;
    float ratio;              /* ratio en el umbral */
    float ratio_hi;           /* ratio al que tiende con mucho nivel (progresivo) */
    float ratio_knee_dB;
    float knee_dB;
    float makeup_dB;

    /* dinámica */
    float attack_ms;          /* ataque rama rápida (y lenta si attack_slow_ms <= 0) */
    float attack_slow_ms;     /* ataque rama lenta (0 = igual a attack_ms; slow optical cell ≈ 60 ms) */
    float release_ms;         /* rama lenta */
    float release_fast_ms;    /* rama rápida */
    DetectorType detector;
    SmoothDomain smooth_domain; /* SMOOTH_DB (FET) o SMOOTH_LIN (optical) */
    float rms_ms;
    float det_db_offset;      /* +3.0103 si DET_RMS + LUT medida por pico de seno */
    float sc_lf_boost_dB;     /* énfasis graves en sidechain (0 = plano; optical ≈ +4.5 dB) */
    float sc_lf_hz;
    float prog_release;       /* peso rama lenta (0 = solo rápida, 1 = solo lenta) */

    /* color armónico */
    ColorType color;
    float color_drive_dB;
    int oversample_2x;        /* 1 = procesa color a 2x (reduce aliasing en agudos) */

    /* mezcla / nivel */
    float mix;
    float output_dB;
} DynParams;

static inline DynParams dyn_defaults (void)
{
    DynParams p;
    p.curve = 0; p.curve_b = 0; p.curve_blend = 0.0f;
    p.threshold_dB = -18.0f; p.ratio = 3.0f; p.ratio_hi = 3.0f;
    p.ratio_knee_dB = 12.0f; p.knee_dB = 6.0f; p.makeup_dB = 0.0f;
    p.attack_ms = 10.0f; p.attack_slow_ms = 0.0f;
    p.release_ms = 200.0f; p.release_fast_ms = 40.0f;
    p.detector = DET_PEAK; p.smooth_domain = SMOOTH_DB;
    p.rms_ms = 10.0f; p.det_db_offset = 0.0f;
    p.sc_lf_boost_dB = 0.0f; p.sc_lf_hz = 250.0f;
    p.prog_release = 0.5f;
    p.color = COLOR_OFF; p.color_drive_dB = 0.0f; p.oversample_2x = 0;
    p.mix = 1.0f; p.output_dB = 0.0f;
    return p;
}

/* Preset clásico aproximado (sin LUT, validación inicial de optical reference sweep). */
static inline DynParams dyn_preset_opto (void)
{
    DynParams p = dyn_defaults();
    p.detector = DET_RMS; p.rms_ms = 10.0f;
    p.threshold_dB = -24.0f; p.knee_dB = 10.0f;
    p.ratio = 3.0f; p.ratio_hi = 5.2f; p.ratio_knee_dB = 14.0f;
    p.attack_ms = 10.0f; p.attack_slow_ms = 60.0f;
    p.release_fast_ms = 110.0f; p.release_ms = 1200.0f; p.prog_release = 0.25f;
    p.color = COLOR_TUBE_H2; p.color_drive_dB = 0.0f;
    return p;
}

/* Preset fiel de arquitectura (constantes de control dual-branch linear + LUT medido propio). */
static inline DynParams dyn_preset_opto_lin (const DynCurve* measured_curve)
{
    DynParams p = dyn_defaults();
    p.curve = measured_curve;
    p.detector = DET_ABS;
    p.smooth_domain = SMOOTH_LIN;
    p.attack_ms = 0.7f; p.attack_slow_ms = 60.0f;
    p.release_fast_ms = 260.0f; p.release_ms = 3090.0f; p.prog_release = 0.25f;
    p.color = COLOR_TUBE_RATIONAL; p.color_drive_dB = 0.0f;
    return p;
}

/* Preset UA optical medido completo (measured unit, v5):
 * - Memoria slow optical cell (attack_slow_ms=60 -> 50 ms burst RMSE baja de 2.50 a 0.43 dB!)
 * - Sidechain +4.5 dB @ 250 Hz -> -3.7 dB GR extra @ 100 Hz
 * - det_db_offset = +3.0103 dB (LUT por pico + DET_RMS)
 * - COLOR_TUBE_H2 (H2 > H3, alineado a reference PR=0.5) + oversampling 2x. */
static inline DynParams dyn_preset_opto_measured (const DynCurve* measured_curve)
{
    DynParams p = dyn_preset_opto_lin (measured_curve);
    p.detector = DET_RMS; p.rms_ms = 10.0f; p.det_db_offset = 3.0103f;
    p.sc_lf_boost_dB = 4.5f; p.sc_lf_hz = 250.0f;
    p.attack_ms = 3.0f; p.attack_slow_ms = 60.0f;
    p.release_fast_ms = 80.0f; p.release_ms = 1000.0f; p.prog_release = 0.40f;
    p.makeup_dB = 5.62f;
    p.color = COLOR_TUBE_H2; p.color_drive_dB = 0.0f; p.oversample_2x = 1;
    return p;
}

/* Preset UA FET medido completo (measured unit, v5):
 * - SMOOTH_DB (0.407 dB RMSE en 4:1)
 * - High-ratio fast-release mode: suelta rápida ajustada por grid search (50/40 ms, w=0.25) + +1.20 dB makeup
 * - COLOR_FET (H2 dominante, -44.0 dBc exacto @ 0 dBFS) + oversampling 2x + DC blocker. */
static inline DynParams dyn_preset_fet_measured (const DynCurve* measured_curve, int high_ratio_mode)
{
    DynParams p = dyn_defaults();
    p.curve = measured_curve;
    p.detector = DET_ABS;
    p.smooth_domain = SMOOTH_DB;
    p.attack_ms = 0.5f; p.attack_slow_ms = 0.0f;
    if (high_ratio_mode)
    {
        p.release_fast_ms = 50.0f;
        p.release_ms = 40.0f;
        p.prog_release = 0.25f;
        p.makeup_dB = 19.16f;
        p.color_drive_dB = 2.0f;
    }
    else
    {
        p.release_fast_ms = 550.0f;
        p.release_ms = 1000.0f;
        p.prog_release = 0.60f;
        p.makeup_dB = 17.96f;
        p.color_drive_dB = 0.0f;
    }
    p.color = COLOR_FET; p.oversample_2x = 1;
    return p;
}

static inline DynParams dyn_preset_fet (void)
{
    DynParams p = dyn_defaults();
    p.detector = DET_PEAK;
    p.threshold_dB = -28.0f; p.knee_dB = 2.0f;
    p.ratio = 4.0f; p.ratio_hi = 4.0f;
    p.attack_ms = 0.3f; p.release_ms = 200.0f;
    p.release_fast_ms = 80.0f; p.prog_release = 0.3f;
    p.color = COLOR_FET; p.color_drive_dB = 0.0f; p.oversample_2x = 1;
    return p;
}

/* ------------------------------------------------------------------ estado */
typedef struct
{
    float fs, env, rms_coef;
    float sc_lp, sc_lp_coef, sc_lf_gain;
    float gr_dB, gr_slow_dB;     /* SMOOTH_DB */
    float g_fast, g_slow;        /* SMOOTH_LIN (s0 + s1 = ganancia lineal) */
    float dc_x1, dc_y1, dc_R;    /* DC blocker (HPF ~15 Hz tras saturación asimétrica) */
    float os_prev;               /* muestra previa para upsampling 2x */
    float meter_gr_dB;
} DynState;

static inline void dyn_prepare (DynState* s, const DynParams* p, float fs)
{
    float w_slow = p->prog_release;
    if (w_slow < 0.0f) w_slow = 0.0f;
    if (w_slow > 1.0f) w_slow = 1.0f;
    s->fs = fs; s->env = 0.0f; s->gr_dB = 0.0f; s->gr_slow_dB = 0.0f;
    s->sc_lp = 0.0f;
    s->sc_lp_coef = (p->sc_lf_hz > 0.0f) ? (1.0f - expf (-2.0f * 3.14159265359f * p->sc_lf_hz / fs)) : 0.0f;
    s->sc_lf_gain = (p->sc_lf_boost_dB != 0.0f) ? (db2lin (p->sc_lf_boost_dB) - 1.0f) : 0.0f;
    s->g_fast = 1.0f - w_slow; s->g_slow = w_slow;
    s->dc_x1 = 0.0f; s->dc_y1 = 0.0f;
    s->dc_R = expf (-2.0f * 3.14159265359f * 15.0f / fs); /* 15 Hz DC blocker */
    s->os_prev = 0.0f;
    s->meter_gr_dB = 0.0f; s->rms_coef = onepole_coef (p->rms_ms, fs);
}

/* ------------------------------------------------------------------ 1) DETECTOR */
static inline float dyn_detect (DynState* s, const DynParams* p, float x)
{
    if (p->detector == DET_ABS) return fabsf (x);
    if (p->detector == DET_RMS)
    {
        s->env += s->rms_coef * (x * x - s->env);
        return sqrtf (s->env);
    }
    float a = fabsf (x);
    if (a > s->env) s->env = a;
    else s->env += onepole_coef (5.0f, s->fs) * (a - s->env);
    return s->env;
}

/* ------------------------------------------------------------------ 2) LEY ESTÁTICA */
static inline float dyn_static_gr (const DynParams* p, float in_dB)
{
    float T = p->threshold_dB, W = p->knee_dB, over;
    if (W > 0.0f && in_dB > (T - W * 0.5f) && in_dB < (T + W * 0.5f))
    {
        float d = in_dB - T + W * 0.5f; over = (d * d) / (2.0f * W);
    }
    else if (in_dB >= T + W * 0.5f) over = in_dB - T;
    else return 0.0f;

    float k = (p->ratio_knee_dB > 0.0f) ? p->ratio_knee_dB : 1.0f;
    float ratio_eff = p->ratio + (p->ratio_hi - p->ratio) * (over / (over + k));
    if (ratio_eff < 1.0f) ratio_eff = 1.0f;
    return over * (1.0f / ratio_eff - 1.0f);
}

/* ------------------------------------------------------------------ 3) DINÁMICA */
static inline float dyn_smooth_gr (DynState* s, const DynParams* p, float target_gr)
{
    float atk_s_ms = (p->attack_slow_ms > 0.0f) ? p->attack_slow_ms : p->attack_ms;
    float ac_f    = onepole_coef (p->attack_ms, s->fs);
    float ac_s    = onepole_coef (atk_s_ms, s->fs);
    float rc_f    = onepole_coef (p->release_fast_ms, s->fs);
    float rc_s    = onepole_coef (p->release_ms, s->fs);
    float w       = p->prog_release;
    if (w < 0.0f) w = 0.0f;
    if (w > 1.0f) w = 1.0f;

    if (p->smooth_domain == SMOOTH_LIN)
    {
        float g_target = db2lin (target_gr);
        float w_fast   = 1.0f - w;
        float t0 = w_fast * g_target, t1 = w * g_target;
        float g_cur = s->g_fast + s->g_slow;
        float r0 = (g_cur > g_target) ? (1.0f - ac_f) : (1.0f - rc_f);
        float r1 = (g_cur > g_target) ? (1.0f - ac_s) : (1.0f - rc_s);
        s->g_fast = r0 * (s->g_fast - t0) + t0;
        s->g_slow = r1 * (s->g_slow - t1) + t1;
        return lin2db (s->g_fast + s->g_slow);
    }

    float applied = (1.0f - w) * s->gr_dB + w * s->gr_slow_dB;
    if (target_gr < applied)
    {
        s->gr_dB      += ac_f * (target_gr - s->gr_dB);
        s->gr_slow_dB += ac_s * (target_gr - s->gr_slow_dB);
    }
    else
    {
        s->gr_dB      += rc_f * (target_gr - s->gr_dB);
        s->gr_slow_dB += rc_s * (target_gr - s->gr_slow_dB);
    }
    return (1.0f - w) * s->gr_dB + w * s->gr_slow_dB;
}

/* ------------------------------------------------------------------ 4) COLOR + OS2x + DC BLOCK */
static inline float dyn_color (const DynParams* p, float x)
{
    if (p->color == COLOR_OFF) return x;
    if (p->color == COLOR_FET)
    {
        /* FET profile medido es fuertemente dominante en H2 (-44..-55 dBc vs H3 -66 dBc). */
        float d = (p->color_drive_dB != 0.0f) ? db2lin (p->color_drive_dB) : 1.0f;
        float a2 = 0.0126f * d;
        float y = x + a2 * (x * x) - 0.001f * (x * x * x);
        if (y > 1.5f) y = 1.5f; else if (y < -1.5f) y = -1.5f;
        return y;
    }
    if (p->color == COLOR_TUBE_H2)
    {
        /* Calibrado a measured optical profile (H2=-51.9 dBc, H3=-57.8 dBc, THD=0.290% @ -12 dBFS)
         * + clip suave en niveles altos. */
        float d = (p->color_drive_dB != 0.0f) ? db2lin (p->color_drive_dB) : 1.0f;
        float xd = x * d;
        float y = xd + 0.0203f * (xd * xd);
        return tanhf (y * 0.49f) / (0.49f * d);
    }
    if (p->color == COLOR_TUBE_RATIONAL)
    {
        /* Asymmetric rational waveshaper (even-harmonic saturation). */
        float d = (p->color_drive_dB != 0.0f) ? db2lin (p->color_drive_dB) : 1.0f;
        float xd = x * d;
        float c0 = 12.0f, a = fabsf (xd);
        float gp = c0 / (c0 + (a + xd));
        float gn = c0 / (c0 + (a - xd));
        return xd * (0.44f * gp + 0.56f * gn) / d;
    }
    if (p->color_drive_dB <= 0.0f) return x;
    float d = db2lin (p->color_drive_dB);
    float xd = x * d, bias = 0.20f;
    return (tanhf (xd + bias) - tanhf (bias)) / d;
}

static inline float dyn_apply_color (DynState* s, const DynParams* p, float x)
{
    if (p->color == COLOR_OFF) return x;
    float y;
    if (p->oversample_2x)
    {
        float mid = 0.5f * (s->os_prev + x);
        s->os_prev = x;
        y = 0.5f * (dyn_color (p, mid) + dyn_color (p, x));
    }
    else
    {
        y = dyn_color (p, x);
    }
    /* DC blocker 1-polo (~15 Hz) obligatorio tras asimetría cuadrática (x^2). */
    float out = y - s->dc_x1 + s->dc_R * s->dc_y1;
    s->dc_x1 = y;
    s->dc_y1 = out;
    return out;
}

static inline float dyn_eval_gr (const DynParams* p, float lvl_dB)
{
    if (p->curve && p->curve_b) return dyn_curve_lerp_gr (p->curve, p->curve_b, p->curve_blend, lvl_dB);
    if (p->curve) return dyn_curve_gr (p->curve, lvl_dB);
    return dyn_static_gr (p, lvl_dB);
}

/* ------------------------------------------------------------------ PROCESO MONO */
static inline float dyn_process (DynState* s, const DynParams* p, float x)
{
    float sc = x;
    if (s->sc_lf_gain != 0.0f)
    {
        s->sc_lp += s->sc_lp_coef * (x - s->sc_lp);
        sc = x + s->sc_lf_gain * s->sc_lp;
    }
    float lvl_dB   = lin2db (dyn_detect (s, p, sc)) + p->det_db_offset;
    float target   = dyn_eval_gr (p, lvl_dB);
    float gr_dB    = dyn_smooth_gr (s, p, target);
    s->meter_gr_dB = gr_dB;

    float wet = dyn_apply_color (s, p, x * db2lin (gr_dB + p->makeup_dB));
    float out = x * (1.0f - p->mix) + wet * p->mix;
    return out * db2lin (p->output_dB);
}

/* ------------------------------------------------------------------ PROCESO ESTÉREO LINKED */
static inline void dyn_process_stereo (DynState* s_det, DynState* s_col_r, const DynParams* p,
                                        float in_l, float in_r, float* out_l, float* out_r)
{
    float link = (fabsf (in_l) >= fabsf (in_r)) ? in_l : in_r;
    float sc = link;
    if (s_det->sc_lf_gain != 0.0f)
    {
        s_det->sc_lp += s_det->sc_lp_coef * (link - s_det->sc_lp);
        sc = link + s_det->sc_lf_gain * s_det->sc_lp;
    }
    float lvl_dB = lin2db (dyn_detect (s_det, p, sc)) + p->det_db_offset;
    float gr_dB  = dyn_smooth_gr (s_det, p, dyn_eval_gr (p, lvl_dB));
    s_det->meter_gr_dB = gr_dB;

    float g = db2lin (gr_dB + p->makeup_dB);
    float wet_l = dyn_apply_color (s_det,   p, in_l * g);
    float wet_r = dyn_apply_color (s_col_r, p, in_r * g);
    float gout = db2lin (p->output_dB);
    *out_l = (in_l * (1.0f - p->mix) + wet_l * p->mix) * gout;
    *out_r = (in_r * (1.0f - p->mix) + wet_r * p->mix) * gout;
}

#endif /* VOCAL_DSP_DYNAMICS_H */
