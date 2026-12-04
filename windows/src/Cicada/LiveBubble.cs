// Copyright 2026 CognivexAI. Apache License 2.0.
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace Cicada.App;

/// Snart's bubble, as on the Mac (LiveWindow.swift): a small floating drop beside the call. The
/// pair (EN ⇄ FR, click to swap), the last lines (theirs translated, yours as they heard it), and
/// the talk line. It never takes focus and stays out of screen sharing, like the notes window.
sealed class LiveBubble : Window
{
    readonly Controller app;
    readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromSeconds(1) };
    readonly TextBlock clockText = Ui.Text("", 12, Palette.Secondary, wrap: false);
    /// The red dot only while a meeting is being heard.
    readonly FrameworkElement liveDot = Ui.LiveDot(7);
    readonly ContentControl body = new(), talk = new(), chip = new(), mode = new(), end = new(), pill = new(), aloud = new();
    bool notes, renderQueued;
    // The head row's parts BubbleHead fits into its width.
    readonly DockPanel head = new() { Margin = new Thickness(14, 12, 10, 6), LastChildFill = false };
    readonly StackPanel left, buttons;
    readonly FrameworkElement clockRow;
    /// The head's width inside the bubble (360, less the shadow's room, border and margins), until
    /// it has been laid out.
    const double HeadWidth = 334;

    static readonly SolidColorBrush Brand = new(Color.FromRgb(0x2F, 0x62, 0xE0));
    static readonly SolidColorBrush Glass = new(Color.FromArgb(0xF2, 0xFA, 0xFB, 0xFD));
    static readonly SolidColorBrush Bead = new(Color.FromArgb(0xC0, 0xFF, 0xFF, 0xFF));

    public LiveBubble(Controller app)
    {
        this.app = app;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = true;
        ShowInTaskbar = false;
        ShowActivated = false;
        ResizeMode = ResizeMode.NoResize;
        FontFamily = Palette.Font;
        Title = "Snart";
        Width = 360 + 2 * Ui.ShadowRoom;
        Height = 236 + 2 * Ui.ShadowRoom;
        var area = SystemParameters.WorkArea;
        Left = area.Right - Width - 12 + Ui.ShadowRoom;
        Top = area.Top + 12 - Ui.ShadowRoom;
        SourceInitialized += (_, _) =>
        {
            Native.MakeNonActivating(this);
            Native.SetCaptureVisible(this, app.Settings.ShowInCapture);
        };
        MouseLeftButtonDown += (_, e) => { if (e.ButtonState == MouseButtonState.Pressed) try { DragMove(); } catch { } };
        clock.Tick += (_, _) => Tick();
        IsVisibleChanged += (_, _) => { if (IsVisible) clock.Start(); else clock.Stop(); };

        // Signed in and under 10 minutes: a tiny "12 min left" beside the pair. The 360 px head
        // can't always hold it with an hour's clock and the four buttons: FitHead drops the clock
        // first, as the Mac does; nothing moves when the pill is absent.
        left = Ui.Row(8, AppIcon.Small(20), chip, pill);
        clockRow = Ui.Row(6, liveDot, clockText);
        buttons = Ui.Row(0,
            aloud,
            Ui.IconButton(Icons.Notes, "Notes", () => { notes = !notes; Render(); }, Palette.Secondary, BubbleHead.ButtonSize, 15),
            Ui.IconButton(Icons.Gear, "Settings", app.ShowSettings, Palette.Secondary, BubbleHead.ButtonSize, 15),
            Ui.IconButton(Icons.Close, "Hide. Reopen it from the tray.", Hide, Palette.Secondary, BubbleHead.ButtonSize, 14));
        var right = Ui.Row(BubbleHead.ButtonsGap, clockRow, buttons);
        // The right side is docked first, so it is given its width before the left.
        DockPanel.SetDock(right, Dock.Right);
        head.Children.Add(right);
        DockPanel.SetDock(left, Dock.Left);
        head.Children.Add(left);
        head.SizeChanged += (_, _) => FitHead();

        var foot = new DockPanel { Margin = new Thickness(12, 4, 12, 12) };
        // End the meeting while listening; start one when not (as the Mac's bubble).
        DockPanel.SetDock(end, Dock.Right);
        foot.Children.Add(end);
        // Hold the key, or hands-free: one click switches, as the Mac's ⌥ / 〰.
        DockPanel.SetDock(mode, Dock.Left);
        mode.Margin = new Thickness(0, 0, 6, 0);
        foot.Children.Add(mode);
        foot.Children.Add(new Border { Background = Bead, CornerRadius = new CornerRadius(17), Padding = new Thickness(14, 8, 14, 8), Margin = new Thickness(0, 0, 8, 0), Child = talk });

        var root = new DockPanel();
        DockPanel.SetDock(head, Dock.Top);
        DockPanel.SetDock(foot, Dock.Bottom);
        root.Children.Add(head);
        root.Children.Add(foot);
        body.Margin = new Thickness(16, 0, 16, 2);
        root.Children.Add(body);
        Content = Ui.Floating(root, Glass, 22);
        Render();
    }

    /// Changes come from engine threads: one render on the UI thread.
    public void Refresh()
    {
        if (renderQueued) return;
        renderQueued = true;
        Dispatcher.BeginInvoke(DispatcherPriority.Background, () => { renderQueued = false; Render(); });
    }

    bool busyShown;

    void Tick()
    {
        // The busy line goes by itself after a while: redraw when it comes or goes.
        if (app.Account.ServiceBusy != busyShown) { busyShown = !busyShown; Render(); return; }
        var s = app.Listen.SessionId is { } id ? app.Store.Get(id) : null;
        clockText.Text = app.Listen.Listening && s is not null ? Languages.Clock((DateTimeOffset.Now - s.StartedAt).TotalSeconds) : "";
        liveDot.Visibility = app.Listen.Listening ? Visibility.Visible : Visibility.Collapsed;
        FitHead();
    }

    /// Measures the head's parts as they are now and lets BubbleHead decide: the clock shown or
    /// not, the pill cut short or not, the buttons' size. Every second, as the clock grows.
    void FitHead()
    {
        var any = new Size(double.PositiveInfinity, double.PositiveInfinity);
        pill.MaxWidth = double.PositiveInfinity;
        clockRow.Visibility = Visibility.Visible;
        left.Measure(any);
        clockRow.Measure(any);
        var pillWidth = pill.Content is null ? 0 : pill.DesiredSize.Width;
        var clockWidth = app.Listen.Listening ? clockRow.DesiredSize.Width : 0;
        var fit = BubbleHead.For(head.ActualWidth > 0 ? head.ActualWidth : HeadWidth, left.DesiredSize.Width - pillWidth, pillWidth, clockWidth, buttons.Children.Count);
        clockRow.Visibility = fit.ShowClock ? Visibility.Visible : Visibility.Collapsed;
        if (fit.PillMax is { } max) pill.MaxWidth = Math.Max(0, max - pill.Margin.Left);
        // The read-aloud button sits in a ContentControl (it changes with the setting).
        foreach (var child in buttons.Children)
            if ((child is Button ? child : child is ContentControl { Content: Button inner } ? inner : null) is FrameworkElement b) b.Width = b.Height = fit.Button;
    }

    static string Short(string code) => Languages.Base(code).ToUpperInvariant();

    void Render()
    {
        var st = app.Settings;
        var pair = Ui.Row(6,
            Ui.Text(Short(st.Mine), 13, Palette.Ink, FontWeights.SemiBold, wrap: false),
            Ui.Icon(Icons.Arrow, 12, Palette.Secondary),
            Ui.Text(Short(st.Theirs), 13, Palette.Ink, FontWeights.SemiBold, wrap: false));
        var swap = new Button { Content = pair, Padding = new Thickness(10, 4, 10, 4), Background = Bead, BorderThickness = new Thickness(0), Cursor = Cursors.Hand, ToolTip = "Swap languages" };
        swap.Template = BeadTemplate();
        swap.Click += (_, _) => app.SetLanguages(st.Theirs, st.Mine);
        chip.Content = swap;
        pill.Content = Pill();
        body.Content = app.Listen.Listening && app.ConfirmingEnd ? EndConfirm()
            : !app.Listen.Listening && app.ConfirmingStart ? StartConfirm()
            : notes ? Notes() : Lines();
        talk.Content = TalkLine();
        end.Content = app.Listen.Listening
            ? Ui.IconButton(Icons.Stop, "End call", app.RequestStop, Palette.Ink, 36, 14, fill: true)
            : Ui.IconButton(Icons.Play, "Start", () => _ = app.ToggleListening(), Brand, 36, 15, fill: true);
        // Their side read aloud to you, in your language, with Windows' voice.
        var reading = st.ReadAloud;
        aloud.Content = Ui.IconButton(reading ? Icons.Speaker : Icons.SpeakerOff,
            reading ? "Reading them aloud to you. Click to stop" : "Read them aloud to you (headphones are best)",
            () => app.SetReadAloud(!app.Settings.ReadAloud), reading ? Brand : Palette.Secondary, BubbleHead.ButtonSize, 15);
        var hands = app.Settings.HandsFree;
        mode.Content = Ui.IconButton(hands ? Icons.Wave : Icons.Keyboard, hands ? "Just talk. Snart speaks when you pause." : $"Hold {PushToTalk.Label} and talk",
            () => app.SetHandsFree(!app.Settings.HandsFree), hands ? Brand : Palette.Secondary, 34, 15);
        Tick();
    }

    /// "12 min left", or "Out of minutes": a click opens the checkout (Pro, or an hour on Pro).
    UIElement? Pill()
    {
        if (app.MinutesPill is not { } text) return null;
        var out_ = app.Account.OutOfMinutes;
        var b = new Button
        {
            Content = Ui.Text(text, 11, out_ ? Palette.WarnIcon : Palette.Secondary, wrap: false),
            Padding = new Thickness(8, 2, 8, 3), Background = Bead, BorderBrush = Palette.StrokeSoft, BorderThickness = new Thickness(0.8),
            Cursor = Cursors.Hand, VerticalAlignment = VerticalAlignment.Center, ToolTip = out_ ? "Get more minutes" : "Minutes left this month",
        };
        b.Template = BeadTemplate();
        b.Click += (_, _) => _ = app.Buy(app.UpgradeItem);
        System.Windows.Automation.AutomationProperties.SetName(b, text);
        return b;
    }

    static ControlTemplate BeadTemplate()
    {
        var border = new FrameworkElementFactory(typeof(Border));
        border.SetValue(Border.CornerRadiusProperty, new CornerRadius(14));
        border.SetBinding(Border.BackgroundProperty, new System.Windows.Data.Binding("Background") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        border.SetBinding(Border.PaddingProperty, new System.Windows.Data.Binding("Padding") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        border.SetBinding(Border.BorderBrushProperty, new System.Windows.Data.Binding("BorderBrush") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        border.SetBinding(Border.BorderThicknessProperty, new System.Windows.Data.Binding("BorderThickness") { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        border.AppendChild(new FrameworkElementFactory(typeof(ContentPresenter)));
        return new ControlTemplate(typeof(Button)) { VisualTree = border };
    }

    /// The last few lines, newest at the bottom: the original small and grey, the translation bold.
    UIElement Lines()
    {
        var s = app.Listen.SessionId is { } id ? app.Store.Get(id) : null;
        var lines = s?.Lines.TakeLast(3).ToList() ?? [];
        if (lines.Count == 0)
        {
            var hint = app.Listen.Listening && app.Account.SignedIn && app.Account.MeetingElsewhere ? SnartAccount.Say(SnartAccount.Result.MeetingOpen)
                : app.Listen.Listening ? "Snart is listening"
                : app.Account.SignedIn && app.Account.OutOfMinutes ? "Your minutes for this month are used up."
                : "Ready when you are.";
            return Ui.Text(hint, 13, Palette.Secondary);
        }
        var stack = new StackPanel { VerticalAlignment = VerticalAlignment.Bottom };
        foreach (var l in lines)
        {
            var mine = l.Speaker == "me";
            var tag = Ui.Text(mine ? "You" : Short(l.SrcLang), 11, mine ? Palette.Live : Palette.Tertiary, FontWeights.SemiBold, wrap: false);
            tag.Width = 30;
            var text = new StackPanel
            {
                Children =
                {
                    Ui.Text(l.Src, 12, Palette.Secondary),
                    Ui.Text(l.Dst ?? "…", 14, Palette.Ink, FontWeights.SemiBold),
                },
            };
            var row = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
            DockPanel.SetDock(tag, Dock.Left);
            row.Children.Add(tag);
            row.Children.Add(text);
            stack.Children.Add(row);
        }
        return Scrolled(new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Hidden, Content = stack });
    }

    /// "End the call?" in the lines' place, as the Mac's endConfirm: without it the End button of a
    /// meeting with lines did nothing to be seen. Keeping going is the first, easy answer.
    UIElement EndConfirm()
    {
        var stack = Ui.Stack(10,
            Ui.Text("End the call? Your notes will be ready in a moment.", 13, Palette.Ink),
            Ui.Row(8, Ui.Button("Keep going", app.CancelStop, height: 30), Ui.Button("End call", () => _ = app.StopListening(), Ui.Kind.Danger, height: 30)));
        stack.VerticalAlignment = VerticalAlignment.Bottom;
        return stack;
    }

    /// "Start the call?" before the minutes start counting (App.AskStart). Not yet is the easy answer.
    UIElement StartConfirm()
    {
        var left = app.Account.Info is { SecondsLeft: > 0 } info ? $" {SnartAccount.Left(info.SecondsLeft)} left." : "";
        var noAsk = new CheckBox { Content = Ui.Text("Don't ask again", 11, Palette.Secondary, wrap: false), VerticalContentAlignment = VerticalAlignment.Center };
        var stack = Ui.Stack(8,
            Ui.Text("Start the call?", 14, Palette.Ink, FontWeights.SemiBold),
            Ui.Text("Minutes count from Start until End call." + left, 12, Palette.Secondary),
            Ui.Row(8, Ui.Button("Not yet", app.CancelStart, height: 30), Ui.Button("Start", () => app.ConfirmStart(noAsk.IsChecked == true), Ui.Kind.Primary, height: 30)),
            noAsk);
        stack.VerticalAlignment = VerticalAlignment.Bottom;
        return stack;
    }

    /// Kept at the newest line as lines come in; scrolling up to read stays where it is.
    static ScrollViewer Scrolled(ScrollViewer sv)
    {
        sv.Loaded += (_, _) => sv.ScrollToEnd();
        sv.ScrollChanged += (_, e) => { if (e.ExtentHeightChange > 0) sv.ScrollToEnd(); };
        return sv;
    }

    UIElement Notes()
    {
        var s = app.Listen.SessionId is { } id ? app.Store.Get(id) : null;
        var n = s?.Notes;
        if (n is null || n.IsEmpty) return Ui.Text("Notes appear here as the meeting goes on.", 13, Palette.Secondary);
        var stack = new StackPanel();
        if (n.Summary.Length > 0) stack.Children.Add(Ui.Text(n.Summary, 13, Palette.Ink));
        foreach (var t in n.Todos.Take(4)) stack.Children.Add(Ui.Text("• " + t.WithOwner, 12, Palette.Body));
        return new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = stack };
    }

    /// What the talk key is doing, in one line.
    UIElement TalkLine()
    {
        var sp = app.Speak;
        var theirs = Ui.TargetName(app.Settings.Theirs);
        var (icon, color, text) = sp.State switch
        {
            SpeakEngine.Phase.Recording => (Icons.Mic, Palette.Live, "Go ahead, Snart is listening"),
            SpeakEngine.Phase.Translating => (Icons.Wave, Palette.Live, "Translating…"),
            SpeakEngine.Phase.Speaking => (Icons.Speaker, Palette.Live, sp.Heard ?? $"Speaking {theirs}…"),
            SpeakEngine.Phase.Failed => (Icons.Warning, Palette.Danger, sp.Problem ?? "Nothing sent"),
            // Snart's own services busy (502 upstream): one calm line, never a sign-out.
            _ when app.Account.SignedIn && app.Account.ServiceBusy => (Icons.Warning, Palette.WarnIcon, SnartAccount.Say(SnartAccount.Result.ServiceBusy)),
            _ when !app.Settings.Speak => (Icons.Keyboard, Palette.Secondary, "Turn on speaking in Settings › Interpreting"),
            _ when app.Settings.HandsFree && app.HandsFreeOn => (Icons.Wave, Palette.Secondary, $"Just talk. They hear you in {theirs}"),
            _ when app.Settings.HandsFree && !app.Listen.Listening => (Icons.Wave, Palette.Secondary, "Press Start, then just talk"),
            _ => (Icons.Keyboard, Palette.Secondary, $"Hold {PushToTalk.Label} and talk. They hear {theirs}"),
        };
        var t = Ui.Text(text, 13, sp.State == SpeakEngine.Phase.Idle ? Palette.Secondary : Palette.Ink, wrap: false);
        t.TextTrimming = TextTrimming.CharacterEllipsis;
        return Ui.Row(8, Ui.Icon(icon, 14, color), t);
    }
}
