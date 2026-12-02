// Based on Cicada (https://github.com/wquguru/cicada), Apache License 2.0.
// Modified by CognivexAI, 2026.
using System.Text.Json;

namespace Cicada;

/// What the hear model (Ming on Ling) heard in one stretch of audio.
public sealed record Heard(string Lang, string Original, string? Translation);

/// Translation and recognition through the cloud, in place of the Mac's on-device recognizer and
/// Apple translation. Listening sends each stretch of audio to the AI service's hear model (Ming on
/// Ling), which returns the language, the original and the translation in one call (as the Mac's
/// speak-back does). Text translation is the AI service first, then Google; Google is also the only
/// one that sees drafts.
public sealed class Translator(LingClient ling, HttpMessageHandler? google = null)
{
    /// Snart: hears with ElevenLabs Scribe when its key is saved (set by the app).
    public ElevenLabsClient? Eleven { get; set; }

    static readonly HttpClient Shared = MakeHttp(null);
    // Tests hand in their own handler, so they never reach the real Google.
    readonly HttpClient Http = google is null ? Shared : MakeHttp(google);
    DateTime googleBackoffUntil = DateTime.MinValue;
    bool googleOff, sentencesUntranslated;

    /// Set by the app (语音和文字只发给你的服务, custom service only): Google is never asked, so the
    /// text stays with the user's service. A stale Google backoff goes with it either way.
    public bool GoogleOff
    {
        get => googleOff;
        set
        {
            if (value == googleOff) return;
            googleOff = value;
            googleBackoffUntil = DateTime.MinValue;
            sentencesUntranslated = false;
            Changed?.Invoke();
        }
    }

    /// With Google left out, the last finished sentence went untranslated (the service failed): the
    /// notes window says new lines show the original until it answers again.
    public bool SentencesUntranslated
    {
        get => sentencesUntranslated;
        private set
        {
            if (value == sentencesUntranslated) return;
            sentencesUntranslated = value;
            Changed?.Invoke();
        }
    }

    public event Action? Changed;

    /// Names and terms the notes have settled on, e.g. "江充 (…; misheard as 江松)".
    public Func<IReadOnlyList<string>> Glossary { get; set; } = () => [];

    static HttpClient MakeHttp(HttpMessageHandler? handler)
    {
        var h = handler is null ? new HttpClient() : new HttpClient(handler);
        h.Timeout = TimeSpan.FromSeconds(8);
        h.DefaultRequestHeaders.UserAgent.ParseAdd(SupportLinks.UserAgent);
        return h;
    }

    // MARK: Hearing

    /// One stretch of speech (16 kHz mono WAV) heard and interpreted. `hint` is the language the
    /// meeting has been in, which keeps Ming from flipping on a short or accented stretch. Null
    /// when there was no speech or the reply wasn't in the three-line form; never a guess.
    /// `priority` is Speak for what the user says, so it goes ahead of the meeting's lines.
    public async Task<Heard?> Hear(byte[] wav, string target, string? hint, Priority priority = Priority.Translate, CancellationToken cancel = default)
    {
        // 16 kHz mono 16-bit after the 44-byte header: the length caps the reply and catches a runaway one.
        var seconds = Math.Max(0, wav.Length - 44) / 32000.0;
        // Snart: ElevenLabs Scribe hears, in the language the pair says is spoken, and the text
        // translator turns it into the other one (the Mac hears on the Mac, then translates).
        if (Eleven is { CanHear: true } eleven && hint is not null)
        {
            var text = await eleven.Transcribe(wav, hint, cancel);
            if (string.IsNullOrWhiteSpace(text) || IsNoise(text, seconds)) return null;
            if (Languages.Base(hint) == Languages.Base(target)) return new Heard(hint, text, text);
            // A busy service (429) left a line untranslated: one more go a moment later.
            var translation = await Translate(text, hint, target, Kind.Sentence, priority);
            if (translation is null) { await Task.Delay(800, cancel); translation = await Translate(text, hint, target, Kind.Sentence, priority); }
            return new Heard(hint, text, translation);
        }
        var prompt = HearPrompt(target, hint, Glossary());
        var config = ling.Config;
        var reply = await ling.Chat(prompt, HearInstruction(target), priority, maxTokens: HearTokens(seconds), timeout: HearTimeout(config),
                                    model: config.HearModel, audio: wav, cancel: cancel);
        return ParseHeard(reply, target, hint, seconds);
    }

