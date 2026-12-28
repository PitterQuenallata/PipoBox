#pragma once
// Análisis del audio entero, una vez por cada versión y fuera del hilo de audio: dónde hay eses y golpes de P.
// Con el archivo completo a la vista no hace falta retardo para anticiparse y da lo mismo desde dónde se escuche.
#include <juce_dsp/juce_dsp.h>
#include <algorithm>
#include <cmath>
#include <thread>
#include <vector>

namespace pb {

/// Golpe de P: lo grave (fase cero, ya con entrada y salida suaves) que se le puede restar. strength: 0 a 1.
struct Pop { int64_t start; float strength; std::vector<float> low[2]; };

struct Analysis {
    std::vector<float> ess; // cuánta ese hay (0 a 1) en el marco centrado en k·hop
    std::vector<Pop> pops;
};

/// Ventana de la STFT de las eses: ~21 ms, potencia de dos.
inline int essOrder(double rate) { return juce::jlimit(8, 12, (int) std::lround(std::log2(0.0213 * rate))); }

namespace detail {
/// f(desde, hasta) repartido en hasta cuatro hilos; f no toca nada compartido.
template <typename F> inline void split(int n, F f) {
    const int parts = juce::jlimit(1, 4, std::min(n / 2000, juce::SystemStats::getNumCpus() / 2));
    std::vector<std::thread> others;
    for (int k = 1; k < parts; ++k) others.emplace_back(f, (int) ((long long) n * k / parts), (int) ((long long) n * (k + 1) / parts));
    f(0, n / std::max(1, parts));
    for (auto& t : others) t.join();
}
inline float ramp01(double v, double from, double to) { return (float) juce::jlimit(0.0, 1.0, (v - from) / (to - from)); }
inline double db(double power) { return 10 * std::log10(power + 1e-20); }

/// Butterworth de 2.º orden ida y vuelta: fase cero, 24 dB por octava.
inline void zeroPhaseLow(std::vector<float>& x, double hz, double rate) {
    const double k = std::tan(juce::MathConstants<double>::pi * std::min(hz, rate * 0.45) / rate), n = 1 / (1 + std::sqrt(2.0) * k + k * k);
    const double b = k * k * n, a1 = 2 * (k * k - 1) * n, a2 = (1 - std::sqrt(2.0) * k + k * k) * n;
    for (int way = 0; way < 2; ++way) {
        double z1 = 0, z2 = 0;
        for (auto& v : x) { const double in = v, out = b * in + z1; z1 = 2 * b * in - a1 * out + z2; z2 = b * in - a2 * out; v = (float) out; }
        std::reverse(x.begin(), x.end());
    }
}

/// Mejor autocorrelación normalizada (0 a 1) entre `lo` y `hi` Hz en una ventana de s que empieza en `from`.
inline float periodicity(const std::vector<float>& s, long long from, int win, double rate, double lo, double hi, double* hz = nullptr) {
    const int a = std::max(2, (int) (rate / hi)), b = (int) (rate / lo);
    from = std::max<long long>(0, std::min<long long>(from, (long long) s.size() - win - b - 2));
    if ((long long) s.size() < win + b + 2) return 0;
    const float* x = s.data() + from;
    double xx = 1e-12; for (int i = 0; i < win; ++i) xx += (double) x[i] * x[i];
    std::vector<float> r((size_t) b + 2, 0.0f);
    double yy = 1e-12; for (int i = 0; i < win; ++i) yy += (double) x[a - 1 + i] * x[a - 1 + i];
    for (int lag = a - 1; lag <= b + 1; ++lag) {
        float xy = 0; for (int i = 0; i < win; ++i) xy += x[i] * x[i + lag];
        r[(size_t) lag] = (float) (xy / std::sqrt(xx * yy));
        yy = std::max(1e-12, yy + (double) x[lag + win] * x[lag + win] - (double) x[lag] * x[lag]);
    }
    float best = 0; int at = 0;
    for (int lag = a; lag <= b; ++lag) if (r[(size_t) lag] > r[(size_t) lag - 1] && r[(size_t) lag] >= r[(size_t) lag + 1] && r[(size_t) lag] > best) best = r[(size_t) lag];
    // La altura es el primer pico casi tan alto como el mejor: así no cae una octava abajo.
    for (int lag = a; lag <= b && !at; ++lag) if (r[(size_t) lag] > r[(size_t) lag - 1] && r[(size_t) lag] >= r[(size_t) lag + 1] && r[(size_t) lag] >= 0.9f * best) at = lag;
    if (hz) *hz = at ? rate / at : 0;
    return best;
}

inline std::vector<float> decimate(const std::vector<float>& x, int step) {
    std::vector<float> d; d.reserve(x.size() / (size_t) step + 1);
    for (size_t i = 0; i + (size_t) step <= x.size(); i += (size_t) step) { float s = 0; for (int k = 0; k < step; ++k) s += x[i + (size_t) k]; d.push_back(s / (float) step); }
    return d;
}

/// Eses: ruido agudo, plano y sin altura, fuerte frente a la voz del canal y a lo agudo de sus vocales.
inline std::vector<float> findEss(const std::vector<float>& x, double rate) {
    const int order = essOrder(rate), size = 1 << order, hop = size / 4;
    const int frames = (int) (x.size() / (size_t) hop) + 1;
    const juce::dsp::FFT fft(order);
    std::vector<float> window((size_t) size);
    for (int i = 0; i < size; ++i) window[(size_t) i] = 0.5f - 0.5f * std::cos(juce::MathConstants<float>::twoPi * (float) i / (float) size);
    const double bin = rate / size;
    const int first = std::max(1, (int) (100 / bin)), from = (int) (4000 / bin), to = std::min(size / 2 - 1, (int) (11500 / bin));
    if (to - from < 8) return std::vector<float>((size_t) frames, 0.0f); // sin agudos que mirar
    struct Frame { float all = -200, high = -200, mid = -200, flat = 0; };
    std::vector<Frame> f((size_t) frames);
    split(frames, [&](int begin, int stop) {
    std::vector<float> work((size_t) size * 2);
    for (int k = begin; k < stop; ++k) {
        const long long at = (long long) k * hop - size / 2;
        double energy = 0;
        for (int i = 0; i < size; ++i) { const long long j = at + i; const float v = j >= 0 && j < (long long) x.size() ? x[(size_t) j] : 0.0f; work[(size_t) i] = v * window[(size_t) i]; energy += (double) v * v; }
        if (energy / size < 1e-8) continue;
        fft.performRealOnlyForwardTransform(work.data(), true);
        double all = 0, high = 0, mid = 0;
        auto at_ = [&](int b) { return (double) work[(size_t) (2 * b)] * work[(size_t) (2 * b)] + (double) work[(size_t) (2 * b + 1)] * work[(size_t) (2 * b + 1)]; };
        for (int b = first; b < size / 2; ++b) { const double p = at_(b); all += p; if (b >= from) high += p; else mid += p; }
        // Planitud por trozos de ~1,5 kHz, pesada por energía: una ese de banda angosta sigue siendo ruido.
        double flat = 0, weight = 0; const int width = std::max(8, (int) (1500 / bin));
        for (int b = from; b + width <= to + 1; b += width) {
            double sum = 0, logs = 0; for (int i = b; i < b + width; ++i) { const double p = at_(i); sum += p; logs += std::log(p + 1e-20); }
            flat += std::exp(logs / width) * width; weight += sum; // media geométrica por energía del trozo
        }
        const double norm = 1.0 / ((double) size * size * 0.1875); // potencia media de la señal
        auto& o = f[(size_t) k];
        o.all = (float) db(2 * all * norm); o.high = (float) db(2 * high * norm); o.mid = (float) db(2 * mid * norm);
        o.flat = (float) (flat / (weight + 1e-20));
    }
    });
    std::vector<float> levels;
    for (auto& o : f) if (o.all > -70) levels.push_back(o.all);
    if (levels.empty()) return std::vector<float>((size_t) frames, 0.0f);
    std::sort(levels.begin(), levels.end());
    const float voice = levels[levels.size() * 9 / 10];
    std::vector<float> vowels;
    for (auto& o : f) if (o.all > voice - 20 && o.high < o.mid - 6) vowels.push_back(o.high);
    std::sort(vowels.begin(), vowels.end());
    const float usual = vowels.size() > 20 ? vowels[vowels.size() / 2] : voice - 30; // lo agudo de sus vocales

    const int step = std::max(1, (int) (rate / 8000)); const auto low = decimate(x, step); const double slow = rate / step;
    std::vector<float> score((size_t) frames, 0.0f);
    split(frames, [&](int begin, int stop) {
    for (int k = begin; k < stop; ++k) {
        const auto& o = f[(size_t) k];
        float s = ramp01(o.high - o.mid, -5, 3) * ramp01(o.flat, 0.12, 0.3)
                * ramp01(o.high - voice, -27, -19) * ramp01(o.high - usual, 3, 9);
        if (s > 0.2f) s *= ramp01(periodicity(low, ((long long) k * hop) / step - (long long) (0.015 * slow), (int) (0.03 * slow), slow, 70, 800), 0.75, 0.5);
        score[(size_t) k] = s;
    }
    });
    // Histéresis: empieza sobre 0.5 y sigue mientras pase de 0.2. Lo muy corto es una t o una k: no se toca.
    std::vector<float> out((size_t) frames, 0.0f);
    const int shortest = std::max(3, (int) std::lround(0.03 * rate / hop)), ahead = std::max(1, (int) std::lround(0.008 * rate / hop)), after = ahead + 1;
    for (int a = 0; a < frames;) {
        if (score[(size_t) a] <= 0.2f) { ++a; continue; }
        int b = a; float best = 0; while (b < frames && score[(size_t) b] > 0.2f) best = std::max(best, score[(size_t) b++]);
        if (best > 0.5f && b - a >= shortest) {
            const float level = std::min(1.0f, 0.4f + best * 0.7f);
            for (int k = std::max(0, a - ahead); k < std::min(frames, b + after); ++k) {
                const float edge = k < a ? 1 - (float) (a - k) / (float) (ahead + 1) : k >= b ? 1 - (float) (k - b + 1) / (float) (after + 1) : 1.0f;
                out[(size_t) k] = std::max(out[(size_t) k], level * edge);
            }
        }
        a = b;
    }
    return out;
}

/// Golpes de P: subida brusca y corta de energía por debajo de donde puede haber una nota.
inline std::vector<Pop> findPops(const juce::AudioBuffer<float>& audio, const std::vector<float>& x, double rate) {
    const int step = std::max(1, (int) (rate / 4000)); const double slow = rate / step;
    auto d = decimate(x, step);
    const int hop = std::max(1, (int) (0.005 * slow)), win = 5 * hop, frames = (int) d.size() / hop;
    if (frames < 40) return {};
    auto energies = [&](const std::vector<float>& v) {
        std::vector<double> sum((size_t) frames, 0.0), out((size_t) frames);
        for (int k = 0; k < frames; ++k) for (int i = k * hop; i < (k + 1) * hop; ++i) sum[(size_t) k] += (double) v[(size_t) i] * v[(size_t) i];
        for (int k = 0; k < frames; ++k) { double e = 0; int n = 0; for (int j = std::max(0, k - 2); j <= std::min(frames - 1, k + 2); ++j) { e += sum[(size_t) j]; n += hop; } out[(size_t) k] = db(e / n); }
        return out;
    };
    const double cuts[] = { 45, 60, 80, 100 };
    std::vector<double> sub[4];
    for (int c = 0; c < 4; ++c) { auto v = d; zeroPhaseLow(v, cuts[c], slow); sub[c] = energies(v); }
    const auto total = energies(d);
    auto sorted = total; std::sort(sorted.begin(), sorted.end());
    const double voice = sorted[(size_t) (frames * 9 / 10)];
    if (voice < -65) return {};

    // La altura se mira solo cerca de los candidatos.
    auto note = [&](int k) { // la nota más grave que suena alrededor; 0 si no hay
        double lowest = 0;
        for (double offset : { -0.12, 0.05, 0.12 }) {
            double hz = 0; const long long at = (long long) k * hop + (long long) (offset * slow);
            if (periodicity(d, at, (int) (0.04 * slow), slow, 60, 450, &hz) > 0.8f && hz > 0) {
                double e = 0; for (long long i = std::max<long long>(0, at); i < std::min<long long>((long long) d.size(), at + (long long) (0.04 * slow)); ++i) e += (double) d[(size_t) i] * d[(size_t) i];
                if (db(e / (0.04 * slow)) > voice - 26 && (lowest == 0 || hz < lowest)) lowest = hz;
            }
        }
        return lowest;
    };
    auto pick = [&](double hz) { int c = 3; while (c > 0 && hz > 0 && cuts[c] > 0.65 * hz) --c; return c; };

    std::vector<Pop> out;
    const int reach = (int) (0.25 * slow / hop), back = (int) (0.04 * slow / hop) + 1;
    for (int k = 1; k + 1 < frames; ++k) {
        const auto& s = sub[3];
        if (s[(size_t) k] < voice - 24 || s[(size_t) k] < s[(size_t) k - 1] || s[(size_t) k] < s[(size_t) k + 1]) continue;
        const double hz = note(k); const int which = pick(hz); const auto& v = sub[which];
        int peak = k; for (int j = std::max(0, k - 4); j <= std::min(frames - 1, k + 4); ++j) if (v[(size_t) j] > v[(size_t) peak]) peak = j;
        const double top = v[(size_t) peak];
        if (top < voice - 24 || top - total[(size_t) peak] < -13) continue;
        std::vector<double> around;
        for (int j = std::max(0, peak - reach); j <= std::min(frames - 1, peak + reach); ++j) around.push_back(v[(size_t) j]);
        std::nth_element(around.begin(), around.begin() + (long) around.size() / 4, around.end());
        const double floor = around[around.size() / 4];
        if (top - floor < 11) continue;
        int a = peak, b = peak;
        while (a > 0 && v[(size_t) a - 1] > top - 12 && peak - a < 2 * reach) --a;
        while (b + 1 < frames && v[(size_t) b + 1] > top - 12 && b - peak < 2 * reach) ++b;
        const double length = (b - a + 1) * hop / slow, rise = top - v[(size_t) std::max(0, a - back)];
        if (length > 0.19 || rise < 10) continue;
        const float strength = ramp01(top - floor, 9, 24) * ramp01(top - total[(size_t) peak], -15, -6) * ramp01(top - voice, -26, -14);
        if (strength < 0.08f) continue;
        const long long from = std::max<long long>(0, (long long) a * hop * step - (long long) (0.012 * rate));
        const long long to = std::min<long long>(audio.getNumSamples(), (long long) (b + 1) * hop * step + (long long) (0.025 * rate));
        if (!out.empty() && from < out.back().start + (long long) out.back().low[0].size()) continue; // ya cubierto
        if (to - from < 16) continue;
        const double cutoff = hz > 0 ? juce::jlimit(55.0, 150.0, 0.62 * hz) : 150.0;
        const long long margin = (long long) (0.1 * rate), wa = std::max<long long>(0, from - margin), wb = std::min<long long>(audio.getNumSamples(), to + margin);
        const int n = (int) (to - from), fade = std::max(1, std::min(n / 2, (int) (0.012 * rate)));
        Pop p { from, strength, {} };
        for (int c = 0; c < audio.getNumChannels(); ++c) {
            std::vector<float> part(audio.getReadPointer(c) + wa, audio.getReadPointer(c) + wb);
            zeroPhaseLow(part, cutoff, rate);
            p.low[c].assign(part.begin() + (from - wa), part.begin() + (from - wa) + n);
            for (int i = 0; i < fade; ++i) { const float g = 0.5f - 0.5f * std::cos(juce::MathConstants<float>::pi * (float) i / (float) fade); p.low[c][(size_t) i] *= g; p.low[c][(size_t) (n - 1 - i)] *= g; }
        }
        out.push_back(std::move(p));
        k = std::max(k, b);
    }
    return out;
}
} // namespace detail

inline Analysis analyse(const juce::AudioBuffer<float>& audio, double rate) {
    std::vector<float> m(audio.getReadPointer(0), audio.getReadPointer(0) + audio.getNumSamples());
    if (audio.getNumChannels() == 2) { const auto* r = audio.getReadPointer(1); for (size_t i = 0; i < m.size(); ++i) m[i] = 0.5f * (m[i] + r[i]); }
    Analysis out;
    std::thread pops([&] { out.pops = detail::findPops(audio, m, rate); });
    out.ess = detail::findEss(m, rate);
    pops.join();
    return out;
}

} // namespace pb
