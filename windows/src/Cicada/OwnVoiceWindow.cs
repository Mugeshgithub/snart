// Copyright 2026 CognivexAI. Apache License 2.0.
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace Cicada.App;

/// The PC's real microphone (never CABLE Output: Endpoints.Microphone skips it) for OwnVoiceRecording.
sealed class RealMic(DeviceRecorder recorder) : IMicRecorder
{
    public static IMicRecorder? Open() => Endpoints.Microphone() is { } m ? new RealMic(new DeviceRecorder(m.Id)) : null;
    public void Start() => recorder.Start();
    public short[] Stop() => recorder.Stop();
    public float Level => recorder.Level;
    public string? Error => recorder.Error;
}

/// A WAV standing in for the microphone (the debug pipe's `show "own voice <wav>"`, for the VM).
sealed class FileMic(byte[] wav) : IMicRecorder
{
    public void Start() { }
    public short[] Stop()
    {
        var pcm = LingClient.PcmFromWav(wav);
        var s = new short[pcm.Length / 2];
        Buffer.BlockCopy(pcm, 0, s, 0, s.Length * 2);
        return s;
    }
    public float Level => 0.25f;
    public string? Error => null;
}

/// "Create your voice" (Pro), as on the Mac: read the passage for at least 45 s (it stops at 3 min),
/// listen back or record again, tick the consent box, and the recording goes to Snart's server,
/// which makes the voice. Then it is chosen, and "Hear it" plays a line in it.
sealed class OwnVoiceWindow
{
    public const string PrivacyUrl = SupportLinks.Privacy;
    public const string Consent = "This is my own voice, I'm 18 or older, and I agree that Snart sends this recording to ElevenLabs to make my voice.";