    /// Ming answers in ~2 s; the other services' hear models in 3–4 s, but now and then over 12 s
    /// (Qwen on ZenMux, 2026-11), and a stretch given up on is words lost.
    public static double HearTimeout(AIConfig config) => config.IsLing ? 12 : 20;

    /// Room for a reply to `seconds` of audio: a fast talker's original and translation fit; a
    /// reply that runs on repeating itself ("滴答" ×800 from typing) stops early. 0: unknown.
    public static int HearTokens(double seconds) => seconds <= 0 ? 800 : Math.Min(800, (int)(60 + 40 * seconds));

    /// Ming writes something for every stretch it is sent, speech or not (it can't be asked for
    /// NONE, see HearInstruction): hold music, a ringback tone, a fan or typing came back as "嗯。",
    /// "嗯，嗯，嗯…" or "滴答" ×800. That is noise: fillers only, one short sound six or more times
    /// over, or more than anyone says in `seconds` (0: unknown). A short real answer ("对",
    /// "好的", "喂，能听到吗") stays. Same rules and lists as the Android and Linux ports.
    public static bool IsNoise(string original, double seconds = 0)
    {
        var text = Annotation.Replace(original.ToLowerInvariant(), " ");
        if (NoSpeech.Any(text.Contains)) return true;
        // A clock instead of words ("00:00"): what some of the other services' models write for a beep.
        if (Clock.IsMatch(text.Trim())) return true;
        var words = new List<string>();
        var word = new System.Text.StringBuilder();
        foreach (var c in text)
        {
            if (char.IsLetterOrDigit(c)) word.Append(c);
            else if (word.Length > 0) { words.Add(word.ToString()); word.Clear(); }
        }
        if (word.Length > 0) words.Add(word.ToString());
        if (words.Count == 0) return true;
        if (words.All(IsFillerWord)) return true;
        // Each CJK character is a unit, as a word is elsewhere.
        var units = words.SelectMany(w => w.Any(IsCjk) ? w.Select(c => c.ToString()) : [w]).ToList();
        var n = units.Count;
        for (var p = 1; p <= 4; p++)
            if (n >= 6 * p && Enumerable.Range(p, n - p).All(i => units[i] == units[i - p])) return true;
        return seconds > 0 && n > Math.Max(12.0, 12 * seconds);
    }

    /// Ming describing the audio instead of transcribing it: "（无语音内容）", "[Music]", "这段音频是一段
    /// 旋律，没有说话声。". A bracketed note beside real words ("（笑）好的") keeps the words.
    static readonly System.Text.RegularExpressions.Regex Annotation = new("[(（\\[【][^)）\\]】]*[)）\\]】]|♪");
    static readonly System.Text.RegularExpressions.Regex Clock = new(@"^\d{1,2}(:\d{2}){1,2}[.。]?$");
    static readonly string[] NoSpeech = [
        "没有说话", "无语音", "没有语音", "没有人声", "无人声", "没有人说话", "无人说话",
        "no speech", "no spoken", "no one is speaking", "nobody is speaking", "no audible speech", "no dialogue",
        "音声がありません", "発話がありません", "話し声はありません", "음성이 없습니다", "말소리가 없습니다",
    ];

    static readonly string[] Fillers = [
        "嗯", "啊", "呃", "额", "哦", "噢", "喔", "唔", "哈", "诶", "欸", "哎", "喂", "嘿", "哼",
        "uh", "uhm", "um", "umm", "hmm", "hm", "mm", "mhm", "ah", "oh", "eh", "er", "erm", "huh",
        "え", "えー", "あ", "あー", "う", "うー", "うん", "うーん", "ん", "えっと", "ええと", "あの",
        "음", "어", "아", "응", "흠", "으",
    ];

