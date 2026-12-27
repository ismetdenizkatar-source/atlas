import AVFoundation
import AppKit
import AtlasCore

/// Runs the local Whisper server (127.0.0.1 only) from the Piper/Whisper venv.
@MainActor
final class WhisperServer {
    private let paths: PiperPaths
    private let settings: Settings
    private let session = URLSession(configuration: .ephemeral)
    private var process: Process?
    private var runningModel: WhisperModel?
    private var runningWake = false
    private var runningSpeaker = false

    init(paths: PiperPaths, settings: Settings) {
        self.paths = paths
        self.settings = settings
    }

    var isInstalled: Bool { paths.isWhisperInstalled(settings.whisperModel, fileExists: FileManager.default.fileExists(atPath:)) }
    /// The "Hey Atlas" model is installed and switched on in Ayarlar.
    var wakeModelEnabled: Bool { settings.heyAtlasModel && paths.isWakeModelInstalled(fileExists: FileManager.default.fileExists(atPath:)) }

    var speakerModelInstalled: Bool { paths.isSpeakerModelInstalled(fileExists: FileManager.default.fileExists(atPath:)) }
    /// A matching server left over from an ATLAS that crashed. It is used, and closed with ATLAS like its own.
    private var adopted: Int32?
    var processID: Int32? { process.flatMap { $0.isRunning ? $0.processIdentifier : nil } ?? adopted.flatMap { kill($0, 0) == 0 ? $0 : nil } }

