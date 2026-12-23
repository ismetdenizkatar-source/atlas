import Foundation

/// Something that hears one utterance: returns it after a pause, or nil if nothing was said in time.
@MainActor
public protocol Listener: AnyObject {
    func listen(timeout: TimeInterval) async -> String?
    func stop()
}

/// Something that says text out loud and returns when it has finished.
@MainActor
public protocol Speaker: AnyObject {
    func speak(_ text: String) async
    func stop()
}

public enum VoiceEvent: Equatable {
    case waitingForWake, awakened, listening, heard(String), thinking, replied(String), speaking, info(String), ended
}

/// The spoken conversation: listen → think → speak → listen for a follow-up, and the "Atlas" listening mode.
@MainActor
public final class VoiceLoop {
    public static let microphoneOff = "ATLAS’ın mikrofonunu ve dinleme modunu kapattım."
    public static let goodbye = "Tamam, ihtiyacın olursa buradayım."
    public static let efendim = "Efendim?"
    public static let listeningModeExpired = "Dinleme modu 10 dakika dolduğu için kapandı. Tekrar açmak için menüden Dinleme Modu'nu seç."
    public static let microphoneUnavailable = "Mikrofonu dinleyemiyorum, dinleme modunu kapattım. Mikrofon iznini kontrol edip tekrar dene."
    public static let followUpTimeout: TimeInterval = 8
    public static let continuationTimeout: TimeInterval = 2.5
    public static let holdTimeout: TimeInterval = 30
    public static let wakeListenTimeout: TimeInterval = 55

    private let listener: Listener
    private let speaker: Speaker
    private let respond: (String) async throws -> String
    private let onEvent: (VoiceEvent) -> Void
    private let now: () -> Date
    public var mediaPlaying: () -> Bool = { false }
    /// When set, replies are spoken sentence by sentence while Claude is still writing.
    public var respondStreaming: ((String, @escaping (StreamEvent) -> Void) async throws -> String)?
    /// Runs a simple local command on the Mac (media, volume). nil means "not handled": the model answers.
    public var runLocal: ((LocalCommand) async -> String?)?
    public var timeZone: TimeZone = .current
    /// Read live, so a change in Settings applies to the next answer.
    public var voiceModeProvider: (() -> VoiceMode)?
    private var storedVoiceMode: VoiceMode = .balanced
    public var voiceMode: VoiceMode {
        get { voiceModeProvider?() ?? storedVoiceMode }
        set { storedVoiceMode = newValue }
    }
    private var unspokenTail: String?
    /// How long to wait for a follow-up after an answer.
    public var conversationTimeout: TimeInterval = VoiceLoop.followUpTimeout
    /// Used for measuring and for duplicate detection; kept apart from `now`, which drives deadlines.
    public var clock: () -> Date = Date.init
    public var latency = LatencyStats()
    /// Said once when an answer takes longer than this, so silence does not look like "not heard".
    public static let waitingPhrase = "Bakıyorum."
    public var waitingAfter: TimeInterval = 2.5
    private var waitingTask: Task<Void, Never>?
    public var pendingSpeechCount: Int { queue.count + (queueTask == nil ? 0 : 1) }
    private var turnStarted: Date?
    private var lastUtterance: (key: String, at: Date)?
    private var lastEfendim: Date?
    private static let duplicateWindow: TimeInterval = 2.5
    private var queue: [String] = []
    private var queueTask: Task<Void, Never>?
    private var speechInterrupted = false
    private var cancelled = false
    public private(set) var isRunning = false

    public init(listener: Listener, speaker: Speaker, respond: @escaping (String) async throws -> String,
                onEvent: @escaping (VoiceEvent) -> Void, now: @escaping () -> Date = Date.init) {
        self.listener = listener
        self.speaker = speaker
        self.respond = respond
        self.onEvent = onEvent
        self.now = now
    }

    public func runConversation(firstCommand: String?) async {
        isRunning = true
        cancelled = false
        defer { isRunning = false }
        await conversation(firstCommand)
    }

