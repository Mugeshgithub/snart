// Copyright 2026 CognivexAI. Apache License 2.0.
using System.Net;
using System.Net.Http.Headers;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;

namespace Cicada;

/// ElevenLabs, as on the Mac (ElevenLabs.swift): Scribe hears every stretch of speech (Windows has
/// no on-device recognizer that covers Tamil), and the user's cloned voice speaks the translations.
/// The key is a DPAPI-sealed file like the AI service's (`ai-key-elevenlabs`, read through AIKey
/// by the app); the voice id is no secret and lives in settings.
public sealed class ElevenLabsClient(Func<string?> key, Func<string?> voice, HttpMessageHandler? handler = null)
{
    public const string Service = "elevenlabs";
    /// Multilingual over Flash: a clone speaking another language sounded rough on Flash.
    public const string VoiceModel = "eleven_multilingual_v2";
    public const string HearModel = "scribe_v1";
    static readonly Uri Api = new("https://api.elevenlabs.io/v1/");

    readonly HttpClient http = handler is null ? new HttpClient() : new HttpClient(handler);

    /// Ready-made ElevenLabs voices that speak every language (ElevenLabs.swift › stock): the free
    /// plan's choice, and a voice for anyone without a clone. Anything else in the setting is the
    /// user's own clone.
    public static readonly (string Id, string Name)[] Stock =
    [
        ("Xb7hH8MSUJpSbSDYk0k2", "Alice · female"), ("EXAVITQu4vr4xnSDxMaL", "Sarah · female"),
        ("XrExE9yKIg1WjnnlVkGX", "Matilda · female"), ("nPczCjzI2devNBz1zQrb", "Brian · male"),
        ("onwK4e9ZLuTAKqWW03F9", "Daniel · male"), ("TX3LPaxmHKxFdv7VOQHJ", "Liam · male"),
    ];
    public static bool IsStock(string? voice) => Stock.Any(s => s.Id == voice?.Trim());
    /// "Alice", or null for a clone.
    public static string? StockName(string? voice) => Stock.FirstOrDefault(s => s.Id == voice?.Trim()).Name?.Split(" · ")[0];

    /// Signed in: Scribe and the voice go through Snart's server, no ElevenLabs key needed.
    public SnartAccount? Account { get; set; }
    bool ViaServer => Account is { SignedIn: true };

    public string? Key => string.IsNullOrWhiteSpace(key()) ? null : key()!.Trim();
    public string? Voice => string.IsNullOrWhiteSpace(voice()) ? null : voice()!.Trim();
    public bool CanHear => ViaServer || Key is not null;
    public bool CanSpeak => ViaServer || Key is not null && Voice is not null;

    /// The text of a 16 kHz mono WAV. `language` (ISO 639-1, "ta") pins what Scribe listens for:
    /// the pair is chosen, and a pinned language keeps a short or accented stretch from flipping.
    public async Task<string> Transcribe(byte[] wav, string? language, CancellationToken cancel = default)
    {
        var server = ViaServer ? Account : null;
        if (server is null && Key is null) throw new LingException(LingException.Kind.NoKey);
        if (server is not null)
        {
            // The server hears 16 kHz mono 16-bit PCM WAV, at most 30 s at a time (400 bad_audio,
            // 413 too_large): anything else is never sent, and a longer stretch goes in pieces.
            if (!IsHearWav(wav)) { Log.Debug("elevenlabs stt: not a 16 kHz mono 16-bit WAV, not sent"); throw new LingException(LingException.Kind.Parse); }
            var pieces = HearPieces(wav);
            if (pieces.Count > 1)
            {
                var texts = new List<string>();
                foreach (var piece in pieces) texts.Add(await TranscribeOne(piece, language, server, cancel));
                return string.Join(" ", texts.Where(t => t.Length > 0));
            }
        }
        return await TranscribeOne(wav, language, server, cancel);
    }

