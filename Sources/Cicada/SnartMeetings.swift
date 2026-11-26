// Copyright 2026 CognivexAI. Apache License 2.0.
import Foundation

/// The account's meeting with the server: paid calls (hear, translate, speak) only work inside an
/// open one, there is one per account, and ending it gives back the unused part of its last 90 s.
extension SnartAccount {
    /// Called every second by the app: checks in while interpreting, ends the meeting when idle.
    func tick(interpreting: Bool, now: Date = Date()) {
        guard Self.routes, !simulated else { return }
        if interpreting { windingDown = false }
        let action = meter.tick(active: interpreting, now: now, grace: windingDown ? MeetingMeter.windDown : MeetingMeter.grace)
        persistMeeting()
        switch action {
        case .beat(let id)?: Task { await beat(id) }
        case .end(let id)?:
            windingDown = false
            Task { await endMeeting(id) }
        case nil: break
        }
    }

    /// Listening stopped: the meeting ends once the last calls (the final notes) are done.
    func listeningStopped() { windingDown = true }

    /// Before every paid call: checks in first when the meeting isn't known to be open, so the call
    /// lands inside one. Returns at once while it is.
    func readyForPaidCall() async {
        guard Self.routes, !simulated else { return }
        let id = meter.beforePaidCall(now: Date())
        persistMeeting()
        if let id { await beat(id) }
    }

    /// A paid call came back `no_meeting`: check in now. true when the meeting is open again.
    func reopenMeeting() async -> Bool {
        guard Self.routes, !simulated else { return false }
        meter.lost()
        guard let id = meter.beforePaidCall(now: Date()) else { return true }
        persistMeeting()
        return await beat(id)
    }

    /// One check-in; one at a time (a paid call waiting for the meeting shares the one in flight).
    /// A 402 stops the meeting (`onOutOfMinutes`).
    @discardableResult
    func beat(_ meeting: UUID) async -> Bool {
        guard Self.routes, !simulated else { return false }
        if let beating { return await beating.value }
        let task = Task { await sendBeat(meeting, retried: false) }
        beating = task
        let ok = await task.value
        beating = nil
        return ok
    }

    private func sendBeat(_ meeting: UUID, retried: Bool) async -> Bool {
        do {
            secondsLeft = try await api.beat(meeting: meeting)
            meter.took(meeting, at: Date())
            if outOfMinutes, (secondsLeft ?? 0) > 0 { outOfMinutes = false }
            return true
        } catch SnartAPI.Failure.meetingOpen {
            // This app's own meeting from before a restart: end it, then check in again.
            if let stale = staleMeeting, stale != meeting {
                staleMeeting = nil
                _ = try? await api.end(meeting: stale)
                debugLog("snart: ended the meeting a previous run left open")
                return retried ? false : await sendBeat(meeting, retried: true)
            }
            // Someone else's (the other computer's), or one just ended: wait, then once more.
            guard !retried else {
                debugLog("snart: another meeting of this account is open")
                onMeetingElsewhere?()
                return false
            }
            try? await Task.sleep(for: .seconds(Self.meetingOpenWait))
            return await sendBeat(meeting, retried: true)
        } catch SnartAPI.Failure.slowDown {
            guard !retried else { return false }
            try? await Task.sleep(for: .seconds(Self.slowDownWait))
            return await sendBeat(meeting, retried: true)
        } catch SnartAPI.Failure.badMeeting {
            // Not this account's id (a leftover): forget it, the next check-in starts afresh.
            if meter.meeting == meeting { meter.end(); persistMeeting() }
            return false
        } catch let failure as SnartAPI.Failure {
            observe(failure)
            return false
        } catch {
            return false
        }
    }

    /// Ends `meeting` on the server: the next meeting can start at once.
    func endMeeting(_ meeting: UUID) async {
        guard Self.routes, !simulated else { return }
        if meter.meeting == meeting { meter.end() }
        persistMeeting()
        do {
            if let left = try await api.end(meeting: meeting) { secondsLeft = max(0, left) }
            debugLog("snart: meeting ended")
        } catch let failure as SnartAPI.Failure {
            if failure == .signedOut { observe(failure) }
        } catch {}
    }

    /// At launch: a meeting a previous run left open is ended, so it doesn't block this one.
    func endStaleMeeting() async {
        guard let stale = staleMeeting, Self.routes, !simulated else { return }
        staleMeeting = nil
        _ = try? await api.end(meeting: stale)
        UserDefaults.standard.removeObject(forKey: "snartMeeting")
    }

    /// Quitting: one last `meeting/end`, waited for at most `seconds` (the main thread is leaving anyway).
    nonisolated static func endOnQuit(_ meeting: UUID?, token: String?, seconds: Double = 1.5) {
        guard let meeting, let token else { return }
        let req = SnartAPI(token: token).endRequest(meeting: meeting)
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { _, _, _ in done.signal() }.resume()
        if done.wait(timeout: .now() + seconds) == .success {
            UserDefaults.standard.removeObject(forKey: "snartMeeting")
        }
    }

    /// The meeting id on disk, so a restart can end it instead of waiting out `meeting_open`.
    func persistMeeting() {
        let d = UserDefaults.standard
        if let id = meter.meeting { d.set(id.uuidString, forKey: "snartMeeting") } else if staleMeeting == nil { d.removeObject(forKey: "snartMeeting") }
    }

    static var meetingOpenWait: Double = 3
    static var slowDownWait: Double = 1.5
}

