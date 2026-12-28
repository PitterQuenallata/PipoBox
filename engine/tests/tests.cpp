// Pruebas del motor, solo por la API C. `pipobox_tests` corre todo; `pipobox_tests --medir` mide velocidad.
#include "pipobox.h"
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <string>
#include <thread>
#include <tuple>
#include <vector>

namespace fs = std::filesystem;
using Audio = std::vector<std::vector<float>>;
static int bad = 0;
static fs::path dir;
static void check(const std::string& t, bool ok, double v = NAN) {
    printf("%s %s", ok ? "bien " : "MAL  ", t.c_str()); if (!std::isnan(v)) printf("  [%.3f]", v); puts(""); if (!ok) ++bad;
}

// WAV flotante escrito y leído a mano, para no depender de JUCE.
static std::string save(const std::string& name, const Audio& a, uint32_t rate) {
    const auto path = (dir / name).string(); std::ofstream f(path, std::ios::binary);
    const uint16_t ch = (uint16_t) a.size(), format = 3, bits = 32, align = (uint16_t) (ch * 4);
    const uint32_t data = (uint32_t) a[0].size() * align, riff = 36 + data, size = 16, bytes = rate * align;
    auto w = [&](const auto& v) { f.write((const char*) &v, sizeof v); };
    f.write("RIFF", 4); w(riff); f.write("WAVEfmt ", 8); w(size); w(format); w(ch); w(rate); w(bytes); w(align); w(bits); f.write("data", 4); w(data);
    for (size_t i = 0; i < a[0].size(); ++i) for (auto& c : a) w(c[i]);
    return path;
}
static Audio load(const std::string& path) { // solo flotante de 32
    std::ifstream f(path, std::ios::binary); std::vector<char> d((std::istreambuf_iterator<char>(f)), {});
    uint16_t ch = 0; Audio a;
    for (size_t p = 12; p + 8 <= d.size();) {
        uint32_t n; memcpy(&n, &d[p + 4], 4);
        if (!memcmp(&d[p], "fmt ", 4)) memcpy(&ch, &d[p + 10], 2);
        if (!memcmp(&d[p], "data", 4)) { a.assign(ch, std::vector<float>(n / 4 / ch)); for (size_t i = 0; i < n / 4; ++i) memcpy(&a[i % ch][i / ch], &d[p + 8 + i * 4], 4); break; }
        p += 8 + n + (n & 1);
    }
    return a;
}
static std::vector<float> sine(double hz, double amp, double seconds, double rate = 48000) {
    std::vector<float> v((size_t) (seconds * rate)); for (size_t i = 0; i < v.size(); ++i) v[i] = (float) (amp * std::sin(2 * M_PI * hz * (double) i / rate)); return v;
}
static std::vector<float> noise(double amp, double seconds, double rate = 48000) {
    std::vector<float> v((size_t) (seconds * rate)); uint32_t s = 7; for (auto& x : v) { s = s * 1664525 + 1013904223; x = (float) (amp * ((double) s / 2147483648.0 - 1)); } return v;
}
static double dB(double v) { return 20 * std::log10(std::max(v, 1e-9)); }
static double rms(const std::vector<float>& v, size_t a, size_t b) { double s = 0; for (size_t i = a; i < b; ++i) s += (double) v[i] * v[i]; return std::sqrt(s / (double) (b - a)); }
static double top(const std::vector<float>& v, size_t a, size_t b) { double m = 0; for (size_t i = a; i < b; ++i) m = std::max(m, (double) std::abs(v[i])); return m; }
static double differ(const std::vector<float>& x, const std::vector<float>& y, size_t a, size_t b) { double m = 0; for (size_t i = a; i < b; ++i) m = std::max(m, (double) std::abs(x[i] - y[i])); return dB(m); }
static pb_chain chain(uint32_t on) { pb_chain c; pb_chain_defaults(&c); c.on = on; return c; }

struct Desk {
    pb_engine* e = pb_create();
    ~Desk() { pb_destroy(e); }
    int add(const Audio& a, uint32_t rate = 48000, const std::string& name = "a.wav") { return pb_track_add(e, save(name, a, rate).c_str()); }
    Audio out(int id, const pb_chain& c, float* peak = nullptr) {
        const auto p = (dir / "salida.wav").string();
        if (!pb_track_set_chain(e, id, &c) || !pb_track_export(e, id, p.c_str(), 32, peak, nullptr, nullptr)) { check(std::string("exporta: ") + pb_last_error(), false); return {}; }
        return load(p);
    }
    /// Detiene, deja pasar el fundido de salida y vuelve a empezar de cero.
    void restart() { pb_pause(e); hear(480); pb_seek(e, 0); pb_play(e); }
    std::vector<float> hear(size_t n, double rate = 48000, int block = 480) {
        std::vector<float> l(n), r(n); for (size_t i = 0; i < n; i += (size_t) block) pb_render(e, &l[i], &r[i], (int) std::min((size_t) block, n - i), rate); return l;
    }
};
/// Nivel de un seno después de la cadena, contra el original.
static double change(double hz, double amp, const pb_chain& c, double rate = 48000) {
    Desk d; auto x = sine(hz, amp, 2, rate); auto y = d.out(d.add({ x }, (uint32_t) rate), c)[0]; const auto n = x.size(); return dB(rms(y, n / 2, n - 4800)) - dB(rms(x, n / 2, n - 4800));
}

