#pragma once
#include "pipobox.h"
#include <algorithm>
#include <cmath>
#include <vector>

namespace pb {

/// Respiraciones: ruido sin altura, bastante más bajo que la voz, sobre el fondo, de 60 a 1500 ms y cerca de una frase.
inline std::vector<pb_breath> detectBreaths(const std::vector<float>& x, double rate) {
    const int hop = (int) std::lround(rate / 100), n = hop > 0 ? (int) (x.size() / (size_t) hop) : 0;
    if (n < 20) return {};
    struct Frame { float dB = -100, high = 0, sibilant = 0, periodic = 0; };
    std::vector<Frame> f((size_t) n);

    // Energía total (sin retumbe), sobre 1,5 kHz y sobre 5 kHz. Dos polos por corte.
    struct HighPass { float r, x1 = 0, y1 = 0; float run(float v) { y1 = 0.5f * (1 + r) * (v - x1) + r * y1; x1 = v; return y1; } };
    auto at = [rate](double hz) { return HighPass { (float) std::exp(-6.283185307 * std::min(hz, rate * 0.4) / rate) }; };
    HighPass rumble = at(90), mid[] = { at(1500), at(1500) }, top[] = { at(5000), at(5000) };
    // Para la altura alcanzan unas 8000 muestras por segundo.
    const int step = std::max(1, (int) (rate / 8000)); const double low = rate / step;
    std::vector<float> d; d.reserve(x.size() / (size_t) step + 1);
    float sum = 0, lp = 0; int filled = 0;
    const float smooth = (float) (1 - std::exp(-6.283185307 * 1500 / rate));
    for (int i = 0; i < n; ++i) {
        double all = 0, m = 0, t = 0;
        for (int k = 0; k < hop; ++k) {
            const float v = rumble.run(x[(size_t) (i * hop + k)]), a = mid[1].run(mid[0].run(v)), b = top[1].run(top[0].run(v));
            all += (double) v * v; m += (double) a * a; t += (double) b * b;
            lp += smooth * (v - lp); sum += lp;
            if (++filled == step) { d.push_back(sum / (float) step); sum = 0; filled = 0; }
        }
        auto& o = f[(size_t) i];
        o.dB = std::max(-100.0f, (float) (10 * std::log10(all / hop + 1e-20)));
        o.high = (float) std::min(1.0, m / (all + 1e-20)); o.sibilant = (float) std::min(1.0, t / (all + 1e-20));
    }

    // Nivel de voz y ruido de fondo del propio canal.
    std::vector<float> levels;
    for (auto& o : f) if (o.dB > -90) levels.push_back(o.dB);
    if (levels.size() < 10) return {};
    std::sort(levels.begin(), levels.end());
    const float voice = levels[levels.size() * 9 / 10], floor = levels[levels.size() / 20];
    const float quietest = std::max(voice - 48, std::min(floor + 6, voice - 30));

    // Periodicidad: el mejor pico de la autocorrelación normalizada entre 70 y 800 Hz, en 30 ms.
    const int win = (int) (0.030 * low), from = std::max(2, (int) (low / 800)), to = (int) (low / 70);
    std::vector<float> r((size_t) to + 2);
    for (int i = 0; i < n; ++i) {
        auto& o = f[(size_t) i];
        if (o.dB <= quietest) continue;
        const long long start = std::max<long long>(0, (long long) ((i + 0.5) * hop / step) - win / 2);
        if (start + win + to + 1 >= (long long) d.size()) continue;
        const float* s = d.data() + start;
        for (int lag = from - 1; lag <= to + 1; ++lag) {
            double xy = 0, xx = 1e-12, yy = 1e-12;
            for (int k = 0; k < win; ++k) { xy += (double) s[k] * s[k + lag]; xx += (double) s[k] * s[k]; yy += (double) s[k + lag] * s[k + lag]; }
            r[(size_t) lag] = (float) (xy / std::sqrt(xx * yy));
        }
        for (int lag = from; lag <= to; ++lag) // solo máximos locales: el ruido filtrado se parece a sí mismo a retardos cortos
            if (r[(size_t) lag] > r[(size_t) lag - 1] && r[(size_t) lag] >= r[(size_t) lag + 1]) o.periodic = std::max(o.periodic, r[(size_t) lag]);
    }

    auto sung = [&](int i) { const auto& o = f[(size_t) i]; return o.dB > voice - 18 && o.periodic > 0.6f; };
    auto breathy = [&](int i) { const auto& o = f[(size_t) i]; return o.dB > quietest && o.dB < voice - 8 && o.periodic < 0.55f && o.high > 0.08f; };
    auto clamp = [](float v) { return std::max(0.0f, std::min(1.0f, v)); };
    std::vector<pb_breath> out;
    for (int a = 0; a < n;) {
        if (!breathy(a)) { ++a; continue; }
        int b = a + 1;
        for (int gap = 0, i = b; i < n && gap <= 3; ++i) { if (breathy(i)) { b = i + 1; gap = 0; } else if (sung(i)) break; else ++gap; }
        const int length = b - a;
        float level = 0, periodic = 0, high = 0, sibilant = 0;
        for (int i = a; i < b; ++i) { const auto& o = f[(size_t) i]; level += o.dB; periodic += o.periodic; high += o.high; sibilant += o.sibilant; }
        level /= (float) length; periodic /= (float) length; high /= (float) length; sibilant /= (float) length;
        // Distancia a la voz cantada, hacia adelante y hacia atrás (en marcos).
        int after = 1000, before = 1000;
        for (int i = b; i < std::min(n, b + 150); ++i) if (sung(i)) { after = i - b; break; }
        for (int i = a - 1; i >= std::max(0, a - 150); --i) if (sung(i)) { before = a - 1 - i; break; }
        const int near = std::min(after, before);
        // Una consonante es corta y va pegada a la vocal; una ese además es casi toda agudos.
        const bool glued = near <= 4;
        const bool consonant = (glued && length < 22) || sibilant > 0.55f;
        if (length >= 6 && length <= 150 && near < 150 && !consonant) {
            const float quiet = clamp((voice - 8 - level) / 10), noisy = clamp((0.55f - periodic) / 0.3f);
            const float airy = clamp((high - 0.08f) / 0.3f) * clamp((0.55f - sibilant) / 0.25f);
            const float lasting = clamp((float) (length - 6) / 14) * clamp((float) (100 - std::min(length, 90)) / 30); // de 0,9 s en adelante no baja más
            const float placed = clamp((float) (150 - after) / 100) * 0.7f + clamp((float) (150 - before) / 100) * 0.3f;
            const float apart = glued ? 0.0f : 1.0f;
            const float clarity = clamp(0.2f * quiet + 0.2f * noisy + 0.15f * airy + 0.2f * lasting + 0.15f * placed + 0.1f * apart);
            if (clarity >= 0.4f) out.push_back({ a * hop / rate, b * hop / rate, clarity, level });
        }
        a = b;
    }
    return out;
}

} // namespace pb
