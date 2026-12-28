#include "Engine.h"
#include "Breaths.h"
#include "Repair.h"
#include "time_align.h"
#include <cmath>
#include <thread>
#if JUCE_MAC
 #include <Block.h>
 #include <CoreAudio/CoreAudio.h>
 #include <dispatch/dispatch.h>
#endif

namespace pb {

static void raise(const juce::String& text) { throw std::runtime_error(text.toStdString()); }
static void keepMax(std::atomic<float>& a, float v) { if (v > a.load(std::memory_order_relaxed)) a.store(v, std::memory_order_relaxed); }

void Source::read(float* const* out, int64_t from, int n) const {
    const auto a = juce::jlimit<int64_t>(0, n, -from), b = juce::jlimit<int64_t>(a, n, length() - from);
    for (int c = 0; c < channels(); ++c) {
        juce::FloatVectorOperations::clear(out[c], (int) a);
        if (b > a) juce::FloatVectorOperations::copy(out[c] + a, audio.getReadPointer(c, (int) (from + a)), (int) (b - a));
        juce::FloatVectorOperations::clear(out[c] + b, (int) (n - b));
    }
}

void Source::readRemoved(uint32_t tool, float* const* out, int64_t from, int n) const {
    for (int c = 0; c < channels(); ++c) {
        juce::FloatVectorOperations::clear(out[c], n);
        if (tool == PB_DECLICK)
            for (auto i = std::lower_bound(clicked[c].begin(), clicked[c].end(), std::make_pair(from, -std::numeric_limits<float>::infinity())); i != clicked[c].end() && i->first < from + n; ++i)
                out[c][i->first - from] = i->second;
    }
    if (tool != PB_BLEED || bled.getNumSamples() == 0) return;
    const auto a = juce::jlimit<int64_t>(0, n, -from), b = juce::jlimit<int64_t>(a, n, (int64_t) bled.getNumSamples() - from);
    for (int c = 0; c < channels(); ++c) if (b > a) juce::FloatVectorOperations::copy(out[c] + a, bled.getReadPointer(c, (int) (from + a)), (int) (b - a));
}

void Source::measure() {
    measureLevels();
    analysis = analyse(audio, rate);
    analysed = true;
}
void Source::measureLevels() {
    static std::atomic<uint64_t> stamps { 0 }; stamp = ++stamps;
    const int n = audio.getNumSamples();
    hop = std::max(1, (int) (rate / 1000));
    envelope.clear(); envelope.reserve((size_t) (n / hop + 1)); peak = 0;
    for (int i = 0; i < n; i += hop) {
        const float p = audio.getMagnitude(i, std::min(hop, n - i));
        envelope.push_back(p); peak = std::max(peak, p);
    }
}

// MARK: Canal, hilo de audio

void Track::take() {
    if (!params.take()) return;
    auto* p = params.get();
    voice.processor.setParams(p);
    voice.source = p->source.get();
    if (std::exchange(voice.stamp, p->source->stamp) != p->source->stamp) voice.stale = true; // otro audio: vuelve a cebar
}

void Track::start(double seconds, double rate, uint32_t listen) {
    auto& v = voice;
    v.tool = listen; v.solo = listen ? 1.0f : 0.0f; // al empezar ya hay fundido de entrada
    const auto* source = v.source;
    v.next = (int64_t) std::llround(seconds * source->rate);
    if (std::abs(source->rate / rate - 1) >= 1e-9) v.next += (int64_t) std::lround(juce::WindowedSincInterpolator::getBaseLatency()); // lo que atrasa el conversor
    v.processor.reset();
    v.trim.reset(source->rate, 0.02); v.trim.setCurrentAndTargetValue(trim.load());
    // Adelanta el retardo del procesador para que salga a tiempo.
    float* w[] = { v.input.getWritePointer(0), v.input.getWritePointer(1) };
    const int before = 1 << essOrder(source->rate);
    for (int done = -before, total = v.processor.latency(); done < total;) {
        const int n = std::min(Processor::maxBlock, total - done);
        source->read(w, v.next + done, n);
        v.processor.process(w, n, v.next + done);
        done += n;
    }
    for (auto& r : v.resample) r.reset();
    v.phase = 1; v.stale = false;
}

/// Llena voice.input con `n` muestras a la frecuencia del archivo.
void Track::produce(int n, uint32_t listen) {
    auto& v = voice; const auto* source = v.source; const int ch = source->channels();
    float deepest = 0;
    for (int done = 0; done < n;) {
        const int k = std::min(Processor::maxBlock, n - done);
        float* wet[] = { v.input.getWritePointer(0, done), v.input.getWritePointer(1, done) };
        float* raw[] = { v.input.getWritePointer(2, done), v.input.getWritePointer(3, done) };
        this->source->read(raw, v.next, k); // Original es siempre el archivo, sin arreglos
        const auto ahead = v.next + v.processor.latency();
        source->read(wet, ahead, k);
        if (v.solo == 0) v.tool = listen; // cambia de herramienta recién cuando la anterior dejó de oírse
        const Probe probe { v.tool, { v.removed.getWritePointer(0), v.removed.getWritePointer(1) }, nullptr };
        v.processor.process(wet, k, ahead, &probe);
        deepest = std::max(deepest, v.processor.reduction());
        for (int c = 0; c < ch; ++c) keepMax(meterPeak, juce::FloatVectorOperations::findMaximum(wet[c], k)), keepMax(meterPeak, -juce::FloatVectorOperations::findMinimum(wet[c], k));
        v.trim.setTargetValue(trim.load()); // después del medidor del canal y antes de lo quitado: solo se oye
        for (int i = 0; i < k; ++i) { const float g = v.trim.getNextValue(); for (int c = 0; c < ch; ++c) wet[c][i] *= g; }
        if (v.tool != 0) {
            if (v.tool == PB_DECLICK || v.tool == PB_BLEED) source->readRemoved(v.tool, probe.removed, v.next, k);
            const float to = v.tool == listen ? 1.0f : 0.0f, step = (float) (1 / (0.02 * source->rate));
            float mix = v.solo;
            for (int i = 0; i < k; ++i) {
                mix += juce::jlimit(-step, step, to - mix);
                for (int c = 0; c < ch; ++c) { const float r = probe.removed[c][i]; wet[c][i] += (r - wet[c][i]) * mix; raw[c][i] += (r - raw[c][i]) * mix; }
            }
            v.solo = mix;
        }
        v.next += k; done += k;
    }
    keepMax(meterReduction, deepest);
}

void Track::render(int n, double rate, uint32_t listen) {
    auto& v = voice; const int ch = v.source->channels();
    const double ratio = v.source->rate / rate;
    if (std::abs(ratio - 1) < 1e-9) {
        produce(n, listen);
        for (int c = 0; c < ch; ++c) for (int k : { c, c + 2 }) v.output.copyFrom(k, 0, v.input, k, 0, n);
        return;
    }
    // Misma cuenta que hace JUCE por dentro: cuántas muestras va a consumir.
    int need = 0;
    for (int i = 0; i < n; ++i) { while (v.phase >= 1) { ++need; v.phase -= 1; } v.phase += ratio; }
    jassert(need <= v.input.getNumSamples());
    produce(need, listen);
    for (int c = 0; c < ch; ++c)
        for (int k : { c, c + 2 }) {
            const int used = v.resample[k].process(ratio, v.input.getReadPointer(k), v.output.getWritePointer(k), n);
            jassertquiet(used == need);
        }
}

// MARK: Motor

Engine::Engine() { formats.registerBasicFormats(); }

Engine::~Engine() {
    closing = true;
    watch(false);
    close();
    pool.removeAllJobs(true, -1);
}

void Engine::openDevice() {
    if (device) return;
    if (!gui) gui = std::make_unique<juce::ScopedJuceInitialiser_GUI>();
    open();
    watch(true);
}

#if JUCE_MAC
static uint32_t defaultOutput() {
    const AudioObjectPropertyAddress a { kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, 0 };
    AudioDeviceID id = 0; UInt32 size = sizeof id;
    return AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, nullptr, &size, &id) == noErr ? id : 0;
}
#else
static uint32_t defaultOutput() { return 0; }
#endif

