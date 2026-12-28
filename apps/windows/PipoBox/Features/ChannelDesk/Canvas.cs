// Base de las vistas de la mesa: dibujo de texto, conversión tiempo ↔ x y rueda.
using System.Globalization;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;

namespace PipoBox;

public abstract class TimeCanvas : FrameworkElement
{
    protected readonly DeskModel model;
    protected TimeCanvas(DeskModel m) { model = m; ClipToBounds = true; }
    /// Dónde empiezan las ondas.
    public double Left => model.Rail;
    protected double WaveWidth => Math.Max(1, ActualWidth - Left);
    protected double TimeAt(double x) => TimeMap.Time(x - Left, WaveWidth, model.Offset, model.SpanSeconds);
    protected double XAt(double t) => Left + TimeMap.X(t, WaveWidth, model.Offset, model.SpanSeconds);
    protected static ModifierKeys Keys => Keyboard.Modifiers;
    protected static bool Ctrl => Keys.HasFlag(ModifierKeys.Control);
    protected static bool Alt => Keys.HasFlag(ModifierKeys.Alt);
    protected static bool Shift => Keys.HasFlag(ModifierKeys.Shift);

    protected void Label(DrawingContext g, string s, double x, double y, uint color, double size = 11, bool bold = false, double width = 0, bool right = false)
    {
        var t = new FormattedText(s, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, bold ? Theme.Bold : Theme.Font, size, Theme.Brush(color), VisualTreeHelper.GetDpi(this).PixelsPerDip);
        if (width > 0) { t.MaxTextWidth = width; t.MaxLineCount = 1; t.Trimming = TextTrimming.CharacterEllipsis; if (right) t.TextAlignment = TextAlignment.Right; }
        g.DrawText(t, new Point(x, y));
    }
    protected static void Rect(DrawingContext g, double x, double y, double w, double h, Brush? fill, Pen? pen = null)
    {
        if (w > 0 && h > 0) g.DrawRectangle(fill, pen, new Rect(x, y, w, h));
    }
    /// Ctrl: zoom en el puntero. Shift o rueda de lado: izquierda y derecha. Devuelve false si queda para quien llama.
    public bool TimeWheel(double delta, double x)
    {
        if (Ctrl) { model.Zoom(Math.Exp(delta / 120 * 0.25), TimeAt(Math.Max(Left, x))); return true; }
        if (Shift) { model.SetOffset(model.Offset - delta / 120 * model.SpanSeconds / 12); return true; }
        return false;
    }
}
