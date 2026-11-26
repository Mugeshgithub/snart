// Copyright 2026 CognivexAI. Apache License 2.0.
import Foundation

/// Disfluent sentences for checking Live mode's "Clean" style on the real service (`liveMeasure`):
/// what must survive translation (numbers, names, a negation), whatever the wording.
enum LiveFixtures {
    struct Cleanup {
        let language: String
        let target: String
        let text: String
        /// Words the translation must keep: numbers and names, which read the same in every language.
        let required: [String]
        /// The sentence says "not": so must the translation.
        let negation: Bool
    }

    static let cleanup: [Cleanup] = [
        Cleanup(language: "en", target: "fr", text: "We, we can, we can deliver the the order on, um, Tuesday, but not before 3 pm, maybe, Sarah.",
                required: ["3", "Sarah"], negation: true),
        Cleanup(language: "fr", target: "en", text: "Alors, euh, on, on ne peut pas livrer avant le 12 mars, enfin, je pense, Paul.",
                required: ["12", "Paul"], negation: true),
        Cleanup(language: "it", target: "en", text: "Allora, noi, noi possiamo pagare 450 euro solo se, ehm, Marco è d'accordo.",
                required: ["450", "Marco"], negation: false),
        Cleanup(language: "de", target: "en", text: "Also, ähm, wir wir liefern nicht am, am Montag, sondern vielleicht am 5. Mai, Anna.",
                required: ["5", "Anna"], negation: true),
        Cleanup(language: "ta", target: "en", text: "நான், நான் நாளைக்கு 10 மணிக்கு வர முடியாது, ரவி.",
                required: ["10", "Ravi"], negation: true),
        Cleanup(language: "ta", target: "en", text: "Enna, naan naan 200 rupees kudukka mudiyadhu, Kumar.",
                required: ["200", "Kumar"], negation: true),
    ]

    static let negations: [String: [String]] = [
        "en": ["not", "n't", "no ", "never", "cannot"], "fr": ["ne ", "n'", "pas", "jamais"], "it": ["non", "mai"],
        "de": ["nicht", "kein", "nie"], "ta": ["இல்லை", "முடியாது", "மாட்ட"],
    ]

    /// Every required word is there, and a "not" when the sentence had one.
    static func keeps(_ output: String, _ required: [String], negations: Bool = false, language: String = "en") -> Bool {
        let lower = output.lowercased()
        guard required.allSatisfy({ lower.contains($0.lowercased()) }) else { return false }
        return !negations || (Self.negations[language] ?? []).contains { lower.contains($0) }
    }

    /// The same word twice in a row ("le le"): what Clean leaves out.
    static func repeatsAWord(_ output: String) -> Bool {
        let w = LivePhraser.split(output).map(LivePhraser.bare).filter { !$0.isEmpty }
        return zip(w, w.dropFirst()).contains { $0 == $1 }
    }
}
