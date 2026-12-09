// Copyright 2026 CognivexAI. Apache License 2.0.
using Microsoft.Win32;

namespace Cicada.App;

/// Snart's sign-in mode, as on the Mac: an email and a 6-digit code instead of keys. Signed in,
/// translation, Scribe and the voice go through Snart's server (LingClient and ElevenLabsClient
/// read `Account`), and each meeting checks in every 30 s. Signed out, the user's own keys work
/// exactly as before.
sealed partial class Controller
{
    public readonly SnartAccount Account;
    readonly MeetingBeats beats;
    /// The minutes ran out during this meeting: it ends once the sentence being spoken is done.
    bool endingForMinutes;
    DateTime refreshedAt;

    /// Settings and the setup card re-render on this (the UI thread).
    public event Action? AccountChanged;

    /// HKLM\SOFTWARE\Microsoft\Cryptography\MachineGuid, the 64-bit view whatever this build is.
    static string? MachineGuid()
    {
        try
        {
            using var hive = RegistryKey.OpenBaseKey(RegistryHive.LocalMachine, RegistryView.Registry64);
            using var k = hive.OpenSubKey(@"SOFTWARE\Microsoft\Cryptography");
            return k?.GetValue("MachineGuid") as string;
        }
        catch (Exception e) { Log.Debug($"account: no machine guid {e.GetType().Name}"); return null; }
    }

    void WireAccount()
    {
        Account.Changed += () => { Changed(); Dispatch.BeginInvoke(() => { SettleVoice(); AccountChanged?.Invoke(); }); };
        Account.SignedOutByServer += () => Dispatch.BeginInvoke(() =>
        {
            beats.Stop();
            Ling.KeyChanged();
            if (Ling.HasKey) _ = Ling.Check();
            Toast("Signed out of Snart.", "Sign in again in Settings, or use your own keys.", ShowAISettings);
        });
        Account.UsedUp += () => Dispatch.BeginInvoke(MinutesUsedUp);
        // Back from the browser (an hour bought, Pro started): read the minutes again.
        application.Activated += (_, _) => RefreshAccount();
        // A meeting left open by a run that ended mid-meeting: nothing is listening now, so end it.
        if (Account.Meeting is not null) meetingEnding = Account.EndMeeting();
    }

    /// Reads the plan and minutes again, at most every 30 s.
    public void RefreshAccount()
    {
        if (!Account.SignedIn || (DateTime.UtcNow - refreshedAt).TotalSeconds < 30) return;
        refreshedAt = DateTime.UtcNow;
        _ = Account.Refresh();
    }

    /// "Try again" after the account couldn't be read: at once, not after the 30 s wait.
    public void RetryAccount()
    {
        refreshedAt = DateTime.MinValue;
        RefreshAccount();
    }

    public Task<SnartAccount.Result> SendCode(string email) => Account.Start(email);

    public async Task<SnartAccount.Result> SignIn(string email, string code)
    {
        var r = await Account.Verify(email, code);
        if (r == SnartAccount.Result.SignedIn)
        {
            refreshedAt = DateTime.UtcNow;
            Ling.KeyChanged();
            _ = Ling.Check();
        }
        return r;
    }

    /// `all`: every device of the account. The meeting ends first (SnartAccount.SignOut).
    public async Task SignOut(bool all = false)
    {
        beats.Stop();
        await Account.SignOut(all);
        Ling.KeyChanged();
        if (Ling.HasKey) _ = Ling.Check();
        Changed();
    }

    /// Signing out asks first, as on the Mac: it stops Snart's translation and voice here until the
    /// next sign-in, so leaving is a decision, not a slip.
    public void AskSignOut(System.Windows.Window owner, bool all = false)
    {
        var who = Account.Info?.Email is { } email ? $" as {email}" : "";
        var detail = all ? $"Every Mac and PC signed in{who} is signed out. Your plan and minutes stay with your account."
            : $"You're signed in{who}. Snart stops translating with your plan on this PC until you sign in again or add your own keys.";
        if (Dialogs.Confirm(owner, all ? "Sign out everywhere?" : "Sign out of Snart?", detail, "Sign out", danger: false)) _ = SignOut(all);
    }