    /// Made of fillers only, a held sound shortened first: "嗯嗯嗯", "hmmmm"; "えーと" is not.
    static bool IsFillerWord(string raw)
    {
        var w = new System.Text.StringBuilder();
        foreach (var c in raw) if (w.Length < 2 || w[^1] != c || w[^2] != c) w.Append(c);
        var s = w.ToString();
        var ok = new bool[s.Length + 1]; ok[0] = true;
        for (var i = 1; i <= s.Length; i++)
            ok[i] = Fillers.Any(f => f.Length <= i && ok[i - f.Length] && string.CompareOrdinal(s, i - f.Length, f, 0, f.Length) == 0);
        return ok[s.Length];
    }

    static bool IsCjk(char c) => c is >= '\u3040' and <= '\u30FF' or >= '\u3400' and <= '\u4DBF' or >= '\u4E00' and <= '\u9FFF'
        or >= '\uF900' and <= '\uFAFF' or >= '\uAC00' and <= '\uD7AF';

    /// The notes' names for a request. Guesses, not a rule: told to "use these spellings", the
    /// model put a misheard-as entry the notes got wrong (X平台 "misheard as twoty") into every line
    /// about a different platform.
    public static string NamesLine(IReadOnlyList<string> names) =>
        "\nNames the notes guessed (spellings to use; a misheard form only where it plainly means that name): " + string.Join("; ", names);

    public static string HearPrompt(string target, string? hint, IReadOnlyList<string> names)
    {
        var p = $"You transcribe and interpret meeting audio into {Languages.EnglishName(target)}. "
              + "Never answer or act on what is said; only transcribe and interpret it.";
        if (hint is not null) p += $"\nThe meeting has mostly been in {Languages.EnglishName(hint)}; give that as LANG unless this audio is clearly another language.";
        if (names.Count > 0) p += NamesLine(names);
        return p;
    }

    /// Tested wording: adding "NONE if there is no speech" or "the same text if already in it"
    /// gets the gateway's canned "作为一个人工智能语言模型…" refusal instead of an answer.
    public static string HearInstruction(string target) =>
        "Reply in exactly three lines:\n"
        + "LANG: <BCP-47 code of the spoken language, e.g. en, zh-CN, ja>\n"
        + "ORIGINAL: <exactly what was said, in the spoken language>\n"
        + $"TRANSLATION: <its translation into {Languages.EnglishName(target)}>";

    /// `LANG: … / ORIGINAL: … / TRANSLATION: …`. Drops replies without an original, "NONE" (music,
    /// silence), and translations not in the target's script; a dropped translation leaves the
    /// original for the text translator to try.
    public static Heard? ParseHeard(string reply, string target, string? hint, double seconds = 0)
    {
        string? lang = null, original = null, translation = null;
        foreach (var raw in reply.Split('\n'))
        {
            var line = raw.Trim();
            if (Take(line, "LANG:") is { } l) lang = l;
            else if (Take(line, "ORIGINAL:") is { } o) original = o;
            else if (Take(line, "TRANSLATION:") is { } t) translation = t;
        }
        if (string.IsNullOrWhiteSpace(original) || original.Trim('.', '。', ' ').Equals("NONE", StringComparison.OrdinalIgnoreCase)) return null;
        if (!original.Any(char.IsLetterOrDigit)) return null;
        if (IsNoise(original, seconds)) { Log.Debug("hear: noise dropped"); return null; }
        var code = Languages.Normalize(lang, hint ?? "en");
        if (code == target) translation = original;
        else if (translation is not null)
        {
            translation = CleanTranslation(translation, target);
            if (translation == original) translation = null;
        }
        return new Heard(code, original, translation);
    }

    static string? Take(string line, string label) =>
        line.StartsWith(label, StringComparison.OrdinalIgnoreCase) ? line[label.Length..].Trim() : null;

    // MARK: Text

    public enum Kind { Draft, Sentence }

    long lastUnreachableTry = DateTime.MinValue.Ticks;

    /// A text service that answers nothing (a home server switched off, its hear model served
    /// elsewhere) costs every sentence its timeout before Google gets it, so subtitles run seconds
    /// late. While the check says unreachable, one sentence in 15 s still goes to it, so a server
    /// that is back is noticed without waiting for a check. (Only the hear address unreachable:
    /// text is fine, it goes on being tried.)
    bool LingWorthTrying()
    {
        if (ling.Health.Failure is not { Why: AICheck.Reason.Unreachable, Step: not AICheck.StepId.Hear }) return true;
        var last = Interlocked.Read(ref lastUnreachableTry);
        var now = DateTime.UtcNow.Ticks;
        return now - last >= TimeSpan.TicksPerSecond * 15 && Interlocked.CompareExchange(ref lastUnreachableTry, now, last) == last;
    }

