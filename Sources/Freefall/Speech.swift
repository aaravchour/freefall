import AVFoundation
import Foundation
import Speech

/// Thread-safe holder for the current recognition request, written from the
/// main actor and read from the audio thread.
private final class AudioSink: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var muted = false

    func set(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock(); self.request = request; lock.unlock()
    }

    func setMuted(_ muted: Bool) {
        lock.lock(); self.muted = muted; lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let target = muted ? nil : request
        lock.unlock()
        target?.append(buffer)
    }
}

/// Always-on, on-device speech recognition. Emits partial transcripts while the
/// user talks and a final transcript after a short pause.
@MainActor
final class SpeechListener {
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let sink = AudioSink()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latest = ""
    private var generation = 0
    private var silenceTimer: Timer?
    private(set) var isRunning = false

    /// Pause after speech before the utterance counts as finished. Long
    /// enough that a breath mid-sentence doesn't split one command in two.
    var endOfSpeechDelay: TimeInterval = 1.2

    var muted = false {
        didSet { sink.setMuted(muted) }
    }

    func start() throws {
        guard !isRunning else { return }
        guard let recognizer, recognizer.isAvailable else {
            throw NSError(domain: "Freefall", code: 1, userInfo: [NSLocalizedDescriptionKey: "Speech recognition isn't available."])
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let sink = self.sink
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            sink.append(buffer)
        }
        engine.prepare()
        try engine.start()
        isRunning = true
        beginUtterance()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        silenceTimer?.invalidate()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        task?.cancel()
        sink.set(nil)
        request = nil
        task = nil
        latest = ""
    }

    private func beginUtterance() {
        guard isRunning, let recognizer else { return }
        generation += 1
        let current = generation
        latest = ""
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true // audio never leaves the Mac
        }
        self.request = request
        sink.set(request)
        task = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                self?.handle(text: text, isFinal: isFinal, failed: failed, generation: current)
            }
        }
    }

    private func handle(text: String?, isFinal: Bool, failed: Bool, generation: Int) {
        guard generation == self.generation, isRunning else { return }
        if let text, !text.isEmpty, text != latest {
            latest = text
            onPartial?(text)
            silenceTimer?.invalidate()
            silenceTimer = Timer.scheduledTimer(withTimeInterval: endOfSpeechDelay, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.finishUtterance(generation: generation) }
            }
        }
        if isFinal || failed {
            finishUtterance(generation: generation)
        }
    }

    private func finishUtterance(generation: Int) {
        guard generation == self.generation else { return }
        silenceTimer?.invalidate()
        let text = latest.trimmingCharacters(in: .whitespacesAndNewlines)
        request?.endAudio()
        task?.cancel()
        beginUtterance()
        if !text.isEmpty { onFinal?(text) }
    }
}

/// Spoken replies. The microphone is muted while Freefall talks so it doesn't
/// hear itself.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    var onSpeakingChanged: ((Bool) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func say(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = 0.53
        synthesizer.speak(utterance)
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor in self.onSpeakingChanged?(true) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    private func finished() {
        guard !synthesizer.isSpeaking else { return }
        // A short tail so the room echo doesn't get transcribed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, !self.synthesizer.isSpeaking else { return }
            self.onSpeakingChanged?(false)
        }
    }
}
