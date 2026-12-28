// La mesa: barra de canales y ondas, todo dibujado, con su ratón.
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace PipoBox;

public sealed class DeskView : TimeCanvas
{
    enum Drag { None, Select, Zoom, Threshold, Start, End, Body, FadeOut, FadeIn, Rail, RowHeight, Channel }
    Drag drag;
    double scroll;
    Point press;
    double anchor;
    int dragTrack;
    WaveMark? dragMark;
    Shape? dragShape;
    Rect? zoomBox;
    readonly Dictionary<int, (string Key, ImageSource Image)> images = [];
    readonly Dictionary<int, (string Key, ImageSource Image)> spectra = [];
    readonly HashSet<int> spectrumBusy = [];
    public event Action? Scrolled;
    /// Alt+arrastrar un nombre: llevar ese canal al DAW.
    public Action<int> ToDaw = _ => { };
    public DeskView(DeskModel m) : base(m) { Focusable = true; FocusVisualStyle = null; }

    List<Track> Rows => model.Layout == DeskLayout.One && model.CurrentTrack is { } c ? [c] : model.Tracks;
    double RowH => model.Layout == DeskLayout.One ? Math.Max(60, ActualHeight) : model.RowHeight;
    public double ContentHeight => Rows.Count * RowH;
    public double Scroll
    {
        get => scroll;
        set { var v = Math.Clamp(value, 0, Math.Max(0, ContentHeight - ActualHeight)); if (v != scroll) { scroll = v; InvalidateVisual(); Scrolled?.Invoke(); } }
    }

    protected override void OnRender(DrawingContext g)
    {
        double w = ActualWidth, h = ActualHeight, rh = RowH;
        Rect(g, 0, 0, w, h, Theme.Brush(Theme.Well));
        var list = Rows;
        scroll = Math.Clamp(scroll, 0, Math.Max(0, list.Count * rh - h));
        var onScreen = model.Renderer.OnScreen;
        onScreen.Clear();
        model.Renderer.Front = model.CurrentTrack?.EngineId;
        for (var i = 0; i < list.Count; i++)
        {
            var y = i * rh - scroll;
            if (y + rh < 0 || y > h) continue;
            if (list[i].EngineId is int e) onScreen.Add(e);
            WaveRow(g, list[i], y, rh);
            RailRow(g, list[i], model.Tracks.IndexOf(list[i]), y, rh);
        }
        // Cursor sobre todo.
        var cx = XAt(model.Time);
        if (list.Count > 0 && cx >= Left && cx <= w) g.DrawLine(Theme.Pen(Theme.Ink, 1.2), new Point(cx, 0), new Point(cx, Math.Min(h, list.Count * rh)));
        if (zoomBox is Rect z) Rect(g, z.X, z.Y, z.Width, z.Height, Theme.Brush(Theme.Gold, 0.2), Theme.Pen(Theme.GoldInk, 1, 1, true));
    }

    void RailRow(DrawingContext g, Track t, int number, double y, double rh)
    {
        var width = Left;
        var on = model.Selected.Contains(t.Id);
        Rect(g, 0, y, width, rh, Theme.Brush(on ? Theme.Raised : Theme.Surface));
        Rect(g, 0, y, 4, rh, Theme.Brush(model.Hex(t)));
        g.DrawLine(Theme.Pen(Theme.Well), new Point(0, y + rh - 0.5), new Point(width, y + rh - 0.5));
        var mini = model.RailMini;
        var audible = model.Audible(t);
        var ink = audible ? Theme.Ink : Theme.Soft;
        if (mini)
        {
            Label(g, $"{number + 1}", 8, y + 3, Theme.Soft, 10);
            Label(g, t.Name, 22, y + 3, ink, 10, on, width - 24);
        }
        else
        {
            Label(g, $"{number + 1}", 10, y + 6, Theme.Soft, 10);
            Label(g, t.Name, 28, y + 4, ink, 12, on, width - 32);
        }
        if (rh >= 40)
        {
            var (m, s) = Buttons(y, rh);
            Toggle(g, m, "M", t.Mute, Theme.Mute);
            Toggle(g, s, "S", t.Solo, Theme.Solo);
            if (!mini)
            {
                var guide = model.Guide == t.Id && model.Tracks.Count > 1 && model.Workspace == Workspace.Voices ? "  Guía" : "";
                var slow = model.WaveOf(t)?.Slow == true ? "  …" : "";
                Label(g, model.PeakDb(t).Text() + " dB" + guide + slow, 70, y + rh - 20, model.PeakDb(t) > 0 ? Theme.Alert : Theme.Soft, 10, false, width - 74);
            }
        }
    }
    (Rect, Rect) Buttons(double y, double rh) => (new Rect(8, y + rh - 22, 24, 17), new Rect(36, y + rh - 22, 24, 17));
    void Toggle(DrawingContext g, Rect r, string s, bool on, uint color)
    {
        g.DrawRoundedRectangle(on ? Theme.Brush(color) : Theme.Wash(0.1), null, r, 4, 4);
        Label(g, s, r.X + 7, r.Y + 1, on ? Theme.OnGold : Theme.Soft, 11, true);
    }

