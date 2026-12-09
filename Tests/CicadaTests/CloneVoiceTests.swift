import Foundation
import Testing
@testable import Cicada

/// "Create your voice": the requests, the errors, the length rules, and which voice speaks after.
/// In the account's serialized suite: they share the stub server and the token file.
extension KeyFiles.SnartAccountTests {
    private func signedIn() -> SnartAccount {
        AIKey.save("t", SnartAccount.tokenFile)
        let account = SnartAccount()
        account.session = SnartStub.session
        return account
    }

    // MARK: Requests

    @Test func cloneIsMultipartWithConsentAndTheFile() {
        let audio = Data([1, 2, 3, 4])
        let r = api().cloneRequest(audio: audio, boundary: "B")
        #expect(r.httpMethod == "POST")
        #expect(r.url?.path == "/api/clone")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(r.value(forHTTPHeaderField: "X-Snart-Device") == SnartDevice.hash(platformUUID: "TEST-UUID"))
        #expect(r.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        let body = String(decoding: r.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("--B\r\nContent-Disposition: form-data; name=\"consent\"\r\n\r\nyes\r\n"))
        #expect(body.contains("name=\"consentVersion\"\r\n\r\n2026-11-27\r\n"))
        #expect(body.contains("name=\"file\"; filename=\"voice.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n"))
        #expect(body.hasSuffix("\r\n--B--\r\n"))
        #expect(r.httpBody?.range(of: audio) != nil)
    }

    @Test func deleteRequest() {
        let r = api().deleteCloneRequest()
        #expect(r.httpMethod == "DELETE")
        #expect(r.url?.path == "/api/clone")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
    }

    @Test func cloneErrors() {
        func f(_ s: Int, _ b: String) -> SnartAPI.Failure? { SnartAPI.failure(status: s, data: Data(b.utf8)) }
        #expect(f(403, #"{"error":"needs_pro"}"#) == .needsPro)
        #expect(f(400, #"{"error":"needs_consent"}"#) == .needsConsent)
        #expect(f(400, #"{"error":"bad_request"}"#) == .badRequest)
        #expect(f(502, #"{"error":"clone_failed"}"#) == .cloneFailed)
        // Each failure gets one calm line that says nothing was made.
        for failure in [SnartAPI.Failure.needsPro, .needsConsent, .badRequest, .cloneFailed, .network] {
            #expect(!CloneUpload.say(failure).isEmpty)
        }
    }

    // MARK: Length rules

    @Test func atLeast45SecondsAndStopsAt3Minutes() {
        let fake = FakeCloneSource()
        let recorder = CloneRecorder(source: fake)
        recorder.start()
        #expect(recorder.phase == .recording)
        #expect(fake.started == 1)
        let url = recorder.url
        #expect(url.map { FileManager.default.fileExists(atPath: $0.path) } == true)
        recorder.elapsed(44.9)
        #expect(!recorder.canUpload)
        recorder.elapsed(CloneRecorder.maxSeconds + 1)
        // Stopped by itself, at the maximum.
        #expect(fake.stopped == 1)
        #expect(recorder.phase == .ready)
        #expect(recorder.seconds == CloneRecorder.maxSeconds)
        #expect(recorder.canUpload)
        recorder.discard()
        #expect(url.map { FileManager.default.fileExists(atPath: $0.path) } == false)
    }

    @Test func tooShortCantBeUploaded() {
        let recorder = CloneRecorder(source: FakeCloneSource())
        recorder.start()
        recorder.elapsed(30)
        recorder.stop()
        guard case .failed = recorder.phase else { Issue.record("expected failed, got \(recorder.phase)"); return }
        #expect(!recorder.canUpload)
        #expect(!CloneRecorder.longEnough(44.9))
        #expect(CloneRecorder.longEnough(45))
    }

    @Test func aMicThatWontStartSaysWhy() {
        let fake = FakeCloneSource()
        fake.fails = "No mic."
        let recorder = CloneRecorder(source: fake)
        recorder.start()
        #expect(recorder.phase == .failed("No mic."))
        #expect(recorder.url == nil)
    }

    // MARK: After

