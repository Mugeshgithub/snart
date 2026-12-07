import Foundation

/// What you say, tidied before it is translated, the way a dictation app tidies it: hesitation
/// sounds, stutters and words said twice by accident go; nothing else changes. Done here, in no
/// time, so it holds whichever translator answers first (Google keeps every "um" otherwise).
/// Self-corrections ("Tuesday, no, Wednesday") need understanding: the AI's prompt asks for those.
enum SpokenCleanup {
    /// Sounds that are only hesitation, per language. Only whole words, and never one that is also a
    /// word there: "er" is German for "he", "um" a German preposition, "eh" means something in Italian.
    static let fillers: [String: Set<String>] = [
        "en": ["um", "umm", "ummm", "uh", "uhh", "uhm", "erm", "er", "err", "hmm", "hmmm", "mm", "mmm"],
        "fr": ["euh", "euhh", "heu", "hum", "hmm", "mmm"],
        "de": ["äh", "ähm", "öh", "öhm", "hm", "hmm", "mmm"],
        "it": ["ehm", "uhm", "mmm", "hmm"],
        "es": ["ehm", "emm", "mmm", "hmm"],
        "vi": ["ừm", "ờm", "ừ m", "hmm", "mmm"],
    ]
    /// Safe in any language, for a source that isn't known.
    static let anyFillers: Set<String> = ["uhm", "ehm", "hmm", "hmmm", "mmm"]

    /// Words said twice on purpose ("very very good", "no no no", "bye bye"): their repeats stay,
    /// they carry the feeling.
    static let meantTwice: Set<String> = [
        "very", "really", "so", "no", "not", "yes", "yeah", "yay", "bye", "ha", "haha", "oh", "wow", "much", "more", "never",
        "please", "come", "go", "now", "fast", "quick", "slowly", "again", "well", "okay", "ok", "hey", "thank", "thanks",
        "non", "oui", "très", "si", "sì", "nein", "ja", "sehr", "molto", "piano", "pronto", "muy", "không", "rất", "vâng",
    ]

    static func clean(_ text: String, language: String) -> String {
        let code = String(language.prefix(2)).lowercased()
        let filler = fillers[code] ?? anyFillers
        var words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)

        // Hesitation sounds, with the comma that often follows ("um, I think" → "I think").
        words = words.filter { !filler.contains(bare($0)) || bare($0).isEmpty }

        // A cut-off start of the next word: "I w- want" → "I want".
        words = words.enumerated().filter { i, w in
            guard w.hasSuffix("-"), w.count <= 5, i + 1 < words.count else { return true }
            let stem = bare(w)
            return stem.isEmpty || !bare(words[i + 1]).hasPrefix(stem)
        }.map(\.element)

        // The same one to three words again straight away: "I I I want", "we can we can go".
        var out: [String] = []
        for w in words {
            out.append(w)
            for n in 1...3 where out.count >= 2 * n {
                let a = out[(out.count - 2 * n)..<(out.count - n)].map(bare)
                let b = out[(out.count - n)...].map(bare)
                guard a == b, !a.contains(""), !(n == 1 && meantTwice.contains(a[0])) else { continue }
                // Keep the second copy's punctuation ("so, so." ends with the full stop).
                out.removeSubrange((out.count - 2 * n)..<(out.count - n))
                break
            }
        }
        var s = out.joined(separator: " ")
        // The commas the sounds leave behind.
        while let r = s.range(of: ", ,") { s.replaceSubrange(r, with: ",") }
        s = s.replacingOccurrences(of: " ,", with: ",")
        while s.hasPrefix(",") || s.hasPrefix(" ") { s.removeFirst() }
        if s.isEmpty { return text }
        // A sentence that started with "Um, so" starts with a capital again.
        if let f = text.first, f.isUppercase, let g = s.first, g.isLowercase {
            s = g.uppercased() + s.dropFirst()
        }
        return s
    }

    /// A word lowercased without the punctuation around it.
    private static func bare(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols)).replacingOccurrences(of: "-", with: "")
    }

    /// For the AI's prompt: what a good interpreter does with live speech.
    static let rule = """

    The text is live speech. Say it the way a good interpreter would: leave out hesitation sounds (um, uh, like, \
    you know), stutters, words said twice by accident and false starts. When the speaker corrects themselves \
    ("Tuesday, no, Wednesday"), keep only what they meant; if it isn't clear which they meant, keep both. \
    Never drop or change a "not", "never" or "no", a number, a name, a date or an amount. Keep the feeling: \
    excitement, warmth, sarcasm, jokes, emphasis said twice on purpose, and hesitation that means something \
    (doubt, reluctance) as the target language's own "well…" or "I guess", with the punctuation that carries it \
    (! ? …). Keep the speaker's register and length; never add, summarize, explain or make it more formal. \
    When unsure whether something is filler, keep it.
    """
}
