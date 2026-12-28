/* Motor de PipoBox. API C, única para la app de Mac, la de Windows y el plugin.
 *
 * - Tiempos en segundos, niveles en dB. El audio original nunca se modifica.
 * - Las funciones se pueden llamar desde cualquier hilo, menos pb_open_device y pb_destroy: hilo principal.
 * - pb_track_export y pb_track_render_peaks tardan: llamarlas fuera del hilo principal.
 * - No llamar a pb_destroy mientras otra función siga en curso.
 */
#ifndef PIPOBOX_H
#define PIPOBOX_H

#include <stdint.h>

#if defined(_WIN32)
  #ifdef PB_BUILDING
    #define PB_API __declspec(dllexport)
  #else
    #define PB_API __declspec(dllimport)
  #endif
#else
  #define PB_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct pb_engine pb_engine;

enum { PB_SILENCE = 1, PB_AMPLIFY = 2, PB_DYNAMICS = 4, PB_EQUALIZER = 8, PB_LEVELS = 16, PB_ESS = 32, PB_POPS = 64 }; /* pb_chain.on */
enum { PB_MODEL_CURVE = 0, PB_MODEL_OPTICAL = 1, PB_MODEL_COLOR = 2, PB_MODEL_FET = 3 };
enum { PB_OPTICAL_2A = 0, PB_OPTICAL_3A = 1 };
enum { PB_FET_4 = 0, PB_FET_8 = 1, PB_FET_12 = 2, PB_FET_20 = 3, PB_FET_SMASH = 4 };
enum { PB_TAPE = 0, PB_TUBE = 1, PB_TRANSFORMER = 2 };
enum { PB_MAX_POINTS = 64, PB_BANDS = 8 };

/* Todo lo que un canal aplica. Partir siempre de pb_chain_defaults. */
typedef struct {
    uint32_t on;                                   /* suma de PB_SILENCE, PB_AMPLIFY... */

    int32_t auto_silence;
    double  silence_below_db, silence_longer_ms;
    double  silence_fade_in_ms, silence_fade_out_ms;   /* bordes suaves, dentro del tramo: al volver la voz y al irse. También en cortes manuales */
    double  silence_pad_before_ms, silence_pad_after_ms; /* solo automático: cuánto se respeta antes y después de la voz */
    double  silence_depth_db;                      /* solo automático: cuánto baja; -80 o menos es silencio absoluto */

    double  gain_db;

    int32_t model;
    int32_t point_count;                           /* curva: 2 o más puntos con x creciente */
    double  point_x[PB_MAX_POINTS], point_y[PB_MAX_POINTS];
    int32_t splines, joint, rms;
    double  attack_ms, release_ms, det_attack_ms, det_release_ms, lookahead_ms; /* lookahead: 0 a 30 */
    double  in_gain_db, out_gain_db, low_hz, high_hz;

    int32_t optical_type, optical_limit;           /* limit: 1 usa la curva medida Limit */
    double  optical_reduction, optical_gain_db;    /* reducción: 0 a 100 */

    int32_t color_character;
    double  color_threshold_db, color_ratio, color_attack_ms, color_release_ms;
    double  color_saturation, color_mix, color_gain_db; /* saturación y mezcla: 0 a 100 */

    int32_t fet_ratio;
    double  fet_input_db, fet_output_db;           /* entrada: cuánto empuja contra el umbral fijo */
    double  fet_attack, fet_release, fet_mix;      /* ataque y relajación: 0 lento a 100 rápido; mezcla: 0 a 100 */

    double  eq_db[PB_BANDS], eq_master;            /* de agudos a graves; master en % */

    double  level_ride;                            /* 0 a 100: además empareja frase por frase */
    double  level_db, ess, ess_from_hz, pops;      /* ess y pops: 0 a 100 */
} pb_chain;

typedef struct { double start, end; } pb_range;
typedef struct { double sample_rate, duration; int32_t channels; float peak; } pb_track_info;
typedef struct { float peak, reduction_db; } pb_meter; /* reducción: 0 o positiva */

/* Devuelve 0 para cancelar. */
typedef int32_t (*pb_progress)(double done, void* context);

PB_API pb_engine* pb_create(void);
PB_API void pb_destroy(pb_engine*);
/* Texto del último error del hilo que llama. Vale hasta su próxima llamada que falle. */
PB_API const char* pb_last_error(void);
PB_API void pb_chain_defaults(pb_chain*);

