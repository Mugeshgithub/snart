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
        let target = LiveLanguage.englishName(to)
        var p = """
        You are a simultaneous interpreter in a live conversation, translating from \(source) into \(LiveLanguage.englishName(to)), one phrase at a time while the speaker goes on.
        Translate only the new phrase. It may be the start or the middle of a sentence: translate it as an unfinished phrase that the next one carries on, without finishing the sentence or adding anything.
        The text comes from speech recognition: Tamil may be written in Tamil, Latin or another script, mixed with English words. Translate every word into \(target), English words too, and never comment on the text.
        Keep fillers and hesitations (um, uh, you know, euh, bah, ben, allora, ähm, enna, apdi), each as the natural filler of \(LiveLanguage.englishName(to)).
        Never drop or change a negation, a hedge (maybe, probably, I think, not sure), a condition (only if, unless), a number, price, date, time or name, a commitment, or the politeness and tone.

        """
        switch style {
        case .clean:
            p += """
            Leave out repeated words and repeated starts: "the the" → "the"; "we, we can, we can deliver" → "we can deliver". When the new phrase starts by repeating the end of the previous phrase (the speaker started again), leave the repeated words out. Change nothing else: a self-correction ("Tuesday, no, Wednesday") is translated as it was said.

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
        p += "Reply with the translation of the new phrase only, on one line: no quotes, no notes, no corrections.\nNew phrase: \(phrase)"
        return p
    }

    static let instruction = "Translate the new phrase."

    /// Clean style, done here rather than asked of the model (measured: Claude Haiku kept "we, we
    /// can" more often than not): a word or run of up to four words said twice in a row keeps its
    /// second saying ("we, we can, we can deliver" → "we can deliver"; "the the" → "the"), and a
    /// phrase that starts by repeating the end of the one before (the speaker started again)
    /// loses the repeat. Fillers stay. A few words that are rightly doubled are left alone.
    static func withoutRepeats(_ phrase: String, after previous: String? = nil) -> String {
        var words = LivePhraser.split(phrase)
        func bare(_ i: Int) -> String { LivePhraser.bare(words[i]) }
        var changed = true
        while changed {
            changed = false
            outer: for k in 1...4 where words.count >= 2 * k {
                for i in 0...(words.count - 2 * k) {
                    let a = (i..<i + k).map(bare), b = (i + k..<i + 2 * k).map(bare)
                    guard a == b, !a.contains(""), !(k == 1 && rightlyDoubled.contains(a[0])) else { continue }
                    words.removeSubrange(i..<i + k)
                    changed = true
                    break outer
                }
            }
        }
        if let previous {
            let before = LivePhraser.split(previous).map(LivePhraser.bare)
            for k in stride(from: min(4, before.count, words.count - 1), through: 1, by: -1) where k > 0 {
                if Array(before.suffix(k)) == (0..<k).map(bare), !(k == 1 && rightlyDoubled.contains(bare(0))) {
                    words.removeFirst(k)
                    break
                }
            }
        }
        return words.joined(separator: " ")
    }

    /// "I know that that is true", "she had had enough", "die, die wir kennen".
    static let rightlyDoubled: Set<String> = ["that", "had", "is", "die", "der", "das", "che", "que"]

    /// A reply that is a remark about the text, not its translation: far longer than the phrase.
    static func isRemark(_ reply: String, phrase: String) -> Bool {
        reply.count > phrase.count * 3 + 30
    }

    /// The reply as spoken text: one line, no quotes or a "Translation:" label.
    static func cleaned(_ reply: String) -> String {
        // The first line only: a model that adds a note does so on a line of its own.
        var s = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if let r = s.range(of: #"\s+(Correction|Note|Remarque)\s*:.*$"#, options: [.regularExpression, .caseInsensitive]) { s.removeSubrange(r) }
        if let r = s.range(of: #"^(translation|traduction|traduzione|übersetzung)\s*:\s*"#, options: [.regularExpression, .caseInsensitive]) {
            s.removeSubrange(r)
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”«» "))
        return s.replacingOccurrences(of: "\n", with: " ")
    }
}
