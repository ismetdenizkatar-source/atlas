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
    var playbackSnapshot: (PlaybackReference?, TimeInterval) {
        (reference, player?.currentTime ?? 0)
    }
    private var playContinuation: CheckedContinuation<Void, Never>?
    private var stopped = false
    private var reported = false

    init(paths: PiperPaths, settings: Settings) {
        self.paths = paths
        self.settings = settings
        super.init()
    }

    var isInstalled: Bool { paths.isInstalled(fileExists: FileManager.default.fileExists(atPath:)) }

    func speak(_ text: String) async {
        stopped = false
        onSpeech?(text)
        // Keep English titles on a native English voice instead of spelling them in Turkish.
        if let title = SpeechText.englishTitle(text) {
            await fallback.speak(title,language:"en-US")
            return
        }
        let chunks = SpeechText.chunks(text)
        guard !chunks.isEmpty else { return }
        guard await ensureServer() else {
            if !stopped { await fallback.speak(text) }
            return
        }

        guard !stopped else { return }
        defer { next?.cancel(); next = nil }
        next = Task { await self.synthesize(chunks[0]) }
        for index in chunks.indices {
            guard !stopped else { return }
            guard let audio = await next?.value, !stopped else {
                guard !stopped else { return }
                report(Self.failed)
                if !stopped { await fallback.speak(chunks[index...].joined(separator: " ")) }
                return
            }
            next = index + 1 < chunks.count ? Task { await self.synthesize(chunks[index + 1]) } : nil
            await play(audio)
        }
    }

    func stop() {
        stopped = true
        player?.volume = 0
        player?.stop()
        next?.cancel()
        resumePlay()
        fallback.stop()
    }

    /// Called after a successful install so a later failure is reported again.
    func resetNotice() {
        reported = false
    }

    func shutdown() {
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func report(_ message: String) {
        guard !reported else { return }
        reported = true
        onFallback?(message)
    }

    private func ensureServer() async -> Bool {
        guard isInstalled else {
            report(Self.notInstalled)
            return false
        }
        if let process, process.isRunning { return true }
        if await healthy() { return true }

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

        for _ in 0..<40 {
            if stopped { return false }
            if await healthy() { return true }
            if !server.isRunning { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        report(Self.failed)
        return false
    }

    private func healthy() async -> Bool {
        guard let result = try? await session.data(for: PiperRequest.health(port: PiperPaths.port)) else { return false }
        return (result.1 as? HTTPURLResponse)?.statusCode == 200
    }

    private func synthesize(_ chunk: String) async -> Data? {
        let request = PiperRequest.synthesize(text: chunk, voice: settings.voice, speed: settings.speed, port: PiperPaths.port)
        guard let result = try? await session.data(for: request),
              (result.1 as? HTTPURLResponse)?.statusCode == 200,
              !result.0.isEmpty else { return nil }
        return result.0
    }

    private func play(_ data: Data) async {
        guard !stopped, let player = try? AVAudioPlayer(data: data) else { return }
        reference = PlaybackReference(wav: data)
        self.player = player
        player.isMeteringEnabled = true
        player.delegate = self
        await withCheckedContinuation { continuation in
            playContinuation = continuation
            if !player.play() { resumePlay() }
        }
    }

    private func resumePlay() {
        player?.delegate = nil
        player = nil
        reference = nil
        let continuation = playContinuation
        playContinuation = nil
        continuation?.resume()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard self.player === player else { return }
            self.resumePlay()
        }
    }
}