    func ensureRunning() async -> Bool {
        guard isInstalled else { return false }
        let wake = paths.isWakeModelInstalled(fileExists: FileManager.default.fileExists(atPath:))
        let speaker = speakerModelInstalled
        if processID != nil, runningModel == settings.whisperModel, runningWake == wake, runningSpeaker == speaker { return true }
        shutdown()
        if let health = await healthData() {
            // Something already answers on the port, often a server left over from an earlier ATLAS.
            if WhisperRequest.healthMatches(health, model: settings.whisperModel.repo, wake: wake, speaker: speaker) {
                adopted = Self.serverPIDs().first
                runningModel = settings.whisperModel
                runningWake = wake
                runningSpeaker = speaker
                return true
            }
            Self.stopStaleServers()
            for _ in 0..<20 where await healthData() != nil { try? await Task.sleep(nanoseconds: 200_000_000) }
        }

        guard let script = Bundle.main.url(forResource: "atlas_whisper", withExtension: "py") else { return false }
        let model = settings.whisperModel
        let server = Process()
        server.executableURL = paths.python
        server.arguments = [script.path, model.repo, "\(WhisperRequest.port)"] + [wake ? paths.wakeModel.path : "", speaker ? paths.speakerModel.path : ""]
        var environment = ProcessInfo.processInfo.environment
        environment["HF_HOME"] = paths.hfHome.path
        environment["HF_HUB_OFFLINE"] = "1"
        server.environment = environment
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        do { try server.run() } catch { return false }
        process = server
        runningModel = model
        runningWake = wake
        runningSpeaker = speaker

        for _ in 0..<180 { // the model takes a few seconds to load
            if await healthy() { return true }
            if !server.isRunning { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        shutdown()
        return false
    }

    func transcribe(_ wav: Data, checkingWake: Bool = false, preview: Bool = false) async throws -> String? {
        let result = try await session.data(for: WhisperRequest.transcribe(wav: wav, port: WhisperRequest.port, preview: preview || checkingWake))
        guard (result.1 as? HTTPURLResponse)?.statusCode == 200, let raw = WhisperRequest.parse(result.0) else {
            throw URLError(.cannotParseResponse)
        }
        guard let text = TranscriptFilter.clean(raw) else { return nil }
        let score = (try? JSONDecoder().decode(JSONValue.self,from:result.0))?["avg_logprob"]?.doubleValue
        if checkingWake {
            guard let score, score >= -0.85 else { return nil }
        }
        if let score, score < -1.0 {
            // An uncertain wake-only transcript may prompt locally, never run a command.
            if score >= -1.3, WakeWord.parse(text) == .wakeOnly { return "Atlas" }
            return "[ses belirsiz]"
        }
        return text
    }

    func shutdown() {
        if let process, process.isRunning { process.terminate() }
        if let adopted { kill(adopted, SIGTERM) }
        adopted = nil
        process = nil
        runningModel = nil
        runningWake = false
    }

    /// Peak "Hey Atlas" score for a clip; nil when the model cannot answer (Whisper then decides).
    var canScoreWake: Bool { runningWake }

    func wakeScore(_ wav: Data) async -> Double? {
        guard let result = try? await session.data(for: WhisperRequest.wake(wav: wav, port: WhisperRequest.port)),
              (result.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return WhisperRequest.parseScore(result.0)
    }

    /// A voice fingerprint of the clip; nil when the model is missing or cannot answer (ATLAS then listens as usual).
    func embedding(_ wav: Data) async -> [Double]? {
        guard runningSpeaker, let result = try? await session.data(for: WhisperRequest.speaker(wav: wav, port: WhisperRequest.port)),
              (result.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return WhisperRequest.parseEmbedding(result.0)
    }

    private func healthData() async -> Data? {
        guard let result = try? await session.data(for: WhisperRequest.health(port: WhisperRequest.port)),
              (result.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return result.0
    }

    /// Stops ATLAS's own Whisper servers that hold the port with an outdated setup (never other programs).
    static func stopStaleServers() { for id in serverPIDs() { kill(id, SIGTERM) } }

    private static func serverPIDs() -> [Int32] {
        var found: [Int32] = []
        for pid in output("/usr/sbin/lsof", ["-ti", "tcp:\(WhisperRequest.port)", "-sTCP:LISTEN"]).split(separator: "\n") {
            guard let id = Int32(pid.trimmingCharacters(in: .whitespaces)),
                  output("/bin/ps", ["-p", "\(id)", "-o", "command="]).contains("atlas_whisper.py") else { continue }
            found.append(id)
        }
        return found
    }

    private static func output(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func healthy() async -> Bool {
        guard let result = try? await session.data(for: WhisperRequest.health(port: WhisperRequest.port)) else { return false }
        return (result.1 as? HTTPURLResponse)?.statusCode == 200
    }
}

/// Hears one utterance with the microphone, detects its end locally and has Whisper write it down.
@MainActor
final class WhisperListener: Listener {
    static let sampleRate = 16_000.0
    var onMicrophone: ((MicrophoneHealth.State) -> Void)?
    var onDecodeFailure: (() -> Void)?
    var onInputRetry: ((String) -> Void)?
    var musicWakeMode = false
    var waitingForWake = false
    var onSpeech: (() -> Void)?
    var onRejected: (() -> Void)?
    var onTranscribing: (() -> Void)?
    /// Reads the "Gürültü engelleme" setting each time the microphone is opened.
    var noiseReduction: () -> Bool = { false }
    /// The "Hey Atlas" model's verdict on each clip (nil: it did not answer).
    var onWakeScore: ((Double?) -> Void)?
    private var processingFailed = false
    private var processingActive = false

    var onLevel: ((Double) -> Void)?
    var playback = ""
    /// ATLAS's own loudness; see PiperSpeaker.ownLevel.
    var ownLevel: (() -> Double?)?
    var onDuck: ((Bool) -> Void)?
    /// Stops ATLAS's voice in place (true) or lets it go on from there (false).
    var onHold: ((Bool) -> Void)?
    /// Fall silent at once when somebody speaks. Not while music plays: a song sounds like somebody speaking.
    var pauses: (() -> Bool)?
    private var held = false
    private var heldHandoff = false
    /// What ATLAS played while the microphone recorded; see PiperSpeaker.played.
    var played: ((TimeInterval, Int) -> [Float]?)?
    private let echo = EchoCanceller()
    private let aligner = EchoAligner()
    /// What the user said over ATLAS, already understood: no second recording or transcript is needed.
    private var handoffText: String?
    private var lastDecode: TimeInterval = 0
    private var warming: Task<Void, Never>?
    private(set) var bargeStats = BargeInStats()
    var bargeReport: String { bargeStats.report(reduction: echo.reduction) + ", " + barge.measured + (aligner.shift.map { ", hizalama \(Int($0 * 1000)) ms" } ?? ", hizalama yok") }
    private var barge = BargeInDetector()
    private var bargeAudio: [Float] = []
    private var verification: Task<Void, Never>?
    private var speechEpoch = 0
    private var confirmedHandoff = false
    private var suppressTailUntil: TimeInterval = 0
    var interrupt: (() -> Void)? {
        didSet {
            speechEpoch += 1
            if interrupt != nil, oldValue == nil { warmUp() }
            verification?.cancel()
            verification = nil
            if !confirmedHandoff {
                barge.reset()
                bargeAudio.removeAll(keepingCapacity: true)
                hold(false)
                onDuck?(false)
            }
            if oldValue != nil, interrupt == nil, !confirmedHandoff {
                suppressTailUntil = ProcessInfo.processInfo.systemUptime + 0.18
            }
        }
    }
    private func hold(_ on: Bool) {
        guard held != on else { return }
        held = on
        onHold?(on)
    }
    private var monitor: Timer?
    private var health = InputHeartbeat(now: ProcessInfo.processInfo.systemUptime)
    private var lastState: MicrophoneHealth.State = .waiting
    private var recovery = InputRecovery()
    private var lastRouteRebuild: TimeInterval = 0
    private var retry: Task<Void, Never>?
    private var captureID = 0
    private var tapEpoch = 0
    var microphoneState: MicrophoneHealth.State {
        retry == nil ? health.state(at: ProcessInfo.processInfo.systemUptime) : .stalled
    }
    private var generation = 0
    private let server: WhisperServer
    private var engine = AVAudioEngine()
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    private var tapInstalled = false
    private var activity = VoiceActivity()
    private var preRoll: [Float] = []
    private var utterance: [Float] = []
    private var collecting = false
    private var continuation: CheckedContinuation<[Float]?, Never>?
    private var injected: String?
    private var timeoutTimer: Timer?
    private var preview = WakePreview()
    private var previewTask: Task<String?, Never>?
    private var previewEnabled = false
    private var probeID = 0
    private var lastVoice: TimeInterval = 0
    private var decodeStart: TimeInterval = 0
    private var failures = 0
    private(set) var wakeTiming: WakeTiming?
    /// The user's voice profile while "yalnızca benim sesim" is on; nil means everybody is heard.
    var voiceProfile: (() -> VoiceProfileStore?)?
    var onOtherSpeaker: (() -> Void)?
    var onDecoded: ((Double) -> Void)?
    /// From "the call is complete" to "ATLAS is silent", in milliseconds.
    var onInterruptConfirmed: ((String, Double) -> Void)?
    private(set) var level: Double = 0
    /// The early check asks the small "Hey Atlas" model instead of Whisper.
    private var previewScores = false

    private func cancelPreview() {
        probeID &+= 1
        previewTask?.cancel()
        previewTask = nil
    }

    init(server: WhisperServer) {
        self.server = server
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as? AVAudioEngine) === self.engine else { return }
                // Starting the engine also posts this; only a stopped engine means the input really broke.
                guard !self.engine.isRunning else { return }
                self.inputRouteChanged(reason: "Ses cihazı değişti.")
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.inputRouteChanged(reason: "Mac uykudan döndü.") }
        }
    }

    /// The Mac woke up or the audio device changed while listening: rebuild the input right away instead of waiting for the stall check.
    func inputRouteChanged(reason: String) {
        guard continuation != nil, retry == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastRouteRebuild > 3 else { return } // never rebuild in a loop
        lastRouteRebuild = now
        recovery.connected()
        scheduleRetry(reason: reason)
    }

    func listen(timeout: TimeInterval) async -> String? {
        let current = generation
        wakeTiming = nil
        let started = Date()
        while current == generation && !Task.isCancelled {
            guard await server.ensureRunning(), current == generation, !Task.isCancelled else { return nil }
            if let text = handoffText {
                handoffText = nil
                return text
            }
            let remaining = timeout - Date().timeIntervalSince(started)
            let interrupted = confirmedHandoff, wasHeld = heldHandoff
            heldHandoff = false
            let musicOnly = musicWakeMode
            let gated = waitingForWake && !interrupted && server.wakeModelEnabled
            previewEnabled = !interrupted && waitingForWake
            previewScores = gated
            guard remaining > 0, let audio = await capture(timeout: remaining),
                  current == generation, !Task.isCancelled else { return nil }
            if let text = injected {
                injected = nil
                cancelPreview()
                return text
            }
            var clearCall = false
            let early = await previewTask?.value
            guard current == generation, !Task.isCancelled else { return nil }
            if gated, let early, WakeWord.parse(early) == .wakeOnly {
                clearCall = true
            } else if gated {
                decodeStart = ProcessInfo.processInfo.systemUptime
                // Only a clip the "Hey Atlas" model accepts is worth a Whisper pass.
                let wav = WAVEncoder.pcm16(samples: audio, sampleRate: Int(Self.sampleRate))
                let score = await server.wakeScore(wav)
                let verdict = WakeGate.decide(score)
                guard current == generation, !Task.isCancelled else { return nil }
                if verdict == .reject { onRejected?(); onWakeScore?(score); continue }
                onWakeScore?(score)
                clearCall = WakeGate.isClearCall(score: score, clipSeconds: Double(audio.count) / Self.sampleRate)
            }
            // Not while ATLAS itself is talking: its own voice in the clip would hide the user's.
            if !interrupted, let profile = voiceProfile?() {
                let seconds = Double(audio.count) / Self.sampleRate
                let clip = WAVEncoder.pcm16(samples: audio, sampleRate: Int(Self.sampleRate))
                if seconds >= VoiceProfileStore.minimumSeconds, let voice = await server.embedding(clip),
                   profile.verdict(voice, clipSeconds: seconds).decision == .other {
                    guard current == generation, !Task.isCancelled else { return nil }
                    cancelPreview()
                    onOtherSpeaker?()
                    continue
                }
                guard current == generation, !Task.isCancelled else { return nil }
            }
            onTranscribing?()
            let decoded: String?
            // An unchanged preview can finish during or after capture.
            // Only a standalone wake may finish capture early. Mixed commands
            // still use the original end-of-speech boundary.
            cancelPreview()
            guard current == generation, !Task.isCancelled else { return nil }
            if clearCall {
                decoded = "Hey Atlas"
            } else if let early, WakeWord.parse(early) == .wakeOnly {
                decoded = early
            } else {
                decodeStart = ProcessInfo.processInfo.systemUptime
                let wav = WAVEncoder.pcm16(samples: audio, sampleRate: Int(Self.sampleRate))
                do {
                    decoded = try await server.transcribe(wav)
                    lastDecode = ProcessInfo.processInfo.systemUptime
                    onDecoded?((ProcessInfo.processInfo.systemUptime - decodeStart) * 1000)
                } catch {
                    guard current == generation, !Task.isCancelled else { return nil }
                    failures += 1
                    onDecodeFailure?()
                    // Restart a dead local worker instead of repeating requests
                    // to a closed port on each user utterance.
                    if failures >= 2 { server.shutdown(); failures = 0 }
                    continue
                }
            }
            guard current == generation, !Task.isCancelled else { return nil }
            failures = 0
            if let decoded {
                if WakeWord.parse(decoded) == .wakeOnly {
                    wakeTiming = WakeTiming(lastVoice:lastVoice,decoding:decodeStart,
                                            recognized:ProcessInfo.processInfo.systemUptime)
                }
                if musicOnly || musicWakeMode {
                    guard decoded != "[ses belirsiz]", WakeWord.parse(decoded) != .none else {
                        onRejected?()
                        continue
                    }
                    return decoded
                }
                if !interrupted { return decoded }
                // "Atlas" or "dur" alone: ATLAS is quiet now, keep listening for what comes next.
                let said = wasHeld ? BargeInText.decidePaused(decoded, playback: playback) : BargeInText.decide(decoded, playback: playback)
                if case .command(let command) = said { return command }
            }
            onRejected?()
        }
        return nil
    }

    /// One spoken sentence for the voice profile. The samples stay in memory and are dropped after the fingerprint is made.
    func sample(timeout: TimeInterval) async -> [Double]? {
        guard continuation == nil, let audio = await capture(timeout: timeout), !audio.isEmpty else { return nil }
        return await server.embedding(WAVEncoder.pcm16(samples: audio, sampleRate: Int(Self.sampleRate)))
    }

    /// ⌥Space while waiting for "Atlas": behave exactly as if the wake word had been heard.
    func inject(_ text: String) {
        guard continuation != nil else { return }
        injected = text
        finish([])
    }

    /// ATLAS says something on its own (alarm, reminder): do not take its voice for a call.
    func mute(_ on: Bool) { suppressTailUntil = ProcessInfo.processInfo.systemUptime + (on ? 60 : 0.35) }

    func stop() {
        injected = nil
        generation += 1
        confirmedHandoff = false
        heldHandoff = false
        handoffText = nil
        warming?.cancel()
        suppressTailUntil = 0
        barge = BargeInDetector()
        bargeAudio.removeAll()
        playback = ""
        interrupt = nil
        preRoll.removeAll()
        finish(nil)
        resetInput()
        retry?.cancel()
        retry = nil
        recovery.connected()
    }

    private func resetInput() {
        cancelPreview()
        preview = WakePreview()
        monitor?.invalidate()
        monitor = nil
        tapEpoch += 1
        if engine.isRunning { engine.stop() }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine = AVAudioEngine()
        activity = VoiceActivity()
        preRoll.removeAll()
        utterance.removeAll()
        collecting = false
        health = InputHeartbeat(now: ProcessInfo.processInfo.systemUptime)
        lastState = .waiting
        onLevel?(0)
    }

    private func reportState() {
        let state = microphoneState
        guard state != lastState else { return }
        lastState = state
        if state == .receiving { recovery.connected() }
        onMicrophone?(state)
    }

    private func checkInput() {
        reportState()
        guard recovery.shouldReconnect(lastState) else { return }
        scheduleRetry(reason: "Mikrofondan veri gelmiyor.")
    }

    private func connectInput() {
        guard retry == nil else { return }
        do { try startEngine() }
        catch {
            if processingActive {
                // This route cannot start with voice processing: fall back to the plain input once.
                processingFailed = true
                processingActive = false
                onInputRetry?(VoiceProcessingPolicy.failureNotice)
            }
            let code = (error as NSError).code
            scheduleRetry(reason: "Ses girişi henüz hazır değil (\(code)).")
        }
    }

    private func scheduleRetry(reason: String) {
        guard retry == nil else { return }
        resetInput()
        let epoch = tapEpoch
        let session = generation
        let delay = recovery.nextDelay()
        retry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            catch { return }
            guard let self, self.generation == session, self.tapEpoch == epoch else { return }
            self.retry = nil
            self.connectInput()
        }
        if recovery.attempts == 1 { onInputRetry?(reason) }
        onMicrophone?(.stalled)
    }

    private func capture(timeout: TimeInterval) async -> [Float]? {
        finish(nil)
        connectInput()
        cancelPreview()
        preview = WakePreview()
        lastVoice = 0
        decodeStart = 0
        captureID += 1
        let currentCapture = captureID
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var fresh = VoiceActivity()
        fresh.noiseFloor = activity.noiseFloor
        activity = fresh
        utterance = confirmedHandoff ? bargeAudio : []
        bargeAudio.removeAll()
        confirmedHandoff = false
        collecting = !utterance.isEmpty
        if collecting { activity.resumeSpeech() }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            timeoutTimer = Timer.scheduledTimer(withTimeInterval: min(timeout, 0.25), repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.captureID == currentCapture, !self.collecting,
                          ProcessInfo.processInfo.systemUptime >= deadline else { return }
                    self.finish(nil)
                }
            }
        }
    }