void Engine::open() {
    const auto id = defaultOutput(); // antes de abrir: si cambia en el medio, se vuelve a mirar
    auto d = std::make_unique<juce::AudioDeviceManager>();
    const auto error = d->initialiseWithDefaultDevices(0, 2);
    if (error.isNotEmpty()) raise(error);
    if (!d->getCurrentAudioDevice()) raise("No hay ninguna salida de audio");
    d->addAudioCallback(this);
    const juce::ScopedLock l(deviceLock);
    device = std::move(d); outputId = id;
}

void Engine::close() {
    std::unique_ptr<juce::AudioDeviceManager> old;
    { const juce::ScopedLock l(deviceLock); old = std::move(device); }
    if (old) { old->removeAudioCallback(this); old->closeAudioDevice(); }
}

int Engine::dropouts(double& load) const {
    const juce::ScopedLock l(deviceLock);
    load = device ? device->getCpuUsage() : 0; return device ? device->getXRunCount() : -1;
}

juce::String Engine::deviceName() const {
    const juce::ScopedLock l(deviceLock);
    auto* d = device ? device->getCurrentAudioDevice() : nullptr;
    return d ? d->getName() : juce::String();
}

void Engine::follow() {
    auto* d = device ? device->getCurrentAudioDevice() : nullptr;
    if (d && d->isPlaying() && defaultOutput() == outputId) return;
    close(); // un gestor nuevo vuelve a mirar qué salidas hay
    try { open(); retries = 0; }
    catch (const std::exception&) { if (++retries < 10) changed(1000); }
}

/// JUCE avisa si aparecen o se van aparatos, pero no si cambia la salida por defecto: se escucha a CoreAudio.
void Engine::watch(bool on) {
#if JUCE_MAC
    const AudioObjectPropertyAddress addresses[] = { { kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, 0 },
                                                     { kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, 0 } };
    if (on && !listener) {
        alive = std::make_shared<Engine*>(this);
        const std::weak_ptr<Engine*> weak = alive;
        listener = (void*) Block_copy(^(UInt32, const AudioObjectPropertyAddress*) { if (auto e = weak.lock()) (*e)->changed(300); });
        for (auto& a : addresses) AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &a, dispatch_get_main_queue(), (AudioObjectPropertyListenerBlock) listener);
    } else if (!on && listener) {
        for (auto& a : addresses) AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &a, dispatch_get_main_queue(), (AudioObjectPropertyListenerBlock) listener);
        Block_release((AudioObjectPropertyListenerBlock) listener); listener = nullptr;
        alive.reset(); // lo que quede en la cola ya no hace nada
    }
#else
    juce::ignoreUnused(on);
#endif
}

/// Junta los avisos seguidos y reacciona una sola vez.
void Engine::changed(int delayMs) {
#if JUCE_MAC
    const int mine = ++changes;
    const std::weak_ptr<Engine*> weak = alive;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) delayMs * 1000000), dispatch_get_main_queue(), ^{
        if (auto e = weak.lock()) if ((*e)->changes == mine) (*e)->follow();
    });
#else
    juce::ignoreUnused(delayMs);
#endif
}

double Engine::position() {
    { const juce::ScopedTryLock l(lock); if (l.isLocked()) { mix.collect(); for (auto& t : tracks) t->params.collect(); } }
    const double s = seekTo.load();
    return s >= 0 ? s : shown.load();
}

int Engine::add(const juce::String& path) {
    if (!juce::File::isAbsolutePath(path)) raise("Hace falta la ruta completa: " + path);
    const juce::File file(path);
    if (!file.existsAsFile()) raise("No existe: " + path);
    std::unique_ptr<juce::AudioFormatReader> reader(formats.createReaderFor(file));
    if (!reader) raise("Formato de audio no reconocido: " + file.getFileName());
    if (reader->lengthInSamples <= 0) raise("El audio está vacío: " + file.getFileName());
    if (reader->lengthInSamples > std::numeric_limits<int>::max() - 65536) raise("El audio es demasiado largo: " + file.getFileName());
    if (reader->sampleRate < 8000 || reader->sampleRate > 192000) raise("Frecuencia de muestreo no admitida: " + file.getFileName());

    auto s = std::make_shared<Source>();
    s->file = file; s->rate = reader->sampleRate;
    const int length = (int) reader->lengthInSamples, channels = std::min(2, (int) reader->numChannels);
    s->audio.setSize(channels, length);
    if (!reader->read(s->audio.getArrayOfWritePointers(), channels, 0, length)) raise("No se pudo leer: " + file.getFileName());
    s->measure();

    auto t = std::make_shared<Track>();
    t->source = t->current = t->repaired = s;
    t->voice.processor.prepare(s->rate, channels);
    t->voice.input.setSize(4, 16384); t->voice.output.setSize(4, Processor::maxBlock); t->voice.removed.setSize(2, Processor::maxBlock);
    const juce::ScopedLock l(lock);
    t->id = nextId++;
    update(t);
    tracks.push_back(t); publishMix();
    return t->id;
}

std::shared_ptr<Track> Engine::find(int id) {
    const juce::ScopedLock l(lock);
    for (auto& t : tracks) if (t->id == id) return t;
    raise("No existe el canal " + juce::String(id)); return {};
}

void Engine::remove(int id) {
    const juce::ScopedLock l(lock);
    auto t = find(id); ++t->version;
    tracks.erase(std::find(tracks.begin(), tracks.end(), t)); publishMix();
}

void Engine::publishMix() {
    auto m = std::make_unique<Mix>(); m->tracks = tracks;
    for (auto& t : tracks) m->duration = std::max(m->duration, (double) t->source->length() / t->source->rate);
    mix.publish(std::move(m));
}

std::unique_ptr<Params> Engine::makeParams(const Track& t) {
    auto p = std::make_unique<Params>();
    const auto& s = *t.current;
    p->source = t.current;
    p->chain = t.chain; p->curveGain = makeCurve(t.chain); p->level = t.level;
    p->ride = t.ride; p->rideHop = std::max(1, (int) (s.rate / 100));
    p->spans = makeSpans(t.chain, t.cuts, t.soft, s.envelope, s.hop, s.rate, s.length());
    p->edits = makeEnvelope(t.chain, t.edits, s.rate, s.length());
    return p;
}

/// Copia para un cálculo aparte, con su propia ganancia de niveles.
std::unique_ptr<Params> Engine::snapshot(const Track& t) {
    const juce::ScopedLock l(lock);
    auto p = makeParams(t); p->level = std::make_shared<std::atomic<float>>(1.0f);
    return p;
}

