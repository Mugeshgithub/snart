import Foundation
import Testing
@testable import Cicada

/// A long hands-free answer: where it is cut, what each piece says, and the filler that keeps the
/// other side from taking a silence for the end of your turn.
@Suite struct HandsFreePiecesTests {
    private static let block = 170.0 / 16000

    private func feed(_ d: inout HandsFreeDetector, _ rms: Float, _ seconds: Double, clock: inout Double) -> [(HandsFreeDetector.Event, Double)] {
        var out: [(HandsFreeDetector.Event, Double)] = []
        for _ in 0..<Int((seconds / Self.block).rounded()) {
            let e = d.feed(rms: rms, seconds: Self.block)
            clock += Self.block
            if e != .none { out.append((e, clock)) }
        }
        return out
    }

    @Test func aBreathIsNotTheEndOfTheTurn() {
        #expect(HandsFreeDetector.Tuning.standard.hangover == 1.6)
        var d = HandsFreeDetector(), t = 0.0
        _ = feed(&d, 0.0005, 3, clock: &t)
        var events: [HandsFreeDetector.Event] = []
        // Phrases with 0.7 s and 1.2 s pauses between them: what 0.7 s used to cut at.
        for pause in [0.7, 1.2, 0.7, 1.2] {
            events += feed(&d, 0.05, 1.5, clock: &t).map(\.0)
            events += feed(&d, 0.0005, pause, clock: &t).map(\.0)
        }
        #expect(events.filter(\.bounds) == [.began])
        let end = feed(&d, 0.0005, 1.0, clock: &t).map(\.0)
        #expect(end.filter(\.bounds) == [.ended(cut: false)])
        // Short (0.8 s) still ends at a breath.
        var short = HandsFreeDetector(tuning: .init(hangover: 0.8)), u = 0.0
        _ = feed(&short, 0.0005, 3, clock: &u)
        _ = feed(&short, 0.05, 1.5, clock: &u)
        #expect(feed(&short, 0.0005, 0.9, clock: &u).map(\.0).filter(\.bounds) == [.ended(cut: false)])
    }

    @Test func aLongAnswerIsCutAtAPauseAfter12Seconds() {
        var d = HandsFreeDetector(), t = 0.0
        _ = feed(&d, 0.0005, 3, clock: &t)
        var events: [(HandsFreeDetector.Event, Double)] = []
        // Words with 0.1 s gaps, and a 0.4 s pause between phrases every 3 s.
        for _ in 0..<8 {
            for _ in 0..<7 {
                events += feed(&d, 0.05, 0.3, clock: &t)
                events += feed(&d, 0.0005, 0.1, clock: &t)
            }
            events += feed(&d, 0.0005, 0.4, clock: &t)
        }
        let cuts = events.filter { $0.0 == .ended(cut: true) }
        #expect(cuts.count >= 1)
        // At the first phrase pause after 12 s of talking, not at 20 s mid-flow.
        let first = cuts[0].1 - 3
        #expect(first >= 12 && first < 16)
        #expect(d.talking)
    }

    @Test func aPieceEndingMidSentenceCarriesTheRest() {
        // A sentence end near the end: up to it now, the rest with the next piece.
        #expect(PieceText.split("We can deliver on Tuesday. But not before") == ("We can deliver on Tuesday.", "But not before"))
        // Already ends a sentence, or none to cut at: the piece goes whole.
        #expect(PieceText.split("We can deliver on Tuesday.") == ("We can deliver on Tuesday.", ""))
        #expect(PieceText.split("we can deliver on Tuesday but not") == ("we can deliver on Tuesday but not", ""))
        // A sentence end far back: whole, rather than holding most of it.
        #expect(PieceText.split("Yes. So what we would like to do for the next quarter is to") == ("Yes. So what we would like to do for the next quarter is to", ""))
        #expect(PieceText.split("Oui, c'est possible ? Alors on") == ("Oui, c'est possible ?", "Alors on"))
        #expect(PieceText.joined(carry: "But not before", "noon, sorry.") == "But not before noon, sorry.")
        #expect(PieceText.joined(carry: "", "noon.") == "noon.")
    }

    @Test func theLineIsKeptAliveOncePerSilence() {
        var k = LineKeeper()
        let start = Date(), piece = start.addingTimeInterval(8)
        // Nothing played yet this turn: they haven't been told anything to wait on.
        let f1 = k.shouldFill(now: start + 12, enabled: true, live: false, speaking: false, turnStart: start, lastPiece: nil)
        #expect(!f1)
        // Under 2 s since the last piece played.
        let f2 = k.shouldFill(now: piece + 1.5, enabled: true, live: false, speaking: false, turnStart: start, lastPiece: piece)
        #expect(!f2)
        // 2 s of silence while you are still talking: once.
        let f3 = k.shouldFill(now: piece + 2, enabled: true, live: false, speaking: false, turnStart: start, lastPiece: piece)
        #expect(f3)
        let f4 = k.shouldFill(now: piece + 6, enabled: true, live: false, speaking: false, turnStart: start, lastPiece: piece)
        #expect(!f4)
        // The next piece played, then silence again: one more.
        let next = piece + 9
        let f5 = k.shouldFill(now: next + 2.5, enabled: true, live: false, speaking: false, turnStart: start, lastPiece: next)
        #expect(f5)
        // Never while a translation plays, in Live mode, when off, or once the turn is over.
        var j = LineKeeper()
        let f6 = j.shouldFill(now: piece + 3, enabled: true, live: false, speaking: true, turnStart: start, lastPiece: piece)
        #expect(!f6)
        let f7 = j.shouldFill(now: piece + 3, enabled: true, live: true, speaking: false, turnStart: start, lastPiece: piece)
        #expect(!f7)
        let f8 = j.shouldFill(now: piece + 3, enabled: false, live: false, speaking: false, turnStart: start, lastPiece: piece)
        #expect(!f8)
        let f9 = j.shouldFill(now: piece + 3, enabled: true, live: false, speaking: false, turnStart: nil, lastPiece: piece)
        #expect(!f9)
        // A piece from an earlier turn doesn't count.
        let f10 = j.shouldFill(now: piece + 30, enabled: true, live: false, speaking: false, turnStart: piece + 20, lastPiece: piece)
        #expect(!f10)
        #expect(LineKeeper.filler("fr") == "Euh…" && LineKeeper.filler("de") == "Ähm…" && LineKeeper.filler("ta") == "ம்ம்…")
    }
}
