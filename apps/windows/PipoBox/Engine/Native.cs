// Enlace P/Invoke con engine/include/pipobox.h. Los structs deben coincidir byte a byte.
using System.Runtime.InteropServices;

namespace PipoBox;

[StructLayout(LayoutKind.Sequential)]
public unsafe struct PbChain
{
    public uint on;
    public int auto_silence;
    public double silence_below_db, silence_longer_ms;
    public double silence_fade_in_ms, silence_fade_out_ms;
    public double silence_pad_before_ms, silence_pad_after_ms;
    public double silence_depth_db;
    public double gain_db;
    public int model;
    public int point_count;
    public fixed double point_x[64];
    public fixed double point_y[64];
    public int splines, joint, rms;
    public double attack_ms, release_ms, det_attack_ms, det_release_ms, lookahead_ms;
    public double in_gain_db, out_gain_db, low_hz, high_hz;
    public int optical_type, optical_limit;
    public double optical_reduction, optical_gain_db;
    public int color_character;
    public double color_threshold_db, color_ratio, color_attack_ms, color_release_ms;
    public double color_saturation, color_mix, color_gain_db;
    public int fet_ratio;
    public double fet_input_db, fet_output_db;
    public double fet_attack, fet_release, fet_mix;
    public fixed double eq_db[8];
    public double eq_master;
    public double level_ride;
    public double level_db, ess, ess_from_hz, pops;
}
[StructLayout(LayoutKind.Sequential)] public struct PbRange { public double start, end; }
[StructLayout(LayoutKind.Sequential)] public struct PbTrackInfo { public double sample_rate, duration; public int channels; public float peak; }
[StructLayout(LayoutKind.Sequential)] public struct PbMeter { public float peak, reduction_db; }
[StructLayout(LayoutKind.Sequential)] public struct PbEdit { public double start, end, fade_out_ms, fade_in_ms, depth_db; }
[StructLayout(LayoutKind.Sequential)] public struct PbRepair { public double declick; public int bleed_id; public double bleed_amount; public int guide_id; public double align_amount; }
[StructLayout(LayoutKind.Sequential)] public struct PbRepairResult { public int clicks; public double bleed_removed_db; }
[StructLayout(LayoutKind.Sequential)] public struct PbPoint { public double src, dst; }
[StructLayout(LayoutKind.Sequential)] public struct PbPhrase { public double src_start, src_end, dst_start, dst_end; public double confidence; public int state, point_first, point_count; }
[StructLayout(LayoutKind.Sequential)] public struct PbAlignOptions { public double amount, max_stretch, search_ms, strictness; }
[StructLayout(LayoutKind.Sequential)]
public struct PbClip
{
    public double src_start, src_end, dst_start, dst_end;
    public int point_first, point_count;
    public int from_id, over, mute;
    public double gain_db, fade_in_ms, fade_out_ms;
}
[StructLayout(LayoutKind.Sequential)] public struct PbCandidate { public double start, end, score; }
[StructLayout(LayoutKind.Sequential)] public struct PbBreath { public double start, end, clarity, level_db; }

[UnmanagedFunctionPointer(CallingConvention.Cdecl)] public delegate int PbProgress(double done, IntPtr context);

public static unsafe class Native
{
    const string Lib = "PipoBoxEngine";
    const CallingConvention C = CallingConvention.Cdecl;
    public const uint PB_SILENCE = 1, PB_AMPLIFY = 2, PB_DYNAMICS = 4, PB_EQUALIZER = 8, PB_LEVELS = 16, PB_ESS = 32, PB_POPS = 64, PB_DECLICK = 128, PB_BLEED = 256;
    public const uint PB_REMOVED_DB = 0x80000000u, PB_VIEW_ORIGINAL = 0, PB_VIEW_PROCESSED = 1;

