import AVFoundation
import AppKit
import AtlasCore

/// Connects the microphone, the voice and the conversation to the chat window.
/// Uses local Whisper when installed, otherwise Apple Speech.
@MainActor
final class VoiceController {
    static var piperBase: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ATLAS/piper")
    }

    let speaker: PiperSpeaker
    let whisper: WhisperServer
    var onStateChange: (() -> Void)?
    private(set) var listeningMode = false

    private let appleListener = SpeechListener()
    private let whisperListener: WhisperListener
    private let chat: ChatWindowController
    private let conversation: () -> Conversation?
    private var speaking = false
    private var announced = false
    private var waitingForWake = false
    private var preparing = false
    private var loop: VoiceLoop?
    private var listener: Listener?

    init(settings: Settings, chat: ChatWindowController, conversation: @escaping () -> Conversation?) {
        self.chat = chat
        self.conversation = conversation
        let paths = PiperPaths(base: Self.piperBase)
        speaker = PiperSpeaker(paths: paths, settings: settings)
        whisper = WhisperServer(paths: paths, settings: settings)
        whisperListener = WhisperListener(server: whisper)
        chat.voiceStatus = { [weak self] in self?.diagnostic ?? "Dinleme durumu bilinmiyor." }
        whisperListener.onMicrophone = { [weak self] state in
            guard let self, self.listener === self.whisperListener else { return }
            if self.listeningMode, state == .receiving, !self.announced {
                self.announced = true
                self.chat.append("BİLGİ", "Mikrofondan sinyal geliyor. Yerel Whisper hazır. “Atlas” diye seslenebilirsin.")
            }
            if !self.speaking { self.showInputState() }
        }
        whisperListener.onDecodeFailure = { [weak chat] in
            chat?.setStatus("Ses alındı ama yerel Whisper yanıt vermedi. Tekrar seslen.")
        }
        whisperListener.onInputFailure = { [weak self] in
            guard let self else { return }
            self.chat.append("BİLGİ", "Mikrofon akışı başlatılamadı. Sistem Ayarları → Ses → Giriş bölümünde seçili mikrofonu kontrol edip dinlemeyi yeniden aç.")
            self.stopAll()
        }
        whisperListener.onSpeech = { [weak chat] in chat?.setStatus("Dinliyorum · Ses algılandı…") }
        whisperListener.onLevel = { [weak chat] level in chat?.orb.microphone = level }
        chat.orb.output = { [weak speaker] in speaker?.level ?? 0 }
        whisperListener.playbackSnapshot = { [weak speaker] in speaker?.playbackSnapshot ?? (nil, 0) }
        speaker.onSpeech = { [weak whisperListener] text in whisperListener?.playback = text }
        speaker.onFallback = { [weak chat] message in chat?.append("BİLGİ", message) }
        appleListener.onPartial = { [weak chat] text in chat?.setStatus("Dinliyorum: \(text)") }
        whisperListener.onRejected = { [weak self] in
            self?.chat.setStatus(self?.waitingForWake == true ? "Dinliyorum · Net anlaşılmadı, “Atlas” de" : "Dinliyorum…")
        }
        whisperListener.onTranscribing = { [weak chat] in chat?.setStatus("Anlıyorum…") }
    }

    var isActive: Bool { loop?.isRunning ?? false }

    private var diagnostic: String {
        if preparing { return "Dinleme hazırlanıyor. Mikrofon henüz doğrulanmadı." }
        guard isActive else { return "Dinleme modu kapalı." }
        let mode = listeningMode ? "Dinleme modu açık." : "Tek seferlik dinleme açık."
        guard listener === whisperListener else { return mode + " Apple Speech kullanılıyor. Mikrofon seviyesini doğrulayamıyorum." }
        switch whisperListener.microphoneState {
        case .waiting: return mode + " Whisper mikrofon sinyalini bekliyor."
        case .receiving: return mode + " Yerel Whisper için mikrofon sinyali var. Bu, “Atlas” kelimesinin tanındığını göstermez."
        case .stalled: return mode + " Mikrofondan veri gelmiyor."
        case .silent: return mode + " Mikrofon yalnızca sessizlik gönderiyor. Ses ayarlarından giriş aygıtını kontrol et."
        }
    }

    private func showInputState() {
        if listener === whisperListener {
            switch whisperListener.microphoneState {
            case .waiting: chat.setStatus("Mikrofon sinyali bekleniyor…"); return
            case .stalled: chat.setStatus("Mikrofon bağlantısı yenileniyor…"); return
            case .silent: chat.setStatus("Mikrofon sessiz · Sistem Ayarları → Ses → Giriş"); return
            case .receiving: break
            }
        }
        chat.setStatus(waitingForWake ? "Dinliyorum · “Atlas” de" : "Dinliyorum…")
    }

    /// ⌥Space and the mic button: start a conversation, or stop whatever is running.
    func toggleTalk() {
        if speaking { speaker.stop(); return }
        if isActive {
            stopAll()
            return
        }
        Task {
            guard let loop = await prepare() else { return }
            await loop.runConversation(firstCommand: nil)
            finished()
        }
    }

    func toggleListeningMode() {
        if isActive {
            stopAll()
            return
        }
        Task { await startListeningMode() }
    }

    /// Called at launch when "ATLAS açılınca dinlemeye başla" is on and Whisper is installed.
    func autoStart() {
        guard !isActive, whisper.isInstalled, conversation() != nil else { return }
        Task { await startListeningMode() }
    }

    private func startListeningMode() async {
        guard let loop = await prepare() else { return }
        let local = listener === whisperListener
        listeningMode = true
        onStateChange?()
        announced = false
        if !local {
            let onDevice = appleListener.isOnDevice
            chat.append("BİLGİ", onDevice
                ? "Dinleme modu açık. \"Atlas\" diye seslenmen yeterli."
                : "Dinleme modu 10 dakika açık kalacak, çünkü konuşma tanıma Apple'ın sunucularında yapılıyor. Süresiz ve daha doğru dinleme için Ayarlar → Dinleme → Dinlemeyi Kur.")
        }
        await loop.runListeningMode(until: local || appleListener.isOnDevice ? nil : Date().addingTimeInterval(600))
        listeningMode = false
        onStateChange?()
        finished()
    }

    func stopAll() {
        conversation()?.cancelPending()
        whisperListener.interrupt = nil
        speaking = false
        loop?.cancel()
        chat.setStatus("Hazır")
    }

    func testVoice() {
        Task { await speaker.speak("Merhaba, ben ATLAS. Bu bir ses denemesi.") }
    }

    func shutdown() {
        stopAll()
        speaker.shutdown()
        whisper.shutdown()
    }

    private func finished() {
        listener?.stop()
        chat.setStatus("Hazır")
    }

    /// Picks the listener, checks permissions and builds a fresh loop. nil when something is missing.
    private func prepare() async -> VoiceLoop? {
        guard !preparing, !isActive else { return nil }
        preparing = true
        defer { preparing = false }
        guard conversation() != nil else {
            chat.append("BİLGİ", AtlasError.missingKey.turkishMessage)
            return nil
        }

        var chosen: Listener = appleListener
        if whisper.isInstalled {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                chat.append("BİLGİ", "Mikrofon izni yok. Sistem Ayarları → Gizlilik ve Güvenlik → Mikrofon bölümünden ATLAS'a izin ver.")
                return nil
            }
            chat.setStatus("Dinleme hazırlanıyor…")
            if await whisper.ensureRunning() {
                chosen = whisperListener
            } else {
                chat.append("BİLGİ", "Whisper başlatılamadı, şimdilik Apple'ın konuşma tanımasını kullanıyorum. Ayarlar → Dinleme → Dinlemeyi Kur ile yeniden kurabilirsin.")
            }
        }
        if chosen === appleListener {
            if let problem = await SpeechListener.requestPermissions() {
                chat.append("BİLGİ", problem)
                return nil
            }
            guard appleListener.isAvailable else {
                chat.append("BİLGİ", "Bu Mac'te Türkçe konuşma tanıma şu an kullanılamıyor. İnternet bağlantını kontrol edip tekrar dene.")
                return nil
            }
        }

        listener = chosen
        let loop = VoiceLoop(
            listener: chosen,
            speaker: speaker,
            respond: { [weak self] text in
                guard let conversation = self?.conversation() else { throw AtlasError.missingKey }
                return try await conversation.send(text, spoken: true, voiceStatus: self?.diagnostic)
            },
            onEvent: { [weak self] event in self?.handle(event) })
        self.loop = loop
        return loop
    }

    private func handle(_ event: VoiceEvent) {
        whisperListener.interrupt = nil
        speaking = false
        switch event {

        case .waitingForWake:
            waitingForWake = true
            showInputState()
        case .awakened:
            waitingForWake = false
            chat.append("SEN · SES", "Atlas")
            chat.append("ATLAS", VoiceLoop.efendim)
        case .listening:
            waitingForWake = false
            showInputState()
        case .heard(let text):
            waitingForWake = false
            chat.append("SEN · SES", text)
        case .thinking:
            chat.setStatus("Düşünüyorum…")
            if listener === whisperListener {
                whisperListener.playback = ""
                whisperListener.interrupt = { [weak self] in self?.conversation()?.cancelPending() }
            }
        case .replied(let reply): chat.append("ATLAS", reply)
        case .speaking:
            speaking = true
            if listener === whisperListener {
                whisperListener.interrupt = { [weak self] in
                    self?.speaker.stop()
                    self?.chat.setStatus("Dinliyorum…")
                }
            }
            chat.setStatus("Konuşuyorum…")
        case .info(let message): chat.append("BİLGİ", message)
        case .ended: chat.setStatus(listeningMode ? "Dinleme modu: \"Atlas\" de" : "Hazır")
        }
    }
}
