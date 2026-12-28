// Controles armados en código. `Pane` recuerda cómo refrescar cada uno cuando cambia el modelo.
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;

namespace PipoBox;

public static class Ui
{
    /// Un «_» suelto se tomaría como tecla de acceso.
    public static string Esc(string s) => s.Replace("_", "__");
    public static TextBlock Text(string s, double size = 12, bool soft = false, bool bold = false, uint? color = null) => new()
    {
        Text = s, FontSize = size, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center,
        Foreground = Theme.Brush(color ?? (soft ? Theme.Soft : Theme.Ink)), FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal
    };
    public static Button Button(string text, Action action, string? tip = null, bool gold = false, bool on = false)
    {
        var b = new Button { Content = Esc(text), ToolTip = tip, Padding = new Thickness(9, 4, 9, 4), Margin = new Thickness(2), Focusable = false };
        if (gold) { b.FontWeight = FontWeights.SemiBold; Paint(b, true); }
        else if (on) Paint(b, true);
        b.Click += (_, _) => action();
        return b;
    }
    public static void Paint(Control b, bool on)
    {
        if (on) { b.Background = Theme.Brush(Theme.Gold); b.Foreground = Theme.Brush(Theme.OnGold); }
        else { b.ClearValue(Control.BackgroundProperty); b.ClearValue(Control.ForegroundProperty); }
    }
    public static StackPanel Row(params UIElement?[] items)
    {
        var p = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (var i in items) if (i != null) p.Children.Add(i);
        return p;
    }
    public static WrapPanel Wrap(params UIElement?[] items)
    {
        var p = new WrapPanel();
        foreach (var i in items) if (i != null) p.Children.Add(i);
        return p;
    }
    public static StackPanel Column(params UIElement?[] items)
    {
        var p = new StackPanel();
        foreach (var i in items) if (i != null) p.Children.Add(i);
        return p;
    }
    public static Grid Columns(params UIElement[] items)
    {
        var g = new Grid();
        foreach (var i in items)
        {
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetColumn(i, g.ColumnDefinitions.Count - 1);
            g.Children.Add(i);
        }
        return g;
    }
    public static T Margin<T>(this T e, double l, double t, double r, double b) where T : FrameworkElement { e.Margin = new Thickness(l, t, r, b); return e; }
    public static ContextMenu Menu(params (string Title, Action? Act, bool Check)[] items)
    {
        var m = new ContextMenu();
        foreach (var (title, act, check) in items)
        {
            if (title == "-") { m.Items.Add(new Separator()); continue; }
            var i = new MenuItem { Header = Esc(title), IsChecked = check, IsEnabled = act != null };
            if (act != null) i.Click += (_, _) => act();
            m.Items.Add(i);
        }
        return m;
    }
    /// Pide un texto corto. null: se canceló.
    public static string? Ask(string title, string value = "")
    {
        var box = new TextBox { Text = value, Margin = new Thickness(0, 8, 0, 12), MinWidth = 300 };
        var w = new Window { Title = title, SizeToContent = SizeToContent.WidthAndHeight, ResizeMode = ResizeMode.NoResize, WindowStartupLocation = WindowStartupLocation.CenterOwner, Owner = Application.Current.MainWindow };
        var ok = new Button { Content = "Aceptar", IsDefault = true, Margin = new Thickness(4, 0, 0, 0), MinWidth = 90 };
        ok.Click += (_, _) => w.DialogResult = true;
        var cancel = new Button { Content = "Cancelar", IsCancel = true, MinWidth = 90 };
        var buttons = Row(cancel, ok); buttons.HorizontalAlignment = HorizontalAlignment.Right;
        w.Content = Column(Text(title, 13, bold: true), box, buttons).Margin(16, 16, 16, 16);
        box.Loaded += (_, _) => { box.Focus(); box.SelectAll(); };
        return w.ShowDialog() == true ? box.Text : null;
    }
}

