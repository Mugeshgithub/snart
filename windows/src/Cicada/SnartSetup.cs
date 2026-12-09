// Copyright 2026 CognivexAI. Apache License 2.0.
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace Cicada.App;

/// Snart's first-run setup, as on the Mac (SnartSetup.swift): one glass card, six steps. Welcome,
/// hearing the call, the language pair, the plan (Free or Pro by signing in, or the AI and ElevenLabs keys), the virtual
/// microphone, done. Each step can be skipped; settings hold the same choices later.
sealed class SnartSetup : Window
{
    static readonly string[] Steps = ["Welcome", "Hearing", "Languages", "Plan", "Voice out", "Done"];
    static readonly SolidColorBrush Blue = new(Color.FromRgb(0x3B, 0x82, 0xF6));
    // Nearly opaque: WPF can't blur what is behind, as the Mac's glass does.
    static readonly SolidColorBrush Glass = new(Color.FromArgb(0xFC, 0xF7, 0xF9, 0xFC));
    static readonly SolidColorBrush Card = new(Color.FromArgb(0xE6, 0xFF, 0xFF, 0xFF));
    static readonly SolidColorBrush Ok = new(Color.FromRgb(0x1F, 0x9D, 0x55));
    static readonly SolidColorBrush Edge = new(Color.FromArgb(0xE6, 0xFF, 0xFF, 0xFF));

    /// What the plan step was answered with.
    public enum Plan { Free, Pro, Keys }

    readonly Controller app;
    readonly Action finished;
    readonly ContentControl page = new(), dots = new(), foot = new();
    readonly PasswordBox aiKey = new(), elevenKey = new();
    readonly TextBox elevenVoice = new();
    readonly SignInForm signIn;
    /// The plan step's answer, null until the user picks one.
    Plan? plan;
    /// The voice picked with own keys: a stock id, SettingsWindow.CloneChoice, or "" for none yet.
    string elevenPick;
    string? note;
    int step;

    public SnartSetup(Controller app, Action finished)
    {
        this.app = app;
        this.finished = finished;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ResizeMode = ResizeMode.NoResize;
        FontFamily = Palette.Font;
        Title = "Snart setup";
        Width = 460 + 2 * Ui.ShadowRoom;
        Height = 540 + 2 * Ui.ShadowRoom;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        Icon = AppIcon.Image;
        MouseLeftButtonDown += (_, e) => { if (e.ButtonState == MouseButtonState.Pressed && e.OriginalSource is not TextBox and not PasswordBox) try { DragMove(); } catch { } };
        var saved = app.Settings.ElevenVoice.Trim();
        elevenPick = ElevenLabsClient.IsStock(saved) ? saved : saved.Length > 0 ? SettingsWindow.CloneChoice : "";
        elevenVoice.Text = ElevenLabsClient.IsStock(saved) ? "" : saved;
        InputMethod.SetIsInputMethodEnabled(elevenVoice, false);
        // Someone who already brought keys starts on them; everyone else picks a plan first.
        plan = app.Ling.HasKey && !app.Account.SignedIn ? Plan.Keys : null;
        signIn = new SignInForm(app, () => { if (step == 3) Render(); });
        app.AccountChanged += OnAccount;
        Closed += (_, _) => app.AccountChanged -= OnAccount;

        var head = new DockPanel { Margin = new Thickness(0, 0, 0, 22) };
        var close = Ui.IconButton(Icons.Close, "Close (set up later in Settings)", Close, Palette.Secondary, 26, 12);
        DockPanel.SetDock(close, Dock.Right);
        head.Children.Add(close);
        DockPanel.SetDock(dots, Dock.Right);
        dots.Margin = new Thickness(0, 0, 8, 0);
        dots.VerticalAlignment = VerticalAlignment.Center;
        head.Children.Add(dots);
        head.Children.Add(Ui.Row(8, AppIcon.Small(18), Ui.Text("Snart", 13, Palette.Ink, FontWeights.SemiBold, wrap: false)));

        var root = new DockPanel { Margin = new Thickness(24) };
        DockPanel.SetDock(head, Dock.Top);
        DockPanel.SetDock(foot, Dock.Bottom);
        root.Children.Add(head);
        root.Children.Add(foot);
        root.Children.Add(page);
        Content = Ui.Floating(root, Glass, 30);
        Render();
    }