    public func runListeningMode(until deadline: Date?) async {
        isRunning = true
        cancelled = false
        defer { isRunning = false }
        var quickFailures = 0

        while !cancelled {
            if let deadline, now() >= deadline {
                onEvent(.info(Self.listeningModeExpired))
                break
            }
            onEvent(.waitingForWake)
            let started = now()
            guard let heard = await listener.listen(timeout: Self.wakeListenTimeout) else {
                // A listener that gives up instantly (no permission, no microphone) must not spin forever.
                if now().timeIntervalSince(started) < 0.5 {
                    quickFailures += 1
                    if quickFailures >= 3 { onEvent(.info(Self.microphoneUnavailable)); break }
                } else {
                    quickFailures = 0
                }
                continue
            }
            quickFailures = 0
            if cancelled { break }
            switch WakeWord.parse(heard) {
            case .command(let command):
                await conversation(command)
            case .wakeOnly:
                onEvent(.awakened)
                await sayEfendim()
                await conversation(nil)
            case .none:
                continue
            }
        }
    }

    public func cancel() {
        cancelled = true
        queue.removeAll()
        listener.stop()
        speaker.stop()
    }

    /// The user spoke over ATLAS: stop the current sentence and drop the rest of this answer.
    public func interruptSpeech() {
        speechInterrupted = true
        queue.removeAll()
        speaker.stop()
    }

    private func markFirstSpeech() {
        guard let started = turnStarted else { return }
        latency.record("ilk sesli yanıt", ms: clock().timeIntervalSince(started) * 1000)
        turnStarted = nil
    }

    private func sayEfendim() async {
        if let last = lastEfendim, clock().timeIntervalSince(last) < Self.duplicateWindow { return }
        lastEfendim = clock()
        await say(Self.efendim)
    }

    private func startWaitingPhrase() {
        waitingTask?.cancel()
        waitingTask = Task { [weak self] in
            guard let delay = self?.waitingAfter else { return }
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.cancelled, !self.speechInterrupted, self.voiceMode.speaks,
                  self.turnStarted != nil, self.queueTask == nil else { return }
            // Not counted as the first spoken answer.
            self.queue.append(Self.waitingPhrase)
            self.onEvent(.speaking)
            self.queueTask = Task { [weak self] in
                await self?.drainQueue()
                if let self, self.turnStarted != nil, !self.cancelled { self.onEvent(.thinking) }
            }
        }
    }

    private func enqueue(_ text: String) {
        markFirstSpeech()
        queue.append(text)
        guard queueTask == nil else { return }
        onEvent(.speaking)
        queueTask = Task { [weak self] in await self?.drainQueue() }
    }

    private func drainQueue() async {
        while !queue.isEmpty, !cancelled, !speechInterrupted {
            await speaker.speak(queue.removeFirst())
        }
        queue.removeAll()
        queueTask = nil
    }

