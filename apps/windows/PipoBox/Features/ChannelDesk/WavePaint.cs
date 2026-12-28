// Pinta la onda de un canal en un mapa de bits (BGRA premultiplicado).
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace PipoBox;

public static class WavePaint
{
    static int Pack(Color c, double a = 1) => ((int)(a * 255) << 24) | ((int)(c.R * a) << 16) | ((int)(c.G * a) << 8) | (int)(c.B * a);
    static void Column(int[] px, int w, int h, int x, double top, double bottom, int color)
    {
        int a = Math.Clamp((int)Math.Floor(top), 0, h - 1), b = Math.Clamp((int)Math.Ceiling(bottom), a + 1, h);
        for (var y = a; y < b; y++) px[y * w + x] = color;
    }

    /// Valores (mínimo ≤ 0 ≤ máximo, y RMS) de cada columna.
    public delegate (double Lo, double Hi, double Rms) Sampler(double from, double to);

    public static BitmapSource Wave(int w, int h, Span visible, double duration, Sampler sample, Sampler? behind, uint color, double alpha, double tall, Span? inverted, uint back)
    {
        var px = new int[w * h];
        var main = Pack(Theme.Rgb(color), alpha);
        var body = Pack(Theme.Rgb(color), alpha * 0.72);
        var ghost = Pack(Theme.Rgb(color), alpha * 0.28);
        var flipped = Pack(Theme.Rgb(back));
        var per = visible.Length / w;
        var mid = h / 2.0; var half = (h / 2.0 - 1) * tall;
        for (var x = 0; x < w; x++)
        {
            double a = visible.Lo + x * per, b = a + per;
            if (b < 0 || a > duration) continue;
            var inside = inverted is Span s && b > s.Lo && a < s.Hi;
            if (inside) Column(px, w, h, x, 0, h, main);
            if (behind != null && !inside) { var g = behind(a, b); Column(px, w, h, x, mid - g.Hi * half, mid - g.Lo * half, ghost); }
            var v = sample(a, b);
            Column(px, w, h, x, mid - v.Hi * half, mid - v.Lo * half, inside ? flipped : main);
            if (v.Rms > 0 && !inside)
            {
                var r = Math.Min(v.Rms, Math.Max(v.Hi, -v.Lo)) * half;
                if (r >= 1) Column(px, w, h, x, mid - r, mid + r, body);
            }
        }
        return Make(px, w, h);
    }
    static BitmapSource Make(int[] px, int w, int h)
    {
        var bmp = BitmapSource.Create(w, h, 96, 96, PixelFormats.Pbgra32, null, px, w * 4);
        bmp.Freeze();
        return bmp;
    }
    /// Espectrograma: negro, violeta, rojo, amarillo, blanco.
    public static BitmapSource Spectrum(float[] db, int columns, int rows)
    {
        (double At, uint Hex)[] stops = [(0, 0x000000), (0.3, 0x2A0A5E), (0.55, 0x9B1D64), (0.75, 0xF0602A), (0.9, 0xF9D648), (1, 0xFFFFFF)];
        var map = Enumerable.Range(0, 256).Select(i =>
        {
            var u = i / 255.0;
            var k = 1; while (k < stops.Length - 1 && stops[k].At < u) k++;
            var (a, b) = (stops[k - 1], stops[k]);
            var f = (u - a.At) / (b.At - a.At);
            Color p = Theme.Rgb(a.Hex), q = Theme.Rgb(b.Hex);
            return Pack(Color.FromRgb((byte)(p.R + (q.R - p.R) * f), (byte)(p.G + (q.G - p.G) * f), (byte)(p.B + (q.B - p.B) * f)));
        }).ToArray();
        var px = new int[columns * rows];
        for (var r = 0; r < rows; r++)
            for (var c = 0; c < columns; c++)
                px[(rows - 1 - r) * columns + c] = map[(int)Math.Clamp((db[r * columns + c] + 100) / 90 * 255, 0, 255)];
        return Make(px, columns, rows);
    }
}
