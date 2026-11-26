// Copyright 2026 CognivexAI. Apache License 2.0.
import Foundation

/// A WebSocket as Live mode uses it: text frames out and in. The app's is URLSession's; tests use
/// a fake, so nothing goes on the network.
protocol LiveSocket: AnyObject, Sendable {
    func send(_ text: String) async throws
    /// The next text frame; throws once the socket is closed.
    func receive() async throws -> String
    func close()
}

final class URLSessionLiveSocket: LiveSocket, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    /// `request` carries the URL and its headers (the user's key, never logged).
    init(_ request: URLRequest, session: URLSession = .shared) {
        task = session.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        task.resume()
    }

    func send(_ text: String) async throws { try await task.send(.string(text)) }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let s): return s
        case .data(let d): return String(decoding: d, as: UTF8.self)
        @unknown default: return ""
        }
    }

    func close() { task.cancel(with: .normalClosure, reason: nil) }
}

/// What opens Live mode's sockets: the user's own ElevenLabs key today (`ElevenLabs.key`), a
/// single-use token from Snart's server later.
protocol LiveConnector: Sendable {
    func transcriber() throws -> LiveSocket
    func voice(_ voiceID: String, model: String) throws -> LiveSocket
}

struct OwnKeyConnector: LiveConnector {
    var key: () -> String?
    var session: URLSession = .shared

    func transcriber() throws -> LiveSocket {
        guard let key = key() else { throw LingClient.Failure.noKey }
        var req = URLRequest(url: ScribeRealtime.url())
        req.setValue(key, forHTTPHeaderField: "xi-api-key")
        return URLSessionLiveSocket(req, session: session)
    }

    func voice(_ voiceID: String, model: String) throws -> LiveSocket {
        guard let key = key() else { throw LingClient.Failure.noKey }
        var req = URLRequest(url: VoiceStream.url(voice: voiceID, model: model))
        req.setValue(key, forHTTPHeaderField: "xi-api-key")
        return URLSessionLiveSocket(req, session: session)
    }
}

// MARK: - Scribe v2 Realtime

/// ElevenLabs realtime speech-to-text (`wss://api.elevenlabs.io/v1/speech-to-text/realtime`,
/// docs 2026-11): 16 kHz PCM in base64 `input_audio_chunk`s; the server's voice activity detection
/// commits an utterance after a pause. Partial transcripts come as it hears; the committed one
/// with timestamps carries the detected `language_code`.
enum ScribeRealtime {
    static let model = "scribe_v2_realtime"
    /// Silence that commits an utterance.
    static let commitSilence = 0.8

    static func url(base: String = "wss://api.elevenlabs.io") -> URL {
        var c = URLComponents(string: base + "/v1/speech-to-text/realtime")!
        c.queryItems = [
            URLQueryItem(name: "model_id", value: model),
            URLQueryItem(name: "audio_format", value: "pcm_16000"),
            URLQueryItem(name: "commit_strategy", value: "vad"),
            URLQueryItem(name: "vad_silence_threshold_secs", value: String(commitSilence)),
            URLQueryItem(name: "include_timestamps", value: "true"),
            URLQueryItem(name: "include_language_detection", value: "true"),
        ]
        return c.url!
    }

    /// One chunk of 16 kHz mono 16-bit PCM.
    static func chunk(_ pcm: Data) -> String {
        let obj: [String: Any] = ["message_type": "input_audio_chunk", "audio_base_64": pcm.base64EncodedString(),
                                  "commit": false, "sample_rate": 16000]
        return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    enum Event: Equatable {
        case started
        case partial(String)
        /// `language`: only on the message with timestamps.
        case committed(String, language: String?)
        case failed(String)
        case other
    }

    static func parse(_ text: String) -> Event {
        guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let type = root["message_type"] as? String else { return .other }
        switch type {
        case "session_started": return .started
        case "partial_transcript": return .partial(root["text"] as? String ?? "")
        case "committed_transcript_with_timestamps":
            return .committed(root["text"] as? String ?? "", language: root["language_code"] as? String)
        case "committed_transcript", "warning": return .other
        default:
            // Every error type carries `error`: auth_error, quota_exceeded, rate_limited…
            return root["error"] != nil ? .failed(type) : .other
        }
    }
}

// MARK: - Text-to-speech, input streaming

/// ElevenLabs text-to-speech over a WebSocket with input streaming
/// (`/v1/text-to-speech/{voice_id}/stream-input`, docs 2026-11): text goes in as it is
/// translated, raw 24 kHz PCM comes back. Each phrase is sent with `flush` so its audio starts at
/// once instead of waiting for more text.
enum VoiceStream {
    static func url(voice: String, model: String, base: String = "wss://api.elevenlabs.io") -> URL {
        var c = URLComponents(string: base + "/v1/text-to-speech/\(voice)/stream-input")!
        c.queryItems = [
            URLQueryItem(name: "model_id", value: model),
            URLQueryItem(name: "output_format", value: "pcm_24000"),
            URLQueryItem(name: "inactivity_timeout", value: "120"),
        ]
        return c.url!
    }

    /// The first message: one space, and audio made from shorter runs of text than the default.
    static let open = #"{"text":" ","generation_config":{"chunk_length_schedule":[50,90,120,150]}}"#

    /// A phrase, ending in the single space the API asks for, flushed so it is spoken now.
    static func phrase(_ text: String) -> String {
        let obj: [String: Any] = ["text": text.trimmingCharacters(in: .whitespaces) + " ", "flush": true]
        return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    static let close = #"{"text":""}"#

    enum Event: Equatable {
        case audio(Data)
        case final
        case failed(String)
        case other
    }

    static func parse(_ text: String) -> Event {
        guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return .other }
        if let b64 = root["audio"] as? String, let data = Data(base64Encoded: b64), !data.isEmpty { return .audio(data) }
        if root["isFinal"] as? Bool == true { return .final }
        if let error = root["error"] ?? root["message"] { return .failed("\(error)") }
        return .other
    }
}
