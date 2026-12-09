// Copyright 2026 CognivexAI. Apache License 2.0.
import Foundation

/// The user's own voice, cloned on elevenlabs.io, speaking translations into the room in place of
/// Ling's clone: Flash starts in a few hundred ms whatever the length, and one voice speaks every
/// language (Tamil too). The key lives in its 0600 file like the AI service's (`AIKey`); the voice
/// id is no secret.
enum ElevenLabs {
    /// Stored in `speakVoices` for each language it speaks.
    static let id = "eleven"
    /// Multilingual over Flash: a clone speaking another language sounded rough on Flash, for
    /// about 0.15 s more before the first sound.
    static let model = "eleven_multilingual_v2"
    /// Languages Multilingual v2 doesn't speak: Flash does, told the language (as the server does).
    static let flashOnly: Set<String> = ["vi", "hu", "no"]
    /// Neither speaks these: v3 does, a little slower to start (as the server does).
    static let v3Only: Set<String> = ["ml", "te", "kn", "bn", "mr", "gu", "pa"]
    static func model(for language: String?) -> String {
        guard let code = language.map(languageCode) else { return model }
        if flashOnly.contains(code) { return "eleven_flash_v2_5" }
        return v3Only.contains(code) ? "eleven_v3" : model
    }
    /// "zh-CN" → "zh", "vi" → "vi".
    static func languageCode(_ language: String) -> String { String(language.prefix(2)).lowercased() }
    private static let service = "elevenlabs"

    static var key: String? { AIKey.read(service) }
    /// The user's own voice id (their key's). Signed in to Snart, `SnartAccount.voice` speaks instead.
    static var voice: String? {
        let v = UserDefaults.standard.string(forKey: "elevenVoice")?.trimmingCharacters(in: .whitespaces)
        return v?.isEmpty == false ? v : nil
    }
    /// Signed in, the voice and Scribe go through Snart's server; else the user's key.
    static var viaSnart: Bool { SnartAccount.routes }
    static var configured: Bool { viaSnart || (key != nil && voice != nil) }