    async Task<string> TranscribeOne(byte[] wav, string? language, SnartAccount? server, CancellationToken cancel)
    {
        // Made fresh for each try: a retried request can't reuse its content.
        HttpRequestMessage Make()
        {
            var form = new MultipartFormDataContent("snart-" + Guid.NewGuid().ToString("N"));
            // The server takes the file and the language; it picks the model itself.
            if (server is null)
            {
                form.Add(new StringContent(HearModel), "model_id");
                if (!string.IsNullOrEmpty(language)) form.Add(new StringContent(Code(language)), "language_code");
                form.Add(new StringContent("false"), "tag_audio_events");
            }
            else if (!string.IsNullOrEmpty(language)) form.Add(new StringContent(Code(language)), "language");
            var file = new ByteArrayContent(wav);
            file.Headers.ContentType = new MediaTypeHeaderValue("audio/wav");
            form.Add(file, "file", "speech.wav");
            if (server is not null) return server.Request(HttpMethod.Post, "api/hear", form);
            var req = new HttpRequestMessage(HttpMethod.Post, new Uri(Api, "speech-to-text")) { Content = form };
            req.Headers.Add("xi-api-key", Key!);
            return req;
        }
        var started = DateTime.UtcNow;
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        timeout.CancelAfter(TimeSpan.FromSeconds(server is null ? 15 : 25));
        HttpResponseMessage res;
        try { res = server is not null ? await server.SendPaid(http, Make, HttpCompletionOption.ResponseContentRead, timeout.Token) : await http.SendAsync(Make(), timeout.Token); }
        catch (OperationCanceledException) when (!cancel.IsCancellationRequested) { throw new LingException(LingException.Kind.Timeout); }
        catch (HttpRequestException) { throw new LingException(LingException.Kind.Network); }
        using (res)
        {
            var body = await res.Content.ReadAsStringAsync(cancel);
            if (res.StatusCode != HttpStatusCode.OK)
            {
                // Its error JSON says why (quota_exceeded, voice_not_found); it never carries the key.
                Log.Debug($"elevenlabs stt: HTTP {(int)res.StatusCode} {Clip(body)}");
                if (server is not null) server.Observe(res.StatusCode);
                throw Failure(res.StatusCode, server is not null);
            }
            var text = ParseText(body) ?? throw new LingException(LingException.Kind.Parse);
            Log.Debug($"elevenlabs stt: {Math.Max(0, wav.Length - 44) / 32000.0:F1} s of audio heard in {(DateTime.UtcNow - started).TotalSeconds:F2} s");
            return text;
        }
    }

    /// What the server hears in one request: 16 kHz, mono, 16-bit PCM.
    public static bool IsHearWav(byte[] wav)
    {
        if (wav.Length < 44 || Encoding.ASCII.GetString(wav, 0, 4) != "RIFF" || Encoding.ASCII.GetString(wav, 8, 4) != "WAVE") return false;
        for (var at = 12; at + 8 <= wav.Length;)
        {
            var size = BitConverter.ToInt32(wav, at + 4);
            if (Encoding.ASCII.GetString(wav, at, 4) == "fmt " && at + 24 <= wav.Length)
                return BitConverter.ToInt16(wav, at + 8) == 1 && BitConverter.ToInt16(wav, at + 10) == 1
                    && BitConverter.ToInt32(wav, at + 12) == 16000 && BitConverter.ToInt16(wav, at + 22) == 16;
            if (size < 0) return false;
            at += 8 + size + (size & 1);
        }
        return false;
    }

    /// The most the server hears in one request.
    public const double HearMaxSeconds = 30;

    /// `wav` as WAVs of at most 30 s each (itself when it fits).
    public static List<byte[]> HearPieces(byte[] wav)
    {
        var pcm = LingClient.PcmFromWav(wav);
        var max = (int)(HearMaxSeconds * 16000) * 2;
        if (pcm.Length <= max) return [wav];
        var pieces = new List<byte[]>();
        for (var at = 0; at < pcm.Length; at += max)
        {
            var bytes = pcm.AsSpan(at, Math.Min(max, pcm.Length - at));
            var samples = new short[bytes.Length / 2];
            System.Runtime.InteropServices.MemoryMarshal.Cast<byte, short>(bytes[..(samples.Length * 2)]).CopyTo(samples);
            pieces.Add(Wav.Bytes(samples));
        }
        return pieces;
    }

    /// The most the server speaks in one request.
    public const int SpeakMaxChars = 1000;

    /// `text` in pieces of at most `limit` characters (1000: what the server speaks at once), cut
    /// after a sentence, else at a space. A long subtitle to translate is cut the same way.
    public static List<string> SpeakPieces(string text, int limit = SpeakMaxChars)
    {
        var pieces = new List<string>();
        var rest = text.Trim();
        while (rest.Length > limit)
        {
            var window = rest[..limit];
            var cut = new[] { ". ", "! ", "? ", "。", "; " }.Select(m => window.LastIndexOf(m, StringComparison.Ordinal)).Max();
            cut = cut > limit / 3 ? cut + 1 : window.LastIndexOf(' ') is var sp and > 0 ? sp : limit;
            pieces.Add(rest[..cut].Trim());
            rest = rest[cut..].Trim();
        }
        if (rest.Length > 0) pieces.Add(rest);
        return pieces;
    }

    /// The voice saying `text`: 24 kHz mono 16-bit PCM, handed on in 0.1 s pieces as it arrives.
    /// Through the server, a text over 1000 characters is spoken piece by piece.
    public async IAsyncEnumerable<byte[]> Speech(string text, [EnumeratorCancellation] CancellationToken cancel = default)
    {
        foreach (var piece in ViaServer ? SpeakPieces(text) : [text])
            await foreach (var pcm in SpeechOne(piece, cancel)) yield return pcm;
    }