    void WaveRow(DrawingContext g, Track t, double y, double rh)
    {
        double left = Left, ww = WaveWidth, h = rh - 1;
        var classic = model.Classic;
        var shown = model.Shown;
        var on = model.Selected.Contains(t.Id);
        if (on && !classic) Rect(g, left, y, ww, h, Theme.Wash(0.035));
        var style = model.Style(t);
        var selection = model.Range is { } r && r.Track == t.Id ? (Span?)r.Span : null;
        var waveTop = y; var waveH = h;
        if (shown is Shown.Spectrum or Shown.Both)
        {
            var sh = shown == Shown.Both ? h / 2 : h;
            SpectrumRow(g, t, y, sh);
            if (shown == Shown.Spectrum) waveH = 0; else { waveTop = y + sh; waveH = h - sh; }
        }
        g.DrawLine(Theme.Pen(Theme.Soft, 1, 0.18), new Point(left, waveTop + waveH / 2), new Point(left + ww, waveTop + waveH / 2));
        if (waveH >= 8)
        {
            var img = WaveImage(t, ww, waveH, style, classic ? selection : null);
            if (img != null) g.DrawImage(img, new Rect(left, waveTop, ww, waveH));
        }
        if (!classic && selection is Span s) Span(g, s, y, h, Theme.Brush(Theme.Gold, 0.22), Theme.Pen(Theme.GoldInk));
        foreach (var m in style.Marks) DrawMark(g, m, y, h, style.Editable);
        if (style.Threshold is double db)
        {
            var dy = Db.Lin(db) * (waveH / 2 - 1) * model.Tall;
            foreach (var at in new[] { waveTop + waveH / 2 - dy, waveTop + waveH / 2 + dy })
                g.DrawLine(Theme.Pen(Theme.Proposal, 1, 0.8, true), new Point(left, at), new Point(left + ww, at));
            Label(g, $"Umbral {db.Text(0)} dB", left + 6, Math.Max(y + 1, waveTop + waveH / 2 - dy - 15), Theme.Proposal, 10);
        }
        var rendered = model.Rendered(t);
        if (style.Reduction) // curva de reducción, colgando desde arriba
        {
            var geo = new StreamGeometry();
            using (var c = geo.Open())
            {
                c.BeginFigure(new Point(left, y), false, false);
                for (var x = 0.0; x <= ww; x += 2)
                {
                    var time = TimeAt(left + x);
                    var k = (int)(time * t.Peaks.Rate);
                    var red = k >= 0 && k < rendered.Reduction.Length ? rendered.Reduction[k] : 0;
                    c.LineTo(new Point(left + x, y + Math.Min(h, red / 24 * h)), true, false);
                }
            }
            g.DrawGeometry(null, Theme.Pen(Theme.Alert, 1.2), geo);
        }
        if (rendered.Removed is { } rm && model.OpenTool == rm.Tool && model.ShowTools && on)
            foreach (var ev in Events.Find(rm.Tool is Tool.Ess or Tool.Pops ? rm.Db : rm.Up, t.Peaks.Rate, rm.Tool is Tool.Ess or Tool.Pops ? 1 : 0.003f))
                if (ev.Hi >= model.Offset && ev.Lo <= model.Offset + model.SpanSeconds)
                    Rect(g, Math.Max(left, XAt(ev.Lo)), y + h - 5, Math.Max(2, XAt(ev.Hi) - XAt(ev.Lo)), 5, Theme.Brush(Theme.Alert));
        if (classic) // regla de amplitud
            foreach (var v in model.RulerUnit == RulerUnit.Db ? new[] { -3.0, -6, -12, -24 } : new[] { 100.0, 75, 50, 25 })
            {
                var a = model.RulerUnit == RulerUnit.Db ? Db.Lin(v) : v / 100;
                var at = waveTop + waveH / 2 - a * (waveH / 2 - 1) * model.Tall;
                if (waveH > 90 && at >= y) Label(g, model.RulerUnit == RulerUnit.Db ? v.Text(0) : v.Text(0) + " %", left + ww - 40, at - 6, Theme.Soft, 9, false, 36, true);
            }
        g.DrawLine(Theme.Pen(Theme.Surface), new Point(left, y + rh - 0.5), new Point(left + ww, y + rh - 0.5));
    }