static void tools() {
    { Desk d; Audio a { noise(0.5, 1.3), sine(300, 0.4, 1.3) }; const int id = d.add(a);
      auto y = d.out(id, chain(0));
      check("sin herramientas sale idéntico y del mismo largo", y.size() == 2 && y[0] == a[0] && y[1] == a[1]);
      y = d.out(id, chain(PB_DYNAMICS)); check("curva plana no cambia nada", differ(y[0], a[0], 0, a[0].size()) < -100, differ(y[0], a[0], 0, a[0].size()));
      auto c = chain(PB_DYNAMICS); c.model = PB_MODEL_COLOR; c.color_mix = 0; c.color_gain_db = 0;
      y = d.out(id, c); // 300 Hz: la señal directa pasa por el sobremuestreo y debe volver en su lugar
      check("color sin mezcla vuelve alineado a la muestra", differ(y[1], a[1], 2000, a[1].size() - 2000) < -60, differ(y[1], a[1], 2000, a[1].size() - 2000)); }
    { auto c = chain(PB_AMPLIFY); c.gain_db = -6; check("Amplify −6 dB", std::abs(change(1000, 0.5, c) + 6) < 0.01); }

    { Desk d; auto x = noise(0.5, 2); const int id = d.add({ x }); auto c = chain(PB_SILENCE | PB_EQUALIZER); c.eq_db[7] = 12;
      pb_range cut { 0.5, 1.0 }, soft { 1.4, 1.6 }; pb_track_set_ranges(d.e, id, &cut, 1, &soft, 1); auto y = d.out(id, c)[0];
      check("Silence deja cero absoluto, aun con EQ", top(y, 24000 + 150, 48000 - 150) == 0 && top(y, 23000, 24000) > 0.1 && top(y, 48000, 49000) > 0.1);
      c.eq_db[7] = 0; y = d.out(id, c)[0]; check("tramo suave baja 12 dB", std::abs(dB(rms(y, 68000, 76000) / rms(x, 68000, 76000)) + 12.04) < 0.05);
      check("fuera de los tramos no toca nada", differ(y, x, 0, 24000) < -120 && differ(y, x, 48000, 67200) < -120); }
    { Desk d; auto x = sine(500, 0.5, 3); for (size_t i = 48000; i < 72000; ++i) x[i] *= 0.004f; for (size_t i = 96000; i < 100800; ++i) x[i] *= 0.004f; // 500 ms y 100 ms
      auto c = chain(PB_SILENCE); c.auto_silence = 1; auto y = d.out(d.add({ x }), c)[0];
      check("Silence automático: corta la pausa larga y deja la corta", top(y, 48500, 71500) == 0 && top(y, 96500, 100000) > 0.001 && differ(y, x, 0, 47900) < -120); }

    { auto c = chain(PB_DYNAMICS); c.point_count = 3; c.point_x[1] = c.point_y[1] = -18; c.point_x[2] = 0; c.point_y[2] = -9;
      // 0 dB de pico entra, −9 sale; el detector de picos queda apenas por debajo del pico.
      const double at0 = change(1000, 1, c), low = change(1000, 0.05, c);
      check("curva: 2:1 sobre −18 baja 9 dB a tope", std::abs(at0 + 9) < 0.5, at0); check("curva: debajo del umbral no toca", std::abs(low) < 0.01, low);
      Desk d; auto x = sine(1000, 0.05, 2); auto loud = sine(1000, 1, 2); std::copy(loud.begin() + 48000, loud.end(), x.begin() + 48000);
      const int id = d.add({ x }); c.attack_ms = 3; c.lookahead_ms = 0; const double none = top(d.out(id, c)[0], 48000, 48100); c.lookahead_ms = 5; const double ahead = top(d.out(id, c)[0], 48000, 48100);
      check("lookahead frena el golpe de entrada", ahead < none * 0.6, ahead / none);
      c.low_hz = 3000; const double kept = change(300, 0.9, c), cut = change(9000, 0.9, c);
      check("Band Limiting: comprime 9 kHz y deja 300 Hz", kept > -0.5 && cut < -7, cut);
      { auto f = c; f.point_count = 0; f.low_hz = 300; f.high_hz = 5000; double worst = 0; for (double hz : { 100.0, 300.0, 1000.0, 5000.0, 12000.0 }) worst = std::max(worst, std::abs(change(hz, 0.3, f))); check("Band Limiting con curva plana queda plano", worst < 0.1, worst); }
      c.low_hz = 0; Audio s { sine(1000, 1, 1), sine(1000, 0.05, 1) }; Desk j; const int k = j.add(s); auto y = j.out(k, c); const double together = dB(rms(y[1], 24000, 40000) / rms(s[1], 24000, 40000));
      c.joint = 0; y = j.out(k, c); const double apart = dB(rms(y[1], 24000, 40000) / rms(s[1], 24000, 40000));
      check("Joint Channels une o separa los lados", together < -8 && std::abs(apart) < 0.05, together); }
    { auto c = chain(PB_DYNAMICS); c.model = PB_MODEL_OPTICAL; c.optical_gain_db = 0; double last = 1; bool falls = true;
      for (double r : { 0.0, 20.0, 40.0, 60.0, 80.0, 100.0 }) { c.optical_reduction = r; const double v = change(1000, 0.5, c); falls &= v < last; last = v; if (r == 0) check("óptico en 0 no comprime", std::abs(v) < 0.4, v); }
      check("óptico: más reducción, más baja", falls && last < -12, last);
      c.optical_reduction = 0; const double hi = change(15000, 0.1, c) - change(1000, 0.1, c); check("óptico no apaga los agudos", std::abs(hi) < 0.1, hi); }
    for (int kind : { PB_TAPE, PB_TUBE, PB_TRANSFORMER }) {
        auto c = chain(PB_DYNAMICS); c.model = PB_MODEL_COLOR; c.color_character = kind; c.color_gain_db = 0; c.color_saturation = 0;
        const double lo = change(1000, 0.05, c), hi = change(15000, 0.05, c); check("color " + std::to_string(kind) + ": limpio y parejo con señal baja", std::abs(lo) < 0.1 && std::abs(hi) < 0.3, hi);
        c.color_saturation = 100; c.color_threshold_db = -30; const double v = change(1000, 0.7, c); check("color " + std::to_string(kind) + ": comprime fuerte", v < -8 && v > -30, v); }
    { auto c = chain(PB_EQUALIZER); c.eq_db[3] = 6; const double at = change(1500, 0.2, c), far = change(94, 0.2, c); check("EQ: +6 en 1.5K", std::abs(at - 6) < 0.1 && std::abs(far) < 0.1, at);
      c.eq_db[3] = 0; c.eq_db[7] = -10; const double b = change(60, 0.2, c); c.eq_db[7] = 0; c.eq_db[0] = 8; const double t = change(18000, 0.2, c); c.eq_db[0] = 0; c.eq_master = 50; const double m = change(1000, 0.2, c);
      check("EQ: extremos y Master 50 %", b < -8 && t > 6 && std::abs(m + 6.02) < 0.01, t); }
    { Desk d; auto x = sine(300, 0.3, 4); const auto hiss = noise(0.3, 4); // eses: ruido agudo de 150 ms sobre una nota
      for (size_t at : { 48000, 96000, 144000 }) for (size_t i = 0; i < 7200; ++i) x[at + i] = 0.2f * (hiss[at + i + 1] - hiss[at + i]);
      auto c = chain(PB_ESS); c.ess = 100; const int id = d.add({ x }); const auto y = d.out(id, c)[0];
      const double s = dB(rms(y, 49000, 54000) / rms(x, 49000, 54000)); check("Eses: baja la ese", s < -7 && s > -16, s);
      check("Eses: fuera de las eses no toca ni una muestra", differ(y, x, 0, 46000) < -170 && differ(y, x, 60000, 94000) < -170);
      c.ess = 50; const double h = dB(rms(d.out(id, c)[0], 49000, 54000) / rms(x, 49000, 54000)); check("Eses: a 50 % baja cerca de la mitad", h < -3.5 && h > -8, h);
      auto q = x; for (auto& v : q) v *= 0.1f; c.ess = 100; const auto z = d.out(d.add({ q }), c)[0]; const double w = dB(rms(z, 49000, 54000) / rms(q, 49000, 54000)); check("Eses: actúa igual con voz baja", std::abs(w - s) < 0.5, w);
      const auto t = sine(8500, 0.3, 2); check("Eses: un tono agudo sostenido no es una ese", d.out(d.add({ t }), c)[0] == t); }
    { Desk d; const auto clean = sine(220, 0.3, 4); auto x = clean; const auto thump = sine(40, 0.6, 0.08); // golpes de 80 ms
      for (size_t at : { 48000, 96000, 144000 }) for (size_t i = 0; i < thump.size(); ++i) x[at + i] += thump[i] * (float) std::sin(M_PI * (double) i / (double) thump.size());
      auto c = chain(PB_POPS); c.pops = 80; const auto y = d.out(d.add({ x }), c)[0];
      double before = 0, after = 0; for (size_t i = 48000; i < 51840; ++i) { before += std::pow(x[i] - clean[i], 2); after += std::pow(y[i] - clean[i], 2); }
      check("Golpes de P: baja el golpe", 10 * std::log10(before / after) > 7, 10 * std::log10(before / after));
      check("Golpes de P: fuera del golpe no toca ni una muestra", differ(y, x, 0, 46000) < -170 && differ(y, x, 56000, 94000) < -170);
      for (double hz : { 80.0, 110.0, 147.0 }) { const auto low = sine(hz, 0.5, 2); check("Golpes de P: un bajo en " + std::to_string((int) hz) + " Hz sale intacto", d.out(d.add({ low }), c)[0] == low); } }
    { Desk d; auto c = chain(PB_LEVELS); c.level_db = -16; double r[2]; int i = 0; for (double amp : { 0.05, 0.8 }) { auto y = d.out(d.add({ sine(997, amp, 3) }), c)[0]; r[i++] = dB(rms(y, 20000, 120000)); }
      // −16 equivale a −23 LUFS; un seno de 997 Hz mono mide su RMS.
      check("Igualar niveles: dos voces quedan iguales, en −23 LUFS", std::abs(r[0] - r[1]) < 0.05 && std::abs(r[0] + 23) < 0.1, r[0]);
      auto x = sine(997, 0.01, 3); x[50000] = 0.9f; c.level_db = 0; const double p = top(d.out(d.add({ x }), c)[0], 0, x.size()); check("Igualar niveles: el pico no pasa de −1 dB", p <= 0.892 && p > 0.88, dB(p)); }
    { Desk d; auto x = sine(997, 0.05, 12); const auto loud = sine(997, 0.3, 4); std::copy(loud.begin(), loud.end(), x.begin() + 192000); for (size_t i = 384000; i < 432000; ++i) x[i] = 0;
      auto c = chain(PB_LEVELS); const int id = d.add({ x }); auto spread = [&](const std::vector<float>& v) { return dB(rms(v, 250000, 320000) / rms(v, 60000, 130000)); };
      const auto flat = d.out(id, c)[0]; c.level_ride = 100; const auto ride = d.out(id, c)[0];
      check("level_ride 0 no empareja frases", std::abs(spread(flat) - spread(x)) < 0.01, spread(flat));
      check("level_ride 100 acerca las frases", spread(ride) < spread(flat) - 8, spread(ride));
      pb_play(d.e); for (int i = 0; i < 2000 && pb_track_is_busy(d.e, id); ++i) std::this_thread::sleep_for(std::chrono::milliseconds(5)); pb_seek(d.e, 0); d.hear(4800); pb_seek(d.e, 0); d.hear(480);
      const auto h = d.hear(x.size()); check("level_ride: lo que suena es lo que exporta", differ(h, ride, 9600, x.size() - 9600) < -90, differ(h, ride, 9600, x.size() - 9600)); }
    { Desk d; auto x = sine(500, 0.5, 4); for (size_t i = 48000; i < 144000; ++i) x[i] *= 0.004f; const int id = d.add({ x }); auto c = chain(PB_SILENCE); c.auto_silence = 1;
      c.silence_fade_out_ms = 100; c.silence_fade_in_ms = 200; auto y = d.out(id, c)[0];
      auto gain = [&](double at) { const auto a = (size_t) (at * 48000); return rms(y, a, a + 96) / rms(x, a, a + 96); };
      check("Silencio: bordes en coseno, dentro del tramo", std::abs(gain(1.05 - 0.001) - 0.5) < 0.05 && std::abs(gain(2.9 - 0.001) - 0.5) < 0.05 && differ(y, x, 0, 48000) < -170 && differ(y, x, 144000, 192000) < -170, gain(1.05 - 0.001));
      c.silence_fade_in_ms = c.silence_fade_out_ms = 3; c.silence_pad_after_ms = 300; c.silence_pad_before_ms = 500; y = d.out(id, c)[0];
      check("Silencio: los márgenes recortan el tramo", differ(y, x, 0, 62400) < -170 && differ(y, x, 120000, 192000) < -170 && top(y, 63000, 119000) == 0);
      c.silence_depth_db = -20; y = d.out(id, c)[0]; const double v = dB(rms(y, 70000, 110000) / rms(x, 70000, 110000)); check("Silencio: profundidad", std::abs(v + 20) < 0.05, v);
      pb_range cut { 1.5, 1.8 }; pb_track_set_ranges(d.e, id, &cut, 1, nullptr, 0); y = d.out(id, c)[0]; check("Silencio: el corte manual es cero absoluto", top(y, 73000, 86000) == 0 && top(y, 90000, 110000) > 0);
      auto n = sine(500, 0.5, 3); const double t = std::pow(10, -36 / 20.0); for (size_t i = 48000; i < 96000; ++i) n[i] = (float) (n[i] / 0.5 * t * ((i / 4800) % 2 ? 1.2 : 0.8)); // oscila sobre el umbral
      auto k = chain(PB_SILENCE); k.auto_silence = 1; const auto z = d.out(d.add({ n }), k)[0]; check("Silencio: con histéresis no parpadea", top(z, 53000, 95000) == 0); }
    { bool ok = true; auto c = chain(127); c.gain_db = NAN; c.point_count = 9999; c.low_hz = 1e9; c.color_ratio = -5; c.eq_db[0] = INFINITY; c.lookahead_ms = 1e9; for (auto& x : c.point_x) x = NAN;
      for (int m = 0; m < 4; ++m) { c.model = m; c.fet_input_db = c.fet_output_db = c.fet_attack = c.fet_release = c.fet_mix = NAN; c.fet_ratio = 99; Desk d; const auto y = d.out(d.add({ noise(0.5, 0.3) }), c); ok &= !y.empty(); if (ok) for (float v : y[0]) ok &= std::isfinite(v); } check("valores absurdos no rompen nada", ok); }
    { bool ok = true; for (double rate : { 44100.0, 96000.0, 192000.0 }) { Desk d; auto x = noise(0.4, 0.5, rate); ok &= d.out(d.add({ x }, (uint32_t) rate), chain(0))[0] == x; } check("44.1, 96 y 192 kHz conservan largo y muestras", ok); }
}

static void playback() {
    { Desk d; auto c = chain(PB_AMPLIFY | PB_DYNAMICS | PB_EQUALIZER); c.model = PB_MODEL_COLOR; c.eq_db[2] = 4; const int id = d.add({ noise(0.3, 2) }); auto y = d.out(id, c)[0];
      pb_play(d.e); auto h = d.hear(y.size(), 48000, 333); check("lo que suena es igual a lo que exporta", differ(h, y, 200, y.size() - 400) < -110, differ(h, y, 200, y.size() - 400));
      check("al final se detiene solo", !pb_is_playing(d.e)); }
    { Desk d; d.add({ sine(1000, 0.5, 3, 44100) }, 44100); pb_play(d.e); auto h = d.hear(96000); const auto ideal = sine(1000, 0.5, 2.1); const double e = differ(h, ideal, 40000, 60000);
      check("44.1 kHz suena igual en 48 kHz, con menos de 1 muestra de corrimiento", e < -24, e); // 1 muestra a 1 kHz serían -24 dB
      Desk k; std::vector<float> click(88200); click[44100] = 1; k.add({ click }, 44100); pb_play(k.e); h = k.hear(96000); const auto at = std::max_element(h.begin(), h.end()) - h.begin(); check("44.1 kHz: un clic en 1 s suena en 1 s", std::abs(at - 48000) <= 1, (double) at); }
    { Desk d; auto x = sine(200, 0.5, 4); const int id = d.add({ x }); pb_play(d.e); d.hear(4800); pb_seek(d.e, 2); check("la posición salta en el acto", pb_position(d.e) == 2);
      auto h = d.hear(4800); double jump = 0; for (size_t i = 1; i < h.size(); ++i) jump = std::max(jump, (double) std::abs(h[i] - h[i - 1])); const double normal = 0.5 * 2 * M_PI * 200 / 48000;
      check("saltar no hace clic", jump < normal * 2, jump / normal);
      pb_pause(d.e); d.hear(960); const double p = pb_position(d.e); check("en pausa hay silencio y no avanza", top(d.hear(4800), 0, 4800) == 0 && pb_position(d.e) == p, p);
      pb_play(d.e); pb_track_set_audible(d.e, id, 0); d.hear(4800); check("mute calla", top(d.hear(4800), 0, 4800) == 0); pb_track_set_audible(d.e, id, 1); d.hear(4800);
      const double t = pb_position(d.e); h = d.hear(4800); check("al volver de mute sigue en su lugar", differ(h, std::vector<float>(x.begin() + (long) std::lround(t * 48000), x.begin() + (long) std::lround(t * 48000) + 4800), 0, 4800) < -100);
      auto c = chain(PB_AMPLIFY); c.gain_db = -20; pb_track_set_chain(d.e, id, &c); d.hear(9600); const double wet = top(d.hear(4800), 0, 4800); pb_meter m; pb_track_read_meter(d.e, id, &m); pb_set_listen_processed(d.e, 0); d.hear(4800); const double raw = top(d.hear(4800), 0, 4800);
      check("Original o procesado", std::abs(wet - 0.05) < 0.001 && std::abs(raw - 0.5) < 0.001, wet);
      pb_track_read_meter(d.e, id, &m); check("medidor del canal", std::abs(m.peak - 0.05) < 0.02, m.peak); }
    { Desk d; std::vector<float> up(300), down(300), red(300); auto x = sine(500, 0.5, 2); const int id = d.add({ x }); auto c = chain(PB_AMPLIFY); c.gain_db = -6; pb_track_set_chain(d.e, id, &c);
      const int n = pb_track_render_peaks(d.e, id, 100, up.data(), down.data(), red.data(), 300); check("onda procesada para dibujar", n == 200 && std::abs(up[100] - 0.2506) < 0.002 && std::abs(down[100] - 0.2506) < 0.002, n); }
}