    private func conversation(_ firstCommand: String?) async {
        var next = firstCommand
        while !cancelled {
            var utterance: String
            if let pending = next {
                utterance = pending
                next = nil
            } else {
                onEvent(.listening)
                guard let heard = await listener.listen(timeout: conversationTimeout), !cancelled else { break }
                utterance = heard
            }
            utterance = await completed(utterance)
            if WakeWord.isHold(utterance) {
                onEvent(.listening)
                guard let more = await listener.listen(timeout: Self.holdTimeout), !cancelled else { break }
                next = more
                continue
            }

            if WakeWord.microphoneOff(utterance) {
                onEvent(.heard(utterance))
                cancel()
                onEvent(.replied(Self.microphoneOff))
                break
            }
            if case .wakeOnly = WakeWord.parse(utterance) {
                await sayEfendim()
                continue
            }
            if utterance == "[ses belirsiz]" {
                if mediaPlaying() { break }
                await say("Net duyamadım, tekrar eder misin?")
                continue
            }
            if WakeWord.isEnd(utterance) {
                await say(Self.goodbye)
                break
            }
            // The same transcript twice in a row is one request, not two.
            let key = WakeWord.fold(utterance)
            let received = clock()
            if let last = lastUtterance, last.key == key, received.timeIntervalSince(last.at) < Self.duplicateWindow { continue }
            lastUtterance = (key, received)
            turnStarted = received

            if let local = LocalCommand.parse(utterance) {
                onEvent(.heard(utterance))
                var answer: String?
                switch local {
                case .stopSpeaking:
                    queue.removeAll()
                    speaker.stop()
                    latency.record("yerel komut", ms: clock().timeIntervalSince(received) * 1000)
                    turnStarted = nil
                    continue
                case .time: answer = LocalCommand.timeReply(now: clock(), timeZone: timeZone)
                default: answer = await runLocal?(local)
                }
                if let answer, !cancelled {
                    latency.record("yerel komut", ms: clock().timeIntervalSince(received) * 1000)
                    onEvent(.replied(answer))
                    await say(answer)
                    if mediaPlaying() { break }
                    continue
                }
            }
            if let tail = unspokenTail, !tail.isEmpty, voiceMode.speaks,
               ["devamını oku", "devamını söyle", "gerisini oku"].contains(where: { WakeWord.fold(utterance).contains($0) }) {
                unspokenTail = nil
                onEvent(.heard(utterance))
                await say(tail)
                if mediaPlaying() { break }
                continue
            }
            onEvent(.heard(utterance))
            onEvent(.thinking)
            speechInterrupted = false
            startWaitingPhrase()
            defer { waitingTask?.cancel() }
            do {
                if let streaming = respondStreaming {
                    speechInterrupted = false
                    var speech = StreamedSpeech(request: utterance, mode: voiceMode)
                    let reply = try await streaming(utterance) { [weak self] event in
                        guard let self, !self.cancelled, !self.speechInterrupted else { return }
                        switch event {
                        case .turnStarted: speech.turnStarted()
                        case .sentence(let sentence):
                            if let text = speech.accept(sentence) { self.enqueue(text) }
                        }
                    }
                    waitingTask?.cancel()
                    if cancelled { break }
                    onEvent(.replied(reply))
                    unspokenTail = SpeechText.unspoken(reply, mode: voiceMode)
                    let tail = speech.remainder(for: reply)
                    if let running = queueTask {
                        onEvent(.speaking) // re-arm interruption for the sentences still playing
                        await running.value
                    }
                    if !speechInterrupted { await say(tail) }
                    if mediaPlaying() { break }
                    continue
                }
                let reply = try await respond(utterance)
                waitingTask?.cancel()
                await queueTask?.value
                if cancelled { break }
                onEvent(.replied(reply))
                unspokenTail = SpeechText.unspoken(reply, mode: voiceMode)
                await say(SpeechText.spokenReply(reply, request: utterance, mode: voiceMode))
                // Song lyrics must not be accepted as an open-ended follow-up.
                if mediaPlaying() { break }
            } catch is CancellationError {
                queue.removeAll()
                await queueTask?.value
                if !cancelled { onEvent(.info("İşlem durduruldu.")) }
                if mediaPlaying() { break }
                continue
            } catch {
                queue.removeAll()
                await queueTask?.value
                if cancelled { break }
                let atlasError = (error as? AtlasError) ?? .unexpected(status: -1)
                onEvent(.info(atlasError.turkishMessage))
                await say(atlasError.turkishMessage)
                break
            }
        }
        lastEfendim = nil
        onEvent(.ended)
    }

    /// A sentence that stopped midway ("… Apple Music üzerinden") gets a few more seconds to be finished.
    private func completed(_ first: String) async -> String {
        var text = first
        var rounds = 0
        while EndpointPolicy.looksIncomplete(text), rounds < 2, !cancelled {
            guard let more = await listener.listen(timeout: Self.continuationTimeout), !cancelled else { break }
            text += " " + more
            rounds += 1
        }
        return text
    }

    private func say(_ text: String) async {
        guard !cancelled, !text.isEmpty, voiceMode.speaks else { return }
        onEvent(.speaking)
        markFirstSpeech()
        await speaker.speak(text)
    }
}
