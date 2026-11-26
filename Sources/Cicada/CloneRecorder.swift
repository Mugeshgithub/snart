// Copyright 2026 CognivexAI. Apache License 2.0.
import AVFoundation
import Foundation

/// Where the recording for "Create your voice" comes from. The app's is the real microphone;
/// tests and renders hand in a fake, so they never open one.
@MainActor
protocol CloneAudioSource: AnyObject {
    /// Starts writing to `url`; `level` gets 0…1 peaks. Throws a line for the user when it can't.
    func start(to url: URL, level: @escaping @MainActor (Float) -> Void) throws
    func stop()
}

/// Records the user reading aloud for their Snart voice: AAC in an M4A (44.1 or 48 kHz mono, about
/// 1 MB a minute, well under the server's 10 MB), at least 45 s, stopped by itself at 3 min. The
/// file is temporary and goes once uploaded or thrown away.
@MainActor
final class CloneRecorder: ObservableObject {
    enum Phase: Equatable { case idle, recording, ready, failed(String) }

    static let minSeconds = 45.0
    static let maxSeconds = 180.0

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var seconds: Double = 0
    @Published private(set) var level: Float = 0

    private let source: CloneAudioSource
    private(set) var url: URL?
    private var timer: Timer?
    private var started = Date()

    init(source: CloneAudioSource) { self.source = source }

    /// Long enough to make a good voice.
    static func longEnough(_ seconds: Double) -> Bool { seconds >= minSeconds }
    var canUpload: Bool { phase == .ready && Self.longEnough(seconds) }

    func start() {
        discard()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("snart-voice-\(UUID().uuidString).m4a")
        do {
            try source.start(to: url) { [weak self] in self?.level = $0 }
        } catch {
            phase = .failed((error as? CloneRecordError)?.line ?? "The microphone didn't start. Check it in System Settings.")
            return
        }
        self.url = url
        started = Date()
        seconds = 0
        phase = .recording
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.elapsed(Date().timeIntervalSince(self.started))
            }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    /// The clock moved on: stops by itself at the maximum.
    func elapsed(_ s: Double) {
        guard phase == .recording else { return }
        seconds = min(s, Self.maxSeconds)
        if s >= Self.maxSeconds { stop() }
    }

    func stop() {
        guard phase == .recording else { return }
        timer?.invalidate()
        timer = nil
        source.stop()
        level = 0
        phase = Self.longEnough(seconds) ? .ready
            : .failed("That was \(Int(seconds)) s. Read for at least \(Int(Self.minSeconds)) s, then stop.")
    }

    /// Throws the recording away (Re-record, Cancel, after the upload).
    func discard() {
        timer?.invalidate()
        timer = nil
        if phase == .recording { source.stop() }
        if let url { try? FileManager.default.removeItem(at: url) }
        url = nil
        seconds = 0
        level = 0
        phase = .idle
    }

    /// Debug renders only: show a state without recording.
    func show(_ phase: Phase, seconds: Double, level: Float = 0) {
        self.phase = phase
        self.seconds = seconds
        self.level = level
    }
}

struct CloneRecordError: Error { let line: String }

/// The real microphone: the one Snart hears "I speak" from, never the virtual mic.
@MainActor
final class MicCloneSource: CloneAudioSource {
    private let device: () -> OutputDevice?
    private var engine: AVAudioEngine?
    private nonisolated(unsafe) var file: AVAudioFile?
    private nonisolated(unsafe) var converter: AVAudioConverter?

    init(device: @escaping () -> OutputDevice?) { self.device = device }

    /// The chosen mic if it is a real one, else the first real one.
    private var realMic: OutputDevice? {
        if let d = device(), !d.isVirtualMic { return d }
        return AudioDevices.inputs().first { !$0.isVirtualMic }
    }

    func start(to url: URL, level: @escaping @MainActor (Float) -> Void) throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) != .denied else {
            throw CloneRecordError(line: "Snart can't use the microphone. Allow it in System Settings › Privacy.")
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        AudioDevices.pinInput(engine, to: realMic)
        let inFormat = input.inputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            throw CloneRecordError(line: "No sound from the microphone. Check it in System Settings.")
        }
        let rate = inFormat.sampleRate == 44100 ? 44100.0 : 48000.0
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000]
        guard let f = try? AVAudioFile(forWriting: url, settings: settings),
              let conv = AVAudioConverter(from: inFormat, to: f.processingFormat) else {
            throw CloneRecordError(line: "The recording couldn't start. Try again.")
        }
        file = f
        converter = conv
        let outFormat = f.processingFormat
        input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { [weak self] buffer, _ in
            guard let self, let conv = self.converter, let file = self.file else { return }
            let ratio = outFormat.sampleRate / buffer.format.sampleRate
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32)
            else { return }
            var fed = false
            conv.convert(to: out, error: nil) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            try? file.write(from: out)
            var peak: Float = 0
            if let ch = buffer.floatChannelData?[0] {
                for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(ch[i])) }
            }
            let shown = min(1, peak * 2.5)
            Task { @MainActor in level(shown) }
        }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            file = nil
            throw CloneRecordError(line: "The microphone didn't start: \(error.localizedDescription)")
        }
        self.engine = engine
        debugLog("voice clone: recording from \(AudioDevices.inputDevice(of: engine)) at \(Int(rate)) Hz")
    }

    func stop() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
        // Letting go of the file finishes the M4A.
        file = nil
        converter = nil
    }
}

/// Stands in for the microphone in tests and renders: writes a few bytes, hears nothing.
@MainActor
final class FakeCloneSource: CloneAudioSource {
    private(set) var started = 0
    private(set) var stopped = 0
    var fails: String?

    func start(to url: URL, level: @escaping @MainActor (Float) -> Void) throws {
        if let fails { throw CloneRecordError(line: fails) }
        started += 1
        try Data("fake".utf8).write(to: url)
        level(0.4)
    }

    func stop() { stopped += 1 }
}