    [DllImport(Lib, CallingConvention = C)] public static extern IntPtr pb_create();
    [DllImport(Lib, CallingConvention = C)] public static extern void pb_destroy(IntPtr e);
    [DllImport(Lib, CallingConvention = C)] public static extern IntPtr pb_last_error();
    [DllImport(Lib, CallingConvention = C)] public static extern void pb_chain_defaults(PbChain* chain);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_open_device(IntPtr e);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_device_dropouts(IntPtr e, double* load);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_render(IntPtr e, float* left, float* right, int frames, double sample_rate);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_add(IntPtr e, [MarshalAs(UnmanagedType.LPUTF8Str)] string utf8_path);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_remove(IntPtr e, int id);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_get_info(IntPtr e, int id, PbTrackInfo* info);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_set_chain(IntPtr e, int id, PbChain* chain);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_set_ranges(IntPtr e, int id, PbRange* cuts, int cut_count, PbRange* soft, int soft_count);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_set_edits(IntPtr e, int id, PbEdit* edits, int count);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_set_audible(IntPtr e, int id, int audible);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_read_meter(IntPtr e, int id, PbMeter* meter);
    [DllImport(Lib, CallingConvention = C)] public static extern void pb_play(IntPtr e);
    [DllImport(Lib, CallingConvention = C)] public static extern void pb_pause(IntPtr e);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_is_playing(IntPtr e);
    [DllImport(Lib, CallingConvention = C)] public static extern void pb_seek(IntPtr e, double seconds);
    [DllImport(Lib, CallingConvention = C)] public static extern double pb_position(IntPtr e);
    [DllImport(Lib, CallingConvention = C)] public static extern void pb_set_listen_processed(IntPtr e, int processed);
    [DllImport(Lib, CallingConvention = C)] public static extern void pb_set_monitor_gain(IntPtr e, double db);
    [DllImport(Lib, CallingConvention = C)] public static extern float pb_read_master_peak(IntPtr e);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_render_peaks(IntPtr e, int id, double per_second, float* up, float* down, float* reduction_db, int capacity);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_export(IntPtr e, int id, [MarshalAs(UnmanagedType.LPUTF8Str)] string utf8_path, int bits, float* peak, PbProgress progress, IntPtr context);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_dynamics_curve(PbChain* chain, double* in_db, double* out_db, int count);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_is_busy(IntPtr e, int id);
    [DllImport(Lib, CallingConvention = C)] public static extern void pb_repair_none(PbRepair* repair);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_repair(IntPtr e, int id, PbRepair* repair, PbRepairResult* result, PbProgress progress, IntPtr context);
    [DllImport(Lib, CallingConvention = C)] public static extern void pb_align_defaults(PbAlignOptions* options);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_analyze_phrases(IntPtr e, int id, int guide_id, PbAlignOptions* options, double from, double to,
        PbPhrase* @out, int capacity, PbPoint* points, int point_capacity, int* point_total, PbProgress progress, IntPtr context);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_set_clips(IntPtr e, int id, PbClip* clips, int count, PbPoint* points, int point_count);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_match(IntPtr e, int id, int guide_id, double start, double end, double radius, PbCandidate* @out, int capacity);
    [DllImport(Lib, CallingConvention = C)] public static extern void pb_set_listen_pair(IntPtr e, int left, int right, int center);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_find_breaths(IntPtr e, int id, PbBreath* @out, int capacity);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_find_silences(IntPtr e, int id, double below_db, double longer_ms, PbRange* @out, int capacity);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_set_listen_removed(IntPtr e, uint tool);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_set_listen_trim(IntPtr e, int id, double db);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_render_removed(IntPtr e, int id, uint tool, double per_second, float* up, float* down, int capacity);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_render_view(IntPtr e, int id, uint what, double start, double end, float* lo, float* hi, float* rms, int columns);
    [DllImport(Lib, CallingConvention = C)] public static extern int pb_track_render_spectrum(IntPtr e, int id, uint what, double start, double end, float* db, int columns, int rows);
    [DllImport(Lib, CallingConvention = C)] public static extern IntPtr pb_device_name(IntPtr e);
}
