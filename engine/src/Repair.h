#pragma once
#include "cleanup.h"
#include <juce_dsp/juce_dsp.h>
#include <functional>
#include <vector>

namespace pb {

/// Avance de 0 a 1. Lanza una excepción para cancelar.
using Step = std::function<void(double)>;

namespace declick {
constexpr int order = 32, longest = 200, block = 2048, context = 256, sub = 128;

/// Predicción lineal de s[0..n): a[0] = 1 y el error es la suma de a[k]·x[i−k].
inline bool fit(const float* s, int n, double* a) {
    double r[order + 1] {};
    std::vector<float> w((size_t) n);
    for (int i = 0; i < n; ++i) w[(size_t) i] = s[i] * (0.54f - 0.46f * std::cos(6.2831853f * ((float) i + 0.5f) / (float) n));
    for (int k = 0; k <= order; ++k) { double v = 0; for (int i = k; i < n; ++i) v += (double) w[(size_t) i] * w[(size_t) (i - k)]; r[k] = v; }
    if (!(r[0] > 1e-9)) return false;
    double error = r[0] * (1 + 1e-6), old[order + 1];
    std::fill(a, a + order + 1, 0.0); a[0] = 1;
    for (int i = 1; i <= order; ++i) {
        double v = r[i]; for (int j = 1; j < i; ++j) v += a[j] * r[i - j];
        const double k = -v / error;
        std::copy(a, a + order + 1, old);
        for (int j = 1; j < i; ++j) a[j] = old[j] + k * old[i - j];
        a[i] = k; error *= 1 - k * k;
        if (!(error > 0)) return false;
    }
    return true;
}

/// Rellena x[from, to) por mínimos cuadrados: el que deja el error de predicción más chico (Cholesky en banda).
inline void interpolate(float* x, int n, int from, int to, const double* a) {
    const int m = to - from;
    double c[order + 1] {};
    for (int k = 0; k <= order; ++k) for (int j = 0; j + k <= order; ++j) c[k] += a[j] * a[j + k];
    std::vector<double> L((size_t) m * (order + 1), 0.0), y((size_t) m);
    auto at = [&](int i, int j) -> double& { return L[(size_t) i * (order + 1) + (size_t) (i - j)]; };
    for (int i = 0; i < m; ++i) {
        for (int j = std::max(0, i - order); j <= i; ++j) {
            double v = c[i - j] * (i == j ? 1 + 1e-9 : 1.0);
            for (int k = std::max(0, i - order); k < j; ++k) v -= at(i, k) * at(j, k);
            at(i, j) = i == j ? std::sqrt(std::max(v, 1e-12)) : v / at(j, j);
        }
        double v = 0;
        for (int k = -order; k <= order; ++k) { const int j = from + i + k; if ((j < from || j >= to) && j >= 0 && j < n) v -= c[std::abs(k)] * x[j]; }
        for (int k = std::max(0, i - order); k < i; ++k) v -= at(i, k) * y[(size_t) k];
        y[(size_t) i] = v / at(i, i);
    }
    for (int i = m - 1; i >= 0; --i) {
        double v = y[(size_t) i];
        for (int k = i + 1; k < std::min(m, i + order + 1); ++k) v -= at(k, i) * x[from + k];
        x[from + i] = (float) (v / at(i, i));
    }
}

inline float median(std::vector<float> v) { std::nth_element(v.begin(), v.begin() + (long) v.size() / 2, v.end()); return v[v.size() / 2]; }

/// Una pasada por un bloque: busca errores de predicción muy por encima de lo que hay alrededor y los rellena.
inline void repair(float* x, int n, int start, float threshold, std::vector<char>& marked) {
    const int a0 = std::max(0, start - context), b0 = std::min(n, start + block + context), len = b0 - a0;
    if (len < 4 * order) return;
    double a[order + 1];
    if (!fit(x + a0, len, a)) return;
    // Error hacia adelante y hacia atrás: el menor de los dos cae justo sobre el defecto, sin la cola del filtro.
    std::vector<float> e((size_t) len);
    for (int i = 0; i < len; ++i) {
        double f = 0, g = 0; const int at = a0 + i;
        for (int k = 0; k <= order; ++k) { f += a[k] * (at - k >= 0 ? x[at - k] : 0.0f); g += a[k] * (at + k < n ? x[at + k] : 0.0f); }
        e[(size_t) i] = (float) std::min(std::abs(f), std::abs(g));
    }
    const int subs = (len + sub - 1) / sub;
    std::vector<float> med((size_t) subs);
    for (int j = 0; j < subs; ++j) med[(size_t) j] = median({ e.begin() + j * sub, e.begin() + std::min(len, (j + 1) * sub) }) / 0.6745f;
    // El nivel de cada lado, sin contar lo que sobresale; vale el más alto, así un ataque no pasa por clic.
    auto sigma = [&](int i) {
        const int j = i / sub;
        float before = 1e9f, after = 1e9f;
        for (int k = 0; k < 3; ++k) { before = std::min(before, med[(size_t) std::max(0, j - k)]); after = std::min(after, med[(size_t) std::min(subs - 1, j + k)]); }
        return std::max({ before, after, 2e-4f });
    };
    for (int i = std::max(0, start - a0); i < std::min(len, start + block - a0);) {
        const float s = sigma(i);
        if (!(e[(size_t) i] > threshold * s)) { ++i; continue; }
        int first = i, last = i; float peak = 0;
        for (int j = i; j < len && j - last <= 24; ++j) if (e[(size_t) j] > threshold * s * 0.7f) { last = j; peak = std::max(peak, e[(size_t) j]); }
        i = last + 1;
        if (last - first + 1 > longest) continue;
        // Los pulsos de la garganta también sobresalen, pero se repiten: se exige el doble que los vecinos.
        std::vector<float> near;
        for (int j = std::max(0, first - 10 * sub); j + sub <= std::min(len, last + 10 * sub); j += sub)
            if (j + sub <= first - 48 || j > last + 48) near.push_back(*std::max_element(e.begin() + j, e.begin() + j + sub));
        if (near.size() > 3) { std::nth_element(near.begin(), near.begin() + 2, near.end(), std::greater<float>()); if (peak < 1.8f * near[2]) continue; }
        while (first > 0 && i - first <= longest && e[(size_t) first - 1] > 3 * s) --first;
        while (last + 1 < len && last - first < longest && e[(size_t) last + 1] > 3 * s) ++last;
        const int from = std::max(order, a0 + first - 2), to = std::min(n - order, a0 + last + 3);
        if (to <= from) continue;
        std::vector<float> was(x + from, x + to);
        interpolate(x, n, from, to, a);
        float moved = 0; for (int k = from; k < to; ++k) moved = std::max(moved, std::abs(x[k] - was[(size_t) (k - from)]));
        if (moved < 0.6f * threshold * s) std::copy(was.begin(), was.end(), x + from); // no era un defecto
        else std::fill(marked.begin() + from, marked.begin() + to, 1);
    }
}
} // namespace declick

/// Repara clics (de una a unas 200 muestras, también agrupados) y devuelve cuántos.
inline int removeClicks(juce::AudioBuffer<float>& audio, double, double sensitivity, const Step& step) {
    const int n = audio.getNumSamples();
    const float threshold = (float) (16 * std::pow(0.45, sensitivity / 100)); // en desvíos del error: 16 a 7
    std::vector<char> marked((size_t) n, 0);
    for (int c = 0; c < audio.getNumChannels(); ++c) {
        auto* x = audio.getWritePointer(c);
        for (int pass = 0; pass < 2; ++pass) // la segunda, con la predicción ya limpia, encuentra lo que quedaba tapado
            for (int at = 0; at < n; at += declick::block) {
                if (at % (declick::block * 64) == 0) step((c + (pass + (double) at / n) / 2) / audio.getNumChannels());
                declick::repair(x, n, at, threshold, marked);
            }
    }
    int clicks = 0;
    for (int i = 0, last = -1000; i < n; ++i) if (marked[(size_t) i]) { if (i - last > 24) ++clicks; last = i; }
    return clicks;
}

/// Cuánto tarda en llegar `ref` a `mic`, en muestras: el pico de la respuesta estimada entre los dos,
/// pesando más los tramos donde `mic` está bajo (ahí domina la filtración).
inline int bleedDelay(const std::vector<float>& mic, const std::vector<float>& ref, double rate, const Step& step) {
    using C = juce::dsp::Complex<float>;
    constexpr int order = 15, size = 1 << order, frame = size / 2;
    const juce::dsp::FFT fft(order);
    const int n = (int) mic.size();
    std::vector<C> a(size), b(size), A(size), B(size), cross(size);
    std::vector<double> power(size, 0.0);
    for (int at = 0; at < n; at += frame / 2) {
        step((double) at / n);
        double er = 0, em = 0;
        for (int i = 0; i < size; ++i) {
            const float r = i < frame && at + i < n ? ref[(size_t) (at + i)] : 0.0f;
            const float m = i < frame && at + i < n ? mic[(size_t) (at + i)] : 0.0f;
            a[(size_t) i] = r; b[(size_t) i] = m; er += (double) r * r; em += (double) m * m;
        }
        if (er / frame < 1e-6) continue;
        fft.perform(a.data(), A.data(), false); fft.perform(b.data(), B.data(), false);
        const float w = (float) (1.0 / (em / frame + 1e-4));
        for (int k = 0; k < size; ++k) { cross[(size_t) k] += B[(size_t) k] * std::conj(A[(size_t) k]) * w; power[(size_t) k] += (double) std::norm(A[(size_t) k]) * w; }
    }
    double mean = 0; for (double p : power) mean += p / size;
    if (!(mean > 0)) return 0;
    for (int k = 0; k < size; ++k) cross[(size_t) k] /= (float) (power[(size_t) k] + 0.01 * mean);
    fft.perform(cross.data(), A.data(), true);
    int best = 0; float top = 0;
    for (int lag = -(int) (0.01 * rate); lag <= std::min(frame - 1, (int) (0.1 * rate)); ++lag) {
        const float v = std::abs(A[(size_t) ((lag + size) % size)].real());
        if (v > top) { top = v; best = lag; }
    }
    return best;
}

/// Lo que la resta no alcanza (cola de sala, desajustes): baja en cada banda lo que todavía sigue a la referencia.
/// Wiener con decisión dirigida (sin gorgoteo), piso de −12 dB y, donde hay voz, ganancia casi 1.
inline void suppressResidual(float* x, int n, const std::vector<float>& ref, const std::vector<char>& dom, int blockSize, double rate, float share) {
    const int order = juce::jlimit(8, 12, (int) std::lround(std::log2(0.0213 * rate))), size = 1 << order, hop = size / 4, bins = size / 2 + 1;
    const juce::dsp::FFT fft(order);
    std::vector<float> window((size_t) size), E((size_t) size * 2), R((size_t) size * 2), tail((size_t) bins, 0.0f), out((size_t) n, 0.0f), gain((size_t) bins), smooth((size_t) bins), clean((size_t) bins, 0.0f);
    for (int i = 0; i < size; ++i) window[(size_t) i] = 0.5f - 0.5f * std::cos(juce::MathConstants<float>::twoPi * (float) i / (float) size);
    auto load = [&](std::vector<float>& to, const float* from, int at) {
        std::fill(to.begin(), to.end(), 0.0f);
        for (int i = 0; i < size; ++i) if (at + i >= 0 && at + i < n) to[(size_t) i] = from[at + i] * window[(size_t) i];
        fft.performRealOnlyForwardTransform(to.data(), true);
    };
    auto power = [](const std::vector<float>& v, int b) { return v[(size_t) (2 * b)] * v[(size_t) (2 * b)] + v[(size_t) (2 * b + 1)] * v[(size_t) (2 * b + 1)]; };
    auto dominated = [&](int at) { const int k = juce::jlimit(0, (int) dom.size() - 1, (at + size / 2) / blockSize); return dom[(size_t) k] != 0; };
    // Primero, cuánto queda por unidad de referencia en cada banda, donde manda la filtración.
    std::vector<std::vector<float>> seen((size_t) bins);
    for (int at = -size + hop; at < n; at += hop) {
        load(E, x, at); load(R, ref.data(), at);
        const bool use = dominated(at);
        for (int b = 0; b < bins; ++b) {
            tail[(size_t) b] = std::max(power(R, b), 0.6f * tail[(size_t) b]);
            if (use && tail[(size_t) b] > 1e-7f) seen[(size_t) b].push_back(power(E, b) / tail[(size_t) b]);
        }
    }
    std::vector<float> leak((size_t) bins, 0.0f);
    for (int b = 0; b < bins; ++b) if (auto& v = seen[(size_t) b]; v.size() > 20) { std::nth_element(v.begin(), v.begin() + (long) v.size() / 3, v.end()); leak[(size_t) b] = 2.2f * v[v.size() / 3]; }
    std::fill(tail.begin(), tail.end(), 0.0f);
    for (int at = -size + hop; at < n; at += hop) {
        load(E, x, at); load(R, ref.data(), at);
        for (int b = 0; b < bins; ++b) {
            tail[(size_t) b] = std::max(power(R, b), 0.6f * tail[(size_t) b]);
            const float noise = std::min(leak[(size_t) b], 4.0f) * tail[(size_t) b] + 1e-12f, ratio = power(E, b) / noise;
            const float prior = 0.92f * clean[(size_t) b] / noise + 0.08f * std::max(0.0f, ratio - 1);
            gain[(size_t) b] = std::max(0.25f, prior / (1 + prior));
            clean[(size_t) b] = gain[(size_t) b] * gain[(size_t) b] * power(E, b);
        }
        for (int b = 0; b < bins; ++b) smooth[(size_t) b] = 0.25f * gain[(size_t) std::max(0, b - 1)] + 0.5f * gain[(size_t) b] + 0.25f * gain[(size_t) std::min(bins - 1, b + 1)];
        for (int i = 0; i < size; ++i) { // solo lo que se quita, con su espejo
            const int b = i <= size / 2 ? i : size - i; const float g = 1 - smooth[(size_t) b];
            if (i <= size / 2) { E[(size_t) (2 * i)] *= g; E[(size_t) (2 * i + 1)] *= g; } else { E[(size_t) (2 * i)] = E[(size_t) (2 * b)]; E[(size_t) (2 * i + 1)] = -E[(size_t) (2 * b + 1)]; }
        }
        fft.performRealOnlyInverseTransform(E.data());
        for (int i = 0; i < size; ++i) if (at + i >= 0 && at + i < n) out[(size_t) (at + i)] += E[(size_t) i] * window[(size_t) i] / 1.5f;
    }
    for (int i = 0; i < n; ++i) x[i] -= share * out[(size_t) i];
}

/// Resta de cada lado lo que se coló de `source` (mono, a la frecuencia del canal). Devuelve cuántos dB bajaron
/// los tramos donde domina la filtración. Si `source` no explica nada de ellos, no toca el audio.
inline double removeBleed(juce::AudioBuffer<float>& audio, const std::vector<float>& source, double rate, double amount, const Step& step) {
    const int n = audio.getNumSamples(), channels = audio.getNumChannels(), block = std::max(1, (int) (rate / 100)), blocks = (n + block - 1) / block;
    std::vector<float> mic(audio.getReadPointer(0), audio.getReadPointer(0) + n);
    if (channels == 2) for (int i = 0; i < n; ++i) mic[(size_t) i] = 0.5f * (mic[(size_t) i] + audio.getSample(1, i));
    const int lag = bleedDelay(mic, source, rate, [&](double d) { step(0.15 * d); });
    // La referencia se corre para que el pico quede en el coeficiente 32 y los 128 cubran lo que viene alrededor.
    std::vector<float> ref((size_t) n, 0.0f);
    for (int i = std::max(0, lag - 32); i < n && i - lag + 32 < n; ++i) ref[(size_t) i] = source[(size_t) (i - lag + 32)];

    auto energy = [&](const float* x, int k) { double s = 0; const int a = k * block, b = std::min(n, a + block); for (int i = a; i < b; ++i) s += (double) x[i] * x[i]; return s / (b - a); };
    std::vector<double> er((size_t) blocks);
    for (int k = 0; k < blocks; ++k) er[(size_t) k] = energy(ref.data(), k);
    auto sorted = er; std::sort(sorted.begin(), sorted.end());
    const double quiet = std::max(1e-7, 0.01 * sorted[(size_t) (0.95 * (blocks - 1))]);

    double in = 0, out = 0;
    for (int c = 0; c < channels; ++c) {
        auto* x = audio.getWritePointer(c);
        std::vector<double> em((size_t) blocks), ratios;
        for (int k = 0; k < blocks; ++k) { em[(size_t) k] = energy(x, k); if (er[(size_t) k] > quiet && em[(size_t) k] > 1e-9) ratios.push_back(em[(size_t) k] / er[(size_t) k]); }
        if (ratios.size() < 30) continue; // menos de 0.3 s para aprender
        std::sort(ratios.begin(), ratios.end());
        const double low = ratios[ratios.size() / 10];
        std::vector<char> dom((size_t) blocks, 0);
        for (int k = 0; k < blocks; ++k) dom[(size_t) k] = er[(size_t) k] > quiet && em[(size_t) k] > 1e-9 && em[(size_t) k] <= 4 * low * er[(size_t) k];

        DeBleedState s; debleed_init(&s, DEBLEED_MAX_TAPS, 0.5f);
        auto run = [&](int i, float mu) { s.mu = mu; return debleed_process(&s, x[i], ref[(size_t) i]); };
        auto rewind = [&] { std::fill(std::begin(s.buf), std::end(s.buf), 0.0f); s.idx = 0; };
        // Los coeficientes de partida salen por mínimos cuadrados, tres vueltas: cada tramo pesa según lo poco que
        // le queda sin explicar, así la voz casi no influye. El NLMS solo, con voz de por medio, no llega.
        constexpr int taps = DEBLEED_MAX_TAPS;
        std::vector<double> left(em); // lo que queda de cada tramo
        auto fit = [&] {
            double r[taps] {}, p[taps] {};
            for (int k = 0; k < blocks; ++k) {
                if (!dom[(size_t) k]) continue;
                const int from = k * block, to = std::min(n, from + block);
                const double w = 1 / ((to - from) * (left[(size_t) k] + 1e-9));
                for (int j = 0; j < taps; ++j) {
                    float auto_ = 0, cross = 0;
                    for (int i = std::max(from, j); i < to; ++i) { auto_ += ref[(size_t) i] * ref[(size_t) (i - j)]; cross += x[i] * ref[(size_t) (i - j)]; }
                    r[j] += w * auto_; p[j] += w * cross;
                }
            }
            // Cholesky de la matriz de Toeplitz, con un pelo de ruido blanco para que no sea singular.
            std::vector<double> L(taps * taps, 0.0); double y[taps];
            for (int i = 0; i < taps; ++i)
                for (int j = 0; j <= i; ++j) {
                    double v = r[i - j] + (i == j ? 1e-5 * r[0] : 0);
                    for (int m = 0; m < j; ++m) v -= L[(size_t) (i * taps + m)] * L[(size_t) (j * taps + m)];
                    if (i == j) { if (!(v > 0)) return false; L[(size_t) (i * taps + i)] = std::sqrt(v); } else L[(size_t) (i * taps + j)] = v / L[(size_t) (j * taps + j)];
                }
            for (int i = 0; i < taps; ++i) { double v = p[i]; for (int m = 0; m < i; ++m) v -= L[(size_t) (i * taps + m)] * y[m]; y[i] = v / L[(size_t) (i * taps + i)]; }
            for (int i = taps - 1; i >= 0; --i) { double v = y[i]; for (int m = i + 1; m < taps; ++m) v -= L[(size_t) (m * taps + i)] * s.w[m]; s.w[i] = (float) (v / L[(size_t) (i * taps + i)]); }
            return true;
        };
        // Qué queda de cada tramo con los coeficientes quietos. Devuelve cuánto baja lo dominado.
        auto frozen = [&] {
            rewind(); double before = 0, after = 0;
            for (int k = 0; k < blocks; ++k) {
                if (!(er[(size_t) k] > quiet)) { for (int i = k * block; i < std::min(n, (k + 1) * block); ++i) run(i, 0); continue; }
                double e = 0; const int a = k * block, b = std::min(n, a + block);
                for (int i = a; i < b; ++i) { const float v = run(i, 0); e += (double) v * v; }
                left[(size_t) k] = e / (b - a);
                if (dom[(size_t) k]) { before += em[(size_t) k]; after += left[(size_t) k]; }
            }
            return before / std::max(after, 1e-20);
        };
        const int rounds = 3;
        double gain = 0;
        for (int round = 0; round < rounds; ++round) {
            step(0.15 + 0.85 * (c + (double) round / (rounds + 2)) / channels);
            if (!fit()) break;
            step(0.15 + 0.85 * (c + (round + 0.5) / (rounds + 2)) / channels);
            gain = frozen();
            if (round + 1 == rounds) break;
            // Con un primer filtro se sabe mejor dónde domina: donde ya explica casi todo.
            std::vector<char> better((size_t) blocks, 0); int count = 0;
            for (int k = 0; k < blocks; ++k) count += better[(size_t) k] = er[(size_t) k] > quiet && em[(size_t) k] > 1e-9 && left[(size_t) k] < 0.25 * em[(size_t) k];
            if (count >= 30) dom = better;
        }
        if (gain < 2) continue; // menos de 3 dB: la referencia no tiene que ver con este lado
        rewind();
        const float share = (float) amount / 100;
        for (int i = 0; i < n; ++i) {
            const int k = i / block;
            if (i % (block * 100) == 0) step(0.15 + 0.85 * (c + (rounds + (double) i / n) / (rounds + 2)) / channels);
            const float v = run(i, dom[(size_t) k] ? 0.01f : 0.0f), was = x[i]; // apenas sigue los cambios
            x[i] = was - share * (was - v); // lo restado es la estimación de la filtración
        }
        suppressResidual(x, n, ref, dom, block, rate, share);
        for (int k = 0; k < blocks; ++k) if (dom[(size_t) k]) { in += em[(size_t) k] * (std::min(n, (k + 1) * block) - k * block); out += energy(x, k) * (std::min(n, (k + 1) * block) - k * block); }
    }
    return in > 0 ? std::max(0.0, 10 * std::log10(in / std::max(out, 1e-20))) : 0.0;
}

} // namespace pb
