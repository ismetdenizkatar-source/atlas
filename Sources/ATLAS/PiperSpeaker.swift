import AVFoundation
import AtlasCore

/// Speaks through a local Piper server (127.0.0.1 only), started on first use.
/// Falls back to the Mac voice and says why, once.
@MainActor
final class PiperSpeaker: NSObject, Speaker, AVAudioPlayerDelegate {
    static let notInstalled = "Erkek ses (Piper) henüz kurulu değil, şimdilik Mac'in kendi sesiyle konuşuyorum. Ayarlar → Ses → Sesi Kur ile kurabilirsin."
    static let failed = "Piper sesi başlatılamadı, şimdilik Mac'in kendi sesiyle konuşuyorum. Ayarlar'dan Sesi Kur'u tekrar deneyebilirsin."

    var level: Double {
        guard let player, player.isPlaying else { return 0 }
        player.updateMeters()
        return pow(10.0,Double(player.averagePower(forChannel:0))/35)
    }

    var onSpeech: ((String) -> Void)?
    private var next: Task<Data?, Never>?
    var onFallback: ((String) -> Void)?

    let paths: PiperPaths
    private let settings: Settings
    private let fallback = MacSpeaker()
    private let session = URLSession(configuration: .ephemeral)
    private var process: Process?
    private var player: AVAudioPlayer?
    private var reference: PlaybackReference?
    private var macVoice = false
    private var tail: (level: Double, until: TimeInterval) = (0, 0)
    /// Loudness of ATLAS's own voice right now, at full (not lowered) volume. nil: the Mac voice is speaking.
    var ownLevel: Double? {
        if macVoice { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        guard let player, player.isPlaying else { return now < tail.until ? tail.level : 0 }
        guard let reference else { return nil }
        return max(reference.level(at: player.currentTime) * Double(baseVolume), now < tail.until ? tail.level : 0)
    }
    private var baseVolume: Float { Float(settings.speechVolume) * settings.voiceMode.volumeFactor }
    private var ducked = false
    /// The last two recordings and when they started, on the clock the microphone uses.
    private var plays: [(reference: PlaybackReference, start: TimeInterval, end: TimeInterval)] = []
    static var hostNow: TimeInterval { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }

    /// What ATLAS played while `count` microphone samples starting at `time` were recorded; nil for the Mac voice.
    func played(at time: TimeInterval, count: Int) -> [Float]? {
        guard !macVoice else { return nil }
        let gain = baseVolume * (ducked ? BargeInDetector.duckedVolume : 1)
        // 30 ms ahead, so a small clock difference never puts the echo before its cause.
        guard let play = plays.last(where: { time + 0.03 >= $0.start }), time < play.end + 0.03 else { return [Float](repeating: 0, count: count) }
        return play.reference.block(at: time + 0.03 - play.start, count: count, gain: gain)
    }

    /// Lowers ATLAS's voice while it checks whether the user is talking.
    func duck(_ on: Bool) {
        guard ducked != on else { return }
        ducked = on
        player?.setVolume(baseVolume * (on ? BargeInDetector.duckedVolume : 1), fadeDuration: on ? 0.02 : 0.15)
    }

    private var held = false

    /// Falls silent in the middle of a word and can go on from the same place.
    func hold(_ on: Bool) {
        guard held != on else { return }
        held = on
        guard let player, !stopped else { return }
        if on {
            watchdog?.cancel()
            watchdog = nil
            if let last = plays.indices.last { plays[last].end = min(plays[last].end, Self.hostNow) }
            player.pause()
        } else {
            begin(player)
        }
    }

    /// Starts or continues a player and notes exactly when, for the echo canceller.
    @discardableResult
    private func begin(_ player: AVAudioPlayer) -> Bool {
        let position = player.currentTime
        guard player.play(atTime: player.deviceCurrentTime + 0.02) else { resumePlay(false); return false }
        if let reference {
            let now = Self.hostNow + 0.02
            plays = plays.suffix(1) + [(reference, now - position, now - position + player.duration)]
        }
        let limit = UInt64((max(0, player.duration - position) + 1) * 1_000_000_000)
        watchdog = Task { [weak self, weak player] in
            do { try await Task.sleep(nanoseconds: limit) } catch { return }
            guard let self, let player, self.player === player else { return }
            self.resumePlay(true)
        }
        return true
    }

    private func speakWithMac(_ text: String, language: String? = nil) async {
        macVoice = true
        if let language { await fallback.speak(text, language: language) } else { await fallback.speak(text) }
        macVoice = false
    }
    private var playContinuation: CheckedContinuation<Bool, Never>?
    private var stopped = false
    private var reported = false

    init(paths: PiperPaths, settings: Settings) {
        self.paths = paths
        self.settings = settings
        super.init()
        fallback.onGreetingStart = { [weak self] in self?.onGreetingStart?() }
    }

    // MARK: Online voice (optional)

    static let cloudKeyStore = KeychainSecretStore(account: "google-tts-key")
    let meter = CloudMeter(defaults: .standard)
    /// A private conversation is spoken on the Mac only.
    var isPrivate: (() -> Bool)?
    private var cloudKey: String??
    private var cloudPausedUntil = Date.distantPast
    var hasCloudKey: Bool { currentCloudKey != nil }

    private var currentCloudKey: String? {
        if let cloudKey { return cloudKey }
        let key = Self.cloudKeyStore.read()
        cloudKey = .some(key)
        return key
    }

    private var usesCloud: Bool {
        settings.cloudVoice && Date() >= cloudPausedUntil && isPrivate?() != true && currentCloudKey != nil
    }

    private func askCloud(_ text: String, key: String) async -> Result<Data, CloudVoice.Failure> {
        guard meter.spend(text) else { return .failure(.limit) }
        guard let (data, response) = try? await session.data(for: CloudVoice.request(text, key: key, speed: settings.speed)),
              let status = (response as? HTTPURLResponse)?.statusCode else { return .failure(.offline) }
        return CloudVoice.audio(data, status: status)
    }

    /// nil: speak this part with the voice on the Mac. After a failure Google is left alone for a while, so replies stay quick.
    private func cloudAudio(_ text: String) async -> Data? {
        guard usesCloud, let key = currentCloudKey else { return nil }
        switch await askCloud(text, key: key) {
        case .success(let audio): return audio
        case .failure(let failure):
            guard !Task.isCancelled else { return nil }
            cloudPausedUntil = Date().addingTimeInterval(failure == .offline ? 60 : 1800)
            onFallback?(failure.text + " Şimdilik Mac'teki sesle konuşuyorum.")
            return nil
        }
    }

    /// Tries the pasted key with one word before storing it. nil: stored and selected.
    func saveCloudKey(_ typed: String) async -> String? {
        let key = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .failure(let failure) = await askCloud("Merhaba.", key: key) { return failure.text }
        do { try Self.cloudKeyStore.write(key) } catch { return "Anahtar, Anahtar Zinciri'ne kaydedilemedi." }
        cloudKey = .some(key)
        cloudPausedUntil = .distantPast
        settings.cloudVoice = true
        prepareGreeting()
        return nil
    }

    func removeCloudKey() {
        try? Self.cloudKeyStore.delete()
        cloudKey = .some(nil)
        settings.cloudVoice = false
        prepareGreeting()
    }

    var isInstalled: Bool { paths.isInstalled(fileExists: FileManager.default.fileExists(atPath:)) }

    // Only the fixed acknowledgement is cached. User audio and replies
    // never enter the cache. Never wait for a cold Piper process on wake.
    private var greeting: (voice: VoiceChoice, speed: VoiceSpeed, data: Data)?
    private var preparingGreeting: Task<Void,Never>?
    private var startup: Task<Bool,Never>?
    private var generation = 0
    private var serverEpoch = 0
    private var watchdog: Task<Void,Never>?
    var onGreetingStart: (() -> Void)?

    private var greetingTone: VoiceTone = .natural
    private var greetingCloud = false
    private var wantsCloud: Bool { settings.cloudVoice && hasCloudKey }

    func prepareGreeting() {
        let cloud = wantsCloud
        guard isInstalled || cloud, preparingGreeting == nil else { return }
        let voice = settings.voice, speed = settings.speed, tone = settings.tone, epoch = serverEpoch
        if greeting?.voice == voice, greeting?.speed == speed, greetingTone == tone, greetingCloud == cloud { return }
        preparingGreeting = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if self.serverEpoch == epoch { self.preparingGreeting = nil } }
            let ready = cloud ? true : await self.ensureServer()
            guard ready, !Task.isCancelled, self.wantsCloud == cloud,
                  self.settings.voice == voice, self.settings.speed == speed, self.settings.tone == tone,
                  let data = cloud ? await self.cloudAudio(VoiceLoop.efendim) : await self.piperAudio(VoiceLoop.efendim),
                  !Task.isCancelled, self.serverEpoch == epoch,
                  let audio = try? AVAudioPlayer(data:data),
                  audio.duration.isFinite, audio.duration > 0, audio.duration < 4 else { return }
            self.greeting = (voice,speed,data)
            self.greetingTone = tone
            self.greetingCloud = cloud
        }
    }

    func speak(_ text: String) async {
        stop()
        let turn = generation
        stopped = false
        onSpeech?(text)
        if text == VoiceLoop.efendim {
            if let greeting, greeting.voice == settings.voice, greeting.speed == settings.speed, greetingTone == settings.tone, greetingCloud == wantsCloud,
               await play(greeting.data, greeting:true) { return }
            guard turn == generation, !stopped else { return }
            prepareGreeting()
            await speakWithMac(text)
            return
        }
        if !usesCloud, let title = SpeechText.englishTitle(text) {
            await speakWithMac(title, language: "en-US")
            return
        }
        let chunks = SpeechText.chunks(text)
        guard !chunks.isEmpty else { return }
        let ready = usesCloud ? true : await ensureServer()
        guard ready else {
            if turn == generation, !stopped { await speakWithMac(text) }
            return
        }
        guard turn == generation, !stopped else { return }
        defer {
            if turn == generation {
                next?.cancel()
                next = nil
            }
        }
        next = Task { await self.synthesize(chunks[0]) }
        for index in chunks.indices {
            guard turn == generation, !stopped else { return }
            guard let audio = await next?.value, turn == generation, !stopped else {
                guard turn == generation, !stopped else { return }
                report(Self.failed)
                await speakWithMac(chunks[index...].joined(separator: " "))
                return
            }
            next = index + 1 < chunks.count ? Task { await self.synthesize(chunks[index + 1]) } : nil
            while held, turn == generation, !stopped { try? await Task.sleep(nanoseconds: 50_000_000) }
            guard turn == generation, !stopped else { return }
            if !(await play(audio)), turn == generation, !stopped {
                await speakWithMac(chunks[index])
            }
        }
    }

    func stop() {
        generation &+= 1
        stopped = true
        held = false
        player?.volume = 0
        player?.stop()
        next?.cancel()
        resumePlay(false)
        fallback.stop()
    }

    /// Called after a successful install so a later failure is reported again.
    func resetNotice() {
        reported = false
    }

    func shutdown() {
        stop()
        serverEpoch &+= 1
        startup?.cancel()
        startup = nil
        preparingGreeting?.cancel()
        preparingGreeting = nil
        greeting = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func report(_ message: String) {
        guard !reported else { return }
        reported = true
        onFallback?(message)
    }

    private func ensureServer() async -> Bool {
        if let startup { return await startup.value }
        let epoch = serverEpoch
        let task = Task { await self.startServer() }
        startup = task
        let ready = await task.value
        if epoch == serverEpoch { startup = nil }
        return ready && epoch == serverEpoch
    }

    private func startServer() async -> Bool {
        guard isInstalled else {
            report(Self.notInstalled)
            return false
        }
        if let process, process.isRunning { return true }
        if await healthy() { return true }

        guard !Task.isCancelled else { return false }
        let server = Process()
        server.executableURL = paths.python
        server.arguments = paths.serverArguments(voice: settings.voice, port: PiperPaths.port)
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        do {
            try server.run()
        } catch {
            report(Self.failed)
            return false
        }
        process = server

        for _ in 0..<160 {
            if Task.isCancelled { return false }
            if await healthy() { return true }
            if !server.isRunning { break }
            try? await Task.sleep(nanoseconds: 125_000_000)
        }
        report(Self.failed)
        return false
    }

    private func healthy() async -> Bool {
        guard let result = try? await session.data(for: PiperRequest.health(port: PiperPaths.port)) else { return false }
        return (result.1 as? HTTPURLResponse)?.statusCode == 200
    }

    private func synthesize(_ chunk: String) async -> Data? {
        if usesCloud {
            if let audio = await cloudAudio(chunk) { return audio }
            guard !Task.isCancelled, await ensureServer() else { return nil }
        }
        return await piperAudio(chunk)
    }

    private func piperAudio(_ chunk: String) async -> Data? {
        let request = PiperRequest.synthesize(text: chunk, voice: settings.voice, speed: settings.speed, tone: settings.tone, port: PiperPaths.port)
        guard let result = try? await session.data(for: request),
              (result.1 as? HTTPURLResponse)?.statusCode == 200,
              !result.0.isEmpty else { return nil }
        return result.0
    }

    private func play(_ data: Data, greeting: Bool = false) async -> Bool {
        guard !stopped, playContinuation == nil,
              let player = try? AVAudioPlayer(data: data),
              player.duration.isFinite, player.duration > 0, player.duration <= 180 else { return false }
        reference = PlaybackReference(wav: data)
        self.player = player
        player.volume = baseVolume * (ducked ? BargeInDetector.duckedVolume : 1)
        player.isMeteringEnabled = true
        player.delegate = self
        return await withCheckedContinuation { continuation in
            playContinuation = continuation
            // A fixed start time tells the echo canceller exactly when each sample leaves the speaker.
            guard begin(player) else { return }
            if greeting { onGreetingStart?() }
        }
    }

    private func resumePlay(_ success: Bool) {
        watchdog?.cancel()
        watchdog = nil
        if let last = plays.indices.last { plays[last].end = min(plays[last].end, Self.hostNow) }
        if let player, let reference {
            tail = (reference.level(at: success ? player.duration : player.currentTime) * Double(baseVolume), ProcessInfo.processInfo.systemUptime + 0.36)
        }
        player?.delegate = nil
        player?.stop()
        player = nil
        reference = nil
        let continuation = playContinuation
        playContinuation = nil
        continuation?.resume(returning:success)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard self.player === player else { return }
            self.resumePlay(flag)
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            guard self.player === player else { return }
            self.resumePlay(false)
        }
    }
}
