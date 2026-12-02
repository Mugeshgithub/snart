import Foundation
import Testing
@testable import Cicada

/// The hardened server's rules: meetings around paid calls, retries, busy services, audio limits,
/// signing out everywhere and deleting the account. In the account's serialized suite (shared stub).
extension KeyFiles.SnartAccountTests {
    private func signedInShared() {
        AIKey.save("t", SnartAccount.tokenFile)
    }

    private func snartLing() -> LingClient {
        let ling = LingClient()
        ling.session = SnartStub.session
        ling.config = { .snart }
        return ling
    }

    private static let beatOK = (200, #"{"secondsLeft":900}"#)

    @Test func newErrorsAreReadByCode() {
        func f(_ s: Int, _ b: String) -> SnartAPI.Failure? { SnartAPI.failure(status: s, data: Data(b.utf8)) }
        #expect(f(409, #"{"error":"no_meeting"}"#) == .noMeeting)
        #expect(f(409, #"{"error":"meeting_open"}"#) == .meetingOpen)
        #expect(f(409, #"{"error":"busy"}"#) == .busy)
        #expect(f(429, #"{"error":"slow_down"}"#) == .slowDown)
        #expect(f(429, #"{"error":"too_many"}"#) == .tooMany)
        #expect(f(502, #"{"error":"upstream","status":503}"#) == .upstream)
        #expect(f(502, #"{"error":"delete_failed"}"#) == .serviceFailed("delete_failed"))
        #expect(f(502, #"{"error":"clone_failed"}"#) == .cloneFailed)
        #expect(f(413, #"{"error":"too_large"}"#) == .tooLarge)
        #expect(f(400, #"{"error":"bad_audio"}"#) == .badAudio)
        #expect(f(400, #"{"error":"bad_meeting"}"#) == .badMeeting)
        #expect(f(400, #"{"error":"already_pro"}"#) == .alreadyPro)
    }

    @Test func newRequests() {
        let id = UUID()
        let end = api().endRequest(meeting: id)
        #expect(end.httpMethod == "POST")
        #expect(end.url?.path == "/api/meeting/end")
        #expect((try? JSONSerialization.jsonObject(with: end.httpBody ?? Data()) as? [String: String])?["meeting"] == id.uuidString.lowercased())
        let all = api().signOutRequest(everywhere: true)
        #expect(all.httpMethod == "DELETE")
        #expect(all.url?.absoluteString == "https://snart-api.cognivexai.eu/api/me?all=1")
        #expect(api().signOutRequest().url?.query == nil)
        let gone = api().deleteAccountRequest()
        #expect(gone.httpMethod == "DELETE")
        #expect(gone.url?.path == "/api/account")
        #expect(gone.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
    }

    @Test func noMeetingChecksInAndTriesOnce() async throws {
        signedInShared()
        defer { AIKey.remove(SnartAccount.tokenFile) }
        var translates = 0
        SnartStub.reset { path in
            if path.hasSuffix("/beat") { return Self.beatOK }
            translates += 1
            return translates == 1 ? (409, #"{"error":"no_meeting"}"#) : (200, LingStub.chatReply("Hello"))
        }
        let out = try await snartLing().chat(content: "Bonjour", instruction: "Translate.", priority: .translate)
        #expect(out == "Hello")
        #expect(SnartStub.seen.map(\.url.lastPathComponent) == ["beat", "translate", "beat", "translate"])
    }

    @Test func noMeetingTwiceIsNotRetriedAgain() async {
        signedInShared()
        defer { AIKey.remove(SnartAccount.tokenFile) }
        SnartStub.reset { path in path.hasSuffix("/beat") ? Self.beatOK : (409, #"{"error":"no_meeting"}"#) }
        _ = try? await snartLing().chat(content: "Bonjour", instruction: "Translate.", priority: .translate)
        #expect(SnartStub.seen.filter { $0.url.lastPathComponent == "translate" }.count == 2)
    }

    @Test func slowDownWaitsAndTriesOnce() async throws {
        signedInShared()
        defer { AIKey.remove(SnartAccount.tokenFile) }
        var translates = 0
        SnartStub.reset { path in
            if path.hasSuffix("/beat") { return Self.beatOK }
            translates += 1
            return translates == 1 ? (429, #"{"error":"slow_down"}"#) : (200, LingStub.chatReply("Hello"))
        }
        #expect(try await snartLing().chat(content: "Bonjour", instruction: "Translate.", priority: .translate) == "Hello")
        #expect(translates == 2)
    }

    @Test func upstreamIsBusyNeverSignedOutOrOutOfMinutes() {
        signedInShared()
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let account = SnartAccount()
        var busy = 0
        account.onBusy = { busy += 1 }
        account.onSignedOut = { Issue.record("signed out") }
        account.onOutOfMinutes = { Issue.record("out of minutes") }
        account.observe(.upstream)
        #expect(busy == 1)
        #expect(SnartAccount.token == "t")
        #expect(!account.outOfMinutes)
    }

    @Test func meetingOpenEndsThisAppsOldMeetingThenChecksIn() async {
        signedInShared()
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let account = SnartAccount()
        account.session = SnartStub.session
        let stale = UUID()
        account.staleMeeting = stale
        var beats = 0
        SnartStub.reset { path in
            if path.hasSuffix("/end") { return (200, #"{"ok":true,"secondsLeft":800}"#) }
            beats += 1
            return beats == 1 ? (409, #"{"error":"meeting_open"}"#) : Self.beatOK
        }
        #expect(await account.beat(UUID()))
        #expect(SnartStub.seen.map(\.url.lastPathComponent) == ["beat", "end", "beat"])
        let ended = (try? JSONSerialization.jsonObject(with: SnartStub.seen[1].body) as? [String: String])?["meeting"]
        #expect(ended == stale.uuidString.lowercased())
    }

    @Test func meetingOpenElsewhereWaitsOnceThenSaysSoQuietly() async {
        signedInShared()
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let account = SnartAccount()
        account.session = SnartStub.session
        account.staleMeeting = nil
        var elsewhere = 0
        account.onMeetingElsewhere = { elsewhere += 1 }
        account.onSignedOut = { Issue.record("signed out") }
        SnartStub.reset { _ in (409, #"{"error":"meeting_open"}"#) }
        #expect(await account.beat(UUID()) == false)
        #expect(SnartStub.seen.count == 2)
        #expect(elsewhere == 1)
    }

    @Test func endingAMeetingTellsTheServer() async {
        signedInShared()
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let account = SnartAccount()
        account.session = SnartStub.session
        SnartStub.reset { _ in (200, #"{"ok":true,"secondsLeft":1234}"#) }
        let id = UUID()
        await account.endMeeting(id)
        #expect(SnartStub.seen.last?.url.path == "/api/meeting/end")
        #expect(account.secondsLeft == 1234)
    }

    @Test func signingOutEverywhereEndsTheMeetingFirst() async throws {
        signedInShared()
        let account = SnartAccount()
        account.session = SnartStub.session
        SnartStub.reset { _ in (200, #"{"ok":true,"secondsLeft":10}"#) }
        _ = account.meter.beforePaidCall(now: Date())
        account.signOut(everywhere: true)
        #expect(SnartAccount.token == nil)
        for _ in 0..<50 where SnartStub.seen.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(SnartStub.seen.map(\.url.path) == ["/api/meeting/end", "/api/me"])
        #expect(SnartStub.seen.last?.url.query == "all=1")
        #expect(SnartStub.seen.last?.method == "DELETE")
    }

    @Test func deletingTheAccountSignsOutHere() async {
        signedInShared()
        let account = SnartAccount()
        account.session = SnartStub.session
        var changes = 0
        account.onChange = { changes += 1 }
        SnartStub.reset { _ in (200, #"{"ok":true}"#) }
        #expect(await account.deleteAccount() == nil)
        #expect(SnartStub.seen.last?.method == "DELETE")
        #expect(SnartStub.seen.last?.url.path == "/api/account")
        #expect(SnartAccount.token == nil)
        #expect(changes == 1)
    }

    @Test func aFailedAccountDeleteKeepsYouSignedIn() async {
        signedInShared()
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let account = SnartAccount()
        account.session = SnartStub.session
        SnartStub.reset { _ in (502, #"{"error":"delete_failed"}"#) }
        #expect(await account.deleteAccount() == .serviceFailed("delete_failed"))
        #expect(SnartAccount.token == "t")
    }

    // MARK: Audio limits

    private func wav(seconds: Double) -> Data { CloudHearing.wav(Array(repeating: 1, count: Int(seconds * 16_000))) }

    @Test func hearTakesOnly16kMono16BitAndAtMost30Seconds() {
        let short = wav(seconds: 4)
        #expect(SnartAudio.isHearWAV(short))
        #expect(SnartAudio.hearPieces(short) == [short])
        let long = wav(seconds: 65)
        let pieces = SnartAudio.hearPieces(long)
        #expect(pieces.count == 3)
        #expect(pieces.allSatisfy { SnartAudio.isHearWAV($0) && SnartAudio.seconds($0) <= 30 })
        #expect(pieces.reduce(0) { $0 + $1.count - 44 } == long.count - 44)
        // 44.1 kHz, or not a WAV at all: never sent.
        var other = short
        other.replaceSubrange(24..<28, with: withUnsafeBytes(of: UInt32(44_100).littleEndian) { Data($0) })
        #expect(!SnartAudio.isHearWAV(other))
        #expect(SnartAudio.hearPieces(Data("nope".utf8)).isEmpty)
    }

    @Test func aLongPressIsHeardInPieces() async throws {
        signedInShared()
        defer { AIKey.remove(SnartAccount.tokenFile) }
        ElevenLabs.session = SnartStub.session
        defer { ElevenLabs.session = .shared }
        SnartStub.reset { path in path.hasSuffix("/beat") ? Self.beatOK : (200, #"{"text":"vanakkam"}"#) }
        let text = try await ElevenLabs.transcribeViaSnart(wav(seconds: 40), language: "ta")
        #expect(text == "vanakkam vanakkam")
        #expect(SnartStub.seen.filter { $0.url.lastPathComponent == "hear" }.count == 2)
    }

    @Test func speakTakesAtMost1000Characters() {
        let sentence = "This is one sentence of a long answer. "
        let text = String(repeating: sentence, count: 70)
        let pieces = SnartAudio.speakPieces(text)
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { !$0.isEmpty && $0.count <= 1000 })
        #expect(pieces.allSatisfy { $0.hasSuffix(".") })
        #expect(pieces.joined(separator: " ") == text.trimmingCharacters(in: .whitespaces))
        #expect(SnartAudio.speakPieces("Short.") == ["Short."])
        #expect(SnartAudio.speakPieces(String(repeating: "a", count: 2500)).map(\.count) == [1000, 1000, 500])
    }
}
