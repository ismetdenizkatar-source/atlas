import AVFoundation
import AtlasCore

/// Runs the local Whisper server (127.0.0.1 only) from the Piper/Whisper venv.
@MainActor
final class WhisperServer {
    private let paths: PiperPaths
    private let settings: Settings
    private let session = URLSession(configuration: .ephemeral)
    private var process: Process?
    private var runningModel: WhisperModel?

    init(paths: PiperPaths, settings: Settings) {
        self.paths = paths
        self.settings = settings
    }

    var isInstalled: Bool { paths.isWhisperInstalled(settings.whisperModel, fileExists: FileManager.default.fileExists(atPath:)) }

    func ensureRunning() async -> Bool {
        guard isInstalled else { return false }
        if let process, process.isRunning, runningModel == settings.whisperModel { return true }
        shutdown()
        if await healthy() { return true }

        guard let script = Bundle.main.url(forResource: "atlas_whisper", withExtension: "py") else { return false }
        let model = settings.whisperModel
        let server = Process()
        server.executableURL = paths.python
        server.arguments = [script.path, model.repo, "\(WhisperRequest.port)"]
        var environment = ProcessInfo.processInfo.environment
        environment["HF_HOME"] = paths.hfHome.path
        environment["HF_HUB_OFFLINE"] = "1"
        server.environment = environment
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        do { try server.run() } catch { return false }
        process = server
        runningModel = model

        for _ in 0..<180 { // the model takes a few seconds to load
            if await healthy() { return true }
            if !server.isRunning { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        shutdown()
        return false
    }

    func transcribe(_ wav: Data) async -> String? {
        guard let result = try? await session.data(for: WhisperRequest.transcribe(wav: wav, port: WhisperRequest.port)),
              (result.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        guard let raw = WhisperRequest.parse(result.0), let text = TranscriptFilter.clean(raw) else { return nil }
        let score = (try? JSONDecoder().decode(JSONValue.self,from:result.0))?["avg_logprob"]?.doubleValue
        if let score, score < -1.0 { return "[ses belirsiz]" }
        return text
    }

    func shutdown() {
        if let process, process.isRunning { process.terminate() }
        process = nil
        runningModel = nil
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
    var onRejected: (() -> Void)?
    var onTranscribing: (() -> Void)?

    var onLevel: ((Double) -> Void)?
    var interrupt: (() -> Void)? {
        didSet { monitorID = UUID(); buffer.removeAll(); busy = false }
    }
    private var monitorID = UUID()
    private var buffer = [Float]()
    private var busy = false
    private var generation = 0
    private let server: WhisperServer
    private let engine = AVAudioEngine()
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    private var tapInstalled = false
    private var activity = VoiceActivity()
    private var preRoll: [Float] = []
    private var utterance: [Float] = []
    private var collecting = false
    private var continuation: CheckedContinuation<[Float]?, Never>?
    private var timeoutTimer: Timer?

    init(server: WhisperServer) {
        self.server = server
    }

    func listen(timeout: TimeInterval) async -> String? {
        let current = generation
        guard await server.ensureRunning(), current == generation else { return nil }
        let started = Date()
        while current == generation && !Task.isCancelled {
            let remaining = timeout - Date().timeIntervalSince(started)
            guard remaining > 0, let audio = await capture(timeout: remaining) else { return nil }
            onTranscribing?()
            let wav = WAVEncoder.pcm16(samples: audio, sampleRate: Int(Self.sampleRate))
            let decoded = await server.transcribe(wav)
            guard current == generation else { return nil }
            if let decoded { return decoded }
            onRejected?()
        }
        return nil
    }

    func stop() {
        generation += 1
        interrupt = nil
        preRoll.removeAll()
        finish(nil)
        if engine.isRunning { engine.stop() }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
    }

    private func capture(timeout: TimeInterval) async -> [Float]? {
        finish(nil)
        do { try startEngine() } catch { return nil }
        var fresh = VoiceActivity()
        fresh.noiseFloor = activity.noiseFloor
        activity = fresh
        collecting = false
        utterance = []
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            timeoutTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.collecting else { return }
                    self.finish(nil)
                }
            }
        }
    }

    private func startEngine() throws {
        if !tapInstalled {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard let converter = AVAudioConverter(from: format, to: target) else { throw URLError(.cannotDecodeContentData) }
            let target = self.target
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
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
                Task { @MainActor in self?.process(samples) }
            }
            tapInstalled = true
        }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    private func process(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let level = (samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
        onLevel?(Double(level)*10)
        if interrupt != nil {
            buffer.append(contentsOf:samples)
            if buffer.count > 24000 { buffer.removeFirst(buffer.count - 24000) }
            if !busy, buffer.count >= 20800 {
                let chunk = buffer
                buffer = Array(buffer.suffix(8000))
                guard chunk.contains(where:{ abs($0) > 0.07 }) else { return }
                busy = true
                let id = monitorID
                Task {
                    let wav = WAVEncoder.pcm16(samples:chunk,sampleRate:16000)
                    let text = await server.transcribe(wav)
                    guard id == monitorID else { return }
                    busy = false
                    if let text {
                        let key = text.lowercased().filter { $0.isLetter }
                        if ["atlas","atlasdur","atlassus","atlasbekle"].contains(key) { interrupt?() }
                    }
                }
            }
            return
        }
        guard continuation != nil else { return }
        preRoll.append(contentsOf: samples)
        if preRoll.count > 4_800 { preRoll.removeFirst(preRoll.count - 4_800) } // 0.3 s before speech starts


        let rms = level
        switch activity.feed(rms: rms, duration: Double(samples.count) / Self.sampleRate) {
        case .started:
            collecting = true
            utterance = preRoll
        case .ended:
            if collecting {
                utterance.append(contentsOf: samples)
                finish(utterance)
            }
        case .none:
            if collecting { utterance.append(contentsOf: samples) }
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
