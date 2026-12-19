import AVFoundation
import AtlasCore
import Speech

/// Apple Speech (tr-TR): hears one utterance, finished by 1.3 s of silence.
@MainActor
final class SpeechListener: Listener {
    static let silence: TimeInterval = 1.3

    var onPartial: ((String) -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "tr-TR"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var continuation: CheckedContinuation<String?, Never>?
    private var latest = ""
    private var silenceTimer: Timer?
    private var timeoutTimer: Timer?
    private var generation = 0

    var isAvailable: Bool { recognizer?.isAvailable ?? false }
    var isOnDevice: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    /// nil when both permissions are granted, otherwise the Turkish guidance to show.
    static func requestPermissions() async -> String? {
        let speech = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else {
            return "Konuşma tanıma izni yok. Sistem Ayarları → Gizlilik ve Güvenlik → Konuşma Tanıma bölümünden ATLAS'a izin ver."
        }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            return "Mikrofon izni yok. Sistem Ayarları → Gizlilik ve Güvenlik → Mikrofon bölümünden ATLAS'a izin ver."
        }
        return nil
    }

    func listen(timeout: TimeInterval) async -> String? {
        finish(nil)
        guard let recognizer, recognizer.isAvailable else { return nil }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.latest = ""
            do {
                try start(recognizer, timeout: timeout)
            } catch {
                finish(nil)
            }
        }
    }

    func stop() {
        finish(nil)
    }

    private func start(_ recognizer: SFSpeechRecognizer, timeout: TimeInterval) throws {
        generation += 1
        let current = generation

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        self.request = request

        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        try engine.start()

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let done = (result?.isFinal ?? false) || error != nil
            Task { @MainActor in
                guard let self, self.generation == current, self.continuation != nil else { return }
                if let text, !text.isEmpty { self.heard(text) }
                if done { self.finish(self.latest.isEmpty ? nil : self.latest) }
            }
        }

        timeoutTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == current, self.latest.isEmpty else { return }
                self.finish(nil)
            }
        }
    }

    private func heard(_ text: String) {
        latest = text
        onPartial?(text)
        silenceTimer?.invalidate()
        let current = generation
        let expected = text
        silenceTimer = Timer.scheduledTimer(withTimeInterval: WakeWord.parse(text) == .wakeOnly ? 0.32 : Self.silence, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == current, self.latest == expected else { return }
                self.finish(self.latest)
            }
        }
    }

    private func finish(_ text: String?) {
        silenceTimer?.invalidate()
        silenceTimer = nil
        timeoutTimer?.invalidate()
        timeoutTimer = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        generation += 1
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(returning: text)
    }
}
