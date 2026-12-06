// Based on Cicada (https://github.com/wquguru/cicada), Apache License 2.0.
// Modified by CognivexAI, 2026.
using System.Text;
using System.Globalization;

namespace Cicada;

/// Where the app keeps its files: %APPDATA%\Cicada (release) or "Cicada Dev" (dev builds, so a
/// dev build never touches real records). Tests and the CLI point it elsewhere with CICADA_HOME.
public static class Paths
{
    public static bool Dev { get; set; } = Environment.GetEnvironmentVariable("CICADA_DEV") == "1";

    public static string Root
    {
        get
        {
            var home = Environment.GetEnvironmentVariable("CICADA_HOME");
            if (!string.IsNullOrEmpty(home)) return home;
            var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            return Path.Combine(appData, Dev ? "Snart Dev" : "Snart");
        }
    }

    public static string Sessions => Path.Combine(Root, "Sessions");
    public static string Settings => Path.Combine(Root, "settings.json");
    /// One key file per AI service, named as on the Mac.
    public static string KeyFile(string service = "ling") => Path.Combine(Root, service == "ling" ? "ling-api-key" : "ai-key-" + service);
    public static string Log => Path.Combine(Path.GetTempPath(), Dev ? "cicada-dev-debug.log" : "cicada-debug.log");
}

/// The debug log (`%TEMP%\cicada-dev-debug.log`): timings and states, never meeting text or the key.
public static class Log
{
    static readonly object Gate = new();
    public static bool Echo { get; set; }

    public static void Debug(string message)
    {
        var line = $"{DateTime.Now:HH:mm:ss.fff} {message}";
        lock (Gate)
        {
            try { File.AppendAllText(Paths.Log, line + Environment.NewLine); } catch { }
            if (Echo) Console.Error.WriteLine(line);
        }
    }
}

public sealed record Lang(string Name, string Code);

/// The languages the Mac app offers (Languages.swift), as translation codes.
public static class Languages
{
    /// Snart's seven, any two of them: what they speak and what you read and speak.
    public static readonly Lang[] Sources =
    [
        new("English", "en"), new("French", "fr"), new("Italian", "it"), new("German", "de"), new("Tamil", "ta"), new("Vietnamese", "vi"), new("Hindi", "hi"),
    ];

    public static readonly Lang[] Targets = Sources;

    /// Tamil, Vietnamese and Hindi, which only ElevenLabs Scribe hears well (the Mac's `Lang.cloud`).
    public static bool HeardByElevenLabs(string code) => Base(code) is "ta" or "vi" or "hi";

    /// With your own keys, the pair's line when one side is Tamil, Vietnamese or Hindi (the Mac's
    /// tamilNote): heard by ElevenLabs once its key is saved, else it needs that key. Null otherwise.
    public static string? ElevenLabsNote(string mine, string theirs, bool elevenKey)
    {
        var lang = new[] { mine, theirs }.Select(c => Sources.FirstOrDefault(l => l.Code == c && HeardByElevenLabs(c))).FirstOrDefault(l => l is not null);
        if (lang is null) return null;
        var name = lang.Name;
        return elevenKey ? $"{name} is heard by ElevenLabs" : $"{name} needs your ElevenLabs key below";
    }

    /// "fr-FR", "ta_IN" → "fr", "ta".
    public static string Base(string code) => code.Split('-', '_')[0].ToLowerInvariant();

    /// "Simplified Chinese", "Japanese": the names prompts use.
    public static string EnglishName(string code) => code switch
    {
        "zh-CN" => "Simplified Chinese",
        "zh-TW" => "Traditional Chinese",
        _ => TryCulture(code)?.EnglishName ?? code,
    };

    static CultureInfo? TryCulture(string code)
    {
        try { return CultureInfo.GetCultureInfo(code); } catch { return null; }
    }

    /// A system UI language ("zh-Hans-CN", "zh-TW", "en-US") as a translation code.
    public static string FromSystem(string name)
    {
        var parts = name.Split('-');
        if (parts[0] != "zh") return parts[0];
        return parts.Contains("Hant") || parts.Contains("TW") || parts.Contains("HK") || parts.Contains("MO") ? "zh-TW" : "zh-CN";
    }

    /// Normalizes what Ming says the language is ("zh", "zh-Hans", "cmn") to a source code.
    public static string Normalize(string? reported, string fallback)
    {
        if (string.IsNullOrWhiteSpace(reported)) return fallback;
        var r = reported.Trim().Trim('.', '`', '"');
        var head = r.Split('-', '_')[0].ToLowerInvariant();
        if (head is "zh" or "cmn" or "yue")
            return r.Contains("TW", StringComparison.OrdinalIgnoreCase) || r.Contains("Hant", StringComparison.OrdinalIgnoreCase) ? "zh-TW" : "zh-CN";
        return head.Length is 2 or 3 ? head : fallback;
    }

    static bool IsCjk(Rune r) => r.Value is >= 0x3040 and <= 0x9FFF or >= 0xAC00 and <= 0xD7AF;

    /// Whether text is in the target's script: Chinese, Japanese and Korean targets need some CJK,
    /// others must not be mostly CJK (TranslationService.cleanTranslation's check).
    public static bool InScript(string text, string target)
    {
        int letters = 0, cjk = 0;
        foreach (var r in text.EnumerateRunes())
        {
            if (!Rune.IsLetter(r)) continue;
            letters++;
            if (IsCjk(r)) cjk++;
        }
        if (letters == 0) return true;
        bool wantsCjk = target.StartsWith("zh") || target.StartsWith("ja") || target.StartsWith("ko");
        return wantsCjk ? cjk > 0 : cjk * 2 <= letters;
    }

    /// Notes' check: CJK languages need a fair share (names and numbers stay Latin).
    public static bool WrittenIn(string text, string englishLanguage)
    {
        int letters = 0, cjk = 0;
        foreach (var r in text.EnumerateRunes())
        {
            if (!Rune.IsLetter(r)) continue;
            letters++;
            if (IsCjk(r)) cjk++;
        }
        if (letters == 0) return true;
        bool wantsCjk = englishLanguage.Contains("Chinese") || englishLanguage.Contains("Japanese") || englishLanguage.Contains("Korean");
        return wantsCjk ? cjk * 5 >= letters : cjk * 2 < letters;
    }

    public static string Clock(double t)
    {
        int s = (int)Math.Max(0, t);
        return s >= 3600 ? $"{s / 3600}:{s / 60 % 60:00}:{s % 60:00}" : $"{s / 60:00}:{s % 60:00}";
    }
}
