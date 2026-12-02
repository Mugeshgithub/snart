// Copyright 2026 CognivexAI. Apache License 2.0.
namespace Cicada;

/// "Read aloud" (the Mac's ReadAloud.swift): what the other side said, spoken to you in your
/// language with Windows' own voice, so you can answer as soon as they stop instead of reading the
/// subtitle first. `say` plays one line on the speakers (never the virtual mic) and returns when it
/// is done or cancelled. The hands-free mic stays deaf meanwhile (`Deaf`), or your own speakers
/// would be heard and sent back to them.
public sealed class ReadAloud(Func<string, string, CancellationToken, Task> say)
{
    /// Lines waiting their turn, the one being read included. A backlog means the reading has fallen
    /// behind the call: an old line read late is worse than one skipped (the subtitle has it).
    public const int MaxWaiting = 2;
    /// How long the mic stays deaf after the last line: the speakers' tail and the room's echo.
    public static readonly TimeSpan Tail = TimeSpan.FromSeconds(0.4);

    readonly object gate = new();
    readonly Queue<(string Text, string Locale)> waiting = new();
    CancellationTokenSource current = new();
    bool running, inLine;
    DateTime quietAt = DateTime.MinValue;

    /// The clock `Deaf` reads; tests move it.
    public Func<DateTime> Now { get; set; } = () => DateTime.UtcNow;
    /// The reading in progress (tests wait on it).
    public Task Running { get; private set; } = Task.CompletedTask;

    /// True while a line is read and for `Tail` after: what the mic hears then is Snart, not you.
    public bool Deaf { get { lock (gate) return running || Now() < quietAt + Tail; } }

    /// The voice's locale for a language: Snart's own one for it first (en-US, fr-FR, not whichever
    /// accent sorts first). Any other voice of the language still reads when that one is missing.
    public static string Locale(string language) => Languages.Base(language) switch
    {
        "en" => "en-US", "fr" => "fr-FR", "it" => "it-IT", "de" => "de-DE", "ta" => "ta-IN", "vi" => "vi-VN",
        var other => other,
    };

    /// Reads `text` in `language` ("en", "fr"…), after whatever is being read.
    public void Read(string text, string language)
    {
        var t = text.Trim();
        if (t.Length == 0) return;
        lock (gate)
        {
            if (waiting.Count + (inLine ? 1 : 0) >= MaxWaiting) Drop();
            waiting.Enqueue((t, Locale(language)));
            if (running) return;
            running = true;
            Running = Task.Run(Pump);
        }
    }

    /// Listening stopped or the toggle went off: the line being read stops at once.
    public void Stop() { lock (gate) Drop(); }

    void Drop()
    {
        waiting.Clear();
        current.Cancel();
        current = new CancellationTokenSource();
    }

    async Task Pump()
    {
        while (true)
        {
            (string Text, string Locale) line;
            CancellationToken token;
            lock (gate)
            {
                if (waiting.Count == 0) { running = false; inLine = false; quietAt = Now(); return; }
                line = waiting.Dequeue();
                inLine = true;
                token = current.Token;
            }
            try { await say(line.Text, line.Locale, token); }
            catch (Exception e) { Log.Debug($"read aloud: failed {e.GetType().Name}"); }
        }
    }
}
