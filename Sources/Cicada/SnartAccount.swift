// Copyright 2026 CognivexAI. Apache License 2.0.
import AppKit
import CryptoKit
import Foundation
import IOKit

/// Snart's own server: sign in with an email code and use it, no keys. Translation, Scribe and the
/// ElevenLabs voice go through it while signed in (`AIProvider.snart`, `ElevenLabs`); signed out,
/// the user's own keys work exactly as before.
enum SnartServer {
    static let defaultBase = URL(string: "https://snart-api.cognivexai.eu")!

    /// `defaults write <bundle id> snartServer <url>` points a test build at another server.
    static var base: URL {
        guard let raw = UserDefaults.standard.string(forKey: "snartServer")?.trimmingCharacters(in: .whitespaces),
              let url = URL(string: raw), url.scheme == "https" || (url.scheme == "http" && AIProvider.isNearby(raw)) else { return defaultBase }
        return url
    }

    /// Where every call goes, with a trailing slash so paths append under it.
    static var api: URL { URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/")! }

    static func serves(_ url: URL?) -> Bool {
        guard let url, let host = url.host else { return false }
        return host == base.host && url.port == base.port
    }
}

/// Which Mac this is, as the server knows it: lowercase sha256 of "snart-device:" + the Mac's
/// IOPlatformUUID, so the raw hardware id never leaves the Mac.
enum SnartDevice {
    static func hash(platformUUID: String) -> String {
        SHA256.hash(data: Data(("snart-device:" + platformUUID).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static let current: String = hash(platformUUID: platformUUID ?? fallbackID)

    private static var platformUUID: String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)
        return value?.takeRetainedValue() as? String
    }

    /// No platform id (never seen on a real Mac): one made up once and kept.
    private static var fallbackID: String {
        if let id = UserDefaults.standard.string(forKey: "snartDeviceFallback") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "snartDeviceFallback")
        return id
    }
}

/// What `/api/me` says about the account.
struct SnartMe: Equatable {
    enum Plan: String { case free, pro }
    var email: String
    var plan: Plan
    var secondsLeft: Int
    /// Voice id → name: the stock voices this account may speak with.
    var voices: [String: String]
    var cloneVoiceId: String?
    /// A clone is saved on the account, on any plan (`cloneVoiceId` is Pro only): on Free it can
    /// still be deleted.
    var hasClone = false
    /// Pro that was cancelled: the day it ends. nil while it renews (or on Free).
    var proEndsAt: Date?

    static func parse(_ data: Data) -> SnartMe? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let email = root["email"] as? String else { return nil }
        let seconds = (root["secondsLeft"] as? NSNumber)?.intValue ?? 0
        return SnartMe(email: email, plan: Plan(rawValue: root["plan"] as? String ?? "") ?? .free, secondsLeft: max(0, seconds),
                       voices: root["voices"] as? [String: String] ?? [:], cloneVoiceId: root["cloneVoiceId"] as? String,
                       hasClone: root["hasClone"] as? Bool ?? (root["cloneVoiceId"] is String),
                       proEndsAt: (root["proEndsAt"] as? String).flatMap { Self.date($0) })
    }

    /// "2027-01-02T10:00:00.000Z", with or without the milliseconds.
    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

/// The server's API, request by request. The requests are built by pure functions (the tests read
/// them); `session` sends them.
struct SnartAPI {
    enum Failure: Error, Equatable {
        case signedOut, outOfMinutes(plan: String?), badEmail, disposableEmail, tooMany, badCode, badDevice, voiceNeedsPro
        case needsPro, needsConsent, badRequest, cloneFailed
        /// Paid calls outside an open meeting; another meeting of the account still open; a bad id.
        case noMeeting, meetingOpen, badMeeting
        /// Over the per-minute cap: wait a second or two and try once more.
        case slowDown
        /// ElevenLabs or OpenRouter refused: the service is busy, the account is fine.
        case upstream
        case tooLarge, busy, badAudio, alreadyPro
        /// Free voices are at their limit for now (Pro can always make one).
        case freeClonesFull
        /// Another service the server uses failed (mail, checkout, delete…): say so, let the user retry.
        case serviceFailed(String)
        case http(Int), network, parse
    }