    ImageSource? WaveImage(Track t, double ww, double wh, WaveStyle style, Span? inverted)
    {
        var dpi = VisualTreeHelper.GetDpi(this).DpiScaleX;
        int pw = Math.Max(1, (int)(ww * dpi)), ph = Math.Max(1, (int)(wh * dpi));
        var visible = model.Visible;
        var processed = model.Listen == ListenMode.Processed;
        var w = model.WaveOf(t); var r = model.Rendered(t);
        var rate = t.Peaks.Rate;
        var perPixel = visible.Length / pw;
        Tile? tile = null;
        if (perPixel < 1 / rate && t.EngineId is int e && model.Engine is { } engine && w != null)
        {
            var key = new ViewStore.Key(e, processed ? 1u : 0u);
            var version = processed ? new Version2(w.Drawn, w.Applied) : new Version2(0);
            var have = model.Views.Get(key, null, this, InvalidateVisual);
            var need = ViewPlan.Need(visible, pw, t.Peaks.Fine?.SampleRate ?? 48000, t.Peaks.Duration, version, have);
            if (need is { } n)
                model.Views.Get(key, new(n.Start, n.End, n.Columns, version, () => engine.View(e, key.What, n.Start, n.End, n.Columns)), this, InvalidateVisual);
            tile = have;
        }
        var color = model.Classic ? Theme.GoldInk : model.Hex(t);
        var signature = $"{pw}x{ph} {visible} {processed} {r.GetHashCode()} {tile?.GetHashCode()} {color} {style.Dim} {model.Audible(t)} {model.Tall} {inverted} {Theme.Dark}";
        if (images.TryGetValue(t.Id, out var had) && had.Key == signature) return had.Image;

        WavePaint.Sampler sample;
        if (tile?.Series is { } series && series.Start <= Math.Max(0, visible.Lo) + 0.001 && series.End >= Math.Min(t.Peaks.Duration, visible.Hi) - 0.001)
            sample = (a, b) => series.Get(a, b) is { } v ? (Math.Min(0, v.Lo), Math.Max(0, v.Hi), v.Rms) : (0, 0, 0);
        else if (processed) sample = (a, b) => (-Peaks.Sample(r.Down, a * rate, b * rate), Peaks.Sample(r.Up, a * rate, b * rate), 0);
        else if (t.Peaks.Fine is { } fine)
        {
            var level = fine.Level(perPixel);
            sample = (a, b) => level.Get(a, b) is { } v ? (Math.Min(0, v.Lo), Math.Max(0, v.Hi), v.Rms) : (0, 0, 0);
        }
        else sample = (a, b) => (-Peaks.Sample(t.Peaks.Down, a * rate, b * rate), Peaks.Sample(t.Peaks.Up, a * rate, b * rate), 0);
        // Detrás, lo que la compresión recorta.
        WavePaint.Sampler? behind = processed && style.Reduction && tile == null ? (a, b) => (-Peaks.Sample(r.RefDown, a * rate, b * rate), Peaks.Sample(r.RefUp, a * rate, b * rate), 0) : null;
        var alpha = !model.Audible(t) ? 0.35 : style.Dim && !model.Classic ? 0.9 : 1;
        var image = WavePaint.Wave(pw, ph, visible, t.Peaks.Duration, sample, behind, color, alpha, model.Tall, inverted, Theme.Well);
        images[t.Id] = (signature, image);
        return image;
    }

