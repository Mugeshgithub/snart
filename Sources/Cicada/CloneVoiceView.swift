// Copyright 2026 CognivexAI. Apache License 2.0.
import AppKit
import AVFoundation
import SwiftUI

/// The upload of a recording: sent once, a calm line if it fails (no voice made, nothing charged).
@MainActor
final class CloneUpload: ObservableObject {
    enum Phase: Equatable { case idle, uploading(Date), done, failed(String) }
    @Published var phase: Phase = .idle

    var busy: Bool { if case .uploading = phase { return true } else { return false } }

    func run(_ recorder: CloneRecorder, account: SnartAccount) async {
        guard !busy, let url = recorder.url, let audio = try? Data(contentsOf: url) else {
            phase = .failed("The recording is gone. Record again.")
            return
        }
        phase = .uploading(Date())
        if let failure = await account.createClone(audio: audio) {
            phase = .failed(Self.say(failure))
            return
        }
        // Uploaded: the recording isn't kept on this Mac.
        recorder.discard()
        phase = .done
    }

    static func say(_ failure: SnartAPI.Failure) -> String {
        switch failure {
        case .needsPro: "Your own voice comes with Pro. No voice was made."
        case .freeClonesFull: "Too many free voices right now. Try again tomorrow, or go Pro. Nothing was charged."
        case .needsConsent: "Tick the box first. No voice was made."
        case .badRequest: "That recording is empty. Record again. Nothing was charged."
        case .tooLarge: "That recording is over 4 MB. Record a shorter one. Nothing was charged."
        case .tooMany: "That's the most voices for today. Try again tomorrow. Nothing was charged."
        case .busy: "Your voice is already being made. Wait a moment, then look again."
        case .upstream, .serviceFailed: "ElevenLabs couldn't make your voice this time. Nothing was charged. Try again."
        case .cloneFailed: "ElevenLabs couldn't make your voice this time. Nothing was charged. Try again."
        case .network: "Can't reach Snart. No voice was made, nothing was charged."
        default: "That didn't work. No voice was made, nothing was charged."
        }
    }
}

/// The sheet with its own recorder on the real microphone.
struct CloneVoiceSheet: View {
    @ObservedObject var model: AppModel
    @StateObject private var recorder: CloneRecorder
    @StateObject private var upload = CloneUpload()
    let close: () -> Void

    init(model: AppModel, close: @escaping () -> Void) {
        self.model = model
        self.close = close
        _recorder = StateObject(wrappedValue: CloneRecorder(source: MicCloneSource { [weak model] in model?.systemMic.recordingDevice }))
    }

    var body: some View {
        CloneVoiceView(model: model, account: model.account, recorder: recorder, upload: upload, close: close)
    }
}