    public void Go(int to) { step = Math.Clamp(to, 0, Steps.Length - 1); note = null; Render(); }

    void OnAccount() { if (step == 3) Render(); }

    /// The debug pipe's `show "onboarding 4 keys|free|pro|plans"`: that view of the plan step.
    public void ShowPlan(Plan? p) { plan = p; note = null; Render(); }

    void Render()
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal };
        for (var i = 0; i < Steps.Length; i++)
            row.Children.Add(new Border { Width = i == step ? 14 : 5, Height = 5, CornerRadius = new CornerRadius(2.5), Margin = new Thickness(0, 0, 5, 0), Background = i == step ? Blue : new SolidColorBrush(Color.FromArgb(0x26, 0x15, 0x17, 0x1C)) });
        dots.Content = row;
        page.Content = step switch { 0 => Welcome(), 1 => Hearing(), 2 => Pair(), 3 => Keys(), 4 => VoiceOut(), _ => Done() };
        var bar = new DockPanel();
        if (step is > 0 and < 5)
        {
            var back = Ui.LinkText("Back", () => Go(step - 1));
            back.Foreground = Palette.Secondary; back.VerticalAlignment = VerticalAlignment.Center;
            DockPanel.SetDock(back, Dock.Left);
            bar.Children.Add(back);
        }
        var next = step < 5 ? Primary(step == 0 ? "Let's set it up" : "Continue", () => Go(step + 1)) : Primary("Let's go", Finish);
        next.HorizontalAlignment = HorizontalAlignment.Right;
        bar.Children.Add(next);
        foot.Content = bar;
    }

    void Finish()
    {
        app.Settings.Onboarded = true;
        app.Settings.Save();
        Close();
        finished();
    }

    // MARK: Steps

    UIElement Welcome() => Stack(18,
        Left(AppIcon.Small(56)),
        Stack(6, Big("Talk across languages,\nin your own voice.", 26), Ui.Text("Snart sits beside your call as a small bubble.", 13, Palette.Secondary)),
        Stack(10,
            Point(Icons.Subtitles, "They speak, you read it in your language."),
            Point(Icons.Wave, "You speak, they hear it in theirs, in your voice."),
            Point(Icons.Globe, "English, French, Italian, German, Tamil, Vietnamese and Hindi.")));

    UIElement Hearing()
    {
        var mic = Endpoints.Microphone();
        return Stack(16, Heading("Let Snart hear the call", "Sound from your PC becomes your subtitles. Only sound, never the screen."),
            CardOf(
                Row(Icons.Speaker, "Your PC's sound", "What the other side says. Windows needs no permission", Tick()),
                Line(),
                Row(Icons.Mic, "Microphone", mic is null ? "No microphone found: plug in a headset" : $"{mic.Name}, while you talk",
                    mic is null ? Ui.Text("Missing", 12, Palette.Danger, wrap: false) : Tick())));
    }

    UIElement Pair()
    {
        var s = app.Settings;
        var langs = Languages.Sources.Select(l => (l.Code, l.Name)).ToList();
        var how = Ui.Segmented([("hold", $"Hold {PushToTalk.Label}"), ("free", "Hands-free")], s.HandsFree ? "free" : "hold", v => { app.SetHandsFree(v == "free"); Render(); });
        return Stack(16, Heading("Your languages", "Change them any time from the bubble."),
            CardOf(
                Row(Icons.Subtitles, "I speak", "You read this, and talk in it", Ui.Choice(langs, s.Mine, v => { app.SetLanguages(v, s.Theirs); Render(); }, 140)),
                Line(),
                Row(Icons.Globe, "They speak", "They hear you in this", Ui.Choice(langs, s.Theirs, v => { app.SetLanguages(s.Mine, v); Render(); }, 140)),
                Line(),
                Row(Icons.Keyboard, "How you talk", s.HandsFree ? "Just talk; it speaks after a short pause" : $"Hold {PushToTalk.Label} while you speak", how)));
    }

    /// The plan step, as on the Mac: three cards first (Free, Pro, your own keys), each saying what
    /// it gives and costs, so the choice is made knowingly; then signing in, or the keys.
    UIElement Keys() => app.Account.SignedIn ? SignedIn() : plan switch { null => ChoosePlan(), Plan.Keys => OwnKeys(), _ => SignInStep() };

    UIElement ChoosePlan() => Stack(14, Heading("How do you want to use Snart?", "Pick one to start. You can change it any time in Settings."),
        Stack(8,
            PlanCard(Plan.Free, "Free", "€0", "30 minutes a month · 6 natural voices · sign in with your email"),
            PlanCard(Plan.Pro, "Pro", "€12 a month", "3 hours a month · your own cloned voice · 30 extra minutes €3"),
            PlanCard(Plan.Keys, "Your own keys", "No limit", "Bring an AI key and an ElevenLabs key · you pay them directly")));

    Button PlanCard(Plan p, string name, string price, string detail)
    {
        var title = Ui.Row(8, Ui.Text(name, 14, Palette.Ink, FontWeights.SemiBold, wrap: false), Ui.Text(price, 12, Blue, FontWeights.Medium, wrap: false));
        var chevron = Ui.Icon(Icons.Chevron, 13, Palette.Tertiary, stroke: 1.8);
        // The down chevron turned to point on: a card is a step forward, not a menu.
        chevron.LayoutTransform = new RotateTransform(-90);
        chevron.VerticalAlignment = VerticalAlignment.Center;
        chevron.Margin = new Thickness(8, 0, 0, 0);
        var dock = new DockPanel();
        DockPanel.SetDock(chevron, Dock.Right);
        dock.Children.Add(chevron);
        dock.Children.Add(Stack(4, title, Ui.Text(detail, 11.5, Palette.Secondary)));
        var b = new Button
        {
            Content = dock, Background = Card, BorderBrush = Edge, BorderThickness = new Thickness(0.8), Padding = new Thickness(14, 12, 14, 12),
            Cursor = Cursors.Hand, HorizontalContentAlignment = HorizontalAlignment.Stretch, Template = CardTemplate(),
        };
        b.Click += (_, _) => { plan = p; note = null; Render(); };
        System.Windows.Automation.AutomationProperties.SetName(b, $"{name}, {price}");
        return b;
    }

    /// The card's look, with the content stretched (Ui.Template centres it) and a whiter hover.
    static ControlTemplate CardTemplate()
    {
        var border = new FrameworkElementFactory(typeof(Border), "bg");
        border.SetValue(Border.CornerRadiusProperty, new CornerRadius(16));
        foreach (var (dp, name) in new (DependencyProperty, string)[] { (Border.BackgroundProperty, "Background"), (Border.BorderBrushProperty, "BorderBrush"), (Border.BorderThicknessProperty, "BorderThickness"), (Border.PaddingProperty, "Padding") })
            border.SetBinding(dp, new System.Windows.Data.Binding(name) { RelativeSource = System.Windows.Data.RelativeSource.TemplatedParent });
        border.AppendChild(new FrameworkElementFactory(typeof(ContentPresenter)));
        var t = new ControlTemplate(typeof(Button)) { VisualTree = border };
        var hover = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
        hover.Setters.Add(new Setter(Border.BackgroundProperty, Brushes.White, "bg"));
        t.Triggers.Add(hover);
        return t;
    }

    /// Free or Pro picked: the email, Email me a code, then the 6-digit code. Pro's checkout comes once signed in.
    UIElement SignInStep()
    {
        var f = signIn;
        var pro = plan == Plan.Pro;
        var go = Secondary(f.Action, () => _ = f.Go());
        go.IsEnabled = !f.Busy;
        var body = Stack(10,
            Ui.Text(f.CodeSent ? "Enter the code" : "Your email", 13, Palette.Ink, FontWeights.SemiBold, wrap: false),
            Ui.Text(f.CodeSent ? "6 digits, from the email we sent." : "We email you a 6-digit code. No password.", 11.5, Palette.Secondary),
            Ui.Row(8, f.CodeSent ? Field(f.Code, "Code from your email", 250) : Field(f.Email, "you@example.com", 250), go));
        body.Margin = new Thickness(14);
        var stack = Stack(14, pro ? Heading("Sign in, then go Pro", "First your email, then Stripe's secure checkout for €12 a month.")
                                  : Heading("Sign in for Free", "30 minutes a month, no card and no keys."), CardOf(body));
        if (f.Note is not null) stack.Children.Add(Ui.Text(f.Note, 12, Palette.Secondary));
        stack.Children.Add(Ui.Agreement(11.5));
        var links = new StackPanel { Orientation = Orientation.Horizontal };
        if (f.CodeSent) links.Children.Add(SmallLink("Use another email", f.Back, new Thickness(0, 0, 16, 0)));
        links.Children.Add(SmallLink("‹ Other plans", () => ShowPlan(null), default));
        stack.Children.Add(links);
        return stack;
    }

    /// Signed in: who, the minutes, the voice they hear, and Pro one click away on Free.
    UIElement SignedIn()
    {
        var info = app.Account.Info;
        var clone = info is { Pro: true, CloneVoiceId: { Length: > 0 } };
        var saved = app.Settings.ElevenVoice.Trim();
        var picked = ElevenLabsClient.IsStock(saved) ? saved : clone && saved == info!.CloneVoiceId ? SettingsWindow.CloneChoice : ElevenLabsClient.Stock[0].Id;
        var voices = SettingsWindow.VoicePicker(picked, v => { app.SaveElevenLabs("", v == SettingsWindow.CloneChoice ? info!.CloneVoiceId! : v); Render(); }, 170, clone);
        var rows = new List<UIElement>
        {
            Row(Icons.Lock, info?.Email ?? "Signed in", info is null ? app.Account.Reading : SnartAccount.PlanLine(info),
                info is null && app.Account.ReadFailed ? SmallLink("Try again", app.RetryAccount, default) : Tick()),
            Line(),
            Row(Icons.Wave, "Your voice", "They hear you in it, in every language", voices),
        };
        if (info is { Pro: false })
        {
            // Whoever picked Pro gets the loud button; Free sees it quietly.
            var go = plan == Plan.Pro ? Primary("Go Pro", () => _ = app.Buy("pro")) : Secondary("Go Pro", () => _ = app.Buy("pro"));
            if (plan == Plan.Pro) { go.MinWidth = 0; go.Height = 30; }
            rows.Add(Line());
            rows.Add(Row(Icons.Mic, "Pro · €12 a month", "3 hours a month and your own cloned voice", go));
        }
        var stack = Stack(16, Heading("You're signed in", "Change your plan any time in Settings."), CardOf([.. rows]));
        if (app.CheckoutNote is { } why)
            stack.Children.Add(Ui.Text(why, 11, why == SnartAccount.Opening ? Palette.Secondary : Palette.WarnIcon));
        else if (info is { Pro: false } && plan == Plan.Pro)
            stack.Children.Add(Ui.Text("Opens the payment page in your browser. Pro starts as soon as it's paid.", 11, Palette.Tertiary));
        stack.Children.Add(SmallLink("Sign out", () => app.AskSignOut(this), default));
        return stack;
    }

    /// Bring your own keys, as before: the AI service's and ElevenLabs', with one of six voices
    /// or the user's own clone (its Voice ID field only then).
    UIElement OwnKeys()
    {
        var s = app.Settings;
        var providers = AIProvider.All.Where(p => p.Id != "custom").Select(p => (p.Id, p.Name));
        var choose = Ui.Segmented(providers, s.AiProvider, v => { app.SetAIProvider(v); Render(); });
        var hint = s.AiProvider switch { "anthropic" => "sk-ant-…", "openrouter" => "sk-or-…", _ => "sk-…" };
        var aiSaved = app.Ling.HasKey;
        var elevenSaved = app.Eleven.CanSpeak;
        var ai = Stack(10,
            Ui.Spread(Ui.Text("Translation and notes", 13, Palette.Ink, FontWeights.SemiBold, wrap: false), aiSaved ? Tick() : new Border()),
            choose,
            Ui.Row(8, Field(aiKey, aiSaved ? "Saved · paste to replace" : hint, 250), Secondary("Save", SaveAi)));
        var clone = elevenPick == SettingsWindow.CloneChoice;
        var picker = SettingsWindow.VoicePicker(elevenPick, v => { elevenPick = v; Render(); }, 170, clone: true);
        var voice = Stack(10,
            Ui.Spread(Ui.Text("Your voice · ElevenLabs", 13, Palette.Ink, FontWeights.SemiBold, wrap: false), elevenSaved ? Tick() : new Border()),
            Ui.Row(8, Field(elevenKey, app.Eleven.CanHear ? "Saved · paste to replace" : "ElevenLabs API key", 250), Secondary("Save", SaveEleven)),
            clone ? Ui.Row(8, picker, Field(elevenVoice, "Voice ID of your clone", 206)) : picker);
        ai.Margin = voice.Margin = new Thickness(14);
        var stack = Stack(14, Heading("Your keys", "Stored only on this PC. You can add them later in Settings."), CardOf(ai, Line(), voice));
        if (note is not null) stack.Children.Add(Ui.Text(note, 12, Palette.Secondary));
        stack.Children.Add(SmallLink("‹ Other plans", () => ShowPlan(null), default));
        return stack;
    }

    static TextBlock SmallLink(string label, Action click, Thickness margin)
    {
        var l = Ui.LinkText(label, click, 12);
        l.Foreground = Palette.Secondary;
        l.Margin = margin;
        return l;
    }

    void SaveAi()
    {
        var k = aiKey.Password.Trim();
        if (k.Length == 0) return;
        aiKey.Clear();
        if (AICheck.Owner(k) is { } whose && !whose.Management && whose.Service != app.Settings.AiProvider && AIProvider.All.Any(p => p.Id == whose.Service))
            note = $"That's a {AIProvider.Named(whose.Service).Name} key: switched to {AIProvider.Named(whose.Service).Name}.";
        app.SwitchService(AICheck.Owner(k) is { Management: false } w && AIProvider.All.Any(p => p.Id == w.Service) ? w.Service : app.Settings.AiProvider, k);
        _ = app.Ling.Check();
        Render();
    }

    void SaveEleven()
    {
        var voice = elevenPick == SettingsWindow.CloneChoice ? elevenVoice.Text.Trim() : elevenPick;
        if (voice.Length == 0 || (!app.Eleven.CanHear && elevenKey.Password.Trim().Length == 0))
        {
            note = !app.Eleven.CanHear && elevenKey.Password.Trim().Length == 0 ? "Paste your ElevenLabs key first." : "Pick a voice first.";
            Render();
            return;
        }
        app.SaveElevenLabs(elevenKey.Password, voice);
        elevenKey.Clear();
        note = null;
        Render();
    }

    UIElement VoiceOut()
    {
        if (!app.Settings.Speak) { app.Settings.Speak = true; app.Settings.Save(); app.SettingsChanged(); }
        var cable = Endpoints.Cable() is not null;
        var theirs = Ui.TargetName(app.Settings.Theirs);
        return Stack(16, Heading("Let them hear you", "Pick Snart's voice (CABLE Output) as your mic in Zoom, Meet or WhatsApp Web."),
            CardOf(
                cable ? Row(Icons.Check, "VB-Cable is ready", "In Zoom, Meet or Teams, choose CABLE Output as the microphone", Tick())
                      : Row(Icons.Mic, "Install VB-Cable", note ?? "Free, from VB-Audio. Windows asks you to confirm", Secondary("Install", () => _ = InstallCable())),
                Line(),
                Row(Icons.Play, "Hear your voice", $"A sample line in {theirs}, in your voice, on your speakers", Secondary("Play", () => _ = app.Preview(app.Settings.Theirs)))));
    }

    async Task InstallCable()
    {
        note = "Downloading…";
        Render();
        var result = await CableInstaller.Install(p => Dispatcher.BeginInvoke(() => { note = p; Render(); }));
        note = result == CableInstaller.Result.Installed ? null : "Didn't install. Try again, or install it from Settings › Interpreting";
        Render();
    }

    UIElement Done()
    {
        var check = Ui.Icon(Icons.Check, 40, Blue, stroke: 2.4);
        check.HorizontalAlignment = HorizontalAlignment.Left;
        return Stack(16, check, Big("You're ready.", 26),
            Stack(10,
                Point(Icons.Play, app.Account.SignedIn ? "Press Start in the bubble. Your minutes count only until End call." : "Press Start in the bubble."),
                Point(Icons.Mic, "Join your call."),
                Point(Icons.Keyboard, app.Settings.HandsFree ? "Talk. They hear you in their language." : $"Hold {PushToTalk.Label} and talk. They hear you in their language.")));
    }

    // MARK: Pieces

    static StackPanel Stack(double gap, params UIElement[] children)
    {
        var s = new StackPanel();
        for (var i = 0; i < children.Length; i++)
        {
            if (i > 0 && children[i] is FrameworkElement f && f.Margin == default) f.Margin = new Thickness(0, gap, 0, 0);
            s.Children.Add(children[i]);
        }
        return s;
    }

    static FrameworkElement Left(FrameworkElement e) { e.HorizontalAlignment = HorizontalAlignment.Left; return e; }

    static TextBlock Big(string text, double size) => Ui.Text(text, size, Palette.Ink, FontWeights.SemiBold);

    static UIElement Heading(string title, string detail) => Stack(6, Big(title, 22), Ui.Text(detail, 12.5, Palette.Secondary));

    static UIElement Point(string icon, string text) => Ui.Row(10, Ui.Icon(icon, 14, Blue), Ui.Text(text, 13, Palette.Ink));

    static Border CardOf(params UIElement[] rows)
    {
        var s = new StackPanel();
        foreach (var r in rows) s.Children.Add(r);
        return new Border { Background = Card, CornerRadius = new CornerRadius(18), BorderBrush = new SolidColorBrush(Color.FromArgb(0xE6, 0xFF, 0xFF, 0xFF)), BorderThickness = new Thickness(0.8), Child = s };
    }

    static UIElement Line() => new Border { Height = 1, Background = new SolidColorBrush(Color.FromArgb(0x14, 0x15, 0x17, 0x1C)), Margin = new Thickness(14, 0, 14, 0) };

    static UIElement Row(string icon, string title, string detail, UIElement trailing)
    {
        var text = Stack(2, Ui.Text(title, 13, Palette.Ink, FontWeights.SemiBold), Ui.Text(detail, 11, Palette.Secondary));
        var row = new DockPanel { Margin = new Thickness(14, 11, 14, 11) };
        var i = Ui.Icon(icon, 15, Blue);
        i.Margin = new Thickness(0, 2, 12, 0); i.VerticalAlignment = VerticalAlignment.Top;
        DockPanel.SetDock(i, Dock.Left);
        row.Children.Add(i);
        if (trailing is FrameworkElement t) { t.VerticalAlignment = VerticalAlignment.Center; t.Margin = new Thickness(10, 0, 0, 0); }
        DockPanel.SetDock(trailing, Dock.Right);
        row.Children.Add(trailing);
        row.Children.Add(text);
        return row;
    }

    static FrameworkElement Tick() => Ui.Icon(Icons.Check, 16, Ok, stroke: 2.2);

    static Button Primary(string label, Action click)
    {
        var b = Ui.Button(label, click, Ui.Kind.Primary, height: 36);
        b.MinWidth = 120;
        return b;
    }

    static Button Secondary(string label, Action click) => Ui.Button(label, click, Ui.Kind.Standard, height: 30);

    static FrameworkElement Field(Control box, string hint, double width)
    {
        // The same box comes back on every render: out of its old frame first.
        if (box.Parent is Decorator old) old.Child = null;
        var f = Ui.Field(box);
        f.Width = width; f.Height = 34;
        var placeholder = Ui.Text(hint, 12, Palette.Tertiary, wrap: false);
        placeholder.IsHitTestVisible = false;
        placeholder.Margin = new Thickness(12, 0, 0, 0);
        placeholder.VerticalAlignment = VerticalAlignment.Center;
        void Show() => placeholder.Visibility = box switch
        {
            PasswordBox p => p.Password.Length == 0 ? Visibility.Visible : Visibility.Collapsed,
            TextBox t => t.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed,
            _ => Visibility.Collapsed,
        };
        if (box is PasswordBox pb) pb.PasswordChanged += (_, _) => Show();
        if (box is TextBox tb) tb.TextChanged += (_, _) => Show();
        Show();
        System.Windows.Automation.AutomationProperties.SetName(box, hint);
        return new Grid { HorizontalAlignment = HorizontalAlignment.Left, Children = { f, placeholder } };
    }
}