/// Con el candado tomado.
void Engine::update(const std::shared_ptr<Track>& t) {
    const int version = ++t->version;
    t->params.publish(makeParams(*t));
    if (!(t->chain.on & PB_LEVELS)) return;
    std::shared_ptr<Params> copy = snapshot(*t);
    pool.addJob([this, t, copy, version] {
        auto stop = [&] { return closing || t->version != version; };
        const float g = measureLevel(*copy, stop);
        const juce::ScopedLock l(lock); // que uno viejo no pise al nuevo
        if (stop()) return;
        t->level->store(g);
        const auto ride = copy->chain.level_ride > 0 ? copy->ride : nullptr;
        if (ride != t->ride) { t->ride = ride; t->params.publish(makeParams(*t)); }
        t->measured = version;
    });
}

bool Engine::busy(int id) {
    const juce::ScopedLock l(lock); auto t = find(id);
    return (t->chain.on & PB_LEVELS) && t->measured != t->version;
}

pb_track_info Engine::info(int id) {
    const juce::ScopedLock l(lock); const auto& s = *find(id)->current;
    return { s.rate, (double) s.length() / s.rate, s.channels(), s.peak };
}

// MARK: Alinear y respiraciones

static std::vector<float> mono(const Source& s) {
    std::vector<float> m(s.audio.getReadPointer(0), s.audio.getReadPointer(0) + s.length());
    if (s.channels() == 2) { const auto* r = s.audio.getReadPointer(1); for (size_t i = 0; i < m.size(); ++i) m[i] = 0.5f * (m[i] + r[i]); }
    return m;
}

/// La referencia, a `rate` y con `n` muestras. Solo para analizar y restar: alcanza con interpolar en línea recta.
static std::vector<float> monoAt(const Source& s, double rate, int n, int& filled) {
    const auto from = mono(s);
    const double ratio = s.rate / rate;
    filled = (int) std::min<double>(n, std::floor((double) from.size() / ratio));
    std::vector<float> out((size_t) n, 0.0f);
    for (int i = 0; i < filled; ++i) {
        const double at = i * ratio; const auto k = (size_t) at; const float f = (float) (at - (double) k);
        out[(size_t) i] = from[k] + f * ((k + 1 < from.size() ? from[k + 1] : 0.0f) - from[k]);
    }
    return out;
}

pb_repair_result Engine::repair(int id, const pb_repair& r, pb_progress progress, void* context) {
    if (r.bleed_id == id) raise("La filtración tiene que venir de otro canal, no del mismo");
    if (r.guide_id == id) raise("El guía tiene que ser otro canal");
    auto amount = [](double v) { return v > 0 ? std::min(v, 100.0) : 0.0; };
    const double declick = amount(r.declick), bleed = r.bleed_id >= 0 ? amount(r.bleed_amount) : 0, align = r.guide_id >= 0 ? amount(r.align_amount) : 0;
    auto t = find(id);
    const auto reference = bleed > 0 ? find(r.bleed_id) : nullptr, guide = align > 0 ? find(r.guide_id) : nullptr;
    const auto& original = *t->source;
    if (guide && (original.length() < original.rate / 2 || guide->source->length() < guide->source->rate / 2))
        raise("El audio es demasiado corto para alinear (hace falta medio segundo)");

    // Cada paso ocupa su parte del avance total.
    struct Part { pb_progress f; void* context; double from = 0, size = 0; } part { progress, context };
    const double total = (declick > 0 ? 1 : 0) + (bleed > 0 ? 4 : 0) + (align > 0 ? 3 : 0);
    auto begin = [&](double weight) { part.from += part.size; part.size = weight / std::max(total, 1.0); };
    const Step step = [&](double d) { if (part.f && !part.f(part.from + d * part.size, part.context)) raise("Cancelado"); };

    pb_repair_result out { 0, 0 };
    std::shared_ptr<const Source> result = t->source;
    if (total > 0) {
        auto s = std::make_shared<Source>();
        s->file = original.file; s->rate = original.rate; s->audio.makeCopyOf(original.audio);
        const int n = (int) original.length();
        if (declick > 0) {
            begin(1); out.clicks = removeClicks(s->audio, s->rate, declick, step);
            for (int c = 0; c < s->channels(); ++c)
                for (int i = 0; i < n; ++i) if (const float d = original.audio.getSample(c, i) - s->audio.getSample(c, i); d != 0) s->clicked[c].emplace_back(i, d);
        }
        if (bleed > 0) {
            begin(4); int filled = 0;
            const auto ref = monoAt(*reference->source, s->rate, n, filled);
            s->bled.makeCopyOf(s->audio);
            out.bleed_removed_db = removeBleed(s->audio, ref, s->rate, bleed, step);
            for (int c = 0; c < s->channels(); ++c) juce::FloatVectorOperations::subtract(s->bled.getWritePointer(c), s->audio.getReadPointer(c), n);
        }
        if (align > 0) {
            begin(3); int guided = 0;
            const auto lead = monoAt(*guide->source, s->rate, n, guided);
            const auto dub = mono(*s);
            auto p = ta_defaults();
            p.sample_rate = (float) s->rate;
            p.hop = juce::roundToInt(s->rate * 256 / 48000); p.frame_len = 4 * p.hop;
            p.band_frames = juce::roundToInt(0.430 * s->rate / p.hop);
            p.search_radius = juce::roundToInt(0.009 * s->rate);
            p.tightness = (float) (align / 100);
            p.onset_weight = 0.6f; p.step_penalty = 0.15f;
            juce::AudioBuffer<float> moved(s->channels(), n);
            const auto report = +[](double d, void* c) -> int32_t { auto& q = *static_cast<Part*>(c); return !q.f || q.f(q.from + d * q.size, q.context); };
            const int status = ta_align_shared(&p, lead.data(), guided, dub.data(), s->audio.getArrayOfReadPointers(),
                                               moved.getArrayOfWritePointers(), s->channels(), n, report, &part);
            if (status > 0) raise("Cancelado");
            if (status < 0) raise("No se pudo alinear: el audio es muy corto o no alcanza la memoria");
            s->audio = std::move(moved);
        }
        s->measure();
        result = s;
    }
    if (progress && !progress(1.0, context)) raise("Cancelado");
    {
        const juce::ScopedLock a(t->arranging);
        {
            const juce::ScopedLock l(lock);
            find(id); // pudo quitarse mientras tanto
            t->repaired = std::move(result);
            if (t->plan.clips.empty()) { t->current = t->repaired; t->pieces.clear(); t->used.clear(); t->arranged = nullptr; update(t); }
        }
    }
    arrange(t);
    return out;
}

// MARK: Frases