    /// What more minutes cost now: Pro for a free account, an hour for Pro.
    public string UpgradeItem => Account.Info?.Pro == true ? "hour" : "pro";

    /// Go Pro / Add an hour on its way, or why it didn't open: shown beside the buttons, so a click
    /// is never met with nothing.
    public string? CheckoutNote { get; private set; }

    /// The account being watched after a checkout opened; a newer checkout replaces it.
    CancellationTokenSource? paying;

    /// Opens the server's checkout ("pro" or "hour") in the browser, then watches the account
    /// until Stripe's confirmation shows (SnartAccount.WatchPayment).
    public async Task Buy(string item)
    {
        if (CheckoutNote == SnartAccount.Opening) return;
        SetCheckoutNote(SnartAccount.Opening);
        var (url, problem) = await Account.Checkout(item);
        SetCheckoutNote(url is null ? problem : Open(url) ? null : SnartAccount.NoCheckout);
        // The bubble's pill and the notifications have no line to show it: say it here too.
        refreshedAt = DateTime.MinValue;
        if (CheckoutNote is { } why) { Toast("Couldn't open the checkout", why); return; }
        paying?.Cancel();
        var watch = paying = new CancellationTokenSource();
        if (await Account.WatchPayment(watch.Token)) Log.Debug("account: payment showed up");
        if (paying == watch) paying = null;
    }

    void SetCheckoutNote(string? note)
    {
        CheckoutNote = note;
        AccountChanged?.Invoke();
    }

    /// The bubble's pill: only signed in, under 10 minutes, or out.
    public string? MinutesPill => Account.SignedIn && Account.Info is { } info
        ? Account.OutOfMinutes ? "Out of minutes" : info.SecondsLeft < SnartAccount.LowSeconds ? SnartAccount.Left(info.SecondsLeft) + " left" : null
        : null;

    // MARK: Your own voice

    /// The account's own voice stays chosen while Pro has it; otherwise a stock voice speaks.
    void SettleVoice()
    {
        var changed = false;
        if (SnartAccount.SettledVoice(Settings.ElevenVoice, Settings.AccountCloneVoice, Account.Info, Settings.WantsAccountClone) is { } v)
        {
            Log.Debug(ElevenLabsClient.IsStock(v) ? "account: own voice no longer on the plan, back to a stock voice" : "account: Pro again, back to the own voice");
            Settings.ElevenVoice = v;
            changed = true;
        }
        if (Account.Info?.CloneVoiceId is { Length: > 0 } c && c != Settings.AccountCloneVoice) { Settings.AccountCloneVoice = c; changed = true; }
        if (changed) { Settings.Save(); Changed(); }
    }

    /// Uploads the recording (consent ticked) and, once the voice is made, chooses it.
    public async Task<(SnartAccount.Result Result, string? VoiceId)> CreateOwnVoice(OwnVoiceRecording recording, bool consent)
    {
        var r = await recording.Upload(Account, consent);
        if (r.Result == SnartAccount.Result.Created && r.VoiceId is { } id)
        {
            Settings.AccountCloneVoice = id;
            Settings.ElevenVoice = id;
            Settings.WantsAccountClone = true;
            Settings.Save();
            Changed();
            AccountChanged?.Invoke();
        }
        return r;
    }

    /// Deletes it at ElevenLabs and on the account; SettleVoice then picks a stock voice.
    public async Task<bool> DeleteOwnVoice()
    {
        var r = await Account.DeleteClone();
        if (r == SnartAccount.Result.Busy) Toast("Your voice is being deleted", SnartAccount.SayVoiceDelete(r));
        else if (r != SnartAccount.Result.Sent) Toast("Your voice wasn't deleted", SnartAccount.SayVoiceDelete(r));
        return r == SnartAccount.Result.Sent;
    }

