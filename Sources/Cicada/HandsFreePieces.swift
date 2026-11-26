// Copyright 2026 CognivexAI. Apache License 2.0.
import Foundation

/// A long hands-free answer goes in pieces (`HandsFreeDetector`'s cuts while you are still
/// talking). A piece the on-device recognizer heard ending mid-sentence, with a sentence end
/// near its end, goes up to that sentence end; the rest is carried into the next piece, so the
/// other side never hears half a sentence followed by a silence.
enum PieceText {
    /// What follows the last sentence end may be carried when it is at most this share of the piece.
    static let nearEnd = 0.4

    static let sentenceEnds: Set<Character> = [".", "?", "!", "…", "。", "？", "！"]

    /// The text to send now, and what to carry into the next piece.
    static func split(_ text: String) -> (send: String, carry: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last, !sentenceEnds.contains(last) else { return (t, "") }
        guard let end = t.lastIndex(where: { sentenceEnds.contains($0) }) else { return (t, "") }
        let send = String(t[...end])
        let carry = String(t[t.index(after: end)...]).trimmingCharacters(in: .whitespaces)
        // A sentence end far back: the piece goes whole rather than holding most of it.
        guard Double(carry.count) <= Double(t.count) * nearEnd else { return (t, "") }
        return (send, carry)
    }

    /// The carried words in front of the next piece.
    static func joined(carry: String, _ text: String) -> String {
        carry.isEmpty ? text : text.isEmpty ? carry : carry + " " + text
    }
}

/// "Keep the line alive": while a long hands-free answer is still going and the other side has
/// heard nothing for `gap` seconds since your last translated piece, a short quiet filler in their
/// language, in your voice, says you are still talking. Once per silence. Never in Live mode,
/// whose phrases already keep the voice going.
struct LineKeeper: Equatable {
    static let gap = 2.0

    /// The silence the last filler was played in: the end of the translation before it.
    private(set) var filledAfter: Date?

    /// `turnStart`: your turn began (nil: not talking and nothing left to send). `lastPiece`: when
    /// your last translated piece of the turn finished playing (nil: none yet this turn).
    mutating func shouldFill(now: Date, enabled: Bool, live: Bool, speaking: Bool, turnStart: Date?, lastPiece: Date?) -> Bool {
        guard enabled, !live, !speaking, let turnStart, let lastPiece, lastPiece > turnStart else { return false }
        guard now.timeIntervalSince(lastPiece) >= Self.gap, filledAfter != lastPiece else { return false }
        filledAfter = lastPiece
        return true
    }

    /// The other side's word for "um" (said quietly in your voice).
    static func filler(_ language: String) -> String {
        ["en": "Um…", "fr": "Euh…", "it": "Ehm…", "de": "Ähm…", "ta": "ம்ம்…"][language] ?? "Hmm…"
    }
}
