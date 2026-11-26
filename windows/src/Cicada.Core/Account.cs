// Copyright 2026 CognivexAI. Apache License 2.0.
using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace Cicada;

/// What the server says about the signed-in user (GET /api/me).
/// `HasClone`: a voice of the user's own is saved, on any plan (CloneVoiceId is Pro's only): Free can
/// still delete it.
public sealed record AccountInfo(string Email, string Plan, int SecondsLeft, IReadOnlyDictionary<string, string> Voices, string? CloneVoiceId, bool HasClone = false)
{
    public bool Pro => Plan == "pro";
}

/// Snart's sign-in mode: no keys, the server translates, hears and speaks, and counts minutes.
/// Free is 30 minutes a month with the six stock voices; Pro 4 hours and the user's own clone.
/// The session token is a sealed key file like the AI service's (`ai-key-snart-session`, through
/// AIKey): never in settings, logs or exports. Bringing your own keys works as before whenever
/// nobody is signed in. Every call sends the token and this PC's device hash.
public sealed class SnartAccount
{
    public const string DefaultServer = "https://api.snart.cognivexai.eu/";
    public const string TokenName = "snart-session";
    /// What the server forces anyway; sent so the body reads like the app's other requests.
    public const string TranslateModel = "anthropic/claude-haiku-5.5";
    /// The meeting check-in: one every 30 s while interpreting.
    public const double BeatSeconds = 30;
    /// The bubble's "12 min left" shows under this.
    public const int LowSeconds = 10 * 60;

    public enum Result { Sent, SignedIn, BadEmail, DisposableEmail, TooMany, BadCode, BadDevice, SignedOut, UsedUp, Offline, Failed,
        Created, NeedsPro, NeedsConsent, TooShort, TooBig, CloneFailed }

    readonly AIKey key;
    readonly Func<string?> server;
    readonly Func<string?> machineGuid;
    readonly HttpClient http;
    string? device;

    public SnartAccount(AIKey key, Func<string?>? server = null, Func<string?>? machineGuid = null, HttpMessageHandler? handler = null)
    {
        this.key = key;
        this.server = server ?? (() => null);
        this.machineGuid = machineGuid ?? (() => null);
        http = handler is null ? new HttpClient() : new HttpClient(handler);
        http.Timeout = Timeout.InfiniteTimeSpan; // per request below
        http.DefaultRequestHeaders.UserAgent.ParseAdd("Snart-Windows/0.1");
    }

    /// The server, ending in "/": the default, or a test server from settings (https, or http on
    /// this computer or the local network).
    public Uri Base => new(AIProvider.CustomBase(server()) ?? DefaultServer);

    public string? Token => key.Read(TokenName);
    public bool SignedIn => Token is not null;
    public AccountInfo? Info { get; private set; }
    /// The server said the minutes are used up (402), until the next /api/me says otherwise.
    public bool OutOfMinutes { get; private set; }

    public event Action? Changed;
    /// The server no longer knows the token (401): the app goes back to the user's own keys.
    public event Action? SignedOutByServer;
    /// A beat or a routed call got 402.
    public event Action? UsedUp;