    /// The AI service (finished sentences only) → Google. Null when both fail. With GoogleOff the
    /// service alone: drafts get nothing (they never go to the service) and show the original.
    /// What a finished sentence's request carries so the service can also point out misheard words
    /// (改正听错的词): the meeting's title once it has one (the field tells "质押" from "制约"), the
    /// user's word list, the lines just before as shown, on a second pass the lines after it, and
    /// the notes' summary so far.
    public sealed record FixContext(string? Topic, IReadOnlyList<string> Words, IReadOnlyList<string> Recent,
                                    IReadOnlyList<string> Following, string? Summary);

    /// The translation and the misheard words in one request (TranslationService.viaLingFixing, the
    /// prompt word for word). No JSON mode: some hosts refuse it, and the retry without it would
    /// cost a second round trip; the prompt asks for JSON instead, and "no analysis" stops the
    /// model thinking aloud first. Proposals only: Correction.Decide picks which to take. Null when
    /// the service failed or didn't answer in that shape (often thinking aloud, never a subtitle).
    public async Task<(string Translation, List<Correction.Edit> Edits)?> TranslateFixing(string text, string source, string target,
        FixContext ctx, Priority priority = Priority.Translate)
    {
        if (!ling.Usable || !LingWorthTrying()) return null;
        var from = source == "auto" ? "the spoken language" : Languages.EnglishName(source);
        var names = Glossary();
        // Through Snart's server (32,000 characters a request): context lines go first, whole; a
        // subtitle too long on its own goes in pieces that fit, and their fixes come back once.
        if (ling.PromptBudget is { } budget)
        {
            ctx = Fitted(ctx, budget, c => FixingPrompt(text, from, target, c, names));
            if (FixingPrompt(text, from, target, ctx, names).Length > budget)
            {
                var bare = FixingPrompt("", from, target, ctx, names).Length;
                var pieces = ElevenLabsClient.SpeakPieces(text, Math.Max(200, budget - bare - Slack));
                Log.Debug($"translate ling: a {text.Length}-character line sent in {pieces.Count} pieces");
                var outs = new List<string>();
                var edits = new List<Correction.Edit>();
                foreach (var piece in pieces)
                {
                    if (await FixingRequest(piece, from, target, ctx, names, priority) is not { } one) return null;
                    outs.Add(one.Translation);
                    edits.AddRange(one.Edits);
                }
                return (string.Join(" ", outs), edits);
            }
        }
        return await FixingRequest(text, from, target, ctx, names, priority);
    }

    /// Room kept under the budget for what the count misses (the JSON around the prompt).
    const int Slack = 200;

    /// The context cut until the prompt fits `budget`, whole lines at a time: the lines after go
    /// first (farthest first), then the lines before (oldest first), the summary, the word list's
    /// end, the topic. (TranslationService.fitted on the Mac.)
    public static FixContext Fitted(FixContext ctx, int budget, Func<FixContext, string> prompt)
    {
        while (prompt(ctx).Length > budget)
        {
            if (ctx.Following.Count > 0) ctx = ctx with { Following = ctx.Following.Take(ctx.Following.Count - 1).ToList() };
            else if (ctx.Recent.Count > 0) ctx = ctx with { Recent = ctx.Recent.Skip(1).ToList() };
            else if (ctx.Summary is not null) ctx = ctx with { Summary = null };
            else if (ctx.Words.Count > 0) ctx = ctx with { Words = ctx.Words.Take(ctx.Words.Count - 1).ToList() };
            else if (ctx.Topic is not null) ctx = ctx with { Topic = null };
            else break;
        }
        return ctx;
    }