/// Arma `current` con la base y el plan. Solo rehace las piezas que cambiaron.
void Engine::arrange(const std::shared_ptr<Track>& t) {
    const juce::ScopedLock a(t->arranging);
    Track::Plan plan; std::shared_ptr<const Source> base, old;
    { const juce::ScopedLock l(lock); plan = t->plan; base = t->repaired; old = t->current; }
    if (plan.clips.empty()) {
        if (t->pieces.empty()) return;
        const juce::ScopedLock l(lock);
        t->current = base; t->pieces.clear(); t->used.clear(); t->arranged = nullptr; update(t); return;
    }
    std::vector<std::shared_ptr<const Source>> used { base };
    auto pieces = phr::layout(base->audio, base->rate, plan.clips.data(), (int) plan.clips.size(), plan.points.data(), [&](int other) -> const juce::AudioBuffer<float>* {
        const juce::ScopedLock l(lock);
        for (auto& o : tracks) if (o->id == other && std::abs(o->repaired->rate - base->rate) < 1) { used.push_back(o->repaired); return &used.back()->audio; }
        return nullptr;
    });
    const bool keep = t->arranged == base.get() && !t->pieces.empty();
    if (keep && pieces == t->pieces) return;
    if (t->stiffOf != base.get()) { t->stiff = std::make_shared<std::vector<uint8_t>>(phr::rigid(base->audio, base->rate)); t->stiffOf = base.get(); }
    auto s = std::make_shared<Source>();
    s->file = base->file; s->rate = base->rate; s->clicked[0] = base->clicked[0]; s->clicked[1] = base->clicked[1]; s->bled.makeCopyOf(base->bled);
    s->audio.makeCopyOf(keep ? old->audio : base->audio);
    phr::render(s->audio, base->audio, s->rate, pieces, keep ? t->pieces : std::vector<phr::Piece>(), *t->stiff);
    // El análisis de eses y golpes de P cuesta más que todo lo demás junto: ahora solo si el canal lo usa.
    s->measureLevels(); s->analysis = old->analysis; s->analysed = false;
    bool needed;
    { const juce::ScopedLock l(lock); needed = (t->chain.on & (PB_ESS | PB_POPS)) != 0; }
    if (needed) { s->analysis = analyse(s->audio, s->rate); s->analysed = true; }
    { const juce::ScopedLock l(lock); t->current = std::move(s); t->pieces = std::move(pieces); t->used = std::move(used); t->arranged = base.get(); update(t); }
    if (!needed) pool.addJob([this, t] { if (!closing) analyseCurrent(t); });
}

void Engine::analyseCurrent(const std::shared_ptr<Track>& t) {
    std::shared_ptr<const Source> s;
    { const juce::ScopedLock l(lock); s = t->current; }
    if (s->analysed) return;
    auto full = std::make_shared<Source>(*s);
    full->analysis = analyse(full->audio, full->rate); full->analysed = true;
    const juce::ScopedLock l(lock);
    if (t->current == s) t->current = std::move(full); // mismo sello: no vuelve a cebar
}

void Engine::setClips(int id, Track::Plan plan) {
    const int points = (int) plan.points.size();
    for (auto& c : plan.clips) if (c.point_count < 0 || c.point_first < 0 || (int64_t) c.point_first + c.point_count > points) raise("Mapa de frases inválido");
    auto t = find(id);
    { const juce::ScopedLock l(lock); t->plan = std::move(plan); }
    arrange(t);
}

/// Los rasgos del audio de un canal, calculados una vez por audio.
std::shared_ptr<const phr::Features> Engine::featuresOf(const std::shared_ptr<Track>& t, bool current, const phr::Tick& tick) {
    std::shared_ptr<const Source> s;
    {
        const juce::ScopedLock l(lock);
        s = current ? t->current : t->repaired;
        if (t->features && t->featuresOf == s->stamp) return t->features;
    }
    auto f = std::make_shared<phr::Features>(phr::features(mono(*s), s->rate, tick));
    const juce::ScopedLock l(lock);
    t->features = f; t->featuresOf = s->stamp;
    return f;
}

int Engine::analyzePhrases(int id, int guide, const pb_align_options& o, double from, double to, pb_phrase* out, int capacity,
                           pb_point* points, int pointCapacity, int& pointTotal, pb_progress progress, void* context) {
    if (guide == id) raise("El guía tiene que ser otro canal");
    if (!out || capacity < 0 || pointCapacity < 0 || (!points && pointCapacity > 0)) raise("Datos inválidos para analizar");
    auto t = find(id), g = find(guide);
    auto value = [](double v, double lo, double hi, double otherwise) { return std::isfinite(v) ? juce::jlimit(lo, hi, v) : otherwise; };
    const phr::Options options { value(o.amount, 0, 100, 100) / 100, value(o.max_stretch, 1, 3, 1.35), value(o.search_ms, 100, 3000, 1000), 0.25 + value(o.strictness, 0, 100, 50) / 100 * 0.6 };
    auto step = [&](double base, double size) -> phr::Tick { return [=](double d) { if (progress && !progress(base + size * d, context)) raise("Cancelado"); }; };
    const auto lead = featuresOf(g, true, step(0, 0.4)), own = featuresOf(t, false, step(0.4, 0.4));
    double duration;
    { const juce::ScopedLock l(lock); duration = (double) t->repaired->length() / t->repaired->rate; }
    const auto found = phr::analyze(*own, *lead, duration, options, from, to, step(0.8, 0.2));
    if ((int) found.phrases.size() > capacity || (int) found.points.size() > pointCapacity) raise("No caben las frases");
    std::copy(found.phrases.begin(), found.phrases.end(), out);
    std::copy(found.points.begin(), found.points.end(), points);
    pointTotal = (int) found.points.size();
    return (int) found.phrases.size();
}

int Engine::match(int id, int guide, double start, double end, double radius, pb_candidate* out, int capacity) {
    if (!out || capacity < 0 || !(end > start)) raise("Datos inválidos para buscar un relleno");
    auto t = find(id), g = find(guide);
    const phr::Tick none = [](double) {};
    const auto lead = featuresOf(g, true, none), own = featuresOf(t, false, none);
    const auto found = phr::match(*own, *lead, start, end, radius);
    const int n = std::min(capacity, (int) found.size());
    std::copy(found.begin(), found.begin() + n, out);
    return n;
}

int Engine::findBreaths(int id, pb_breath* out, int capacity) {
    std::shared_ptr<const Source> s;
    { const juce::ScopedLock l(lock); s = find(id)->current; }
    if (!out || capacity < 0) raise("Datos inválidos para buscar respiraciones");
    const auto found = detectBreaths(mono(*s), s->rate);
    const int n = std::min(capacity, (int) found.size());
    std::copy(found.begin(), found.begin() + n, out);
    return n;
}

int Engine::findSilences(int id, double below, double longer, pb_range* out, int capacity) {
    std::shared_ptr<const Source> s;
    { const juce::ScopedLock l(lock); s = find(id)->current; }
    if (!out || capacity < 0 || !std::isfinite(below) || !(longer >= 0)) raise("Datos inválidos para buscar pausas");
    const auto found = pb::findSilences(s->envelope, s->hop, s->length(), (float) std::pow(10.0, below / 20), (int64_t) (std::min(longer, 1e7) * s->rate / 1000));
    const int n = std::min(capacity, (int) found.size());
    for (int i = 0; i < n; ++i) out[i] = { (double) found[(size_t) i].first / s->rate, (double) found[(size_t) i].second / s->rate };
    return n;
}

void Engine::setEdits(int id, std::vector<pb_edit> edits) {
    auto bad = [](const pb_edit& e) { return !std::isfinite(e.start) || !std::isfinite(e.end) || !(e.end > e.start); };
    edits.erase(std::remove_if(edits.begin(), edits.end(), bad), edits.end());
    for (auto& e : edits) {
        auto fade = [](double v) { return v >= 0 ? std::min(v, 60000.0) : 0.0; };
        e.fade_out_ms = fade(e.fade_out_ms); e.fade_in_ms = fade(e.fade_in_ms);
        e.depth_db = e.depth_db >= -100 ? std::min(e.depth_db, 0.0) : -100.0;
    }
    const juce::ScopedLock l(lock); auto t = find(id); t->edits = std::move(edits); update(t);
}