/// 40 canales iguales: ceban de a 8 por slice y suenan alineados (la suma es 40 veces uno).
static void many() {
    const auto x = sine(437, 0.5, 2); const size_t n = 9600, wait = 5 * 480; // 5 slices cebando de a 8
    auto worst = [](const std::vector<float>& a, const std::vector<float>& b, size_t at, size_t from, size_t to) { double m = 0; for (size_t i = from; i < to; ++i) m = std::max(m, std::abs((double) a[i + at] - 40.0 * b[i])); return m; };
    Desk one, all; one.add({ x }); std::vector<int> ids; for (int i = 0; i < 40; ++i) ids.push_back(all.add({ x }));
    for (auto* d : { &one, &all }) { pb_set_monitor_gain(d->e, -40); pb_play(d->e); }
    auto a = one.hear(n), b = all.hear(n + wait);
    check("40 canales: 5 slices en silencio sin avanzar", top(b, 0, wait) == 0 && std::abs(pb_position(all.e) - pb_position(one.e)) < 1e-9);
    check("40 canales arrancan juntos y alineados", worst(b, a, wait, 0, n) < 1e-5, worst(b, a, wait, 0, n));
    pb_seek(all.e, 1); pb_seek(one.e, 1); all.hear(960); one.hear(960); // fundido de salida, y empieza a cebar
    pb_seek(all.e, 0.5); pb_seek(one.e, 0.5); one.hear(480); a = one.hear(n); b = all.hear(n + wait); // `one` sonaba: antes gasta su fundido de salida
    check("saltar mientras ceba", worst(b, a, wait, 0, n) < 1e-5, worst(b, a, wait, 0, n));
    pb_seek(all.e, 1); all.hear(960); pb_pause(all.e); check("pausar mientras ceba", top(all.hear(4800), 0, 4800) == 0 && pb_position(all.e) == 1);
    pb_seek(all.e, 0); pb_seek(one.e, 0); pb_play(all.e); all.hear(wait + 480); one.hear(960);
    for (int id : ids) pb_track_set_audible(all.e, id, 0);
    all.hear(4800); one.hear(4800); for (int id : ids) pb_track_set_audible(all.e, id, 1); all.hear(4800); one.hear(4800);
    const double lag = pb_position(all.e) - pb_position(one.e); a = one.hear(n); b = all.hear(n);
    check("volver de mute de a 8 queda alineado", std::abs(lag) < 1e-9 && worst(b, a, 0, 0, n) < 1e-5, worst(b, a, 0, 0, n));
}

/// Original se oye tal como está en el archivo aunque el canal tenga arreglos.
static void untouched() {
    Desk d; auto x = sine(300, 0.3, 2); for (size_t i = 4000; i < x.size(); i += 9000) x[i] += 0.6f; // clics
    const int id = d.add({ x }); auto c = chain(0); pb_track_set_chain(d.e, id, &c); pb_repair r; pb_repair_none(&r); r.declick = 100; pb_repair_result got {};
    const bool ok = pb_track_repair(d.e, id, &r, &got, nullptr, nullptr); pb_play(d.e); auto fixed = d.hear(48000);
    pb_set_listen_processed(d.e, 0); pb_seek(d.e, 0); d.hear(4800); pb_seek(d.e, 0); d.hear(480); auto raw = d.hear(48000);
    check("con arreglos, Original suena igual al archivo", ok && got.clicks > 0 && differ(fixed, x, 200, 48000) > -20 && differ(raw, x, 200, 48000) < -100, differ(raw, x, 200, 48000));
}

static void files() {
    Desk d; auto x = sine(440, 0.5, 1); const int id = d.add({ x }, 48000, "ñandú voz.wav"); check("abre rutas con ñ y espacios", id > 0);
    const auto original = (dir / "ñandú voz.wav").string(); const auto size = fs::file_size(original);
    check("no pisa el original", !pb_track_export(d.e, id, original.c_str(), 24, nullptr, nullptr, nullptr) && fs::file_size(original) == size);
    fs::create_symlink(original, dir / "atajo.wav"); check("tampoco por un enlace", !pb_track_export(d.e, id, (dir / "atajo.wav").string().c_str(), 24, nullptr, nullptr, nullptr) && fs::file_size(original) == size);
    const auto p = (dir / "cancelado.wav").string(); const auto before = std::distance(fs::directory_iterator(dir), {});
    check("cancelar no deja archivos", !pb_track_export(d.e, id, p.c_str(), 24, nullptr, [](double v, void*) -> int32_t { return v < 0.3; }, nullptr) && std::distance(fs::directory_iterator(dir), {}) == before);
    float peak = 0; auto c = chain(PB_AMPLIFY); c.gain_db = 12; d.out(id, c, &peak); check("avisa el pico al exportar", std::abs(peak - 1.99) < 0.01, peak);
    for (int bits : { 16, 24 }) check("exporta " + std::to_string(bits) + " bits", pb_track_export(d.e, id, p.c_str(), bits, nullptr, nullptr, nullptr) && fs::file_size(p) >= 48000u * (unsigned) bits / 8);
    { std::ofstream(dir / "roto.wav") << "esto no es audio"; } check("rechaza lo que no es audio", pb_track_add(d.e, (dir / "roto.wav").string().c_str()) == -1 && *pb_last_error());
    check("rechaza lo que no existe y NULL", pb_track_add(d.e, "/no/existe.wav") == -1 && pb_track_add(d.e, nullptr) == -1);
    check("canal inexistente", !pb_track_remove(d.e, 999));
}

// MARK: Curva, ocupado, alinear y respiraciones

static void curves() {
    for (int m = 0; m < 10; ++m) {
        auto c = chain(PB_DYNAMICS); c.model = m < 2 ? PB_MODEL_CURVE : m < 4 ? PB_MODEL_OPTICAL : m < 6 ? PB_MODEL_COLOR : m < 8 ? PB_MODEL_FET : m == 8 ? PB_MODEL_OPTICAL : PB_MODEL_FET;
        c.optical_limit = m == 8; c.fet_ratio = m == 7 ? PB_FET_SMASH : PB_FET_4; c.fet_input_db = m == 7 ? 6 : 0; c.fet_output_db = 0; c.fet_mix = m == 9 ? 50 : 100;
        c.point_count = 3; c.point_x[1] = c.point_y[1] = -30; c.point_x[2] = 0; c.point_y[2] = -15; c.in_gain_db = m == 1 ? 6 : 0;
        c.out_gain_db = c.optical_gain_db = c.color_gain_db = 0; c.color_saturation = 0; c.color_mix = m == 5 ? 50 : 100; c.color_threshold_db = -30; c.optical_reduction = m == 3 || m == 8 ? 85 : 40;
        double worst = 0;
        for (double in : { -36.0, -24.0, -12.0, -6.0 }) { double out = 0; pb_dynamics_curve(&c, &in, &out, 1); worst = std::max(worst, std::abs(change(1000, std::pow(10, in / 20), c) - c.fet_input_db * (c.model == PB_MODEL_FET) * (c.fet_mix / 100) - (out - in))); }
        check("curva del gráfico = lo exportado, caso " + std::to_string(m), worst < 1, worst);
        double in = -6, on = 0, off = 0; pb_dynamics_curve(&c, &in, &on, 1); c.on = 0; pb_dynamics_curve(&c, &in, &off, 1); if (m == 0) check("curva sin PB_DYNAMICS igual", on == off && on < in - 1);
    }
}

static bool idle(Desk& d, int id) { for (int i = 0; i < 2000 && pb_track_is_busy(d.e, id); ++i) std::this_thread::sleep_for(std::chrono::milliseconds(5)); return !pb_track_is_busy(d.e, id); }
static void busy() {
    Desk d; const int id = d.add({ noise(0.3, 30) }); auto c = chain(PB_DYNAMICS); pb_track_set_chain(d.e, id, &c); check("sin Igualar niveles no está ocupado", pb_track_is_busy(d.e, id) == 0);
    c.on |= PB_LEVELS; pb_track_set_chain(d.e, id, &c); const int first = pb_track_is_busy(d.e, id); c.level_db = -20; pb_track_set_chain(d.e, id, &c);
    check("ocupado hasta que termina el último cálculo", first == 1 && pb_track_is_busy(d.e, id) == 1 && idle(d, id));
}

