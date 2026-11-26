// Copyright 2026 CognivexAI. Apache License 2.0.
import Foundation

/// Live mode's voice into a file instead of the call: what a measurement hears. Plays on a
/// simulated clock (real time from its first audio), so `queuedSeconds` behaves as in the call.
@MainActor
final class FileAudioSink: LiveAudioSink {
    private(set) var pcm = Data()
    private(set) var firstAudio: Date?
    private var playEnd = Date.distantPast
    let url: URL

    init(url: URL) { self.url = url }

    func play(_ data: Data) {
        if firstAudio == nil { firstAudio = Date() }
        pcm.append(data)
        playEnd = max(playEnd, Date()) + Double(data.count) / 48_000
    }

    var queuedSeconds: Double { max(0, playEnd.timeIntervalSinceNow) }

    func finish() {
        var wav = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: Array("RIFF".utf8)); u32(36 + UInt32(pcm.count)); wav.append(contentsOf: Array("WAVE".utf8))
        wav.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(24_000); u32(48_000); u16(2); u16(16)
        wav.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count))
        wav.append(pcm)
        try? wav.write(to: url)
    }
}

/// Debug measurements of Live mode against the current pipeline on recorded fixtures, with the
/// owner's own keys (read in place, `CICADA_KEYS_FROM`). Never the microphone, the call's audio or
/// an output device: WAV files in, WAV and JSON files out.
@MainActor
enum LiveMeasure {
    /// The AI service measured: OpenRouter's Claude Haiku, as the app uses it.
    static func ling() -> LingClient {
        let l = LingClient()
        l.config = { AIConfig(provider: .openrouter, base: AIProvider.openrouter.base, textModel: "anthropic/claude-haiku-5.5") }
        return l
    }

    /// The voice the owner chose in the app (no secret), else the first stock voice.
    static var voiceID: String {
        let v = UserDefaults(suiteName: "eu.cognivexai.interpreter")?.string(forKey: "elevenVoice") ?? ""
        return v.isEmpty ? ElevenLabs.stock[0].id : v
    }

    /// Characters sent to the voice, seconds of audio sent to Scribe: what was spent.
    static var spent = (ttsChars: 0, sttSeconds: 0.0)

    // MARK: Fixtures