/// A paid call (hear, translate, speak) through the server: the meeting is checked in first, a
/// `no_meeting` checks in and tries once more, a `slow_down` waits a moment and tries once more.
/// Everything else comes back as it is for the caller (and the account hears 401, 402 and 502).
enum SnartPaid {
    static func isPaid(_ url: URL?) -> Bool {
        guard let url, SnartServer.serves(url) else { return false }
        return ["hear", "translate", "speak"].contains(url.lastPathComponent)
    }

    /// The whole reply.
    static func data(for req: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let reply = try await send(req, session: session) { req in
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http, data)
        }
        return (reply.0, reply.1)
    }

    /// A streamed reply (the voice): the bytes when it is a 200, else the error body read.
    static func bytes(for req: URLRequest, session: URLSession) async throws -> (URLSession.AsyncBytes, HTTPURLResponse, Data) {
        try await send(req, session: session) { req in
            let (bytes, response) = try await session.bytes(for: req)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            var body = Data()
            if http.statusCode != 200 {
                for try await b in bytes { body.append(b); if body.count >= 2000 { break } }
            }
            return (bytes, http, body)
        }
    }

    private static func send<T>(_ req: URLRequest, session: URLSession,
                                _ once: (URLRequest) async throws -> (T, HTTPURLResponse, Data)) async throws -> (T, HTTPURLResponse, Data) {
        await SnartAccount.shared.readyForPaidCall()
        var reopened = false, waited = false
        while true {
            let reply = try await once(req)
            switch SnartAPI.failure(status: reply.1.statusCode, data: reply.2) {
            case .noMeeting? where !reopened:
                reopened = true
                debugLog("snart: \(req.url?.lastPathComponent ?? "") outside a meeting, checking in")
                if await SnartAccount.shared.reopenMeeting() { continue }
                return reply
            case .slowDown? where !waited:
                waited = true
                try? await Task.sleep(for: .seconds(SnartAccount.slowDownWait))
                continue
            default:
                return reply
            }
        }
    }
}

/// What Scribe takes through Snart: a 16 kHz mono 16-bit PCM WAV of at most 30 s.
enum SnartAudio {
    static let maxHearSeconds = 30.0
    /// Pieces a little under the limit, so a header's rounding never tips one over.
    static let pieceSeconds = 29.0

    /// The canonical 44-byte header with 16 kHz, mono, 16-bit PCM (what `CloudHearing.wav` and
    /// the talk key's presses write).
    static func isHearWAV(_ wav: Data) -> Bool {
        guard wav.count >= 44, wav.prefix(4) == Data("RIFF".utf8), wav.subdata(in: 8..<12) == Data("WAVE".utf8),
              wav.subdata(in: 12..<16) == Data("fmt ".utf8), wav.subdata(in: 36..<40) == Data("data".utf8) else { return false }
        func u16(_ at: Int) -> Int { Int(wav[wav.startIndex + at]) | Int(wav[wav.startIndex + at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        return u16(20) == 1 && u16(22) == 1 && u32(24) == 16_000 && u16(34) == 16
    }

    static func seconds(_ wav: Data) -> Double { Double(max(0, wav.count - 44)) / 32_000 }

    /// The WAV as pieces Scribe takes: itself when it is short enough, else 29 s pieces with their
    /// own headers. Empty when it isn't a WAV the server would take.
    static func hearPieces(_ wav: Data) -> [Data] {
        guard isHearWAV(wav) else { return [] }
        if seconds(wav) <= maxHearSeconds { return [wav] }
        let pcm = wav.subdata(in: 44..<wav.count)
        let step = Int(pieceSeconds * 16_000) * 2
        return stride(from: 0, to: pcm.count, by: step).map { start in
            let chunk = pcm.subdata(in: start..<min(pcm.count, start + step))
            return header(bytes: chunk.count) + chunk
        }
    }

    private static func header(bytes: Int) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + UInt32(bytes)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(bytes))
        return d
    }

    /// What `speak` takes in one call (1 to 1000 characters), split at sentence ends, else spaces.
    static func speakPieces(_ text: String, limit: Int = 1000) -> [String] {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var out: [String] = []
        while rest.count > limit {
            let head = String(rest.prefix(limit))
            let cut = head.lastIndex(where: { ".!?。！？".contains($0) }).map { head.index(after: $0) }
                ?? head.lastIndex(of: " ") ?? head.endIndex
            let piece = String(head[..<cut]).trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty { out.append(piece) }
            rest = String(rest.dropFirst(head.distance(from: head.startIndex, to: cut))).trimmingCharacters(in: .whitespaces)
        }
        if !rest.isEmpty { out.append(rest) }
        return out
    }
}

/// Snart's server takes at most 32,000 characters and 40 messages a `translate` request; the app
/// sends two messages, so only the characters need minding. Prompts with a transcript (notes,
/// speaker names) are fitted under `snart`, leaving room for the instruction message.
enum PromptBudget {
    static let snart = 30_000
    /// Room for what a prompt adds after its lines are counted (a closing sentence or two).
    static let slack = 300

    /// As the server counts: UTF-16 code units (JavaScript's `length`).
    static func size(_ s: String) -> Int { s.utf16.count }

    /// The budget for a prompt sent with `config`: nil for the user's own service (no limit here).
    static func forConfig(_ config: AIConfig, instruction: String = "") -> Int? {
        config.provider.id == .snart ? snart - size(instruction) : nil
    }

    /// Where the newest of `lines` that fit in `room` characters begin (each whole, one per line):
    /// `lines.count` when none does.
    static func newest(_ lines: [String], room: Int) -> Int {
        var left = room - slack
        var start = lines.count
        while start > 0 {
            let cost = size(lines[start - 1]) + 1
            guard cost <= left else { break }
            left -= cost
            start -= 1
        }
        return start
    }
}