/// "Create your voice": read a short text aloud, listen back, agree, upload. In the calm style of
/// the setup window: one card, thin borders, one grey line at a time.
struct CloneVoiceView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var account: SnartAccount
    @ObservedObject var recorder: CloneRecorder
    @ObservedObject var upload: CloneUpload
    @State var consent = false
    let close: () -> Void
    @State private var player: AVAudioPlayer?
    @State private var playing = false

    static let privacy = Support.privacy
    private static let red = Color(red: 0.89, green: 0.33, blue: 0.31)

    /// About 70 s read aloud: plain talk with questions, numbers and a change of mood, so the voice
    /// learns more than one tone.
    static let reading = """
    Hi, it's me. I'm recording this so Snart can learn how I sound, so I'll read at my normal pace, \
    the way I talk on a call with a friend or a colleague.

    This morning I made coffee, checked my messages, and realised I had forgotten to water the plants \
    again. They have survived worse, so I'm not too worried.

    Have you ever tried to explain a simple idea and ended up telling a long story instead? I do that \
    all the time. Sometimes the story is better than the idea.

    Numbers are tricky to say clearly: three, fifteen, forty-two, and one hundred and eight. Dates too, \
    like the second of March or the twenty-first of October.

    Are we meeting at ten? We're meeting at ten. Really? That's great news!

    When I'm happy, my voice goes up a little. When I'm thinking, I slow down and pause. Thanks for \
    listening. That's the end of my reading.
    """

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if upload.phase == .done { done } else { recording }
            footer
        }
        .padding(24)
        .frame(width: 520, alignment: .leading)
        .foregroundStyle(Palette.ink)
        .onDisappear { stopPlaying() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: upload.phase == .done ? "Your voice is ready" : "Create your voice").font(.system(size: 18, weight: .bold))
            Text(verbatim: upload.phase == .done
                 ? (account.plan == .pro ? "From now on they hear you in your own voice." : "Saved for 7 days. Go Pro and they hear you in it on calls.")
                 : "Somewhere quiet, read this aloud at your normal pace. About a minute is right.")
                .font(.system(size: 12)).foregroundStyle(Palette.secondary)
        }
    }

    // MARK: Recording

    private var recording: some View {
        VStack(alignment: .leading, spacing: 14) {
            // All of it in sight: nobody should have to scroll while reading aloud.
            Text(verbatim: Self.reading).font(.system(size: 13)).lineSpacing(3)
                .foregroundStyle(recorder.phase == .recording ? Palette.ink : Palette.ink.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.7)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.ink.opacity(0.08), lineWidth: 0.6))
            if upload.busy { uploading } else { recordRow }
            consentRow
        }
    }

    private var recordRow: some View {
        HStack(spacing: 14) {
            Button { recorder.phase == .recording ? recorder.stop() : startRecording() } label: {
                ZStack {
                    Circle().fill(Color.white).frame(width: 48, height: 48)
                        .overlay(Circle().strokeBorder(Palette.ink.opacity(0.1), lineWidth: 0.6))
                    if recorder.phase == .recording {
                        RoundedRectangle(cornerRadius: 4).fill(Self.red).frame(width: 16, height: 16)
                    } else {
                        Circle().fill(Self.red).frame(width: 20, height: 20)
                    }
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(recorder.phase == .recording ? "Stop" : "Record")
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: Self.clock(recorder.seconds)).font(.system(size: 20, weight: .semibold).monospacedDigit())
                    Text(verbatim: timerNote).font(.system(size: 11)).foregroundStyle(Palette.tertiary)
                }
                levelBar
            }
            Spacer(minLength: 8)
            if recorder.phase == .ready {
                SoftButton(playing ? "Stop" : "Play") { playing ? stopPlaying() : play() }
                SoftButton("Re-record") { stopPlaying(); startRecording() }
            }
        }
    }

    private var timerNote: String {
        switch recorder.phase {
        case .recording: CloneRecorder.longEnough(recorder.seconds) ? "Stop when you finish, or keep going" : "at least 0:45"
        case .ready: "recorded"
        default: "Press to record, at least 0:45"
        }
    }

    /// A thin bar: how loud the mic hears you while recording.
    private var levelBar: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.ink.opacity(0.07))
                Capsule().fill(Palette.ok.opacity(0.8))
                    .frame(width: max(0, g.size.width * CGFloat(recorder.phase == .recording ? recorder.level : 0)))
                    .animation(.easeOut(duration: 0.1), value: recorder.level)
            }
        }
        .frame(width: 160, height: 4)
    }

    private var uploading: some View {
        let started: Date = { if case .uploading(let d) = upload.phase { return d } else { return Date() } }()
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Making your voice… about 30 seconds").font(.system(size: 13))
            TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                // Most of the wait is ElevenLabs making the voice: time, not bytes, is the honest measure.
                let done = min(0.95, ctx.date.timeIntervalSince(started) / 30)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.ink.opacity(0.07))
                        Capsule().fill(Palette.brand).frame(width: g.size.width * done)
                    }
                }
                .frame(height: 4)
            }
        }
        .frame(minHeight: 48)
    }

    private var consentRow: some View {
        HStack(alignment: .top, spacing: 8) {
            Button { consent.toggle() } label: {
                Image(systemName: consent ? "checkmark.square.fill" : "square").font(.system(size: 14))
                    .foregroundStyle(consent ? Palette.brand : Palette.secondary)
            }
            .buttonStyle(.plain)
            .disabled(upload.busy)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "This is my own voice, I'm 18 or older, and I agree that Snart sends this recording to ElevenLabs to make my voice.")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    .onTapGesture { if !upload.busy { consent.toggle() } }
                Button { NSWorkspace.shared.open(Self.privacy) } label: {
                    Text(verbatim: "Privacy").font(.system(size: 11)).foregroundStyle(Palette.secondary).underline()
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Done

    private var done: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 28)).foregroundStyle(Palette.ok)
            Text(verbatim: account.plan == .pro ? "Your voice is chosen for every language." : "Hear it free. To use it on calls, go Pro.")
                .font(.system(size: 13))
            Spacer()
            SoftButton(model.previewing == "own" ? L("播放中…") : "Hear it") {
                model.previewOwnVoice(language: model.theirCode)
            }
            .disabled(model.previewing != nil)
            if account.plan != .pro {
                SoftButton("Go Pro", dark: true) { account.checkout(.pro) }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.7)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.ink.opacity(0.08), lineWidth: 0.6))
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Text(verbatim: statusLine ?? "").font(.system(size: 11.5))
                .foregroundStyle(Palette.warn).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if upload.phase == .done {
                SoftButton("Done", dark: true) { finish() }
            } else {
                Button("Cancel") { finish() }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                    .disabled(upload.busy)
                let ready = consent && recorder.canUpload && !upload.busy
                SoftButton("Upload", dark: true) {
                    stopPlaying()
                    Task { await upload.run(recorder, account: account) }
                }
                .disabled(!ready).opacity(ready ? 1 : 0.45)
            }
        }
    }

    private var statusLine: String? {
        if case .failed(let line) = upload.phase { return line }
        if case .failed(let line) = recorder.phase { return line }
        return nil
    }

    private func startRecording() {
        if case .failed = upload.phase { upload.phase = .idle }
        recorder.start()
    }

    private func finish() {
        stopPlaying()
        recorder.discard()
        close()
    }

    private func play() {
        guard let url = recorder.url, let p = try? AVAudioPlayer(contentsOf: url) else { return }
        player = p
        p.play()
        playing = true
        let length = p.duration
        Task {
            try? await Task.sleep(for: .seconds(length))
            if player === p { playing = false }
        }
    }

    private func stopPlaying() {
        player?.stop()
        player = nil
        playing = false
    }

    static func clock(_ s: Double) -> String {
        let t = Int(s)
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// "Delete my voice": erased at Snart and ElevenLabs (the right to erase), a stock voice after.
struct DeleteVoiceView: View {
    @ObservedObject var account: SnartAccount
    let close: () -> Void
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "Delete your voice?").font(.system(size: 18, weight: .bold))
            Text(verbatim: "This deletes your voice from Snart and ElevenLabs. You can record a new one any time.")
                .font(.system(size: 12.5)).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Text(verbatim: problem ?? "").font(.system(size: 11.5)).foregroundStyle(Palette.warn).lineLimit(2)
                Spacer(minLength: 8)
                Button("Cancel") { close() }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                    .keyboardShortcut(.cancelAction)
                Button {
                    busy = true
                    problem = nil
                    Task {
                        let failure = await account.deleteClone()
                        busy = false
                        if failure == nil { close() } else { problem = "Your voice wasn't deleted. Try again in a moment." }
                    }
                } label: {
                    Text(verbatim: busy ? "Deleting…" : "Delete my voice").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).frame(height: 28)
                        .background(Capsule().fill(Palette.warn))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(busy)
            }
        }
        .padding(24)
        .frame(width: 420, alignment: .leading)
        .foregroundStyle(Palette.ink)
    }
}