    private func startEngine() throws {
        if !tapInstalled {
            let input = engine.inputNode
            // Plain input by default: the wake word must reach the detector even at low levels.
            // "Gürültü engelleme" (opt-in) turns on Apple's echo cancellation and noise suppression.
            var policy = VoiceProcessingPolicy(enabled: noiseReduction())
            if processingFailed { policy.failed() }
            processingActive = false
            if policy.shouldEnable {
                _ = engine.mainMixerNode // voice processing needs the output unit in the graph
                do {
                    try input.setVoiceProcessingEnabled(true)
                    processingActive = true
                    if #available(macOS 14.0, *) {
                        // Do not turn the user's music down while ATLAS listens for its name.
                        input.voiceProcessingOtherAudioDuckingConfiguration =
                            AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
                    }
                } catch {
                    processingFailed = true
                    onInputRetry?(VoiceProcessingPolicy.failureNotice)
                }
            }
            let epoch = tapEpoch
            health = InputHeartbeat(now: ProcessInfo.processInfo.systemUptime)
            let heartbeat = health
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate.isFinite, (8000...384000).contains(format.sampleRate) else { throw URLError(.cannotDecodeContentData) }
            guard let converter = AVAudioConverter(from: format, to: target) else { throw URLError(.cannotDecodeContentData) }
            let target = self.target
            // Keep the tap on the hardware format. A route change invalidates
            // the converter; drop that buffer and let the heartbeat reconnect.
            input.installTap(onBus: 0, bufferSize: 512, format: nil) { [weak self] buffer, when in
                let time = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : ProcessInfo.processInfo.systemUptime
                guard buffer.frameLength > 0, buffer.frameLength <= 65536,
                      buffer.format.isEqual(format) else { return }
                let ratio = target.sampleRate / format.sampleRate
                let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
                guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
                var supplied = false
                var error: NSError?
                converter.convert(to: output, error: &error) { _, status in
                    if supplied {
                        status.pointee = .noDataNow
                        return nil
                    }
                    supplied = true
                    status.pointee = .haveData
                    return buffer
                }
                guard error == nil, let channel = output.floatChannelData?[0] else { return }
                let samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
                guard !samples.isEmpty else { return }
                let level = (samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
                guard level.isFinite else { return }
                heartbeat.observe(rms: level, now: ProcessInfo.processInfo.systemUptime)
                Task { @MainActor in
                    guard let self, self.tapEpoch == epoch else { return }
                    self.process(samples, level: level, time: time)
                }
            }
            tapInstalled = true
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
            lastState = .waiting
            monitor?.invalidate()
            let epoch = tapEpoch
            monitor = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.tapEpoch == epoch else { return }
                    self.checkInput()
                }
            }
        }
    }

    /// A model that rested is slow the first time. Wake it while ATLAS talks, so an interruption is understood quickly.
    private func warmUp() {
        guard ProcessInfo.processInfo.systemUptime - lastDecode > 20, warming == nil else { return }
        warming = Task { [weak self, server] in
            // Not in the first moment: the voice for the first sentence is being made then.
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if !Task.isCancelled, let self, self.interrupt != nil, self.verification == nil {
                let hum = (0..<9_600).map { Float(0.002 * sin(Double($0) * 0.07)) }
                _ = try? await server.transcribe(WAVEncoder.pcm16(samples: hum, sampleRate: 16_000), preview: true)
                self.lastDecode = ProcessInfo.processInfo.systemUptime
            }
            self?.warming = nil
        }
    }

    /// Called with everything heard since the user started talking over ATLAS.
    private func verifyInterrupt(_ clip: [Float]) {
        bargeStats.checked += 1
        let epoch = speechEpoch
        let began = ProcessInfo.processInfo.systemUptime
        let paused = held
        verification = Task { [weak self, server] in
            let wav = WAVEncoder.pcm16(samples: clip, sampleRate: 16_000)
            // The small model answers much faster; Whisper is only needed when it is not sure.
            var confirmed = false
            if server.canScoreWake, let score = await server.wakeScore(wav) { confirmed = score >= 0.5 }
            var other = false
            if !confirmed, paused, let profile = self?.voiceProfile?() {
                let seconds = Double(clip.count) / 16_000
                if seconds >= VoiceProfileStore.minimumSeconds, let voice = await server.embedding(wav) {
                    other = profile.verdict(voice, clipSeconds: seconds).decision == .other
                }
            }
            var heard: String?
            if !confirmed, !other { heard = try? await server.transcribe(wav, preview: true) }
            guard let self, !Task.isCancelled, self.speechEpoch == epoch, let stop = self.interrupt else { return }
            self.verification = nil
            let said = paused ? BargeInText.decidePaused(heard, playback: self.playback) : BargeInText.decide(heard, playback: self.playback)
            guard confirmed || said != .ignore else {
                if heard == nil || heard == "[ses belirsiz]" { self.bargeStats.unclear += 1 }
                if paused { self.bargeStats.resumed += 1 }
                self.barge.rejected()
                self.hold(false)
                self.onDuck?(false)
                return
            }
            self.bargeStats.accepted += 1
            self.lastDecode = ProcessInfo.processInfo.systemUptime
            self.onInterruptConfirmed?("kesme sonrası", (ProcessInfo.processInfo.systemUptime - began) * 1000)
            // The user has been quiet since: what was understood is complete, so do not record and decode it again.
            let since = self.bargeAudio.dropFirst(clip.count)
            let quiet = since.count >= 4_800 && self.bargeAudio.count < 16_000 * 11 && WhisperListener.loudest(since) < max(0.006, self.barge.noiseLevel * 3.5)
            if paused, quiet {
                if !confirmed, case .command(let text) = said { self.handoffText = text }
                stop()
                self.interrupt = nil
                return
            }
            self.confirmedHandoff = true
            self.heldHandoff = paused
            self.interrupt = nil
            stop()
            self.hold(false)
            self.onDuck?(false)
        }
    }

    private static func loudest(_ samples: ArraySlice<Float>) -> Double {
        var top: Float = 0
        for start in stride(from: samples.startIndex, to: samples.endIndex, by: 320) {
            let part = samples[start..<min(start + 320, samples.endIndex)]
            top = max(top, part.reduce(Float.zero) { $0 + $1 * $1 } / Float(part.count))
        }
        return Double(top.squareRoot())
    }

    private func process(_ samples: [Float], level: Float, time: TimeInterval) {
        if lastState != .receiving { reportState() }
        self.level = min(1, Double(level) * 45)
        onLevel?(min(1, Double(level) * 45))
        if interrupt != nil || confirmedHandoff {
            // Take ATLAS's own voice out first, so a user who is quieter than ATLAS is still noticed and understood.
            var clean = samples
            if interrupt != nil, let own = played?(time + (aligner.shift ?? 0), samples.count) {
                if !held { aligner.push(samples, at: time) { played?($0, $1) } }
                clean = echo.process(samples, reference: own)
            }
            bargeAudio.append(contentsOf: clean)
            guard interrupt != nil else { return }
            let action = barge.push(clean, playing: ownLevel?() ?? nil, pausing: pauses?() ?? false)
            // Before anyone talks only the last moment is kept; from then on everything, so no word is lost.
            let limit = barge.isDucked ? 16_000 * 12 : 8_000
            if bargeAudio.count > limit { bargeAudio.removeFirst(bargeAudio.count - limit) }
            switch action {
            case .pause:
                bargeStats.paused += 1
                hold(true)
                onInterruptConfirmed?("kesme", barge.reaction * 1000)
            case .duck: bargeStats.lowered += 1; onDuck?(true)
            case .restore: bargeStats.echo += 1; onDuck?(false)
            case .verify: verifyInterrupt(bargeAudio)
            case .none: break
            }
            return
        }
        guard ProcessInfo.processInfo.systemUptime >= suppressTailUntil else { return }
        guard continuation != nil else { return }
        // Analyze short windows even when the driver supplies a large buffer.
        // A transient in a single callback must not look like sustained speech.
        let step = 320
        for offset in stride(from: 0, to: samples.count, by: step) {
            guard continuation != nil else { break }
            let frame = samples[offset..<min(offset + step, samples.count)]
            let rms = (frame.reduce(Float.zero) { $0 + $1 * $1 } / Float(frame.count)).squareRoot()
            consume(frame, rms: rms)
        }
    }

    private func previewWake() {
        let probe = probeID
        let clip = utterance
        let scoring = previewScores
        decodeStart = ProcessInfo.processInfo.systemUptime
        previewTask = Task { [weak self, server] in
            guard !Task.isCancelled else { return nil }
            let wav = WAVEncoder.pcm16(samples: clip, sampleRate: 16_000)
            let text: String?
            if scoring {
                let score = await server.wakeScore(wav)
                text = WakeGate.isClearCall(score: score, clipSeconds: Double(clip.count) / 16_000) ? "Hey Atlas" : nil
            } else {
                text = try? await server.transcribe(wav,checkingWake:true,preview:true)
            }
            guard let self, self.probeID == probe, !Task.isCancelled else { return nil }
            if self.preview.decoded(text) == .accept, self.collecting {
                self.finish(self.utterance)
            }
            return text
        }
    }

    private func consume(_ frame: ArraySlice<Float>, rms: Float) {
        preRoll.append(contentsOf: frame)
        if preRoll.count > 4800 { preRoll.removeFirst(preRoll.count - 4800) }
        let duration = Double(frame.count) / Self.sampleRate
        let quietLevel = activity.wakeSilenceLevel(music:musicWakeMode)
        if rms >= quietLevel && previewTask == nil { lastVoice = ProcessInfo.processInfo.systemUptime }
        switch activity.feed(rms: rms, duration: duration, music: musicWakeMode) {
        case .started:
            onSpeech?()
            collecting = true
            utterance = preRoll
        case .ended:
            if collecting {
                utterance.append(contentsOf: frame)
                if preview.quiet < 0.14 { cancelPreview() }
                finish(utterance)
            }
        case .none:
            if collecting { utterance.append(contentsOf: frame) }
        }
        guard collecting, previewEnabled else { return }
        switch preview.feed(rms:rms,duration:duration,ambient:quietLevel,music:musicWakeMode) {
        case .decode: previewWake()
        case .discard:
            cancelPreview()
            lastVoice = ProcessInfo.processInfo.systemUptime
        case .accept: finish(utterance)
        case .wait: break
        }
    }

    private func finish(_ audio: [Float]?) {
        timeoutTimer?.invalidate()
        timeoutTimer = nil
        collecting = false
        preRoll.removeAll()
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(returning: audio)
    }
}
