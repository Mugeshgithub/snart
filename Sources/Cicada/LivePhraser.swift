// Copyright 2026 CognivexAI. Apache License 2.0.
import Foundation

/// Live mode's phrasing: cuts a speaker's running transcript into phrases to translate while they
/// are still talking, like a simultaneous interpreter. A phrase ends at punctuation, before a
/// conjunction, after `maxWords`, or after a pause; the newest `waitK` words of a partial
/// transcript are held back (wait-k) because the recognizer still changes them.
struct LivePhraser {
    /// Words of a partial transcript held back: the recognizer rewrites the last word or two.
    static let waitK = 2
    /// A phrase never runs longer than this before it is sent.
    static let maxWords = 5
    /// A comma or a conjunction ends a phrase only once it has this many words ("So," alone isn't one).
    static let minWords = 3
    /// Quiet this long and what is left is sent, whatever its length.
    static let pause = 1.5

    /// Phrase-joining words in the five languages: a phrase ends before them.
    static let conjunctions: Set<String> = [
        "and", "but", "so", "because", "then", "or", "which", "that's", "although",
        "et", "mais", "donc", "parce", "puis", "alors", "ou", "car",
        "e", "ma", "quindi", "perché", "poi", "allora", "oppure",
        "und", "aber", "also", "weil", "dann", "oder", "denn",
        "aana", "aprom", "appuram", "athanaala", "ஆனால்", "அப்புறம்",
    ]

    private(set) var words: [String] = []
    /// Words of the current utterance already sent as phrases.
    private(set) var emitted = 0
    private(set) var lastChange = Date.distantPast

    /// A new partial transcript of the utterance: the phrases now ready, in order.
    mutating func partial(_ text: String, at now: Date) -> [String] {
        let next = Self.split(text)
        if next != words { lastChange = now }
        // The recognizer may shorten a partial: what was sent stays sent.
        words = next
        return take(upTo: words.count - Self.waitK, final: false)
    }

    /// The utterance is finished (committed): whatever is left, as one last phrase.
    mutating func committed(_ text: String) -> [String] {
        words = Self.split(text)
        // Final words: phrased at their boundaries with nothing held back, the rest as the last one.
        var out = take(upTo: words.count, final: true)
        if emitted < words.count { out.append(words[emitted...].joined(separator: " ")) }
        reset()
        return out
    }

    /// The clock moved on: after a pause, the words held back go too.
    mutating func tick(now: Date) -> [String] {
        guard emitted < words.count, now.timeIntervalSince(lastChange) >= Self.pause else { return [] }
        let rest = words[emitted...].joined(separator: " ")
        emitted = words.count
        return [rest]
    }

    mutating func reset() {
        words = []
        emitted = 0
        lastChange = .distantPast
    }

    /// Phrases among `words[emitted..<end]`, each ending at a boundary.
    private mutating func take(upTo end: Int, final: Bool) -> [String] {
        var out: [String] = []
        var i = emitted
        while i < end {
            if Self.endsPhrase(words, at: i, from: emitted) {
                out.append(words[emitted...i].joined(separator: " "))
                emitted = i + 1
            }
            i += 1
        }
        return out
    }

    /// Whether the phrase that started at `from` ends with word `i`.
    static func endsPhrase(_ words: [String], at i: Int, from: Int) -> Bool {
        let count = i - from + 1
        let w = words[i]
        if let last = w.last, ".?!…。？！".contains(last) { return true }
        if count >= maxWords { return true }
        guard count >= minWords else { return false }
        if let last = w.last, ",;:，".contains(last) { return true }
        if i + 1 < words.count, conjunctions.contains(bare(words[i + 1])) { return true }
        return false
    }

    static func split(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    static func bare(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }
}
