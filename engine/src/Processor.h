#pragma once
#include "pipobox.h"
#include "dynamics.h"
#include "Analysis.h"
#include <juce_dsp/juce_dsp.h>
#include <atomic>
#include <memory>
#include <vector>

namespace pb {

/// Tramo en muestras del archivo, con la ganancia que le toca. Ordenados y sin pisarse.
struct Span { int64_t start, end; float gain; int32_t out, in; }; // out: muestras de bajada al empezar; in: de subida al terminar

struct Source;

/// Una edición en muestras; `out` e `in` ya caben en el tramo.
struct Curve { int64_t start, end; int32_t out, in; float floor; };
/// Tramo donde no cambia cuáles actúan. `mute` y `low`: lo más bajo de las que están quietas (mudas y las demás);
/// `ramps[first, first + count)`: las que están subiendo o bajando.
struct Segment { int64_t start, end; float mute, low; int32_t first, count; };
struct Envelope { std::vector<Curve> curves; std::vector<Segment> segments; std::vector<int32_t> ramps; };

/// Ajustes ya listos para el hilo de audio. Nadie los cambia después de armarlos.
struct Params {
    pb_chain chain;
    std::shared_ptr<const Source> source; // el audio vigente (original o alineado)
    std::vector<Span> spans;
    Envelope edits;
    std::vector<float> curveGain; // salida menos entrada, de −100 a +20 dB cada 0.1
    /// Ganancia de Igualar niveles. Se calcula aparte y llega después.
    std::shared_ptr<std::atomic<float>> level = std::make_shared<std::atomic<float>>(1.0f);
    /// Ganancia por frase de Igualar niveles, una cada `rideHop` muestras; puede no estar.
    std::shared_ptr<const std::vector<float>> ride;
    int rideHop = 1;
    Params* next = nullptr;
    bool has(uint32_t tool) const { return (chain.on & tool) != 0; }
};

pb_chain defaults();
pb_chain sanitize(pb_chain);
std::vector<float> makeCurve(const pb_chain&);
/// Las leyes de Dynamics, compartidas entre el audio y el gráfico.
float curveGainAt(const std::vector<float>& table, float dB);
DynParams opticalParams(const pb_chain&, DynCurve& a, DynCurve& b); // apunta a `a` y `b`
DynParams colorParams(const pb_chain&);
DynParams fetParams(const pb_chain&);
/// Reducción del FET para un nivel ya empujado por la entrada. Sobre 0 dB sigue la última pendiente medida.
float fetGr(const DynParams&, float dB);
void dynamicsCurve(const pb_chain&, const double* in, double* out, int n);
/// Pausas en muestras (con histéresis), de `need` muestras o más.
std::vector<std::pair<int64_t, int64_t>> findSilences(const std::vector<float>& envelope, int envelopeHop, int64_t length, float threshold, int64_t need);
Envelope makeEnvelope(const pb_chain&, const std::vector<pb_edit>&, double sampleRate, int64_t length);
std::vector<Span> makeSpans(const pb_chain&, const std::vector<pb_range>& cuts, const std::vector<pb_range>& soft,
                            const std::vector<float>& envelope, int envelopeHop, double sampleRate, int64_t length);

class Delay {
public:
    void prepare(int samples) { data.assign((size_t) samples + 1, 0.0f); write = 0; }
    void clear() { std::fill(data.begin(), data.end(), 0.0f); }
    void push(float x) { if (++write == (int) data.size()) write = 0; data[(size_t) write] = x; }
    float read(int ago) const { int i = write - ago; return data[(size_t) (i < 0 ? i + (int) data.size() : i)]; }
private:
    std::vector<float> data { 0.0f };
    int write = 0;
};

/// Lo que quitan Eses (PB_ESS) o Golpes de P (PB_POPS) en un bloque, a la par de la salida.
struct Probe {
    uint32_t tool = 0;
    float* removed[2] {};      // entrada menos salida de esa etapa
    float* db = nullptr;       // cuánto baja en cada muestra, 0 o positivo; puede ser nullptr
};

/// La cadena completa de un canal. El mismo código suena y exporta.
class Processor {
public:
    static constexpr int maxBlock = 512;

    void prepare(double sampleRate, int channels);
    /// `p` debe seguir vivo mientras se use.
    void setParams(const Params* p);
    void reset();
    /// Fijo: no cambia con los ajustes, así nada se corre de lugar al mover un control.
    int latency() const { return lookaheadMax + shapeLatency + size; }
    /// Procesa en el lugar. `inputPosition` es la muestra del archivo que entra primero; sale lo que entró latency() antes.
    void process(float* const* audio, int n, int64_t inputPosition, const Probe* probe = nullptr);
    /// Solo lleva el estado (envolventes y retardos) sin gastar en lo que se olvida enseguida: para cebar el detalle.
    bool warming = false;
    /// La reducción más profunda del último bloque, 0 o positiva.
    float reduction() const { return deepest; }

private:
    using Filter = juce::dsp::IIR::Filter<float>;
    using Coefs = juce::dsp::IIR::Coefficients<float>;
    using Split = juce::dsp::LinkwitzRileyFilter<float>; // sus dos partes suman plano
    struct Side { float env = -90, gain = 0, square = 0; };

    float spanGain(int64_t position, size_t& cursor) const;
    /// Ediciones: la parte que se aplica a la entrada y la que se repite a la salida (su producto es la ganancia).
    void editGain(int64_t position, size_t& cursor, float& in, float& out) const;
    void curve(float* const* audio, int n);
    void optical(float* const* audio, int n);
    void color(float* const* audio, int n);
    void fet(float* const* audio, int n);
    void delayShape(float* const* audio, int n);
    void deEss(float* const* audio, int n, int64_t position, const Probe* probe);
    void essFrame(int64_t end);

    const Params* params = nullptr;
    double fs = 48000;
    int channels = 1, lookaheadMax = 0, shapeLatency = 0, lookahead = 0;
    bool first = true;
    int lastModel = -2; // -1 sin Dynamics; -2 recién reiniciado
    float deepest = 0;

    juce::SmoothedValue<float> inGain, outGain, levelGain, fetIn, fetOut;
    Delay main[2], banded[2], dry[2], pressed[2]; // pressed: lo comprimido por el FET, sin armónicos
    Delay dropped[2], droppedDb; // lo que quitan los Golpes de P, con el mismo retardo fijo que la señal
    Side side[2];
    float detAttack = 1, detRelease = 1, attack = 1, release = 1, rmsCoef = 1;
    bool useLow = false, useHigh = false;
    Split low, high, lowMatch; // lowMatch iguala la fase de los graves con la del segundo corte

    DynParams opto {}, comp {}, press {}; // press: el FET
    DynState optoState[2] {}, compState[2] {}, pressState {};
    DynCurve optoA {}, optoB {};
    std::unique_ptr<juce::dsp::Oversampling<float>> oversampling; // [señal comprimida, señal directa] por canal
    juce::AudioBuffer<float> work, linear;
    float weight[2] {}, weightCoef = 0, dcX[2] {}, dcY[2] {}, dcR = 0;

    Filter eq[2][PB_BANDS];

    // Eses: STFT con 75 % de solape. Solo se sintetiza lo que se quita, así sin eses la salida es la entrada retrasada.
    int size = 0, hop = 0;
    std::unique_ptr<juce::dsp::FFT> fft;
    std::vector<float> window, spectrum[2], power, cut, ring[2], taken[2], ringDb; // ring: entrada; taken: lo quitado
    size_t popAt = 0;
};

} // namespace pb
