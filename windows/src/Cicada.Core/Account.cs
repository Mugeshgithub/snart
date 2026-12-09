// Copyright 2026 CognivexAI. Apache License 2.0.
using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

namespace Cicada;

/// What the server says about the signed-in user (GET /api/me).
/// `HasClone`: a voice of the user's own is saved, on any plan (CloneVoiceId is Pro's only): Free can
/// still delete it. `ProEndsAt`: Pro that was cancelled, the day it ends; null while it renews.
public sealed record AccountInfo(string Email, string Plan, int SecondsLeft, IReadOnlyDictionary<string, string> Voices, string? CloneVoiceId, bool HasClone = false, DateTimeOffset? ProEndsAt = null)
{
    public bool Pro => Plan == "pro";
}

/// Snart's sign-in mode: no keys, the server translates, hears and speaks, and counts minutes.
/// Free is 30 minutes a month with the six stock voices; Pro 3 hours and the user's own clone.
/// The session token is a sealed key file like the AI service's (`ai-key-snart-session`, through
/// AIKey): never in settings, logs or exports. Bringing your own keys works as before whenever
/// nobody is signed in. Every call sends the token and this PC's device hash.
public sealed class SnartAccount
{
    public const string DefaultServer = "https://snart-api.cognivexai.eu/";
    public const string TokenName = "snart-session";
    /// What the server forces anyway; sent so the body reads like the app's other requests.
    public const string TranslateModel = "anthropic/claude-haiku-5.5";
    /// The meeting check-in: one every 30 s while interpreting.
    public const double BeatSeconds = 30;
    /// The bubble's "12 min left" shows under this.
    public const int LowSeconds = 10 * 60;

    public enum Result { Sent, SignedIn, BadEmail, DisposableEmail, TooMany, BadCode, BadDevice, SignedOut, UsedUp, Offline, Failed,
        Created, NeedsPro, NeedsConsent, TooShort, TooBig, CloneFailed, CloneLimit, FreeClonesFull, Busy, ServiceBusy, MeetingOpen, Silent,
        EmptyRecording, CloneBusy, MailFailed }

    readonly AIKey key;
    readonly Func<string?> server;
    readonly Func<string?> machineGuid;
    readonly HttpClient http;
    readonly string meetingFile;
    string? device;
    /// A meeting whose end didn't reach the server (offline): ended first if the server says
    /// one of ours is still open.
    Guid? unended;

