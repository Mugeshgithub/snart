// Copyright 2026 CognivexAI. Apache License 2.0.
import Foundation

/// Live mode's voice into the call: `SpeakEngine`'s voice output, one stream for the meeting.
@MainActor
final class SpeakLiveSink: LiveAudioSink {
    private let speak: SpeakEngine
    private var cont: AsyncThrowingStream<Data, Error>.Continuation?

    init(speak: SpeakEngine) { self.speak = speak }

    func play(_ pcm: Data) {
        if cont == nil { cont = speak.playLive() }
        cont?.yield(pcm)
    }

    var queuedSeconds: Double { speak.queuedVoiceSeconds }

    func finish() {
        cont?.finish()
        cont = nil
    }
}

/// Live mode in the app: while a meeting is listened to, the call's audio and your echo-cancelled
/// mic each go to a `LiveSide`; their translations show in the bubble, yours are spoken into the
/// call. With your own ElevenLabs key only, for now (Snart accounts need the server to hand out
/// single-use tokens). The rest of the meeting (record, notes) goes on as before.
extension AppModel {
    /// Live mode can run: the setting is on, and the user's own ElevenLabs key is here.
    var liveAvailable: Bool { settings.liveMode && !SnartAccount.routes && ElevenLabs.key != nil }

    func startLive() {
        guard liveAvailable, liveThem == nil else { return }
        let connector = OwnKeyConnector(key: { ElevenLabs.key })
        let ling = ling
        func side(_ mine: Bool) -> LiveSide {
            let s = LiveSide(mine: mine, connector: connector) { prompt in
                try await ling.chat(content: prompt, instruction: LiveTranslate.instruction, priority: mine ? .speak : .translate,
                                    maxTokens: 300, timeout: 8, role: mine ? "live-mine" : "live-theirs")
            }
            s.myRead = { [weak self] in self?.myCode ?? "en" }
            s.style = { [weak self] in SpeechStyle(rawValue: self?.settings.speechStyle ?? "") ?? .clean }
            return s
        }
        let them = side(false)
        let me = side(true)
        them.theirs = { [weak self] in self?.theirCode ?? "fr" }
        // You are translated into the language they last spoke, else the pair's.
        me.theirs = { [weak self, weak them] in them?.lastLanguage ?? self?.theirCode ?? "fr" }
        if settings.speakEnabled, let voice = ElevenLabs.voice {
            me.voice = LiveVoice(connector: connector, sink: SpeakLiveSink(speak: speak), voiceID: voice, model: ElevenLabs.model)
        }
        them.onEvent = { [weak self] e, _ in self?.liveTheirs(e) }
        me.onEvent = { [weak self] e, _ in self?.liveYours(e) }
        me.voice?.onEvent = { e, _ in if case .failed(let why) = e { debugLog("live: \(why)") } }
        liveThem = them
        liveMe = me
        them.start()
        me.start()
        listen.router.setLiveTap { samples in Task { @MainActor [weak them] in them?.feed(samples) } }
        speak.liveMic = { samples in Task { @MainActor [weak me] in me?.feed(samples) } }
        speak.handsFree = settings.speakEnabled && !settings.hearsRoom
        speak.refreshHandsFree()
        liveOn = true
        liveCaption = LiveDraft()
        liveMine = ""
        debugLog("live: on")
    }

    func stopLive() {
        guard liveThem != nil || liveMe != nil else { return }
        listen.router.setLiveTap(nil)
        speak.liveMic = nil
        liveThem?.stop()
        liveMe?.stop()
        liveThem = nil
        liveMe = nil
        liveOn = false
        speak.handsFree = settings.speakHandsFree && settings.speakEnabled && !settings.hearsRoom && running
        speak.refreshHandsFree()
        debugLog("live: off")
    }

    /// The setting changed during a meeting: on or off from now.
    func watchLiveSetting() {
        liveSetting = settings.$liveMode.dropFirst().sink { [weak self] on in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.running else { return }
                    if on { self.startLive() } else { self.stopLive() }
                }
            }
        }
    }

    private func liveTheirs(_ e: LiveEvent) {
        switch e {
        case .partial(let text):
            if liveCaptionDone { liveCaption = LiveDraft(); liveCaptionDone = false }
            liveCaption.src = text
        case .translated(let source, let t, _, _):
            let piece = t ?? source
            liveCaption.dst = liveCaption.dst.isEmpty ? piece : liveCaption.dst + " " + piece
        case .committed(let text, _):
            liveCaption.src = text
            liveCaptionDone = true
        case .failed(let why): debugLog("live theirs: \(why)")
        default: break
        }
    }

    private func liveYours(_ e: LiveEvent) {
        switch e {
        case .translated(_, let t?, _, _): liveMine = t
        case .failed(let why): debugLog("live yours: \(why)")
        default: break
        }
    }
}