    var base: URL = SnartServer.api
    var token: String?
    var device: String = SnartDevice.current
    var session: URLSession = .shared

    enum Checkout: String { case pro, hour }

    /// Every call: the token (when there is one) and which Mac this is.
    func request(_ method: String, _ path: String, json: [String: Any]? = nil, query: [URLQueryItem] = [],
                 timeout: TimeInterval = 15) -> URLRequest {
        var url = base.appendingPathComponent(path)
        if !query.isEmpty, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            c.queryItems = query
            url = c.url ?? url
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.setValue(device, forHTTPHeaderField: "X-Snart-Device")
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: json)
        }
        return req
    }

    func startRequest(email: String) -> URLRequest { request("POST", "auth/start", json: ["email": email]) }
    func verifyRequest(email: String, code: String) -> URLRequest { request("POST", "auth/verify", json: ["email": email, "code": code]) }
    func meRequest() -> URLRequest { request("GET", "me") }
    /// `everywhere`: every device of the account, not only this Mac.
    func signOutRequest(everywhere: Bool = false) -> URLRequest {
        request("DELETE", "me", query: everywhere ? [URLQueryItem(name: "all", value: "1")] : [])
    }
    func beatRequest(meeting: UUID) -> URLRequest { request("POST", "meeting/beat", json: ["meeting": meeting.uuidString.lowercased()]) }
    func endRequest(meeting: UUID) -> URLRequest { request("POST", "meeting/end", json: ["meeting": meeting.uuidString.lowercased()]) }
    /// Everything: the account, its voice and its subscription.
    func deleteAccountRequest() -> URLRequest { request("DELETE", "account", timeout: 60) }
    /// The website's upgrade page for this account (Pro and extra time side by side), signed in
    /// by a one-time code: `item` only picks which button has the focus.
    func checkoutRequest(_ item: Checkout) -> URLRequest { request("POST", "upgrade/link", json: ["item": item.rawValue]) }
    /// Cancels Pro at the end of the paid period, or with `keep` undoes that.
    func cancelProRequest(keep: Bool) -> URLRequest { request("POST", "billing/cancel", json: keep ? ["keep": true] : [:]) }

    /// What Scribe hears: a 16 kHz mono WAV of at most 30 s, and its language (ISO 639-1).
    func hearRequest(wav: Data, language: String, boundary: String = "snart-" + UUID().uuidString) -> URLRequest {
        var req = request("POST", "hear")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = LingClient.multipart(fields: [("language", language)], file: wav, boundary: boundary)
        return req
    }

    /// The user's own voice from a recording (Pro): the audio and their consent. One per account;
    /// a new one replaces the old.
    func cloneRequest(audio: Data, filename: String = "voice.m4a", type: String = "audio/mp4",
                      boundary: String = "snart-" + UUID().uuidString) -> URLRequest {
        var req = request("POST", "clone", timeout: 120)
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        for (name, value) in [("consent", "yes"), ("consentVersion", Self.consentVersion)] {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: \(type)\r\n\r\n".utf8))
        body.append(audio)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        req.httpBody = body
        return req
    }

    /// The consent wording the user ticked (`CloneVoiceView`); bump it when that text changes.
    static let consentVersion = "2026-11-27"
    /// The server takes at most 4 MB.
    static let maxCloneBytes = 4 * 1024 * 1024

    /// Erases the clone at ElevenLabs and on the account.
    func deleteCloneRequest() -> URLRequest { request("DELETE", "clone") }

    /// The voice for `text`: raw 24 kHz mono 16-bit PCM, streamed.
    /// `language`: the text's, so the server picks a voice model that speaks it (Vietnamese).
    /// The account's own voice saying a fixed sentence in `language`, on any plan (Free hears it too).
    func clonePreviewRequest(language: String?) -> URLRequest {
        var body: [String: Any] = [:]
        if let language = language.map(ElevenLabs.languageCode), language.count == 2 { body["language"] = language }
        return request("POST", "clone/preview", json: body)
    }

    func speakRequest(text: String, voice: String, language: String? = nil) -> URLRequest {
        var body = ["text": text, "voice": voice]
        if let language = language.map(ElevenLabs.languageCode), language.count == 2 { body["language"] = language }
        return request("POST", "speak", json: body)
    }

    /// Why the server said no, from its status and `{error}`; nil for a 200.
    static func failure(status: Int, data: Data) -> Failure? {
        guard status != 200 else { return nil }
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let error = root?["error"] as? String
        switch (status, error) {
        case (401, _): return .signedOut
        case (402, _): return .outOfMinutes(plan: root?["plan"] as? String)
        case (403, "voice_needs_pro"): return .voiceNeedsPro
        case (403, "needs_pro"): return .needsPro
        case (400, "needs_consent"): return .needsConsent
        case (400, "bad_request"): return .badRequest
        case (400, "bad_audio"): return .badAudio
        case (400, "bad_meeting"): return .badMeeting
        case (400, "already_pro"): return .alreadyPro
        case (409, "no_meeting"): return .noMeeting
        case (409, "meeting_open"): return .meetingOpen
        case (409, "busy"): return .busy
        case (413, _): return .tooLarge
        case (502, "clone_failed"): return .cloneFailed
        case (503, "free_clones_full"): return .freeClonesFull
        case (502, "upstream"): return .upstream
        case (502, let code?): return .serviceFailed(code)
        case (429, "slow_down"): return .slowDown
        case (429, _): return .tooMany
        case (400, "bad_email"): return .badEmail
        case (400, "disposable_email"): return .disposableEmail
        case (400, "bad_code"): return .badCode
        case (400, "bad_device"): return .badDevice
        default: return .http(status)
        }
    }

    func send(_ req: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: req) } catch { throw Failure.network }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let failure = Self.failure(status: status, data: data) {
            debugLog("snart: \(req.httpMethod ?? "") \(req.url?.path ?? "") → HTTP \(status)")
            throw failure
        }
        return data
    }

    func start(email: String) async throws { _ = try await send(startRequest(email: email)) }

    func verify(email: String, code: String) async throws -> String {
        let data = try await send(verifyRequest(email: email, code: code))
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = root["token"] as? String, !token.isEmpty else { throw Failure.parse }
        return token
    }

    func me() async throws -> SnartMe {
        guard let me = SnartMe.parse(try await send(meRequest())) else { throw Failure.parse }
        return me
    }

    func signOut(everywhere: Bool = false) async throws { _ = try await send(signOutRequest(everywhere: everywhere)) }

    func deleteAccount() async throws { _ = try await send(deleteAccountRequest()) }

    /// Seconds left once the meeting is closed (the unused part of its last 90 s comes back).
    func end(meeting: UUID) async throws -> Int? {
        let data = try await send(endRequest(meeting: meeting))
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (root?["secondsLeft"] as? NSNumber)?.intValue
    }

    /// The new clone's voice id.
    func clone(audio: Data, filename: String, type: String) async throws -> String {
        let data = try await send(cloneRequest(audio: audio, filename: filename, type: type))
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = root["cloneVoiceId"] as? String, !id.isEmpty else { throw Failure.parse }
        return id
    }

    func deleteClone() async throws { _ = try await send(deleteCloneRequest()) }

    /// Seconds left after this check-in.
    func beat(meeting: UUID) async throws -> Int {
        let data = try await send(beatRequest(meeting: meeting))
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let left = (root?["secondsLeft"] as? NSNumber)?.intValue else { throw Failure.parse }
        return max(0, left)
    }

    /// The day Pro now ends, or nil once it renews again.
    func cancelPro(keep: Bool) async throws -> Date? {
        let data = try await send(cancelProRequest(keep: keep))
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (root?["proEndsAt"] as? String).flatMap { SnartMe.date($0) }
    }

    func checkout(_ item: Checkout) async throws -> URL {
        let data = try await send(checkoutRequest(item))
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["url"] as? String, let url = URL(string: raw), url.scheme == "https" else { throw Failure.parse }
        return url
    }
}