/// Voz sintética: sílabas de distinto tono y duración, cada una en `onsets`.
static std::vector<float> syllables(const std::vector<double>& onsets, const std::vector<double>& lengths, const std::vector<double>& tones, double seconds, double rate = 48000) {
    std::vector<float> v((size_t) (seconds * rate), 0.0f);
    for (size_t s = 0; s < onsets.size(); ++s) {
        const auto a = (size_t) (onsets[s] * rate), n = (size_t) (lengths[s] * rate);
        for (size_t i = 0; i < n && a + i < v.size(); ++i) {
            const double t = (double) i / rate, env = std::min({ 1.0, t / 0.015, (lengths[s] - t) / 0.05 });
            double y = 0; for (int h = 1; h <= 6; ++h) y += std::sin(2 * M_PI * tones[s] * h * t) / h;
            v[a + i] = (float) (0.2 * env * y);
        }
    }
    return v;
}
/// Primer momento, cerca de `near`, en que la envolvente pasa el umbral después de un hueco.
static double onset(const std::vector<float>& v, double near, double rate = 48000) {
    const size_t step = (size_t) (rate / 1000); int quiet = 0;
    for (size_t i = (size_t) (std::max(0.0, near - 0.2) * rate); i + step < v.size() && (double) i / rate < near + 0.25; i += step) {
        if (top(v, i, i + step) < 0.03) ++quiet; else { if (quiet >= 30) return (double) i / rate; quiet = 0; }
    }
    return near + 0.25;
}
static double pitch(const std::vector<float>& v, double from, double seconds, double rate = 48000) {
    const auto a = (size_t) (from * rate), n = (size_t) (seconds * rate); double best = 0, hz = 0;
    for (size_t lag = 80; lag < 600; ++lag) { double xy = 0, xx = 1e-9, yy = 1e-9; for (size_t i = a; i < a + n; ++i) { xy += (double) v[i] * v[i + lag]; xx += (double) v[i] * v[i]; yy += (double) v[i + lag] * v[i + lag]; }
        const double r = xy / std::sqrt(xx * yy); if (r > best + 0.01) { best = r; hz = rate / (double) lag; } }
    return hz;
}
static int32_t repair(pb_engine* e, int id, pb_repair r, pb_repair_result* out = nullptr, pb_progress f = nullptr) { return pb_track_repair(e, id, &r, out, f, nullptr); }
static int32_t aligned(pb_engine* e, int id, int guide, double amount, pb_progress f = nullptr) {
    pb_repair r; pb_repair_none(&r); r.guide_id = guide; r.align_amount = amount; return repair(e, id, r, nullptr, f);
}
static void align() {
    const int count = 24; std::vector<double> at, len, tone, moved; uint32_t seed = 3;
    auto random = [&](double lo, double hi) { seed = seed * 1664525 + 1013904223; return lo + (hi - lo) * (seed / 4294967296.0); };
    double t = 0.6;
    for (int i = 0; i < count; ++i) { at.push_back(t); len.push_back(random(0.18, 0.5)); tone.push_back(random(130, 420)); t += len.back() + random(0.26, 0.6); }
    for (int i = 0; i < count; ++i) moved.push_back(at[(size_t) i] + random(-0.12, 0.12));
    const double seconds = t + 0.5;
    const auto guide = syllables(at, len, tone, seconds), dub = syllables(moved, len, tone, seconds);
    Desk d; const int g = d.add({ guide }, 48000, "guia.wav"), id = d.add({ dub, dub }, 48000, "doble.wav");
    auto error = [&](const std::vector<float>& v) { double s = 0; for (int i = 0; i < count; ++i) s += std::abs(onset(v, at[(size_t) i]) - at[(size_t) i]); return 1000 * s / count; };
    const double before = error(dub);
    check("alinea", aligned(d.e, id, g, 100) == 1);
    auto full = d.out(id, chain(0)); const double after = error(full[0]);
    printf("      error de inicios: %.1f ms antes, %.1f ms después\n", before, after);
    check("el error de inicios baja al menos 70 %", after < 0.3 * before, 1 - after / before);
    check("mismo largo y estéreo igual", full[0].size() == dub.size() && full[0] == full[1]);
    double worst = 0; for (int i = 0; i < count; i += 3) worst = std::max(worst, std::abs(pitch(full[0], at[(size_t) i] + 0.04, 0.08) / tone[(size_t) i] - 1));
    check("el tono se conserva", worst < 0.02, worst);
    check("amount 50", aligned(d.e, id, g, 50) == 1); const double half = error(d.out(id, chain(0))[0]);
    check("amount 50 corrige más o menos la mitad", half > 0.3 * before && half < 0.7 * before, half / before);
    const auto kept = d.out(id, chain(0));
    check("cancelar no cambia nada", !aligned(d.e, id, g, 100, [](double, void*) -> int32_t { return 0; }) && d.out(id, chain(0)) == kept);
    check("amount 0 devuelve el original exacto", aligned(d.e, id, g, 0) && d.out(id, chain(0))[0] == dub);
    check("guía = canal es un error", !aligned(d.e, id, id, 100) && *pb_last_error());
    check("muy corto es un error", !aligned(d.e, d.add({ sine(200, 0.3, 0.1) }, 48000, "corto.wav"), g, 100) && *pb_last_error());
    const int other = d.add({ syllables(at, len, tone, seconds, 44100) }, 44100, "guia44.wav");
    check("guía a 44.1 kHz", aligned(d.e, id, other, 100) && error(d.out(id, chain(0))[0]) < 0.3 * before);
    // Sonando, se oye la versión alineada.
    for (int i = 1; i < 10; ++i) if (i != id) pb_track_set_audible(d.e, i, 0);
    const auto now = d.out(id, chain(0))[0]; pb_play(d.e); const auto heard = d.hear(96000);
    check("lo que suena es la versión alineada", differ(heard, now, 200, 90000) < -100, differ(heard, now, 200, 90000));
}

static void edits() {
    const double rate = 48000;
    Desk d; auto x = sine(500, 0.5, 4); const int id = d.add({ x });
    auto set = [&](std::vector<pb_edit> e) { pb_track_set_edits(d.e, id, e.data(), (int) e.size()); return d.out(id, chain(PB_SILENCE))[0]; };
    auto gain = [&](const std::vector<float>& y, double at) { const auto a = (size_t) (at * rate); return rms(y, a, a + 96) / rms(x, a, a + 96); };
    auto y = set({ { 1, 2, 100, 200, -100 } });
    check("edición muda: cero absoluto y afuera intacto", top(y, 53000, 86000) == 0 && differ(y, x, 0, 48000) < -170 && differ(y, x, 96000, x.size()) < -170);
    check("edición: cosenos dentro del tramo", std::abs(gain(y, 1.05 - 0.001) - 0.5) < 0.05 && std::abs(gain(y, 1.9 - 0.001) - 0.5) < 0.05, gain(y, 1.05 - 0.001));
    y = set({ { 1, 2, 10, 10, -20 } }); check("edición: profundidad", std::abs(dB(gain(y, 1.5)) + 20) < 0.05, dB(gain(y, 1.5)));
    y = set({ { 1, 3, 10, 10, -12 }, { 1.5, 2, 100, 100, -100 } });
    check("contenidas: manda la más baja", std::abs(dB(gain(y, 1.2)) + 12) < 0.05 && top(y, 80000, 90000) == 0 && std::abs(dB(gain(y, 2.5)) + 12) < 0.05);
    check("contenidas: el fundido de adentro no sube sobre la de afuera", gain(y, 1.501) < 0.2512 && gain(y, 1.997) < 0.2512, gain(y, 1.501));
    double step = 0; y = set({ { 1, 2, 20, 20, -100 }, { 2, 2.5, 20, 20, -30 }, { 2.4, 3, 30, 30, -100 }, { 2.45, 2.47, 5, 5, -6 } });
    for (size_t i = 1; i < y.size(); ++i) step = std::max(step, (double) std::abs(y[i] - y[i - 1]));
    check("pegadas y superpuestas: sin saltos", step < 0.04, step);
    y = set({ { 1, 1.1, 300, 100, -100 } }); // no caben: 75 y 25 ms
    check("fundidos que no caben, en proporción", std::abs(gain(y, 1.0375 - 0.001) - 0.5) < 0.06 && gain(y, 1.074) < 0.02 && std::abs(gain(y, 1.0875 - 0.001) - 0.5) < 0.1, gain(y, 1.0375 - 0.001));
    y = set({}); check("lista vacía: original", differ(y, x, 0, x.size()) < -170);
    { pb_range cut { 0.5, 1.0 }; pb_track_set_ranges(d.e, id, &cut, 1, nullptr, 0); y = set({ { 2, 2.5, 3, 3, -100 } });
      check("ediciones y rangos juntos", top(y, 26000, 46000) == 0 && top(y, 98000, 118000) == 0 && top(y, 60000, 90000) > 0.4); pb_track_set_ranges(d.e, id, nullptr, 0, nullptr, 0); }
    std::vector<pb_edit> many; for (int i = 0; i < 2000; ++i) many.push_back({ i * 0.0019, i * 0.0019 + 0.0015, 0.2, 0.2, i % 2 ? -100.0 : -18.0 });
    auto t = std::chrono::steady_clock::now(); for (int i = 0; i < 20; ++i) pb_track_set_edits(d.e, id, many.data(), 2000);
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t).count() / 20;
    y = set(many); check("2000 ediciones: aplican", !y.empty() && std::abs(y[40]) < 0.5 && top(y, 190000, x.size()) > 0.4);
    std::vector<pb_edit> same(2000, { 1, 2, 10, 10, -100 }); y = set(same); check("2000 iguales", top(y, 49000, 95000) == 0);
    printf("      armar 2000 ediciones: %.2f ms\n", ms);
    const pb_edit odd[] = { { NAN, 2, 1, 1, 0 }, { 2, 1, 1, 1, -100 }, { -5, 0.01, -3, NAN, NAN }, { 3.9, 1e12, 1e12, 1, -500 } };
    y = set({ odd, odd + 4 }); check("valores absurdos no rompen", !y.empty() && top(y, 1000, 180000) > 0.4 && top(y, 191000, x.size()) < 0.5);
    check("canal inexistente", pb_track_set_edits(d.e, 999, odd, 1) == 0);
    { Desk k; auto z = sine(500, 0.5, 3); for (size_t i = 48000; i < 72000; ++i) z[i] *= 0.004f; const int q = k.add({ z }); pb_range r[10];
      const int n = pb_track_find_silences(k.e, q, -36, 250, r, 10);
      check("buscar pausas", n == 1 && std::abs(r[0].start - 1) < 0.003 && std::abs(r[0].end - 1.5) < 0.003 && pb_track_find_silences(k.e, q, -36, 900, r, 10) == 0 && pb_track_find_silences(k.e, 99, -36, 250, r, 10) == -1, n);
      auto c = chain(PB_SILENCE); c.auto_silence = 1; c.silence_pad_after_ms = 60; c.silence_pad_before_ms = 20; c.silence_fade_out_ms = 80; c.silence_fade_in_ms = 120; const auto a = k.out(q, c)[0];
      const pb_edit same1 { r[0].start + 0.06, r[0].end - 0.02, 80, 120, -100 }; pb_track_set_edits(k.e, q, &same1, 1); const auto b = k.out(q, chain(PB_SILENCE))[0];
      check("una edición suena igual que el automático", differ(a, b, 0, a.size()) < -90, differ(a, b, 0, a.size())); }
}

