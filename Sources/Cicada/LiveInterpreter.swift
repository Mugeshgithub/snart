// Copyright 2026 CognivexAI. Apache License 2.0.
import Foundation

/// Where Live mode's voice goes: the call (through `SpeakEngine`), or a file in a measurement.
/// One sink plays one translation after another, never two at once.
@MainActor
protocol LiveAudioSink: AnyObject {
    /// 24 kHz mono 16-bit PCM, queued behind what is already playing.
    func play(_ pcm: Data)
    /// Seconds queued and not yet played.
    var queuedSeconds: Double { get }
    func finish()
}

/// A Live mode event with its time, for the bubble and for measurements.
enum LiveEvent: Equatable {
    case partial(String)
    case phrase(String, language: String)
    case translated(source: String, translation: String?, language: String, target: String?)
    case committed(String, language: String)
    case voiceSent(String)
    case voiceAudio(bytes: Int)
    case merged(count: Int)
    case dropped(count: Int)
    case reconnecting(attempt: Int)
    case failed(String)
}

/// One side of a Live conversation: what one speaker says, heard by Scribe's realtime model,
/// cut into phrases, each translated as it comes, and (for your side) spoken into the call as
/// it is translated. Translations come out in the order the phrases were said.
@MainActor
final class LiveSide {
    let mine: Bool
    private let connector: LiveConnector
    /// One phrase's translation (the AI service's reply text).
    private let translate: (_ prompt: String) async throws -> String
    /// Sends events out: the bubble, the measurement log.
    var onEvent: ((LiveEvent, Date) -> Void)?
    /// The pair as hints: the language you read, and theirs before they have spoken.
    var myRead: () -> String = { "en" }
    var theirs: () -> String = { "fr" }
    var style: () -> SpeechStyle = { .clean }
    /// Your side speaks through this; nil for theirs (subtitles only).
    var voice: LiveVoice?
    /// The other side's last detected language (theirs feeds yours: you are translated into it).
    var lastLanguage: String?
    /// Back-off between reconnects, in seconds.
    var retryWaits: [Double] = [0.5, 1, 2, 4]

    private var socket: LiveSocket?
    private var phraser = LivePhraser()
    private var running = false
    private var receiveTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var pending = Data()
    private var failures = 0
    /// The utterance's language as guessed from its first phrase; Scribe's word replaces it at the end.
    private var utteranceLanguage: String?
    private var utteranceText = ""
    /// Phrases in flight, delivered in order.
    private var nextSeq = 0
    private var deliverSeq = 0
    private var ready: [Int: LiveEvent] = [:]
    private var history: [(source: String, translation: String)] = []
    /// The phrase before, as said: a restart repeats its end.
    private var lastSaid: String?

    init(mine: Bool, connector: LiveConnector, translate: @escaping (_ prompt: String) async throws -> String) {
        self.mine = mine
        self.connector = connector
        self.translate = translate
    }

