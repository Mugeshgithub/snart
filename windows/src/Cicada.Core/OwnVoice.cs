// Copyright 2026 CognivexAI. Apache License 2.0.
namespace Cicada;

/// A microphone that records 16 kHz mono 16-bit samples: the PC's real mic in the app
/// (DeviceRecorder), a stand-in in tests, so no test ever opens a microphone.
public interface IMicRecorder
{
    void Start();
    short[] Stop();
    /// 0..1, for the level meter.
    float Level { get; }
    /// Why it couldn't start ("denied", or the device's error); null when recording.
    string? Error { get; }
}

/// "Create your voice" (Pro): the user reads a passage for one to two minutes, listens back, ticks
/// the consent box, and the recording goes to Snart's server, which makes the voice at ElevenLabs.
/// At least 45 s; it stops by itself at 2 min, so the 16 kHz WAV (32 KB a second, about 3.8 MB)
/// fits the server's 4 MB. The recording lives in memory and, for the upload only, in a temp WAV
/// that is deleted right after. A recording with no sound in it is never sent.
public sealed class OwnVoiceRecording(Func<IMicRecorder?> mic, Func<DateTime>? now = null)
{
    public const double MinSeconds = 45, MaxSeconds = 120;
    /// Loudest sample below this (about -40 dBFS) is a silent recording: a muted or wrong mic.
    public const short SilentPeak = 330;

    /// About 70 s read aloud (the Mac's CloneVoiceView.reading, word for word): plain talk with
    /// questions, numbers and a change of mood, so the voice learns more than one tone.
    public const string Passage =
        "Hi, it's me. I'm recording this so Snart can learn how I sound, so I'll read at my normal pace, " +
        "the way I talk on a call with a friend or a colleague.\n\n" +
        "This morning I made coffee, checked my messages, and realised I had forgotten to water the plants " +
        "again. They have survived worse, so I'm not too worried.\n\n" +
        "Have you ever tried to explain a simple idea and ended up telling a long story instead? I do that " +
        "all the time. Sometimes the story is better than the idea.\n\n" +
        "Numbers are tricky to say clearly: three, fifteen, forty-two, and one hundred and eight. Dates too, " +
        "like the second of March or the twenty-first of October.\n\n" +
        "Are we meeting at ten? We're meeting at ten. Really? That's great news!\n\n" +
        "When I'm happy, my voice goes up a little. When I'm thinking, I slow down and pause. Thanks for " +
        "listening. That's the end of my reading.";

    public enum Phase { Idle, Recording, Recorded, Uploading, Done, Failed }

    readonly Func<DateTime> now = now ?? (() => DateTime.UtcNow);
    IMicRecorder? recorder;
    DateTime started;

    public Phase State { get; private set; }
    public double Seconds { get; private set; }
    /// The recording as a WAV, once stopped.
    public byte[]? Wav { get; private set; }
    /// Why the last step failed, in a sentence.
    public string? Problem { get; private set; }
    /// The temp file of the last upload (already deleted): tests check it is gone.
    public string? LastTempFile { get; private set; }

    public float Level => recorder?.Level ?? 0;
    public bool LongEnough => Wav is not null && Seconds >= MinSeconds;
    /// Nothing but silence came in (the Mac's "No sound from the microphone").
    public bool Silent { get; private set; }
    /// Upload is offered once the box is ticked and the reading is long enough.
    public bool CanUpload(bool consent) => consent && LongEnough && !Silent && State is Phase.Recorded or Phase.Failed;

    /// Starts (or restarts) recording. False when there is no microphone or it wouldn't open.
    public bool Start()
    {
        Discard();
        Problem = null;
        var r = mic();
        if (r is null) { Fail("No microphone found. Plug one in and try again."); return false; }
        r.Start();
        if (r.Error is { } err)
        {
            Fail(err == "denied" ? "Snart can't use the microphone. Allow it in Settings › Privacy & security › Microphone." : "The microphone didn't start. Check it in Settings › System › Sound.");
            return false;
        }
        recorder = r;
        started = now();
        Seconds = 0;
        State = Phase.Recording;
        return true;
    }

    /// On the window's timer. True when it stopped by itself at 2 minutes.
    public bool Tick()
    {
        if (State != Phase.Recording) return false;
        Seconds = Math.Min(MaxSeconds, (now() - started).TotalSeconds);
        if (Seconds < MaxSeconds) return false;
        Stop();
        return true;
    }

    public void Stop()
    {
        if (State != Phase.Recording || recorder is null) return;
        var pcm = recorder.Stop();
        recorder = null;
        // Never more than 2 minutes, whatever the device handed back.
        var max = (int)(MaxSeconds * Segmenter.Rate);
        if (pcm.Length > max) pcm = pcm[..max];
        Wav = Cicada.Wav.Bytes(pcm);
        Seconds = pcm.Length / (double)Segmenter.Rate;
        State = Phase.Recorded;
        var peak = 0;
        foreach (var x in pcm) { var a = Math.Abs((int)x); if (a > peak) peak = a; }
        Silent = peak < SilentPeak;
        Problem = Silent ? SnartAccount.Say(SnartAccount.Result.Silent)
            : Seconds < MinSeconds ? $"That was {(int)Seconds} s. Read for at least {(int)MinSeconds} s, then stop." : null;
    }

    /// Re-record, or the window closed: the recording is dropped.
    public void Discard()
    {
        if (recorder is not null) { try { recorder.Stop(); } catch { } recorder = null; }
        Wav = null;
        Seconds = 0;
        Silent = false;
        State = Phase.Idle;
    }

    /// Sends the recording through a temp WAV, deleted whatever happens.
    public async Task<(SnartAccount.Result Result, string? VoiceId)> Upload(SnartAccount account, bool consent, CancellationToken cancel = default)
    {
        if (!consent) return (SnartAccount.Result.NeedsConsent, null);
        if (Silent) return (SnartAccount.Result.Silent, null);
        if (!LongEnough || Wav is null) return (SnartAccount.Result.TooShort, null);
        var path = Path.Combine(Path.GetTempPath(), "snart-voice-" + Guid.NewGuid().ToString("N") + ".wav");
        LastTempFile = path;
        State = Phase.Uploading;
        Problem = null;
        try
        {
            await File.WriteAllBytesAsync(path, Wav, cancel);
            var r = await account.CreateClone(path, consent, cancel);
            if (r.Result == SnartAccount.Result.Created)
            {
                // Uploaded: the recording isn't kept on this PC, not even in memory.
                Wav = null;
                State = Phase.Done;
            }
            else
            {
                State = Phase.Failed;
                Problem = r.Result is SnartAccount.Result.Offline ? "Can't reach Snart. No voice was made, nothing was charged."
                    : r.Result is SnartAccount.Result.Failed or SnartAccount.Result.SignedOut or SnartAccount.Result.UsedUp ? "That didn't work. No voice was made, nothing was charged."
                    : SnartAccount.Say(r.Result);
            }
            return r;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            State = Phase.Failed;
            Problem = SnartAccount.Say(SnartAccount.Result.Failed);
            return (SnartAccount.Result.Failed, null);
        }
        finally
        {
            try { File.Delete(path); } catch { }
        }
    }

    void Fail(string why) { Problem = why; State = Phase.Failed; }
}