    void SpectrumRow(DrawingContext g, Track t, double y, double h)
    {
        if (t.EngineId is not int e || model.Engine is not { } engine) return;
        var visible = model.Visible;
        var span = new Span(Math.Max(0, visible.Lo), Math.Min(t.Peaks.Duration, visible.Hi));
        if (span.Length <= 0) return;
        var columns = Math.Clamp((int)(WaveWidth * span.Length / visible.Length), 2, 2000);
        var what = model.Listen == ListenMode.Processed ? 1u : 0u;
        var key = $"{span} {columns} {what} {model.WaveOf(t)?.Drawn}";
        if (spectra.TryGetValue(t.Id, out var have))
        {
            var parts = have.Key.Split('|');
            double a = double.Parse(parts[1]), b = double.Parse(parts[2]);
            g.PushClip(new RectangleGeometry(new Rect(Left, y, WaveWidth, h)));
            g.DrawImage(have.Image, new Rect(XAt(a), y, Math.Max(1, XAt(b) - XAt(a)), h));
            g.Pop();
        }
        if ((!spectra.ContainsKey(t.Id) || spectra[t.Id].Key.Split('|')[0] != key) && spectrumBusy.Add(t.Id)) Compute();
        async void Compute()
        {
            var db = await Task.Run(() => engine.Spectrum(e, what, span.Lo, span.Hi, columns, 256));
            spectrumBusy.Remove(t.Id);
            if (db == null) return;
            spectra[t.Id] = ($"{key}|{span.Lo}|{span.Hi}", WavePaint.Spectrum(db, columns, 256));
            InvalidateVisual();
        }
    }

    void Span(DrawingContext g, Span s, double y, double h, Brush fill, Pen? pen = null)
    {
        double a = Math.Max(Left, XAt(s.Lo)), b = Math.Min(ActualWidth, XAt(s.Hi));
        if (b >= Left && a <= ActualWidth) Rect(g, a, y, Math.Max(1, b - a), h, fill, pen);
    }
    void DrawMark(DrawingContext g, WaveMark m, double y, double h, bool editable)
    {
        var s = m.Shape.Span;
        if (s.Hi < model.Offset || s.Lo > model.Offset + model.SpanSeconds) return;
        var (fill, pen) = m.State switch
        {
            MarkState.Applied => (Theme.Brush(0x000000, Theme.Dark ? 0.5 : 0.14), Theme.Pen(Theme.Soft, 1, 0.5)),
            MarkState.Chosen => (Theme.Brush(Theme.Gold, 0.2), Theme.Pen(Theme.GoldInk, 1.5)),
            MarkState.Off => (Brushes.Transparent, Theme.Pen(Theme.Soft, 1, 0.4, true)),
            MarkState.Proposal => (Theme.Brush(Theme.Proposal, 0.16), Theme.Pen(Theme.Proposal, 1, 1, true)),
            _ => (Brushes.Transparent, Theme.Pen(Theme.Soft, 1, 0.6, true))
        };
        g.PushClip(new RectangleGeometry(new Rect(Left, y, WaveWidth, h)));
        double a = XAt(s.Lo), b = XAt(s.Hi);
        Rect(g, a, y + 0.5, Math.Max(1, b - a), h - 1, fill, pen);
        if (m.State is MarkState.Applied or MarkState.Chosen or MarkState.Proposal && b - a > 6)
        {
            double fo = Math.Min(b - a, m.Shape.FadeOut / 1000 / model.SpanSeconds * WaveWidth), fi = Math.Min(b - a, m.Shape.FadeIn / 1000 / model.SpanSeconds * WaveWidth);
            var p = Theme.Pen(m.State == MarkState.Proposal ? Theme.Proposal : Theme.GoldInk, 1, 0.8);
            g.DrawLine(p, new Point(a, y + 2), new Point(a + fo, y + h - 3));
            g.DrawLine(p, new Point(b - fi, y + h - 3), new Point(b, y + 2));
            if (editable && m.State == MarkState.Chosen)
                foreach (var x in new[] { a + fo, b - fi }) g.DrawEllipse(Theme.Brush(Theme.Gold), null, new Point(x, y + h - 5), 4, 4);
        }
        g.Pop();
    }

