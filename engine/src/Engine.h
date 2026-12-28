#pragma once
#include "Phrases.h"
#include "Processor.h"
#include <juce_audio_devices/juce_audio_devices.h>
#include <juce_audio_formats/juce_audio_formats.h>
#include <functional>
#include <limits>

namespace pb {

/// Pasa objetos al hilo de audio sin trabas ni liberar memoria en él. T necesita un campo `T* next`.
template <typename T> class Handoff {
public:
    ~Handoff() { delete pending.load(); delete current; collect(); }
    /// Desde los hilos de control.
    void publish(std::unique_ptr<T> v) { delete pending.exchange(v.release()); collect(); }
    /// Libera lo que el hilo de audio ya soltó.
    void collect() { for (T* p = retired.exchange(nullptr); p;) { T* n = p->next; delete p; p = n; } }
    /// Solo desde el hilo de audio. Avisa si hay uno nuevo en `get()`.
    bool take() {
        T* fresh = pending.exchange(nullptr);
        if (!fresh) return false;
        if (T* old = std::exchange(current, fresh)) {
            old->next = retired.load();
            while (!retired.compare_exchange_weak(old->next, old)) {}
        }
        return true;
    }
    T* get() const { return current; }
private:
    std::atomic<T*> pending { nullptr }, retired { nullptr };
    T* current = nullptr;
};

/// Un audio entero en memoria (el original o su versión arreglada). No cambia nunca.
struct Source {
    juce::File file;
    juce::AudioBuffer<float> audio;
    double rate = 0;
    float peak = 0;
    std::vector<float> envelope; // pico cada `hop` muestras
    int hop = 1;
    Analysis analysis; // eses y golpes de P
    bool analysed = false; // al mover frases puede llegar después: solo hace falta con Eses o Golpes de P
    /// Calcula envolvente, pico y análisis a partir de `audio`.
    void measure();
    void measureLevels(); // lo rápido de measure(): envolvente, pico y sello nuevo
    uint64_t stamp = 0;   // cambia cuando cambia el audio
    /// Lo que quitaron los arreglos, en el tiempo original: clics (pocas muestras sueltas) y filtración.
    std::vector<std::pair<int64_t, float>> clicked[2];
    juce::AudioBuffer<float> bled;
    void readRemoved(uint32_t tool, float* const* out, int64_t from, int n) const; // PB_DECLICK o PB_BLEED
    int channels() const { return audio.getNumChannels(); }
    int64_t length() const { return audio.getNumSamples(); }
    /// Copia desde cualquier posición; fuera del audio hay ceros.
    void read(float* const* out, int64_t from, int n) const;
};

struct Track {
    // Inmutable
    int id = 0;
    std::shared_ptr<const Source> source; // el original
    // Bajo el candado del motor
    std::shared_ptr<const Source> current; // lo que se oye y exporta
    std::shared_ptr<const Source> repaired; // sin clics ni filtración; current = repaired con las frases
    struct Plan { std::vector<pb_clip> clips; std::vector<pb_point> points; };
    Plan plan;                              // bajo el candado
    juce::CriticalSection arranging;        // un render de frases a la vez por canal
    std::vector<phr::Piece> pieces;         // lo que hay en `current`; solo con `arranging`
    std::vector<std::shared_ptr<const Source>> used; // los audios a los que apuntan las piezas
    const Source* arranged = nullptr;       // sobre qué `repaired` se armó `current`
    std::shared_ptr<const std::vector<uint8_t>> stiff; std::shared_ptr<const phr::Features> features; uint64_t featuresOf = 0; const Source* stiffOf = nullptr;
    pb_chain chain = defaults();
    std::vector<pb_range> cuts, soft;
    std::vector<pb_edit> edits;
    std::shared_ptr<std::atomic<float>> level = std::make_shared<std::atomic<float>>(1.0f);
    std::shared_ptr<const std::vector<float>> ride; // ganancias por frase ya calculadas
    // Compartido
    Handoff<Params> params;
    std::atomic<int> version { 0 }, measured { 0 }; // measured: versión cuyos niveles ya suenan
    std::atomic<bool> audible { true };
    std::atomic<float> trim { 1 }; // compensación de escucha (lineal)
    std::atomic<float> meterPeak { 0 }, meterReduction { 0 };

    // Solo el hilo de audio
    struct Voice {
        Processor processor;
        const Source* source = nullptr; // el de los Params en uso
        uint64_t stamp = 0;
        int64_t next = 0; // próxima muestra del archivo que se va a oír
        bool stale = true;
        float gain = 0;
        double phase = 1; // copia de la fase de los interpoladores
        juce::WindowedSincInterpolator resample[4];
        juce::AudioBuffer<float> input, output; // [procesado, original] por canal
        juce::AudioBuffer<float> removed; // lo que quita la herramienta que se escucha sola
        juce::SmoothedValue<float> trim;
        uint32_t tool = 0; float solo = 0; // cuál y cuánto suena (0 a 1, para entrar y salir sin clic)
    } voice;

    /// Toma los ajustes nuevos, si los hay.
    void take();
    void start(double seconds, double rate, uint32_t listen);
    /// Deja `n` muestras en voice.output, a la frecuencia pedida. listen: oír solo lo que quita esa herramienta.
    void render(int n, double rate, uint32_t listen);
private:
    void produce(int n, uint32_t listen);
};

struct Mix { std::vector<std::shared_ptr<Track>> tracks; double duration = 0; Mix* next = nullptr; };

class Engine : private juce::AudioIODeviceCallback {
public:
    Engine();
    ~Engine() override;