    /// Out of minutes at the start: read them again (an hour may have been bought), then start or say so.
    async Task StartAfterRefresh(IAudioSource source)
    {
        await Account.Refresh();
        if (!Account.OutOfMinutes) { StartListening(source); return; }
        Toast("No minutes left this month", Account.Info?.Pro == true ? "Add 30 minutes (€3) to keep going." : "Go Pro for 3 hours a month.", () => _ = Buy(UpgradeItem));
        ShowNotes();
    }

    /// "Delete my account": everything on the server, then signed out here; the user's own keys stay.
    public async Task<bool> DeleteAccount()
    {
        beats.Stop();
        var r = await Account.DeleteAccount();
        if (r == SnartAccount.Result.SignedOut)
        {
            Ling.KeyChanged();
            Changed();
            Toast("Your account wasn't deleted.", "You're signed out. Sign in again to delete it.");
            return false;
        }
        if (r == SnartAccount.Result.Sent)
        {
            Ling.KeyChanged();
            if (Ling.HasKey) _ = Ling.Check();
            Changed();
            Toast("Your Snart account is deleted", "Your voice and subscription are gone too.");
            return true;
        }
        Toast("Your account wasn't deleted.", r == SnartAccount.Result.Busy ? SnartAccount.Say(r) : "Try again in a moment.");
        return false;
    }

    /// The meeting's end on its way to the server: Quit waits for it.
    Task meetingEnding = Task.CompletedTask;

    /// Interpreting started: the first check-in goes now, before any paid call.
    void MeetingStarted()
    {
        endingForMinutes = false;
        if (Account.SignedIn) beats.Start();
    }

    /// Listening stopped (by hand, by itself when idle, or for quitting): the meeting ends on the
    /// server, which gives the unused time back and lets another device start one.
    void MeetingStopped()
    {
        beats.Stop();
        meetingEnding = Account.EndMeeting();
    }

    /// Every 2 s: a meeting opened only for a paid call outside listening (a voice preview, a test
    /// sentence) ends a minute after its last call.
    void EndIdleMeeting()
    {
        if (Listen.Listening || Account.Meeting is null || !meetingEnding.IsCompleted) return;
        if ((DateTime.UtcNow - Account.LastPaidAt).TotalSeconds < 60) return;
        meetingEnding = Account.EndMeeting();
    }

    /// Quitting: the meeting's end gets up to 5 s to reach the server.
    async Task EndMeetingForQuit()
    {
        beats.Stop();
        if (Account.Meeting is not null) meetingEnding = Account.EndMeeting();
        try { await meetingEnding.WaitAsync(TimeSpan.FromSeconds(5)); } catch { }
    }

    /// The minutes are used up: nothing is cut. The sentence being spoken finishes, then the
    /// meeting ends as if the user had ended it, and the bubble and a notification offer more.
    void MinutesUsedUp()
    {
        Changed();
        if (!Listen.Listening || endingForMinutes) return;
        endingForMinutes = true;
        beats.Stop();
        Log.Debug("account: minutes used up, ending the meeting after the current sentence");
        Toast(Account.Info?.Pro == true ? "Your hours are used up." : "Your free minutes are used up.", Account.Info?.Pro == true ? "Add 30 minutes (€3) to keep going." : "Go Pro for 3 hours a month.", () => _ = Buy(UpgradeItem));
        _ = EndWhenQuiet();
    }

    async Task EndWhenQuiet()
    {
        // At most 30 s: a sentence never takes longer to say.
        for (var i = 0; i < 120 && Speak.State is not (SpeakEngine.Phase.Idle or SpeakEngine.Phase.Failed); i++) await Task.Delay(250);
        if (Listen.Listening) await StopListening();
    }
}