    // MARK: Ratón
    (Track? Track, double Y, double H) Row(double y)
    {
        var rh = RowH; var list = Rows;
        var i = (int)Math.Floor((y + scroll) / rh);
        return i >= 0 && i < list.Count ? (list[i], i * rh - scroll, rh - 1) : (null, 0, 0);
    }
    (WaveMark? Mark, Drag Part) Hit(Track t, Point p, double y, double h)
    {
        var style = model.Style(t);
        if (!style.Editable) return (null, Drag.None);
        foreach (var m in style.Marks.OrderByDescending(m => m.State == MarkState.Chosen))
        {
            double a = XAt(m.Shape.Start), b = XAt(m.Shape.End);
            if (p.X < a - 4 || p.X > b + 4) continue;
            if (m.State == MarkState.Chosen && p.Y > y + h - 12)
            {
                if (Math.Abs(p.X - (a + Math.Min(b - a, m.Shape.FadeOut / 1000 / model.SpanSeconds * WaveWidth))) < 6) return (m, Drag.FadeOut);
                if (Math.Abs(p.X - (b - Math.Min(b - a, m.Shape.FadeIn / 1000 / model.SpanSeconds * WaveWidth))) < 6) return (m, Drag.FadeIn);
            }
            if (m.IsEdit && Math.Abs(p.X - a) <= 4) return (m, Drag.Start);
            if (m.IsEdit && Math.Abs(p.X - b) <= 4) return (m, Drag.End);
            return (m, Drag.Body);
        }
        return (null, Drag.None);
    }
    bool OnThreshold(Track t, Point p, double y, double h)
    {
        if (model.Style(t).Threshold is not double db || model.Shown is not (Shown.Wave or Shown.Classic)) return false;
        var dy = Db.Lin(db) * (h / 2 - 1) * model.Tall;
        return Math.Abs(p.Y - (y + h / 2 - dy)) < 4 || Math.Abs(p.Y - (y + h / 2 + dy)) < 4;
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        Focus();
        var p = e.GetPosition(this); press = p; drag = Drag.None;
        if (Math.Abs(p.X - Left) < 4 && !model.RailMini) { drag = Drag.Rail; CaptureMouse(); return; }
        var (t, y, h) = Row(p.Y);
        if (t == null) return;
        dragTrack = t.Id;
        if (p.X < Left) { RailDown(t, p, y, h, e.ClickCount); return; }
        if (model.Count == 0) return;
        var time = Math.Max(0, TimeAt(p.X));
        if (model.ZoomTool) { drag = Drag.Zoom; CaptureMouse(); return; }
        if (OnThreshold(t, p, y, h)) { drag = Drag.Threshold; model.NewStep(); CaptureMouse(); return; }
        var (mark, part) = Hit(t, p, y, h);
        if (mark != null)
        {
            if (!mark.IsEdit) { model.Skip(mark.Key); return; }
            model.Choose(mark.Id, t.Id, Ctrl, Shift);
            if (e.ClickCount == 2) { model.ToggleEdits([mark.Id]); return; }
            if (!Ctrl && !Shift) { drag = part; dragMark = mark; dragShape = mark.Shape; anchor = time; model.NewStep(); CaptureMouse(); }
            return;
        }
        if (!model.Selected.Contains(t.Id) && !Ctrl) model.Selected = [t.Id];
        else if (Ctrl) { model.Pick(t.Id); return; }
        // Clic en una marca roja: ir a lo que se quitó.
        if (p.Y > y + h - 7 && model.Rendered(t).Removed is { } rm && model.OpenTool == rm.Tool)
        {
            var found = Events.Find(rm.Tool is Tool.Ess or Tool.Pops ? rm.Db : rm.Up, t.Peaks.Rate, rm.Tool is Tool.Ess or Tool.Pops ? 1 : 0.003f)
                .Where(x => XAt(x.Lo) - 4 <= p.X && XAt(x.Hi) + 4 >= p.X).Select(x => (Span?)x).FirstOrDefault();
            if (found is Span go) { model.Seek(go.Lo - 0.2); model.Go(go); return; }
        }
        anchor = Shift ? DeskModel.AnchorFor(time, model.Range?.Span, model.Time) : time;
        if (Shift) { model.Range = new(t.Id, PipoBox.Span.Of(anchor, time)); }
        drag = Drag.Select; model.Dragging = true; CaptureMouse();
    }