static void breaths() {
    const double rate = 48000; std::vector<float> v((size_t) (20 * rate), 0.0f);
    uint32_t seed = 11; auto white = [&] { seed = seed * 1664525 + 1013904223; return (double) seed / 2147483648.0 - 1; };
    for (auto& x : v) x = (float) (0.0004 * white());
    auto vowel = [&](double from, double seconds, double hz) { const auto a = (size_t) (from * rate), n = (size_t) (seconds * rate);
        for (size_t i = 0; i < n; ++i) { const double t = (double) i / rate, env = std::min({ 1.0, t / 0.02, (seconds - t) / 0.04 }); double y = 0; for (int h = 1; h <= 10; ++h) y += std::sin(2 * M_PI * hz * h * t) / h; v[a + i] += (float) (0.18 * env * y); } };
    auto hiss = [&](double from, double seconds, double lo, double hi, double amp) { const auto a = (size_t) (from * rate), n = (size_t) (seconds * rate);
        const double cl = 1 - std::exp(-2 * M_PI * hi / rate), ch = 1 - std::exp(-2 * M_PI * lo / rate); double l1 = 0, l2 = 0, s1 = 0, s2 = 0;
        for (size_t i = 0; i < n; ++i) { const double t = (double) i / rate, env = std::min({ 1.0, t / 0.04, (seconds - t) / 0.04 }); l1 += cl * (white() - l1); l2 += cl * (l1 - l2); s1 += ch * (l2 - s1); const double y = l2 - s1; s2 += ch * (y - s2); v[a + i] += (float) (amp * env * (y - s2)); } };
    std::vector<pb_range> real;
    for (int i = 0; i < 6; ++i) {
        const double t = 0.3 + 3.2 * i, length = 0.25 + 0.05 * i; real.push_back({ t, t + length }); hiss(t, length, 500, 3500, 0.06);
        const double start = t + length + 0.12; vowel(start, 0.6, 180 + 30 * i);
        hiss(start + 0.6, 0.11, 6000, 14000, 0.25); vowel(start + 0.71, 0.5, 220 + 20 * i); hiss(start + 1.21, 0.14, 6000, 14000, 0.2); // eses pegadas
    }
    Desk d; const int id = d.add({ v }); std::vector<pb_breath> b(100); const int n = pb_track_find_breaths(d.e, id, b.data(), 100);
    int hit = 0, wrong = 0; double weakest = 1;
    for (int i = 0; i < n; ++i) { bool ok = false; for (auto& r : real) if (std::min(b[i].end, r.end) - std::max(b[i].start, r.start) > 0.6 * (r.end - r.start)) ok = true;
        if (ok) { ++hit; weakest = std::min(weakest, b[i].clarity); } else { ++wrong; printf("      de más: %.2f a %.2f (%.2f)\n", b[i].start, b[i].end, b[i].clarity); } }
    bool sized = true; for (int i = 0; i < n; ++i) sized &= b[i].level_db < -10 && b[i].level_db > -60 && b[i].end - b[i].start >= 0.06 - 1e-9 && b[i].end - b[i].start <= 1.5 + 1e-9;
    check("nivel y duración de cada respiración", sized);
    check("encuentra las 6 respiraciones", hit == 6, hit); check("no marca eses ni vocales", wrong == 0, wrong); check("claridad entre 0 y 1", weakest > 0.5 && weakest <= 1, weakest);
    Desk k; check("sin audio útil no inventa", pb_track_find_breaths(k.e, k.add({ std::vector<float>(48000) }), b.data(), 100) == 0 && pb_track_find_breaths(k.e, 99, b.data(), 100) == -1);
}

// MARK: FET, Limit, clics y filtración

static pb_chain fet(int ratio, double in = 0, double out = 0) { auto c = chain(PB_DYNAMICS); c.model = PB_MODEL_FET; c.fet_ratio = ratio; c.fet_input_db = in; c.fet_output_db = out; return c; }
static void compressors() {
    // Puntos de las curvas medidas: nivel de pico y reducción.
    struct Point { int ratio; double in, gr; };
    const Point points[] = { { PB_FET_4, -25, -7.45 }, { PB_FET_4, -6, -22.77 }, { PB_FET_8, -25, -6.31 }, { PB_FET_8, -12.5, -17.35 }, { PB_FET_12, -23, -7.13 }, { PB_FET_12, -11.5, -17.72 }, { PB_FET_20, -22, -6.73 }, { PB_FET_20, -11, -17.27 }, { PB_FET_SMASH, -21, -8.91 }, { PB_FET_SMASH, -7.5, -21.69 } };
    double worst = 0, graph = 0;
    for (auto& p : points) { const auto c = fet(p.ratio); worst = std::max(worst, std::abs(change(1000, std::pow(10, p.in / 20), c) - p.gr)); double out = 0; pb_dynamics_curve(&c, &p.in, &out, 1); graph = std::max(graph, std::abs(out - p.in - p.gr)); }
    check("FET: cada ratio sigue su curva medida (±1 dB)", worst < 1, worst); check("FET: el gráfico es la curva medida", graph < 0.05, graph);
    double slope[4]; bool order = true;
    for (int r = 0; r < 4; ++r) { slope[r] = (change(1000, std::pow(10, -3 / 20.0), fet(r)) + 12 - change(1000, std::pow(10, -15 / 20.0), fet(r))) / 12; if (r) order &= slope[r] < slope[r - 1]; }
    check("FET: a más ratio, menos sube la salida", order, slope[3]);
    { Desk d; auto x = sine(1000, 0.005, 1); auto n = noise(0.005, 1); for (size_t i = 0; i < x.size(); ++i) x[i] += n[i]; const auto y = d.out(d.add({ x }), fet(PB_FET_4))[0];
      const double e = differ(y, x, 100, x.size() - 100) - dB(top(x, 0, x.size())); check("FET: bajo el umbral sale igual, sin ganancia escondida", e < -55, e); }
    for (double amp : { 0.005, 0.5 }) { const auto c = fet(PB_FET_4); const double hi = change(15000, amp, c) - change(1000, amp, c); check("FET: los agudos no se apagan", std::abs(hi) < 0.5, hi); }
    { const double base = change(1000, 0.1, fet(PB_FET_4)), pushed = change(1000, 0.1, fet(PB_FET_4, 12)), made = change(1000, 0.1, fet(PB_FET_4, 0, 18));
      check("FET: la entrada empuja contra el umbral", pushed - 12 < base - 6, pushed); check("FET: la salida suma justo lo que dice", std::abs(made - base - 18) < 0.05, made - base);
      const double over = change(1000, 1, fet(PB_FET_4, 20)) - 20, at = change(1000, 1, fet(PB_FET_4)); check("FET: sobre 0 dB sigue comprimiendo", over < at - 12, over - at); }
    { Desk d; auto x = sine(1000, 0.003, 1); auto loud = sine(1000, 0.7, 1); std::copy(loud.begin() + 24000, loud.end(), x.begin() + 24000); const int id = d.add({ x });
      auto c = fet(PB_FET_8); c.fet_attack = 0; const double slow = rms(d.out(id, c)[0], 24000, 24096); c.fet_attack = 100; const double fast = rms(d.out(id, c)[0], 24000, 24096);
      check("FET: el ataque rápido frena antes que el lento", fast < 0.7 * slow, fast / slow);
      auto y = sine(1000, 0.7, 2); std::copy(x.begin(), x.begin() + 24000, y.begin() + 48000); const int k = d.add({ y }, 48000, "b.wav");
      c = fet(PB_FET_8); c.fet_release = 0; const double held = rms(d.out(k, c)[0], 55200, 57600); c.fet_release = 100; const double freed = rms(d.out(k, c)[0], 55200, 57600);
      check("FET: la relajación rápida suelta antes", freed > 2 * held, freed / held); }
    { Desk d; Audio a { noise(0.5, 1), sine(9000, 0.5, 1) }; auto c = fet(PB_FET_SMASH, 20, 20); c.fet_mix = 0; const auto y = d.out(d.add(a), c);
      check("FET: mezcla 0 devuelve el original, alineado", y[0] == a[0] && y[1] == a[1], differ(y[0], a[0], 0, a[0].size())); }
    { Desk d; const int id = d.add({ sine(700, 0.4, 2) }); const auto c = fet(PB_FET_12, 6, 12); const auto y = d.out(id, c)[0]; pb_play(d.e); const auto h = d.hear(y.size(), 48000, 333);
      check("FET: lo que suena es igual a lo que exporta", differ(h, y, 200, y.size() - 400) < -100, differ(h, y, 200, y.size() - 400));
      // Cambiar de modelo mientras suena: llega al mismo resultado.
      Desk k; const int j = k.add({ sine(700, 0.4, 3) }); auto o = chain(PB_DYNAMICS); pb_track_set_chain(k.e, j, &o); pb_play(k.e); k.hear(4800);
      o.model = PB_MODEL_OPTICAL; o.optical_reduction = 70; pb_track_set_chain(k.e, j, &o); const auto live = k.hear(91200); const auto file = k.out(j, o)[0];
      const double e = dB(rms(live, 81600, 86400) / rms(file, 86400, 91200)); check("cambiar a óptico sonando llega a lo que exporta", std::abs(e) < 0.2, e); }
    { auto c = chain(PB_DYNAMICS); c.model = PB_MODEL_OPTICAL; c.optical_gain_db = 0; auto l = c; l.optical_limit = 1;
      bool falls = true; double last = 1;
      for (double r : { 0.0, 20.0, 40.0, 60.0, 80.0, 100.0 }) { l.optical_reduction = r; double in = -6, out = 0; pb_dynamics_curve(&l, &in, &out, 1); falls &= r == 0 ? std::abs(out - in) < 0.01 : out - in < last; last = out - in; }
      check("Limit: 0 no comprime y más reducción comprime más", falls, last);
      l.optical_reduction = c.optical_reduction = 0; const double zero = change(1000, 0.5, l); check("Limit en 0 no comprime", std::abs(zero) < 0.4, zero);
      l.optical_reduction = c.optical_reduction = 100; const double a = change(1000, 0.5, c), b = change(1000, 0.5, l); check("Limit usa otra curva que Compress", std::abs(a - b) > 3, b - a);
      double in = -6, out = 0; pb_dynamics_curve(&l, &in, &out, 1); check("Limit: curva medida", std::abs(out - in + 13.3) < 0.2, out - in); }
}

