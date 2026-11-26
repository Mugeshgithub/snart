import Foundation
import Testing
@testable import Cicada

/// Long meetings through Snart's server (32,000 characters, 40 messages a request): the notes and
/// speaker prompts keep their instructions and notes and leave the oldest lines out, whole.
extension KeyFiles.SnartAccountTests {
    /// Three hours, a line every 5 s, each about 110 characters: some 240,000 in all.
    private func threeHours() -> [TranscriptLine] {
        (0..<2160).map { i in
            TranscriptLine(id: "l\(i)", t: Double(i * 5), speaker: i % 3 == 0 ? "me" : "them",
                           src: "Line \(i): we went over the budget, the schedule and who calls the supplier on Monday morning, again.",
                           dst: nil, srcLang: "en", dstLang: "fr")
        }
    }

    private var notesInstruction: String { "Update the notes. Write them in French." }

    @Test func aThreeHourMeetingsNotesFitAndKeepTheNewestLines() async throws {
        let lines = threeHours()
        let budget = try #require(PromptBudget.forConfig(.snart, instruction: notesInstruction))
        var notes = MeetingNotes()
        notes.summary = "A long planning meeting."
        for (final, from) in [(false, 2000), (false, 0), (true, 0)] {
            let p = NotesEngine.prompt(notes: final ? MeetingNotes() : notes, lines: lines, from: from, language: "French",
                                       final: final, budget: budget)
            #expect(PromptBudget.size(p) <= budget)
            #expect(p.contains("Return the full notes as one JSON object"))
            #expect(p.contains(lines.last!.src))
            #expect(!p.contains("Line 0: "))
            if !final { #expect(p.contains("A long planning meeting.")) }
            // Never half a line: every transcript line sent is whole.
            for row in p.split(separator: "\n") where row.hasPrefix("[L") { #expect(row.hasSuffix("again.")) }
        }

        // The request itself, as sent: two messages, under the server's limit.
        AIKey.save("t", SnartAccount.tokenFile)
        defer { AIKey.remove(SnartAccount.tokenFile) }
        SnartStub.reset { path in path.hasSuffix("/beat") ? (200, #"{"secondsLeft":900}"#) : (200, LingStub.chatReply("{}")) }
        let ling = LingClient()
        ling.session = SnartStub.session
        ling.config = { .snart }
        let prompt = NotesEngine.prompt(notes: notes, lines: lines, from: 0, language: "French", final: false, budget: budget)
        _ = try await ling.chat(content: prompt, instruction: notesInstruction, priority: .notes, json: true)
        let sent = try #require(SnartStub.seen.last { $0.url.lastPathComponent == "translate" })
        let body = try #require(try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count <= 40)
        let chars = messages.compactMap { $0["content"] as? String }.reduce(0) { $0 + $1.utf16.count }
        #expect(chars <= 32_000)
    }

    @Test func theUsersOwnServiceGetsTheWholeTranscript() {
        let lines = threeHours()
        let byo = AIConfig(provider: .openrouter, base: AIProvider.openrouter.base, textModel: "anthropic/claude-haiku-5.5")
        #expect(PromptBudget.forConfig(byo) == nil)
        let p = NotesEngine.prompt(notes: MeetingNotes(), lines: lines, from: 0, language: "French", final: true,
                                   budget: PromptBudget.forConfig(byo))
        #expect(p.contains("Line 0: "))
        #expect(PromptBudget.size(p) > 200_000)
    }

    @Test func theFinalPassIsSplitSoNothingIsLeftOut() {
        let lines = threeHours()
        let budget = PromptBudget.forConfig(.snart, instruction: "Write the notes for this part. Write them in French.")!
        let parts = NotesEngine.parts(lines, budget: budget)
        #expect(parts.first?.lowerBound == 0)
        #expect(parts.last?.upperBound == lines.count)
        #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        for (i, r) in parts.enumerated() {
            let p = NotesEngine.prompt(notes: MeetingNotes(), lines: Array(lines.prefix(r.upperBound)), from: r.lowerBound,
                                       language: "French", final: true, part: (i + 1, parts.count), budget: budget)
            #expect(PromptBudget.size(p) <= budget)
            // Each part whole: its first line is there.
            #expect(p.contains(lines[r.lowerBound].src))
        }
        // The time split alone is unchanged for the user's own service.
        #expect(NotesEngine.parts(lines) == NotesEngine.parts(lines, budget: nil))
    }

    @Test func speakerNamesFitAndKeepTheirLineNumbers() {
        var lines = threeHours()
        for i in lines.indices where lines[i].speaker == "them" { lines[i].voice = i % 2 }
        let s = Session(id: "s", title: "t", startedAt: Date(), endedAt: nil, lines: lines, hasAudio: false)
        guard let full = SpeakerNameGuess.content(s) else { return }
        let budget = PromptBudget.forConfig(.snart, instruction: SpeakerNameGuess.instruction)!
        let fitted = SpeakerNameGuess.content(s, budget: budget)!
        #expect(PromptBudget.size(fitted) <= budget)
        // The newest line keeps its number (L400), so evidence ids still point at the right line.
        #expect(full.contains("[L400 ") && fitted.contains("[L400 "))
        #expect(fitted.contains(lines.last!.src))
        #expect(PromptBudget.newest(["a", "b", "c"], room: PromptBudget.slack + 4) == 1)
    }
}