void Engine::setChain(int id, const pb_chain& c) {
    std::shared_ptr<Track> t;
    { const juce::ScopedLock l(lock); t = find(id); }
    if (c.on & (PB_ESS | PB_POPS)) analyseCurrent(t); // antes de publicar una cadena que lo necesita
    const juce::ScopedLock l(lock); t->chain = sanitize(c); update(t);
}
void Engine::setRanges(int id, std::vector<pb_range> cuts, std::vector<pb_range> soft) {
    const juce::ScopedLock l(lock); auto t = find(id); t->cuts = std::move(cuts); t->soft = std::move(soft); update(t);
}

// MARK: Escucha

void Engine::audioDeviceIOCallbackWithContext(const float* const*, int, float* const* out, int channels, int n, const juce::AudioIODeviceCallbackContext&) {
    for (int c = 2; c < channels; ++c) if (out[c]) juce::FloatVectorOperations::clear(out[c], n);
    if (channels >= 2 && out[0] && out[1]) return render(out[0], out[1], n, deviceRate);
    if (channels < 1 || !out[0]) return;
    float right[Processor::maxBlock]; // salida mono: mezcla los dos lados
    for (int i = 0; i < n; i += Processor::maxBlock) {
        const int k = std::min(Processor::maxBlock, n - i);
        render(out[0] + i, right, k, deviceRate);
        for (int j = 0; j < k; ++j) out[0][i + j] = 0.5f * (out[0][i + j] + right[j]);
    }
}

void Engine::render(float* left, float* right, int n, double rate) {
    const juce::ScopedNoDenormals quick;
    for (int i = 0; i < n; i += Processor::maxBlock) slice(left + i, right + i, std::min(Processor::maxBlock, n - i), rate);
}

void Engine::slice(float* left, float* right, int n, double rate) {
    juce::FloatVectorOperations::clear(left, n); juce::FloatVectorOperations::clear(right, n);
    mix.take();
    auto* m = mix.get();
    if (std::exchange(lastRate, rate) != rate) running = priming = false; // cambió la salida: ceba de nuevo desde donde iba
    const double jump = seekTo.load();
    const uint32_t solo = removedTool.load();
    const bool want = wantPlay.load(), stopping = running && (!want || jump >= 0);
    int starts = 0; // start() ceba el procesador: repartidos entre slices para no pasarse del tiempo
    if (!running) {
        if (jump >= 0) { now = jump; shown = now; double j = jump; seekTo.compare_exchange_strong(j, none); priming = false; }
        if (!want || !m || m->tracks.empty()) { priming = false; return; }
        if (!std::exchange(priming, true)) for (auto& t : m->tracks) t->voice.stale = true;
        // Ceba en silencio y sin avanzar; suenan todos juntos cuando no falta ninguno.
        bool waiting = false;
        for (auto& t : m->tracks) {
            t->take();
            if (!(pairLeft >= 0 ? t->id == pairLeft || t->id == pairRight : t->audible.load()) || !t->voice.stale) continue;
            if (starts < maxStarts) { t->start(now, rate, solo); ++starts; } else waiting = true;
        }
        // Con muchos canales, el slice que ceba no mezcla además.
        if (waiting || (starts > 0 && (int) m->tracks.size() > maxStarts)) return;
        priming = false;
    }
    const bool starting = !std::exchange(running, true);

    const float listenTo = processed ? 1.0f : 0.0f, monitorTo = monitorGain;
    if (starting) monitor = monitorTo; // sin rampa desde un volumen viejo (ya hay fundido de entrada)
    const float step = (float) (n / (0.02 * rate)); // los cambios de volumen tardan unos 20 ms
    auto toward = [step](float from, float to) { return from + juce::jlimit(-step, step, to - from); };
    const float listenEnd = toward(listen, listenTo);
    const int left_ = pairLeft, right_ = pairRight; const bool centre = pairCentre;
    if (m) for (auto& t : m->tracks) {
        auto& v = t->voice;
        t->take();
        const float target = left_ >= 0 ? (t->id == left_ || t->id == right_ ? 1.0f : 0.0f) : t->audible ? 1.0f : 0.0f;
        if (starting) v.gain = target; else if (v.stale) v.gain = 0;
        const float from = v.gain, to = toward(from, target);
        v.gain = to;
        if (from == 0 && to == 0) { v.stale = true; continue; }
        if (v.stale) {
            if (starts >= maxStarts) { v.gain = 0; continue; } // lo intenta en el siguiente slice
            t->start(now, rate, solo); ++starts;
        }
        t->render(n, rate, solo);
        const int ch = v.source->channels();
        for (int side = 0; side < 2; ++side) {
            const auto* wet = v.output.getReadPointer(ch == 2 ? side : 0); const auto* raw = v.output.getReadPointer(ch == 2 ? side + 2 : 2);
            auto* out = side == 0 ? left : right;
            if (left_ >= 0 && right_ >= 0 && !centre && (t->id == left_) != (side == 0)) continue; // la guía a un lado, el canal al otro
            for (int i = 0; i < n; ++i) {
                const float f = (float) i / (float) n, g = from + (to - from) * f, w = listen + (listenEnd - listen) * f;
                out[i] += (raw[i] + (wet[i] - raw[i]) * w) * g;
            }
        }
    }
    listen = listenEnd;

    float top = 0;
    for (int i = 0; i < n; ++i) {
        const float f = (float) i / (float) n;
        float g = monitor + (monitorTo - monitor) * f;
        if (starting) g *= std::min(1.0f, (float) i / 128);
        if (stopping) g *= 1 - f;
        left[i] *= g; right[i] *= g;
        top = std::max({ top, std::abs(left[i]), std::abs(right[i]) });
        left[i] = juce::jlimit(-1.0f, 1.0f, left[i]); right[i] = juce::jlimit(-1.0f, 1.0f, right[i]);
    }
    monitor = monitorTo; keepMax(masterPeak, top);

    now += n / rate;
    if (stopping) { running = false; if (jump < 0) shown = now; return; }
    shown = now;
    if (m && now >= m->duration) { running = false; wantPlay = false; }
}

// MARK: Sin tiempo real

/// Pasa el canal completo por la cadena y entrega exactamente la duración del original.
bool Engine::offline(const Params& p, const Sink& sink, uint32_t removed, float* db) {
    const juce::ScopedNoDenormals quick;
    const auto& s = *p.source;
    Processor x; x.prepare(s.rate, s.channels()); x.setParams(&p); x.reset();
    juce::AudioBuffer<float> b(2, Processor::maxBlock), taken(2, Processor::maxBlock);
    taken.clear();
    const int late = x.latency();
    for (int64_t in = 0, end = s.length() + late; in < end;) {
        const int n = (int) std::min<int64_t>(Processor::maxBlock, end - in);
        s.read(b.getArrayOfWritePointers(), in, n);
        const Probe probe { removed, { taken.getWritePointer(0), taken.getWritePointer(1) }, db };
        x.process(b.getArrayOfWritePointers(), n, in, removed ? &probe : nullptr);
        const int skip = (int) juce::jlimit<int64_t>(0, n, late - in);
        auto& from = removed ? taken : b; // con `removed`, la salida es lo que quita (y db empieza en la misma muestra)
        float* out[] = { from.getWritePointer(0, skip), from.getWritePointer(1, skip) };
        if (db && skip > 0 && n > skip) std::memmove(db, db + skip, sizeof(float) * (size_t) (n - skip));
        if (n > skip && !sink(out, n - skip, x.reduction())) return false;
        in += n;
    }
    return true;
}