/* Abre la salida de audio del sistema. 1 si pudo. */
PB_API int32_t pb_open_device(pb_engine*);
/* Cortes de audio desde que se abrió la salida, o -1 si no se sabe. load: carga de 0 a 1; puede ser NULL. */
PB_API int32_t pb_device_dropouts(pb_engine*, double* load);
/* Para plugin y pruebas: genera `frames` muestras estéreo sin dispositivo. No usar con el dispositivo abierto. */
PB_API int32_t pb_render(pb_engine*, float* left, float* right, int32_t frames, double sample_rate);

/* Carga un audio (mono o estéreo). Devuelve el id del canal, o -1. */
PB_API int32_t pb_track_add(pb_engine*, const char* utf8_path);
PB_API int32_t pb_track_remove(pb_engine*, int32_t id);
PB_API int32_t pb_track_get_info(pb_engine*, int32_t id, pb_track_info*);
PB_API int32_t pb_track_set_chain(pb_engine*, int32_t id, const pb_chain*);
/* cuts: silencio absoluto. soft: baja 12 dB. Solo actúan si PB_SILENCE está activo. */
PB_API int32_t pb_track_set_ranges(pb_engine*, int32_t id, const pb_range* cuts, int32_t cut_count, const pb_range* soft, int32_t soft_count);
/* Ediciones: cada una baja hasta `depth_db` (-80 o menos: silencio absoluto) con bordes en coseno dentro del tramo:
 * `fade_out_ms` al irse la voz y `fade_in_ms` al volver; si no caben se achican en proporción. Donde se juntan varias
 * manda la ganancia más baja. Reemplaza la lista anterior. Solo actúan si PB_SILENCE está activo. */
typedef struct { double start, end, fade_out_ms, fade_in_ms, depth_db; } pb_edit;
PB_API int32_t pb_track_set_edits(pb_engine*, int32_t id, const pb_edit*, int32_t count);
/* La app resuelve mute y solo, y avisa acá qué se oye. */
PB_API int32_t pb_track_set_audible(pb_engine*, int32_t id, int32_t audible);
/* Lo más alto desde la última lectura. */
PB_API int32_t pb_track_read_meter(pb_engine*, int32_t id, pb_meter*);

PB_API void pb_play(pb_engine*);
PB_API void pb_pause(pb_engine*);
PB_API int32_t pb_is_playing(pb_engine*);
PB_API void pb_seek(pb_engine*, double seconds);
PB_API double pb_position(pb_engine*);
PB_API void pb_set_listen_processed(pb_engine*, int32_t processed);
PB_API void pb_set_monitor_gain(pb_engine*, double db); /* solo escucha; no afecta al exportar */
PB_API float pb_read_master_peak(pb_engine*);           /* antes del tope de 0 dB de la escucha */

/* Onda procesada, `per_second` columnas por segundo. Devuelve cuántas escribió, o -1. reduction_db puede ser NULL. */
PB_API int32_t pb_track_render_peaks(pb_engine*, int32_t id, double per_second, float* up, float* down, float* reduction_db, int32_t capacity);
/* WAV con la frecuencia y duración del original. bits: 16, 24 o 32 (flotante). peak puede ser NULL;
 * si pasa de 1.0 en 16 o 24 bits, el archivo saturó. No pisa ningún audio cargado. */
PB_API int32_t pb_track_export(pb_engine*, int32_t id, const char* utf8_path, int32_t bits, float* peak, pb_progress, void* context);

/* Curva de entrada a salida en dB que aplica Dynamics con estos ajustes, sin tiempos: para el gráfico. Incluye la reducción, no las ganancias. */
PB_API int32_t pb_dynamics_curve(const pb_chain*, const double* in_db, double* out_db, int32_t count);

/* 1 si todavía se calcula algo de los últimos ajustes del canal (hoy: Igualar niveles); 0 si ya suena todo. */
PB_API int32_t pb_track_is_busy(pb_engine*, int32_t id);

/* Arreglos que se calculan antes de la cadena, en este orden y siempre desde el original:
 * clics, filtración, alineación. Partir de pb_repair_none. */