    readonly Controller app;
    readonly Window window;
    readonly Border body = new() { Padding = new Thickness(24) };
    readonly OwnVoiceRecording recording;
    readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(100) };
    bool consent, playing, hearing;
    // Updated ten times a second while recording, without rebuilding the window.
    ColumnDefinition? levelOn, levelOff;
    TextBlock? clock, note;
    static readonly SolidColorBrush Red = new(Color.FromRgb(0xE3, 0x54, 0x4F));

    OwnVoiceWindow(Controller app, Window? owner, Func<IMicRecorder?> mic)
    {
        this.app = app;
        recording = new OwnVoiceRecording(mic);
        window = new Window
        {
            Owner = owner, WindowStyle = WindowStyle.None, AllowsTransparency = true, Background = Brushes.Transparent,
            ResizeMode = ResizeMode.NoResize, ShowInTaskbar = false, SizeToContent = SizeToContent.Height, Width = 520 + 32,
            WindowStartupLocation = owner is null ? WindowStartupLocation.CenterScreen : WindowStartupLocation.CenterOwner,
            Topmost = owner is null, FontFamily = Palette.Font, Title = "Create your voice",
            Content = new Border
            {
                Margin = new Thickness(16), Background = Palette.Surface, BorderBrush = Palette.Line, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(16),
                Effect = new System.Windows.Media.Effects.DropShadowEffect { BlurRadius = 32, ShadowDepth = 8, Opacity = 0.18 },
                Child = body,
            },
        };
        window.MouseLeftButtonDown += (_, e) => { if (e.ButtonState == MouseButtonState.Pressed && e.OriginalSource is not CheckBox) try { window.DragMove(); } catch { } };
        window.KeyDown += (_, e) => { if (e.Key == Key.Escape && recording.State != OwnVoiceRecording.Phase.Uploading) window.Close(); };
        // Closing drops the recording: nothing of it stays on the PC.
        window.Closed += (_, _) => { timer.Stop(); recording.Discard(); app.StopPreview(); };
        timer.Tick += (_, _) => Tick();
    }

    /// Shows the window. `wav`: a recording to use in place of the microphone (debug only).
    public static void Open(Controller app, byte[]? wav = null)
    {
        var w = new OwnVoiceWindow(app, app.OpenSettings, wav is null ? RealMic.Open : () => new FileMic(wav));
        w.Render();
        if (wav is not null) w.window.Loaded += (_, _) => { w.recording.Start(); w.recording.Stop(); w.Render(); };
        w.window.ShowDialog();
    }

    void Render()
    {
        levelOn = levelOff = null; clock = null; note = null;
        var done = recording.State == OwnVoiceRecording.Phase.Done;
        var stack = new StackPanel();
        stack.Children.Add(Ui.Text(done ? "Your voice is ready" : "Create your voice", 18, Palette.Ink, FontWeights.Bold));
        stack.Children.Add(Spaced(Ui.Text(done ? (app.Account.Info?.Pro == true ? "From now on they hear you in your own voice." : "Saved for 7 days. Go Pro and they hear you in it on calls.") : "Somewhere quiet, read this aloud at your normal pace. About a minute is right.", 12, Palette.Secondary), 4));
        if (done) stack.Children.Add(Spaced(Ready(), 16));
        else foreach (var e in Record()) stack.Children.Add(Spaced(e, 14));
        stack.Children.Add(Spaced(Footer(done), 16));
        body.Child = stack;
    }

    /// Everything in the window but the reading text, with its shadow margin (measured: 675 px
    /// in all, the text 393 of it), and a little air.
    const double OtherHeight = 330;

    /// A white panel with a hairline, as the Mac's.
    static Border Panel(UIElement child) => new()
    {
        Background = Brushes.White, BorderBrush = Palette.StrokeSoft, BorderThickness = new Thickness(0.8),
        CornerRadius = new CornerRadius(14), Padding = new Thickness(16), Child = child,
    };

    IEnumerable<FrameworkElement> Record()
    {
        var phase = recording.State;
        // All of it in sight: nobody should have to scroll while reading aloud. Only on a screen
        // too short for the whole window (720p) does the text scroll, the rest staying in view.
        var passage = Ui.Text(OwnVoiceRecording.Passage, 13, Palette.Ink);
        passage.LineHeight = 19;
        var room = SystemParameters.WorkArea.Height - OtherHeight;
        yield return Panel(new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, MaxHeight = Math.Max(140, room), Content = passage, Padding = new Thickness(0, 0, 4, 0) });
        yield return phase == OwnVoiceRecording.Phase.Uploading ? Uploading() : RecordRow();
        yield return ConsentRow(phase != OwnVoiceRecording.Phase.Uploading);
    }

    FrameworkElement RecordRow()
    {
        var phase = recording.State;
        var on = phase == OwnVoiceRecording.Phase.Recording;
        // The round record button: a red dot, a red square while recording.
        var mark = on ? (FrameworkElement)new Border { Width = 16, Height = 16, CornerRadius = new CornerRadius(4), Background = Red }
                      : new System.Windows.Shapes.Ellipse { Width = 20, Height = 20, Fill = Red };
        var round = new Button
        {
            Width = 48, Height = 48, Cursor = Cursors.Hand, Background = Brushes.White, BorderBrush = Palette.Line, BorderThickness = new Thickness(0.8),
            Content = mark, ToolTip = on ? "Stop" : "Record", VerticalAlignment = VerticalAlignment.Center,
        };
        round.Template = RoundTemplate();
        round.Click += (_, _) => { if (on) Stop(); else Start(); };
        System.Windows.Automation.AutomationProperties.SetName(round, on ? "Stop" : "Record");

        clock = Ui.Text(Clock(recording.Seconds), 20, Palette.Ink, FontWeights.SemiBold, wrap: false);
        note = Ui.Text(TimerNote(), 11, Palette.Tertiary, wrap: false);
        note.Margin = new Thickness(6, 0, 0, 3); note.VerticalAlignment = VerticalAlignment.Bottom;
        var level = Bar(Palette.Success, 4, out levelOn, out levelOff);
        level.Width = 160; level.HorizontalAlignment = HorizontalAlignment.Left;
        level.Margin = new Thickness(0, 6, 0, 0);
        var readout = Ui.Stack(0, Ui.Row(0, clock, note), level);
        readout.VerticalAlignment = VerticalAlignment.Center;
        readout.Margin = new Thickness(14, 0, 0, 0);
        Show();

        var row = new DockPanel();
        DockPanel.SetDock(round, Dock.Left);
        row.Children.Add(round);
        if (phase == OwnVoiceRecording.Phase.Recorded || phase == OwnVoiceRecording.Phase.Failed && recording.Wav is not null)
        {
            var buttons = Ui.Row(8, Ui.Button(playing ? "Stop" : "Play", PlayBack, height: 30), Ui.Button("Re-record", Start, height: 30));
            buttons.VerticalAlignment = VerticalAlignment.Center;
            DockPanel.SetDock(buttons, Dock.Right);
            row.Children.Add(buttons);
        }
        row.Children.Add(readout);
        return row;
    }

    string TimerNote() => recording.State switch
    {
        OwnVoiceRecording.Phase.Recording => recording.Seconds >= OwnVoiceRecording.MinSeconds ? "Stop when you finish, or keep going" : "at least 0:45",
        OwnVoiceRecording.Phase.Recorded => "recorded",
        _ => recording.Wav is not null ? "recorded" : "Press to record, at least 0:45",
    };

    /// Most of the wait is ElevenLabs making the voice: time, not bytes, is the honest measure.
    FrameworkElement Uploading()
    {
        var bar = Bar(Palette.AccentFill, 4, out var doneOn, out var doneOff);
        var since = DateTime.UtcNow;
        var tick = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(250) };
        tick.Tick += (_, _) =>
        {
            if (recording.State != OwnVoiceRecording.Phase.Uploading) { tick.Stop(); return; }
            var d = Math.Min(0.95, (DateTime.UtcNow - since).TotalSeconds / 30);
            doneOn.Width = new GridLength(d, GridUnitType.Star); doneOff.Width = new GridLength(1 - d, GridUnitType.Star);
        };
        tick.Start();
        var s = Ui.Stack(8, Ui.Text("Making your voice… about 30 seconds", 13, Palette.Ink), bar);
        s.MinHeight = 48;
        return s;
    }

    FrameworkElement ConsentRow(bool enabled)
    {
        var box = Ui.Check(Consent, consent, v => { consent = v; Render(); });
        if (box.Content is StackPanel row && row.Children.OfType<TextBlock>().FirstOrDefault() is { } label)
        {
            label.TextWrapping = TextWrapping.Wrap; label.MaxWidth = 440; label.FontSize = 12;
        }
        box.IsEnabled = enabled;
        var privacy = Ui.LinkText("Privacy", () => Controller.Open(PrivacyUrl), 11);
        privacy.Foreground = Palette.Secondary;
        privacy.TextDecorations = TextDecorations.Underline;
        privacy.Margin = new Thickness(28, 3, 0, 0);
        return Ui.Stack(0, box, privacy);
    }

    FrameworkElement Ready()
    {
        var hear = Ui.Button(hearing ? "Playing…" : "Hear it", () => _ = HearIt(), height: 30);
        hear.IsEnabled = !hearing;
        var dock = new DockPanel();
        var tick = Ui.Icon(Icons.Check, 24, Palette.Success, stroke: 2.4);
        tick.Margin = new Thickness(0, 0, 12, 0);
        DockPanel.SetDock(tick, Dock.Left);
        DockPanel.SetDock(hear, Dock.Right);
        dock.Children.Add(tick);
        dock.Children.Add(hear);
        var pro = app.Account.Info?.Pro == true;
        if (!pro)
        {
            var go = Ui.Button("Go Pro", () => _ = app.Buy("pro"), Ui.Kind.Primary, height: 30);
            go.Margin = new Thickness(8, 0, 0, 0);
            DockPanel.SetDock(go, Dock.Right);
            dock.Children.Insert(dock.Children.Count - 1, go);
        }
        var t = Ui.Text(pro ? "Your voice is chosen for every language." : "Hear it free. To use it on calls, go Pro.", 13, Palette.Ink);
        t.VerticalAlignment = VerticalAlignment.Center;
        dock.Children.Add(t);
        return Panel(dock);
    }

    /// The status line (a failure, calmly) and the buttons: Cancel and Upload, or Done.
    FrameworkElement Footer(bool done)
    {
        var dock = new DockPanel();
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        if (done) buttons.Children.Add(Ui.Button("Done", window.Close, Ui.Kind.Primary, height: 32));
        else
        {
            var busy = recording.State == OwnVoiceRecording.Phase.Uploading;
            var cancel = Ui.LinkText("Cancel", () => { if (!busy) window.Close(); }, 12);
            cancel.Foreground = Palette.Secondary; cancel.VerticalAlignment = VerticalAlignment.Center;
            cancel.Margin = new Thickness(0, 0, 14, 0);
            var upload = Ui.Button("Upload", () => _ = Upload(), Ui.Kind.Primary, height: 32);
            upload.IsEnabled = !busy && recording.CanUpload(consent);
            upload.Opacity = upload.IsEnabled ? 1 : 0.45;
            buttons.Children.Add(cancel);
            buttons.Children.Add(upload);
        }
        DockPanel.SetDock(buttons, Dock.Right);
        dock.Children.Add(buttons);
        var status = Ui.Text(recording.Problem ?? "", 11.5, Palette.WarnIcon);
        status.VerticalAlignment = VerticalAlignment.Center; status.Margin = new Thickness(0, 0, 8, 0);
        dock.Children.Add(status);
        return dock;
    }

    static ControlTemplate RoundTemplate()
    {
        var border = new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.CornerRadiusProperty, new CornerRadius(24));
        foreach (var (dp, path) in new[] { (Border.BackgroundProperty, "Background"), (Border.BorderBrushProperty, "BorderBrush"), (Border.BorderThicknessProperty, "BorderThickness") })
            border.SetBinding(dp, new System.Windows.Data.Binding(path) { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        var content = new FrameworkElementFactory(typeof(ContentPresenter));
        content.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Center);
        content.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
        border.AppendChild(content);
        return new ControlTemplate(typeof(Button)) { VisualTree = border };
    }

    void Start()
    {
        app.StopPreview();
        playing = false;
        if (recording.Start())
        {
            Log.Debug("own voice: recording");
            timer.Start();
        }
        Render();
    }

    void Stop()
    {
        timer.Stop();
        recording.Stop();
        Log.Debug($"own voice: {recording.Seconds:F0} s recorded");
        Render();
    }

    void Tick()
    {
        if (recording.Tick()) { timer.Stop(); Render(); return; }
        Show();
    }

    async void PlayBack()
    {
        if (recording.Wav is not { } wav) return;
        if (playing) { app.StopPreview(); return; }
        playing = true; Render();
        try { await app.PlayRecording(wav); } finally { playing = false; Render(); }
    }

    async Task Upload()
    {
        app.StopPreview();
        playing = false;
        var pending = app.CreateOwnVoice(recording, consent);
        Render();
        var (result, _) = await pending;
        Log.Debug($"own voice: upload {result}");
        Render();
    }

    async Task HearIt()
    {
        hearing = true; Render();
        try { await app.HearAccountVoice(app.Settings.Theirs); } finally { hearing = false; Render(); }
    }

    // MARK: Pieces

    static FrameworkElement Spaced(FrameworkElement e, double top) { e.Margin = new Thickness(e.Margin.Left, top, 0, 0); return e; }

    static string Clock(double s) => $"{(int)s / 60}:{(int)s % 60:00}";

    static Grid Bar(Brush fill, double height, out ColumnDefinition on, out ColumnDefinition off)
    {
        var grid = new Grid { Height = height, VerticalAlignment = VerticalAlignment.Center };
        on = new ColumnDefinition { Width = new GridLength(0, GridUnitType.Star) };
        off = new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) };
        grid.ColumnDefinitions.Add(on);
        grid.ColumnDefinitions.Add(off);
        var back = new Border { Background = Palette.Subtle, CornerRadius = new CornerRadius(height / 2) };
        Grid.SetColumnSpan(back, 2);
        grid.Children.Add(back);
        grid.Children.Add(new Border { Background = fill, CornerRadius = new CornerRadius(height / 2) });
        return grid;
    }

    void Show()
    {
        var level = recording.State == OwnVoiceRecording.Phase.Recording ? Math.Clamp(recording.Level, 0, 1) : 0;
        if (levelOn is not null && levelOff is not null) { levelOn.Width = new GridLength(level, GridUnitType.Star); levelOff.Width = new GridLength(1 - level, GridUnitType.Star); }
        if (clock is not null) clock.Text = Clock(recording.Seconds);
        if (note is not null) note.Text = TimerNote();
    }
}