/// When a meeting checks in. Paid calls (hear, translate, speak) only work inside an open meeting,
/// one that checked in within the last 90 s: so right as interpreting starts, then every 30 s
/// while it goes on (listening, or a sentence of yours being heard, translated or spoken), and
/// before any paid call when the last check-in is older than `openFor`. A pause longer than the
/// grace ends the meeting; the next gets a new id (a new id costs a fresh 90 s, so it is kept
/// for the whole meeting).
struct MeetingMeter {
    enum Action: Equatable { case beat(UUID), end(UUID) }

    static let interval: TimeInterval = 30
    /// Idle this long and the meeting ends.
    static let grace: TimeInterval = 120
    /// After listening stops: time for the final notes' calls, then the meeting ends and the
    /// unused part of its last 90 s comes back.
    static let windDown: TimeInterval = 15
    /// The server keeps a meeting open 90 s after a check-in; this side trusts a little less.
    static let openFor: TimeInterval = 60

    private(set) var meeting: UUID?
    /// The last check-in sent, and the last one the server took.
    private(set) var lastBeat: Date?
    private(set) var confirmed: Date?
    private(set) var lastActive: Date?

    /// What to do now: check in, end the meeting, or nothing.
    mutating func tick(active: Bool, now: Date, grace: TimeInterval = Self.grace, newID: () -> UUID = { UUID() }) -> Action? {
        if active {
            lastActive = now
            guard let meeting else {
                let id = newID()
                meeting = id
                lastBeat = now
                return .beat(id)
            }
            if let lastBeat, now.timeIntervalSince(lastBeat) < Self.interval { return nil }
            lastBeat = now
            return .beat(meeting)
        }
        if let meeting, let lastActive, now.timeIntervalSince(lastActive) >= grace {
            end()
            return .end(meeting)
        }
        return nil
    }

