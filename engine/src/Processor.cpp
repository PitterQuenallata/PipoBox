#include "Engine.h"
#include "curves/fet_4to1.h"
#include "curves/fet_8to1.h"
#include "curves/fet_12to1.h"
#include "curves/fet_20to1.h"
#include "curves/fet_smash.h"
#include "curves/opto_heavy.h"
#include "curves/opto_limit.h"
#include "curves/opto_light.h"
#include "curves/opto_medium.h"
#include <cmath>

namespace pb {

static float toLin(double dB) { return (float) std::pow(10.0, dB / 20); }

pb_chain defaults() {
    pb_chain c {};
    c.silence_below_db = -36; c.silence_longer_ms = 250; c.silence_fade_in_ms = c.silence_fade_out_ms = 3; c.silence_depth_db = -100;
    c.point_count = 2; c.point_x[0] = c.point_y[0] = -100;
    c.attack_ms = 1; c.release_ms = 500; c.joint = 1; c.det_attack_ms = 0.5; c.det_release_ms = 300; c.lookahead_ms = 3; c.high_hz = 24000;
    c.optical_reduction = 30; c.optical_gain_db = 3;
    c.color_character = PB_TUBE; c.color_threshold_db = -16; c.color_ratio = 3; c.color_attack_ms = 8; c.color_release_ms = 160;
    c.color_saturation = 38; c.color_mix = 100; c.color_gain_db = 2;
    c.fet_attack = c.fet_release = 50; c.fet_mix = 100;
    c.eq_master = 100;
    c.level_db = -16; c.ess = 40; c.ess_from_hz = 6500; c.pops = 50;
    return c;
}

/// Encierra cada valor en su rango. NaN cae al mínimo.
pb_chain sanitize(pb_chain c) {
    auto fix = [](double& v, double lo, double hi) { v = v >= lo ? std::min(v, hi) : lo; };
    auto pick = [](int32_t& v, int32_t hi) { v = juce::jlimit(0, hi, v); };
    fix(c.silence_below_db, -120, 0); fix(c.silence_longer_ms, 1, 60000);
    fix(c.silence_fade_in_ms, 0, 5000); fix(c.silence_fade_out_ms, 0, 5000); fix(c.silence_pad_before_ms, 0, 60000); fix(c.silence_pad_after_ms, 0, 60000); fix(c.silence_depth_db, -100, 0); fix(c.level_ride, 0, 100); fix(c.gain_db, -120, 60);
    pick(c.model, 3); pick(c.optical_type, 1); pick(c.optical_limit, 1); pick(c.color_character, 2); pick(c.fet_ratio, 4);
    c.point_count = juce::jlimit(0, (int) PB_MAX_POINTS, c.point_count);
    int kept = 0;
    for (int i = 0; i < c.point_count; ++i) {
        double x = c.point_x[i], y = c.point_y[i];
        fix(x, -100, 0); fix(y, -100, 0);
        if (kept > 0 && x <= c.point_x[kept - 1]) continue;
        c.point_x[kept] = x; c.point_y[kept] = y; ++kept;
    }
    c.point_count = kept;
    if (kept < 2) { c.point_count = 2; c.point_x[0] = c.point_y[0] = -100; c.point_x[1] = c.point_y[1] = 0; }
    fix(c.attack_ms, 0, 5000); fix(c.release_ms, 0, 20000); fix(c.det_attack_ms, 0, 5000); fix(c.det_release_ms, 0, 20000);
    fix(c.lookahead_ms, 0, 30); fix(c.in_gain_db, -60, 60); fix(c.out_gain_db, -60, 60); fix(c.low_hz, 0, 200000); fix(c.high_hz, 0, 200000);
    fix(c.optical_reduction, 0, 100); fix(c.optical_gain_db, -60, 60);
    fix(c.color_threshold_db, -100, 0); fix(c.color_ratio, 1, 100); fix(c.color_attack_ms, 0, 5000); fix(c.color_release_ms, 0, 20000);
    fix(c.color_saturation, 0, 100); fix(c.color_mix, 0, 100); fix(c.color_gain_db, -60, 60);
    fix(c.fet_input_db, -60, 60); fix(c.fet_output_db, -60, 60); fix(c.fet_attack, 0, 100); fix(c.fet_release, 0, 100); fix(c.fet_mix, 0, 100);
    for (auto& b : c.eq_db) fix(b, -30, 30);
    fix(c.eq_master, 0, 400); fix(c.level_db, -60, 0); fix(c.ess, 0, 100); fix(c.ess_from_hz, 500, 20000); fix(c.pops, 0, 100);
    return c;
}

std::vector<float> makeCurve(const pb_chain& c) {
    struct Point { double x, y; };
    std::vector<Point> p;
    for (int i = 0; i < c.point_count; ++i) p.push_back({ c.point_x[i], c.point_y[i] });
    if (c.splines) { // B-spline cúbica, igual que la del gráfico
        const size_t n = p.size();
        std::vector<Point> e { { 2 * p[0].x - p[1].x, 2 * p[0].y - p[1].y } }, out { p[0] };
        e.insert(e.end(), p.begin(), p.end());
        e.push_back({ 2 * p[n - 1].x - p[n - 2].x, 2 * p[n - 1].y - p[n - 2].y });
        for (size_t i = 0; i + 1 < n; ++i)
            for (int s = 1; s <= 24; ++s) {
                const double t = s / 24.0, u = 1 - t;
                const double w[] = { u * u * u / 6, (3 * t * t * t - 6 * t * t + 4) / 6, (-3 * t * t * t + 3 * t * t + 3 * t + 1) / 6, t * t * t / 6 };
                Point q { 0, 0 };
                for (size_t j = 0; j < 4; ++j) { q.x += w[j] * e[i + j].x; q.y += w[j] * e[i + j].y; }
                out.push_back(q);
            }
        p = out;
    }
    std::vector<float> table(1201);
    size_t k = 1;
    for (size_t i = 0; i < table.size(); ++i) {
        const double x = (double) i / 10 - 100;
        while (k + 1 < p.size() && x > p[k].x) ++k;
        const auto a = p[k - 1], b = p[k];
        table[i] = (float) (a.y + (x - a.x) * (b.y - a.y) / std::max(0.01, b.x - a.x) - x);
    }
    return table;
}

std::vector<std::pair<int64_t, int64_t>> findSilences(const std::vector<float>& envelope, int hop, int64_t length, float t, int64_t need) {
    // Histéresis: entra bajo el umbral y sale recién 3 dB más arriba, así no parpadea.
    const float leave = t * 1.4125f;
    std::vector<std::pair<int64_t, int64_t>> out;
    for (size_t i = 0; i < envelope.size();) {
        if (!(envelope[i] < t)) { ++i; continue; }
        size_t j = i;
        while (j < envelope.size() && envelope[j] < leave) ++j;
        const auto a = (int64_t) i * hop, b = std::min(length, (int64_t) j * hop);
        if (b - a >= need) out.emplace_back(a, b);
        i = j;
    }
    return out;
}

Envelope makeEnvelope(const pb_chain& c, const std::vector<pb_edit>& edits, double rate, int64_t length) {
    Envelope e;
    if (!(c.on & PB_SILENCE)) return e;
    const auto limit = (double) length;
    auto at = [&](double seconds) { return (int64_t) std::llround(juce::jlimit(0.0, limit, seconds * rate)); };
    for (const auto& x : edits) {
        const auto a = at(x.start), b = at(x.end);
        if (a >= b) continue;
        double out = x.fade_out_ms * rate / 1000, in = x.fade_in_ms * rate / 1000;
        if (out + in > (double) (b - a)) { const double k = (double) (b - a) / (out + in); out *= k; in *= k; }
        e.curves.push_back({ a, b, (int32_t) out, (int32_t) in, x.depth_db <= -80 ? 0.0f : toLin(x.depth_db) });
    }
    if (e.curves.empty()) return e;
    std::sort(e.curves.begin(), e.curves.end(), [](auto& a, auto& b) { return a.start < b.start; });
    std::vector<int64_t> edges;
    edges.reserve(e.curves.size() * 4);
    for (auto& k : e.curves) for (auto v : { k.start, k.start + k.out, k.end - k.in, k.end }) edges.push_back(v);
    std::sort(edges.begin(), edges.end()); edges.erase(std::unique(edges.begin(), edges.end()), edges.end());
    std::vector<int32_t> open;
    size_t n = 0;
    for (size_t i = 0; i + 1 < edges.size(); ++i) {
        const auto a = edges[i], b = edges[i + 1];
        while (n < e.curves.size() && e.curves[n].start <= a) open.push_back((int32_t) n++);
        open.erase(std::remove_if(open.begin(), open.end(), [&](int32_t k) { return e.curves[(size_t) k].end <= a; }), open.end());
        if (open.empty()) continue;
        Segment s { a, b, 1.0f, 1.0f, (int32_t) e.ramps.size(), 0 };
        auto moving = [&](const Curve& k) { return a < k.start + k.out || a >= k.end - k.in; };
        for (auto k : open) { const auto& x = e.curves[(size_t) k]; if (!moving(x)) { auto& to = x.floor > 0 ? s.low : s.mute; to = std::min(to, x.floor); } }
        // Una rampa que nunca baja de lo que ya hay no hace falta.
        if (s.mute > 0) for (auto k : open) { const auto& x = e.curves[(size_t) k]; if (moving(x) && (x.floor <= 0 || x.floor < s.low)) e.ramps.push_back(k); }
        s.count = (int32_t) e.ramps.size() - s.first;
        e.segments.push_back(s);
    }
    return e;
}

std::vector<Span> makeSpans(const pb_chain& c, const std::vector<pb_range>& cuts, const std::vector<pb_range>& soft,
                            const std::vector<float>& envelope, int hop, double rate, int64_t length) {
    std::vector<Span> all;
    if (!(c.on & PB_SILENCE)) return all;
    const auto fadeOut = (int32_t) std::lround(c.silence_fade_out_ms * rate / 1000), fadeIn = (int32_t) std::lround(c.silence_fade_in_ms * rate / 1000);
    auto push = [&](int64_t a, int64_t b, float gain) { if (a < b) all.push_back({ a, b, gain, fadeOut, fadeIn }); };
    auto add = [&](const std::vector<pb_range>& list, float gain) {
        for (auto r : list) {
            if (!(r.end > r.start)) continue;
            const auto limit = (double) length;
            push((int64_t) juce::jlimit(0.0, limit, r.start * rate), (int64_t) juce::jlimit(0.0, limit, std::ceil(r.end * rate)), gain);
        }
    };
    add(cuts, 0.0f); add(soft, 0.25f);
    if (c.auto_silence) {
        const auto padAfter = (int64_t) (c.silence_pad_after_ms * rate / 1000), padBefore = (int64_t) (c.silence_pad_before_ms * rate / 1000);
        const float depth = c.silence_depth_db <= -80 ? 0.0f : toLin(c.silence_depth_db);
        // En los extremos del archivo no hay voz que respetar.
        for (auto [a, b] : findSilences(envelope, hop, length, toLin(c.silence_below_db), (int64_t) (c.silence_longer_ms * rate / 1000)))
            push(a > 0 ? a + padAfter : a, b < length ? b - padBefore : b, depth);
    }
    if (all.empty()) return all;
    // Aplana los que se pisan: en cada tramo manda la ganancia más baja.
    std::vector<int64_t> edges;
    for (auto& s : all) { edges.push_back(s.start); edges.push_back(s.end); }
    std::sort(edges.begin(), edges.end()); edges.erase(std::unique(edges.begin(), edges.end()), edges.end());
    std::sort(all.begin(), all.end(), [](auto& a, auto& b) { return a.start < b.start; });
    std::vector<Span> out, open;
    size_t n = 0;
    for (size_t i = 0; i + 1 < edges.size(); ++i) {
        const auto a = edges[i], b = edges[i + 1];
        while (n < all.size() && all[n].start <= a) open.push_back(all[n++]);
        open.erase(std::remove_if(open.begin(), open.end(), [a](auto& s) { return s.end <= a; }), open.end());
        if (open.empty()) continue;
        float g = 1;
        for (auto& s : open) g = std::min(g, s.gain);
        if (!out.empty() && out.back().end == a && out.back().gain == g) out.back().end = b; else out.push_back({ a, b, g, fadeOut, fadeIn });
    }
    return out;
}

// MARK: Preparar

void Processor::prepare(double sampleRate, int numChannels) {
    fs = sampleRate; channels = juce::jlimit(1, 2, numChannels);
    lookaheadMax = (int) std::ceil(0.030 * fs);
    // Fase lineal, 2x: la saturación genera armónicos que sin esto volverían como ruido.
    oversampling = std::make_unique<juce::dsp::Oversampling<float>>((size_t) channels * 2, 1, juce::dsp::Oversampling<float>::filterHalfBandFIREquiripple, true, true);
    oversampling->initProcessing(maxBlock);
    shapeLatency = juce::roundToInt(oversampling->getLatencyInSamples());
    const int order = essOrder(fs);
    size = 1 << order; hop = size / 4;
    fft = std::make_unique<juce::dsp::FFT>(order);
    window.assign((size_t) size, 0.0f); power.assign((size_t) size / 2 + 1, 0.0f); cut.assign((size_t) size / 2 + 1, 0.0f); ringDb.assign((size_t) size, 0.0f);
    for (int i = 0; i < size; ++i) window[(size_t) i] = 0.5f - 0.5f * std::cos(juce::MathConstants<float>::twoPi * (float) i / (float) size);
    for (int c = 0; c < 2; ++c) { spectrum[c].assign((size_t) size * 2, 0.0f); ring[c].assign((size_t) size, 0.0f); taken[c].assign((size_t) size, 0.0f); }
    work.setSize(channels * 2, maxBlock); linear.setSize(2, maxBlock);
    for (int c = 0; c < 2; ++c) { main[c].prepare(lookaheadMax); banded[c].prepare(lookaheadMax); dry[c].prepare(shapeLatency); pressed[c].prepare(shapeLatency); dropped[c].prepare(latency()); }
    droppedDb.prepare(latency());
    const juce::dsp::ProcessSpec spec { fs, (juce::uint32) maxBlock, 1 };
    for (int c = 0; c < 2; ++c) {
        for (auto& f : eq[c]) { f.coefficients = new Coefs(1, 0, 0, 1, 0, 0); f.prepare(spec); }
    }
    for (auto* f : { &low, &high, &lowMatch }) f->prepare({ fs, (juce::uint32) maxBlock, 2 });
    weightCoef = 1 - std::exp(-2 * juce::MathConstants<float>::pi * 200 / (float) fs * 0.5f);
    dcR = std::exp(-2 * juce::MathConstants<float>::pi * 8 / (float) fs * 0.5f);
    rmsCoef = onepole_coef(10, (float) fs);
    for (auto* g : { &inGain, &outGain, &levelGain, &fetIn, &fetOut }) g->reset(fs, 0.02);
    reset();
}

void Processor::reset() {
    for (int c = 0; c < 2; ++c) {
        main[c].clear(); banded[c].clear(); dry[c].clear(); pressed[c].clear(); side[c] = {};
        for (auto& f : eq[c]) f.reset();
        std::fill(ring[c].begin(), ring[c].end(), 0.0f); std::fill(taken[c].begin(), taken[c].end(), 0.0f);
        weight[c] = dcX[c] = dcY[c] = 0;
        dropped[c].clear();
    }
    droppedDb.clear();
    std::fill(ringDb.begin(), ringDb.end(), 0.0f); popAt = 0;
    for (auto* f : { &low, &high, &lowMatch }) f->reset();
    if (oversampling) oversampling->reset();
    deepest = 0; first = true; lastModel = -2;
}

void Processor::setParams(const Params* p) {
    params = p;
    const auto& c = p->chain;
    const bool dyn = p->has(PB_DYNAMICS);
    // El tiempo es lo que tarda en recorrer el 99 %, como en la vista previa.
    auto k = [this](double ms) { return ms <= 0 ? 1.0f : (float) (1 - std::pow(0.01, 1000 / (ms * fs))); };
    // La salida del FET se aplica antes de su mezcla, para no tocar la señal directa.
    const float drive = c.model == PB_MODEL_FET ? 1.0f : toLin(c.model == PB_MODEL_CURVE ? c.out_gain_db : c.model == PB_MODEL_OPTICAL ? c.optical_gain_db : c.color_gain_db);
    fetIn.setTargetValue(toLin(c.fet_input_db)); fetOut.setTargetValue(toLin(c.fet_output_db));
    inGain.setTargetValue(p->has(PB_AMPLIFY) ? toLin(c.gain_db) : 1.0f);
    outGain.setTargetValue((dyn ? drive : 1.0f) * (p->has(PB_EQUALIZER) ? (float) c.eq_master / 100 : 1.0f));

    lookahead = dyn && c.model == PB_MODEL_CURVE ? juce::jlimit(0, lookaheadMax, juce::roundToInt(c.lookahead_ms * fs / 1000)) : 0;
    attack = k(c.attack_ms); release = k(c.release_ms); detAttack = k(c.det_attack_ms); detRelease = k(c.det_release_ms);
    const auto top = fs * 0.49;
    useLow = c.low_hz > 1; useHigh = c.high_hz < std::min(top, 23999.0);
    low.setCutoffFrequency((float) juce::jlimit(1.0, top, c.low_hz));
    for (auto* f : { &high, &lowMatch }) f->setCutoffFrequency((float) juce::jlimit(1.0, top, c.high_hz));
    using Array = juce::dsp::IIR::ArrayCoefficients<float>;
    for (int ch = 0; ch < channels; ++ch) {
        // Asignar un arreglo reutiliza la memoria del filtro: esto corre en el hilo de audio.
        static constexpr double hz[PB_BANDS] = { 14000, 8000, 3300, 1500, 750, 375, 188, 130 }; // los extremos son repisas
        for (int b = 0; b < PB_BANDS; ++b) {
            const auto f = (float) std::min(fs * 0.45, hz[b]); const auto g = toLin(c.eq_db[b]);
            *eq[ch][b].coefficients = b == 0 ? Array::makeHighShelf(fs, f, 0.7f, g) : b == PB_BANDS - 1 ? Array::makeLowShelf(fs, f, 0.7f, g) : Array::makePeakFilter(fs, f, 1.2f, g);
        }
    }

    opto = opticalParams(c, optoA, optoB);
    comp = colorParams(c);
    press = fetParams(c);
}

// MARK: Leyes de Dynamics

float curveGainAt(const std::vector<float>& table, float dB) {
    const float at = juce::jlimit(0.0f, 1199.99f, (dB + 100) * 10);
    const auto k = (size_t) at; const float f = at - (float) k;
    return table[k] + f * (table[k + 1] - table[k]);
}

/// Óptico: entre curvas medidas. 0 no comprime, 25 suave, 50 medio, 100 fuerte.
DynParams opticalParams(const pb_chain& c, DynCurve& a, DynCurve& b) {
    static constexpr DynCurve flat { 2, { -60, 0 }, { 0, 0 } };
    const float r = (float) c.optical_reduction;
    a = r < 25 ? flat : r < 50 ? opto_light_curve : opto_medium_curve;
    // Limit cambia el extremo fuerte por su curva medida, que en todo nivel comprime al menos como la media.
    b = r < 25 ? opto_light_curve : r < 50 ? opto_medium_curve : c.optical_limit ? opto_limit_curve : opto_heavy_curve;
    auto p = dyn_preset_opto_measured(&a);
    p.curve_b = &b; p.curve_blend = r < 25 ? r / 25 : r < 50 ? (r - 25) / 25 : (r - 50) / 50;
    p.makeup_dB = 0; p.oversample_2x = 0; // su 2x interpola en línea recta y apaga los agudos
    if (c.optical_type == PB_OPTICAL_3A) { p.attack_ms = 1.5f; p.attack_slow_ms = 15; p.release_fast_ms = 50; p.release_ms = 350; p.prog_release = 0.3f; }
    return p;
}

DynParams colorParams(const pb_chain& c) {
    auto p = dyn_defaults();
    p.threshold_dB = (float) c.color_threshold_db; p.ratio = p.ratio_hi = (float) c.color_ratio; p.knee_dB = 6;
    p.attack_ms = (float) c.color_attack_ms / 4.6f; p.release_fast_ms = p.release_ms = (float) c.color_release_ms / 4.6f; p.prog_release = 0;
    return p;
}

DynParams fetParams(const pb_chain& c) {
    static const DynCurve* const curves[] = { &fet_4to1_curve, &fet_8to1_curve, &fet_12to1_curve, &fet_20to1_curve, &fet_smash_curve };
    const bool smash = c.fet_ratio == PB_FET_SMASH;
    // makeup_dB (la ganancia medida, ~18 dB) no se suma: solo fija el nivel al que se calculan los armónicos.
    auto p = dyn_preset_fet_measured(curves[juce::jlimit(0, 4, (int) c.fet_ratio)], smash);
    p.attack_ms = dyn_fet_attack_ms((float) c.fet_attack / 100);
    // El control da un solo tiempo medido. Normal: las dos ramas lo rodean (0.6× y 1.3×; con peso 0.6 en la lenta
    // promedian ~1×). Smash suelta unas 10 veces más rápido, en la proporción 50/40 de su preset.
    const float r = dyn_fet_release_ms((float) c.fet_release / 100);
    p.release_fast_ms = r * (smash ? 0.1f : 0.6f); p.release_ms = r * (smash ? 0.08f : 1.3f);
    return p;
}

float fetGr(const DynParams& p, float dB) {
    if (dB <= 0) return dyn_curve_gr(p.curve, dB);
    const auto& t = *p.curve; const int n = t.n;
    return t.gr_db[n - 1] + dB * (t.gr_db[n - 1] - t.gr_db[n - 2]) / (t.in_db[n - 1] - t.in_db[n - 2]);
}

/// `in` es el nivel que lee el detector (pico, o RMS si la curva lo usa).
void dynamicsCurve(const pb_chain& chain, const double* in, double* out, int n) {
    const auto c = sanitize(chain);
    std::vector<float> table;
    DynCurve a {}, b {}; DynParams p {};
    if (c.model == PB_MODEL_CURVE) table = makeCurve(c);
    else p = c.model == PB_MODEL_OPTICAL ? opticalParams(c, a, b) : c.model == PB_MODEL_FET ? fetParams(c) : colorParams(c);
    for (int i = 0; i < n; ++i) {
        const float x = in[i] >= -200 ? (float) std::min(in[i], 100.0) : -200.0f; // NaN incluido
        double gain;
        if (c.model == PB_MODEL_CURVE) gain = curveGainAt(table, juce::jlimit(-100.0f, 20.0f, x + (float) c.in_gain_db));
        else if (c.model == PB_MODEL_FET) gain = fetGr(p, x + (float) c.fet_input_db);
        else gain = dyn_eval_gr(&p, x);
        if (c.model >= PB_MODEL_COLOR) { const double mix = (c.model == PB_MODEL_FET ? c.fet_mix : c.color_mix) / 100; gain = 20 * std::log10(mix * std::pow(10.0, gain / 20) + 1 - mix + 1e-12); }
        out[i] = in[i] + gain;
    }
}

// MARK: Procesar

/// Ganancia del tramo en una muestra, con bordes en coseno dentro del tramo. En los tramos mudos va la raíz:
/// se aplica a la entrada y otra vez a la salida (para no dejar colas de filtros), y el producto es el coseno.
float Processor::spanGain(int64_t pos, size_t& i) const {
    const auto& s = params->spans;
    while (i < s.size() && s[i].end <= pos) ++i;
    if (i == s.size() || pos < s[i].start) return 1;
    const auto& now = s[i];
    const auto half = (now.end - now.start) / 2;
    const float before = i > 0 && s[i - 1].end == now.start ? s[i - 1].gain : 1.0f;
    const float after = i + 1 < s.size() && s[i + 1].start == now.end ? s[i + 1].gain : 1.0f;
    const auto in = pos - now.start, out = now.end - 1 - pos;
    // Solo baja hacia el tramo más silencioso, así el más bajo queda entero.
    auto edge = [&](int64_t at, int64_t length, float from) {
        float left = 0.5f + 0.5f * std::cos(juce::MathConstants<float>::pi * (float) (at + 1) / (float) (length + 1));
        if (now.gain == 0) left = std::sqrt(left);
        return now.gain + (from - now.gain) * left;
    };
    const auto down = std::min<int64_t>(now.out, half), up = std::min<int64_t>(now.in, half);
    if (in < down && before > now.gain) return edge(in, down, before);
    if (out < up && after > now.gain) return edge(out, up, after);
    return now.gain;
}

void Processor::editGain(int64_t pos, size_t& i, float& in, float& out) const {
    const auto& e = params->edits;
    while (i < e.segments.size() && e.segments[i].end <= pos) ++i;
    in = out = 1;
    if (i == e.segments.size() || pos < e.segments[i].start) return;
    const auto& now = e.segments[i];
    float mute = now.mute, low = now.low;
    for (int r = 0; r < now.count && mute > 0; ++r) {
        const auto& k = e.curves[(size_t) e.ramps[(size_t) (now.first + r)]];
        const bool down = pos < k.start + k.out;
        const auto at = down ? pos - k.start : k.end - 1 - pos;
        const float left = 0.5f + 0.5f * std::cos(juce::MathConstants<float>::pi * (float) (at + 1) / (float) ((down ? k.out : k.in) + 1));
        auto& to = k.floor > 0 ? low : mute;
        to = std::min(to, k.floor + (1 - k.floor) * left);
    }
    // Lo mudo va como raíz a la entrada y otra vez a la salida, así no quedan colas de filtros.
    if (mute <= 0) { in = out = 0; return; }
    out = std::sqrt(mute);
    in = std::min(mute, low) / out;
}

void Processor::process(float* const* a, int n, int64_t position, const Probe* probe) {
    jassert(params && n <= maxBlock);
    levelGain.setTargetValue(params->has(PB_LEVELS) ? params->level->load(std::memory_order_relaxed) : 1.0f);
    if (first) { for (auto* g : { &inGain, &outGain, &levelGain, &fetIn, &fetOut }) g->setCurrentAndTargetValue(g->getTargetValue()); first = false; }
    deepest = 0;
    const auto& spans = params->spans;
    auto find = [&](int64_t p) { return (size_t) (std::upper_bound(spans.begin(), spans.end(), p, [](int64_t v, const Span& s) { return v < s.end; }) - spans.begin()); };

    const auto& segments = params->edits.segments;
    auto seek = [&](int64_t p) { return (size_t) (std::upper_bound(segments.begin(), segments.end(), p, [](int64_t v, const Segment& s) { return v < s.end; }) - segments.begin()); };

    size_t cursor = find(position), edit = seek(position);
    // Golpes de P: se resta lo grave ya preparado. Cuanto más alto el control, más débiles los golpes que entran.
    const bool popsOn = params->has(PB_POPS) && params->chain.pops > 0;
    const auto& pops = params->source->analysis.pops;
    const float amount = (float) params->chain.pops / 100, least = 0.6f * (1 - amount) * (1 - amount);
    popAt = (size_t) (std::upper_bound(pops.begin(), pops.end(), position, [](int64_t v, const Pop& p) { return v < p.start + (int64_t) p.low[0].size(); }) - pops.begin());
    for (int i = 0; i < n; ++i) {
        float kept = spans.empty() ? 1.0f : spanGain(position + i, cursor);
        if (!segments.empty()) { float in, out; editGain(position + i, edit, in, out); kept = std::min(kept, in); }
        const float g = inGain.getNextValue() * kept;
        const auto at = position + i;
        while (popAt < pops.size() && pops[popAt].start + (int64_t) pops[popAt].low[0].size() <= at) ++popAt;
        const Pop* pop = popsOn && popAt < pops.size() && at >= pops[popAt].start && pops[popAt].strength >= least ? &pops[popAt] : nullptr;
        const float depth = pop ? std::min(1.0f, amount * 1.7f) * std::min(1.0f, 0.65f + pop->strength) : 0.0f;
        for (int c = 0; c < channels; ++c) {
            a[c][i] *= g;
            float out = 0;
            if (pop) {
                out = depth * g * pop->low[c][(size_t) (at - pop->start)];
                a[c][i] -= out;
            }
            dropped[c].push(out);
            if (probe && probe->tool == PB_POPS) probe->removed[c][i] = dropped[c].read(latency());
        }
        // Lo que baja: la parte de los graves que se saca, en dB.
        droppedDb.push(pop ? -20 * std::log10(std::max(0.126f, 1 - depth)) : 0.0f);
        if (probe && probe->tool == PB_POPS && probe->db) probe->db[i] = droppedDb.read(latency());
    }

    const bool dyn = params->has(PB_DYNAMICS);
    const int model = dyn ? params->chain.model : -1;
    // Al cambiar de modelo se parte de cero, como al exportar. No asigna memoria.
    if (std::exchange(lastModel, model) != model) {
        for (int c = 0; c < 2; ++c) { dyn_prepare(&optoState[c], &opto, (float) fs); dyn_prepare(&compState[c], &comp, (float) fs); weight[c] = dcX[c] = dcY[c] = 0; }
        dyn_prepare(&pressState, &press, (float) fs);
        oversampling->reset();
    }
    curve(a, n); // siempre: también lleva el retardo fijo
    if (model == PB_MODEL_OPTICAL) optical(a, n);
    if (model == PB_MODEL_COLOR) color(a, n); else if (model == PB_MODEL_FET) fet(a, n); else delayShape(a, n);

    if (params->has(PB_EQUALIZER) && !warming)
        for (int b = 0; b < PB_BANDS; ++b)
            if (params->chain.eq_db[b] != 0) for (int c = 0; c < channels; ++c) for (int i = 0; i < n; ++i) a[c][i] = eq[c][b].processSample(a[c][i]);

    deEss(a, n, position - lookaheadMax - shapeLatency, probe);

    // El tramo silenciado se repite a la salida: sin esto quedaría la cola de los filtros.
    const auto outPosition = position - latency();
    cursor = find(outPosition); edit = seek(outPosition);
    const auto* ride = params->has(PB_LEVELS) && params->chain.level_ride > 0 ? params->ride.get() : nullptr;
    for (int i = 0; i < n; ++i) {
        float g = outGain.getNextValue() * levelGain.getNextValue();
        const auto p = outPosition + i;
        while (cursor < spans.size() && spans[cursor].end <= p) ++cursor;
        float kept = 1;
        if (cursor < spans.size() && p >= spans[cursor].start && spans[cursor].gain == 0) { auto k = cursor; kept = spanGain(p, k); }
        if (!segments.empty()) { float in, out; editGain(p, edit, in, out); kept = std::min(kept, out); }
        g *= kept;
        if (ride && !ride->empty()) {
            const double at = juce::jlimit(0.0, (double) ride->size() - 1, (double) p / params->rideHop - 0.5);
            const auto k = (size_t) at;
            g *= (*ride)[k] + (float) (at - (double) k) * ((*ride)[std::min(k + 1, ride->size() - 1)] - (*ride)[k]);
        }
        for (int c = 0; c < channels; ++c) a[c][i] *= g;
    }
    for (int c = 0; c < channels; ++c) for (int i = 0; i < n; ++i) if (!std::isfinite(a[c][i])) { juce::FloatVectorOperations::clear(a[c], n); reset(); break; }
}

/// Retrasa una ventana y resta lo que sobra de las eses. `position` es la muestra del archivo de a[0].
void Processor::deEss(float* const* a, int n, int64_t position, const Probe* probe) {
    const bool on = params->has(PB_ESS) && params->chain.ess > 0, listen = probe && probe->tool == PB_ESS;
    for (int i = 0; i < n; ++i) {
        const auto p = position + i;
        const auto m = (size_t) (p & (size - 1));
        for (int c = 0; c < channels; ++c) {
            const float x = a[c][i], out = taken[c][m];
            a[c][i] = ring[c][m] - out;
            ring[c][m] = x; taken[c][m] = 0;
            if (listen) probe->removed[c][i] = out;
        }
        if (listen && probe->db) probe->db[i] = ringDb[m];
        ringDb[m] = 0;
        if (on && !warming && ((p + 1) & (hop - 1)) == 0) essFrame(p + 1);
    }
}

/// El marco que termina justo antes de `end`: baja las bandas de 1/3 de octava que sobresalen en la ese.
void Processor::essFrame(int64_t end) {
    const auto& strength = params->source->analysis.ess;
    const auto k = (end - size / 2) / hop;
    if (k < 0 || k >= (int64_t) strength.size() || strength[(size_t) k] <= 0) return;
    const double bin = fs / size, from = std::min(params->chain.ess_from_hz, fs * 0.4);
    const int low = std::max(1, (int) (from * 0.8 / bin)), bins = size / 2 + 1;
    for (int c = 0; c < channels; ++c) {
        auto* w = spectrum[c].data();
        for (int i = 0; i < size; ++i) w[i] = ring[c][(size_t) ((end - size + i) & (size - 1))] * window[(size_t) i];
        juce::FloatVectorOperations::clear(w + size, size);
        fft->performRealOnlyForwardTransform(w, true);
        for (int b = low; b < bins; ++b) { const float v = w[2 * b] * w[2 * b] + w[2 * b + 1] * w[2 * b + 1]; power[(size_t) b] = c ? std::max(power[(size_t) b], v) : v; }
    }
    // Nivel por banda y referencia: la media de la zona donde vive la ese.
    constexpr int most = 24;
    float level[most], centre[most]; int bands = 0; double total = 0; int counted = 0;
    for (double edge = from * 0.8; edge < fs * 0.5 && bands < most; edge *= 1.26) {
        const int a = std::max(low, (int) (edge / bin)), b = std::min(bins, std::max(a + 1, (int) (edge * 1.26 / bin)));
        if (a >= bins) break;
        double s = 0; for (int i = a; i < b; ++i) s += power[(size_t) i];
        level[bands] = (float) (10 * std::log10(s / (b - a) + 1e-20)); centre[bands] = (float) std::sqrt((double) a * b); ++bands;
        if (edge < 11000) { total += s; counted += b - a; }
    }
    if (bands == 0 || counted == 0) return;
    const float reference = (float) (10 * std::log10(total / counted + 1e-20));
    const float x = (float) params->chain.ess / 100, deepestCut = (11 * x + 3 * x * x) * strength[(size_t) k]; // 50 %: ~6 dB; 100 %: ~14 dB
    for (int b = 0; b < bands; ++b) level[b] = deepestCut * juce::jlimit(0.0f, 1.0f, (level[b] - reference + 10) / 8);
    float most_ = 0;
    for (int i = low, b = 0; i < bins; ++i) { // en frecuencia, rampa entre los centros de las bandas
        while (b + 1 < bands && (float) i > centre[b + 1]) ++b;
        const float t = b + 1 < bands ? juce::jlimit(0.0f, 1.0f, ((float) i - centre[b]) / (centre[b + 1] - centre[b])) : 0.0f;
        float db = level[b] + t * (level[std::min(b + 1, bands - 1)] - level[b]);
        db *= juce::jlimit(0.0f, 1.0f, (float) ((i * bin - from * 0.8) / (from * 0.2)));
        most_ = std::max(most_, db);
        cut[(size_t) i] = 1 - db2lin(-db);
    }
    if (most_ < 0.05f) return;
    for (int c = 0; c < channels; ++c) {
        auto* w = spectrum[c].data();
        for (int i = 0; i < size; ++i) { // solo lo que se quita, con su espejo
            const int b = i <= size / 2 ? i : size - i;
            const float g = b < low ? 0.0f : cut[(size_t) b];
            if (i <= size / 2) { w[2 * i] *= g; w[2 * i + 1] *= g; } else { w[2 * i] = w[2 * b]; w[2 * i + 1] = -w[2 * b + 1]; }
        }
        fft->performRealOnlyInverseTransform(w);
        for (int i = 0; i < size; ++i) taken[c][(size_t) ((end - size + i) & (size - 1))] += w[i] * window[(size_t) i] / 1.5f;
    }
    for (int i = -hop / 2; i < hop / 2; ++i) { auto& v = ringDb[(size_t) ((end - size / 2 + i) & (size - 1))]; v = std::max(v, most_); }
}

/// Dinámica por curva dibujada. Con otro modelo solo retrasa.
void Processor::curve(float* const* a, int n) {
    const auto& c = params->chain;
    const bool active = params->has(PB_DYNAMICS) && c.model == PB_MODEL_CURVE, split = active && (useLow || useHigh);
    const bool joint = c.joint || channels == 1;
    const auto& table = params->curveGain;
    for (int i = 0; i < n; ++i) {
        float level[2] {}, gain[2] { 1, 1 };
        for (int ch = 0; ch < channels; ++ch) {
            const float x = a[ch][i];
            float inside = x, outside = 0;
            if (split) {
                if (useLow) low.processSample(ch, x, outside, inside);
                if (useHigh) {
                    float above, a1, a2;
                    high.processSample(ch, inside, inside, above);
                    lowMatch.processSample(ch, outside, a1, a2);
                    outside = a1 + a2 + above;
                }
            }
            main[ch].push(split ? outside : x);
            banded[ch].push(split ? inside : 0);
            // El detector oye `lookahead` muestras antes que lo que está saliendo.
            const float heard = (split ? banded[ch] : main[ch]).read(lookaheadMax - lookahead);
            level[ch] = heard * heard;
        }
        if (active) {
            const int count = joint ? 1 : channels;
            if (joint) level[0] = std::max(level[0], level[1]);
            for (int s = 0; s < count; ++s) {
                auto& d = side[s];
                d.square += rmsCoef * (level[s] - d.square);
                const float dB = juce::jlimit(-100.0f, 20.0f, 10 * std::log10(std::max(c.rms ? d.square : level[s], 1e-12f)) + (float) c.in_gain_db);
                d.env += (dB > d.env ? detAttack : detRelease) * (dB - d.env);
                const float want = curveGainAt(table, d.env);
                d.gain += (want < d.gain ? attack : release) * (want - d.gain);
                gain[s] = db2lin(d.gain);
                deepest = std::max(deepest, -d.gain);
            }
            if (joint) gain[1] = gain[0];
        }
        for (int ch = 0; ch < channels; ++ch) {
            const float x = main[ch].read(lookaheadMax);
            a[ch][i] = !active ? x + banded[ch].read(lookaheadMax) : split ? x + banded[ch].read(lookaheadMax) * gain[ch] : x * gain[ch];
        }
    }
}

void Processor::optical(float* const* a, int n) {
    for (int i = 0; i < n; ++i) {
        if (channels == 1) a[0][i] = dyn_process(&optoState[0], &opto, a[0][i]);
        else dyn_process_stereo(&optoState[0], &optoState[1], &opto, a[0][i], a[1][i], &a[0][i], &a[1][i]);
        deepest = std::max(deepest, -optoState[0].meter_gr_dB);
    }
}

void Processor::delayShape(float* const* a, int n) {
    for (int c = 0; c < channels; ++c) for (int i = 0; i < n; ++i) { dry[c].push(a[c][i]); a[c][i] = dry[c].read(shapeLatency); }
}

void Processor::color(float* const* a, int n) {
    const auto& p = params->chain;
    const float drive = 0.05f + (float) p.color_saturation * 0.02f, mix = (float) p.color_mix / 100;
    for (int i = 0; i < n; ++i) {
        for (int c = 0; c < channels; ++c) { dry[c].push(a[c][i]); work.setSample(channels + c, i, a[c][i]); }
        if (channels == 1) work.setSample(0, i, dyn_process(&compState[0], &comp, a[0][i]));
        else { float l, r; dyn_process_stereo(&compState[0], &compState[1], &comp, a[0][i], a[1][i], &l, &r); work.setSample(0, i, l); work.setSample(1, i, r); }
        deepest = std::max(deepest, -compState[0].meter_gr_dB);
    }
    if (warming) return;
    juce::dsp::AudioBlock<float> block(work.getArrayOfWritePointers(), (size_t) channels * 2, (size_t) n);
    auto up = oversampling->processSamplesUp(block);
    const float bias = 0.2f, still = std::tanh(bias), slope = 1 - still * still;
    for (int c = 0; c < channels; ++c) {
        auto* wet = up.getChannelPointer((size_t) c); const auto* direct = up.getChannelPointer((size_t) (channels + c));
        for (size_t i = 0; i < up.getNumSamples(); ++i) {
            const float x = wet[i]; float y;
            if (p.color_character == PB_TAPE) y = std::tanh(drive * x) / drive;
            else if (p.color_character == PB_TUBE) { // asimétrica: armónicos pares
                const float v = (std::tanh(drive * x + bias) - still) / (drive * slope);
                y = v - dcX[c] + dcR * dcY[c]; dcX[c] = v; dcY[c] = y;
            } else { // satura antes en los graves
                weight[c] += weightCoef * (x - weight[c]);
                const float d = drive * (x + weight[c]); y = d / std::sqrt(1 + d * d) / drive - weight[c];
            }
            wet[i] = y * mix + direct[i] * (1 - mix);
        }
    }
    oversampling->processSamplesDown(block);
    for (int c = 0; c < channels; ++c) juce::FloatVectorOperations::copy(a[c], work.getReadPointer(c), n);
}

/// Umbral fijo: la entrada empuja contra él y la salida compensa. Mezcla con la señal sin tocar.
void Processor::fet(float* const* a, int n) {
    const float mix = (float) params->chain.fet_mix / 100;
    for (int i = 0; i < n; ++i) {
        const float in = fetIn.getNextValue();
        float peak = 0;
        for (int c = 0; c < channels; ++c) { dry[c].push(a[c][i]); peak = std::max(peak, std::abs(a[c][i] * in)); }
        const float gr = dyn_smooth_gr(&pressState, &press, fetGr(press, lin2db(peak))); // los dos lados juntos
        deepest = std::max(deepest, -gr);
        const float g = in * db2lin(gr);
        for (int c = 0; c < channels; ++c) {
            work.setSample(c, i, a[c][i] * g); pressed[c].push(a[c][i] * g);
            linear.setSample(c, i, pressed[c].read(shapeLatency)); work.setSample(channels + c, i, 0.0f);
            a[c][i] = dry[c].read(shapeLatency); // la directa, ya retrasada como la comprimida
        }
    }
    if (warming) { for (int i = 0; i < n; ++i) fetOut.getNextValue(); return; }
    juce::dsp::AudioBlock<float> block(work.getArrayOfWritePointers(), (size_t) channels * 2, (size_t) n);
    auto up = oversampling->processSamplesUp(block);
    const float ref = db2lin(press.makeup_dB);
    for (int c = 0; c < channels; ++c) {
        auto* wet = up.getChannelPointer((size_t) c);
        for (size_t i = 0; i < up.getNumSamples(); ++i) {
            // Por el sobremuestreo van solo los armónicos, sin su continua: lo lineal se retrasa aparte y sale intacto.
            const float x = juce::jlimit(-1.5f, 1.5f, wet[i] * ref), h = dyn_color(&press, x) - x;
            const float y = h - dcX[c] + dcR * dcY[c]; dcX[c] = h; dcY[c] = y;
            wet[i] = y / ref;
        }
    }
    oversampling->processSamplesDown(block);
    for (int i = 0; i < n; ++i) {
        const float out = fetOut.getNextValue() * mix;
        for (int c = 0; c < channels; ++c) a[c][i] = (linear.getSample(c, i) + work.getSample(c, i)) * out + a[c][i] * (1 - mix);
    }
}

} // namespace pb