    /// `text` spoken by `voice` (a stock voice), as a 16 kHz mono WAV with 0.4 s of silence before
    /// and 1.5 s after.
    static func fixture(text: String, voice: String, to path: String) async {
        guard let key = AIKey.read("elevenlabs") else { debugLog("live measure: no ElevenLabs key"); return }
        var c = URLComponents(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voice)")!
        c.queryItems = [URLQueryItem(name: "output_format", value: "pcm_16000")]
        var req = URLRequest(url: c.url!)
        req.httpMethod = "POST"
        req.setValue(key, forHTTPHeaderField: "xi-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["text": text, "model_id": ElevenLabs.model])
        guard let (data, response) = try? await URLSession.shared.data(for: req), (response as? HTTPURLResponse)?.statusCode == 200 else {
            debugLog("live measure: fixture failed")
            return
        }
        spent.ttsChars += text.count
        let pcm = Data(count: 16_000 * 2 * 4 / 10) + data + Data(count: 16_000 * 2 * 3 / 2)
        let samples = pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        try? CloudHearing.wav(samples).write(to: URL(fileURLWithPath: path))
        debugLog("live measure: fixture \(path) \(String(format: "%.1f", Double(samples.count) / 16_000)) s, \(text.count) chars")
    }

    // MARK: Live against the current pipeline

    static let lead = 0.4

    /// Feeds `wav` (16 kHz mono) in real time to a Live side and writes `<out>/<name>.json` and the
    /// voice as `<name>-live.wav`; then the current pipeline on the same file.
    static func run(wav path: String, mine: Bool, myRead: String, theirs: String, model: String, out dir: String,
                    style: SpeechStyle = .clean, old: Bool = true) async {
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        guard let wav = try? Data(contentsOf: URL(fileURLWithPath: path)), SnartAudio.isHearWAV(wav) else {
            debugLog("live measure: \(path) is not a 16 kHz mono WAV")
            return
        }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let pcm = wav.subdata(in: 44..<wav.count)
        let samples = pcm.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
        let speechEnd = Double(samples.count) / 16_000 - 1.5
        let ling = ling()
        let connector = OwnKeyConnector(key: { AIKey.read("elevenlabs") })
        let side = LiveSide(mine: mine, connector: connector) { prompt in
            try await ling.chat(content: prompt, instruction: LiveTranslate.instruction, priority: mine ? .speak : .translate,
                                maxTokens: 300, timeout: 8)
        }
        side.myRead = { myRead }
        side.theirs = { theirs }
        side.style = { style }
        var log: [(LiveEvent, Date)] = []
        let sink = FileAudioSink(url: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-live.wav"))
        if mine {
            let voice = LiveVoice(connector: connector, sink: sink, voiceID: voiceID, model: model)
            side.voice = voice
            voice.onEvent = { e, at in log.append((e, at)) }
        }
        side.onEvent = { e, at in log.append((e, at)) }
        let start = Date()
        side.start()
        try? await Task.sleep(for: .milliseconds(600))   // the socket opens
        let feedStart = Date()
        for i in stride(from: 0, to: samples.count, by: 1600) {
            side.feed(Array(samples[i..<min(samples.count, i + 1600)]))
            let due = feedStart.addingTimeInterval(Double(i + 1600) / 16_000)
            try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
        }
        spent.sttSeconds += Double(samples.count) / 16_000
        // Until everything said was translated and voiced, at most 25 s.
        var quietSince = Date()
        var count = log.count
        while Date().timeIntervalSince(feedStart) < Double(samples.count) / 16_000 + 25 {
            try? await Task.sleep(for: .milliseconds(250))
            if log.count != count { count = log.count; quietSince = Date() }
            if Date().timeIntervalSince(quietSince) > 3, log.contains(where: { if case .committed = $0.0 { true } else { false } }) { break }
        }
        side.stop()
        if !mine { sink.finish() }
        _ = start

        // Times from the moment speech starts in the file.
        let onset = feedStart.addingTimeInterval(lead)
        func t(_ d: Date) -> Double { (d.timeIntervalSince(onset) * 100).rounded() / 100 }
        var rows: [[String: Any]] = []
        var phraseAt: [String: Date] = [:]
        var voiceSentAt: [Date] = []
        var firstPartial: Double?, firstTranslation: Double?, firstVoice: Double?, language: String?
        var ttsChars = 0
        for (e, at) in log {
            switch e {
            case .partial(let s): if firstPartial == nil { firstPartial = t(at) }; rows.append(["t": t(at), "partial": s])
            case .phrase(let p, let l): phraseAt[p] = at; rows.append(["t": t(at), "phrase": p, "guess": l])
            case .translated(let src, let tr, let l, let to):
                if tr != nil, firstTranslation == nil { firstTranslation = t(at) }
                rows.append(["t": t(at), "source": src, "translation": tr ?? "(as is)", "language": l, "to": to ?? "-",
                             "translateSeconds": phraseAt[src].map { (at.timeIntervalSince($0) * 100).rounded() / 100 } ?? -1])
            case .committed(let s, let l): language = l; rows.append(["t": t(at), "committed": s, "language": l])
            case .voiceSent(let s): ttsChars += s.count; voiceSentAt.append(at); rows.append(["t": t(at), "voiceSent": s])
            case .voiceAudio: if firstVoice == nil { firstVoice = t(at) }
            case .merged(let n): rows.append(["t": t(at), "merged": n])
            case .dropped(let n): rows.append(["t": t(at), "dropped": n])
            case .reconnecting(let n): rows.append(["t": t(at), "reconnecting": n])
            case .failed(let why): rows.append(["t": t(at), "failed": why])
            }
        }
        spent.ttsChars += ttsChars
        var result: [String: Any] = [
            "fixture": name, "side": mine ? "me" : "them", "model": model, "speechEnd": (speechEnd - lead),
            "language": language ?? "-",
            "live": ["firstPartial": firstPartial ?? -1, "firstTranslation": firstTranslation ?? -1,
                     "firstVoice": firstVoice ?? -1, "ttsChars": ttsChars, "events": rows],
        ]
        if old { result["current"] = await current(samples: samples, wav: wav, speechEnd: speechEnd, mine: mine,
                                                  language: language ?? theirs, myRead: myRead, theirs: theirs) }
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).json"))
        }
        debugLog("live measure: \(name) done (\(language ?? "?")), partial \(firstPartial ?? -1) s, translation \(firstTranslation ?? -1) s, voice \(firstVoice ?? -1) s; spent \(spent.ttsChars) chars, \(Int(spent.sttSeconds)) s heard")
    }

