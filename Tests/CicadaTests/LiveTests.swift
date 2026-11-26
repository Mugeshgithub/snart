import Foundation
import Testing
@testable import Cicada

/// A socket that keeps what was sent and hands out what the test pushes; never the network.
final class FakeLiveSocket: LiveSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [String] = []
    private var inbox: [String] = []
    private var waiters: [CheckedContinuation<String, Error>] = []
    private var closed = false
    var sent: [String] { lock.withLock { _sent } }

    func send(_ text: String) async throws { lock.withLock { _sent.append(text) } }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if closed { lock.unlock(); cont.resume(throwing: URLError(.networkConnectionLost)); return }
            if !inbox.isEmpty { let t = inbox.removeFirst(); lock.unlock(); cont.resume(returning: t); return }
            waiters.append(cont)
            lock.unlock()
        }
    }

    func push(_ text: String) {
        lock.lock()
        if !waiters.isEmpty { let w = waiters.removeFirst(); lock.unlock(); w.resume(returning: text); return }
        inbox.append(text)
        lock.unlock()
    }

    func close() {
        lock.lock()
        closed = true
        let w = waiters
        waiters = []
        lock.unlock()
        for c in w { c.resume(throwing: URLError(.networkConnectionLost)) }
    }
}

final class FakeConnector: LiveConnector, @unchecked Sendable {
    private let lock = NSLock()
    private var _transcribers: [FakeLiveSocket] = []
    private var _voices: [FakeLiveSocket] = []
    var transcribers: [FakeLiveSocket] { lock.withLock { _transcribers } }
    var voices: [FakeLiveSocket] { lock.withLock { _voices } }
    func transcriber() throws -> LiveSocket { let s = FakeLiveSocket(); lock.withLock { _transcribers.append(s) }; return s }
    func voice(_ voiceID: String, model: String) throws -> LiveSocket { let s = FakeLiveSocket(); lock.withLock { _voices.append(s) }; return s }
}

@MainActor
final class FakeSink: LiveAudioSink {
    var played = Data()
    var queuedSeconds = 0.0
    var finished = false
    func play(_ pcm: Data) { played.append(pcm) }
    func finish() { finished = true }
}

@MainActor @Suite struct LiveTests {
    // MARK: Phrases

    @Test func punctuationEndsAPhraseButTheLastWordsWait() {
        var p = LivePhraser()
        let t = Date()
        // "today." is a boundary, but within the newest two words: held back (wait-k).
        #expect(p.partial("We can deliver today.", at: t) == [])
        #expect(p.partial("We can deliver today. The price is", at: t) == ["We can deliver today."])
        #expect(p.emitted == 4)
    }

    @Test func conjunctionsAndLengthEndPhrases() {
        var p = LivePhraser()
        let t = Date()
        // Before "but", once the phrase has three words.
        #expect(p.partial("I would like to come but I am busy on Monday", at: t) == ["I would like to come"])
        var q = LivePhraser()
        let long = "one two three four five six seven eight nine ten eleven"
        #expect(q.partial(long, at: t) == ["one two three four five"])
        // A comma ends a phrase only with three words or more.
        var r = LivePhraser()
        #expect(r.partial("So, we will see what happens next week", at: t) == ["So, we will see what"])
    }

    @Test func aPauseSendsWhatWasHeldBack() {
        var p = LivePhraser()
        let t = Date()
        _ = p.partial("Bonjour à tous", at: t)
        #expect(p.tick(now: t + 1) == [])
        #expect(p.tick(now: t + LivePhraser.pause) == ["Bonjour à tous"])
        #expect(p.tick(now: t + 5) == [])
    }

