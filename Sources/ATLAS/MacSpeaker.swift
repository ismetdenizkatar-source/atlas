import AVFoundation
import AtlasCore

/// macOS's own Turkish voice; used when Piper is not installed or fails.
@MainActor
final class MacSpeaker: NSObject, Speaker, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    var onGreetingStart: (() -> Void)?
    private var timeout: Task<Void,Never>?
    private var current: AVSpeechUtterance?
    private var continuation: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String) async {
        await speak(text, language:"tr-TR")
    }

    func speak(_ text: String, language: String) async {
        stop()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language == language && $0.gender == .male
        }.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language:language)
        utterance.pitchMultiplier = 0.94
        utterance.rate = 0.49
        current = utterance
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            synthesizer.speak(utterance)
            if text == VoiceLoop.efendim {
                timeout = Task { [weak self, weak utterance] in
                    do { try await Task.sleep(nanoseconds:2_000_000_000) } catch { return }
                    guard let self, let utterance, self.current === utterance else { return }
                    self.stop()
                }
            }
        }
    }

    func stop() {
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
        resume()
    }

    private func resume() {
        timeout?.cancel()
        timeout = nil
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume()
    }

    private func finished(_ utterance: AVSpeechUtterance) {
        guard utterance === current else { return }
        current = nil
        resume()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.current === utterance, utterance.speechString == VoiceLoop.efendim else { return }
            self.onGreetingStart?()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished(utterance) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished(utterance) }
    }
}