public sealed class Pane : StackPanel
{
    readonly List<Action> updates = [];
    bool updating;
    public void OnRefresh(Action a) { updates.Add(a); }
    public void Refresh() { updating = true; try { foreach (var u in updates) u(); } finally { updating = false; } }
    public T Add<T>(T e) where T : UIElement { Children.Add(e); return e; }
    public TextBlock Note(Func<string> text, double size = 12, bool soft = true, bool bold = false, uint? color = null)
    {
        var t = Ui.Text("", size, soft, bold, color);
        t.Margin = new Thickness(0, 2, 0, 2);
        OnRefresh(() => { t.Text = text(); t.Visibility = t.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible; });
        return Add(t);
    }
    public Button Act(Func<string> text, Action action, Func<bool>? enabled = null, Func<bool>? on = null, bool gold = false, string? tip = null)
    {
        var b = Ui.Button(text(), () => { if (!updating) action(); }, tip, gold);
        OnRefresh(() =>
        {
            b.Content = Ui.Esc(text()); b.IsEnabled = enabled?.Invoke() ?? true;
            if (on != null) Ui.Paint(b, on());
        });
        return Add(b);
    }
    /// Saca un control recién creado para ponerlo en otro contenedor.
    public T Take<T>(T e) where T : UIElement { Children.Remove(e); return e; }
    public CheckBox Check(string text, Func<bool> get, Action<bool> set, string? tip = null)
    {
        var c = new CheckBox { Content = text, ToolTip = tip, Focusable = false, Margin = new Thickness(0, 2, 0, 2), MinWidth = 0 };
        c.Click += (_, _) => set(c.IsChecked == true);
        OnRefresh(() => c.IsChecked = get());
        return c;
    }
    public UIElement Segments<T>(IEnumerable<(T Value, string Title)> items, Func<T> get, Action<T> set, string? label = null)
    {
        var row = new WrapPanel { Margin = new Thickness(0, 2, 0, 2) };
        if (label != null) row.Children.Add(Ui.Text(label, 12, true).Margin(0, 0, 8, 0));
        foreach (var (v, title) in items)
        {
            var b = Ui.Button(title, () => set(v));
            row.Children.Add(b);
            OnRefresh(() => Ui.Paint(b, EqualityComparer<T>.Default.Equals(get(), v)));
        }
        return row;
    }
    public ComboBox Choice(Func<List<(int Id, string Title)>> items, Func<int> get, Action<int> set)
    {
        var c = new ComboBox { Margin = new Thickness(0, 2, 0, 4) };
        var ids = new List<int>(); var shown = "";
        c.SelectionChanged += (_, _) => { if (!updating && c.SelectedIndex >= 0 && c.SelectedIndex < ids.Count && ids[c.SelectedIndex] != get()) set(ids[c.SelectedIndex]); };
        OnRefresh(() =>
        {
            var list = items();
            var key = string.Join("\u0001", list.Select(x => $"{x.Id}:{x.Title}"));
            if (key != shown)
            {
                shown = key; ids.Clear(); c.Items.Clear();
                foreach (var (id, title) in list) { ids.Add(id); c.Items.Add(title); }
            }
            c.SelectedIndex = ids.IndexOf(get());
        });
        return c;
    }
    public Knob Knob(string label, double lo, double hi, double step, string unit, double initial, Func<double> get, Action<double> set, double size = 48, bool log = false)
    {
        var k = new Knob(label, lo, hi, step, unit, initial, size, log);
        k.Moved += set;
        OnRefresh(() => k.Value = get());
        return k;
    }
    public UIElement Slider(string label, double lo, double hi, double step, string unit, Func<double> get, Action<double> set, Func<bool>? enabled = null)
    {
        var box = new TextBox { Width = 66, TextAlignment = TextAlignment.Right, Padding = new Thickness(4, 1, 4, 1), MinHeight = 22 };
        var slider = new Slider { Minimum = lo, Maximum = hi, SmallChange = step, LargeChange = step * 10, IsMoveToPointEnabled = true, Focusable = false };
        var head = new DockPanel();
        var right = Ui.Row(box, Ui.Text(unit, 11, true).Margin(4, 0, 0, 0));
        DockPanel.SetDock(right, Dock.Right); head.Children.Add(right); head.Children.Add(Ui.Text(label));
        double Snap(double v) => Math.Clamp(Math.Round((v - lo) / step) * step + lo, lo, hi);
        slider.ValueChanged += (_, e) => { if (!updating) set(Snap(e.NewValue)); };
        void Commit() { if (double.TryParse(box.Text.Replace(',', '.').Replace('−', '-'), CultureInfo.InvariantCulture, out var v) && Math.Abs(v - get()) > 1e-9) set(Math.Clamp(v, lo, hi)); }
        box.LostKeyboardFocus += (_, _) => Commit();
        box.KeyDown += (_, e) => { if (e.Key == Key.Enter) { Commit(); Keyboard.ClearFocus(); } };
        var col = Ui.Column(head, slider).Margin(0, 3, 0, 3);
        OnRefresh(() =>
        {
            var v = get();
            slider.Value = v;
            if (!box.IsKeyboardFocused) box.Text = v.Text(step >= 1 ? 0 : step >= 0.1 ? 1 : 2);
            col.IsEnabled = enabled?.Invoke() ?? true;
        });
        return col;
    }
}