    /// `meetingFile` keeps the current meeting id, so a restart mid-meeting resumes it.
    public SnartAccount(AIKey key, Func<string?>? server = null, Func<string?>? machineGuid = null, HttpMessageHandler? handler = null, string? meetingFile = null)
    {
        this.key = key;
        this.meetingFile = meetingFile ?? Path.Combine(Paths.Root, "snart-meeting");
        Meeting = LoadMeeting();
        this.server = server ?? (() => null);
        this.machineGuid = machineGuid ?? (() => null);
        http = handler is null ? new HttpClient() : new HttpClient(handler);
        http.Timeout = Timeout.InfiniteTimeSpan; // per request below
        http.DefaultRequestHeaders.UserAgent.ParseAdd(SupportLinks.UserAgent);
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

    /// The meeting this app is in (or resumes after a restart); null between meetings.
    public Guid? Meeting { get; private set; }
    /// Another device of the account has a meeting open (409 meeting_open): check-ins wait quietly.
    public bool MeetingElsewhere { get; private set; }
    /// When the server last said its own services were busy (502 upstream): a calm line for a while.
    public DateTime? ServiceBusyAt { get; private set; }
    public bool ServiceBusy => ServiceBusyAt is { } at && (DateTime.UtcNow - at).TotalSeconds < 20;
    /// The last paid call's time: a meeting opened only for one (a voice preview) ends when idle.
    public DateTime LastPaidAt { get; private set; }
    /// How a retry waits (slow_down, busy); tests make it instant.
    public Func<TimeSpan, Task> Wait { get; set; } = t => Task.Delay(t);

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

    /// The last read of the account failed (offline, the server down): with nothing read yet the
    /// account card says so and offers a retry instead of "Reading your account…" for ever.
    public bool ReadFailed { get; private set; }

    /// What the account card says while there is no account read yet.
    public string Reading => ReadFailed ? "Couldn't read your account." : "Reading your account…";

    /// Reads the plan, minutes and voices. False when offline or signed out.
    public async Task<bool> Refresh(CancellationToken cancel = default)
    {
        if (!SignedIn) return false;
        var (status, body) = await Send(() => Request(HttpMethod.Get, "api/me"), cancel);
        if (status != HttpStatusCode.OK || ParseMe(body) is not { } info)
        {
            if (!ReadFailed && SignedIn) { ReadFailed = true; Changed?.Invoke(); }
            return false;
        }
        ReadFailed = false;
        Info = info;
        OutOfMinutes = info.SecondsLeft <= 0;
        Changed?.Invoke();
        return true;
    }

    /// Signs out here and, best effort, on the server (`all`: every device of the account). The
    /// meeting ends first. The user's own keys take over again.
    public async Task SignOut(bool all = false, CancellationToken cancel = default)
    {
        if (SignedIn)
        {
            await EndMeeting(cancel);
            try { await Send(() => Request(HttpMethod.Delete, all ? "api/me?all=1" : "api/me"), cancel, observe: false); } catch { }
        }
        Forget();
        Log.Debug("account: signed out");
        Changed?.Invoke();
    }

    void Forget()
    {
        key.Remove(TokenName);
        Info = null;
        ReadFailed = false;
        OutOfMinutes = false;
        MeetingElsewhere = false;
        Meeting = null;
        unended = null;
        SaveMeeting();
    }

    /// Deletes the account, the voice and the subscription on the server, then signs out here.
    /// A delete already running (409 busy) is waited for once.
    public async Task<Result> DeleteAccount(CancellationToken cancel = default)
    {
        await EndMeeting(cancel);
        for (var attempt = 0; ; attempt++)
        {
            var (status, body) = await Send(() => Request(HttpMethod.Delete, "api/account"), cancel, observe: false, timeout: 60);
            if (status == HttpStatusCode.Conflict && ErrorCode(body) == "busy" && attempt == 0) { await Wait(TimeSpan.FromSeconds(3)); continue; }
            if (status == 0) return Result.Offline;
            if (status == HttpStatusCode.Unauthorized) { Forget(); Changed?.Invoke(); return Result.SignedOut; }
            if (status != HttpStatusCode.OK) return ErrorCode(body) == "busy" ? Result.Busy : Result.Failed;
            Log.Debug("account: deleted");
            Forget();
            Changed?.Invoke();
            return Result.Sent;
        }
    }

    // MARK: Meetings and billing

    /// One meeting check-in. The minutes left come back; 402 when they are used up, MeetingOpen
    /// when another meeting of the account is open.
    public async Task<Result> Beat(Guid meeting, CancellationToken cancel = default)
    {
        if (!SignedIn) return Result.SignedOut;
        var (status, body) = await Send(() => Request(HttpMethod.Post, "api/meeting/beat", Json(new JsonObject { ["meeting"] = meeting.ToString() })), cancel);
        if (status == 0) return Result.Offline;
        if (status == HttpStatusCode.Unauthorized) return Result.SignedOut;
        if (status == HttpStatusCode.PaymentRequired) return Result.UsedUp;
        if (status == HttpStatusCode.Conflict && ErrorCode(body) == "meeting_open") return Result.MeetingOpen;
        if (status == HttpStatusCode.TooManyRequests && ErrorCode(body) == "slow_down") return Result.Busy;
        if (status != HttpStatusCode.OK) return ErrorCode(body) == "bad_meeting" ? Result.BadDevice : Result.Failed;
        SecondsLeft(body);
        return Result.Sent;
    }

    void SecondsLeft(string body)
    {
        if (Parse(body)?["secondsLeft"] is JsonValue v && v.TryGetValue<double>(out var left) && Info is { } info)
        {
            Info = info with { SecondsLeft = (int)left };
            Changed?.Invoke();
        }
    }

    /// Checks in to this app's meeting, opening one (a new id, saved to disk) if there is none.
    /// A meeting of ours whose end never reached the server is ended first when it blocks this
    /// one; an id the server refuses (another account's, after switching) is replaced once.
    public async Task<Result> CheckIn(CancellationToken cancel = default)
    {
        if (!SignedIn) return Result.SignedOut;
        if (Meeting is null) { Meeting = Guid.NewGuid(); SaveMeeting(); }
        var r = await Beat(Meeting.Value, cancel);
        if (r == Result.MeetingOpen && unended is { } old && old != Meeting)
        {
            Log.Debug("account: ending an earlier meeting of ours first");
            await End(old, cancel);
            r = await Beat(Meeting.Value, cancel);
        }
        else if (r == Result.BadDevice)
        {
            Meeting = Guid.NewGuid(); SaveMeeting();
            r = await Beat(Meeting.Value, cancel);
        }
        var elsewhere = r == Result.MeetingOpen;
        if (elsewhere != MeetingElsewhere)
        {
            MeetingElsewhere = elsewhere;
            if (elsewhere) Log.Debug("account: another device has a meeting open, waiting");
            Changed?.Invoke();
        }
        return r;
    }

    /// The meeting stopped (listening ended, sign-out, quit): the server gets the unused time back
    /// and another meeting can start at once.
    public async Task EndMeeting(CancellationToken cancel = default)
    {
        if (Meeting is not { } id) return;
        Meeting = null;
        MeetingElsewhere = false;
        SaveMeeting();
        if (SignedIn) await End(id, cancel);
    }

    async Task End(Guid id, CancellationToken cancel)
    {
        var (status, body) = await Send(() => Request(HttpMethod.Post, "api/meeting/end", Json(new JsonObject { ["meeting"] = id.ToString() })), cancel, timeout: 5);
        if (status == HttpStatusCode.OK) { if (unended == id) unended = null; SecondsLeft(body); }
        else if (status == 0 || (int)status >= 500) unended = id;
    }

    Guid? LoadMeeting()
    {
        try { return File.Exists(meetingFile) && Guid.TryParse(File.ReadAllText(meetingFile).Trim(), out var g) ? g : null; }
        catch (Exception) { return null; }
    }

    void SaveMeeting()
    {
        try
        {
            if (Meeting is { } m) { Directory.CreateDirectory(Path.GetDirectoryName(meetingFile)!); File.WriteAllText(meetingFile, m.ToString()); }
            else File.Delete(meetingFile);
        }
        catch (Exception e) { Log.Debug($"account: meeting file {e.GetType().Name}"); }
    }

    /// A paid call (hear, translate, speak) through `client`, made fresh by `make` for each try.
    /// 409 no_meeting: check in, then once more. 429 slow_down: wait 1 to 2 s, then once more.
    /// 502 upstream: noted (ServiceBusy), never a sign-out or the end of the minutes. The answer is
    /// handed back with its body readable.
    public async Task<HttpResponseMessage> SendPaid(HttpClient client, Func<HttpRequestMessage> make, HttpCompletionOption option, CancellationToken cancel)
    {
        bool checkedIn = false, waited = false;
        while (true)
        {
            var req = make();
            LastPaidAt = DateTime.UtcNow;
            var res = await client.SendAsync(req, option, cancel);
            if (res.StatusCode is HttpStatusCode.Conflict or HttpStatusCode.TooManyRequests or HttpStatusCode.BadGateway)
            {
                var code = ErrorCode(await res.Content.ReadAsStringAsync(cancel));
                if (code == "no_meeting" && !checkedIn)
                {
                    checkedIn = true;
                    Log.Debug("account: no meeting open, checking in");
                    if (await CheckIn(cancel) == Result.Sent) { res.Dispose(); req.Dispose(); continue; }
                }
                else if (code == "slow_down" && !waited)
                {
                    waited = true;
                    res.Dispose(); req.Dispose();
                    await Wait(TimeSpan.FromSeconds(1 + Random.Shared.NextDouble()));
                    continue;
                }
                else if (code == "upstream")
                {
                    Log.Debug("account: the service behind Snart is busy");
                    ServiceBusyAt = DateTime.UtcNow;
                    Changed?.Invoke();
                }
            }
            return res;
        }
    }

    /// The checkout page for "pro" or "hour", to open in the browser; when it couldn't be had, why
    /// instead, to show beside the buttons.
    /// The website's upgrade page (Pro and extra time side by side), signed in by a one-time code;
    /// `item` only picks which button has the focus, as on the Mac.
    public async Task<(string? Url, string? Problem)> Checkout(string item, CancellationToken cancel = default)
    {
        var (status, body) = await Send(() => Request(HttpMethod.Post, "api/upgrade/link", Json(new JsonObject { ["item"] = item })), cancel);
        return status == HttpStatusCode.OK && Str(Parse(body)?["url"]) is { } url
            && Uri.TryCreate(url, UriKind.Absolute, out var u) && u.Scheme == "https" ? (url, null) : (null, SayCheckout(status, ErrorCode(body)));
    }

    /// The payment happens in the browser: the account is read every 5 s for up to 5 minutes, so
    /// Pro or the new hour shows as soon as Stripe confirms it, without reopening anything. True
    /// once the plan changed or the minutes went up.
    public async Task<bool> WatchPayment(CancellationToken cancel = default)
    {
        var before = Info;
        try
        {
            for (var i = 0; i < 60 && SignedIn; i++)
            {
                await Wait(TimeSpan.FromSeconds(5));
                cancel.ThrowIfCancellationRequested();
                await Refresh(cancel);
                if (Info is { } now && (now.Plan != before?.Plan || now.SecondsLeft > (before?.SecondsLeft ?? 0))) return true;
            }
        }
        catch (OperationCanceledException) { }
        return false;
    }

    /// Shown while the checkout is on its way, so a click on Go Pro is never met with nothing.
    public const string Opening = "Opening the payment page…";

    /// Cancels Pro at the end of the paid period, or with `keep` undoes that.
    public HttpRequestMessage CancelProRequest(bool keep) =>
        Request(HttpMethod.Post, "api/billing/cancel", Json(keep ? new JsonObject { ["keep"] = true } : new JsonObject()));

    /// Cancel Pro (kept until the paid month ends) or keep it: null when done, else why not, for
    /// the line under the plan. The account then says when Pro ends, or nothing once it renews.
    public async Task<string?> CancelPro(bool keep, CancellationToken cancel = default)
    {
        var (status, body) = await Send(() => CancelProRequest(keep), cancel);
        if (status == HttpStatusCode.Unauthorized) return "You're signed out. Sign in again first.";
        // Not on Pro any more (ended, or changed on another device): this PC's view was stale.
        // Reading the account again shows where it stands; nothing to complain about.
        if (ErrorCode(body) == "not_pro") { await Refresh(cancel); return null; }
        if (status != HttpStatusCode.OK) return "That didn't go through. Try again in a moment.";
        Log.Debug($"account: Pro {(keep ? "kept" : "cancelled at the period's end")}");
        if (Info is { } info) { Info = info with { ProEndsAt = Date(Str(Parse(body)?["proEndsAt"])) }; Changed?.Invoke(); }
        return null;
    }

    public const string RenewHint = "You keep Pro until the end of the month you paid for. No more charges after that.";
    /// "Cancel Pro?": the server deletes a saved voice 30 days after Pro ends (the privacy policy).
    public const string CancelProText = RenewHint + " Your own voice is kept for 30 days after Pro ends, then deleted. Come back to Pro before then to keep it.";
    /// Free with a voice saved from Pro: not used, and not kept for ever.
    /// Free with a voice of their own (made on Free, or kept from Pro): they can hear it, calls need Pro.
    public const string KeptCloneLine = "Your voice is saved. Calls with it need Pro.";

    /// "Renews every month. 30 extra minutes €3." or "Pro until 2 Jan, then Free. It won't renew."
    public static string ProLine(DateTimeOffset? endsAt) => endsAt is { } d
        ? $"Pro until {d.ToLocalTime().ToString("d MMM", System.Globalization.CultureInfo.InvariantCulture)}, then Free. It won't renew."
        : "Renews every month. 30 extra minutes €3.";

    /// "2027-01-02T10:00:00.000Z", with or without the milliseconds; null for anything else.
    public static DateTimeOffset? Date(string? s) =>
        s is not null && DateTimeOffset.TryParse(s, System.Globalization.CultureInfo.InvariantCulture,
            System.Globalization.DateTimeStyles.AssumeUniversal, out var d) ? d : null;

    /// Why the checkout didn't open, as the Mac's SnartAccount.say(checkout:).
    public static string SayCheckout(HttpStatusCode status, string? code) => (status, code) switch
    {
        (_, "already_pro") => "You're already on Pro.",
        (_, "signed_out") or (HttpStatusCode.Unauthorized, _) => "You're signed out. Sign in again first.",
        (0, _) => "Can't reach Snart right now. Try again in a moment.",
        _ => NoCheckout,
    };

    /// Why "Delete my voice" didn't go through. A delete already running isn't a failure: wait.
    public static string SayVoiceDelete(Result r) => r switch
    {
        Result.Busy => "Your voice is already being deleted. Wait a moment, then look again.",
        Result.Offline => "Can't reach Snart right now. Try again in a moment.",
        Result.SignedOut => "You're signed out. Sign in again first.",
        _ => "That didn't go through. Try again in a moment.",
    };

    public const string NoCheckout = "The payment page didn't open. Try again in a moment.";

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

    /// The most the server takes for a clone recording (Vercel's body limit).
    public const long CloneMaxBytes = 4 * 1024 * 1024;
    /// The consent wording the box shows, by date: the server keeps which one was agreed to.
    public const string ConsentVersion = "2026-11-27";

    /// Makes the user's own voice (Pro) from a recording file. `consent` is the ticked box; without
    /// it nothing is sent. On success the account is read again, so Info.CloneVoiceId is the new voice.
    public async Task<(Result Result, string? VoiceId)> CreateClone(string audioFile, bool consent, CancellationToken cancel = default)
    {
        if (!consent) return (Result.NeedsConsent, null);
        byte[] audio;
        try { audio = await File.ReadAllBytesAsync(audioFile, cancel); }
        catch (IOException) { return (Result.Failed, null); }
        if (audio.Length > CloneMaxBytes) return (Result.TooBig, null);
        HttpRequestMessage Make()
        {
            var form = new MultipartFormDataContent("snart-" + Guid.NewGuid().ToString("N"));
            var file = new ByteArrayContent(audio);
            file.Headers.ContentType = new MediaTypeHeaderValue("audio/wav");
            // Quoted names, as browsers send them: some multipart parsers miss bare ones.
            form.Add(file, "\"file\"", "\"voice.wav\"");
            form.Add(new StringContent("yes"), "\"consent\"");
            form.Add(new StringContent(ConsentVersion), "\"consentVersion\"");
            return Request(HttpMethod.Post, "api/clone", form);
        }
        var (status, body) = await Send(Make, cancel, timeout: 120);
        // One already being made (409 busy): wait for it once.
        if (status == HttpStatusCode.Conflict && ErrorCode(body) == "busy")
        {
            await Wait(TimeSpan.FromSeconds(3));
            (status, body) = await Send(Make, cancel, timeout: 120);
        }
        if (status == 0) return (Result.Offline, null);
        if (status != HttpStatusCode.OK) return (CloneRefused(status, body), null);
        if (Str(Parse(body)?["cloneVoiceId"]) is not { Length: > 0 } id) return (Result.CloneFailed, null);
        Log.Debug("account: own voice created");
        await Refresh(cancel);
        if (Info is { } info && info.CloneVoiceId != id) { Info = info with { CloneVoiceId = id, HasClone = true }; Changed?.Invoke(); }
        return (Result.Created, id);
    }

    /// Deletes the user's own voice at ElevenLabs and on the account: Sent when gone; Busy when a
    /// delete (or a new voice) is already under way (409 busy), which only needs a moment; else
    /// Offline, SignedOut or Failed.
    public async Task<Result> DeleteClone(CancellationToken cancel = default)
    {
        var (status, body) = await Send(() => Request(HttpMethod.Delete, "api/clone"), cancel);
        if (status == 0) return Result.Offline;
        if (status == HttpStatusCode.Unauthorized) return Result.SignedOut;
        if (status == HttpStatusCode.Conflict && ErrorCode(body) == "busy") return Result.Busy;
        if (status != HttpStatusCode.OK) return Result.Failed;
        Log.Debug("account: own voice deleted");
        if (Info is { } info) { Info = info with { CloneVoiceId = null, HasClone = false }; Changed?.Invoke(); }
        await Refresh(cancel);
        return Result.Sent;
    }

    static Result CloneRefused(HttpStatusCode status, string body) => (status, ErrorCode(body)) switch
    {
        (_, "needs_pro") or (HttpStatusCode.Forbidden, _) => Result.NeedsPro,
        (_, "free_clones_full") => Result.FreeClonesFull,
        (_, "needs_consent") => Result.NeedsConsent,
        (_, "bad_request") => Result.EmptyRecording,
        (_, "too_large") or (HttpStatusCode.RequestEntityTooLarge, _) => Result.TooBig,
        (_, "too_many") or (HttpStatusCode.TooManyRequests, _) => Result.CloneLimit,
        (_, "busy") => Result.CloneBusy,
        (_, "upstream") => Result.ServiceBusy,
        (_, "clone_failed") or (HttpStatusCode.BadGateway, _) => Result.CloneFailed,
        (HttpStatusCode.Unauthorized, _) => Result.SignedOut,
        (HttpStatusCode.PaymentRequired, _) => Result.UsedUp,
        _ => Result.Failed,
    };

    /// What the voice setting should become now, or null to leave it. The account's own voice,
    /// once it is the choice (`knownClone` is the last one the server gave), falls back to Alice
    /// when the plan is no longer Pro or the voice is gone. Anything else (a stock voice, a clone
    /// id of the user's own ElevenLabs account) is left alone.
    public static string? SettledVoice(string chosen, string knownClone, AccountInfo? info, bool wantsClone = false)
    {
        chosen = chosen.Trim();
        if (info is null || chosen.Length == 0) return null;
        // Pro again with the clone they had chosen: a stock voice stood in, their own voice comes back.
        if (wantsClone && info.Pro && info.CloneVoiceId is { Length: > 0 } c && chosen != c && ElevenLabsClient.IsStock(chosen)) return c;
        if (chosen != knownClone) return null;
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

    /// First-time codes often land in spam: say where to look before they give up.
    public static string SentLine(string email) => $"Code sent to {email}. Not there? Check spam.";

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
        Result.MailFailed => "We couldn't send the email. Try again in a moment.",
        // The clone's lines, as the Mac's CloneUpload.say: nothing made, nothing charged.
        Result.Created => "Your own voice is ready.",
        Result.NeedsPro => "Your own voice comes with Pro. No voice was made.",
        Result.NeedsConsent => "Tick the box first. No voice was made.",
        Result.TooShort => "Read for at least 45 s, then stop.",
        Result.TooBig => "That recording is over 4 MB. Record a shorter one. Nothing was charged.",
        Result.EmptyRecording => "That recording is empty. Record again. Nothing was charged.",
        Result.CloneBusy => "Your voice is already being made. Wait a moment, then look again.",
        Result.CloneFailed => "ElevenLabs couldn't make your voice this time. Nothing was charged. Try again.",
        Result.CloneLimit => "That's the most voices for today. Try again tomorrow. Nothing was charged.",
        Result.FreeClonesFull => "Too many free voices right now. Try again tomorrow, or go Pro. Nothing was charged.",
        Result.Silent => "No sound from the microphone. Check it in Settings › System › Sound.",
        // As the Mac's lines (SnartMeetings.swift, SnartAccountViews.swift).
        Result.Busy => "It's already being deleted. Wait a moment.",
        Result.ServiceBusy => "Snart's service is busy, try again soon.",
        Result.MeetingOpen => "Snart is in use on another computer.",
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
        (_, "mail_failed") => Result.MailFailed,
        (_, "bad_device") => Result.BadDevice,
        (_, "signed_out") or (HttpStatusCode.Unauthorized, _) => Result.SignedOut,
        (_, "out_of_minutes") or (HttpStatusCode.PaymentRequired, _) => Result.UsedUp,
        _ => Result.Failed,
    };

    /// The `error` of a refusal ("signed_out", "out_of_minutes", "voice_needs_pro"…).
    public static string? ErrorCode(string body) => Str(Parse(body)?["error"]);

    /// The request's status and body; status 0 when the server couldn't be reached.
    /// The account's own voice saying the server's fixed sentence in `language` (24 kHz mono PCM),
    /// on any plan: Free hears the voice it made before going Pro. Null when it didn't come.
    public async Task<byte[]?> OwnVoicePreview(string language, CancellationToken cancel = default)
    {
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel);
            timeout.CancelAfter(TimeSpan.FromSeconds(20));
            using var res = await http.SendAsync(Request(HttpMethod.Post, "api/clone/preview", Json(new JsonObject { ["language"] = language })), timeout.Token);
            if (res.StatusCode != HttpStatusCode.OK) { Log.Debug($"account: own voice preview HTTP {(int)res.StatusCode}"); return null; }
            return await res.Content.ReadAsByteArrayAsync(timeout.Token);
        }
        catch (Exception e) when (e is HttpRequestException or OperationCanceledException) { return null; }
    }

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
        return new AccountInfo(email, Str(o["plan"]) == "pro" ? "pro" : "free", left, voices, clone, has || clone is not null, Date(Str(o["proEndsAt"])));
    }

    static JsonNode? Parse(string json)
    {
        try { return JsonNode.Parse(json); } catch (System.Text.Json.JsonException) { return null; }
    }

    static string? Str(JsonNode? n) => n is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;
}

