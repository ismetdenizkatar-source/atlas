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
    /// Seconds to wait for the next sentence during a long talk; nil: the user's own setting.
    var patience: TimeInterval? {
        didSet { loop?.conversationTimeout = patience ?? TimeInterval(settings.conversationSeconds) }
    }
    var musicPlaying = false {
        didSet { whisperListener.musicWakeMode = waitingForWake && musicPlaying }
    }
    var lowerMusic: ((Bool) -> Void)?
    var onStateChange: (() -> Void)?
    private(set) var listeningMode = false

    private let appleListener = SpeechListener()
    private let whisperListener: WhisperListener
    private let chat: ChatWindowController
    private let conversation: () -> Conversation?
    private var speaking = false
    private var announced = false
    private var wakeLabel: String?
    private let stageKey = "atlas.unfinishedVoiceStage"
    private var voiceStage: String? {
        get { UserDefaults.standard.string(forKey: stageKey) }
        set {
            if voiceStage != newValue { UserDefaults.standard.set(newValue,forKey:stageKey) }
        }
    }
    private var waitingForWake = false {
        didSet { whisperListener.waitingForWake = waitingForWake }
    }
    private var preparing = false
    private var wakeModelSilentNoted = false
    private var sessionID = 0
    private let settings: Settings
    private var loop: VoiceLoop?
    let voiceProfile = VoiceProfileStore(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ATLAS/voice-profile.json"))
    private var latency = LatencyStats()
    private(set) var lastDecodeMs: Double?
    private(set) var lastModelMs: Double?
    private(set) var enrolling = false
    private var listener: Listener?

    init(settings: Settings, chat: ChatWindowController, conversation: @escaping () -> Conversation?) {
        self.settings = settings
        self.chat = chat
        self.conversation = conversation
        let paths = PiperPaths(base: Self.piperBase)
        speaker = PiperSpeaker(paths: paths, settings: settings)
        whisper = WhisperServer(paths: paths, settings: settings)
        whisperListener = WhisperListener(server: whisper)
        whisperListener.noiseReduction = { settings.noiseReduction }
        whisperListener.voiceProfile = { [weak self] in
            guard let self, settings.checksSpeaker, self.voiceProfile.exists else { return nil }
            return self.voiceProfile
        }
        whisperListener.onOtherSpeaker = { [weak self] in
            self?.voiceStage = nil
            self?.chat.setStatus("Dinliyorum · Başka bir ses duydum, yanıt vermedim")
        }
        whisperListener.onDecoded = { [weak self] ms in self?.lastDecodeMs = ms }
        whisperListener.onInterruptConfirmed = { [weak self] name, ms in self?.loop?.latency.record(name, ms: ms) }
        chat.stopMicrophone = { [weak self] in self?.stopAll() }
        chat.voiceStatus = { [weak self] in self?.diagnostic ?? "Dinleme durumu bilinmiyor." }
        if let last = voiceStage, ["ses algılama","ses tanıma","yanıt hazırlığı","ses oynatma"].contains(last) {
            chat.append("BİLGİ","Önceki ses işlemi tamamlanmadı. Son aşama “" + last + "”.")
            voiceStage = nil
        }
        speaker.onGreetingStart = { [weak self] in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            self.voiceStage = "ses oynatma"
            if self.listener === self.whisperListener, let timing = self.whisperListener.wakeTiming,
               let label = timing.label(started:now) {
                self.wakeLabel = label
                self.loop?.latency.record("uyandırma", ms: (now - timing.lastVoice) * 1000)
                if now - timing.lastVoice > 1.2 { self.chat.append("BİLGİ","Gecikme · " + label) }
            }
            // Do not put synchronous Music Apple events ahead of the greeting.
            if self.musicPlaying { self.lowerMusic?(true) }
        }
        whisperListener.onMicrophone = { [weak self] state in
            guard let self, self.listener === self.whisperListener else { return }
            if self.listeningMode, state == .receiving, !self.announced {
                self.announced = true
                self.chat.append("BİLGİ", "Mikrofondan sinyal geliyor. Yerel Whisper hazır. \(self.wakePhrase) diye seslenebilirsin.")
            }
            if !self.speaking { self.showInputState() }
        }
        whisperListener.onDecodeFailure = { [weak self] in
            self?.voiceStage = nil
            self?.chat.setStatus("Ses alındı ama yerel Whisper yanıt vermedi. Tekrar seslen.")
        }
        whisperListener.onInputRetry = { [weak self] reason in
            guard let self else { return }
            self.announced = false
            self.chat.append("BİLGİ", reason + " Otomatik olarak yeniden bağlanmayı deniyorum.")
        }
        whisperListener.onSpeech = { [weak self] in
            self?.voiceStage = "ses algılama"
            self?.chat.setStatus("Dinliyorum · Ses algılandı…")
        }
        whisperListener.onLevel = { [weak chat] level in chat?.orb.microphone = level }
        chat.orb.output = { [weak speaker] in speaker?.level ?? 0 }
        whisperListener.ownLevel = { [weak speaker] in speaker.map { $0.ownLevel } ?? 0 }
        whisperListener.played = { [weak speaker] time, count in speaker?.played(at: time, count: count) }
        whisperListener.onDuck = { [weak speaker] on in speaker?.duck(on) }
        whisperListener.onHold = { [weak self] on in
            self?.speaker.hold(on)
            if self?.speaking == true { self?.chat.setStatus(on ? "Seni dinliyorum…" : "Konuşuyorum…") }
        }
        whisperListener.pauses = { [weak self] in self?.musicPlaying == false && settings.instantPause }
        speaker.onSpeech = { [weak self] text in
            guard let self else { return }
            // The sentence before may still echo in the clip, so its words are ATLAS's own too.
            self.whisperListener.playback = String(self.whisperListener.playback.suffix(400)) + " " + text
            if text == VoiceLoop.efendim { self.voiceStage = "yanıt hazırlığı" }
            if text == VoiceLoop.efendim || (self.musicPlaying && text.hasPrefix("Çalıyor: ")) {
                self.whisperListener.interrupt = nil
            }
        }
        speaker.onFallback = { [weak chat] message in chat?.append("BİLGİ", message) }
        appleListener.onPartial = { [weak chat] text in chat?.setStatus("Dinliyorum: \(text)") }
        whisperListener.onRejected = { [weak self] in
            self?.voiceStage = nil
            if self?.whisperListener.musicWakeMode == true { self?.showInputState(); return }
            self?.chat.setStatus(self?.waitingForWake == true ? "Dinliyorum · Net anlaşılmadı, " + (self?.wakePhrase ?? "“Atlas”") + " de" : "Dinliyorum…")
        }
        whisperListener.onWakeScore = { [weak self] score in
            guard let self else { return }
            guard let score else {
                if !self.wakeModelSilentNoted {
                    self.wakeModelSilentNoted = true
                    self.chat.append("BİLGİ", "Hey Atlas modeli yanıt vermiyor, şimdilik Whisper ile “Atlas” dinliyorum. Ayarlar → Hey Atlas'ı Yeniden Kur ile düzeltebilirsin.")
                }
                return
            }
            if WakeGate.decide(score) == .reject { self.chat.setStatus("Dinliyorum · " + WakeGate.label(score)) }
        }
        whisperListener.onTranscribing = { [weak self] in
            self?.voiceStage = "ses tanıma"
            self?.chat.setStatus("Anlıyorum…")
        }
    }

    var isActive: Bool { loop?.isRunning ?? false }
    private var wakePhrase: String { whisper.wakeModelEnabled ? "“Hey Atlas”" : "“Atlas”" }

    /// Real values only: the listening line and the delays measured in this session.
    var healthInfo: (listening: String, latency: LatencyStats) { (diagnostic, loop?.latency ?? latency) }
    var bargeReport: String { whisperListener.bargeReport }
    var microphoneLevel: Double { isActive ? whisperListener.level : 0 }

    private var diagnostic: String {
        if preparing { return "Dinleme hazırlanıyor. Mikrofon henüz doğrulanmadı." }
        guard isActive else {
            return whisper.isInstalled ? "Yerel Whisper kurulu. Dinleme kapalı." : "Dinleme kapalı. Seçili Whisper modeli kurulu görünmüyor."
        }
        let mode = listeningMode ? "Dinleme modu açık." : "Tek seferlik dinleme açık."
        guard listener === whisperListener else { return mode + (whisper.isInstalled ? " Whisper kurulu, şu anda Apple Speech etkin." : " Apple Speech etkin, seçili Whisper modeli kurulu görünmüyor.") }
        switch whisperListener.microphoneState {
        case .waiting: return mode + " Whisper mikrofon sinyalini bekliyor."
        case .receiving: return mode + " Yerel Whisper etkin ve mikrofon sinyali geliyor."
        case .stalled: return mode + " Yerel Whisper seçili, mikrofon bağlantısı yenileniyor."
        case .silent: return mode + " Yerel Whisper seçili, mikrofon yalnızca sessizlik gönderiyor."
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
        if !waitingForWake, let label = wakeLabel {
            chat.setStatus("Dinliyorum · " + label)
            return
        }
        if waitingForWake && musicPlaying { chat.setStatus("Dinliyorum · Müzik açık, \(wakePhrase) de"); return }
        chat.setStatus(waitingForWake ? "Dinliyorum · \(wakePhrase) de" : "Dinliyorum…")
    }

    /// ⌥Space and the mic button: start a conversation, or stop whatever is running.
    func toggleTalk() {
        if speaking {
            if let loop { loop.interruptSpeech() } else { speaker.stop() }
            return
        }
        if isActive {
            // In listening mode the shortcut means "Atlas", not "stop listening" (that is in the menu).
            if listeningMode, listener === whisperListener {
                guard waitingForWake else { return }
                if musicPlaying { lowerMusic?(true) }
                whisperListener.inject("Atlas")
                return
            }
            stopAll()
            return
        }
        Task {
            guard let loop = await prepare() else { return }
            await loop.runConversation(firstCommand: nil)
            finished()
        }
    }

    static let briefingCommand = "Sabah özetimi ver"

    /// Reads the morning briefing: through the wake loop when it is waiting, otherwise as a one-off conversation.
    func briefing() {
        if isActive {
            if listeningMode, listener === whisperListener, waitingForWake {
                whisperListener.inject("Atlas, " + Self.briefingCommand)
            }
            return
        }
        Task {
            guard let loop = await prepare() else { return }
            await loop.runConversation(firstCommand: Self.briefingCommand)
            finished()
        }
    }

    /// Speaks up on its own. Waits for a running conversation to end, so nobody is interrupted.
    func announce(_ text: String, waitUpTo seconds: Double) async {
        guard settings.voiceMode.speaks else { return }
        let end = Date().addingTimeInterval(seconds)
        while preparing || (isActive && !waitingForWake), Date() < end { try? await Task.sleep(nanoseconds: 500_000_000) }
        guard !preparing, !isActive || waitingForWake else { return }
        whisperListener.mute(true)
        await speaker.speak(text)
        whisperListener.mute(false)
        refreshStatus()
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
        voiceStage = nil
        wakeLabel = nil
        sessionID += 1
        lowerMusic?(false)
        conversation()?.cancelPending()
        whisperListener.interrupt = nil
        speaking = false
        loop?.cancel()
        chat.setStatus("Hazır")
    }

    /// Learns the user's voice from a few sentences. Recordings stay in memory and are never written to disk.
    func enroll(progress: @escaping (String) -> Void) async -> String {
        guard !enrolling else { return "Ses profili kaydı zaten sürüyor." }
        guard whisper.isInstalled, whisper.speakerModelInstalled else { return "Önce “Ses Profilini Kur” ile küçük modeli indir." }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { return "Mikrofon izni yok." }
        let wasListening = listeningMode
        stopAll()
        for _ in 0..<30 where isActive { try? await Task.sleep(nanoseconds: 100_000_000) }
        guard !isActive, !preparing else { return "Dinleme kapanmadı, biraz sonra tekrar dene." }
        enrolling = true
        progress("Hazırlanıyor…")
        var prints: [[Double]] = []
        if await whisper.ensureRunning() {
            whisperListener.musicWakeMode = false
            whisperListener.waitingForWake = false
            for (i, sentence) in VoiceProfileStore.sentences.enumerated() {
                for attempt in 0..<2 {
                    progress("\(i + 1)/\(VoiceProfileStore.sentences.count) · Şunu söyle: “\(sentence)”" + (attempt == 0 ? "" : " (duyamadım, bir daha)"))
                    if let print = await whisperListener.sample(timeout: 12), !print.isEmpty { prints.append(print); break }
                }
            }
        }
        whisperListener.stop()
        enrolling = false
        let saved = voiceProfile.enroll(prints)
        if wasListening { autoStart() }
        return saved ? "Ses profilin hazır ✓ \(prints.count) örnekten oluşturuldu. Ses kaydı saklanmadı."
            : "Profil oluşturulamadı (\(prints.count) örnek duyuldu). Sessiz bir odada, tek başına tekrar dene."
    }

    var isSpeaking: Bool { speaking }

    /// A gesture may only stop ATLAS's own voice; it never starts or cancels a request.
    func silence() {
        guard speaking else { return }
        if let loop { loop.interruptSpeech() } else { speaker.stop() }
    }

    /// Puts the real listening state back after a tool ran outside a conversation.
    func refreshStatus() {
        if isActive, !speaking { showInputState() } else if !isActive { chat.setStatus("Hazır") }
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
        guard !preparing, !isActive, !enrolling else { return nil }
        let session = sessionID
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
            guard session == sessionID else { return nil }
            chat.setStatus("Dinleme hazırlanıyor…")
            speaker.prepareGreeting()
            if await whisper.ensureRunning() {
                chosen = whisperListener
            } else {
                chat.append("BİLGİ", "Whisper başlatılamadı, şimdilik Apple'ın konuşma tanımasını kullanıyorum. Ayarlar → Dinleme → Dinlemeyi Kur ile yeniden kurabilirsin.")
            }
        }
        guard session == sessionID else { return nil }
        if chosen === appleListener {
            speaker.prepareGreeting()
            if let problem = await SpeechListener.requestPermissions() {
                chat.append("BİLGİ", problem)
                return nil
            }
            guard appleListener.isAvailable else {
                chat.append("BİLGİ", "Bu Mac'te Türkçe konuşma tanıma şu an kullanılamıyor. İnternet bağlantını kontrol edip tekrar dene.")
                return nil
            }
        }

        guard session == sessionID else { return nil }
        listener = chosen
        let loop = VoiceLoop(
            listener: chosen,
            speaker: speaker,
            respond: { [weak self] text in
                guard let conversation = self?.conversation() else { throw AtlasError.missingKey }
                let started = Date()
                defer { self?.lastModelMs = Date().timeIntervalSince(started) * 1000 }
                return try await conversation.send(text, spoken: true, voiceStatus: self?.diagnostic)
            },
            onEvent: { [weak self] event in self?.handle(event) })
        loop.respondStreaming = { [weak self] text, sink in
            guard let conversation = self?.conversation() else { throw AtlasError.missingKey }
            let started = Date()
            defer { self?.lastModelMs = Date().timeIntervalSince(started) * 1000 }
            return try await conversation.sendStreaming(text, voiceStatus: self?.diagnostic, onEvent: sink)
        }
        loop.voiceModeProvider = { [weak self] in self?.settings.voiceMode ?? .balanced }
        loop.runLocal = { [weak self] command in await self?.conversation()?.runLocal(command) }
        loop.conversationTimeout = patience ?? TimeInterval(settings.conversationSeconds)
        loop.mediaPlaying = { [weak self] in self?.musicPlaying ?? false }
        // Keep this session's measurements when the loop is rebuilt.
        loop.latency = self.loop?.latency ?? latency
        self.loop = loop
        return loop
    }

    private func handle(_ event: VoiceEvent) {
        // While ATLAS is talking, a finished reply or the next sentence must not drop what the user is saying over it.
        let stillTalking: Bool
        switch event {
        case .replied, .speaking: stillTalking = speaking && whisperListener.interrupt != nil
        default: stillTalking = false
        }
        if !stillTalking {
            whisperListener.interrupt = nil
            speaking = false
        }
        switch event {

        case .waitingForWake:
            voiceStage = nil
            wakeLabel = nil
            lowerMusic?(false)
            waitingForWake = true
            whisperListener.musicWakeMode = musicPlaying
            showInputState()
        case .awakened:
            waitingForWake = false
            whisperListener.musicWakeMode = false
            voiceStage = "yanıt hazırlığı"
            chat.append("SEN · SES", "Atlas")
            chat.append("ATLAS", VoiceLoop.efendim)
        case .listening:
            voiceStage = nil
            waitingForWake = false
            whisperListener.musicWakeMode = false
            if musicPlaying { lowerMusic?(true) }
            showInputState()
        case .heard(let text):
            voiceStage = nil
            wakeLabel = nil
            lowerMusic?(false)
            waitingForWake = false
            whisperListener.musicWakeMode = false
            chat.append("SEN · SES", text)
        case .thinking:
            chat.setStatus("Düşünüyorum…")
            // Ambient sound alone must not abort an in-flight tool or network request.
            whisperListener.playback = ""
        case .replied(let reply): chat.append("ATLAS", reply)
        case .speaking:
            speaking = true
            if listener === whisperListener, whisperListener.interrupt == nil {
                whisperListener.interrupt = { [weak self] in
                    if let loop = self?.loop { loop.interruptSpeech() } else { self?.speaker.stop() }
                    self?.chat.setStatus("Dinliyorum…")
                }
            }
            chat.setStatus("Konuşuyorum…")
        case .info(let message): chat.append("BİLGİ", message)
        case .ended:
            voiceStage = nil
            wakeLabel = nil
            lowerMusic?(false)
            chat.setStatus(listeningMode ? "Dinleme modu: \"Atlas\" de" : "Hazır")
        }
    }
}