    /// A paid call is about to go: the meeting to check in for first, nil when it is open.
    mutating func beforePaidCall(now: Date, newID: () -> UUID = { UUID() }) -> UUID? {
        lastActive = now
        if meeting != nil, let confirmed, now.timeIntervalSince(confirmed) < Self.openFor { return nil }
        let id = meeting ?? newID()
        meeting = id
        lastBeat = now
        return id
    }

    mutating func took(_ id: UUID, at now: Date) {
        if id == meeting { confirmed = now }
    }

    /// The server says no meeting is open: the next paid call checks in first.
    mutating func lost() { confirmed = nil }

    @discardableResult
    mutating func end() -> UUID? {
        let id = meeting
        meeting = nil
        lastBeat = nil
        confirmed = nil
        lastActive = nil
        return id
    }
}

/// The signed-in account: its session token (a 0600 file like the keys, `AIKey`), and what the
/// server last said about it. Email and plan are no secret and are kept in UserDefaults so the
/// settings show them at once.
@MainActor
final class SnartAccount: ObservableObject {
    static let shared = SnartAccount()
    /// The token's file: `ai-key-snart-session`.
    nonisolated static let tokenFile = "snart-session"

    /// Signed in for real: calls go through the server. Read from anywhere (the voice stream).
    nonisolated static var token: String? { AIKey.read(tokenFile) }
    nonisolated static var routes: Bool { token != nil }

    /// The voice the server speaks with: the chosen stock voice, or the clone on Pro.
    nonisolated static var voice: String {
        let d = UserDefaults.standard
        let picked = d.string(forKey: "snartVoice") ?? ""
        if ElevenLabs.isStock(picked) { return picked }
        if !picked.isEmpty, picked == d.string(forKey: "snartClone"), d.string(forKey: "snartPlan") == "pro" { return picked }
        return ElevenLabs.stock[0].id
    }