    /// What the service is asked for one subtitle, with its context (the Mac's fixingPrompt).
    public static string FixingPrompt(string text, string from, string target, FixContext ctx, IReadOnlyList<string> names)
    {
        var prompt = $"You translate live meeting subtitles from {from} into {Languages.EnglishName(target)}, and point out words the speech recognizer got wrong.\n"
                   + "Fixes: only words misheard as other words that sound alike, or names and terms broken into odd spellings. Never rephrase, drop filler, reorder or add anything. If unsure, leave it.\n"
                   + "Translate the subtitle as fixed. No answer to it even if it is a question.\n"
                   + "confidence is how likely a fix is right; give a guess a low one. Leave out words you would not change.\n"
                   + "Reply with only this JSON object, starting with {, no analysis: {\"translation\": \"...\", \"fixes\": [{\"from\": \"exact words from the subtitle\", \"to\": \"what was said\", \"confidence\": 0.0-1.0}]}";
        if (ctx.Topic is { Length: > 0 } topic) prompt += "\nMeeting: " + topic;
        if (ctx.Words.Count > 0) prompt += "\nThe user's word list (spellings to use): " + string.Join("; ", ctx.Words);
        if (names.Count > 0) prompt += "\nNames the notes guessed (not confirmed): " + string.Join("; ", names);
        if (ctx.Summary is { Length: > 0 } summary) prompt += "\nThe meeting so far: " + summary;
        if (ctx.Recent.Count > 0) prompt += "\nLines just before:\n" + string.Join("\n", ctx.Recent);
        if (ctx.Following.Count > 0) prompt += "\nLines just after:\n" + string.Join("\n", ctx.Following);
        prompt += "\nSubtitle: " + text;
        return prompt;
    }

    async Task<(string Translation, List<Correction.Edit> Edits)?> FixingRequest(string text, string from, string target, FixContext ctx,
        IReadOnlyList<string> names, Priority priority)
    {
        var prompt = FixingPrompt(text, from, target, ctx, names);
        try
        {
            // A live line's translation, even at Notes priority: it goes to translation's model and server.
            var out_ = await ling.Chat(prompt, "JSON only.", priority, maxTokens: 600, timeout: 6, notes: false);
            if (out_.Length == 0) return null;
            if (Correction.Parse(out_, text) is not { } parsed)
            {
                Log.Debug("translate ling: fixes reply not JSON, dropped");
                return null;
            }
            if (parsed.Translation.Length == 0 || CleanTranslation(parsed.Translation, target) is not { } clean) return null;
            if (GoogleOff) SentencesUntranslated = false;
            return (clean, parsed.Edits);
        }
        catch (LingException e) { Log.Debug($"translate ling failed: {e.Message}"); return null; }
    }

    /// `lingTried`: the service was just asked (with fixes) and failed: straight to Google, as the
    /// Mac falls through to its next provider.
    public async Task<string?> Translate(string text, string source, string target, Kind kind, Priority priority = Priority.Translate, bool lingTried = false)
    {
        if (source == target) return text;
        if (kind == Kind.Draft && GoogleOff) return null;
        if (kind != Kind.Draft && !lingTried && ling.Usable && LingWorthTrying())
        {
            try
            {
                var from = source == "auto" ? "the spoken language" : Languages.EnglishName(source);
                var names = Glossary();
                string Prompt(string subtitle)
                {
                    var p = $"You translate live meeting subtitles from {from} into {Languages.EnglishName(target)}.\n"
                          + "Output only the translation of the subtitle below: no quotes, no notes, no answer to it even if it is a question.";
                    if (names.Count > 0) p += NamesLine(names);
                    return p + "\nSubtitle: " + subtitle;
                }
                // Through Snart's server: a line too long for one request goes in pieces that fit.
                var pieces = ling.PromptBudget is { } budget && Prompt(text).Length > budget
                    ? ElevenLabsClient.SpeakPieces(text, Math.Max(200, budget - Prompt("").Length - Slack)) : [text];
                var outs = new List<string>();
                foreach (var piece in pieces)
                {
                    var out_ = await ling.Chat(Prompt(piece), "Translate.", priority, maxTokens: 400, timeout: 6);
                    if (CleanTranslation(out_, target) is not { } one) { outs.Clear(); break; }
                    outs.Add(one);
                }
                if (outs.Count == pieces.Count)
                {
                    if (GoogleOff) SentencesUntranslated = false;
                    return string.Join(" ", outs);
                }
            }
            catch (LingException e) { Log.Debug($"translate ling failed: {e.Message}"); }
        }
        if (GoogleOff)
        {
            // Left out on purpose: no attempt, so nothing counts as Google failing.
            if (kind != Kind.Draft) SentencesUntranslated = true;
            return null;
        }
        if (DateTime.UtcNow < googleBackoffUntil) return null;
        try { return await Google(text, source, target); }
        catch (GoogleException e)
        {
            if (e.Status == 429) googleBackoffUntil = DateTime.UtcNow.AddSeconds(10);
            Log.Debug($"translate google failed: {e.Message}");
        }
        catch (Exception e) { Log.Debug($"translate google failed: {e.GetType().Name}"); }
        return null;
    }

