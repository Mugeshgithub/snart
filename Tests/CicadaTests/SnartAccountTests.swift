import Foundation
import Testing
@testable import Cicada

/// Stands in for Snart's server: keeps every request (body read from the stream) and answers by path.
final class SnartStub: URLProtocol, @unchecked Sendable {
    struct Seen { let method: String; let url: URL; let headers: [String: String]; let body: Data }
    nonisolated(unsafe) static var seen: [Seen] = []
    nonisolated(unsafe) static var respond: (String) -> (Int, String) = { _ in (200, "{}") }
    /// Answers by path and body instead, when set.
    nonisolated(unsafe) static var answer: ((String, Data) -> (Int, String))?
    private static let lock = NSLock()

    static func reset(_ respond: @escaping (String) -> (Int, String)) {
        lock.withLock { seen = []; self.respond = respond; answer = nil }
    }

    static var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SnartStub.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buf, maxLength: buf.count); if n <= 0 { break }; data.append(buf, count: n) }
            stream.close()
        }
        let (status, text) = Self.lock.withLock {
            Self.seen.append(Seen(method: request.httpMethod ?? "GET", url: request.url!,
                                  headers: request.allHTTPHeaderFields ?? [:], body: data))
            return Self.answer?(request.url!.path, data) ?? Self.respond(request.url!.path)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// The token shares `AIKey`'s state with the key tests: one at a time, in a temp folder.
extension KeyFiles {
@MainActor @Suite(.serialized) struct SnartAccountTests {
    let folder: URL
    let base = URL(string: "https://snart-api.cognivexai.eu/api/")!

    init() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("snart-key-\(UUID().uuidString)")
        AIKey.folderOverride = folder
        // Paid calls check in through the shared account: never the real network, a fresh meeting.
        SnartAccount.shared.session = SnartStub.session
        SnartAccount.shared.meter = MeetingMeter()
        SnartAccount.shared.staleMeeting = nil
        SnartAccount.slowDownWait = 0.01
        SnartAccount.meetingOpenWait = 0.01
    }

    private func json(_ data: Data?) -> [String: Any] {
        (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
    }

    func api(token: String? = "tok") -> SnartAPI {
        SnartAPI(base: base, token: token, device: SnartDevice.hash(platformUUID: "TEST-UUID"), session: SnartStub.session)
    }

    // MARK: Device

    @Test func deviceHashIsLowercaseSha256OfThePrefixedUUID() {
        // shasum -a 256 of "snart-device:00000000-0000-0000-0000-000000000000"
        #expect(SnartDevice.hash(platformUUID: "00000000-0000-0000-0000-000000000000")
                == "6cef3c51604a78c03165ef40169eeabab9efd9a300075599517ea803a47ce419")
        let h = SnartDevice.current
        #expect(h.count == 64)
        #expect(h.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(SnartDevice.hash(platformUUID: "A") != SnartDevice.hash(platformUUID: "B"))
    }

    // MARK: Requests

    @Test func everyRequestCarriesTheTokenAndDevice() {
        let r = api().meRequest()
        #expect(r.httpMethod == "GET")
        #expect(r.url?.absoluteString == "https://snart-api.cognivexai.eu/api/me")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(r.value(forHTTPHeaderField: "X-Snart-Device") == SnartDevice.hash(platformUUID: "TEST-UUID"))
        // Signing in starts without a token.
        #expect(api(token: nil).startRequest(email: "a@b.eu").value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func authRequests() {
        let start = api(token: nil).startRequest(email: "a@b.eu")
        #expect(start.httpMethod == "POST")
        #expect(start.url?.path == "/api/auth/start")
        #expect(json(start.httpBody)["email"] as? String == "a@b.eu")
        let verify = api(token: nil).verifyRequest(email: "a@b.eu", code: "123456")
        #expect(verify.url?.path == "/api/auth/verify")
        #expect(json(verify.httpBody)["code"] as? String == "123456")
        #expect(verify.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let out = api().signOutRequest()
        #expect(out.httpMethod == "DELETE")
        #expect(out.url?.path == "/api/me")
    }

    @Test func beatAndCheckoutRequests() {
        let id = UUID()
        let beat = api().beatRequest(meeting: id)
        #expect(beat.url?.path == "/api/meeting/beat")
        #expect(json(beat.httpBody)["meeting"] as? String == id.uuidString.lowercased())
        let pro = api().checkoutRequest(.pro)
        #expect(pro.url?.path == "/api/upgrade/link")
        #expect(json(pro.httpBody)["item"] as? String == "pro")
        #expect(json(api().checkoutRequest(.hour).httpBody)["item"] as? String == "hour")
    }

    @Test func cancellingProAndWhenItEnds() {
        let cancel = api().cancelProRequest(keep: false)
        #expect(cancel.url?.path == "/api/billing/cancel" && cancel.httpMethod == "POST")
        #expect(json(cancel.httpBody)["keep"] == nil)
        #expect(json(api().cancelProRequest(keep: true).httpBody)["keep"] as? Bool == true)
        // A cancelled Pro says when it ends, with or without milliseconds; a renewing one doesn't.
        let ends = SnartMe.parse(Data(#"{"email":"a@b.eu","plan":"pro","secondsLeft":60,"proEndsAt":"2027-01-02T10:00:00.000Z"}"#.utf8))
        #expect(ends?.proEndsAt == Date(timeIntervalSince1970: 1_798_884_000))
        #expect(SnartMe.parse(Data(#"{"email":"a@b.eu","plan":"pro","secondsLeft":60,"proEndsAt":"2027-01-02T10:00:00Z"}"#.utf8))?.proEndsAt != nil)
        #expect(SnartMe.parse(Data(#"{"email":"a@b.eu","plan":"pro","secondsLeft":60,"proEndsAt":null}"#.utf8))?.proEndsAt == nil)
        #expect(AccountCard.proLine(endsAt: nil) == "Renews every month. 30 extra minutes €3.")
    }

    @Test func hearIsMultipartWithFileAndLanguage() {
        let wav = CloudHearing.wav(Array(repeating: 0, count: 1600))
        let r = api().hearRequest(wav: wav, language: "ta", boundary: "B")
        #expect(r.url?.path == "/api/hear")
        #expect(r.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        let body = String(decoding: r.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("name=\"language\"\r\n\r\nta\r\n"))
        #expect(body.contains("name=\"file\"; filename=\"audio.wav\""))
        #expect((r.httpBody?.count ?? 0) > wav.count)
    }

    @Test func speakSendsTextAndVoice() {
        let r = api().speakRequest(text: "Bonjour", voice: "Xb7hH8MSUJpSbSDYk0k2")
        #expect(r.url?.path == "/api/speak")
        let b = json(r.httpBody)
        #expect(b["text"] as? String == "Bonjour")
        #expect(b["voice"] as? String == "Xb7hH8MSUJpSbSDYk0k2")
    }

    /// Signed in, translation is the same OpenRouter-style chat body, at /api/translate, with the
    /// session token and the device.
    @Test func translationGoesToTheServerWithTheToken() async throws {
        AIKey.save("session-token", SnartAccount.tokenFile)
        defer { AIKey.remove(SnartAccount.tokenFile) }
        SnartStub.reset { path in path.hasSuffix("/beat") ? (200, #"{"secondsLeft":900}"#) : (200, LingStub.chatReply("Hello")) }
        let ling = LingClient()
        ling.session = SnartStub.session
        ling.config = { .snart }
        let out = try await ling.chat(content: "Bonjour", instruction: "Translate.", priority: .translate)
        #expect(out == "Hello")
        // The meeting checks in before the first paid call.
        #expect(SnartStub.seen.map(\.url.lastPathComponent) == ["beat", "translate"])
        let r = try #require(SnartStub.seen.last)
        #expect(r.url.absoluteString == SnartServer.api.absoluteString + "translate")
        #expect(r.headers["Authorization"] == "Bearer session-token")
        #expect(r.headers["X-Snart-Device"] == SnartDevice.current)
        let body = json(r.body)
        #expect(body["model"] as? String == "anthropic/claude-haiku-5.5")
        #expect((body["messages"] as? [[String: Any]])?.first?["content"] as? String == "Bonjour")
        #expect(body["max_tokens"] != nil)
    }

    // MARK: Errors

    @Test func errorsAreReadFromStatusAndBody() {
        func f(_ s: Int, _ b: String) -> SnartAPI.Failure? { SnartAPI.failure(status: s, data: Data(b.utf8)) }
        #expect(f(200, "{}") == nil)
        #expect(f(401, #"{"error":"signed_out"}"#) == .signedOut)
        #expect(f(402, #"{"error":"out_of_minutes","plan":"free"}"#) == .outOfMinutes(plan: "free"))
        #expect(f(400, #"{"error":"bad_email"}"#) == .badEmail)
        #expect(f(400, #"{"error":"disposable_email"}"#) == .disposableEmail)
        #expect(f(400, #"{"error":"bad_code"}"#) == .badCode)
        #expect(f(400, #"{"error":"bad_device"}"#) == .badDevice)
        #expect(f(429, #"{"error":"too_many"}"#) == .tooMany)
        #expect(f(403, #"{"error":"voice_needs_pro"}"#) == .voiceNeedsPro)
        #expect(f(500, "oops") == .http(500))
    }

    @Test func signInSavesTheTokenInAPrivateFile() async throws {
        SnartStub.reset { path in
            path.hasSuffix("auth/verify") ? (200, #"{"token":"t-123"}"#)
                : (200, #"{"email":"a@b.eu","plan":"free","secondsLeft":1500,"voices":{},"cloneVoiceId":null}"#)
        }
        let account = SnartAccount()
        account.session = SnartStub.session
        defer { AIKey.remove(SnartAccount.tokenFile) }
        #expect(await account.verify(email: "a@b.eu", code: "12 34 56") == nil)
        #expect(SnartAccount.token == "t-123")
        let file = folder.appendingPathComponent("ai-key-snart-session")
        let perms = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
        #expect(json(SnartStub.seen.first?.body)["code"] as? String == "123456")
        #expect(account.secondsLeft == 1500)
        #expect(account.minutesLeft == 25)
    }

    @Test func a401SignsOutAndA402StopsOnce() async {
        AIKey.save("t", SnartAccount.tokenFile)
        let account = SnartAccount()
        var stops = 0, outs = 0, changes = 0
        account.onOutOfMinutes = { stops += 1 }
        account.onSignedOut = { outs += 1 }
        account.onChange = { changes += 1 }
        account.observe(.outOfMinutes(plan: "pro"))
        account.observe(.outOfMinutes(plan: "pro"))
        #expect(stops == 1)
        #expect(account.outOfMinutes)
        #expect(account.plan == .pro)
        #expect(account.secondsLeft == 0)
        account.observe(.signedOut)
        #expect(outs == 1)
        #expect(changes == 1)
        #expect(SnartAccount.token == nil)
        #expect(!account.signedIn)
        // Already signed out: nothing more.
        account.observe(.signedOut)
        #expect(outs == 1)
    }

    @Test func aBeatUpdatesTheMinutesOrRunsOut() async {
        AIKey.save("t", SnartAccount.tokenFile)
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let account = SnartAccount()
        account.session = SnartStub.session
        SnartStub.reset { _ in (200, #"{"secondsLeft":540}"#) }
        await account.beat(UUID())
        #expect(account.secondsLeft == 540)
        #expect(MinutesLeftPill.shows(signedIn: true, secondsLeft: 540))
        var stopped = false
        account.onOutOfMinutes = { stopped = true }
        SnartStub.reset { _ in (402, #"{"error":"out_of_minutes","plan":"free"}"#) }
        await account.beat(UUID())
        #expect(stopped)
        #expect(account.outOfMinutes)
    }

    @Test func pillOnlyUnderTenMinutesWhenSignedIn() {
        #expect(!MinutesLeftPill.shows(signedIn: false, secondsLeft: 100))
        #expect(!MinutesLeftPill.shows(signedIn: true, secondsLeft: nil))
        #expect(!MinutesLeftPill.shows(signedIn: true, secondsLeft: 600))
        #expect(MinutesLeftPill.shows(signedIn: true, secondsLeft: 599))
        #expect(!MinutesLeftPill.shows(signedIn: true, secondsLeft: 0))
    }

    @Test func signedOutRoutesNothingThroughTheServer() {
        AIKey.remove(SnartAccount.tokenFile)
        #expect(!SnartAccount.routes)
        #expect(!ElevenLabs.viaSnart)
    }

    @Test func meParses() {
        let me = SnartMe.parse(Data(#"{"email":"a@b.eu","plan":"pro","secondsLeft":14400,"voices":{"x":"Alice"},"cloneVoiceId":"c1"}"#.utf8))
        #expect(me == SnartMe(email: "a@b.eu", plan: .pro, secondsLeft: 14400, voices: ["x": "Alice"], cloneVoiceId: "c1", hasClone: true))
        #expect(AccountCard.line(plan: .pro, minutes: 240) == "Pro · 4 h left this month")
        #expect(AccountCard.line(plan: .free, minutes: 24) == "Free · 24 min left this month")
    }

    // MARK: Check-ins

    @Test func beatsAtStartThenEvery30Seconds() {
        var m = MeetingMeter()
        let t0 = Date(timeIntervalSince1970: 1000)
        guard case .beat(let first)? = m.tick(active: true, now: t0) else { Issue.record("no first beat"); return }
        #expect(m.tick(active: true, now: t0 + 1) == nil)
        #expect(m.tick(active: true, now: t0 + 29.9) == nil)
        #expect(m.tick(active: true, now: t0 + 30) == .beat(first))
        #expect(m.tick(active: true, now: t0 + 45) == nil)
        #expect(m.tick(active: true, now: t0 + 60) == .beat(first))
    }

    @Test func noBeatWhileIdleAndTheMeetingEndsAfterAPause() {
        var m = MeetingMeter()
        let t0 = Date(timeIntervalSince1970: 1000)
        #expect(m.tick(active: false, now: t0) == nil)
        #expect(m.meeting == nil)
        guard case .beat(let first)? = m.tick(active: true, now: t0) else { Issue.record("no first beat"); return }
        // A short pause between sentences is the same meeting; nothing is sent while idle.
        #expect(m.tick(active: false, now: t0 + 40) == nil)
        #expect(m.tick(active: true, now: t0 + 50) == .beat(first))
        // A long one ends it, on the server too; the next has a new id.
        #expect(m.tick(active: false, now: t0 + 50 + MeetingMeter.grace) == .end(first))
        #expect(m.meeting == nil)
        guard case .beat(let second)? = m.tick(active: true, now: t0 + 400) else { Issue.record("no beat"); return }
        #expect(second != first)
    }

    @Test func afterListeningStopsTheMeetingEndsSoon() {
        var m = MeetingMeter()
        let t0 = Date(timeIntervalSince1970: 1000)
        guard case .beat(let id)? = m.tick(active: true, now: t0) else { Issue.record("no beat"); return }
        // The final notes' call keeps it a little longer.
        _ = m.beforePaidCall(now: t0 + 5)
        #expect(m.tick(active: false, now: t0 + 5 + MeetingMeter.windDown - 1, grace: MeetingMeter.windDown) == nil)
        #expect(m.tick(active: false, now: t0 + 5 + MeetingMeter.windDown, grace: MeetingMeter.windDown) == .end(id))
    }

    @Test func aPaidCallChecksInOnlyWhenTheMeetingIsntOpen() {
        var m = MeetingMeter()
        let t0 = Date(timeIntervalSince1970: 1000)
        let id = m.beforePaidCall(now: t0)
        #expect(id != nil)
        m.took(id!, at: t0)
        #expect(m.beforePaidCall(now: t0 + 30) == nil)
        // Same meeting, checked in again once the last check-in is old.
        #expect(m.beforePaidCall(now: t0 + MeetingMeter.openFor + 1) == id)
        m.took(id!, at: t0 + 61)
        m.lost()
        #expect(m.beforePaidCall(now: t0 + 62) == id)
    }
}
}