/// Voz sintética con eses, en `onsets`.
static std::vector<float> singing(const std::vector<double>& onsets, double tone, double seconds, uint32_t seed) {
    std::vector<double> len(onsets.size(), 0.7), tones; for (size_t i = 0; i < onsets.size(); ++i) tones.push_back(tone * (1 + 0.12 * (double) (i % 4)));
    auto v = syllables(onsets, len, tones, seconds);
    for (size_t s = 0; s < onsets.size(); ++s) { float last = 0; const auto a = (size_t) ((onsets[s] + 0.7) * 48000);
        for (size_t i = 0; i < 5760 && a + i < v.size(); ++i) { seed = seed * 1664525 + 1013904223; const float w = (float) (seed / 2147483648.0 - 1); const double env = std::min({ 1.0, (double) i / 480, (double) (5760 - i) / 960 }); v[a + i] += (float) (0.06 * env) * (w - last); last = w; } }
    return v;
}
static void cleaning() {
    const double seconds = 16;
    const auto voice = singing({ 0.5, 2.5, 4.5, 8.5, 10.5, 12.5, 14.5 }, 190, seconds, 5);
    pb_repair none; pb_repair_none(&none);
    { Desk d; auto x = voice; const auto floor = noise(0.0002, seconds); for (size_t i = 0; i < x.size(); ++i) x[i] += floor[i];
      const auto clean = x; std::vector<size_t> at;
      const std::vector<double> onsets { 0.5, 2.5, 4.5, 8.5, 10.5, 12.5, 14.5 };
      for (int i = 0; at.size() < 30; ++i) { double t = 0.27 + 0.47 * i; for (double o : onsets) if (t > o + 0.68 && t < o + 0.84) t += 0.2; // dentro de una ese quedan tapados
          const auto p = (size_t) (t * 48000); at.push_back(p); x[p] += i % 2 ? 0.4f : -0.4f; x[p + 1] += i % 3 ? -0.2f : 0.0f; }
      auto r = none; r.declick = 50; pb_repair_result got {}; const int id = d.add({ x });
      check("clics: repara", repair(d.e, id, r, &got) == 1); const auto y = d.out(id, chain(0))[0];
      int gone = 0; for (auto p : at) { const double e = differ(y, clean, p - 4, p + 6); if (e < -26) ++gone; else printf("      queda %.3f s: %.1f dB (voz %.3f)\n", p / 48000.0, e, clean[p]); }
      check("clics: se van los 30", gone == 30, gone); check("clics: los cuenta", got.clicks >= 30 && got.clicks <= 33, got.clicks);
      const int k = d.add({ clean }, 48000, "limpia.wav"); r.declick = 100; repair(d.e, k, r, &got); const auto z = d.out(k, chain(0))[0];
      size_t touched = 0; for (size_t i = 0; i < z.size(); ++i) touched += z[i] != clean[i];
      check("clics: sin clics casi no toca, ni las eses", touched <= 20 && differ(z, clean, 0, z.size()) < -40, (double) touched); }
    // La referencia es otro cantante; se cuela atenuada y con retardo.
    const auto other = singing({ 1.4, 3.4, 5.6, 7.0, 9.5, 11.6, 13.4 }, 265, seconds, 9);
    for (double ms : { 0.0, 5.0, 30.0 }) {
        Desk d; auto x = voice; const auto floor = noise(0.0001, seconds); const auto late = (size_t) (ms * 48);
        for (size_t i = 0; i < x.size(); ++i) x[i] += floor[i] + (i >= late ? 0.2f * other[i - late] : 0.0f);
        const int ref = d.add({ other }, 48000, "otra.wav"), id = d.add({ x, x }, 48000, "micro.wav");
        auto r = none; r.bleed_id = ref; r.bleed_amount = 100; pb_repair_result got {};
        check("filtración " + std::to_string((int) ms) + " ms: arregla", repair(d.e, id, r, &got) == 1);
        const auto y = d.out(id, chain(0));
        double before = 0, after = 0, was = 0, is = 0;
        for (size_t i = 0; i < x.size(); i += 480) {
            bool singing_ = top(voice, i, std::min(x.size(), i + 480)) > 0.001; double v = 0; for (size_t j = i; j < i + 480 && j < x.size(); ++j) v += (double) voice[j] * voice[j];
            for (size_t j = i; j < i + 480 && j < x.size(); ++j) {
                if (singing_) { was += v > 0 ? (double) voice[j] * voice[j] : 0; is += (double) y[0][j] * y[0][j]; }
                else if (top(other, i > 1440 ? i - 1440 : 0, i + 480) > 0.02) { before += (double) x[j] * x[j]; after += (double) y[0][j] * y[0][j]; }
            }
        }
        const double down = 10 * std::log10(before / after), kept = 10 * std::log10(is / was);
        check("filtración: en las pausas baja al menos 10 dB", down >= 10, down); check("filtración: la voz cambia menos de 0.5 dB", std::abs(kept) < 0.5, kept);
        check("filtración: informa los dB y deja el estéreo igual", got.bleed_removed_db > 8 && y[0] == y[1], got.bleed_removed_db);
    }
    { Desk d; const int ref = d.add({ other }, 48000, "otra.wav"), id = d.add({ voice }, 48000, "micro.wav"), hiss = d.add({ noise(0.3, seconds) }, 48000, "ruido.wav");
      auto r = none; r.bleed_amount = 100;
      for (int with : { ref, hiss }) { r.bleed_id = with; pb_repair_result got {}; repair(d.e, id, r, &got); const auto y = d.out(id, chain(0))[0];
          check("filtración: una referencia ajena no altera", differ(y, voice, 0, y.size()) < -50 && got.bleed_removed_db < 0.5, differ(y, voice, 0, y.size())); } }
    { Desk d; auto x = voice; for (size_t i = 240; i < x.size(); ++i) x[i] += 0.2f * other[i - 240]; x[100000] += 0.5f;
      const int ref = d.add({ other }, 44100 + 3900, "otra.wav"), id = d.add({ x }, 48000, "micro.wav");
      auto r = none; r.declick = 50; r.bleed_id = ref; r.bleed_amount = 80; r.guide_id = ref; r.align_amount = 50; pb_repair_result got {};
      check("los tres arreglos juntos", repair(d.e, id, r, &got) == 1 && got.clicks >= 1 && got.bleed_removed_db > 5, got.bleed_removed_db);
      const auto kept = d.out(id, chain(0)); check("mismo largo", kept[0].size() == x.size());
      check("cancelar el arreglo deja el anterior", !repair(d.e, id, r, nullptr, [](double v, void*) -> int32_t { return v < 0.4; }) && d.out(id, chain(0)) == kept);
      pb_track_set_audible(d.e, ref, 0); pb_play(d.e); const auto h = d.hear(96000); check("arreglado: lo que suena es lo que exporta", differ(h, kept[0], 200, 90000) < -100, differ(h, kept[0], 200, 90000));
      check("nada devuelve el original exacto", repair(d.e, id, none, &got) == 1 && d.out(id, chain(0))[0] == x && got.clicks == 0 && got.bleed_removed_db == 0);
      auto bad_ = none; bad_.bleed_id = id; bad_.bleed_amount = 50; check("filtración desde el mismo canal es un error", !repair(d.e, id, bad_) && *pb_last_error());
      bad_ = none; bad_.guide_id = id; check("guía = canal es un error también sin cantidad", !repair(d.e, id, bad_));
      bad_ = none; bad_.bleed_id = 999; bad_.bleed_amount = 50; check("referencia que no existe es un error", !repair(d.e, id, bad_) && d.out(id, chain(0))[0] == x); }
}

/// Ruido grave y agudo con golpes, clics y filtración: algo que quitar para cada herramienta.
static void removing() {
    const auto voice = singing({ 0.5, 2.5, 4.5, 6.5 }, 190, 8, 5);
    auto x = voice; const auto thump = sine(45, 0.8, 0.12);
    for (double at : { 1.6, 3.6, 5.6 }) for (size_t i = 0; i < thump.size(); ++i) x[(size_t) (at * 48000) + i] += thump[i];
    for (uint32_t tool : { (uint32_t) PB_ESS, (uint32_t) PB_POPS }) {
        const std::string name = tool == PB_ESS ? "Eses" : "Golpes de P";
        for (double rate : { 48000.0, 44100.0 }) {
            Desk d; const auto in = rate == 48000 ? x : noise(0.3, 4, rate); const int id = d.add({ in }, (uint32_t) rate);
            auto on = chain(tool); on.ess = on.pops = 80; const auto with = d.out(id, on)[0], without = d.out(id, chain(0))[0];
            pb_track_set_chain(d.e, id, &on); check(name + ": escuchar lo quitado", pb_set_listen_removed(d.e, tool) == 1);
            pb_play(d.e); const auto taken = d.hear(96000);
            if (rate != 48000) continue;
            std::vector<float> sum(taken.size()); for (size_t i = 0; i < sum.size(); ++i) sum[i] = with[i] + taken[i];
            const double e = differ(sum, without, 200, 90000);
            check(name + ": lo que queda + lo quitado = sin la herramienta", e < -90, e);
            check(name + ": quita algo", dB(top(taken, 200, 90000)) > -40, dB(top(taken, 200, 90000)));
            check(name + ": escuchar lo quitado no cambia lo exportado", d.out(id, on)[0] == with);
            std::vector<float> up(800), down(800), db(800);
            const int n = pb_track_render_removed(d.e, id, tool, 100, up.data(), down.data(), 800);
            double worst = 0; for (int k = 0; k < n; ++k) { double m = 0; for (size_t i = (size_t) k * 480; i < (size_t) (k + 1) * 480 && i < in.size(); ++i) m = std::max(m, (double) in[i] - with[i]); worst = std::max(worst, std::abs(m - up[(size_t) k])); }
            check(name + ": lo quitado dibujado es entrada menos salida", n == 800 && worst < 1e-5, worst);
            const int m = pb_track_render_removed(d.e, id, tool | 0x80000000u, 100, db.data(), down.data(), 800);
            check(name + ": informa cuántos dB baja", m == 800 && top(db, 0, 800) > 3 && top(db, 0, 800) < 20, top(db, 0, 800));
            auto off = chain(0); pb_track_set_chain(d.e, id, &off); d.restart(); d.hear(4800);
            check(name + " apagada: silencio", top(d.hear(48000), 2000, 48000) == 0 && pb_track_render_removed(d.e, id, tool, 100, up.data(), down.data(), 800) == 800 && top(up, 0, 800) == 0);
        }
    }
    { Desk d; const int id = d.add({ x }); auto c = chain(PB_ESS); c.ess = 100; pb_track_set_chain(d.e, id, &c); pb_play(d.e); d.hear(24000);
      double jump = 0; float last = 0; bool first = true;
      for (uint32_t t : { (uint32_t) PB_ESS, 0u, (uint32_t) PB_POPS, 0u }) { pb_set_listen_removed(d.e, t); for (float v : d.hear(4800)) { if (!first) jump = std::max(jump, (double) std::abs(v - last)); last = v; first = false; } }
      check("entrar y salir de lo quitado no hace clic", jump < 0.12, jump); }
    { Desk d; const auto other = singing({ 1.4, 3.4, 5.6 }, 265, 8, 9); auto mic = voice; for (size_t i = 240; i < mic.size(); ++i) mic[i] += 0.2f * other[i - 240]; mic[100000] += 0.5f;
      const int ref = d.add({ other }, 48000, "otra.wav"), id = d.add({ mic }, 48000, "micro.wav"); pb_track_set_audible(d.e, ref, 0);
      pb_repair r; pb_repair_none(&r); r.declick = 50; repair(d.e, id, r); const auto clean = d.out(id, chain(0))[0];
      r.bleed_id = ref; r.bleed_amount = 100; repair(d.e, id, r); const auto both = d.out(id, chain(0))[0];
      for (auto [tool, a, b] : { std::tuple<uint32_t, const std::vector<float>*, const std::vector<float>*> { PB_DECLICK, &mic, &clean }, { PB_BLEED, &clean, &both } }) {
          std::vector<float> want(a->size()); for (size_t i = 0; i < want.size(); ++i) want[i] = (*a)[i] - (*b)[i];
          pb_set_listen_removed(d.e, tool); d.restart(); const auto h = d.hear(144000); const double e = differ(h, want, 200, 140000);
          check(tool == PB_DECLICK ? "clics: lo quitado es original menos sin clics" : "filtración: lo quitado es antes menos después", e < -100 && dB(top(want, 0, 140000)) > -40, e); }
      r.guide_id = ref; r.align_amount = 100; repair(d.e, id, r); d.restart(); const auto h = d.hear(144000);
      std::vector<float> want(clean.size()); for (size_t i = 0; i < want.size(); ++i) want[i] = clean[i] - both[i];
      check("filtración: lo quitado queda en el tiempo original aunque se alinee", differ(h, want, 200, 140000) < -100, differ(h, want, 200, 140000));
      pb_repair none; pb_repair_none(&none); repair(d.e, id, none); d.restart(); check("sin arreglos, lo quitado es silencio", top(d.hear(96000), 2000, 96000) == 0); }
    { Desk d; check("herramienta sin señal quitada es un error", !pb_set_listen_removed(d.e, PB_EQUALIZER) && pb_set_listen_removed(d.e, 0) == 1); }
    { Desk d; const auto in = sine(500, 0.4, 3); const int id = d.add({ in }); auto c = chain(PB_AMPLIFY); c.gain_db = -6;
      const auto plain = d.out(id, c)[0]; std::vector<float> u1(300), d1(300), u2(300), d2(300); pb_track_render_peaks(d.e, id, 100, u1.data(), d1.data(), nullptr, 300);
      check("compensación: se acepta", pb_track_set_listen_trim(d.e, id, -6) == 1 && !pb_track_set_listen_trim(d.e, 999, 0));
      pb_play(d.e); auto h = d.hear(24000); check("compensación: baja lo que se oye", std::abs(dB(rms(h, 4800, 24000) / rms(plain, 4800, 24000)) + 6) < 0.01, dB(rms(h, 4800, 24000) / rms(plain, 4800, 24000)));
      pb_meter m; pb_track_read_meter(d.e, id, &m); check("compensación: el medidor del canal no cambia", std::abs(m.peak - top(plain, 0, 24000)) < 1e-3);
      pb_track_set_listen_trim(d.e, id, 30); const auto ramp = d.hear(4800); check("compensación: tope de +24 dB y sin salto", std::abs(ramp[0]) < 0.2);
      pb_track_set_listen_trim(d.e, id, -6); d.hear(4800);
      pb_set_listen_processed(d.e, 0); d.hear(4800); h = d.hear(9600); check("compensación: no afecta a Original", std::abs(dB(rms(h, 0, 9600) / rms(in, 0, 9600))) < 0.01); pb_set_listen_processed(d.e, 1);
      pb_track_render_peaks(d.e, id, 100, u2.data(), d2.data(), nullptr, 300);
      check("compensación: no cambia lo exportado ni las ondas", d.out(id, c)[0] == plain && u1 == u2 && d1 == d2);
      auto e = chain(PB_ESS); e.ess = 100; const int k = d.add({ x }, 48000, "s.wav"); pb_track_set_audible(d.e, id, 0); pb_track_set_chain(d.e, k, &e); pb_set_listen_removed(d.e, PB_ESS);
      d.restart(); const auto a = d.hear(96000); pb_track_set_listen_trim(d.e, k, -12); d.restart(); const auto b = d.hear(96000);
      check("compensación: no afecta a lo quitado", differ(a, b, 200, 90000) < -100, differ(a, b, 200, 90000)); }
}