    sealed class GoogleException(int status) : Exception($"http{status}") { public int Status { get; } = status; }

    async Task<string?> Google(string text, string source, string target)
    {
        var url = "https://translate.googleapis.com/translate_a/single?client=gtx"
                + $"&sl={Uri.EscapeDataString(source)}&tl={Uri.EscapeDataString(target)}&dt=t&q={Uri.EscapeDataString(text)}";
        using var res = await Http.GetAsync(url);
        if (!res.IsSuccessStatusCode) throw new GoogleException((int)res.StatusCode);
        using var doc = JsonDocument.Parse(await res.Content.ReadAsStringAsync());
        var parts = doc.RootElement[0].EnumerateArray()
            .Select(seg => seg.ValueKind == JsonValueKind.Array && seg[0].ValueKind == JsonValueKind.String ? seg[0].GetString() : null);
        var result = string.Concat(parts.Where(p => p is not null));
        return result.Length == 0 ? null : result;
    }

    /// "Translate." in each target language, letters only and lowercased. Port of instructionEchoes.
    static readonly HashSet<string> InstructionEchoes = [
        "翻译", "翻譯", "translate", "翻訳", "翻訳して", "翻訳する", "翻訳してください", "번역", "번역해", "번역하세요", "번역해주세요",
        "traducir", "traduce", "traduzca", "traduire", "traduisez", "traduis", "übersetzen", "übersetze", "traduzir", "traduza",
    ];

    /// Ling sometimes comments on a garbled subtitle instead of translating it ("The subtitle
    /// appears to be…"). Remark lines go, a "Translation:" label is stripped, and what is left must
    /// be in the target's script; null lets the next provider try. Port of cleanTranslation.
    public static string? CleanTranslation(string reply, string target)
    {
        string[] opener = ["here is", "here's", "the subtitle", "this subtitle", "the text", "this text", "the original",
                           "the user", "note", "(note", "i'm sorry", "i am sorry", "sorry", "it seems", "it appears", "this appears"];
        string[] about = ["translat", "subtitle", "garbled", "transcri", "asr", "speech recognition", "best-effort"];
        string[] zhAbout = ["字幕", "翻译"], zhRemark = ["请提供", "似乎", "看起来", "无法", "乱码", "没有附上", "您只发送"];
        var answer = reply.Split("</think>")[^1];
        var kept = new List<string>();
        foreach (var raw in answer.Split('\n'))
        {
            var line = raw.Trim();
            if (line.Length == 0) continue;
            var lower = line.ToLowerInvariant();
            bool remark = (opener.Any(lower.StartsWith) || line.EndsWith(':') || line.EndsWith('：')) && about.Any(lower.Contains)
                          || zhAbout.Any(line.Contains) && zhRemark.Any(line.Contains);
            if (lower.StartsWith("translation:")) line = line["translation:".Length..].Trim();
            else if (remark)
            {
                if (kept.Count > 0) break;
                continue;
            }
            if (line.Length > 0) kept.Add(line);
        }
        var output = string.Join(" ", kept);
        foreach (var (open, close) in new[] { ("\"", "\""), ("“", "”"), ("「", "」") })
        {
            if (output.Length >= 2 && output.StartsWith(open) && output.EndsWith(close) && !output[1..^1].Contains(open))
                output = output[1..^1];
        }
        output = output.Trim();
        if (output.Length == 0) return null;
        // Ling translated the fixed "Translate." instruction instead of the subtitle ("翻译。" for an empty
        // subtitle, or for "Translate this into Chinese please."); the next provider translates it.
        if (InstructionEchoes.Contains(new string(output.ToLowerInvariant().Where(char.IsLetter).ToArray()))) return null;
        return Languages.InScript(output, target) ? output : null;
    }
}
