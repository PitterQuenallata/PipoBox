#include "Engine.h"

struct pb_engine { pb::Engine engine; };

namespace {
thread_local std::string lastError;
/// Ninguna excepción sale por la API C.
template <typename R, typename F> R guarded(R failed, F f) {
    try { return f(); }
    catch (const std::bad_alloc&) { lastError = "No alcanza la memoria"; }
    catch (const std::exception& e) { lastError = e.what(); }
    catch (...) { lastError = "Error desconocido"; }
    return failed;
}
std::vector<pb_range> list(const pb_range* r, int32_t n) { return r && n > 0 ? std::vector<pb_range>(r, r + n) : std::vector<pb_range>(); }
juce::String text(const char* s) { return s ? juce::String(juce::CharPointer_UTF8(s)) : juce::String(); }
}

pb_engine* pb_create(void) { return guarded<pb_engine*>(nullptr, [] { return new pb_engine; }); }
void pb_destroy(pb_engine* e) { delete e; }
const char* pb_last_error(void) { return lastError.c_str(); }
void pb_chain_defaults(pb_chain* c) { *c = pb::defaults(); }

int32_t pb_open_device(pb_engine* e) { return guarded(0, [&] { e->engine.openDevice(); return 1; }); }
int32_t pb_device_dropouts(pb_engine* e, double* load) { double l = 0; const int n = e->engine.dropouts(l); if (load) *load = l; return n; }
int32_t pb_render(pb_engine* e, float* l, float* r, int32_t n, double rate) {
    return guarded(0, [&] { if (!l || !r || n < 0 || !(rate >= 8000)) throw std::runtime_error("Datos inválidos"); e->engine.render(l, r, n, rate); return 1; });
}

int32_t pb_track_add(pb_engine* e, const char* path) { return guarded(-1, [&] { return e->engine.add(text(path)); }); }
int32_t pb_track_remove(pb_engine* e, int32_t id) { return guarded(0, [&] { e->engine.remove(id); return 1; }); }
int32_t pb_track_get_info(pb_engine* e, int32_t id, pb_track_info* out) {
    return guarded(0, [&] { *out = e->engine.info(id); return 1; });
}
int32_t pb_track_set_chain(pb_engine* e, int32_t id, const pb_chain* c) { return guarded(0, [&] { e->engine.setChain(id, *c); return 1; }); }
int32_t pb_track_set_ranges(pb_engine* e, int32_t id, const pb_range* cuts, int32_t nc, const pb_range* soft, int32_t ns) {
    return guarded(0, [&] { e->engine.setRanges(id, list(cuts, nc), list(soft, ns)); return 1; });
}
int32_t pb_track_set_edits(pb_engine* e, int32_t id, const pb_edit* edits, int32_t n) {
    return guarded(0, [&] { e->engine.setEdits(id, edits && n > 0 ? std::vector<pb_edit>(edits, edits + n) : std::vector<pb_edit>()); return 1; });
}
int32_t pb_track_find_silences(pb_engine* e, int32_t id, double below, double longer, pb_range* out, int32_t capacity) {
    return guarded(-1, [&] { return e->engine.findSilences(id, below, longer, out, capacity); });
}
int32_t pb_track_set_audible(pb_engine* e, int32_t id, int32_t on) { return guarded(0, [&] { e->engine.find(id)->audible = on != 0; return 1; }); }
int32_t pb_track_read_meter(pb_engine* e, int32_t id, pb_meter* m) {
    return guarded(0, [&] { auto t = e->engine.find(id); *m = { t->meterPeak.exchange(0), t->meterReduction.exchange(0) }; return 1; });
}

void pb_play(pb_engine* e) { e->engine.play(); }
void pb_pause(pb_engine* e) { e->engine.pause(); }
int32_t pb_is_playing(pb_engine* e) { return e->engine.playing(); }
void pb_seek(pb_engine* e, double s) { e->engine.seek(s); }
double pb_position(pb_engine* e) { return e->engine.position(); }
void pb_set_listen_processed(pb_engine* e, int32_t on) { e->engine.processed = on != 0; }
void pb_set_monitor_gain(pb_engine* e, double dB) { e->engine.monitorGain = (float) std::pow(10.0, juce::jlimit(-120.0, 24.0, dB) / 20); }
float pb_read_master_peak(pb_engine* e) { return e->engine.masterPeak.exchange(0); }