/// El detalle de un tramo coincide con lo exportado, sin importar dónde empiece.
static void views() {
    Desk d; auto x = singing({ 0.5, 2.5, 4.5, 6.5, 8.5 }, 150, 12, 5); const auto thump = sine(40, 0.6, 0.08);
    for (size_t i = 0; i < thump.size(); ++i) x[3 * 48000 + i] += thump[i];
    const int id = d.add({ x });
    for (int m = 0; m < 4; ++m) {
        auto c = chain(127 & ~(uint32_t) PB_SILENCE); c.model = m; c.gain_db = 3; c.eq_db[2] = 4; c.pops = c.ess = 80; c.level_ride = 60; c.point_count = 3; c.point_x[1] = c.point_y[1] = -30; c.point_x[2] = 0; c.point_y[2] = -15;
        c.optical_reduction = 70; c.fet_input_db = 6;
        const auto y = d.out(id, c)[0];
        for (int i = 0; i < 2000 && pb_track_is_busy(d.e, id); ++i) std::this_thread::sleep_for(std::chrono::milliseconds(5));
        double worst = -200, slow = 0;
        for (double at : { 0.0, 1.17, 3.0, 7.31, 10.0 }) {
            const int n = 96000; std::vector<float> lo(n), hi(n);
            const auto t = std::chrono::steady_clock::now();
            pb_track_render_view(d.e, id, PB_VIEW_PROCESSED, at, at + 2, lo.data(), hi.data(), nullptr, n);
            slow = std::max(slow, std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t).count());
            const auto from = (size_t) std::llround(at * 48000); double e = 0; for (int i = 0; i < n; ++i) e = std::max(e, (double) std::abs(lo[(size_t) i] - y[from + (size_t) i]));
            worst = std::max(worst, dB(e));
        }
        check("detalle = exportado, modelo " + std::to_string(m), worst < -60, worst);
        printf("      detalle de 2 s, modelo %d: hasta %.1f ms\n", m, slow);
    }
    std::vector<float> lo(100), hi(100), r(100);
    check("detalle: original y columnas de sobra", pb_track_render_view(d.e, id, PB_VIEW_ORIGINAL, 1, 1 + 10.0 / 48000, lo.data(), hi.data(), r.data(), 100) == 100 && lo[0] == x[48000] && hi[99] == x[48009]);
    pb_track_render_view(d.e, id, PB_ESS, 1.1, 1.4, lo.data(), hi.data(), r.data(), 100); check("detalle: lo quitado por las eses", top(hi, 0, 100) > 0.001);
    check("detalle: datos inválidos", pb_track_render_view(d.e, id, PB_EQUALIZER, 0, 1, lo.data(), hi.data(), nullptr, 100) == -1 && pb_track_render_view(d.e, id, 0, 1, 1, lo.data(), hi.data(), nullptr, 100) == -1);
    const int k = d.add({ sine(1000, 1, 2) }, 48000, "tono.wav"); std::vector<float> s(20 * 64);
    check("espectro", pb_track_render_spectrum(d.e, k, PB_VIEW_ORIGINAL, 0.5, 1.5, s.data(), 20, 64) == 20);
    int best = 0; for (int row = 0; row < 64; ++row) if (s[(size_t) row * 20 + 5] > s[(size_t) best * 20 + 5]) best = row;
    const double hz = 40 * std::pow(500.0, (best + 0.5) / 64); check("espectro: un seno de 1 kHz a tope está en su fila y cerca de 0 dB", std::abs(hz - 1000) < 80 && s[(size_t) best * 20 + 5] > -2 && s[5] < -90, hz);
}

/// Suena en un hilo mientras otro mueve todo. Con -fsanitize=thread encuentra carreras.
/// Seis frases de tres notas con armónicos; `late` corre la segunda, `skip` omite la tercera.
static std::vector<float> choir(double late, bool skip) {
    const double scale[] = { 220, 246.9, 261.6, 293.7, 329.6, 349.2, 392 }; std::vector<float> v = noise(0.0002, 21);
    for (int k = 0; k < 6; ++k) for (int j = 0; j < 3; ++j) {
        if (skip && k == 2) continue;
        const int t = k == 5 ? 2 : k; const double at = 1 + k * 3.2 + j * 0.6 + (k == 1 ? late : 0), len = j == 2 ? 0.9 : 0.55, hz = scale[(t * 2 + j * (t % 2 ? 2 : 1)) % 7];
        for (int i = 0; i < (int) (len * 48000); ++i) {
            const double s = i / 48000.0, env = std::min({ 1.0, s / 0.015, (len - s) / 0.05 }); double x = 0; for (int h = 1; h <= 6; ++h) x += std::sin(2 * M_PI * hz * h * s) / h;
            v[(size_t) (at * 48000) + (size_t) i] += (float) (0.22 * env * x);
        }
    }
    return v;
}
static void phrases() {
    Desk d; const auto lead = choir(0, false), weak = choir(0.3, true);
    const int g = d.add({ lead }, 48000, "coro-guia.wav"), id = d.add({ weak, weak }, 48000, "coro-flojo.wav");
    pb_align_options o; pb_align_defaults(&o);
    std::vector<pb_phrase> f(64); std::vector<pb_point> pts(512); int32_t total = 0;
    auto run = [&](double from, double to, pb_progress progress = nullptr) { return pb_track_analyze_phrases(d.e, id, g, &o, from, to, f.data(), 64, pts.data(), 512, &total, progress, nullptr); };
    const int n = run(0, 0);
    check("frases: seis, con una que falta", n == 6 && f[2].state == PB_PHRASE_MISSING);
    check("frases: la tardía vuelve 300 ms", n == 6 && f[1].state == PB_PHRASE_MOVED && std::abs(f[1].dst_start - f[1].src_start + 0.3) < 0.03, f[1].dst_start - f[1].src_start);
    check("frases: analizar no cambia el audio", d.out(id, chain(0))[0] == weak);
    check("frases: cancelar devuelve -1", run(0, 0, [](double, void*) -> int32_t { return 0; }) < 0);
    check("frases: guía = canal es un error", pb_track_analyze_phrases(d.e, id, id, &o, 0, 0, f.data(), 64, pts.data(), 512, &total, nullptr, nullptr) < 0 && *pb_last_error());
    check("frases: sin lugar para devolverlas es un error", pb_track_analyze_phrases(d.e, id, g, &o, 0, 0, f.data(), 1, pts.data(), 512, &total, nullptr, nullptr) < 0);
    const int part = run(4, 7);
    check("frases: solo un tramo", part >= 1 && f[0].src_start >= 3.9 && f[part - 1].src_end <= 7.1, part);
    auto clip = [](double a, double b, double c, double e) { pb_clip k {}; k.src_start = a; k.src_end = b; k.dst_start = c; k.dst_end = e; k.from_id = -1; return k; };
    pb_clip one = clip(4.4, 6.8, 4.1, 6.5);
    // Como hace la app: todas las frases, también las que se quedan donde están.
    auto all = [&](pb_clip moved) { return std::vector<pb_clip> { clip(0.95, 3.2, 0.95, 3.2), moved, clip(10.5, 13.0, 10.5, 13.0), clip(13.7, 16.2, 13.7, 16.2), clip(16.9, 19.4, 16.9, 19.4) }; };
    const auto base = all(one);
    check("clips: se aplica", pb_track_set_clips(d.e, id, base.data(), 5, nullptr, 0) == 1);
    auto y = d.out(id, chain(0));
    check("clips: mismo largo y estéreo igual", y[0].size() == weak.size() && y[0] == y[1]);
    check("clips: fuera del tramo es copia exacta", std::equal(y[0].begin(), y[0].begin() + 48000 * 3, weak.begin()) && std::equal(y[0].begin() + 504000, y[0].end(), weak.begin() + 504000));
    check("clips: adentro se movió", differ(y[0], weak, 4 * 48000, 5 * 48000) > -20 && top(y[0], (size_t) (4.21 * 48000), (size_t) (4.3 * 48000)) > 0.05);
    double jump = 0, usual = 0; for (size_t i = 1; i < y[0].size(); ++i) { jump = std::max(jump, (double) std::abs(y[0][i] - y[0][i - 1])); usual = std::max(usual, (double) std::abs(weak[i] - weak[i - 1])); }
    check("clips: sin saltos en las uniones", jump < usual * 1.25, jump / usual);
    auto two = all(one); two[2] = clip(10.5, 13.0, 10.6, 13.1);
    pb_track_set_clips(d.e, id, two.data(), 5, nullptr, 0); const auto both = d.out(id, chain(0));
    Desk e; e.add({ lead }, 48000, "coro-guia.wav"); const int fresh = e.add({ weak, weak }, 48000, "coro-flojo2.wav"); pb_track_set_clips(e.e, fresh, two.data(), 5, nullptr, 0);
    check("clips: rehacer un tramo da lo mismo que hacer todo", e.out(fresh, chain(0)) == both);
    pb_clip same = clip(4.4, 6.8, 4.4, 6.8);
    check("clips: un mapa sin cambios da el original exacto", pb_track_set_clips(d.e, id, &same, 1, nullptr, 0) == 1 && d.out(id, chain(0))[0] == weak);
    pb_clip fill = clip(10.6, 12.8, 7.4, 9.6); fill.over = 1; fill.from_id = g; fill.fade_in_ms = fill.fade_out_ms = 20;
    check("clips: relleno de otro canal", pb_track_set_clips(d.e, id, &fill, 1, nullptr, 0) == 1 && top(d.out(id, chain(0))[0], 8 * 48000, 9 * 48000) > 0.05);
    pb_clip mute = clip(4.4, 6.8, 4.4, 6.8); mute.mute = 1;
    check("clips: silenciar", pb_track_set_clips(d.e, id, &mute, 1, nullptr, 0) == 1 && top(d.out(id, chain(0))[0], 5 * 48000, 6 * 48000) == 0);
    check("clips: cero devuelve el original", pb_track_set_clips(d.e, id, nullptr, 0, nullptr, 0) == 1 && d.out(id, chain(0))[0] == weak);
    pb_clip wild = clip(-5, 99, 3, 2); pb_track_set_clips(d.e, id, &wild, 1, nullptr, 0);
    check("clips: valores imposibles no rompen", d.out(id, chain(0))[0].size() == weak.size());
    pb_track_set_clips(d.e, id, nullptr, 0, nullptr, 0);
    pb_candidate c[8]; const int m = pb_track_match(d.e, id, g, 7.4, 9.6, 0, c, 8);
    check("relleno: encuentra la repetición", m > 0 && std::abs(c[0].start - 17) < 0.3, m > 0 ? c[0].start : -1);
    // Escuchar de a dos: la guía a la izquierda, el canal a la derecha, sin cambiar lo que se exporta.
    pb_set_listen_pair(d.e, g, id, 0); pb_seek(d.e, 4.21); pb_play(d.e);
    std::vector<float> l(9600), r(9600); pb_render(d.e, l.data(), r.data(), 9600, 48000);
    check("con la guía: ella a la izquierda, el canal (que aún no entró) a la derecha", top(l, 960, 9600) > 0.05 && top(r, 960, 9600) < 0.01);
    pb_set_listen_pair(d.e, -1, -1, 0); pb_pause(d.e);
    check("con la guía no cambia la exportación", d.out(id, chain(0))[0] == weak);
    // Con las eses y los golpes apagados su análisis queda para después: al encenderlos tiene que dar lo mismo.
    auto harsh = choir(0, false); { auto hiss = noise(0.3, 0.15); for (size_t i = 0; i + 1 < hiss.size(); ++i) hiss[i] = 0.2f * (hiss[i + 1] - hiss[i]); for (int k = 0; k < 5; ++k) for (size_t i = 0; i < hiss.size(); ++i) harsh[(size_t) ((1.3 + k * 3.2) * 48000) + i] = hiss[i]; }
    const int later = d.add({ harsh }, 48000, "tarde.wav"), now = d.add({ harsh }, 48000, "ya.wav");
    pb_clip shifted = clip(4.0, 7.2, 3.8, 7.0);
    auto tools = chain(PB_ESS | PB_POPS); tools.ess = 100;
    d.out(now, tools); pb_track_set_clips(d.e, now, &shifted, 1, nullptr, 0);
    pb_track_set_clips(d.e, later, &shifted, 1, nullptr, 0);
    check("frases: eses encendidas después de mover, igual que antes", d.out(later, tools) == d.out(now, tools));
    check("frases: y las eses actúan", d.out(later, tools) != d.out(later, chain(0)));
    // Mover clips, analizar y escuchar a la vez.
    std::atomic<bool> stop { false }, finite { true }; pb_play(d.e);
    std::thread audio([&] { std::vector<float> a(256), b(256); while (!stop) { pb_render(d.e, a.data(), b.data(), 256, 48000); for (float v : a) if (!std::isfinite(v)) finite = false; std::this_thread::sleep_for(std::chrono::microseconds(300)); } });
    std::thread analysis([&] { std::vector<pb_phrase> a(64); std::vector<pb_point> b(512); int32_t t = 0; for (int i = 0; i < 4; ++i) pb_track_analyze_phrases(d.e, id, g, &o, 0, 0, a.data(), 64, b.data(), 512, &t, nullptr, nullptr); pb_candidate k[8]; pb_track_match(d.e, id, g, 7.4, 9.6, 0, k, 8); });
    for (int i = 0; i < 40; ++i) { pb_clip k = clip(4.4, 6.8, 4.4 - 0.005 * i, 6.8 - 0.005 * i); pb_track_set_clips(d.e, id, &k, 1, nullptr, 0); if (i % 4 == 0) { auto c = chain(i % 8 ? PB_ESS | PB_POPS : 0); pb_track_set_chain(d.e, id, &c); } if (i % 5 == 0) pb_set_listen_pair(d.e, i % 10 ? g : -1, id, i % 3 == 0); if (i % 9 == 0) { pb_repair p {}; p.bleed_id = p.guide_id = -1; p.declick = i % 2 ? 60 : 0; pb_track_repair(d.e, id, &p, nullptr, nullptr, nullptr); } float u[64], w[64]; pb_track_render_peaks(d.e, id, 100, u, w, nullptr, 64); }
    analysis.join(); stop = true; audio.join(); check("frases: mover mientras suena y se analiza", finite);
}