/// The meeting check-ins: one as soon as interpreting starts and every 30 s after, on the
/// account's meeting id (kept for the whole meeting). Stops at 402 (UsedUp) or a sign-out. A beat
/// that can't get through is tried again at the next one, so a network blip never ends a meeting;
/// while another device holds the account's meeting, it waits quietly and tries every 15 s.
public sealed class MeetingBeats(SnartAccount account, GateClock? clock = null)
{
    public const double ElsewhereRetrySeconds = 15;
    readonly GateClock clock = clock ?? new GateClock();
    CancellationTokenSource? run;

    public Guid? Meeting => run is null ? null : account.Meeting;
    /// The loop of the current meeting (tests wait on it).
    public Task Running { get; private set; } = Task.CompletedTask;
    public event Action? UsedUp;

    public void Start()
    {
        Stop();
        if (!account.SignedIn) return;
        run = new CancellationTokenSource();
        Running = Loop(run.Token);
    }

    /// Stops checking in; the caller ends the meeting (SnartAccount.EndMeeting).
    public void Stop()
    {
        run?.Cancel();
        run = null;
    }

    async Task Loop(CancellationToken cancel)
    {
        while (!cancel.IsCancellationRequested)
        {
            var r = await account.CheckIn(cancel);
            if (cancel.IsCancellationRequested) return;
            if (r == SnartAccount.Result.UsedUp) { UsedUp?.Invoke(); return; }
            if (r == SnartAccount.Result.SignedOut) return;
            var wait = r == SnartAccount.Result.MeetingOpen ? ElsewhereRetrySeconds : SnartAccount.BeatSeconds;
            try { await clock.Delay(TimeSpan.FromSeconds(wait)).WaitAsync(cancel); }
            catch (OperationCanceledException) { return; }
        }
    }
}