    void RailDown(Track t, Point p, double y, double h, int clicks)
    {
        var (m, s) = Buttons(y, h + 1);
        if (h >= 39 && m.Contains(p)) { model.Update(t.Id, x => x.Mute = !x.Mute); return; }
        if (h >= 39 && s.Contains(p)) { model.Update(t.Id, x => x.Solo = !x.Solo); return; }
        if (p.Y > y + h - 3 && model.Layout == DeskLayout.All) { drag = Drag.RowHeight; CaptureMouse(); return; }
        if (clicks == 2) { if (Ui.Ask("Nombre del canal", t.Name) is string n && n.Trim().Length > 0) model.Update(t.Id, x => x.Name = n.Trim()); return; }
        if (Ctrl) model.Pick(t.Id);
        else if (Shift && model.CurrentTrack is { } c)
        {
            int a = model.Tracks.IndexOf(c), b = model.Tracks.IndexOf(t);
            model.Selected = model.Tracks.GetRange(Math.Min(a, b), Math.Abs(a - b) + 1).Select(x => x.Id).ToHashSet();
        }
        else if (!model.Selected.Contains(t.Id) || !Alt) model.Selected = [t.Id];
        drag = Drag.Channel; CaptureMouse();
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        var p = e.GetPosition(this);
        if (!IsMouseCaptured) { Hover(p); return; }
        var time = Math.Max(0, TimeAt(p.X));
        var track = model.Tracks.Find(t => t.Id == dragTrack);
        switch (drag)
        {
            case Drag.Select:
                if (Math.Abs(p.X - press.X) > 3 || model.Range != null) model.Range = new(dragTrack, PipoBox.Span.Of(anchor, Math.Min(time, track?.Peaks.Duration ?? time)));
                break;
            case Drag.Zoom:
                var row = Row(press.Y);
                zoomBox = new Rect(new Point(Math.Max(Left, Math.Min(press.X, p.X)), row.Y), new Point(Math.Max(Left, Math.Max(press.X, p.X)), row.Y + row.H));
                InvalidateVisual(); break;
            case Drag.Threshold:
                var r = Row(press.Y);
                var amp = Math.Abs(p.Y - (r.Y + r.H / 2)) / ((r.H / 2 - 1) * model.Tall);
                model.SetThreshold(Math.Clamp(Math.Round(Db.Of(amp)), -80, 0));
                break;
            case Drag.Start or Drag.End or Drag.Body or Drag.FadeOut or Drag.FadeIn when dragMark != null && dragShape != null:
                if (Math.Abs(p.X - press.X) < 3) break;
                var d = TimeAt(p.X) - TimeAt(press.X); var o = dragShape; var part = drag;
                model.Reshape([dragMark.Id], s =>
                {
                    switch (part)
                    {
                        case Drag.Start: s.Start = Math.Min(o.Start + d, o.End - TimeMap.MinSpan); break;
                        case Drag.End: s.End = Math.Max(o.End + d, o.Start + TimeMap.MinSpan); break;
                        case Drag.Body: s.Start = o.Start + d; s.End = o.End + d; break;
                        case Drag.FadeOut: s.FadeOut = Math.Max(0, o.FadeOut + d * 1000); break;
                        default: s.FadeIn = Math.Max(0, o.FadeIn - d * 1000); break;
                    }
                }, "arrastre" + part);
                break;
            case Drag.Rail: model.RailWidth = Math.Clamp(p.X, 170, 360); break;
            case Drag.RowHeight: model.RowHeight = p.Y + scroll - model.Tracks.FindIndex(t => t.Id == dragTrack) * RowH; break;
            case Drag.Channel:
                if (Alt && (Math.Abs(p.X - press.X) > 6 || Math.Abs(p.Y - press.Y) > 6)) { drag = Drag.None; ReleaseMouseCapture(); ToDaw(dragTrack); }
                break;
        }
    }
    void Hover(Point p)
    {
        if (p.X < Left + 4) { Cursor = Math.Abs(p.X - Left) < 4 && !model.RailMini ? Cursors.SizeWE : Cursors.Arrow; return; }
        var (t, y, h) = Row(p.Y);
        if (t == null) { Cursor = Cursors.Arrow; return; }
        if (model.ZoomTool) { Cursor = Cursors.Cross; return; }
        if (OnThreshold(t, p, y, h)) { Cursor = Cursors.SizeNS; return; }
        Cursor = Hit(t, p, y, h).Part switch { Drag.Start or Drag.End or Drag.FadeIn or Drag.FadeOut => Cursors.SizeWE, Drag.Body => Cursors.Hand, _ => Cursors.IBeam };
    }
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        if (!IsMouseCaptured) return;
        var p = e.GetPosition(this);
        ReleaseMouseCapture();
        if (drag == Drag.Select && Math.Abs(p.X - press.X) <= 3 && !Shift) { model.Range = null; model.Seek(TimeAt(press.X)); }
        if (drag == Drag.Zoom && Math.Abs(p.X - press.X) > 4) { model.Go(PipoBox.Span.Of(TimeAt(press.X), TimeAt(p.X)), 0); model.ZoomTool = false; }
        drag = Drag.None; zoomBox = null; model.Dragging = false; model.Notify(); InvalidateVisual();
    }
    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        e.Handled = true;
        if (Alt) { model.RowHeight += e.Delta / 120.0 * 8; return; }
        if (TimeWheel(e.Delta, e.GetPosition(this).X)) return;
        if (ContentHeight > ActualHeight) Scroll -= e.Delta / 2.0;
        else model.SetOffset(model.Offset - e.Delta / 120.0 * model.SpanSeconds / 12);
    }

    protected override void OnMouseRightButtonDown(MouseButtonEventArgs e)
    {
        var p = e.GetPosition(this);
        var (t, _, _) = Row(p.Y);
        if (t == null) return;
        if (!model.Selected.Contains(t.Id)) model.Selected = [t.Id];
        var ids = model.Selected.ToHashSet();
        var items = new List<(string, Action?, bool)>();
        if (p.X >= Left)
        {
            if (model.Range is { } r && r.Track == t.Id)
            {
                items.Add(("Silenciar (Supr)", () => model.SilenceRange([t.Id]), false));
                if (ids.Count > 1) items.Add(($"Silenciar en los {ids.Count} elegidos", () => model.SilenceRange(model.Selected), false));
                items.Add(("Acercar a la selección (E)", model.ZoomToggle, false));
                if (model.AlignOpen) items.Add(("Alinear solo esta parte", () => model.AnalyzeAlign(model.Range), false));
                items.Add(("-", null, false));
            }
            items.Add(("Ver todo (Alt+A)", model.ShowAll, false));
        }
        else
        {
            items.Add(("Renombrar…", () => { if (Ui.Ask("Nombre del canal", t.Name) is string n && n.Trim().Length > 0) model.Update(t.Id, x => x.Name = n.Trim()); }, false));
            items.Add(("Usar como guía", () => model.SetGuide(t.Id), model.Guide == t.Id));
            items.Add(("Es el canal que se cuela", () => model.SetBleed(t.Id), model.BleedFrom == t.Id));
            items.Add(("-", null, false));
            foreach (var group in model.Groups) items.Add(($"Grupo: {group.Name}", () => model.Assign(ids, group.Id), t.Group == group.Id));
            items.Add(("Grupo: ninguno", () => model.Assign(ids, ChannelGroup.None), model.Group(t.Group) == null));
            items.Add(("Grupo nuevo…", () => { if (Ui.Ask("Nombre del grupo") is string n) model.AddGroup(n, ids); }, false));
            if (model.Group(t.Group) is { } own)
            {
                items.Add(($"Renombrar «{own.Name}»…", () => { if (Ui.Ask("Nombre del grupo", own.Name) is string n) model.RenameGroup(own.Id, n); }, false));
                items.Add(($"Color de «{own.Name}»: cambiar", () =>
                {
                    var i = Array.FindIndex(ChannelGroup.Palette, c => c.Hex == own.Hex);
                    model.ColorGroup(own.Id, ChannelGroup.Palette[(i + 1) % ChannelGroup.Palette.Length].Hex);
                }, false));
                items.Add(($"Subir «{own.Name}»", () => model.MoveGroup(own.Id, -1), false));
                items.Add(($"Bajar «{own.Name}»", () => model.MoveGroup(own.Id, 1), false));
                items.Add(($"Elegir todo «{own.Name}»", () => model.Selected = model.Members(own.Id), false));
                items.Add(($"Eliminar el grupo «{own.Name}»", () => model.RemoveGroup(own.Id), false));
            }
            items.Add(("-", null, false));
            items.Add(("Llevar al DAW", () => ToDaw(t.Id), false));
            items.Add(("Quitar canal", () => model.Remove(t.Id), false));
        }
        var menu = Ui.Menu([.. items]);
        menu.PlacementTarget = this; menu.IsOpen = true;
        e.Handled = true;
    }
    public void Forget() { images.Clear(); spectra.Clear(); }
}