// Igualar niveles mide como BS.1770 (ponderación K y compuertas). level_db se lee como el promedio de picos de
// antes: en voz cantada equivale a level_db − 7 LUFS (medido en 19 voces: de 5.7 a 8), o sea −16 dB = −23 LUFS.
static constexpr double levelOffset = 7;

float Engine::measureLevel(Params& p, const std::function<bool()>& cancelled) {
    const auto& s = *p.source;
    Params q = p; q.chain.on &= ~(uint32_t) PB_LEVELS;
    const int column = std::max(1, (int) (s.rate / 100));
    using Array = juce::dsp::IIR::ArrayCoefficients<double>;
    juce::dsp::IIR::Filter<double> shelf[2], high[2];
    for (int c = 0; c < 2; ++c) {
        // Los dos filtros K de BS.1770, para cualquier frecuencia de muestreo.
        const double k = std::tan(juce::MathConstants<double>::pi * 1681.974450955533 / s.rate), Q = 0.7071752369554196,
                     vh = std::pow(10.0, 3.999843853973347 / 20), vb = std::pow(vh, 0.4996667741545416);
        shelf[c].coefficients = new juce::dsp::IIR::Coefficients<double>(vh + vb * k / Q + k * k, 2 * (k * k - vh), vh - vb * k / Q + k * k, 1 + k / Q + k * k, 2 * (k * k - 1), 1 - k / Q + k * k);
        const double h = std::tan(juce::MathConstants<double>::pi * 38.13547087602444 / s.rate), hq = 0.5003270373238773, a0 = 1 + h / hq + h * h;
        high[c].coefficients = new juce::dsp::IIR::Coefficients<double>(a0, -2 * a0, a0, a0, 2 * (h * h - 1), 1 - h / hq + h * h);
    }
    std::vector<double> power; std::vector<float> peaks; double sum = 0; float top = 0; int filled = 0;
    const bool done = offline(q, [&](float* const* a, int n, float) {
        for (int i = 0; i < n; ++i) {
            for (int c = 0; c < s.channels(); ++c) { const double v = high[c].processSample(shelf[c].processSample(a[c][i])); sum += v * v; top = std::max(top, std::abs(a[c][i])); }
            if (++filled == column) { power.push_back(sum / column); peaks.push_back(top); sum = 0; top = 0; filled = 0; }
        }
        return !cancelled();
    });
    if (filled) { power.push_back(sum / filled); peaks.push_back(top); }
    p.ride = nullptr;
    const int blocks = (int) power.size();
    if (!done || blocks == 0) return 1;
    auto lufs = [](double v) { return -0.691 + 10 * std::log10(v + 1e-20); };
    auto windows = [&](const std::vector<double>& v, int half) { // media centrada
        std::vector<double> total((size_t) blocks + 1, 0.0), out((size_t) blocks);
        for (int i = 0; i < blocks; ++i) total[(size_t) i + 1] = total[(size_t) i] + v[(size_t) i];
        for (int i = 0; i < blocks; ++i) { const int a = std::max(0, i - half), b = std::min(blocks, i + half + 1); out[(size_t) i] = (total[(size_t) b] - total[(size_t) a]) / (b - a); }
        return out;
    };
    auto integrated = [&](const std::vector<double>& v) { // bloques de 400 ms cada 100, compuertas de −70 y −10
        std::vector<double> m;
        for (int i = 0; i + 40 <= blocks || i == 0; i += 10) { double e = 0; const int b = std::min(blocks, i + 40); for (int j = i; j < b; ++j) e += v[(size_t) j]; m.push_back(e / (b - i)); }
        auto mean = [&](double gate) { double e = 0; int n = 0; for (double x : m) if (lufs(x) > gate) { e += x; ++n; } return n ? e / n : 0.0; };
        const double first = mean(-70);
        return first > 0 ? lufs(mean(std::max(-70.0, lufs(first) - 10))) : -200.0;
    };
    double loud = integrated(power);
    if (loud <= -70) return 1;
    if (p.chain.level_ride > 0) {
        // Por frases: ventana de 1,5 s centrada (se anticipa) sobre lo cantado. En silencios y respiraciones se congela.
        const auto momentary = windows(power, 20);
        std::vector<double> active((size_t) blocks, 0.0), count((size_t) blocks, 0.0), gain((size_t) blocks, 0.0);
        for (int i = 0; i < blocks; ++i) if (lufs(momentary[(size_t) i]) > loud - 18 && lufs(power[(size_t) i]) > loud - 22) { active[(size_t) i] = power[(size_t) i]; count[(size_t) i] = 1; }
        const auto e = windows(active, 75), n = windows(count, 75);
        int first = -1;
        for (int i = 0; i < blocks; ++i) {
            if (count[(size_t) i] > 0) {
                gain[(size_t) i] = juce::jlimit(-9.0, 9.0, (loud - lufs(e[(size_t) i] / n[(size_t) i])) * p.chain.level_ride / 100);
                if (first < 0) first = i;
            } else if (i > 0) gain[(size_t) i] = gain[(size_t) i - 1];
        }
        for (int i = 0; i < first; ++i) gain[(size_t) i] = gain[(size_t) first];
        gain = windows(windows(gain, 20), 20);
        auto ride = std::make_shared<std::vector<float>>((size_t) blocks);
        for (int i = 0; i < blocks; ++i) {
            const auto g = (float) std::pow(10.0, gain[(size_t) i] / 20);
            (*ride)[(size_t) i] = g; power[(size_t) i] *= (double) g * g; peaks[(size_t) i] *= g;
        }
        p.ride = std::move(ride);
        loud = integrated(power);
    }
    // Nunca empuja el pico por encima de −1 dBFS.
    const float highest = *std::max_element(peaks.begin(), peaks.end());
    const auto gain = (float) std::pow(10.0, (p.chain.level_db - levelOffset - loud) / 20);
    return highest > 0 ? std::min(gain, 0.891f / highest) : gain;
}

int Engine::renderPeaks(int id, double perSecond, float* up, float* down, float* reduction, int capacity) {
    auto t = find(id);
    auto p = snapshot(*t); const int version = t->version;
    const auto& s = *p->source;
    if (!(perSecond > 0) || perSecond > s.rate || !up || !down || capacity < 1) raise("Datos inválidos para dibujar la onda");
    auto stop = [&] { return t->version != version || closing; };
    if (p->has(PB_LEVELS)) p->level->store(measureLevel(*p, stop));
    int written = 0; int64_t at = 0;
    const bool done = offline(*p, [&](float* const* a, int n, float r) {
        for (int i = 0; i < n; ++i, ++at) {
            const auto column = (int64_t) ((double) at * perSecond / s.rate);
            if (column >= capacity) return true;
            const auto k = (size_t) column;
            if (column >= written) { up[k] = down[k] = 0; if (reduction) reduction[k] = 0; written = (int) column + 1; }
            for (int c = 0; c < s.channels(); ++c) { up[k] = std::max(up[k], a[c][i]); down[k] = std::max(down[k], -a[c][i]); }
            if (reduction) reduction[k] = std::max(reduction[k], r);
        }
        return !stop();
    });
    if (!done) raise("Cancelado: el canal cambió");
    return written;
}

