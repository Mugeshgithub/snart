// Copyright 2026 CognivexAI. Apache License 2.0.
import Testing
@testable import Cicada

/// In person: the translation is said on this Mac's own output, never into a virtual mic.
@MainActor
struct SpeakOutLoudTests {
    @Test func outLoudSpeaksOnARealOutput() {
        let settings = AppSettings()
        let before = settings.speakOutput
        defer { settings.speakOutput = before }
        let engine = SpeakEngine(settings: settings, voiceMic: VoiceMic())
        settings.speakOutput = ""
        #expect(!engine.outLoud)
        settings.speakOutput = SpeakEngine.outLoudChoice
        #expect(engine.outLoud)
        if let d = engine.outputDevice() { #expect(!d.isVirtualMic) }
    }
}