    @Test func aNewCloneIsChosenAndTheRecordingDeleted() async {
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let account = signedIn()
        account.pickedVoice = ElevenLabs.stock[2].id
        SnartStub.reset { path in
            path.hasSuffix("/clone") ? (200, #"{"cloneVoiceId":"clone-1"}"#)
                : (200, #"{"email":"a@b.eu","plan":"pro","secondsLeft":14000,"voices":{},"cloneVoiceId":"clone-1"}"#)
        }
        let recorder = CloneRecorder(source: FakeCloneSource())
        recorder.start()
        recorder.elapsed(60)
        recorder.stop()
        let file = recorder.url
        let upload = CloneUpload()
        await upload.run(recorder, account: account)
        #expect(upload.phase == .done)
        #expect(account.cloneVoiceId == "clone-1")
        #expect(account.pickedVoice == "clone-1")
        #expect(SnartAccount.voice == "clone-1")
        #expect(file.map { FileManager.default.fileExists(atPath: $0.path) } == false)
        #expect(SnartStub.seen.first?.url.path == "/api/clone")
    }

    @Test func aFailedCloneKeepsTheVoiceAndSaysSo() async {
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let account = signedIn()
        account.pickedVoice = ElevenLabs.stock[1].id
        SnartStub.reset { _ in (502, #"{"error":"clone_failed"}"#) }
        #expect(await account.createClone(audio: Data([1])) == .cloneFailed)
        #expect(account.pickedVoice == ElevenLabs.stock[1].id)
        // Too large never leaves the Mac.
        SnartStub.reset { _ in (200, "{}") }
        #expect(await account.createClone(audio: Data(count: SnartAPI.maxCloneBytes + 1)) == .tooLarge)
        #expect(SnartStub.seen.isEmpty)
    }

    @Test func deletingFallsBackToTheFirstStockVoice() async {
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let account = signedIn()
        account.pickedVoice = "clone-1"
        SnartStub.reset { _ in (200, #"{"ok":true}"#) }
        #expect(await account.deleteClone() == nil)
        #expect(SnartStub.seen.last?.method == "DELETE")
        #expect(account.cloneVoiceId == nil)
        #expect(account.pickedVoice == ElevenLabs.stock[0].id)
    }

    @Test func proEndingFallsBackToAStockVoice() async {
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let account = signedIn()
        account.pickedVoice = "clone-1"
        SnartStub.reset { _ in (200, #"{"email":"a@b.eu","plan":"free","secondsLeft":1800,"voices":{},"cloneVoiceId":null}"#) }
        await account.refresh()
        #expect(account.plan == .free)
        #expect(account.pickedVoice == ElevenLabs.stock[0].id)
        #expect(SnartAccount.voice == ElevenLabs.stock[0].id)
        // A stock voice stays as it was.
        account.pickedVoice = ElevenLabs.stock[3].id
        await account.refresh()
        #expect(account.pickedVoice == ElevenLabs.stock[3].id)
    }

    @Test func theCloneComesBackWithPro() async {
        defer { AIKey.remove(SnartAccount.tokenFile); UserDefaults.standard.removeObject(forKey: "snartWantsClone") }
        let account = signedIn()
        account.choose(voice: "clone-1")
        SnartStub.reset { _ in (200, #"{"email":"a@b.eu","plan":"free","secondsLeft":1800,"voices":{},"cloneVoiceId":null,"hasClone":true}"#) }
        await account.refresh()
        #expect(account.pickedVoice == ElevenLabs.stock[0].id)
        SnartStub.reset { _ in (200, #"{"email":"a@b.eu","plan":"pro","secondsLeft":14000,"voices":{},"cloneVoiceId":"clone-1"}"#) }
        await account.refresh()
        #expect(account.pickedVoice == "clone-1")
        #expect(SnartAccount.voice == "clone-1")
        // A stock voice picked by hand stays, Pro or not.
        account.choose(voice: ElevenLabs.stock[4].id)
        await account.refresh()
        #expect(account.pickedVoice == ElevenLabs.stock[4].id)
    }

    @Test func freeMakesAVoiceThatComesInWithPro() async {
        defer { AIKey.remove(SnartAccount.tokenFile); UserDefaults.standard.removeObject(forKey: "snartWantsClone") }
        let account = signedIn()
        account.choose(voice: ElevenLabs.stock[2].id)
        SnartStub.reset { path in
            path.hasSuffix("/clone") ? (200, #"{"cloneVoiceId":"clone-1"}"#)
                : (200, #"{"email":"a@b.eu","plan":"free","secondsLeft":1800,"voices":{},"cloneVoiceId":null,"hasClone":true}"#)
        }
        #expect(await account.createClone(audio: Data([1])) == nil)
        // Free: made and kept, a stock voice still speaks on calls.
        #expect(account.hasClone)
        #expect(SnartAccount.voice == ElevenLabs.stock[2].id)
        SnartStub.reset { _ in (200, #"{"email":"a@b.eu","plan":"pro","secondsLeft":10800,"voices":{},"cloneVoiceId":"clone-1"}"#) }
        await account.refresh()
        #expect(account.pickedVoice == "clone-1")
    }

    @Test func freeVoicesFullIsSaidPlainly() {
        #expect(SnartAPI.failure(status: 503, data: Data(#"{"error":"free_clones_full"}"#.utf8)) == .freeClonesFull)
        #expect(CloneUpload.say(.freeClonesFull).contains("go Pro"))
    }

    // MARK: A clone kept on Free

    @Test func hasCloneIsParsedOnEveryPlan() {
        let free = SnartMe.parse(Data(#"{"email":"a@b.eu","plan":"free","secondsLeft":10,"voices":{},"cloneVoiceId":null,"hasClone":true}"#.utf8))
        #expect(free?.hasClone == true)
        #expect(free?.cloneVoiceId == nil)
        let none = SnartMe.parse(Data(#"{"email":"a@b.eu","plan":"free","secondsLeft":10,"voices":{},"hasClone":false}"#.utf8))
        #expect(none?.hasClone == false)
        // An older server without the field: a Pro clone id still means there is one.
        let older = SnartMe.parse(Data(#"{"email":"a@b.eu","plan":"pro","secondsLeft":10,"voices":{},"cloneVoiceId":"c"}"#.utf8))
        #expect(older?.hasClone == true)
    }

    @Test func aKeptCloneShowsOnlyOnFree() {
        #expect(VoiceSettings.showsKeptClone(plan: .free, hasClone: true))
        #expect(!VoiceSettings.showsKeptClone(plan: .free, hasClone: false))
        #expect(!VoiceSettings.showsKeptClone(plan: .pro, hasClone: true))
    }

    @Test func aKeptCloneCanBeDeletedOnFree() async {
        defer { AIKey.remove(SnartAccount.tokenFile) }
        let account = signedIn()
        SnartStub.reset { path in
            path.hasSuffix("/me") ? (200, #"{"email":"a@b.eu","plan":"free","secondsLeft":10,"voices":{},"cloneVoiceId":null,"hasClone":true}"#)
                : (200, #"{"ok":true}"#)
        }
        await account.refresh()
        #expect(account.hasClone)
        #expect(VoiceSettings.showsKeptClone(plan: account.plan, hasClone: account.hasClone))
        #expect(await account.deleteClone() == nil)
        #expect(!account.hasClone)
        #expect(SnartStub.seen.last?.method == "DELETE")
    }
}