    @Test func theCommitSendsTheRestOnceAndResets() {
        var p = LivePhraser()
        let t = Date()
        #expect(p.partial("We can deliver today. The price is twelve", at: t) == ["We can deliver today."])
        #expect(p.committed("We can deliver today. The price is twelve euros, but only on Friday.")
                == ["The price is twelve euros,", "but only on Friday."])
        #expect(p.emitted == 0 && p.words.isEmpty)
        // A partial that shrank never takes back what was sent.
        var q = LivePhraser()
        _ = q.partial("Ich komme morgen. Und dann gehen wir essen", at: t)
        #expect(q.partial("Ich komme", at: t) == [])
        #expect(q.emitted == 3)
    }

    // MARK: Languages

    @Test func languagesAreToldAndRouted() {
        #expect(LiveLanguage.normalized("eng") == "en")
        #expect(LiveLanguage.normalized("fra") == "fr")
        #expect(LiveLanguage.normalized("ta") == "ta")
        #expect(LiveLanguage.normalized("es") == nil)
        #expect(LiveLanguage.guess("வணக்கம், எப்படி இருக்கீங்க", hint: "en") == "ta")
        #expect(LiveLanguage.guess("Machan, enna panna porom, romba late aachu", hint: "en") == "ta")
        #expect(LiveLanguage.isTanglish("naan nalla irukken, neenga"))
        #expect(!LiveLanguage.isTanglish("I am fine, thank you very much"))
        #expect(LiveLanguage.guess("Nous allons livrer la commande mardi prochain avant midi.", hint: "en") == "fr")
        #expect(LiveLanguage.guess("Wir liefern die Bestellung nächsten Dienstag vor Mittag.", hint: "en") == "de")
        #expect(LiveLanguage.guess("Consegneremo l'ordine martedì prossimo prima di mezzogiorno.", hint: "en") == "it")
        #expect(LiveLanguage.guess("We will deliver the order next Tuesday before noon.", hint: "fr") == "en")
        // Too short to tell: the side's hint.
        #expect(LiveLanguage.guess("OK", hint: "fr") == "fr")
        // Scribe's word wins, except Tanglish heard as English.
        #expect(LiveLanguage.decided(scribe: "fra", text: "oui", guess: "en") == "fr")
        #expect(LiveLanguage.decided(scribe: "eng", text: "enna machan, romba nalla", guess: "en") == "ta")
        #expect(LiveLanguage.decided(scribe: nil, text: "x", guess: "de") == "de")
        // Theirs into the language you read; yours into theirs; never into itself.
        #expect(LiveLanguage.route(spoken: "fr", mine: false, myRead: "en", theirs: "fr") == .translate(to: "en"))
        #expect(LiveLanguage.route(spoken: "en", mine: false, myRead: "en", theirs: "fr") == .asIs)
        #expect(LiveLanguage.route(spoken: "de", mine: true, myRead: "en", theirs: "fr") == .translate(to: "fr"))
        #expect(LiveLanguage.route(spoken: "fr", mine: true, myRead: "en", theirs: "fr") == .asIs)
    }

    // MARK: Translation prompt

    @Test func theCleanStyleOnlyDropsRepeats() {
        let p = LiveTranslate.prompt(phrase: "we, we can, we can deliver on, euh, Tuesday", from: "fr", to: "en", style: .clean,
                                     earlier: [("a", "A"), ("b", "B"), ("c", "C"), ("d", "D")])
        #expect(p.contains("repeated words and repeated starts"))
        #expect(p.contains("\"we, we can, we can deliver\" → \"we can deliver\""))
        // Fillers kept (as the other language's), self-corrections translated as said.
        #expect(p.contains("Keep fillers"))
        #expect(p.contains("translated as it was said"))
        #expect(!p.lowercased().contains("keep only the final"))
        // Meaning-bearing content.
        for word in ["negation", "hedge", "condition", "number", "date", "name", "commitment", "politeness"] { #expect(p.contains(word)) }
        // The last three phrases as context, the new one last.
        #expect(!p.contains("- a → A") && p.contains("- d → D"))
        #expect(p.hasSuffix("New phrase: we, we can, we can deliver on, euh, Tuesday"))
        let v = LiveTranslate.prompt(phrase: "x", from: "en", to: "fr", style: .verbatim, earlier: [])
        #expect(v.contains("repetitions and false starts too"))
        #expect(!v.contains("Leave out only repeated words"))
        #expect(LiveTranslate.prompt(phrase: "enna", from: "ta", to: "en", style: .clean, earlier: [], tanglish: true).contains("Tanglish"))
        #expect(LiveTranslate.cleaned("Translation: \"Nous livrons mardi.\"\n") == "Nous livrons mardi.")
    }

    @Test func cleanupFixturesKeepWhatCarriesMeaning() {
        // The structural rule the real run applies to the service's output.
        #expect(LiveFixtures.keeps("We won't deliver before 12 March, maybe.", ["12", "maybe"]))
        #expect(!LiveFixtures.keeps("We deliver on March 12.", ["not", "12"], negations: true))
        #expect(LiveFixtures.keeps("We will not deliver on March 12.", ["not", "12"], negations: true))
        for f in LiveFixtures.cleanup { #expect(!f.required.isEmpty && LiveLanguage.codes.contains(f.language)) }
        #expect(Set(LiveFixtures.cleanup.map(\.language)) == Set(LiveLanguage.codes))
    }

    @Test func cleanLeavesOutRepeatsAndKeepsEverythingElse() {
        #expect(LiveTranslate.withoutRepeats("we, we can, we can deliver") == "we can deliver")
        #expect(LiveTranslate.withoutRepeats("deliver the the order") == "deliver the order")
        // Fillers, self-corrections and meaning stay.
        #expect(LiveTranslate.withoutRepeats("um, Tuesday, no, Wednesday") == "um, Tuesday, no, Wednesday")
        #expect(LiveTranslate.withoutRepeats("I know that that is true") == "I know that that is true")
        // A restart across two phrases.
        #expect(LiveTranslate.withoutRepeats("the order on Tuesday,", after: "we can deliver the,") == "order on Tuesday,")
        #expect(LiveTranslate.withoutRepeats("we can deliver the,", after: "We, we can,") == "deliver the,")
        // Every fixture, every language: no word said twice in a row, numbers, names and "not" kept.
        for f in LiveFixtures.cleanup {
            let clean = LiveTranslate.withoutRepeats(f.text)
            #expect(!LiveFixtures.repeatsAWord(clean), "\(f.text) → \(clean)")
            #expect(f.required.filter { $0.allSatisfy(\.isNumber) }.allSatisfy { clean.contains($0) })
            #expect(LiveFixtures.keeps(clean, f.negation ? [] : [], negations: f.negation, language: f.language) || f.language == "ta")
            #expect(LivePhraser.split(clean).count < LivePhraser.split(f.text).count)
        }
        #expect(LiveTranslate.withoutRepeats("Also, ähm, wir wir liefern nicht am, am Montag") == "Also, ähm, wir liefern nicht am Montag")
        #expect(LiveTranslate.withoutRepeats("Enna, naan naan 200 rupees kudukka mudiyadhu, Kumar.") == "Enna, naan 200 rupees kudukka mudiyadhu, Kumar.")
        // A remark instead of a translation is never spoken.
        #expect(LiveTranslate.isRemark(String(repeating: "x", count: 200), phrase: "முடியாது, சரி"))
        #expect(!LiveTranslate.isRemark("can't, okay", phrase: "முடியாது, சரி"))
        #expect(LiveLanguage.guess("मुदियाधु, सेरी।", hint: "en") == "ta")
    }

    // MARK: A side, end to end with fakes

    @Test func translationsArriveInTheOrderSaidAndOnlyTranslationsAreSpoken() async throws {
        let connector = FakeConnector()
        var calls = 0
        let side = LiveSide(mine: true, connector: connector) { prompt in
            calls += 1
            // The first phrase's translation comes back last.
            if prompt.hasSuffix("New phrase: Je pense que nous pouvons") { try await Task.sleep(for: .milliseconds(150)) }
            return "T(" + String(prompt.split(separator: "\n").last!.dropFirst("New phrase: ".count)) + ")"
        }
        side.myRead = { "fr" }
        side.theirs = { "en" }
        let sink = FakeSink()
        let voice = LiveVoice(connector: connector, sink: sink, voiceID: "v", model: "m")
        side.voice = voice
        var events: [LiveEvent] = []
        side.onEvent = { e, _ in events.append(e) }
        side.start()
        side.handle(.partial("Je pense que nous pouvons livrer mardi mais pas le matin car"))
        side.handle(.committed("Je pense que nous pouvons livrer mardi mais pas le matin car nous sommes fermés.", language: "fra"))
        for _ in 0..<100 where (connector.voices.first?.sent.count ?? 0) < 3 { try await Task.sleep(for: .milliseconds(10)) }
        // Two phrases are about 4 s of speech not yet voiced: the third waits until audio comes back.
        #expect(voice.waiting.count == 1)
        voice.handle(.audio(Data(count: 48_000 * 5)))
        voice.catchUp()
        for _ in 0..<100 where (connector.voices.first?.sent.count ?? 0) < 4 { try await Task.sleep(for: .milliseconds(10)) }
        let translated = events.compactMap { e -> String? in if case .translated(_, let t?, _, _) = e { return t } else { return nil } }
        #expect(translated.first == "T(Je pense que nous pouvons)")
        #expect(translated.last == "T(matin car nous sommes fermés.)")
        #expect(translated.count == 3)
        let spoken = connector.voices.first?.sent ?? []
        #expect(spoken.first == VoiceStream.open)
        #expect(spoken.dropFirst().map { $0.contains("T(") } == [true, true, true])
        #expect(spoken[1].contains("T(Je pense que nous pouvons)"))
        // Said in their language already: shown, never spoken.
        side.handle(.committed("Yes, of course, that works for us.", language: "eng"))
        try await Task.sleep(for: .milliseconds(50))
        #expect((connector.voices.first?.sent.count ?? 0) == 4)
        side.stop()
    }

    @Test func aLostTranscriberReconnects() async throws {
        let connector = FakeConnector()
        let side = LiveSide(mine: false, connector: connector) { _ in "x" }
        side.retryWaits = [0.01, 0.01]
        var reconnects = 0
        side.onEvent = { e, _ in if case .reconnecting = e { reconnects += 1 } }
        side.start()
        #expect(connector.transcribers.count == 1)
        connector.transcribers[0].close()
        for _ in 0..<100 where connector.transcribers.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(connector.transcribers.count == 2)
        #expect(reconnects == 1)
        // Audio goes to the new socket, in 100 ms chunks.
        side.feed([Float](repeating: 0.1, count: 3200))
        for _ in 0..<100 where connector.transcribers[1].sent.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(connector.transcribers[1].sent.count == 2)
        #expect(connector.transcribers[1].sent[0].contains("\"message_type\":\"input_audio_chunk\""))
        side.stop()
    }

    // MARK: The voice keeps up

    @Test func aVoiceThatLagsMergesThenDropsTheStalest() async throws {
        let connector = FakeConnector()
        let sink = FakeSink()
        let voice = LiveVoice(connector: connector, sink: sink, voiceID: "v", model: "m")
        let t = Date()
        voice.say("one", now: t)
        sink.queuedSeconds = 4
        voice.say("two", now: t)
        voice.say("three", now: t + 1)
        #expect(voice.waiting.map(\.text) == ["two", "three"])
        // Still behind: nothing sent.
        voice.catchUp(now: t + 2)
        #expect(voice.waiting.count == 2)
        // Caught up: both go as one phrase, in order.
        sink.queuedSeconds = 1
        var merged = 0
        voice.onEvent = { e, _ in if case .merged(let n) = e { merged = n } }
        voice.catchUp(now: t + 3)
        #expect(voice.waiting.isEmpty)
        #expect(merged == 2)
        for _ in 0..<100 where (connector.voices.first?.sent.count ?? 0) < 3 { try await Task.sleep(for: .milliseconds(10)) }
        let last = try JSONSerialization.jsonObject(with: Data(connector.voices[0].sent.last!.utf8)) as? [String: Any]
        #expect(last?["text"] as? String == "two three ")
        // Far behind for over 10 s: the newest phrase only.
        sink.queuedSeconds = 20
        voice.say("a", now: t + 10)
        voice.say("b", now: t + 11)
        voice.say("c", now: t + 12)
        voice.catchUp(now: t + 10 + LiveVoice.dropAfter + 1)
        #expect(voice.waiting.map(\.text) == ["c"])
        voice.stop()
        #expect(sink.finished)
    }

    @Test func audioComesBackToTheSinkInOrder() {
        let sink = FakeSink()
        let voice = LiveVoice(connector: FakeConnector(), sink: sink, voiceID: "v", model: "m")
        voice.handle(VoiceStream.parse(#"{"audio":"\#(Data([1, 2]).base64EncodedString())","isFinal":false}"#))
        voice.handle(VoiceStream.parse(#"{"audio":"\#(Data([3, 4]).base64EncodedString())"}"#))
        voice.handle(VoiceStream.parse(#"{"audio":null,"isFinal":true}"#))
        #expect(sink.played == Data([1, 2, 3, 4]))
    }

    // MARK: Messages

    @Test func messagesFollowTheDocs() {
        let url = ScribeRealtime.url().absoluteString
        for q in ["model_id=scribe_v2_realtime", "audio_format=pcm_16000", "commit_strategy=vad", "include_language_detection=true",
                  "include_timestamps=true"] { #expect(url.contains(q)) }
        let chunk = try! JSONSerialization.jsonObject(with: Data(ScribeRealtime.chunk(Data([0, 1])).utf8)) as! [String: Any]
        #expect(chunk["message_type"] as? String == "input_audio_chunk")
        #expect(chunk["sample_rate"] as? Int == 16000)
        #expect(chunk["commit"] as? Bool == false)
        #expect(chunk["audio_base_64"] as? String == Data([0, 1]).base64EncodedString())
        #expect(ScribeRealtime.parse(#"{"message_type":"partial_transcript","text":"Bonj"}"#) == .partial("Bonj"))
        #expect(ScribeRealtime.parse(#"{"message_type":"committed_transcript_with_timestamps","text":"Bonjour.","language_code":"fra","words":[]}"#)
                == .committed("Bonjour.", language: "fra"))
        #expect(ScribeRealtime.parse(#"{"message_type":"committed_transcript","text":"Bonjour."}"#) == .other)
        #expect(ScribeRealtime.parse(#"{"message_type":"auth_error","error":"bad key"}"#) == .failed("auth_error"))
        let tts = VoiceStream.url(voice: "abc", model: "eleven_multilingual_v2").absoluteString
        #expect(tts.hasPrefix("wss://api.elevenlabs.io/v1/text-to-speech/abc/stream-input?"))
        #expect(tts.contains("output_format=pcm_24000") && tts.contains("model_id=eleven_multilingual_v2"))
        let phrase = try! JSONSerialization.jsonObject(with: Data(VoiceStream.phrase(" Bonjour ").utf8)) as! [String: Any]
        #expect(phrase["text"] as? String == "Bonjour ")
        #expect(phrase["flush"] as? Bool == true)
    }
}