int32_t pb_track_render_peaks(pb_engine* e, int32_t id, double rate, float* up, float* down, float* reduction, int32_t capacity) {
    return guarded(-1, [&] { return e->engine.renderPeaks(id, rate, up, down, reduction, capacity); });
}
int32_t pb_track_set_listen_trim(pb_engine* e, int32_t id, double db) {
    return guarded(0, [&] { e->engine.find(id)->trim = std::isfinite(db) ? (float) std::pow(10.0, juce::jlimit(-24.0, 24.0, db) / 20) : 1.0f; return 1; });
}
int32_t pb_set_listen_removed(pb_engine* e, uint32_t tool) { return guarded(0, [&] { e->engine.listenRemoved(tool); return 1; }); }
int32_t pb_track_render_removed(pb_engine* e, int32_t id, uint32_t tool, double rate, float* up, float* down, int32_t capacity) {
    return guarded(-1, [&] { return e->engine.renderRemoved(id, tool, rate, up, down, capacity); });
}
int32_t pb_track_export(pb_engine* e, int32_t id, const char* path, int32_t bits, float* peak, pb_progress f, void* context) {
    return guarded(0, [&] { const float p = e->engine.exportTrack(id, text(path), bits, f, context); if (peak) *peak = p; return 1; });
}

int32_t pb_dynamics_curve(const pb_chain* c, const double* in, double* out, int32_t n) {
    return guarded(0, [&] { if (!c || !in || !out || n < 0) throw std::runtime_error("Datos inválidos"); pb::dynamicsCurve(*c, in, out, n); return 1; });
}
int32_t pb_track_is_busy(pb_engine* e, int32_t id) { return guarded(0, [&] { return e->engine.busy(id) ? 1 : 0; }); }
void pb_repair_none(pb_repair* r) { if (r) *r = { 0, -1, 0, -1, 0 }; }
int32_t pb_track_repair(pb_engine* e, int32_t id, const pb_repair* r, pb_repair_result* out, pb_progress f, void* context) {
    return guarded(0, [&] {
        if (!r) throw std::runtime_error("Datos inválidos");
        const auto result = e->engine.repair(id, *r, f, context);
        if (out) *out = result;
        return 1;
    });
}
void pb_align_defaults(pb_align_options* o) { if (o) *o = { 100, 1.35, 1000, 50 }; }
int32_t pb_track_analyze_phrases(pb_engine* e, int32_t id, int32_t guide, const pb_align_options* o, double from, double to, pb_phrase* out, int32_t capacity,
                                 pb_point* points, int32_t pointCapacity, int32_t* pointTotal, pb_progress f, void* context) {
    return guarded(-1, [&] {
        pb_align_options options; pb_align_defaults(&options);
        int total = 0;
        const int n = e->engine.analyzePhrases(id, guide, o ? *o : options, from, to, out, capacity, points, pointCapacity, total, f, context);
        if (pointTotal) *pointTotal = total;
        return n;
    });
}
int32_t pb_track_set_clips(pb_engine* e, int32_t id, const pb_clip* clips, int32_t count, const pb_point* points, int32_t pointCount) {
    return guarded(0, [&] {
        pb::Track::Plan plan;
        if (clips && count > 0) plan.clips.assign(clips, clips + count);
        if (points && pointCount > 0) plan.points.assign(points, points + pointCount);
        e->engine.setClips(id, std::move(plan)); return 1;
    });
}
int32_t pb_track_match(pb_engine* e, int32_t id, int32_t guide, double start, double end, double radius, pb_candidate* out, int32_t capacity) {
    return guarded(-1, [&] { return e->engine.match(id, guide, start, end, radius, out, capacity); });
}
void pb_set_listen_pair(pb_engine* e, int32_t left, int32_t right, int32_t center) { e->engine.pairCentre = center != 0; e->engine.pairRight = right; e->engine.pairLeft = left; }
int32_t pb_track_find_breaths(pb_engine* e, int32_t id, pb_breath* out, int32_t capacity) {
    return guarded(-1, [&] { return e->engine.findBreaths(id, out, capacity); });
}
const char* pb_device_name(pb_engine* e) {
    static thread_local std::string name;
    return guarded<const char*>("", [&] { name = e->engine.deviceName().toStdString(); return name.c_str(); });
}

int32_t pb_track_render_view(pb_engine* e, int32_t id, uint32_t what, double start, double end, float* lo, float* hi, float* rms, int32_t columns) {
    return guarded(-1, [&] { return e->engine.renderView(id, what, start, end, lo, hi, rms, columns); });
}
int32_t pb_track_render_spectrum(pb_engine* e, int32_t id, uint32_t what, double start, double end, float* db, int32_t columns, int32_t rows) {
    return guarded(-1, [&] { return e->engine.renderSpectrum(id, what, start, end, db, columns, rows); });
}