    func start() {
        guard !running else { return }
        running = true
        failures = 0
        connect()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.tick()
            }
        }
    }

    func stop() {
        running = false
        receiveTask?.cancel()
        tickTask?.cancel()
        socket?.close()
        socket = nil
        for p in phraser.tick(now: .distantFuture) { phraseReady(p) }
        phraser.reset()
        voice?.stop()
    }

    // MARK: Audio in

    /// 16 kHz mono float samples, as the mic or the call's audio gives them. Sent in 100 ms chunks.
    func feed(_ samples: [Float]) {
        guard running, let socket else { return }
        for s in samples {
            let v = Int16(max(-1, min(1, s)) * 32767)
            withUnsafeBytes(of: v.littleEndian) { pending.append(contentsOf: $0) }
        }
        while pending.count >= Self.chunkBytes {
            let chunk = pending.prefix(Self.chunkBytes)
            pending.removeFirst(Self.chunkBytes)
            let text = ScribeRealtime.chunk(Data(chunk))
            sendInOrder(socket, text)
        }
    }

    /// 100 ms of 16 kHz 16-bit (50 ms measured no sooner partials, `liveChunk`).
    nonisolated(unsafe) static var chunkBytes = 3200

    /// Frames go out in the order they were made: each send waits for the one before.
    private var lastSend: Task<Void, Never>?
    private func sendInOrder(_ socket: LiveSocket, _ text: String) {
        let before = lastSend
        lastSend = Task { await before?.value; try? await socket.send(text) }
    }

    // MARK: Transcripts

    private func connect() {
        do {
            socket = try connector.transcriber()
        } catch {
            emit(.failed("transcriber: \(error)"))
            running = false
            return
        }
        let s = socket!
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                let text: String
                do { text = try await s.receive() } catch { break }
                self?.handle(ScribeRealtime.parse(text))
            }
            self?.lost(s)
        }
    }

    /// The socket closed while still running: what was heard goes as a phrase, then a new socket.
    private func lost(_ s: LiveSocket) {
        guard running, socket === s else { return }
        for p in phraser.tick(now: .distantFuture) { phraseReady(p) }
        endUtterance(scribe: nil)
        phraser.reset()
        pending = Data()
        guard failures < retryWaits.count else {
            emit(.failed("transcriber: gave up after \(failures) reconnects"))
            running = false
            return
        }
        let wait = retryWaits[failures]
        failures += 1
        emit(.reconnecting(attempt: failures))
        socket = nil
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, self.running else { return }
            self.connect()
        }
    }

    func handle(_ event: ScribeRealtime.Event) {
        switch event {
        case .started:
            failures = 0
        case .partial(let text):
            guard !text.isEmpty else { return }
            utteranceText = text
            emit(.partial(text))
            for p in phraser.partial(text, at: Date()) { phraseReady(p) }
        case .committed(let text, let language):
            for p in phraser.committed(text) { phraseReady(p) }
            utteranceText = text
            endUtterance(scribe: language)
        case .failed(let why):
            emit(.failed(why))
        case .other: break
        }
    }

    private func tick() {
        for p in phraser.tick(now: Date()) { phraseReady(p) }
    }

    private func endUtterance(scribe: String?) {
        let text = utteranceText
        guard !text.isEmpty else { utteranceLanguage = nil; return }
        let language = LiveLanguage.decided(scribe: scribe, text: text, guess: utteranceLanguage ?? hint)
        emit(.committed(text, language: language))
        if !mine, language != myRead() { lastLanguage = language }
        utteranceLanguage = nil
        utteranceText = ""
        lastSaid = nil
    }

    /// The side's own language as a hint: what it last spoke, else the pair's.
    private var hint: String { lastLanguage ?? (mine ? myRead() : theirs()) }

    // MARK: Phrases

    private func phraseReady(_ said: String) {
        // Clean: repeats left out here, before translating (the subtitle shows it cleaned too).
        let phrase = style() == .clean ? LiveTranslate.withoutRepeats(said, after: lastSaid) : said
        lastSaid = said
        guard !phrase.isEmpty else { return }
        let language = utteranceLanguage ?? LiveLanguage.guess(utteranceText.isEmpty ? phrase : utteranceText, hint: hint)
        utteranceLanguage = language
        emit(.phrase(phrase, language: language))
        let seq = nextSeq
        nextSeq += 1
        let route = LiveLanguage.route(spoken: language, mine: mine, myRead: myRead(), theirs: theirs())
        guard case .translate(let target) = route else {
            deliver(seq, .translated(source: phrase, translation: nil, language: language, target: nil))
            return
        }
        let prompt = LiveTranslate.prompt(phrase: phrase, from: language, to: target, style: style(), earlier: history,
                                          tanglish: language == "ta" && LiveLanguage.isTanglish(phrase))
        Task { [weak self] in
            let reply = try? await self?.translate(prompt)
            guard let self else { return }
            // A remark about the text instead of a translation is never spoken.
            let out = reply.map(LiveTranslate.cleaned).flatMap { $0.isEmpty || LiveTranslate.isRemark($0, phrase: phrase) ? nil : $0 }
            if let out { self.history.append((phrase, out)) ; if self.history.count > 8 { self.history.removeFirst() } }
            self.deliver(seq, .translated(source: phrase, translation: out, language: language, target: target))
        }
    }

    /// In the order the phrases were said, whatever order their translations came back in.
    private func deliver(_ seq: Int, _ event: LiveEvent) {
        ready[seq] = event
        while let e = ready.removeValue(forKey: deliverSeq) {
            deliverSeq += 1
            emit(e)
            // Only a translation is spoken: never the phrase as it was said (`asIs`), never a failed one.
            if mine, case .translated(_, let t?, _, _) = e { voice?.say(t) }
        }
    }

    private func emit(_ e: LiveEvent) { onEvent?(e, Date()) }
}