    async IAsyncEnumerable<byte[]> SpeechOne(string text, [EnumeratorCancellation] CancellationToken cancel)
    {
        var server = ViaServer ? Account : null;
        if (server is null && (Key is null || Voice is null)) throw new LingException(LingException.Kind.NoKey);
        var voiceId = server?.VoiceFor(Voice) ?? Voice!;
        var started = DateTime.UtcNow;
        HttpResponseMessage res = await Send(server, text, voiceId, cancel);
        // A clone the plan doesn't cover (Pro ended): the sentence still goes out, in Alice's voice.
        if (server is not null && res.StatusCode == HttpStatusCode.Forbidden && voiceId != Stock[0].Id)
        {
            var why = SnartAccount.ErrorCode(await res.Content.ReadAsStringAsync(cancel));
            if (why == "voice_needs_pro")
            {
                res.Dispose();
                Log.Debug("elevenlabs: the clone needs Pro, speaking with a stock voice");
                res = await Send(server, text, Stock[0].Id, cancel);
            }
        }
        using (res)
        {
            if (res.StatusCode != HttpStatusCode.OK)
            {
                Log.Debug($"elevenlabs: HTTP {(int)res.StatusCode} {Clip(await res.Content.ReadAsStringAsync(cancel))}");
                if (server is not null) server.Observe(res.StatusCode);
                throw Failure(res.StatusCode, server is not null);
            }
            await using var stream = await res.Content.ReadAsStreamAsync(cancel);
            var buffer = new byte[4800];
            var filled = 0;
            double? first = null;
            while (true)
            {
                var n = await stream.ReadAsync(buffer.AsMemory(filled), cancel);
                if (n == 0) break;
                filled += n;
                if (filled < buffer.Length) continue;
                first ??= (DateTime.UtcNow - started).TotalSeconds;
                yield return buffer.ToArray();
                filled = 0;
            }
            if (filled > 0) yield return buffer[..filled];
            Log.Debug($"elevenlabs: {text.Length} chars, first audio {first ?? (DateTime.UtcNow - started).TotalSeconds:F2} s");
        }
    }

    /// The voice request: ElevenLabs itself with the user's key, or the server's /api/speak.
    async Task<HttpResponseMessage> Send(SnartAccount? server, string text, string voiceId, CancellationToken cancel)
    {
        if (server is not null)
        {
            try
            {
                return await server.SendPaid(http, () => server.Request(HttpMethod.Post, "api/speak",
                    new StringContent(JsonSerializer.Serialize(new Dictionary<string, string> { ["text"] = text, ["voice"] = voiceId }), Encoding.UTF8, "application/json")),
                    HttpCompletionOption.ResponseHeadersRead, cancel);
            }
            catch (HttpRequestException) { throw new LingException(LingException.Kind.Network); }
        }
        using var req = new HttpRequestMessage(HttpMethod.Post, new Uri(Api, $"text-to-speech/{Uri.EscapeDataString(voiceId)}/stream?output_format=pcm_24000"))
        {
            Content = new StringContent(JsonSerializer.Serialize(new Dictionary<string, string> { ["text"] = text, ["model_id"] = VoiceModel }), Encoding.UTF8, "application/json"),
        };
        req.Headers.Add("xi-api-key", Key!);
        try { return await http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, cancel); }
        catch (HttpRequestException) { throw new LingException(LingException.Kind.Network); }
    }

    /// Opens the connection while the user is still talking, so the voice doesn't wait on a handshake.
    public void Warm()
    {
        if (!CanSpeak) return;
        var at = ViaServer ? Account!.Base : new Uri(Api, "models");
        _ = Task.Run(async () =>
        {
            try { using var _ = await http.SendAsync(new HttpRequestMessage(HttpMethod.Head, at)); } catch { }
        });
    }

    /// "ta-IN", "fr" → "ta", "fr": Scribe takes ISO 639-1.
    public static string Code(string language) => language.Split('-', '_')[0].ToLowerInvariant();

    public static string? ParseText(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            return doc.RootElement.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String ? t.GetString()!.Trim() : null;
        }
        catch (JsonException) { return null; }
    }

    /// Through the server a 401 is a sign-out, not a bad key (SnartAccount.Observe handles it).
    static LingException Failure(HttpStatusCode status, bool server = false) => status switch
    {
        HttpStatusCode.Unauthorized when server => new LingException(LingException.Kind.NoKey),
        HttpStatusCode.Unauthorized => new LingException(LingException.Kind.InvalidKey),
        HttpStatusCode.TooManyRequests => new LingException(LingException.Kind.RateLimited),
        _ => new LingException(LingException.Kind.Http, (int)status),
    };

    static string Clip(string s) => s.Length > 300 ? s[..300] : s;
}