    /// Lowercase sha256 of "snart-device:" + the machine's MachineGuid.
    public static string DeviceHash(string machineGuid) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes("snart-device:" + machineGuid))).ToLowerInvariant();

    public string Device => device ??= DeviceHash(machineGuid() ?? "");

    /// The server's answer to "is this one of yours": a translation's chat/completions under /api/.
    public bool Serves(Uri url) => url.AbsoluteUri.StartsWith(new Uri(Base, "api/").AbsoluteUri, StringComparison.OrdinalIgnoreCase);

    /// The AI config while signed in: chat goes to the server (LingClient rewrites the path to /api/translate).
    public AIConfig Config => new(AIProvider.Snart, new Uri(Base, "api/").AbsoluteUri, TranslateModel, "");

    public HttpRequestMessage Request(HttpMethod method, string path, HttpContent? content = null)
    {
        var req = new HttpRequestMessage(method, new Uri(Base, path)) { Content = content };
        Authorize(req);
        return req;
    }

    /// The token (when there is one) and the device on a request.
    public void Authorize(HttpRequestMessage req)
    {
        if (Token is { } t) req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", t);
        req.Headers.Remove("X-Snart-Device");
        req.Headers.Add("X-Snart-Device", Device);
    }

    static StringContent Json(JsonObject o) => new(o.ToJsonString(), Encoding.UTF8, "application/json");

    // MARK: Sign in

    /// Sends the 6-digit code to `email`.
    public async Task<Result> Start(string email, CancellationToken cancel = default)
    {
        var (status, body) = await Send(() => Request(HttpMethod.Post, "api/auth/start", Json(new JsonObject { ["email"] = email.Trim() })), cancel, observe: false);
        return status switch
        {
            HttpStatusCode.OK => Result.Sent,
            0 => Result.Offline,
            _ => Refused(status, body),
        };
    }

    /// Trades the code for a session token, saves it sealed and reads the account.
    public async Task<Result> Verify(string email, string code, CancellationToken cancel = default)
    {
        var digits = new string(code.Where(char.IsAsciiDigit).ToArray());
        var (status, body) = await Send(() => Request(HttpMethod.Post, "api/auth/verify", Json(new JsonObject { ["email"] = email.Trim(), ["code"] = digits })), cancel, observe: false);
        if (status == 0) return Result.Offline;
        if (status != HttpStatusCode.OK) return Refused(status, body);
        if (Str(Parse(body)?["token"]) is not { Length: > 0 } token || !key.Save(token, TokenName)) return Result.Failed;
        Log.Debug("account: signed in");
        OutOfMinutes = false;
        await Refresh(cancel);
        Changed?.Invoke();
        return Result.SignedIn;
    }

    /// Reads the plan, minutes and voices. False when offline or signed out.
    public async Task<bool> Refresh(CancellationToken cancel = default)
    {
        if (!SignedIn) return false;
        var (status, body) = await Send(() => Request(HttpMethod.Get, "api/me"), cancel);
        if (status != HttpStatusCode.OK || ParseMe(body) is not { } info) return false;
        Info = info;
        OutOfMinutes = info.SecondsLeft <= 0;
        Changed?.Invoke();
        return true;
    }

    /// Signs out here and, best effort, on the server. The user's own keys take over again.
    public async Task SignOut(CancellationToken cancel = default)
    {
        if (SignedIn)
        {
            try { await Send(() => Request(HttpMethod.Delete, "api/me"), cancel, observe: false); } catch { }
        }
        Forget();
        Log.Debug("account: signed out");
        Changed?.Invoke();
    }

    void Forget()
    {
        key.Remove(TokenName);
        Info = null;
        OutOfMinutes = false;
    }

    // MARK: Meetings and billing

    /// One meeting check-in. The minutes left come back; 402 when they are used up.
    public async Task<Result> Beat(Guid meeting, CancellationToken cancel = default)
    {
        if (!SignedIn) return Result.SignedOut;
        var (status, body) = await Send(() => Request(HttpMethod.Post, "api/meeting/beat", Json(new JsonObject { ["meeting"] = meeting.ToString() })), cancel);
        if (status == 0) return Result.Offline;
        if (status == HttpStatusCode.Unauthorized) return Result.SignedOut;
        if (status == HttpStatusCode.PaymentRequired) return Result.UsedUp;
        if (status != HttpStatusCode.OK) return Result.Failed;
        if (Parse(body)?["secondsLeft"] is JsonValue v && v.TryGetValue<double>(out var left) && Info is { } info)
        {
            Info = info with { SecondsLeft = (int)left };
            Changed?.Invoke();
        }
        return Result.Sent;
    }

    /// The checkout page for "pro" or "hour", to open in the browser. Null when it couldn't be had.
    public async Task<string?> Checkout(string item, CancellationToken cancel = default)
    {
        var (status, body) = await Send(() => Request(HttpMethod.Post, "api/billing/checkout", Json(new JsonObject { ["item"] = item })), cancel);
        return status == HttpStatusCode.OK && Str(Parse(body)?["url"]) is { } url
            && Uri.TryCreate(url, UriKind.Absolute, out var u) && u.Scheme == "https" ? url : null;
    }

    /// What every routed call does with the server's refusals: 401 signs out here, 402 means the
    /// minutes are used up. True when the status was one of those.
    public bool Observe(HttpStatusCode status)
    {
        if (status == HttpStatusCode.Unauthorized)
        {
            if (!SignedIn) return true;
            Log.Debug("account: the server signed this PC out");
            Forget();
            Changed?.Invoke();
            SignedOutByServer?.Invoke();
            return true;
        }
        if (status == HttpStatusCode.PaymentRequired)
        {
            var first = !OutOfMinutes;
            OutOfMinutes = true;
            if (Info is { } info) Info = info with { SecondsLeft = 0 };
            if (first) { Log.Debug("account: out of minutes"); Changed?.Invoke(); }
            UsedUp?.Invoke();
            return true;
        }
        return false;
    }

    /// The voice to send: a stock one as chosen; the user's own clone only on Pro (the server's
    /// clone when it has one); else Alice, so a free account never gets "voice_needs_pro".
    public string VoiceFor(string? chosen)
    {
        var v = chosen?.Trim();
        if (ElevenLabsClient.IsStock(v)) return v!;
        if (Info is { Pro: true } info)
        {
            if (info.CloneVoiceId is { Length: > 0 } clone) return clone;
            if (v is { Length: > 0 }) return v;
        }
        return ElevenLabsClient.Stock[0].Id;
    }

    // MARK: Your own voice

    /// The most the server takes for a clone recording.
    public const long CloneMaxBytes = 10 * 1024 * 1024;

    /// Makes the user's own voice (Pro) from a recording file. `consent` is the ticked box; without
    /// it nothing is sent. On success the account is read again, so Info.CloneVoiceId is the new voice.
    public async Task<(Result Result, string? VoiceId)> CreateClone(string audioFile, bool consent, CancellationToken cancel = default)
    {
        if (!consent) return (Result.NeedsConsent, null);
        byte[] audio;
        try { audio = await File.ReadAllBytesAsync(audioFile, cancel); }
        catch (IOException) { return (Result.Failed, null); }
        if (audio.Length > CloneMaxBytes) return (Result.TooBig, null);
        var (status, body) = await Send(() =>
        {
            var form = new MultipartFormDataContent("snart-" + Guid.NewGuid().ToString("N"));
            var file = new ByteArrayContent(audio);
            file.Headers.ContentType = new MediaTypeHeaderValue("audio/wav");
            // Quoted names, as browsers send them: some multipart parsers miss bare ones.
            form.Add(file, "\"file\"", "\"voice.wav\"");
            form.Add(new StringContent("yes"), "\"consent\"");
            return Request(HttpMethod.Post, "api/clone", form);
        }, cancel, timeout: 120);
        if (status == 0) return (Result.Offline, null);
        if (status != HttpStatusCode.OK) return (CloneRefused(status, body), null);
        if (Str(Parse(body)?["cloneVoiceId"]) is not { Length: > 0 } id) return (Result.CloneFailed, null);
        Log.Debug("account: own voice created");
        await Refresh(cancel);
        if (Info is { } info && info.CloneVoiceId != id) { Info = info with { CloneVoiceId = id, HasClone = true }; Changed?.Invoke(); }
        return (Result.Created, id);
    }

    /// Deletes the user's own voice at ElevenLabs and on the account.
    public async Task<bool> DeleteClone(CancellationToken cancel = default)
    {
        var (status, _) = await Send(() => Request(HttpMethod.Delete, "api/clone"), cancel);
        if (status != HttpStatusCode.OK) return false;
        Log.Debug("account: own voice deleted");
        if (Info is { } info) { Info = info with { CloneVoiceId = null, HasClone = false }; Changed?.Invoke(); }
        await Refresh(cancel);
        return true;
    }

    static Result CloneRefused(HttpStatusCode status, string body) => (status, ErrorCode(body)) switch
    {
        (_, "needs_pro") or (HttpStatusCode.Forbidden, _) => Result.NeedsPro,
        (_, "needs_consent") => Result.NeedsConsent,
        (_, "bad_request") or (HttpStatusCode.RequestEntityTooLarge, _) => Result.TooBig,
        (_, "clone_failed") or (HttpStatusCode.BadGateway, _) => Result.CloneFailed,
        (HttpStatusCode.Unauthorized, _) => Result.SignedOut,
        (HttpStatusCode.PaymentRequired, _) => Result.UsedUp,
        _ => Result.Failed,
    };

    /// What the voice setting should become now, or null to leave it. The account's own voice,
    /// once it is the choice (`knownClone` is the last one the server gave), falls back to Alice
    /// when the plan is no longer Pro or the voice is gone. Anything else (a stock voice, a clone
    /// id of the user's own ElevenLabs account) is left alone.
    public static string? SettledVoice(string chosen, string knownClone, AccountInfo? info)
    {
        chosen = chosen.Trim();
        if (info is null || chosen.Length == 0 || chosen != knownClone) return null;
        return info.Pro && info.CloneVoiceId == chosen ? null : ElevenLabsClient.Stock[0].Id;
    }

    // MARK: Words

    /// "12 min", "3 h 05 min", "under a minute".
    public static string Left(int seconds)
    {
        if (seconds < 60) return seconds <= 0 ? "no minutes" : "under a minute";
        var m = seconds / 60;
        return m < 60 ? $"{m} min" : m % 60 == 0 ? $"{m / 60} h" : $"{m / 60} h {m % 60:00} min";
    }

    /// The account line: "Free · 23 min left this month".
    public static string PlanLine(AccountInfo info) => $"{(info.Pro ? "Pro" : "Free")} · {(info.SecondsLeft <= 0 ? "No minutes left this month" : Left(info.SecondsLeft) + " left this month")}";

    /// What the sign-in step says after a try.
    public static string Say(Result r) => r switch
    {
        Result.Sent => "Code sent. Check your inbox.",
        Result.BadEmail => "That email doesn't look right.",
        Result.DisposableEmail => "Please use an email you keep.",
        Result.TooMany => "Too many tries. Wait a few minutes.",
        Result.BadCode => "That code didn't work. Check it, or send a new one.",
        // The clone's lines, as the Mac's CloneUpload.say: nothing made, nothing charged.
        Result.Created => "Your own voice is ready.",
        Result.NeedsPro => "Your own voice comes with Pro. No voice was made.",
        Result.NeedsConsent => "Tick the box first. No voice was made.",
        Result.TooShort => "Read for at least 45 s, then stop.",
        Result.TooBig => "That recording is too large or empty. Record again. Nothing was charged.",
        Result.CloneFailed => "ElevenLabs couldn't make your voice this time. Nothing was charged. Try again.",
        Result.BadDevice => "This PC can't be signed in. Try again later.",
        Result.Offline => "Can't reach Snart right now. Try again in a moment.",
        _ => "That didn't work. Try again.",
    };

    // MARK: Plumbing

    static Result Refused(HttpStatusCode status, string body) => (status, ErrorCode(body)) switch
    {
        (_, "bad_email") => Result.BadEmail,
        (_, "disposable_email") => Result.DisposableEmail,
        (_, "too_many") or (HttpStatusCode.TooManyRequests, _) => Result.TooMany,
        (_, "bad_code") => Result.BadCode,
        (_, "bad_device") => Result.BadDevice,
        (_, "signed_out") or (HttpStatusCode.Unauthorized, _) => Result.SignedOut,
        (_, "out_of_minutes") or (HttpStatusCode.PaymentRequired, _) => Result.UsedUp,
        _ => Result.Failed,
    };

    /// The `error` of a refusal ("signed_out", "out_of_minutes", "voice_needs_pro"…).
    public static string? ErrorCode(string body) => Str(Parse(body)?["error"]);

    /// The request's status and body; status 0 when the server couldn't be reached.
    async Task<(HttpStatusCode status, string body)> Send(Func<HttpRequestMessage> make, CancellationToken cancel, bool observe = true, double timeout = 15)
    {
        using var req = make();
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        cts.CancelAfter(TimeSpan.FromSeconds(timeout));
        try
        {
            using var res = await http.SendAsync(req, cts.Token);
            var body = await res.Content.ReadAsStringAsync(cts.Token);
            if (res.StatusCode != HttpStatusCode.OK) Log.Debug($"account: {req.RequestUri!.AbsolutePath} HTTP {(int)res.StatusCode} {ErrorCode(body)}");
            if (observe) Observe(res.StatusCode);
            return (res.StatusCode, body);
        }
        catch (OperationCanceledException) when (!cancel.IsCancellationRequested) { return (0, ""); }
        catch (HttpRequestException) { return (0, ""); }
    }

    public static AccountInfo? ParseMe(string json)
    {
        if (Parse(json) is not JsonObject o || Str(o["email"]) is not { } email) return null;
        var voices = new Dictionary<string, string>();
        if (o["voices"] is JsonObject vs)
            foreach (var (id, name) in vs)
                if (Str(name) is { } n) voices[id] = n;
        var left = o["secondsLeft"] is JsonValue v && v.TryGetValue<double>(out var s) ? (int)s : 0;
        var clone = Str(o["cloneVoiceId"]);
        var has = o["hasClone"] is JsonValue h && h.TryGetValue<bool>(out var b) ? b : clone is not null;
        return new AccountInfo(email, Str(o["plan"]) == "pro" ? "pro" : "free", left, voices, clone, has || clone is not null);
    }

    static JsonNode? Parse(string json)
    {
        try { return JsonNode.Parse(json); } catch (System.Text.Json.JsonException) { return null; }
    }

    static string? Str(JsonNode? n) => n is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;
}