/// Your translated phrases spoken over one streaming socket, in order, never two at once. If the
/// voice falls behind (more than `lagLimit` s still to play), new phrases wait and go together as
/// one, so it catches up without dropping words; phrases left waiting over `dropAfter` s are
/// dropped but the newest, so the voice never runs half a minute behind the speaker.
@MainActor
final class LiveVoice {
    static let lagLimit = 3.0
    static let catchUp = 1.5
    static let dropAfter = 10.0
    /// Speech rate for estimating how long text sent but not yet voiced will take.
    static let charsPerSecond = 14.0

    private let connector: LiveConnector
    private let sink: LiveAudioSink
    let voiceID: String
    let model: String
    var onEvent: ((LiveEvent, Date) -> Void)?

    private var socket: LiveSocket?
    private var receiveTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    /// Phrases held while the voice catches up: text and when it came.
    private(set) var waiting: [(text: String, at: Date)] = []
    /// Estimated seconds of speech sent and not yet come back as audio.
    private(set) var unvoiced = 0.0

    init(connector: LiveConnector, sink: LiveAudioSink, voiceID: String, model: String) {
        self.connector = connector
        self.sink = sink
        self.voiceID = voiceID
        self.model = model
    }

    /// Seconds behind: audio queued to play, and text sent but not yet voiced.
    var backlog: Double { sink.queuedSeconds + unvoiced }

    func say(_ text: String, now: Date = Date()) {
        if waiting.isEmpty, backlog <= Self.lagLimit { send(text); return }
        waiting.append((text, now))
        ensureTick()
    }

    /// Every quarter second while phrases wait: send them as one once caught up; drop stale ones.
    func catchUp(now: Date = Date()) {
        guard !waiting.isEmpty else { return }
        if let oldest = waiting.first, now.timeIntervalSince(oldest.at) > Self.dropAfter, waiting.count > 1 {
            let dropped = waiting.count - 1
            waiting = [waiting[waiting.count - 1]]
            emit(.dropped(count: dropped))
        }
        guard backlog <= Self.catchUp else { return }
        let text = waiting.map(\.text).joined(separator: " ")
        if waiting.count > 1 { emit(.merged(count: waiting.count)) }
        waiting = []
        send(text)
    }

    private func ensureTick() {
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                self.catchUp()
                if self.waiting.isEmpty { self.tickTask = nil; return }
            }
        }
    }

    private func send(_ text: String) {
        if socket == nil { open() }
        guard let socket else { return }
        unvoiced += Double(text.count) / Self.charsPerSecond
        emit(.voiceSent(text))
        sendInOrder(socket, VoiceStream.phrase(text))
    }

    private func open() {
        do { socket = try connector.voice(voiceID, model: model) } catch { emit(.failed("voice: \(error)")); return }
        let s = socket!
        sendInOrder(s, VoiceStream.open)
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                let text: String
                do { text = try await s.receive() } catch { break }
                self?.handle(VoiceStream.parse(text))
            }
            // Closed (the server's inactivity timeout, a network change): the next phrase opens a new one.
            if self?.socket === s { self?.socket = nil; self?.unvoiced = 0 }
        }
    }

    func handle(_ event: VoiceStream.Event) {
        switch event {
        case .audio(let pcm):
            unvoiced = max(0, unvoiced - Double(pcm.count) / 48_000)
            sink.play(pcm)
            emit(.voiceAudio(bytes: pcm.count))
        case .failed(let why): emit(.failed("voice: \(why)"))
        case .final, .other: break
        }
    }

    func stop() {
        tickTask?.cancel()
        tickTask = nil
        if let socket { Task { try? await socket.send(VoiceStream.close); socket.close() } }
        receiveTask?.cancel()
        socket = nil
        waiting = []
        unvoiced = 0
        sink.finish()
    }

    private var lastSend: Task<Void, Never>?
    private func sendInOrder(_ socket: LiveSocket, _ text: String) {
        let before = lastSend
        lastSend = Task { await before?.value; try? await socket.send(text) }
    }

    private func emit(_ e: LiveEvent) { onEvent?(e, Date()) }
}