typedef struct {
    double  declick;                               /* sensibilidad, 0 a 100; 0 no hace nada */
    int32_t bleed_id;  double bleed_amount;        /* canal que se cuela, o -1; cuánto se quita, 0 a 100 */
    int32_t guide_id;  double align_amount;        /* canal guía, o -1; cuánto se corrige, 0 a 100 */
} pb_repair;
typedef struct { int32_t clicks; double bleed_removed_db; } pb_repair_result; /* clics reparados; energía quitada, 0 o positiva */
PB_API void pb_repair_none(pb_repair*);
/* Tarda: fuera del hilo principal. Desde ahí se oye, se dibuja y se exporta la versión arreglada, con el mismo largo.
 * Si falla o se cancela, queda la que estaba. result puede ser NULL. */
PB_API int32_t pb_track_repair(pb_engine*, int32_t id, const pb_repair*, pb_repair_result*, pb_progress, void* context);

/* ---- Alinear por frases ----
 * Dos pasos separados: analizar (propone, no toca nada) y aplicar un mapa explícito que manda la app.
 * Los tiempos «src» son del audio del canal (ya sin clics ni filtración); los «dst», del resultado.
 * pb_repair.align_amount queda para las sesiones anteriores. */
enum { PB_PHRASE_MOVED = 0,   /* seguro: conviene aplicar la propuesta (puede ser no mover nada) */
       PB_PHRASE_DOUBT = 1,   /* dudosa: hay propuesta, pero conviene no aplicarla sin escuchar */
       PB_PHRASE_NOMATCH = 2, /* canta otra cosa que la guía */
       PB_PHRASE_MISSING = 3, /* la guía canta y el canal no: src vacío, dst es el tramo de la guía */
       PB_PHRASE_EXTRA = 4,   /* el canal canta y la guía no: no se mueve */
       PB_PHRASE_MANUAL = 5 };/* la pone la app */
typedef struct { double src, dst; } pb_point; /* punto interno del mapa: ese instante propio queda ahí */
typedef struct {
    double  src_start, src_end, dst_start, dst_end; /* dst es lo propuesto; sin propuesta es igual a src */
    double  confidence;                             /* 0 a 1 */
    int32_t state, point_first, point_count;        /* puntos en el arreglo común, crecientes en src y dst */
} pb_phrase;
typedef struct {
    double amount;      /* 0 a 100: cuánto de la corrección se propone */
    double max_stretch; /* 1 a 3: cuánto se estira o aprieta como mucho lo sostenido (ataques y consonantes, nada) */
    double search_ms;   /* 100 a 3000: hasta dónde se busca el instante que corresponde */
    double strictness;  /* 0 a 100: seguridad que pide para PB_PHRASE_MOVED */
} pb_align_options;
PB_API void pb_align_defaults(pb_align_options*); /* 100, 1.35, 1000, 50 */
/* Frases y huecos del canal contra la guía (la versión que suena de la guía), en orden de dst_start, sin pisarse.
 * to <= from: el canal entero; si no, solo ese tramo y buscando el doble de lejos.
 * Devuelve cuántas frases (y en *point_total cuántos puntos), o -1 si falla, se cancela o no caben. Tarda. */
PB_API int32_t pb_track_analyze_phrases(pb_engine*, int32_t id, int32_t guide_id, const pb_align_options*, double from, double to,
                                        pb_phrase* out, int32_t capacity, pb_point* points, int32_t point_capacity, int32_t* point_total,
                                        pb_progress, void* context);
/* Un tramo que se coloca en el resultado. Los propios (over 0) se sacan de su sitio y se ponen en dst: no deben pisarse
 * ni en src ni en dst. Lo que no está en ninguno se acomoda en los huecos entre ellos: pasar también
 * las frases que no se mueven (dst = src). Los de relleno (over 1) se suman encima, del canal from_id (-1: este mismo). */
typedef struct {
    double  src_start, src_end, dst_start, dst_end;
    int32_t point_first, point_count;
    int32_t from_id, over, mute;
    double  gain_db, fade_in_ms, fade_out_ms;
} pb_clip;
/* Reemplaza el mapa del canal (count 0: sin cambios, el original). Donde nada se mueve la copia es exacta muestra por muestra,
 * y solo se rehacen los tramos que cambiaron respecto del mapa anterior. Desde ahí se oye, se dibuja y se exporta. Fuera del
 * hilo principal. Los rellenos toman el audio de from_id en ese momento: si cambia, volver a llamar. */
