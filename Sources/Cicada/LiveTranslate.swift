// Copyright 2026 CognivexAI. Apache License 2.0.
import Foundation

/// How Live mode words a translation: "Clean" (the default) leaves out only repeated words and
/// repeated starts; "Word for word" keeps everything but pure noise. Both keep fillers, each as
/// the natural filler of the other language, and translate a self-correction as it was said.
enum SpeechStyle: String, CaseIterable {
    case clean, verbatim

    var title: String { self == .clean ? "Clean" : "Word for word" }
    var detail: String {
        self == .clean ? "Leaves out repeated words and false starts; keeps everything else, fillers too"
            : "Everything as it was said"
    }
}

/// One phrase's translation request, in the prompt the AI service gets (Claude Haiku through the
/// user's own service or Snart's). The phrase goes with the last few phrases and their
/// translations, so it reads on from them; the cleanup is in the same request, adding no wait.
enum LiveTranslate {
    /// Earlier phrases sent along for context.
    static let context = 3

    static func prompt(phrase: String, from: String, to: String, style: SpeechStyle,
                       earlier: [(source: String, translation: String)], tanglish: Bool = false) -> String {
        let source = from == "ta" && tanglish ? "Tamil (written in Latin letters, mixed with English: Tanglish)" : LiveLanguage.englishName(from)
        var p = """
        You are a simultaneous interpreter in a live conversation, translating from \(source) into \(LiveLanguage.englishName(to)), one phrase at a time while the speaker goes on.
        Translate only the new phrase. It may be the start or the middle of a sentence: translate it as an unfinished phrase that the next one carries on, without finishing the sentence or adding anything.
        Keep fillers and hesitations (um, uh, you know, euh, bah, ben, allora, ähm, enna, apdi), each as the natural filler of \(LiveLanguage.englishName(to)).
        Never drop or change a negation, a hedge (maybe, probably, I think, not sure), a condition (only if, unless), a number, price, date, time or name, a commitment, or the politeness and tone.

        """
        switch style {
        case .clean:
            p += """
            Leave out only repeated words and repeated starts ("the the" → "the"; "we, we can, we can deliver" → "we can deliver"). Change nothing else: a self-correction ("Tuesday, no, Wednesday") is translated as it was said.

            """
        case .verbatim:
            p += """
            Translate everything as it was said, repetitions and false starts too; leave out only pure noise.

            """
        }
        let recent = earlier.suffix(context)
        if !recent.isEmpty {
            p += "Earlier phrases, already translated (context only, do not translate again):\n"
            p += recent.map { "- \($0.source) → \($0.translation)" }.joined(separator: "\n") + "\n"
        }
        p += "Reply with the translation of the new phrase only: no quotes, no notes.\nNew phrase: \(phrase)"
        return p
    }

    static let instruction = "Translate the new phrase."

    /// The reply as spoken text: one line, no quotes or a "Translation:" label.
    static func cleaned(_ reply: String) -> String {
        var s = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: #"^(translation|traduction|traduzione|übersetzung)\s*:\s*"#, options: [.regularExpression, .caseInsensitive]) {
            s.removeSubrange(r)
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”«» "))
        return s.replacingOccurrences(of: "\n", with: " ")
    }
}
