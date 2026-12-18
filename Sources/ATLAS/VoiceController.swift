import AppKit
import AtlasCore

/// Connects the microphone, the voice and the conversation to the chat window.
@MainActor
final class VoiceController {
    static var piperBase: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ATLAS/piper")
    }

    let listener = SpeechListener()
    let speaker: PiperSpeaker
    var onStateChange: (() -> Void)?
    private(set) var listeningMode = false

    private let chat: ChatWindowController
    private let conversation: () -> Conversation?
    private var loop: VoiceLoop!

    init(settings: Settings, chat: ChatWindowController, conversation: @escaping () -> Conversation?) {
        self.chat = chat
        self.conversation = conversation
        speaker = PiperSpeaker(paths: PiperPaths(base: Self.piperBase), settings: settings)
        speaker.onFallback = { [weak chat] message in chat?.append("BİLGİ", message) }
        listener.onPartial = { [weak chat] text in chat?.setStatus("Dinliyorum: \(text)") }
        loop = VoiceLoop(
            listener: listener,
            speaker: speaker,
            respond: { [weak self] text in
                guard let conversation = self?.conversation() else { throw AtlasError.missingKey }
                return try await conversation.send(text, spoken: true)
            },
            onEvent: { [weak self] event in self?.handle(event) })
    }

    var isActive: Bool { loop.isRunning }

    /// ⌥Space and the mic button: start a conversation, or stop whatever is running.
    func toggleTalk() {
        if loop.isRunning {
            stopAll()
            return
        }
        Task {
            guard await prepare() else { return }
            await loop.runConversation(firstCommand: nil)
        }
    }

    func toggleListeningMode() {
        if loop.isRunning {
            stopAll()
            return
        }
        Task {
            guard await prepare() else { return }
            listeningMode = true
            onStateChange?()
            let onDevice = listener.isOnDevice
            chat.append("BİLGİ", onDevice
                ? "Dinleme modu açık. \"Atlas\" diye seslenmen yeterli."
                : "Dinleme modu 10 dakika açık kalacak. Bu Mac'te konuşma tanıma Apple'ın sunucularında yapıldığı için süre sınırlı. \"Atlas\" diye seslenmen yeterli.")
            await loop.runListeningMode(until: onDevice ? nil : Date().addingTimeInterval(600))
            listeningMode = false
            onStateChange?()
            chat.setStatus("Hazır")
        }
    }

    func stopAll() {
        loop.cancel()
        chat.setStatus("Hazır")
    }

    func testVoice() {
        Task { await speaker.speak("Merhaba, ben ATLAS. Seni duyuyorum.") }
    }

    private func prepare() async -> Bool {
        guard conversation() != nil else {
            chat.append("BİLGİ", AtlasError.missingKey.turkishMessage)
            return false
        }
        if let problem = await SpeechListener.requestPermissions() {
            chat.append("BİLGİ", problem)
            return false
        }
        guard listener.isAvailable else {
            chat.append("BİLGİ", "Bu Mac'te Türkçe konuşma tanıma şu an kullanılamıyor. İnternet bağlantını kontrol edip tekrar dene.")
            return false
        }
        return true
    }

    private func handle(_ event: VoiceEvent) {
        switch event {
        case .listening: chat.setStatus("Dinliyorum…")
        case .heard(let text): chat.append("SEN", text)
        case .thinking: chat.setStatus("Düşünüyorum…")
        case .replied(let reply): chat.append("ATLAS", reply)
        case .speaking: chat.setStatus("Konuşuyorum…")
        case .info(let message): chat.append("BİLGİ", message)
        case .ended: chat.setStatus(listeningMode ? "Dinleme modu: \"Atlas\" de" : "Hazır")
        }
    }
}