/// Perilla: arrastrar arriba y abajo (Shift fino), rueda, doble clic vuelve al valor de fábrica.
public sealed class Knob : FrameworkElement
{
    readonly double lo, hi, step, initial, size;
    readonly bool log;
    readonly string label, unit;
    double value, from, at;
    public event Action<double>? Moved;
    public double Value { get => value; set { if (this.value != value) { this.value = value; InvalidateVisual(); } } }
    public Knob(string label, double lo, double hi, double step, string unit, double initial, double size, bool log)
    {
        (this.label, this.lo, this.hi, this.step, this.unit, this.initial, this.size, this.log) = (label, lo, hi, step, unit, initial, size, log);
        Width = Math.Max(size + 16, 86); Height = size + 34; Margin = new Thickness(2, 4, 2, 4); Cursor = Cursors.SizeNS;
        ToolTip = label + ": arrastrá arriba o abajo; doble clic vuelve al valor inicial";
    }
    double Offset => log && lo <= 0 ? 1 - lo : 0;
    double ToUnit(double v) => log ? Math.Log((v + Offset) / (lo + Offset)) / Math.Log((hi + Offset) / (lo + Offset)) : (v - lo) / (hi - lo);
    double FromUnit(double u) => log ? (lo + Offset) * Math.Pow((hi + Offset) / (lo + Offset), u) - Offset : lo + (hi - lo) * u;
    void Set(double v)
    {
        var s = Math.Clamp(Math.Round(v / step) * step, lo, hi);
        if (Math.Abs(s - value) < 1e-9) return;
        Value = s; Moved?.Invoke(s);
    }
    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        if (e.ClickCount == 2) { Set(initial); e.Handled = true; return; }
        from = e.GetPosition(this).Y; at = Math.Clamp(ToUnit(value), 0, 1); CaptureMouse(); e.Handled = true;
    }
    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (!IsMouseCaptured) return;
        var y = e.GetPosition(this).Y;
        var fine = Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) ? 5 : 1;
        at = Math.Clamp(at + (from - y) / 160 / fine, 0, 1); from = y;
        Set(FromUnit(at));
    }
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e) => ReleaseMouseCapture();
    protected override void OnMouseWheel(MouseWheelEventArgs e) { Set(value + Math.Sign(e.Delta) * step); e.Handled = true; }
    protected override void OnRender(DrawingContext g)
    {
        var w = ActualWidth; var r = size / 2; var c = new Point(w / 2, r);
        g.DrawRectangle(Brushes.Transparent, null, new Rect(0, 0, w, ActualHeight));
        g.DrawEllipse(Theme.Brush(Theme.Raised), null, c, r - 5, r - 5);
        void Arc(double u, uint color)
        {
            double a0 = -225 * Math.PI / 180, a1 = a0 + Math.Max(0.001, u) * 270 * Math.PI / 180;
            Point P(double a) => new(c.X + Math.Cos(a) * (r - 2), c.Y + Math.Sin(a) * (r - 2));
            var geo = new StreamGeometry();
            using (var s = geo.Open()) { s.BeginFigure(P(a0), false, false); s.ArcTo(P(a1), new Size(r - 2, r - 2), 0, u * 270 > 180, SweepDirection.Clockwise, true, false); }
            g.DrawGeometry(null, Theme.Pen(color, 3), geo);
        }
        var unitValue = Math.Clamp(ToUnit(value), 0, 1);
        Arc(1, Theme.Raised); Arc(unitValue, Theme.GoldInk);
        var a = (-225 + 270 * unitValue) * Math.PI / 180;
        g.DrawLine(Theme.Pen(Theme.Ink, 2), c, new Point(c.X + Math.Cos(a) * (r - 8), c.Y + Math.Sin(a) * (r - 8)));
        var dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        void Draw(string s, double y, uint color, double fs)
        {
            var t = new FormattedText(s, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, Theme.Font, fs, Theme.Brush(color), dpi) { TextAlignment = TextAlignment.Center, MaxTextWidth = w, MaxLineCount = 1, Trimming = TextTrimming.CharacterEllipsis };
            g.DrawText(t, new Point(0, y));
        }
        Draw(value.Text(step >= 1 ? 0 : 1) + unit, size + 3, Theme.Ink, 11);
        Draw(label, size + 18, Theme.Soft, 10);
    }
}