    /// A nil or empty `key` keeps the one saved.
    @discardableResult
    static func save(key: String?, voice: String) -> Bool {
        UserDefaults.standard.set(voice.trimmingCharacters(in: .whitespaces), forKey: "elevenVoice")
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return self.key != nil }
        return AIKey.save(key, service)
    }

    static func remove() {
        AIKey.remove(service)
        UserDefaults.standard.removeObject(forKey: "elevenVoice")
    }

    /// Ready-made ElevenLabs voices that speak every language: the free plan's choice, and a
    /// voice for anyone without a clone. Anything else in `elevenVoice` is the user's own clone.
    static let stock: [(id: String, name: String)] = [
        ("Xb7hH8MSUJpSbSDYk0k2", "Alice · female"), ("EXAVITQu4vr4xnSDxMaL", "Sarah · female"),
        ("XrExE9yKIg1WjnnlVkGX", "Matilda · female"), ("nPczCjzI2devNBz1zQrb", "Brian · male"),
        ("onwK4e9ZLuTAKqWW03F9", "Daniel · male"), ("TX3LPaxmHKxFdv7VOQHJ", "Liam · male"),
    ]
    static func isStock(_ voice: String?) -> Bool { stock.contains { $0.id == voice } }

    static var option: VoiceOption {
        VoiceOption(id: id, name: L("我的声音"), tags: ["ElevenLabs"], kind: .cloud("eleven"))
    }

    /// Scribe hears what the Mac can't (Tamil): the text of a 16 kHz WAV in `language` (ISO 639-1).
    static func transcribe(_ wav: Data, language: String) async throws -> String {
        if viaSnart { return try await transcribeViaSnart(wav, language: language) }
        guard let key, let url = URL(string: "https://api.elevenlabs.io/v1/speech-to-text") else { throw LingClient.Failure.noKey }
        let boundary = "snart-" + UUID().uuidString
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model_id", "scribe_v1")
        field("language_code", language)
        field("tag_audio_events", "false")
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue(key, forHTTPHeaderField: "xi-api-key")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let started = Date()
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            debugLog("elevenlabs stt: HTTP \(status) \(String(decoding: data.prefix(300), as: UTF8.self))")
            throw status == 401 ? LingClient.Failure.invalidKey : status == 429 ? LingClient.Failure.rateLimited : LingClient.Failure.http(status)
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let text = root["text"] as? String else {
            throw LingClient.Failure.parse
        }
        debugLog(String(format: "elevenlabs stt: %.1f s of audio heard in %.2f s", Double(wav.count - 44) / 32_000, Date().timeIntervalSince(started)))
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Scribe through Snart's server: the same JSON back, the minutes counted there.
    /// It takes a 16 kHz mono 16-bit WAV of at most 30 s: a longer press goes as 29 s pieces.
    static func transcribeViaSnart(_ wav: Data, language: String) async throws -> String {
        guard let token = SnartAccount.token else { throw LingClient.Failure.noKey }
        let pieces = SnartAudio.hearPieces(wav)
        guard !pieces.isEmpty else {
            debugLog("snart hear: not a 16 kHz mono 16-bit WAV, not sent")
            throw LingClient.Failure.parse
        }
        let started = Date()
        var texts: [String] = []
        for piece in pieces {
            var req = SnartAPI(token: token).hearRequest(wav: piece, language: language)
            req.timeoutInterval = 15
            let (data, response) = try await SnartPaid.data(for: req, session: session)
            let status = response.statusCode
            guard status == 200 else {
                debugLog("snart hear: HTTP \(status) \(SnartAPI.failure(status: status, data: data).map { "\($0)" } ?? "")")
                SnartAccount.report(status: status, data: data)
                throw status == 401 ? LingClient.Failure.invalidKey : status == 429 ? LingClient.Failure.rateLimited : LingClient.Failure.http(status)
            }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let text = root["text"] as? String else {
                throw LingClient.Failure.parse
            }
            texts.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        debugLog(String(format: "snart hear: %.1f s of audio heard in %.2f s", SnartAudio.seconds(wav), Date().timeIntervalSince(started)))
        return texts.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Calls to Snart's server go through this (tests swap in a stub).
    nonisolated(unsafe) static var session: URLSession = .shared

    /// Opens the connection while you are still talking, so the voice's first chunk doesn't wait on a handshake.
    static func warm() {
        if viaSnart {
            var req = URLRequest(url: SnartServer.base)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 5
            Task { _ = try? await URLSession.shared.data(for: req) }
            return
        }
        guard configured, let url = URL(string: "https://api.elevenlabs.io/v1/models") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 5
        Task { _ = try? await URLSession.shared.data(for: req) }
    }

    /// `text` as raw 24 kHz mono 16-bit PCM chunks, the format `SpeakEngine` plays a stream in.
    /// `ownVoicePreview`: the account's clone saying the server's fixed sentence instead (any plan).
    static func speech(_ text: String, language: String? = nil, ownVoicePreview: Bool = false) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                let snart = viaSnart
                var reqs: [URLRequest] = []
                if snart {
                    // The server streams the same pcm_24000 bytes, in the account's voice, up to
                    // 1000 characters a call: a longer text goes in pieces, one after another.
                    guard let token = SnartAccount.token else { cont.finish(throwing: LingClient.Failure.noKey); return }
                    let voice = SnartAccount.voice
                    reqs = ownVoicePreview ? [SnartAPI(token: token).clonePreviewRequest(language: language)]
                        : SnartAudio.speakPieces(text).map { SnartAPI(token: token).speakRequest(text: $0, voice: voice, language: language) }
                } else {
                    guard let key, let voice,
                          var url = URLComponents(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voice)/stream")
                    else { cont.finish(throwing: LingClient.Failure.noKey); return }
                    url.queryItems = [URLQueryItem(name: "output_format", value: "pcm_24000")]
                    var req = URLRequest(url: url.url!)
                    req.httpMethod = "POST"
                    req.setValue(key, forHTTPHeaderField: "xi-api-key")
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    let chosen = Self.model(for: language)
                    var body = ["text": text, "model_id": chosen]
                    if chosen != model, let language { body["language_code"] = languageCode(language) }
                    req.httpBody = try? JSONSerialization.data(withJSONObject: body)
                    reqs = [req]
                }
                let started = Date()
                do {
                    var first: Double?
                    for var req in reqs {
                        req.timeoutInterval = 15
                        let bytes: URLSession.AsyncBytes
                        let status: Int
                        var detail = Data()
                        if snart {
                            let reply = try await SnartPaid.bytes(for: req, session: session)
                            (bytes, status, detail) = (reply.0, reply.1.statusCode, reply.2)
                        } else {
                            let (b, response) = try await URLSession.shared.bytes(for: req)
                            bytes = b
                            status = (response as? HTTPURLResponse)?.statusCode ?? 0
                            if status != 200 { for try await b in bytes { detail.append(b); if detail.count >= 300 { break } } }
                        }
                        guard status == 200 else {
                            // Its error JSON says why (quota_exceeded, voice_not_found); it never carries the key.
                            debugLog("elevenlabs: HTTP \(status) \(String(decoding: detail.prefix(300), as: UTF8.self))")
                            if snart { SnartAccount.report(status: status, data: detail) }
                            throw status == 401 ? LingClient.Failure.invalidKey : LingClient.Failure.http(status)
                        }
                        // Handed on in 0.1 s pieces so playback starts with the first.
                        var chunk = Data()
                        chunk.reserveCapacity(4800)
                        for try await b in bytes {
                            chunk.append(b)
                            if chunk.count >= 4800 {
                                if first == nil { first = Date().timeIntervalSince(started) }
                                cont.yield(chunk)
                                chunk.removeAll(keepingCapacity: true)
                            }
                        }
                        if !chunk.isEmpty { cont.yield(chunk) }
                    }
                    debugLog(String(format: "elevenlabs: %d chars, first audio %.2f s", text.count, first ?? Date().timeIntervalSince(started)))
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}