// MARK: Detalle y espectro

void Engine::renderRange(const Params& p, uint32_t what, int64_t from, int n, float* const* out) {
    const juce::ScopedNoDenormals quick;
    const auto& s = *p.source; const auto& c = p.chain;
    for (int ch = 0; ch < s.channels(); ++ch) juce::FloatVectorOperations::clear(out[ch], n);
    // Cuánto procesar antes para llegar con el mismo estado que al exportar: lo que tardan en soltarse las envolventes.
    double warm = 0.25;
    if (p.has(PB_DYNAMICS))
        warm = c.model == PB_MODEL_CURVE ? 2 * (c.release_ms + c.det_release_ms) / 1000 : c.model == PB_MODEL_OPTICAL ? 2.5
             : c.model == PB_MODEL_COLOR ? 2 * c.color_release_ms / 1000 : 3.0;
    warm = juce::jlimit(0.25, 6.0, warm);
    Processor x; x.prepare(s.rate, s.channels()); x.setParams(&p); x.reset();
    juce::AudioBuffer<float> b(2, Processor::maxBlock), taken(2, Processor::maxBlock);
    taken.clear();
    const int late = x.latency();
    const uint32_t removed = what == PB_VIEW_PROCESSED ? 0 : what;
    // En múltiplos de la grilla de bloques, como al exportar.
    const int64_t first = std::max<int64_t>(0, from - (int64_t) (warm * s.rate)) / Processor::maxBlock * Processor::maxBlock, end = std::min(from + n, s.length()) + late;
    const int64_t full = from - (int64_t) (0.25 * s.rate); // el último cuarto de segundo, entero
    for (int64_t in = first; in < end;) {
        const int k = (int) std::min<int64_t>(Processor::maxBlock, end - in);
        x.warming = in + k < full;
        s.read(b.getArrayOfWritePointers(), in, k);
        const Probe probe { removed, { taken.getWritePointer(0), taken.getWritePointer(1) }, nullptr };
        x.process(b.getArrayOfWritePointers(), k, in, removed ? &probe : nullptr);
        const int64_t at = in - late; // la muestra del archivo que sale primera
        const auto a = juce::jlimit<int64_t>(0, k, from - at), z = juce::jlimit<int64_t>(a, k, from + n - at);
        if (z > a) for (int ch = 0; ch < s.channels(); ++ch) juce::FloatVectorOperations::copy(out[ch] + (at + a - from), (removed ? taken : b).getReadPointer(ch, (int) a), (int) (z - a));
        in += k;
    }
}

juce::AudioBuffer<float> Engine::detail(Track& t, uint32_t what, int64_t from, int n, double& rate) {
    std::unique_ptr<Params> p;
    std::shared_ptr<const Source> original = t.source;
    {
        const juce::ScopedLock l(lock); // ajustes y ganancia de niveles, del mismo momento
        p = makeParams(t); p->level = std::make_shared<std::atomic<float>>(t.level->load());
    }
    const auto& s = *p->source; rate = s.rate;
    juce::AudioBuffer<float> out(s.channels(), n);
    out.clear();
    if (what == PB_VIEW_ORIGINAL) original->read(out.getArrayOfWritePointers(), from, n);
    else if (what == PB_DECLICK || what == PB_BLEED) s.readRemoved(what, out.getArrayOfWritePointers(), from, n);
    else if (what == PB_VIEW_PROCESSED || p->has(what)) {
        // Los tramos largos se reparten: cada parte se ceba sola, así que dan lo mismo y llegan antes.
        const int parts = juce::jlimit(1, juce::jmax(1, juce::jmin(4, juce::SystemStats::getNumCpus() / 2)), (int) (n / (0.4 * rate)));
        std::vector<std::thread> others;
        float* const left = out.getWritePointer(0); float* const right = out.getWritePointer(out.getNumChannels() - 1); // antes de repartir: pedirlos escribe en `out`
        auto part = [&](int k) {
            const int a = (int) ((int64_t) n * k / parts), z = (int) ((int64_t) n * (k + 1) / parts);
            float* to[] = { left + a, right + a };
            renderRange(*p, what, from + a, z - a, to);
        };
        for (int k = 1; k < parts; ++k) others.emplace_back(part, k);
        part(0);
        for (auto& o : others) o.join();
    }
    return out;
}

static bool drawable(uint32_t what) { return what == PB_VIEW_ORIGINAL || what == PB_VIEW_PROCESSED || what == PB_ESS || what == PB_POPS || what == PB_DECLICK || what == PB_BLEED; }

int Engine::renderView(int id, uint32_t what, double start, double end, float* lo, float* hi, float* rms, int columns) {
    auto t = find(id);
    const double rate = t->source->rate, length = (double) t->source->length() / rate;
    if (!drawable(what) || !lo || !hi || columns < 1 || !(end > start) || !std::isfinite(start) || !std::isfinite(end)) raise("Datos inválidos para ver el tramo");
    const auto from = (int64_t) std::llround(juce::jlimit(0.0, length, start) * rate), to = std::max(from + 1, (int64_t) std::llround(juce::jlimit(0.0, length, end) * rate));
    if (to - from > std::numeric_limits<int>::max() / 4) raise("El tramo es demasiado largo");
    double unused = 0;
    const int n = (int) (to - from);
    const auto b = detail(*t, what, from, n, unused);
    for (int k = 0; k < columns; ++k) {
        const int a = (int) ((int64_t) k * n / columns), z = std::min(n, std::max(a + 1, (int) ((int64_t) (k + 1) * n / columns)));
        float low = b.getSample(0, a), high = low; double square = 0;
        for (int c = 0; c < b.getNumChannels(); ++c) for (int i = a; i < z; ++i) { const float v = b.getSample(c, i); low = std::min(low, v); high = std::max(high, v); square += (double) v * v; }
        lo[k] = low; hi[k] = high;
        if (rms) rms[k] = (float) std::sqrt(square / ((z - a) * b.getNumChannels()));
    }
    return columns;
}