    /// The current pipeline on the same file, as its steps run: the whole utterance heard once it
    /// ends (Scribe, as for Tamil; the Mac's recognizer for the others is about as quick), one
    /// translation, then the voice. Times from the start of speech.
    private static func current(samples: [Float], wav: Data, speechEnd: Double, mine: Bool, language: String,
                                myRead: String, theirs: String) async -> [String: Any] {
        let ling = ling()
        let started = Date()
        guard let text = try? await ElevenLabs.transcribe(wav, language: language) else { return ["failed": "stt"] }
        let stt = Date().timeIntervalSince(started)
        spent.sttSeconds += Double(samples.count) / 16_000
        let target = mine ? theirs : myRead
        let t0 = Date()
        let prompt = "You translate live meeting subtitles from \(LiveLanguage.englishName(language)) into \(LiveLanguage.englishName(target)).\nOutput only the translation of the subtitle below: no quotes, no notes.\nSubtitle: \(text)"
        guard let translation = try? await ling.chat(content: prompt, instruction: "Translate.", priority: .translate, maxTokens: 400, timeout: 8)
        else { return ["failed": "translate"] }
        let translate = Date().timeIntervalSince(t0)
        var r: [String: Any] = ["text": text, "translation": translation, "stt": round2(stt), "translate": round2(translate),
                                "translationShown": round2(speechEnd - lead + stt + translate)]
        if mine {
            let t1 = Date()
            let first = await firstVoiceAudio(translation)
            spent.ttsChars += translation.count
            r["ttsFirstAudio"] = round2(first ?? -1)
            r["voiceStart"] = round2(speechEnd - lead + stt + translate + (first ?? Date().timeIntervalSince(t1)))
        }
        return r
    }

    /// The HTTP stream the current pipeline speaks with: seconds to its first audio.
    private static func firstVoiceAudio(_ text: String) async -> Double? {
        guard let key = AIKey.read("elevenlabs") else { return nil }
        var c = URLComponents(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceID)/stream")!
        c.queryItems = [URLQueryItem(name: "output_format", value: "pcm_24000")]
        var req = URLRequest(url: c.url!)
        req.httpMethod = "POST"
        req.setValue(key, forHTTPHeaderField: "xi-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["text": text, "model_id": ElevenLabs.model])
        let started = Date()
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: req), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        var first: Double?
        do { for try await _ in bytes { first = Date().timeIntervalSince(started); break } } catch {}
        return first
    }

    private static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }

    // MARK: Cleanup

    /// The Clean style on the disfluent fixtures: the reply, its time, and whether numbers, names
    /// and negations survived; the same with Word for word for the time it takes.
    static func cleanup(out path: String) async {
        let ling = ling()
        var rows: [[String: Any]] = []
        for f in LiveFixtures.cleanup {
            for style in SpeechStyle.allCases {
                let prompt = LiveTranslate.prompt(phrase: f.text, from: f.language, to: f.target, style: style, earlier: [],
                                                  tanglish: LiveLanguage.isTanglish(f.text))
                let t0 = Date()
                let reply = (try? await ling.chat(content: prompt, instruction: LiveTranslate.instruction, priority: .translate,
                                                  maxTokens: 300, timeout: 8)).map(LiveTranslate.cleaned) ?? ""
                rows.append(["language": f.language, "style": style.rawValue, "text": f.text, "reply": reply,
                             "seconds": round2(Date().timeIntervalSince(t0)),
                             "keeps": LiveFixtures.keeps(reply, f.required, negations: f.negation, language: f.target),
                             "repeatsAWord": LiveFixtures.repeatsAWord(reply)])
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
        debugLog("live measure: cleanup done, \(rows.count) replies")
    }
}
