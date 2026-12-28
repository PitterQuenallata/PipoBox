#pragma once
// Alineación por frases: análisis (no toca el audio), render desde un mapa explícito y búsqueda de rellenos.
#include "pipobox.h"
#include <juce_dsp/juce_dsp.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <functional>
#include <vector>

namespace pb::phr {

constexpr double hopS = 0.01; // un marco de análisis cada 10 ms
using Tick = std::function<void(double)>;

/// Rasgos de un canal. No cambian mientras no cambie su audio.
struct Features {
    int n = 0;
    std::vector<float> db, low;                  // nivel y nivel tonal (dB)
    std::vector<std::array<float, 12>> chroma;   // normalizado
    std::vector<uint8_t> active, tonal, onset;
    std::vector<double> onsetAt;                 // ataques, en segundos, afinados a la muestra
    std::vector<std::pair<int, int>> segments;   // tramos cantados [desde, hasta) en marcos
    float ref = -100;
};

inline float percentile(std::vector<float> v, double p) {
    if (v.empty()) return -100;
    auto at = v.begin() + (ptrdiff_t) (p * (double) (v.size() - 1));
    std::nth_element(v.begin(), at, v.end()); return *at;
}

/// El instante en que el sonido realmente empieza, cerca de t: primer cruce del 25 % (≈ −12 dB) del máximo local.
inline double refine(const std::vector<float>& x, double rate, double t) {
    const int step = std::max(1, (int) (rate / 1000)), len = (int) x.size();
    const int from = std::max(0, (int) ((t - 0.06) * rate)), to = std::min(len, (int) ((t + 0.08) * rate));
    std::vector<float> e;
    for (int i = from; i + 2 * step <= to; i += step) { double s = 0; for (int k = 0; k < 2 * step; ++k) s += (double) x[(size_t) (i + k)] * x[(size_t) (i + k)]; e.push_back((float) std::sqrt(s / (2 * step))); }
    if (e.size() < 10) return t;
    const float hi = *std::max_element(e.begin(), e.end()), lo = *std::min_element(e.begin(), e.begin() + (ptrdiff_t) (e.size() / 2));
    const float th = lo + 0.25f * (hi - lo);
    size_t peak = 0; while (peak < e.size() && e[peak] < lo + 0.6f * (hi - lo)) ++peak;
    while (peak > 0 && e[peak] > th) --peak;
    return (from + (double) peak * step + step) / rate;
}

inline Features features(const std::vector<float>& x, double rate, const Tick& tick) {
    Features f;
    const int hop = (int) std::lround(rate * hopS), n = f.n = hop > 0 ? (int) (x.size() / (size_t) hop) : 0;
    if (n < 10) return f;
    f.db.resize((size_t) n); f.low.resize((size_t) n); f.chroma.resize((size_t) n);
    f.active.assign((size_t) n, 0); f.tonal = f.onset = f.active;
    const int order = rate > 64000 ? 13 : rate > 32000 ? 12 : 11, size = 1 << order;
    const juce::dsp::FFT fft(order);
    std::vector<float> win((size_t) size), buf((size_t) size * 2);
    for (int i = 0; i < size; ++i) win[(size_t) i] = 0.5f - 0.5f * (float) std::cos(6.283185307 * i / size);
    std::vector<int> pitchClass((size_t) size / 2, -1);
    for (int k = 1; k < size / 2; ++k) { const double hz = k * rate / size; if (hz >= 100 && hz <= 2200) pitchClass[(size_t) k] = ((int) std::lround(12 * std::log2(hz / 440.0)) % 12 + 12) % 12; }
    const int len = (int) x.size(), half = (int) (rate * 0.01);
    for (int m = 0; m < n; ++m) {
        const int centre = m * hop;
        double e = 1e-12; int c = 0;
        for (int i = centre - half; i < centre + half; ++i, ++c) if (i >= 0 && i < len) e += (double) x[(size_t) i] * x[(size_t) i];
        f.db[(size_t) m] = (float) (10 * std::log10(e / std::max(1, c)));
        auto& ch = f.chroma[(size_t) m]; ch.fill(0);
        if (f.db[(size_t) m] > -75) {
            std::fill(buf.begin(), buf.end(), 0.0f);
            for (int i = 0; i < size; ++i) { const int at = centre - size / 2 + i; if (at >= 0 && at < len) buf[(size_t) i] = x[(size_t) at] * win[(size_t) i]; }
            fft.performFrequencyOnlyForwardTransform(buf.data(), true);
            double all = 1e-9, peaks = 0;
            for (int k = 2; k < size / 2 - 1; ++k) {
                const int p = pitchClass[(size_t) k]; if (p < 0) continue;
                const float v = buf[(size_t) k]; all += v;
                if (v >= buf[(size_t) k - 1] && v > buf[(size_t) k + 1]) { ch[(size_t) p] += v; peaks += (double) v + buf[(size_t) k - 1] + buf[(size_t) k + 1]; }
            }
            f.tonal[(size_t) m] = peaks / all > 0.45;
            // Sin el promedio: lo que distingue una nota de otra.
            float mean = 0; for (float v : ch) mean += v / 12;
            double norm = 1e-12; for (float& v : ch) { v -= mean; norm += (double) v * v; }
            for (float& v : ch) v = (float) (v / std::sqrt(norm));
        }
        f.low[(size_t) m] = f.db[(size_t) m];
        if ((m & 1023) == 1023) tick((double) m / n * 0.8);
    }

    // Actividad: umbral según lo fuerte que canta, con histéresis.
    std::vector<float> loud; for (float v : f.db) if (v > -70) loud.push_back(v);
    f.ref = percentile(loud, 0.95);
    const float floor = percentile(f.db, 0.1), th = juce::jlimit(f.ref - 38, f.ref - 22, std::max(f.ref - 32, floor + 8));
    bool on = false;
    for (int m = 0; m < n; ++m) { const float v = f.db[(size_t) m]; on = v > (on ? th - 4 : th) && v > -70; f.active[(size_t) m] = on; }
    // Tramos: pausas de menos de 120 ms no cortan; lo corto, muy flojo o sin altura (respiración) no es canto.
    std::vector<std::pair<int, int>> runs;
    for (int m = 0; m < n;) {
        if (!f.active[(size_t) m]) { ++m; continue; }
        int k = m; while (k < n && f.active[(size_t) k]) ++k;
        if (!runs.empty() && m - runs.back().second < 12) runs.back().second = k; else runs.push_back({ m, k });
        m = k;
    }
    std::fill(f.active.begin(), f.active.end(), 0);
    for (auto [a, b] : runs) {
        int tones = 0; float top = -100;
        for (int m = a; m < b; ++m) { tones += f.tonal[(size_t) m]; top = std::max(top, f.db[(size_t) m]); }
        if (b - a < 12 || top < f.ref - 22 || tones < std::max(5, (b - a) / 5)) continue;
        for (int m = a; m < b; ++m) f.active[(size_t) m] = 1;
        // Un tramo muy largo se corta en su punto más flojo, para que cada parte tenga su propio corrimiento.
        std::vector<std::pair<int, int>> todo { { a, b } };
        while (!todo.empty()) {
            auto [s, e] = todo.back(); todo.pop_back();
            int cut = -1; float low = 0;
            if (e - s > 450) for (int m = s + 120; m < e - 120; ++m) if (cut < 0 || f.db[(size_t) m] < low) { cut = m; low = f.db[(size_t) m]; }
            if (cut < 0) f.segments.push_back({ s, e }); else { todo.push_back({ cut, e }); todo.push_back({ s, cut }); }
        }
    }
    std::sort(f.segments.begin(), f.segments.end());

    // Ataques: el nivel sube de golpe o cambia la nota.
    std::vector<float> rise((size_t) n, 0);
    for (int m = 0; m < n; ++m) {
        if (!f.active[(size_t) m]) continue;
        float before = 0; for (int k = 3; k <= 6; ++k) before += std::max(f.ref - 40, f.db[(size_t) std::max(0, m - k)]) / 4;
        float after = 0; for (int k = 0; k <= 2; ++k) after += std::max(f.ref - 40, f.db[(size_t) std::min(n - 1, m + k)]) / 3;
        float change = 0;
        if (m >= 6 && m + 6 < n && f.active[(size_t) m - 6] && f.tonal[(size_t) m + 5] && f.tonal[(size_t) m - 5]) {
            double dot = 0; for (int p = 0; p < 12; ++p) dot += f.chroma[(size_t) m - 5][(size_t) p] * f.chroma[(size_t) m + 5][(size_t) p];
            change = (float) juce::jlimit(0.0, 1.0, 0.7 - dot);
        }
        rise[(size_t) m] = std::max((after - before) / 9.0f, change * 2.2f);
    }
    for (auto [a, b] : f.segments)
        for (int m = a; m < b; ++m) {
            bool top = rise[(size_t) m] > 0.75f || m == a;
            for (int k = -8; k <= 8 && top && m != a; ++k) if (m + k >= a && m + k < b && rise[(size_t) (m + k)] > rise[(size_t) m]) top = false;
            if (!top || (m != a && m - a < 10)) continue;
            const double t = m * hopS;
            const bool energy = m == a || f.db[(size_t) std::min(n - 1, m + 2)] - f.db[(size_t) std::max(0, m - 4)] > 5;
            f.onset[(size_t) m] = 1; f.onsetAt.push_back(energy ? refine(x, rate, t) : t);
        }
    tick(1);
    return f;
}

// MARK: Análisis

struct Found { std::vector<pb_phrase> phrases; std::vector<pb_point> points; };

inline float similar(const Features& a, int i, const Features& b, int j) {
    float d = 0; for (int p = 0; p < 12; ++p) d += a.chroma[(size_t) i][(size_t) p] * b.chroma[(size_t) j][(size_t) p];
    return d;
}
/// Parecido de notas y de forma del canal [a, b) con la guía corrida `lag` marcos. `chroma` queda con solo las notas.
inline double content(const Features& c, int a, int b, const Features& g, int lag, double* chroma = nullptr, double* covered = nullptr) {
    double sum = 0, weight = 1e-9; int inside = 0;
    for (int m = a; m < b; ++m) {
        const int j = m + lag;
        if (!c.tonal[(size_t) m]) continue;
        const bool sung = j >= 0 && j < g.n && g.active[(size_t) j];
        sum += sung ? similar(c, m, g, j) : -0.2; weight += 1; inside += sung;
    }
    if (chroma) *chroma = sum / weight;
    if (covered) *covered = inside / weight;
    // Forma del nivel, con un margen a los lados: silencios y sílabas.
    double sx = 0, sy = 0, sxx = 0, syy = 0, sxy = 0; int k = 0;
    for (int m = a - 15; m < b + 15; ++m, ++k) {
        auto level = [](const Features& f, int i) { return i >= 0 && i < f.n ? std::max(0.0f, f.db[(size_t) i] - (f.ref - 35)) : 0.0f; };
        const double x = level(c, m), y = level(g, m + lag);
        sx += x; sy += y; sxx += x * x; syy += y * y; sxy += x * y;
    }
    const double vx = sxx - sx * sx / k, vy = syy - sy * sy / k;
    const double shape = vx > 1 && vy > 1 ? (sxy - sx * sy / k) / std::sqrt(vx * vy) : 0;
    return 0.65 * sum / weight + 0.35 * shape;
}

struct Candidate { int lag; double score; };

/// Puntaje de correr el tramo `lag` marcos: contenido, ataques que coinciden, bordes y preferencia por no mover.
inline double score(const Features& c, int a, int b, const Features& g, int lag, int reach) {
    const double t0 = a * hopS, t1 = b * hopS, d = lag * hopS;
    double onsets = 0; int count = 0;
    for (double o : c.onsetAt) {
        if (o < t0 - 0.08 || o >= t1) continue;
        double near = 1;
        auto it = std::lower_bound(g.onsetAt.begin(), g.onsetAt.end(), o + d);
        if (it != g.onsetAt.end()) near = std::min(near, *it - (o + d));
        if (it != g.onsetAt.begin()) near = std::min(near, o + d - *(it - 1));
        onsets += std::max(0.0, 1 - near / 0.09); ++count;
    }
    double start = 0, end = 0;
    for (auto [s, e] : g.segments) {
        start = std::max(start, std::exp(-std::abs(s - (a + lag)) / 9.0));
        end = std::max(end, std::exp(-std::abs(e - (b + lag)) / 14.0));
    }
    return content(c, a, b, g, lag) + (count ? 0.3 * onsets / count : 0) + 0.12 * start + 0.12 * end - 0.22 * std::abs(lag) / std::max(1, reach);
}

struct Options { double amount, stretch, search, strict; };

/// Frames que se pueden estirar entre dos instantes: sostenidos, lejos de ataques.
inline double sustained(const Features& c, double from, double to) {
    int k = 0, all = 0;
    for (int m = (int) (from / hopS); m < (int) (to / hopS) && m < c.n; ++m, ++all) {
        bool ok = m >= 0 && c.tonal[(size_t) m] && c.active[(size_t) m];
        for (int d = -6; d <= 3 && ok; ++d) if (m + d >= 0 && m + d < c.n && c.onset[(size_t) (m + d)]) ok = false;
        k += ok;
    }
    return all ? std::max(0.0, (to - from) * k / all) : 0.0;
}

/// Frases de `c` contra la guía `g`. [from, to): tramo pedido (to <= from: todo).
inline Found analyze(const Features& c, const Features& g, double duration, Options o, double from, double to, const Tick& tick) {
    Found out;
    const bool part = to > from;
    const int reach = std::max(5, (int) (o.search / 1000 / hopS * (part ? 2 : 1)));
    std::vector<std::pair<int, int>> segs;
    for (auto [a, b] : c.segments) {
        if (part) { a = std::max(a, (int) (from / hopS)); b = std::min(b, (int) std::ceil(to / hopS)); }
        if (b - a >= 12) segs.push_back({ a, b });
    }
    const int n = (int) segs.size();
    std::vector<std::vector<Candidate>> all((size_t) n);
    std::vector<std::vector<double>> curve((size_t) n);
    for (int i = 0; i < n; ++i) {
        auto [a, b] = segs[(size_t) i];
        auto& v = curve[(size_t) i]; v.resize((size_t) reach * 2 + 1);
        for (int lag = -reach; lag <= reach; ++lag) v[(size_t) (lag + reach)] = score(c, a, b, g, lag, reach);
        std::vector<int> order((size_t) v.size()); for (size_t k = 0; k < v.size(); ++k) order[k] = (int) k;
        std::sort(order.begin(), order.end(), [&](int x, int y) { return v[(size_t) x] > v[(size_t) y]; });
        for (int k : order) {
            bool apart = true; for (auto& q : all[(size_t) i]) apart &= std::abs(q.lag - (k - reach)) >= 12;
            if (apart) all[(size_t) i].push_back({ k - reach, v[(size_t) k] });
            if (all[(size_t) i].size() == 5) break;
        }
        all[(size_t) i].push_back({ 0, v[(size_t) reach] });
        tick(0.8 * (i + 1) / n);
    }
    // Cadena de tramos: cada uno con su corrimiento, sin pisarse ni saltar de golpe entre vecinos.
    std::vector<std::vector<double>> best((size_t) n); std::vector<std::vector<int>> back((size_t) n);
    for (int i = 0; i < n; ++i) {
        for (auto& q : all[(size_t) i]) {
            double top = i ? -1e18 : 0; int which = 0;
            for (int k = 0; i && k < (int) all[(size_t) i - 1].size(); ++k) {
                const auto& p = all[(size_t) i - 1][(size_t) k];
                const int gap = segs[(size_t) i].first + q.lag - (segs[(size_t) i - 1].second + p.lag);
                double v = best[(size_t) i - 1][(size_t) k] - std::max(0, -gap - 6) * 0.05;
                if (segs[(size_t) i].first - segs[(size_t) i - 1].second < 150) v -= std::min(0.2, std::abs(q.lag - p.lag) * 0.002);
                if (v > top) { top = v; which = k; }
            }
            const double weight = std::min(3.0, (segs[(size_t) i].second - segs[(size_t) i].first) * hopS);
            best[(size_t) i].push_back(top + q.score * (0.3 + weight)); back[(size_t) i].push_back(which);
        }
    }
    std::vector<int> chosen((size_t) n, 0);
    if (n) {
        int k = (int) (std::max_element(best.back().begin(), best.back().end()) - best.back().begin());
        for (int i = n - 1; i >= 0; --i) { chosen[(size_t) i] = all[(size_t) i][(size_t) k].lag; k = back[(size_t) i][(size_t) k]; }
    }

    std::vector<std::pair<double, double>> covered; // lo que el canal canta, donde quedaría
    double lastDst = part ? from : 0, lastSrc = lastDst;
    for (int i = 0; i < n; ++i) {
        auto [a, b] = segs[(size_t) i];
        const int lag = chosen[(size_t) i];
        const double d = lag * hopS, first = a * hopS, last = b * hopS;
        double chroma = 0, inside = 0; content(c, a, b, g, lag, &chroma, &inside);
        // Cuánto le saca al segundo mejor corrimiento.
        const auto& v = curve[(size_t) i];
        double second = -1e9; for (int k = -reach; k <= reach; ++k) if (std::abs(k - lag) >= 15) second = std::max(second, v[(size_t) (k + reach)]);
        const double margin = v[(size_t) (lag + reach)] - second;

        // Márgenes hacia las pausas, sin meterse con los vecinos.
        const double prev = i ? segs[(size_t) i - 1].second * hopS : (part ? from : 0.0), next = i + 1 < n ? segs[(size_t) i + 1].first * hopS : (part ? to : duration);
        const double s0 = std::max({ first - 0.05, (prev + first) / 2, lastSrc }), s1 = std::max(s0 + 0.05, std::min({ last + 0.08, (last + next) / 2, duration }));

        // Anclas: ataques propios con el ataque de la guía que les toca.
        std::vector<pb_point> anchors; int tried = 0, hit = 0; double errors = 0;
        for (double at : c.onsetAt) {
            if (at < first - 0.08 || at >= last - 0.05) continue;
            ++tried;
            const double want = at + d;
            const double reachS = anchors.empty() ? 0.16 : 0.2;
            // La forma del nivel alrededor del ataque dice dónde cae en la guía; un ataque de la guía muy cerca lo afina.
            double pick = -1;
            const int m0 = (int) std::lround(at / hopS), l0 = (int) std::lround(want / hopS) - m0, around = (int) (reachS / hopS);
            auto level = [](const Features& f, int i) { return i >= 0 && i < f.n ? std::max(0.0f, f.db[(size_t) i] - (f.ref - 35)) : 0.0f; };
            std::vector<double> q((size_t) around * 2 + 1, -9);
            int top = -1;
            for (int t = -around; t <= around; ++t) {
                double sx = 0, sy = 0, sxx = 0, syy = 0, sxy = 0; const int k = 36;
                for (int m = m0 - 10; m < m0 + 26; ++m) { const double x = level(c, m), y = level(g, m + l0 + t); sx += x; sy += y; sxx += x * x; syy += y * y; sxy += x * y; }
                const double vx = sxx - sx * sx / k, vy = syy - sy * sy / k;
                const int mc = std::min(c.n - 1, m0 + 8), mg = juce::jlimit(0, g.n - 1, m0 + 8 + l0 + t);
                q[(size_t) (t + around)] = (vx > 1 && vy > 1 ? (sxy - sx * sy / k) / std::sqrt(vx * vy) : 0) + 0.25 * similar(c, mc, g, mg) - 0.012 * std::abs(t);
                if (top < 0 || q[(size_t) (t + around)] > q[(size_t) top]) top = t + around;
            }
            if (top > 0 && top < 2 * around && q[(size_t) top] > 0.55) {
                const double l = q[(size_t) top - 1], mid = q[(size_t) top], r = q[(size_t) top + 1], den = l - 2 * mid + r;
                pick = at + (l0 + top - around + (den < -1e-9 ? juce::jlimit(-0.5, 0.5, 0.5 * (l - r) / den) : 0.0)) * hopS;
                double snap = 0.025;
                for (auto it = std::lower_bound(g.onsetAt.begin(), g.onsetAt.end(), pick - 0.025); it != g.onsetAt.end() && *it <= pick + 0.025; ++it)
                    if (std::abs(*it - pick) <= snap) snap = std::abs(*it - pick);
                for (auto it = std::lower_bound(g.onsetAt.begin(), g.onsetAt.end(), pick - 0.025); it != g.onsetAt.end() && *it <= pick + 0.025; ++it)
                    if (std::abs(*it - pick) <= snap) { pick = *it; break; }
            }
            if (pick < 0 || at <= s0 + 0.005) continue;
            const double previousSrc = anchors.empty() ? s0 : anchors.back().src, previousDst = anchors.empty() ? s0 + (pick - at) : anchors.back().dst;
            if (!anchors.empty()) {
                const double ls = at - previousSrc, ld = pick - previousDst, loose = sustained(c, previousSrc, at);
                if (ls < 0.08 || ld < ls - loose * (1 - 1 / o.stretch) - 0.015 || ld > ls + loose * (o.stretch - 1) + 0.015) continue;
            }
            anchors.push_back({ at, pick }); ++hit; errors += std::abs(pick - want);
        }
        // Un ataque suelto puede engañar: cada uno toma la mediana con sus vecinos, y las diferencias chicas no cuentan.
        if (anchors.size() > 1) {
            std::vector<double> v; for (auto& p : anchors) v.push_back(p.dst - p.src);
            std::vector<double> smooth = v;
            for (size_t k = 0; k < v.size(); ++k) {
                double w[3] = { v[k ? k - 1 : std::min<size_t>(v.size() - 1, 2)], v[k], v[k + 1 < v.size() ? k + 1 : (v.size() > 2 ? v.size() - 3 : 0)] };
                std::sort(w, w + 3); smooth[k] = w[1];
            }
            for (size_t k = 1; k < smooth.size(); ++k) if (std::abs(smooth[k] - smooth[k - 1]) < 0.04) smooth[k] = smooth[k - 1];
            std::vector<pb_point> kept;
            for (size_t k = 0; k < smooth.size(); ++k)
                if (k == 0 || k + 1 == smooth.size() || smooth[k] != smooth[k - 1] || smooth[k] != smooth[k + 1]) kept.push_back({ anchors[k].src, anchors[k].src + smooth[k] });
            anchors = std::move(kept);
        }
        const double base = anchors.empty() ? d : anchors.front().dst - anchors.front().src;
        double c0 = s0 + base;
        const double tailSrc = anchors.empty() ? s0 : anchors.back().src;
        double c1 = (anchors.empty() ? c0 : anchors.back().dst) + (s1 - tailSrc);
        // El final: si la guía sostiene más (o menos), se estira (o acorta) lo sostenido, solo hasta el límite.
        const double ends = last + (c1 - s1);
        double guideEnd = -1e9;
        for (auto [s, e] : g.segments) if (std::abs(e * hopS - ends) < std::abs(guideEnd - ends) && s * hopS < ends) guideEnd = e * hopS;
        const double diff = guideEnd - ends, loose = sustained(c, tailSrc, last);
        if (std::abs(diff) > 0.06 && std::abs(diff) < 1.2) c1 += juce::jlimit(-loose * (1 - 1 / o.stretch), loose * (o.stretch - 1), diff);

        // Con otra cantante el parecido de notas es moderado: pesa mucho cuánto le gana el corrimiento elegido a los demás.
        const double fit = juce::jlimit(0.0, 1.0, (chroma - 0.12) / 0.35), hits = tried ? (double) hit / tried : 0.5;
        const double tight = hit ? juce::jlimit(0.0, 1.0, 1 - errors / hit / 0.12) : 0.3;
        double confidence = 0.4 * fit + 0.35 * juce::jlimit(0.0, 1.0, margin / 0.3) + 0.15 * std::min(1.0, 2 * hits) + 0.1 * tight;
        confidence *= juce::jlimit(0.0, 1.0, (inside - 0.3) / 0.5);
        if (last - first < 0.3) confidence *= 0.8;
        double moved = std::max(std::abs(c0 - s0), std::abs(c1 - s1));
        for (auto& p : anchors) moved = std::max(moved, std::abs(p.dst - p.src));
        if (moved > 0.4) confidence *= 0.9;

        int state = confidence >= o.strict ? PB_PHRASE_MOVED : confidence >= o.strict * 0.6 ? PB_PHRASE_DOUBT : PB_PHRASE_NOMATCH;
        double chromaHere = 0, insideHere = 0; content(c, a, b, g, 0, &chromaHere, &insideHere);
        if (inside < 0.35 && insideHere < 0.35) state = PB_PHRASE_EXTRA;

        // La corrección, a la medida pedida; sin pisar a la anterior.
        auto part100 = [&](double src, double dst) { return src + o.amount * (dst - src); };
        double n0 = part100(s0, c0), n1 = part100(s1, c1);
        for (auto& p : anchors) p.dst = part100(p.src, p.dst);
        if (state == PB_PHRASE_EXTRA || (std::abs(n0 - s0) < 0.035 && std::abs(n1 - s1) < 0.06 && std::all_of(anchors.begin(), anchors.end(), [](const pb_point& p) { return std::abs(p.dst - p.src) < 0.035; }))) {
            n0 = s0; n1 = s1; anchors.clear();
        }
        if (n0 < lastDst) { const double push = lastDst - n0; if (push > 0.15 && state == PB_PHRASE_MOVED) state = PB_PHRASE_DOUBT; n0 += push; if (n1 - n0 < 0.6 * (s1 - s0)) n1 = n0 + 0.6 * (s1 - s0); }
        if (n0 < 0) n0 = 0;
        n1 = std::max(n0 + 0.04, std::min(n1, duration));

        pb_phrase ph { s0, s1, n0, n1, juce::jlimit(0.0, 1.0, confidence), state, (int32_t) out.points.size(), 0 };
        for (auto& p : anchors) if (p.src > s0 + 0.02 && p.src < s1 - 0.02 && p.dst > n0 + 0.02 && p.dst < n1 - 0.02) { out.points.push_back(p); ++ph.point_count; }
        out.phrases.push_back(ph);
        const bool used = state == PB_PHRASE_MOVED || state == PB_PHRASE_DOUBT;
        covered.push_back(used ? std::make_pair(first + (ph.dst_start - ph.src_start), last + (ph.dst_end - ph.src_end)) : std::make_pair(first, last));
        lastDst = state == PB_PHRASE_MOVED ? n1 : std::max(lastDst, s1); lastSrc = s1;
    }

    // Lo que la guía canta y este canal no.
    std::vector<uint8_t> sung((size_t) g.n, 0);
    for (auto [s, e] : covered) for (int m = std::max(0, (int) (s / hopS) - 10); m < g.n && m < (int) (e / hopS) + 10; ++m) sung[(size_t) m] = 1;
    // Con la frase sin mover, lo que canta en su sitio tampoco falta.
    for (auto [a, b] : segs) for (int m = std::max(0, a - 10); m < g.n && m < b + 10; ++m) if (c.n > m && c.active[(size_t) std::min(m, c.n - 1)]) sung[(size_t) m] = 1;
    const int lo = part ? (int) (from / hopS) : 0, hi = part ? std::min(g.n, (int) (to / hopS)) : g.n;
    for (int m = std::max(0, lo); m < hi;) {
        if (!g.active[(size_t) m] || sung[(size_t) m]) { ++m; continue; }
        int k = m; while (k < hi && g.active[(size_t) k] && !sung[(size_t) k]) ++k;
        if (k - m >= 35 && m * hopS < duration) {
            const double s = std::max(0.0, m * hopS - 0.04), e = std::min(duration, k * hopS + 0.06);
            out.phrases.push_back({ s, s, s, e, 1.0, PB_PHRASE_MISSING, 0, 0 });
        }
        m = k;
    }
    std::sort(out.phrases.begin(), out.phrases.end(), [](const pb_phrase& x, const pb_phrase& y) { return x.dst_start < y.dst_start; });
    tick(1);
    return out;
}

// MARK: Relleno

/// Dónde canta `c` algo parecido a lo que la guía canta en [start, end). radius > 0: solo cerca de esos instantes.
inline std::vector<pb_candidate> match(const Features& c, const Features& g, double start, double end, double radius) {
    std::vector<pb_candidate> out;
    const int a = juce::jlimit(0, std::max(0, g.n - 1), (int) (start / hopS)), b = juce::jlimit(a, g.n, (int) std::ceil(end / hopS)), len = b - a;
    if (len < 15 || c.n < len) return out;
    const int lo = radius > 0 ? std::max(0, a - (int) (radius / hopS)) : 0, hi = radius > 0 ? std::min(c.n - len, a + (int) (radius / hopS)) : c.n - len;
    std::vector<std::pair<double, int>> all;
    for (int s = lo; s <= hi; ++s) {
        double sum = 0; int tones = 0, sung = 0, both = 0;
        for (int k = 0; k < len; ++k) {
            const bool guide = g.active[(size_t) (a + k)], mine = c.active[(size_t) (s + k)];
            sung += guide; both += guide && mine;
            if (guide && g.tonal[(size_t) (a + k)]) { ++tones; sum += mine ? similar(g, a + k, c, s + k) : -0.3; }
        }
        if (!sung || both < sung * 3 / 4) continue;
        // La forma del nivel afina el instante.
        const double q = 0.7 * sum / std::max(1, tones) + 0.3 * content(g, a, b, c, s - a);
        all.push_back({ q, s });
    }
    std::sort(all.rbegin(), all.rend());
    for (auto [q, s] : all) {
        if (q < 0.3 || out.size() >= 8) break;
        bool apart = true; for (auto& o : out) apart &= std::abs(o.start - s * hopS) >= len * hopS * 0.7;
        if (apart) out.push_back({ s * hopS, s * hopS + (end - start), juce::jlimit(0.0, 1.0, q) });
    }
    return out;
}

// MARK: Render

/// Un trozo del resultado. Dos iguales dan las mismas muestras, así que al editar solo se rehacen los que cambian.
struct Piece {
    int64_t a = 0, b = 0, c = 0, d = 0; // [a, b) del audio de origen en [c, d) del resultado
    std::vector<std::pair<int64_t, int64_t>> points; // (origen, destino) internos
    const juce::AudioBuffer<float>* from = nullptr;
    bool gap = false, mute = false, over = false;    // over: se suma encima (relleno)
    float gain = 1; int fadeIn = 0, fadeOut = 0;
    bool operator==(const Piece& o) const {
        return a == o.a && b == o.b && c == o.c && d == o.d && points == o.points && from == o.from && gap == o.gap && mute == o.mute && over == o.over
               && gain == o.gain && fadeIn == o.fadeIn && fadeOut == o.fadeOut;
    }
};

/// Muestras que no se estiran: ataques y consonantes. Un marco de 5 ms.
inline std::vector<uint8_t> rigid(const juce::AudioBuffer<float>& x, double rate) {
    const int hop = std::max(1, (int) (rate * 0.005)), n = x.getNumSamples() / hop + 1;
    std::vector<float> all((size_t) n), high((size_t) n);
    const float* v = x.getReadPointer(0);
    float prev = 0;
    for (int m = 0; m < n; ++m) {
        double e = 1e-12, h = 1e-12;
        for (int i = m * hop; i < (m + 1) * hop && i < x.getNumSamples(); ++i) { const float s = v[i], d = s - prev; prev = s; e += (double) s * s; h += (double) d * d; }
        all[(size_t) m] = (float) std::sqrt(e / hop); high[(size_t) m] = (float) std::sqrt(h / hop);
    }
    const float top = percentile(all, 0.95);
    std::vector<uint8_t> out((size_t) n, 0);
    auto mark = [&](int from, int to) { for (int k = std::max(0, from); k < std::min(n, to); ++k) out[(size_t) k] = 1; };
    for (int m = 6; m < n; ++m) {
        if (all[(size_t) m] > 0.03f * top && all[(size_t) m] > 2.2f * (all[(size_t) m - 4] + 0.01f * top)) mark(m - 6, m + 14); // ataque
        if (all[(size_t) m] > 0.015f * top && high[(size_t) m] > 0.5f * all[(size_t) m]) mark(m - 2, m + 3);             // consonante o aire
    }
    return out;
}

/// El mapa de una frase con lo estirable repartido en lo sostenido.
inline std::vector<std::pair<int64_t, int64_t>> spread(const Piece& p, const std::vector<uint8_t>& stiff, int hop) {
    std::vector<std::pair<int64_t, int64_t>> in { { p.a, p.c } }, out { { p.a, p.c } };
    in.insert(in.end(), p.points.begin(), p.points.end()); in.push_back({ p.b, p.d });
    for (size_t i = 1; i < in.size(); ++i) {
        const auto [s0, t0] = in[i - 1]; const auto [s1, t1] = in[i];
        const int64_t ls = s1 - s0, lt = t1 - t0;
        if (ls != lt && ls > 0) {
            auto isStiff = [&](int64_t s) { const auto k = s / hop; return k >= 0 && k < (int64_t) stiff.size() && stiff[(size_t) k]; };
            int64_t hard = 0;
            for (int64_t s = s0; s < s1; s += hop) if (isStiff(s)) hard += std::min<int64_t>(hop, s1 - s);
            const int64_t soft = ls - hard;
            if (soft > ls / 10 && lt > hard + soft / 4) {
                const double ratio = (double) (lt - hard) / (double) soft;
                double at = (double) t0; bool was = isStiff(s0);
                for (int64_t s = s0; s < s1; s += hop) {
                    const bool now = isStiff(s);
                    if (now != was) { out.push_back({ s, (int64_t) std::llround(at) }); was = now; }
                    at += (double) std::min<int64_t>(hop, s1 - s) * (now ? 1.0 : ratio);
                }
            }
        }
        out.push_back({ s1, t1 });
    }
    return out;
}

/// Escribe en out[canal][0..d-c) el trozo, sin ganancia ni fundidos.
inline void synth(const Piece& p, const std::vector<uint8_t>* stiff, double rate, juce::AudioBuffer<float>& out) {
    const int64_t len = p.d - p.c, m = p.b - p.a, total = p.from->getNumSamples();
    const int channels = out.getNumChannels();
    out.clear();
    auto in = [&](int c) { return p.from->getReadPointer(std::min(c, p.from->getNumChannels() - 1)); };
    auto copy = [&](int64_t at, int64_t src, int64_t n) {
        const int64_t lo = juce::jlimit<int64_t>(0, n, -src), hi = juce::jlimit<int64_t>(lo, n, total - src);
        for (int c = 0; c < channels; ++c) if (hi > lo) juce::FloatVectorOperations::copy(out.getWritePointer(c, (int) (at + lo)), in(c) + src + lo, (int) (hi - lo));
    };
    if (len <= 0) return;
    if (len == m && p.points.empty()) { copy(0, p.a, len); return; }
    if (p.gap) { // pausa que se acorta o alarga: principio y final de la original, unidos a la mitad
        if (m <= 0) return;
        const int64_t k = std::max<int64_t>(1, std::min<int64_t>({ (int64_t) (rate * 0.02), m, len })), from = (len - k) / 2;
        for (int c = 0; c < channels; ++c) {
            const float* x = in(c); float* y = out.getWritePointer(c);
            for (int64_t t = 0; t < len; ++t) {
                const int64_t head = p.a + t % m, tail = p.b - 1 - (len - 1 - t) % m;
                const float w = t < from ? 0.0f : t >= from + k ? 1.0f : (float) (t - from) / (float) k;
                const float h = head >= 0 && head < total ? x[head] : 0.0f, q = tail >= 0 && tail < total ? x[tail] : 0.0f;
                y[t] = h + (q - h) * w;
            }
        }
        return;
    }
    static const std::vector<uint8_t> none;
    const int stiffHop = std::max(1, (int) (rate * 0.005));
    const auto map = spread(p, stiff ? *stiff : none, stiffHop);
    const int hop = std::max(16, (int) (rate * 0.01)), size = 2 * hop, radius = std::max(4, (int) (rate * 0.008));
    size_t seg = 1;
    auto where = [&](int64_t t) { // instante del origen para la muestra t del resultado
        const int64_t at = p.c + t;
        while (seg + 1 < map.size() && at > map[seg].second) ++seg;
        while (seg > 1 && at < map[seg - 1].second) --seg;
        const auto [s0, t0] = map[seg - 1]; const auto [s1, t1] = map[seg];
        return t1 > t0 ? s0 + (double) (at - t0) * (double) (s1 - s0) / (double) (t1 - t0) : (double) s0;
    };
    std::vector<float> win((size_t) size), sum((size_t) len, 0.0f);
    for (int i = 0; i < size; ++i) win[(size_t) i] = 0.5f - 0.5f * (float) std::cos(6.283185307 * i / size);
    const float* x = in(0);
    auto get = [&](int64_t i) { return i >= 0 && i < total ? x[i] : 0.0f; };
    int64_t previous = p.a - 2 * hop;
    for (int64_t at = -hop; at < len; at += hop) {
        const int64_t target = (int64_t) std::llround(where(at + hop)) - hop, natural = previous + hop;
        int64_t pos = natural;
        if (at > -hop && std::abs(natural - target) > radius / 2) {
            double top = -1e30;
            for (int64_t cand = target - radius; cand <= target + radius; ++cand) {
                double xy = 0, yy = 1e-9;
                for (int i = 0; i < hop; i += 2) { const float y = get(cand + i); xy += (double) get(natural + i) * y; yy += (double) y * y; }
                const double q = xy / std::sqrt(yy);
                if (q > top) { top = q; pos = cand; }
            }
        } else if (at == -hop) pos = target;
        previous = pos;
        for (int i = 0; i < size; ++i) {
            const int64_t o = at + i, s = pos + i;
            if (o < 0 || o >= len) continue;
            sum[(size_t) o] += win[(size_t) i];
            if (s >= 0 && s < total) for (int c = 0; c < channels; ++c) out.getWritePointer(c)[o] += in(c)[s] * win[(size_t) i];
        }
    }
    for (int c = 0; c < channels; ++c) { float* y = out.getWritePointer(c); for (int64_t t = 0; t < len; ++t) if (sum[(size_t) t] > 1e-4f) y[t] /= sum[(size_t) t]; }
    // Los bordes, pegados al origen: así empalma con las pausas de al lado.
    const int64_t edge = std::min<int64_t>((int64_t) (rate * 0.006), len / 4);
    for (int c = 0; c < channels; ++c) {
        float* y = out.getWritePointer(c); const float* r = in(c);
        auto own = [&](int64_t i) { return i >= 0 && i < total ? r[i] : 0.0f; };
        for (int64_t t = 0; t < edge; ++t) {
            const float w = (float) t / (float) edge;
            y[t] = own(p.a + t) * (1 - w) + y[t] * w;
            y[len - 1 - t] = own(p.b - 1 - t) * (1 - w) + y[len - 1 - t] * w;
        }
    }
}

/// Las piezas que cubren [0, n): frases propias, las pausas entre ellas y, encima, los rellenos.
inline std::vector<Piece> layout(const juce::AudioBuffer<float>& base, double rate, const pb_clip* clips, int count, const pb_point* points,
                                 const std::function<const juce::AudioBuffer<float>*(int)>& other) {
    const int64_t n = base.getNumSamples();
    auto at = [&](double s) { return (int64_t) std::llround(juce::jlimit(-1e5, 1e6, std::isfinite(s) ? s : 0.0) * rate); };
    std::vector<Piece> own, over;
    for (int i = 0; i < count; ++i) {
        const auto& k = clips[i];
        Piece p;
        p.from = k.from_id < 0 ? &base : other(k.from_id);
        if (!p.from) continue;
        const int64_t total = p.from->getNumSamples();
        p.a = juce::jlimit<int64_t>(0, total, at(k.src_start)); p.b = juce::jlimit<int64_t>(p.a, total, at(k.src_end));
        p.c = juce::jlimit<int64_t>(0, n, at(k.dst_start)); p.d = juce::jlimit<int64_t>(p.c, n, at(k.dst_end));
        if (p.b <= p.a || p.d <= p.c) continue;
        for (int q = 0; q < k.point_count; ++q) {
            const auto& pt = points[k.point_first + q];
            const int64_t s = at(pt.src), t = at(pt.dst);
            const int64_t ls = p.points.empty() ? p.a : p.points.back().first, lt = p.points.empty() ? p.c : p.points.back().second;
            if (s > ls && s < p.b && t > lt && t < p.d) p.points.push_back({ s, t });
        }
        p.over = k.over != 0; p.mute = k.mute != 0;
        p.gain = (float) std::pow(10.0, juce::jlimit(-60.0, 24.0, std::isfinite(k.gain_db) ? k.gain_db : 0.0) / 20);
        p.fadeIn = (int) std::max<int64_t>(0, at(k.fade_in_ms / 1000)); p.fadeOut = (int) std::max<int64_t>(0, at(k.fade_out_ms / 1000));
        (p.over ? over : own).push_back(std::move(p));
    }
    std::stable_sort(own.begin(), own.end(), [](const Piece& x, const Piece& y) { return x.a < y.a; });
    std::vector<Piece> out;
    int64_t src = 0, dst = 0;
    auto gap = [&](int64_t a, int64_t b, int64_t c, int64_t d) {
        if (d <= c) return;
        Piece g; g.gap = true; g.from = &base; g.a = a; g.b = std::max(a, b); g.c = c; g.d = d; out.push_back(std::move(g));
    };
    for (auto& p : own) {
        gap(src, p.a, dst, p.c);
        src = std::max(src, p.b); dst = std::max(dst, p.d);
        out.push_back(std::move(p));
    }
    gap(src, n, dst, n);
    for (auto& p : over) out.push_back(std::move(p));
    return out;
}

/// Rehace en `y` solo lo que cambió respecto de `before`. y ya trae el resultado anterior (o el original si before está vacío).
inline void render(juce::AudioBuffer<float>& y, const juce::AudioBuffer<float>& base, double rate, const std::vector<Piece>& now,
                   const std::vector<Piece>& before, const std::vector<uint8_t>& stiff) {
    const int64_t n = y.getNumSamples();
    std::vector<std::pair<int64_t, int64_t>> dirty;
    auto has = [](const std::vector<Piece>& v, const Piece& p) { return std::find(v.begin(), v.end(), p) != v.end(); };
    const bool fresh = before.empty();
    for (auto& p : now) if (!has(before, p) && !(fresh && p.gap && p.a == p.c && p.b == p.d)) dirty.push_back({ p.c, p.d });
    for (auto& p : before) if (!has(now, p)) dirty.push_back({ p.c, p.d });
    if (dirty.empty()) return;
    // Lo sucio crece hasta cubrir piezas enteras (también las que se pisan).
    for (bool grew = true; grew;) {
        grew = false;
        for (auto& p : now) for (auto& r : dirty) if (p.c < r.second && p.d > r.first && (p.c < r.first || p.d > r.second)) { r = { std::min(r.first, p.c), std::max(r.second, p.d) }; grew = true; }
    }
    auto touched = [&](const Piece& p) { for (auto& r : dirty) if (p.c < r.second && p.d > r.first) return true; return false; };
    for (auto& r : dirty) for (int c = 0; c < y.getNumChannels(); ++c)
        if (r.second > r.first) y.clear(c, (int) r.first, (int) (std::min(r.second, n) - r.first));
    juce::AudioBuffer<float> piece;
    int64_t written = 0; // hasta dónde llegan las piezas propias ya puestas
    for (auto& p : now) {
        const bool overlap = !p.over && p.c < written;
        if (!p.over) written = std::max(written, p.d);
        if (!touched(p)) continue;
        const int len = (int) (p.d - p.c);
        piece.setSize(y.getNumChannels(), len, false, false, true);
        synth(p, p.from == &base ? &stiff : nullptr, rate, piece);
        const int edge = std::min((int) (rate * 0.01), len / 2);
        const int in = std::min(len, p.mute ? edge : std::max(p.fadeIn, overlap ? edge : 0)), out = std::min(len, p.mute ? edge : p.fadeOut);
        for (int c = 0; c < y.getNumChannels(); ++c) {
            float* v = piece.getWritePointer(c); float* to = y.getWritePointer(c, (int) p.c);
            if (p.mute) { // baja a cero y vuelve, sin clic
                for (int i = 0; i < len; ++i) { const float k = i < in ? 1.0f - (float) i / (float) in : i >= len - out ? 1.0f - (float) (len - 1 - i) / (float) out : 0.0f; to[i] = v[i] * k; }
                continue;
            }
            if (p.gain != 1) juce::FloatVectorOperations::multiply(v, p.gain, len);
            if (p.over) {
                for (int i = 0; i < in; ++i) v[i] *= (float) i / (float) in;
                for (int i = 0; i < out; ++i) v[len - 1 - i] *= (float) i / (float) out;
                juce::FloatVectorOperations::add(to, v, len);
            } else {
                for (int i = 0; i < in; ++i) v[i] = to[i] + (v[i] - to[i]) * (float) i / (float) in;
                juce::FloatVectorOperations::copy(to, v, len);
            }
        }
    }
}

} // namespace pb::phr