int Engine::renderSpectrum(int id, uint32_t what, double start, double end, float* db, int columns, int rows) {
    auto t = find(id);
    const double rate = t->source->rate, length = (double) t->source->length() / rate;
    if (!drawable(what) || !db || columns < 1 || rows < 1 || !(end > start) || !std::isfinite(start) || !std::isfinite(end)) raise("Datos inválidos para el espectrograma");
    start = juce::jlimit(0.0, length, start); end = juce::jlimit(start, length, end);
    constexpr int order = 12, size = 1 << order;
    const auto from = (int64_t) (start * rate) - size / 2, to = (int64_t) (end * rate) + size / 2;
    if (to - from > std::numeric_limits<int>::max() / 4) raise("El tramo es demasiado largo");
    double unused = 0;
    const auto audio = detail(*t, what, from, (int) (to - from), unused);
    const juce::dsp::FFT fft(order);
    std::vector<float> window(size), work(size * 2), power(size / 2 + 1);
    for (int i = 0; i < size; ++i) window[(size_t) i] = 0.5f - 0.5f * std::cos(juce::MathConstants<float>::twoPi * (float) i / (float) size);
    const double bin = rate / size, scale = 4.0 / size; // un seno a tope da 0 dB
    for (int k = 0; k < columns; ++k) {
        const auto at = juce::jlimit<int64_t>(0, audio.getNumSamples() - size, (int64_t) ((start + (end - start) * (k + 0.5) / columns) * rate) - size / 2 - from);
        std::fill(power.begin(), power.end(), 0.0f);
        for (int c = 0; c < audio.getNumChannels(); ++c) {
            const auto* x = audio.getReadPointer(c, (int) at);
            for (int i = 0; i < size; ++i) { work[(size_t) i] = x[i] * window[(size_t) i]; work[(size_t) (size + i)] = 0; }
            fft.performRealOnlyForwardTransform(work.data(), true);
            for (size_t b = 0; b < power.size(); ++b) power[b] = std::max(power[b], work[2 * b] * work[2 * b] + work[2 * b + 1] * work[2 * b + 1]);
        }
        for (int row = 0; row < rows; ++row) { // el pico dentro de la franja; si es más angosta que un casillero, interpolado
            const double a = 40 * std::pow(500.0, (double) row / rows), b = 40 * std::pow(500.0, (double) (row + 1) / rows);
            double v = 0;
            if (b - a < bin) {
                const double x = std::sqrt(a * b) / bin; const int i = (int) x;
                if (i + 1 < (int) power.size()) v = power[(size_t) i] + (x - i) * (power[(size_t) i + 1] - power[(size_t) i]);
            } else for (int i = (int) std::ceil(a / bin); i <= (int) (b / bin) && i < (int) power.size(); ++i) v = std::max(v, (double) power[(size_t) i]);
            db[(size_t) row * (size_t) columns + (size_t) k] = (float) juce::jlimit(-110.0, 0.0, 10 * std::log10(v * scale * scale + 1e-20));
        }
    }
    return columns;
}

// MARK: Lo que quita una herramienta

static bool removable(uint32_t t) { return t == PB_ESS || t == PB_POPS || t == PB_DECLICK || t == PB_BLEED; }

void Engine::listenRemoved(uint32_t tool) {
    if (tool != 0 && !removable(tool)) raise("Esa herramienta no tiene una señal quitada para escuchar");
    removedTool = tool;
}

/// Con `dbPerColumn` sumado a la herramienta (solo Eses y Golpes de P), `up` trae cuántos dB baja cada columna.
int Engine::renderRemoved(int id, uint32_t tool, double perSecond, float* up, float* down, int capacity) {
    constexpr uint32_t dbPerColumn = PB_REMOVED_DB;
    const bool inDb = (tool & dbPerColumn) != 0; tool &= ~dbPerColumn;
    auto t = find(id);
    auto p = snapshot(*t); const int version = t->version;
    const auto& s = *p->source;
    const bool chainTool = tool == PB_ESS || tool == PB_POPS;
    if (!removable(tool) || (inDb && !chainTool) || !(perSecond > 0) || perSecond > s.rate || !up || !down || capacity < 1) raise("Datos inválidos para dibujar lo quitado");
    const int written = (int) std::min<int64_t>(capacity, (int64_t) ((double) (s.length() - 1) * perSecond / s.rate) + 1);
    std::fill(up, up + written, 0.0f); std::fill(down, down + written, 0.0f);
    int64_t at = 0;
    float db[Processor::maxBlock];
    auto put = [&](float* const* a, int n) {
        for (int i = 0; i < n; ++i, ++at) {
            const auto k = (int64_t) ((double) at * perSecond / s.rate);
            if (k >= written) return;
            if (inDb) up[k] = std::max(up[k], db[i]);
            else for (int c = 0; c < s.channels(); ++c) { up[k] = std::max(up[k], a[c][i]); down[k] = std::max(down[k], -a[c][i]); }
        }
    };
    auto stop = [&] { return t->version != version || closing; };
    bool done = true;
    if (chainTool) {
        if (p->has(tool)) done = offline(*p, [&](float* const* a, int n, float) { put(a, n); return !stop(); }, tool, inDb ? db : nullptr);
    } else {
        juce::AudioBuffer<float> b(2, 4096);
        while (done && at < s.length()) {
            const int n = (int) std::min<int64_t>(b.getNumSamples(), s.length() - at);
            s.readRemoved(tool, b.getArrayOfWritePointers(), at, n);
            const auto before = at; put(b.getArrayOfWritePointers(), n);
            if (at == before) break;
            done = !stop();
        }
    }
    if (!done) raise("Cancelado: el canal cambió");
    return written;
}

float Engine::exportTrack(int id, const juce::String& path, int bits, pb_progress progress, void* context) {
    auto t = find(id);
    auto p = snapshot(*t); const auto& s = *p->source;
    if (bits != 16 && bits != 24 && bits != 32) raise("Bits no admitidos: " + juce::String(bits));
    if (!juce::File::isAbsolutePath(path)) raise("Hace falta la ruta completa: " + path);
    const juce::File file(path);
    {
        const juce::ScopedLock l(lock);
        for (auto& o : tracks) if (file.getLinkedTarget() == o->source->file.getLinkedTarget() || (file.exists() && file.getFileIdentifier() != 0 && file.getFileIdentifier() == o->source->file.getFileIdentifier()))
            raise("Ese archivo es uno de los audios originales. Elegí otro nombre.");
    }
    bool cancelled = false; const bool levels = p->has(PB_LEVELS);
    auto report = [&](double d) { if (progress && !progress(d, context)) cancelled = true; return !cancelled; };
    if (levels) { p->level->store(measureLevel(*p, [&] { return !report(0); })); if (cancelled) raise("Cancelado"); }

    juce::TemporaryFile temp(file); // al lado del destino: solo lo reemplaza si todo salió bien
    float peak = 0;
    {
        std::unique_ptr<juce::OutputStream> stream = temp.getFile().createOutputStream();
        if (!stream) raise("No se puede escribir en " + file.getParentDirectory().getFullPathName());
        using Options = juce::AudioFormatWriterOptions;
        auto writer = juce::WavAudioFormat().createWriterFor(stream, Options{}.withSampleRate(s.rate).withNumChannels(s.channels()).withBitsPerSample(bits)
            .withSampleFormat(bits == 32 ? Options::SampleFormat::floatingPoint : Options::SampleFormat::integral));
        if (!writer) raise("No se pudo crear el WAV");
        bool wrote = true; int64_t done = 0;
        offline(*p, [&](float* const* a, int n, float) {
            for (int c = 0; c < s.channels(); ++c) for (int i = 0; i < n; ++i) peak = std::max(peak, std::abs(a[c][i]));
            wrote = writer->writeFromFloatArrays(a, s.channels(), n); done += n;
            return wrote && report((double) done / (double) s.length());
        });
        if (cancelled) raise("Cancelado");
        if (!wrote || !writer->flush()) raise("No se pudo escribir el archivo. ¿Queda espacio en el disco?");
    }
    if (!temp.overwriteTargetFileWithTemporary()) raise("No se pudo guardar " + file.getFullPathName());
    return peak;
}

} // namespace pb
