import Foundation
import Testing
@testable import Cicada

/// The rest of a long meeting through Snart's server: the final merge in rounds, and file lines
/// with a long context or a long text of their own. Every request at most 32,000 characters.
extension KeyFiles.SnartAccountTests {
    private func snartLing() -> LingClient {
        AIKey.save("t", SnartAccount.tokenFile)
        let ling = LingClient()
        ling.session = SnartStub.session
        ling.config = { .snart }
        return ling
    }

    /// The characters of a translate request's messages, as the server counts them.
    private static func requestSize(_ body: Data) -> Int {
        let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        return ((root?["messages"] as? [[String: Any]]) ?? []).compactMap { $0["content"] as? String }.reduce(0) { $0 + $1.utf16.count }
    }

    private static func system(_ body: Data) -> String {
        let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        return ((root?["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
    }

    @Test func aLongMeetingIsMergedInRoundsWithoutLosingAPart() async throws {
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let ling = snartLing()
        let lines = (0..<2160).map { i in
            TranscriptLine(id: "l\(i)", t: Double(i * 5), speaker: "them", src: "Line \(i) of a long planning meeting about the budget.",
                           dst: nil, srcLang: "en", dstLang: "fr")
        }
        let budget = try #require(PromptBudget.forConfig(.snart, instruction: "Merge the notes. Write them in French."))
        let ranges = NotesEngine.parts(lines, budget: budget)
        // Each part's notes, long enough that all of them together are over the limit; each names its part.
        let filler = String(repeating: "A long note on what was said and decided. ", count: 80)
        let parts = ranges.indices.map { i in
            NotesEngine.withoutTopics(#"{"title":"Plan","summary":"part-\#(i) \#(filler)","conclusions":[{"text":"part-\#(i) decided","evidence":["L1"]}],"todos":[],"terms":[]}"#)!
        }
        #expect(PromptBudget.size(NotesEngine.mergePrompt(parts: parts, lines: lines, language: "French", voices: false)) > budget)
        // A merge answers with every part it was given, briefly.
        SnartStub.reset { _ in (200, "{}") }
        SnartStub.answer = { path, body in
            if path.hasSuffix("/beat") { return (200, #"{"secondsLeft":900}"#) }
            let text = Self.system(body)
            let regex = try! NSRegularExpression(pattern: "part-[0-9]+")
            let found = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { (text as NSString).substring(with: $0.range) }
            let marks = Set(found).sorted()
            let reply = #"{"title":"Plan","summary":"\#(marks.joined(separator: " "))","conclusions":[],"todos":[],"terms":[],"topics":[]}"#
            return (200, LingStub.chatReply(reply))
        }
        let notes = NotesEngine(ling: ling, store: SessionStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("snart-notes-\(UUID().uuidString)")))
        let ready = try #require(await notes.mergeInRounds(parts, ranges: ranges, lines: lines, language: "French",
                                                           voices: false, budget: budget))
        let translates = SnartStub.seen.filter { $0.url.lastPathComponent == "translate" }
        #expect(!translates.isEmpty)
        #expect(translates.allSatisfy { Self.requestSize($0.body) <= 32_000 })
        // What the last merge is given fits, and still carries every part.
        let last = NotesEngine.mergePrompt(parts: ready, lines: lines, language: "French", voices: false)
        #expect(PromptBudget.size(last) <= budget)
        for i in ranges.indices { #expect(last.contains("part-\(i)")) }
        // The user's own service: the parts as they are, no rounds.
        #expect(await notes.mergeInRounds(parts, ranges: ranges, lines: lines, language: "French", voices: false, budget: nil) == parts)
    }

    @Test func aFileLineWithALongContextKeepsWholeLinesAndFits() {
        let long = String(repeating: "word ", count: 2400)   // 12,000 characters a line
        let ctx = TranslationService.FixContext(topic: "Plan", words: ["Snart"], recent: [long + "r1", long + "r2", long + "r3"],
                                                following: [long + "f1", long + "f2", long + "f3"], summary: "A meeting.")
        let budget = 30_000
        let fitted = TranslationService.fitted(ctx, budget: budget) {
            TranslationService.fixingPrompt("Bonjour à tous.", from: "French", target: "en", ctx: $0, names: [])
        }
        #expect(PromptBudget.size(TranslationService.fixingPrompt("Bonjour à tous.", from: "French", target: "en", ctx: fitted, names: [])) <= budget)
        // The lines after went first, then the oldest before; the nearest line before stays, whole.
        #expect(fitted.following.isEmpty)
        #expect(fitted.recent.last == long + "r3")
        #expect((fitted.recent + fitted.following).allSatisfy { $0.hasPrefix("word ") && $0.utf16.count == long.utf16.count + 2 })
        #expect(fitted.words == ["Snart"])
    }

    @Test func aVeryLongFileLineGoesInPiecesThatFit() async throws {
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let ling = snartLing()
        SnartStub.reset { path in
            path.hasSuffix("/beat") ? (200, #"{"secondsLeft":900}"#)
                : (200, LingStub.chatReply(#"{"translation": "Hello to all of you.", "fixes": []}"#))
        }
        let t = TranslationService(ling: ling)
        var fixed = 0
        t.onFixes = { _, _ in fixed += 1 }
        let text = String(repeating: "Bonjour à tous, nous parlons du budget aujourd'hui. ", count: 1400)  // ~70,000 characters
        let ctx = TranslationService.FixContext(topic: nil, words: [], recent: ["Avant."])
        let (out, _) = await t.viaLingFixing(text, from: "French", target: "en", kind: .file, ctx: ctx, trace: nil)
        let translates = SnartStub.seen.filter { $0.url.lastPathComponent == "translate" }
        #expect(translates.count >= 3)
        #expect(translates.allSatisfy { Self.requestSize($0.body) <= 32_000 })
        // Pieces end at sentence ends: no sentence is cut in half.
        #expect(translates.allSatisfy { Self.system($0.body).hasSuffix("aujourd'hui.") })
        #expect(out?.hasPrefix("Hello to all of you.") == true)
        #expect(fixed == 1)
    }
}