/// The meeting check-ins: one at the start and every 30 s while interpreting, each meeting its
/// own uuid. Stops at 402 (UsedUp) or a sign-out; a beat that can't get through is tried again at
/// the next one, so a network blip never ends a meeting.
public sealed class MeetingBeats(SnartAccount account, GateClock? clock = null)
{
    readonly GateClock clock = clock ?? new GateClock();
    CancellationTokenSource? run;

    public Guid? Meeting { get; private set; }
    /// The loop of the current meeting (tests wait on it).
    public Task Running { get; private set; } = Task.CompletedTask;
    public event Action? UsedUp;

    public void Start()
    {
        Stop();
        if (!account.SignedIn) return;
        var id = Guid.NewGuid();
        Meeting = id;
        run = new CancellationTokenSource();
        Running = Loop(id, run.Token);
    }

    public void Stop()
    {
        run?.Cancel();
        run = null;
        Meeting = null;
    }

    async Task Loop(Guid id, CancellationToken cancel)
    {
        while (!cancel.IsCancellationRequested)
        {
            var r = await account.Beat(id, cancel);
            if (cancel.IsCancellationRequested) return;
            if (r == SnartAccount.Result.UsedUp) { UsedUp?.Invoke(); return; }
            if (r == SnartAccount.Result.SignedOut) return;
            try { await clock.Delay(TimeSpan.FromSeconds(SnartAccount.BeatSeconds)).WaitAsync(cancel); }
            catch (OperationCanceledException) { return; }
        }
    }
}