PB_API int32_t pb_track_set_clips(pb_engine*, int32_t id, const pb_clip*, int32_t count, const pb_point*, int32_t point_count);
/* Dónde canta el canal `id` (en su audio, sin mover) algo parecido a lo que la guía canta en [start, end), de mejor a peor y
 * sin pisarse. radius > 0: solo a esa distancia de `start`. Devuelve cuántos (hasta 8), o -1. */
typedef struct { double start, end, score; } pb_candidate;
PB_API int32_t pb_track_match(pb_engine*, int32_t id, int32_t guide_id, double start, double end, double radius, pb_candidate*, int32_t capacity);
/* Solo para escuchar: suenan nada más estos dos canales, `left` a la izquierda y `right` a la derecha (o los dos al centro).
 * right -1: solo `left`, como suena siempre. left -1: vuelve a lo normal. No afecta a exportar ni a las ondas. */
PB_API void pb_set_listen_pair(pb_engine*, int32_t left, int32_t right, int32_t center);

typedef struct { double start, end, clarity, level_db; } pb_breath; /* clarity: 0 a 1, qué tan claro es; level_db: su volumen medio */
/* Respiraciones de 60 a 1500 ms del audio (alineado, si lo está), en orden y sin pisarse. Devuelve cuántas, o -1. Tarda. */
PB_API int32_t pb_track_find_breaths(pb_engine*, int32_t id, pb_breath* out, int32_t capacity);

/* Pausas del audio (alineado, si lo está) bajo `below_db` durante `longer_ms` o más, sin márgenes: lo mismo que
 * calla auto_silence. Devuelve cuántas, o -1. Rápida. */
PB_API int32_t pb_track_find_silences(pb_engine*, int32_t id, double below_db, double longer_ms, pb_range* out, int32_t capacity);

/* Lo que quita una herramienta: PB_ESS, PB_POPS, PB_DECLICK o PB_BLEED. Es la señal que entra a esa etapa menos la que sale,
 * en su lugar del tiempo original y sin pasar por las etapas siguientes. Con la herramienta apagada es silencio. */
enum { PB_DECLICK = 128, PB_BLEED = 256 };
/* Escucha solo eso en todos los canales audibles; 0 vuelve a lo normal. No afecta a exportar ni a las ondas. */
PB_API int32_t pb_set_listen_removed(pb_engine*, uint32_t tool);
/* Compensación de volumen de un canal para comparar ajustes: de −24 a +24 dB, solo en la escucha procesada.
 * No afecta a Original, a pb_set_listen_removed, a exportar, a las ondas ni a los medidores del canal. */
PB_API int32_t pb_track_set_listen_trim(pb_engine*, int32_t id, double db);
/* Pico de lo quitado por columna, para pintarlo sobre la onda. Mismas columnas que pb_track_render_peaks.
 * Sumando PB_REMOVED_DB a `tool` (solo PB_ESS y PB_POPS), `up` trae en su lugar cuántos dB bajó la etapa en cada columna. */
#define PB_REMOVED_DB 0x80000000u
PB_API int32_t pb_track_render_removed(pb_engine*, int32_t id, uint32_t tool, double per_second, float* up, float* down, int32_t capacity);

/* Detalle de un tramo, en segundos, hasta muestra por muestra. what: PB_VIEW_ORIGINAL, PB_VIEW_PROCESSED, o una herramienta
 * de pb_set_listen_removed para ver lo que quita. lo y hi llevan signo; rms puede ser NULL. Con más columnas que muestras, repite.
 * Rápida para tramos cortos: procesa solo el tramo y un poco antes. Devuelve columnas escritas o -1. */
enum { PB_VIEW_ORIGINAL = 0, PB_VIEW_PROCESSED = 1 };
PB_API int32_t pb_track_render_view(pb_engine*, int32_t id, uint32_t what, double start, double end, float* lo, float* hi, float* rms, int32_t columns);
/* Espectrograma: rows filas de 40 Hz a 20 kHz en escala logarítmica, la primera es la más grave; db[fila * columns + columna], de -110 a 0. */
PB_API int32_t pb_track_render_spectrum(pb_engine*, int32_t id, uint32_t what, double start, double end, float* db, int32_t columns, int32_t rows);

/* Nombre de la salida en uso, o "". Vale hasta la próxima llamada en el mismo hilo. La salida sigue a la del sistema. */
PB_API const char* pb_device_name(pb_engine*);

#ifdef __cplusplus
}
#endif
#endif