    void openDevice();
    int dropouts(double& load) const;
    juce::String deviceName() const;
    void render(float* left, float* right, int n, double rate);

    int add(const juce::String& path);
    void remove(int id);
    std::shared_ptr<Track> find(int id);
    void setChain(int id, const pb_chain&);
    void setRanges(int id, std::vector<pb_range> cuts, std::vector<pb_range> soft);
    void setEdits(int id, std::vector<pb_edit>);
    int findSilences(int id, double belowDb, double longerMs, pb_range* out, int capacity);
    pb_track_info info(int id);
    bool busy(int id);
    pb_repair_result repair(int id, const pb_repair&, pb_progress, void* context);
    int analyzePhrases(int id, int guide, const pb_align_options&, double from, double to, pb_phrase* out, int capacity, pb_point* points, int pointCapacity, int& pointTotal, pb_progress, void* context);
    void setClips(int id, Track::Plan);
    int match(int id, int guide, double start, double end, double radius, pb_candidate* out, int capacity);
    std::atomic<int> pairLeft { -1 }, pairRight { -1 }; std::atomic<bool> pairCentre { false };
    int findBreaths(int id, pb_breath* out, int capacity);
    int renderPeaks(int id, double perSecond, float* up, float* down, float* reduction, int capacity);
    int renderRemoved(int id, uint32_t tool, double perSecond, float* up, float* down, int capacity);
    int renderView(int id, uint32_t what, double start, double end, float* lo, float* hi, float* rms, int columns);
    int renderSpectrum(int id, uint32_t what, double start, double end, float* db, int columns, int rows);
    void listenRemoved(uint32_t tool);
    float exportTrack(int id, const juce::String& path, int bits, pb_progress, void* context);

    void play() { wantPlay = true; }
    void pause() { wantPlay = false; }
    bool playing() const { return wantPlay; }
    void seek(double s) { seekTo = std::isfinite(s) ? std::max(0.0, s) : 0.0; }
    double position();
    std::atomic<bool> processed { true };
    std::atomic<float> monitorGain { 1 }, masterPeak { 0 };
    std::atomic<uint32_t> removedTool { 0 };

private:
    using Sink = std::function<bool(float* const*, int, float)>; // audio, muestras, reducción; false corta
    static bool offline(const Params&, const Sink&, uint32_t removed = 0, float* db = nullptr);
    /// Ganancia de Igualar niveles; deja en `p` las ganancias por frase, si las pide.
    static float measureLevel(Params& p, const std::function<bool()>& cancelled);
    /// Lo mismo que se va a exportar en [from, from + n) del archivo, en out[canal].
    static void renderRange(const Params&, uint32_t what, int64_t from, int n, float* const* out);
    static std::unique_ptr<Params> makeParams(const Track&);
    std::unique_ptr<Params> snapshot(const Track&);
    /// Audio de [from, from + n) según `what`, mono o estéreo como el canal. Para dibujar.
    juce::AudioBuffer<float> detail(Track&, uint32_t what, int64_t from, int n, double& rate);
    void update(const std::shared_ptr<Track>&);
    void publishMix();
    void arrange(const std::shared_ptr<Track>&);
    void analyseCurrent(const std::shared_ptr<Track>&); // completa el análisis pendiente de lo que suena
    std::shared_ptr<const phr::Features> featuresOf(const std::shared_ptr<Track>&, bool current, const phr::Tick&);
    void slice(float* left, float* right, int n, double rate);

    void open(); // hilo principal
    void close();
    void follow(); // si cambió la salida del sistema, se pasa a ella
    void watch(bool on);
    void changed(int delayMs);

    void audioDeviceIOCallbackWithContext(const float* const*, int, float* const* out, int channels, int n, const juce::AudioIODeviceCallbackContext&) override;
    void audioDeviceAboutToStart(juce::AudioIODevice* d) override { deviceRate = d->getCurrentSampleRate(); }
    void audioDeviceStopped() override {}

    juce::CriticalSection lock; // solo entre hilos de control
    juce::AudioFormatManager formats;
    std::vector<std::shared_ptr<Track>> tracks;
    int nextId = 1;
    Handoff<Mix> mix;

    std::atomic<bool> wantPlay { false }, closing { false };
    static constexpr double none = -1;
    std::atomic<double> seekTo { none }, shown { 0 };
    static constexpr int maxStarts = 8; // Track::start() por slice
    bool running = false, priming = false; // hilo de audio
    double now = 0, deviceRate = 48000, lastRate = 0;
    float listen = 1, monitor = 1;

    std::unique_ptr<juce::ScopedJuceInitialiser_GUI> gui;
    std::unique_ptr<juce::AudioDeviceManager> device;
    juce::CriticalSection deviceLock; // `device` cambia en el hilo principal y se consulta desde otros
    // Seguimiento de la salida del sistema (hilo principal)
    void* listener = nullptr;
    std::shared_ptr<Engine*> alive;
    uint32_t outputId = 0;
    int changes = 0, retries = 0;
    juce::ThreadPool pool { juce::ThreadPoolOptions{}.withThreadName("PipoBox niveles").withNumberOfThreads(juce::jmax(1, juce::SystemStats::getNumCpus() / 2)) };
};

} // namespace pb
