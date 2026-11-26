// Copyright 2026 CognivexAI. Apache License 2.0.
import Foundation
import NaturalLanguage

/// Which of the five languages a stretch of speech is in, and where its translation goes. Scribe's
/// realtime model names the language only when an utterance is committed
/// (`committed_transcript_with_timestamps.language_code`); phrases sent before that are told by
/// their text on this Mac: Tamil script, Tanglish words, then Apple's `NLLanguageRecognizer`
/// limited to the five, with the side's last language as the hint.
enum LiveLanguage {
    static let codes = ["en", "fr", "it", "de", "ta"]

    /// Tamil written in Latin letters (Tanglish): common words that are no English, French, Italian
    /// or German word. Short or ambiguous ones (da, ma, la, po) are left out.
    static let tanglish: Set<String> = [
        "enna", "ennachu", "illa", "illai", "illaiya", "panna", "pannu", "pannunga", "pannalaam", "pannren", "romba",
        "vanakkam", "sollu", "sollunga", "solren", "apdi", "appadi", "inga", "anga", "naan", "neenga", "avanga",
        "seri", "ponga", "vaanga", "theriyum", "theriyala", "venum", "vendam", "irukku", "iruku", "irukken", "nalla",
        "konjam", "ippo", "eppo", "enga", "aana", "aprom", "appuram", "kandippa", "paakalaam", "pesalaam", "varen",
        "poren", "machan", "sapteengala", "saptiya", "puriyudha", "puriyala", "paarunga", "kelunga", "ungalukku",
        "enakku", "namma", "unga", "yenna", "adhu", "idhu", "evlo", "evvalavu", "sollunga", "mudiyum", "mudiyadhu",
    ]

    /// ISO 639-3 or a locale to the app's two-letter code; nil for a language Live mode doesn't speak.
    static func normalized(_ raw: String?) -> String? {
        guard let raw = raw?.lowercased(), !raw.isEmpty else { return nil }
        let map = ["eng": "en", "fra": "fr", "fre": "fr", "ita": "it", "deu": "de", "ger": "de", "tam": "ta"]
        let code = map[raw] ?? String(raw.prefix(2))
        return codes.contains(code) ? code : nil
    }

    /// Tanglish when at least two of its words, or a quarter of the words, are Tamil ones.
    static func isTanglish(_ text: String) -> Bool {
        let words = LivePhraser.split(text).map(LivePhraser.bare)
        guard !words.isEmpty else { return false }
        let hits = words.filter { tanglish.contains($0) }.count
        return hits >= 2 || (hits >= 1 && hits * 4 >= words.count)
    }

    /// The language of `text`, judged on this Mac. `hint`: the side's last language, taken when
    /// the text says too little (a two-word phrase).
    static func guess(_ text: String, hint: String) -> String {
        // Tamil script; or Devanagari, which the realtime model writes spoken Tamil in at times
        // (measured on Tanglish), Hindi not being one of the five.
        if text.unicodeScalars.contains(where: { (0x0B80...0x0BFF).contains($0.value) || (0x0900...0x097F).contains($0.value) }) { return "ta" }
        if isTanglish(text) { return "ta" }
        let r = NLLanguageRecognizer()
        r.languageConstraints = [.english, .french, .italian, .german, .tamil]
        // Every language named: a hint alone gives the others no chance at all.
        r.languageHints = Dictionary(uniqueKeysWithValues: codes.map { (NLLanguage(rawValue: $0), $0 == hint ? 0.6 : 0.1) })
        r.processString(text)
        guard let (lang, p) = r.languageHypotheses(withMaximum: 2).max(by: { $0.value < $1.value }), p >= 0.6,
              let code = normalized(lang.rawValue) else { return hint }
        return code
    }

    /// Scribe's word at the end of an utterance overrides a guess, except that Tanglish heard as
    /// English is still Tamil (Scribe writes it in Latin letters and may call it English).
    static func decided(scribe: String?, text: String, guess: String) -> String {
        if let s = normalized(scribe) {
            if s == "en", isTanglish(text) { return "ta" }
            return s
        }
        return guess
    }

    /// Where a phrase goes, by who said it and what language it is in.
    enum Route: Equatable {
        /// Translate into `to`.
        case translate(to: String)
        /// Already in the reader's or listener's language: shown as it is, never spoken.
        case asIs
    }

    /// Their speech goes into the language you read; yours into the language they last spoke
    /// (or the pair's, before they have said anything). Never translated into itself.
    static func route(spoken: String, mine: Bool, myRead: String, theirs: String) -> Route {
        let target = mine ? theirs : myRead
        return spoken == target ? .asIs : .translate(to: target)
    }

    static func englishName(_ code: String) -> String {
        ["en": "English", "fr": "French", "it": "Italian", "de": "German", "ta": "Tamil"][code] ?? code
    }
}