static void stress() {
    Desk d; std::vector<int> ids; for (int i = 0; i < 6; ++i) ids.push_back(d.add({ noise(0.3, 3) }, i % 2 ? 44100 : 48000));
    std::atomic<bool> stop { false }, finite { true }; pb_play(d.e);
    std::thread audio([&] { std::vector<float> l(256), r(256); while (!stop) { pb_render(d.e, l.data(), r.data(), 256, 48000); for (float v : l) if (!std::isfinite(v)) finite = false; std::this_thread::sleep_for(std::chrono::microseconds(200)); } });
    const auto end = std::chrono::steady_clock::now() + std::chrono::seconds(4);
    const int lead = d.add({ noise(0.3, 2) }), follower = d.add({ noise(0.2, 2), noise(0.2, 2) });
    std::thread worker([&] { pb_breath b[50]; for (int i = 0; std::chrono::steady_clock::now() < end; ++i) {
        repair(d.e, follower, pb_repair { i % 2 ? 60.0 : 0.0, i % 3 ? lead : -1, 80, i % 4 ? lead : -1, i % 3 ? 100.0 : 0.0 }); pb_track_find_breaths(d.e, follower, b, 50); pb_track_is_busy(d.e, follower); pb_device_name(d.e); pb_track_set_listen_trim(d.e, follower, i % 40 - 20);
        { float u[200], w[200]; pb_track_render_removed(d.e, follower, i % 2 ? PB_ESS : i % 3 ? PB_DECLICK : PB_BLEED, 100, u, w, 200); }
        float up[200], down[200]; pb_track_render_peaks(d.e, follower, 100, up, down, nullptr, 200); auto c = chain(PB_LEVELS | PB_SILENCE | PB_ESS | PB_POPS); c.auto_silence = i % 2; c.level_ride = i % 3 ? 70 : 0; pb_track_set_chain(d.e, follower, &c); } });
    for (int i = 0; std::chrono::steady_clock::now() < end; ++i) {
        auto c = chain((uint32_t) (i * 37) & 127); c.model = i % 4; c.optical_limit = i % 2; c.fet_ratio = i % 5; c.fet_input_db = i % 30; c.fet_mix = i % 101; c.gain_db = -(i % 12); c.optical_reduction = i % 101; const int id = ids[(size_t) i % ids.size()];
        pb_track_set_chain(d.e, id, &c); pb_range r { 0.1 * (i % 9), 0.1 * (i % 9) + 0.3 }; pb_track_set_ranges(d.e, id, &r, 1, nullptr, 0); { std::vector<pb_edit> v; for (int k = 0; k < i % 40; ++k) v.push_back({ k * 0.05, k * 0.05 + 0.08, 10, 10, k % 2 ? -100.0 : -12.0 }); pb_track_set_edits(d.e, id, v.data(), (int) v.size()); } pb_track_set_audible(d.e, id, i % 5 != 0);
        if (i % 7 == 0) pb_seek(d.e, i % 3); if (i % 11 == 0) pb_play(d.e); if (i % 50 == 49) { pb_track_remove(d.e, ids[0]); ids.erase(ids.begin()); ids.push_back(d.add({ noise(0.3, 1) })); }
        pb_set_listen_removed(d.e, i % 13 < 4 ? (i % 2 ? PB_ESS : PB_POPS) : i % 17 < 4 ? PB_DECLICK : i % 19 < 3 ? PB_BLEED : 0); pb_track_set_listen_trim(d.e, id, i % 48 - 24);
        pb_position(d.e); pb_meter m; pb_track_read_meter(d.e, id, &m);
        if (i % 9 == 0) { float u[64], w[64], sp[8 * 16]; pb_track_render_view(d.e, id, i % 2 ? PB_VIEW_PROCESSED : PB_ESS, 0.1, 0.3, u, w, nullptr, 64); pb_track_render_spectrum(d.e, id, PB_VIEW_PROCESSED, 0.1, 0.2, sp, 8, 16); } std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    worker.join(); stop = true; audio.join(); check("mover todo mientras suena", finite);
}

static void measure() {
    using Clock = std::chrono::steady_clock; auto ms = [](Clock::time_point a) { return std::chrono::duration<double, std::milli>(Clock::now() - a).count(); };
    Desk d; const auto path = save("larga.wav", { noise(0.3, 60) }, 48000);
    for (int m = 0; m < 3; ++m) { Desk one; const int id = pb_track_add(one.e, path.c_str()); auto c = chain(111); c.on &= ~(uint32_t) PB_LEVELS; c.on |= PB_POPS; c.model = m; for (auto& b : c.eq_db) b = 2; auto t = Clock::now(); one.out(id, c); const double v = ms(t); printf("exportar 1 min, modelo %d: %.0f ms (%.0f veces tiempo real)\n", m, v, 60000 / v); }
    for (int i = 0; i < 20; ++i) { const int id = pb_track_add(d.e, path.c_str()); auto c = chain(127 & ~PB_LEVELS); c.model = i % 3; for (auto& b : c.eq_db) b = 2; pb_track_set_chain(d.e, id, &c); }
    std::vector<float> l(512), r(512); pb_play(d.e); double worst = 0, sum = 0; const int blocks = 1500;
    for (int i = 0; i < blocks; ++i) { if (i % 100 == 50) pb_seek(d.e, i / 100.0); auto t = Clock::now(); pb_render(d.e, l.data(), r.data(), 512, 48000); const double v = ms(t); worst = std::max(worst, v); sum += v; }
    printf("20 canales con todo encendido: %.2f ms por bloque, peor %.2f ms (límite 10.67)\n", sum / blocks, worst);
}

int main(int argc, char** argv) {
    setvbuf(stdout, nullptr, _IOLBF, 0);
    dir = fs::temp_directory_path() / ("pipobox-pruebas-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count())); fs::create_directories(dir);
    const std::string only = argc > 1 ? argv[1] : "";
    if (only == "--frases") { phrases(); puts(bad ? "HAY FALLAS" : "TODO BIEN"); } else if (only == "--vistas") views(); else if (only == "--medir") measure(); else { if (only != "--hilos") { tools(); playback(); many(); untouched(); files(); curves(); busy(); align(); compressors(); cleaning(); removing(); breaths(); edits(); views(); phrases(); } stress(); puts(bad ? "HAY FALLAS" : "TODO BIEN"); }
    fs::remove_all(dir); return bad ? 1 : 0;
}
