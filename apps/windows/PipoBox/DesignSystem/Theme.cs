using System.Windows;
using System.Windows.Media;
using Microsoft.Win32;

namespace PipoBox;

/// Colores de la app de Mac, en sus dos temas.
public static class Theme
{
    public static bool Dark = true;
    static bool? applied;
    public static void Apply(ThemeChoice choice)
    {
        Dark = choice == ThemeChoice.Dark || (choice == ThemeChoice.System && SystemDark());
if (applied == Dark) return; // cambiarlo recarga todos los estilos
        applied = Dark;
#pragma warning disable WPF0001
        Application.Current.ThemeMode = Dark ? ThemeMode.Dark : ThemeMode.Light;
#pragma warning restore WPF0001
    }
    static bool SystemDark()
    {
        using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
        return k?.GetValue("AppsUseLightTheme") is int v && v == 0;
    }
    public static Color Rgb(uint hex, double a = 1) => Color.FromArgb((byte)(a * 255), (byte)(hex >> 16), (byte)(hex >> 8), (byte)hex);
    static uint Pair(uint d, uint l) => Dark ? d : l;
    public static uint GoldInk => Pair(0xE9BF62, 0x765607);
    public static uint Well => Pair(0x0B0B0D, 0xF8F6F1);
    public static uint Surface => Pair(0x1B1B1E, 0xEDEAE3);
    public static uint Raised => Pair(0x2B2B2F, 0xDDD9CF);
    public static uint Soft => Pair(0xB4B8BC, 0x54524B);
    public static uint Ink => Pair(0xFFFFFF, 0x1B1B1E);
    public static uint Alert => Pair(0xFF6A4D, 0xB3261E);
    public static uint Meter => Pair(0x3FE3A8, 0x14946A);
    public static uint Proposal => Pair(0x6FE6FF, 0x006479);
    public const uint Gold = 0xE9BF62, OnGold = 0x1B1608, Mute = 0xFF6A4D, Solo = 0xFFD84D;

    static readonly Dictionary<(uint, double), SolidColorBrush> brushes = [];
    public static SolidColorBrush Brush(uint hex, double a = 1)
    {
        if (!brushes.TryGetValue((hex, a), out var b)) { b = new SolidColorBrush(Rgb(hex, a)); b.Freeze(); brushes[(hex, a)] = b; }
        return b;
    }
    public static SolidColorBrush Wash(double a) => Dark ? Brush(0xFFFFFF, a) : Brush(0x000000, Math.Round(a * 0.7, 3));
    public static Pen Pen(uint hex, double width = 1, double a = 1, bool dashed = false)
    {
        var p = new Pen(Brush(hex, a), width);
        if (dashed) p.DashStyle = new DashStyle([4, 3], 0);
        p.Freeze();
        return p;
    }
    public static readonly Typeface Font = new("Segoe UI");
    public static readonly Typeface Bold = new(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.SemiBold, FontStretches.Normal);
}
