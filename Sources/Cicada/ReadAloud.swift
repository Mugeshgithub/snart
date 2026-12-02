// Copyright 2026 CognivexAI. Apache License 2.0.
import AVFoundation

/// "Read aloud": what the other side said, spoken to you in your language with the Mac's own voice,
/// so you can answer as soon as they stop instead of reading the subtitle first. It plays on the
/// Mac's output (your headphones or speakers), never into the call; the hands-free mic is kept deaf
/// meanwhile (`onSpeaking`), or your own speakers would be heard and sent back to them.
@MainActor
final class ReadAloud: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    /// True while a line is being read; false a moment after the last one ends.
    var onSpeaking: ((Bool) -> Void)?
    /// Lines waiting their turn. A backlog means the reading has fallen behind the call: only the
    /// newest few are kept, an old line read late is worse than one skipped (the subtitle has it).
    private var waiting = 0
    static let maxWaiting = 2

    override init() {
        super.init()
        synth.delegate = self
    }

    /// Reads `text` in `language` (ISO code: "en", "fr", "ta"…), after whatever is being read.
    func read(_ text: String, language: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if waiting >= Self.maxWaiting {
            synth.stopSpeaking(at: .word)
            waiting = 0
        }
        let u = AVSpeechUtterance(string: t)
        u.voice = Self.voice(for: language)
        // A little brisker than the default: the call keeps going while it reads.
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.08
        waiting += 1
        onSpeaking?(true)
        synth.speak(u)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        waiting = 0
        onSpeaking?(false)
    }

    /// The best installed voice for the language: Snart's own locale for it first (en-US, fr-FR,
    /// not whichever accent sorts first), premium over enhanced over the default one.
    static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        let locale = sourceLanguages.first { $0.code == language }?.locale ?? language
        let all = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language + "-") || $0.language == language }
        let home = all.filter { $0.language == locale }
        return (home.isEmpty ? all : home).max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: locale)
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { finished() }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { finished() }

    private nonisolated func finished() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.waiting = max(0, self.waiting - 1)
                if self.waiting == 0, !self.synth.isSpeaking { self.onSpeaking?(false) }
            }
        }
    }
}