    @Published private(set) var email: String?
    @Published private(set) var plan: SnartMe.Plan = .free
    @Published internal(set) var secondsLeft: Int?
    @Published private(set) var voices: [String: String] = [:]
    @Published private(set) var cloneVoiceId: String?
    /// A clone is saved, whatever the plan.
    @Published private(set) var hasClone = false
    /// The server said 402 on the last call: nothing more until the account has time again.
    @Published internal(set) var outOfMinutes = false
    /// Bumped on sign-in and sign-out so views that read the token file look again.
    @Published private(set) var version = 0
    @Published var pickedVoice: String = UserDefaults.standard.string(forKey: "snartVoice") ?? "" {
        didSet { UserDefaults.standard.set(pickedVoice, forKey: "snartVoice") }
    }
    /// The user's own choice of their clone, kept while Pro lapses: a stock voice stands in, and the
    /// clone comes back when Pro does. Unset counts as yes: a clone is recorded to be used.
    private var wantsClone: Bool {
        get { UserDefaults.standard.object(forKey: "snartWantsClone") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "snartWantsClone") }
    }

    /// The user picks a voice: a stock one, or their clone.
    func choose(voice id: String) {
        pickedVoice = id
        wantsClone = !ElevenLabs.isStock(id)
    }

    /// Debug only (`snartSim`): show the UI as this account, in memory; nothing is sent or saved.
    @Published private(set) var simulated = false
    /// Upgrade / Buy an hour in progress, or why it didn't open: shown beside the buttons, so a
    /// click is never met with nothing.
    @Published private(set) var checkoutNote: String?
    /// Cancelled Pro: the day it ends (`SnartMe.proEndsAt`).
    @Published private(set) var proEndsAt: Date?

    /// Cancel Pro at the end of the paid period, or keep it. nil when done, else why not.
    func cancelPro(keep: Bool) async -> String? {
        guard Self.routes else { return nil }
        do {
            proEndsAt = try await api.cancelPro(keep: keep)
            return nil
        } catch let f as SnartAPI.Failure {
            observe(f)
            return f == .signedOut ? "You're signed out. Sign in again first." : "That didn't go through. Try again in a moment."
        } catch {
            return "That didn't go through. Try again in a moment."
        }
    }

    /// Signed in or out, or out of minutes: the app routes its calls again.
    var onChange: (() -> Void)?
    /// A 402 from any call (a check-in, translation, the voice).
    var onOutOfMinutes: (() -> Void)?
    /// A 401 from any call: the session ended on the server.
    var onSignedOut: (() -> Void)?
    /// A 502 upstream: ElevenLabs or OpenRouter is busy; the account is fine.
    var onBusy: (() -> Void)?
    /// Check-ins keep finding another meeting of this account open (often the other computer).
    var onMeetingElsewhere: (() -> Void)?

    /// This Mac's meeting (`SnartMeetings.swift`); its id is kept on disk so a restart can end it.
    var meter = MeetingMeter()
    var beating: Task<Bool, Never>?
    /// The meeting a previous run left open: ended at launch, or on `meeting_open`.
    var staleMeeting: UUID? = UserDefaults.standard.string(forKey: "snartMeeting").flatMap(UUID.init(uuidString:))
    /// Listening stopped: the meeting ends soon after the last call (`MeetingMeter.windDown`).
    var windingDown = false

    /// Tests swap in a session with a stub protocol.
    var session: URLSession = .shared

    var signedIn: Bool { simulated || Self.routes }
    var minutesLeft: Int? { secondsLeft.map { Int((Double($0) / 60).rounded(.up)) } }

    var api: SnartAPI { SnartAPI(token: Self.token, session: session) }

    init() {
        let d = UserDefaults.standard
        if Self.routes {
            email = d.string(forKey: "snartEmail")
            plan = SnartMe.Plan(rawValue: d.string(forKey: "snartPlan") ?? "") ?? .free
            cloneVoiceId = d.string(forKey: "snartClone")
        }
    }

    // MARK: Sign in

    /// Sends the 6-digit code to `email`. nil when it went.
    func start(email raw: String) async -> SnartAPI.Failure? {
        let email = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try await api.start(email: email); return nil } catch { return error as? SnartAPI.Failure ?? .network }
    }

    /// Trades the code for a session token, saves it, and reads the account. nil when signed in.
    func verify(email raw: String, code raw2: String) async -> SnartAPI.Failure? {
        let email = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = raw2.filter(\.isNumber)
        do {
            let token = try await SnartAPI(session: session).verify(email: email, code: code)
            guard AIKey.save(token, Self.tokenFile) else { return .parse }
            simulated = false
            self.email = email
            UserDefaults.standard.set(email, forKey: "snartEmail")
            version += 1
            debugLog("snart: signed in")
            onChange?()
            await refresh()
            return nil
        } catch {
            return error as? SnartAPI.Failure ?? .network
        }
    }

    /// Reads the account again (plan, minutes, voices).
    func refresh() async {
        guard Self.routes, !simulated else { return }
        do {
            apply(try await api.me())
        } catch let failure as SnartAPI.Failure {
            observe(failure)
        } catch {}
    }

    /// Signs out this Mac, or (`everywhere`) every device of the account. The meeting is ended
    /// first, while the token still works; this Mac signs out even when the server can't be reached.
    func signOut(everywhere: Bool = false) {
        let api = api
        let meeting = meter.end()
        persistMeeting()
        Task {
            if let meeting { _ = try? await api.end(meeting: meeting) }
            try? await api.signOut(everywhere: everywhere)
        }
        endSession()
    }

    /// Deletes the account, its voice and its subscription, then signs out here. nil when done.
    func deleteAccount() async -> SnartAPI.Failure? {
        let api = api
        if let meeting = meter.end() {
            persistMeeting()
            _ = try? await api.end(meeting: meeting)
        }
        do {
            try await api.deleteAccount()
            debugLog("snart: account deleted")
            UserDefaults.standard.removeObject(forKey: "snartVoice")
            pickedVoice = ""
            endSession()
            return nil
        } catch let failure as SnartAPI.Failure {
            observe(failure)
            return failure
        } catch {
            return .network
        }
    }

    /// Forgets the session on this Mac: the token file goes, the user's own keys take over again.
    func endSession() {
        let wasIn = signedIn
        meter.end()
        persistMeeting()
        windingDown = false
        AIKey.remove(Self.tokenFile)
        simulated = false
        email = nil
        plan = .free
        secondsLeft = nil
        voices = [:]
        cloneVoiceId = nil
        hasClone = false
        outOfMinutes = false
        for k in ["snartEmail", "snartPlan", "snartClone"] { UserDefaults.standard.removeObject(forKey: k) }
        version += 1
        guard wasIn else { return }
        debugLog("snart: signed out")
        onChange?()
    }

    private func apply(_ me: SnartMe) {
        email = me.email
        plan = me.plan
        secondsLeft = me.secondsLeft
        voices = me.voices
        cloneVoiceId = me.cloneVoiceId
        hasClone = me.hasClone
        proEndsAt = me.proEndsAt
        let d = UserDefaults.standard
        d.set(me.email, forKey: "snartEmail")
        d.set(me.plan.rawValue, forKey: "snartPlan")
        if let c = me.cloneVoiceId { d.set(c, forKey: "snartClone") } else { d.removeObject(forKey: "snartClone") }
        if me.secondsLeft > 0, outOfMinutes { outOfMinutes = false }
        // Pro ended, or the clone is gone: the room hears a stock voice, never a voice the server refuses.
        if !ElevenLabs.isStock(pickedVoice), !(me.plan == .pro && pickedVoice == me.cloneVoiceId) {
            pickedVoice = ElevenLabs.stock[0].id
        }
        // Pro again (or the clone made elsewhere): their own voice, unless they picked a stock one.
        if me.plan == .pro, let c = me.cloneVoiceId, wantsClone, pickedVoice != c {
            pickedVoice = c
        }
    }

    // MARK: Your own voice

    /// Uploads the recording (Pro), then reads the account again and speaks with the new clone.
    /// nil when the voice is ready.
    func createClone(audio: Data, filename: String = "voice.m4a", type: String = "audio/mp4") async -> SnartAPI.Failure? {
        // Refused here, before minutes of upload the server would refuse anyway.
        guard audio.count <= SnartAPI.maxCloneBytes else { return .tooLarge }
        do {
            let id = try await api.clone(audio: audio, filename: filename, type: type)
            debugLog("snart: voice clone made")
            cloneVoiceId = id
            hasClone = true
            UserDefaults.standard.set(id, forKey: "snartClone")
            await refresh()
            // Chosen by itself: that is why they recorded it.
            if plan == .pro, cloneVoiceId == id { choose(voice: id) } else { wantsClone = true }
            return nil
        } catch let failure as SnartAPI.Failure {
            observe(failure)
            return failure
        } catch {
            return .network
        }
    }

    /// Deletes the clone at ElevenLabs and on the account; a stock voice speaks from now on.
    func deleteClone() async -> SnartAPI.Failure? {
        do {
            try await api.deleteClone()
            debugLog("snart: voice clone deleted")
            cloneVoiceId = nil
            hasClone = false
            UserDefaults.standard.removeObject(forKey: "snartClone")
            if !ElevenLabs.isStock(pickedVoice) { pickedVoice = ElevenLabs.stock[0].id }
            return nil
        } catch let failure as SnartAPI.Failure {
            observe(failure)
            return failure
        } catch {
            return .network
        }
    }

    /// What any call through the server came back with.
    func observe(_ failure: SnartAPI.Failure) {
        switch failure {
        case .signedOut:
            guard Self.routes else { return }
            // Told first, while still routed here: a meeting stops before the user's own keys take over.
            onSignedOut?()
            endSession()
        case .outOfMinutes(let plan):
            if let p = plan.flatMap(SnartMe.Plan.init(rawValue:)) { self.plan = p }
            secondsLeft = 0
            guard !outOfMinutes else { return }
            outOfMinutes = true
            debugLog("snart: out of minutes")
            onOutOfMinutes?()
        case .upstream:
            onBusy?()
        default: break
        }
    }

    /// For callers off the main actor (the voice, Scribe): their HTTP status and body.
    nonisolated static func report(status: Int, data: Data) {
        guard let failure = SnartAPI.failure(status: status, data: data) else { return }
        Task { @MainActor in shared.observe(failure) }
    }

    // MARK: Billing

    /// Opens the website's upgrade page in the browser (`checkoutRequest`).
    func checkout(_ item: SnartAPI.Checkout) {
        guard Self.routes, checkoutNote != Self.opening else { return }
        let api = api
        checkoutNote = Self.opening
        Task {
            do {
                NSWorkspace.shared.open(try await api.checkout(item))
                checkoutNote = nil
                await watchPayment()
            } catch let f as SnartAPI.Failure {
                checkoutNote = Self.say(checkout: f)
                observe(f)
            } catch {
                checkoutNote = Self.say(checkout: .network)
            }
        }
    }

    static let opening = "Opening the payment page…"

    /// The payment happens in the browser: check the account every 5 s for up to 5 minutes, so Pro
    /// or the new hour shows here as soon as Stripe confirms it, without reopening anything.
    private func watchPayment() async {
        let before = (plan, secondsLeft)
        for _ in 0..<60 {
            try? await Task.sleep(for: .seconds(5))
            await refresh()
            if plan != before.0 || (secondsLeft ?? 0) > (before.1 ?? 0) { return }
        }
    }

    static func say(checkout failure: SnartAPI.Failure) -> String {
        switch failure {
        case .alreadyPro: "You're already on Pro."
        case .signedOut: "You're signed out. Sign in again first."
        case .network: "Can't reach Snart right now. Try again in a moment."
        default: "The payment page didn't open. Try again in a moment."
        }
    }

    // MARK: Debug

    /// `snartSim:<free|free-clone|pro|pro-new>[=<seconds>]`, `snartSim:out`, `snartSim:off`.
    func simulate(_ arg: String) {
        let p = arg.split(separator: "=").map(String.init)
        switch p.first ?? "" {
        case "off":
            simulated = false
            email = Self.routes ? UserDefaults.standard.string(forKey: "snartEmail") : nil
            secondsLeft = nil
            outOfMinutes = false
        case "out":
            simulated = true
            email = email ?? "you@example.com"
            secondsLeft = 0
            outOfMinutes = true
            onOutOfMinutes?()
        case let kind:
            simulated = true
            email = "you@example.com"
            // `pro` has a clone, `pro-new` none yet; `free-clone` kept one from Pro.
            plan = kind.hasPrefix("pro") ? .pro : .free
            secondsLeft = Int(p.count > 1 ? p[1] : "") ?? 1800
            cloneVoiceId = kind == "pro" ? "simulated-clone" : nil
            hasClone = kind == "pro" || kind == "free-clone"
            outOfMinutes = false
        }
        version += 1
    }
}
