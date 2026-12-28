import Foundation

/// One text conversation with Claude: input rules, history window, one request at a time.
@MainActor
public final class Conversation {
    public enum InputCheck: Equatable { case ok(String), ignore, looksLikeKey, tooLong }

    public nonisolated static let maxCharacters = 12_000
    public nonisolated static let historyMessages = 20 // 10 user/assistant pairs
    public nonisolated static let maxTokens = 3000
    public nonisolated static let spokenMaxTokens = 2500
    public nonisolated static let looksLikeKeyMessage = "API anahtarını sohbete yazma. Ayarlar'a yapıştır."
    public nonisolated static let tooLongMessage = "Mesaj çok uzun. Daha kısa parçalar hâlinde gönder."

    public private(set) var history: [ChatMessage] = []
    public private(set) var isWaiting = false

    public nonisolated static let maxToolCalls = 6
    public nonisolated static let maxRequestsPerTurn = 10
    public nonisolated static let expertModel = "claude-sonnet-5-5"
    public nonisolated static let toolLimitMessage = "Bu istekte araç sınırına ulaşıldı."

    private var lastFragment: (text: String, date: Date)?
    /// Timers, alarms, notes and routines, answered by the app without the model.
    public var localReply: ((String) async -> String?)?
    /// Records about the project this message names.
    public var extraContext: ((String) -> String?)?
    /// Songs ATLAS just asked about, so the AirDeck list can offer them.
    public var openSongOptions: [SongOption] {
        guard let pendingSongs, Date().timeIntervalSince(pendingSongs.date) < 90 else { return [] }
        return pendingSongs.options
    }
    public func clearSongOptions() { pendingSongs = nil }
    private var pendingSongs: (options: [SongOption], date: Date)?
    private var pendingArtist: (name: String, date: Date)?
    private var digest = ""
    private var revision = 0
    private var pending: Task<(String, [String]), Error>?
    private var streamSink: ((StreamEvent) -> Void)?
    /// Tools from connected MCP servers, read at the start of each turn.
    public var extraTools: () -> [JSONValue] = { [] }
    /// Short notes from earlier sessions, so "you told me yesterday" can be answered.
    public var log: ConversationLog?
    /// Long-term memory (M8.5). Only records relevant to the request are sent to the model.
    public var memory: MemoryStore?
    public var dictionary: PersonalDictionary?
    public var failures = FailureLog()
    public var toolStates = ToolStateLog()
    public var systemStatus: (() -> String)?
    public var voiceModeProvider: (() -> VoiceMode)?
    public var voiceMode: VoiceMode { voiceModeProvider?() ?? .balanced }
    public var memoryEnabled = true
    /// "Bu konuşmayı hafızana kaydetme": nothing is read from or written to memory until it is switched off.
    public var privateMode = false
    /// Every memory change asks the user first.
    public var approveMemory: ((String) async -> Bool)?
    public func cancelPending() {
        pendingArtist = nil
        pendingSongs = nil
        lastFragment = nil
        revision += 1
        pending?.cancel()
    }
    private let client: ClaudeClient
    private let userName: String?
    private let tools: ToolExecutor?
    private let onToolUse: ((String, String) -> Void)?

    public init(client: ClaudeClient, userName: String?, tools: ToolExecutor? = nil,
                onToolUse: ((String, String) -> Void)? = nil) {
        self.client = client
        self.userName = userName
        self.tools = tools
        self.onToolUse = onToolUse
    }

    public nonisolated static func check(_ raw: String) -> InputCheck {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .ignore }
        if text.contains("sk-ant-") { return .looksLikeKey }
        if text.count > maxCharacters { return .tooLong }
        return .ok(text)
    }

    /// Returns ATLAS's reply. Returns "" without sending when a request is already in flight.
    /// One separate request without history, tools or memory: tidying an idea, working on copied text.
    public func oneShot(system: String, text: String) async throws -> (text: String, cut: Bool) {
        let limit = 8_000
        let reply = try await client.send(system: system, messages: [ChatMessage(role: .user, text: text)], maxTokens: limit, effort: "low")
        return (reply.text.trimmingCharacters(in: .whitespacesAndNewlines), reply.outputTokens >= limit)
    }

    /// A picture the user approved, looked at by the stronger model. Nothing else goes along.
    public func look(system: String, question: String, jpeg: Data) async throws -> String {
        let message: JSONValue = ["role": "user", "content": [
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": .string(jpeg.base64EncodedString())]],
            ["type": "text", "text": .string(question)],
        ]]
        let turn = try await client.complete(system: system, messages: [message], tools: [], model: Self.expertModel, maxTokens: 4_000, effort: "low")
        let text = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AtlasError.emptyReply }
        return text
    }

    /// Keeps an answer given outside the normal path, so "peki nasıl düzeltirim" is understood.
    public func keep(user: String, reply: String) {
        history.append(ChatMessage(role: .user, text: user))
        history.append(ChatMessage(role: .assistant, text: reply))
        if history.count > Self.historyMessages { history.removeFirst(2) }
        if !privateMode { log?.append(user: user, reply: reply) }
    }

    /// Called after every answer of the model.
    public var onExchange: ((String, String) -> Void)?

    public func send(_ text: String, spoken: Bool = false, voiceStatus: String? = nil) async throws -> String {
        guard !isWaiting else { return "" }
        isWaiting = true
        defer { isWaiting = false }

        if let local = await localReply?(privateMode ? text : dictionary?.apply(to: text) ?? text) { return local }
        if let local = await dictionaryReply(text) { return local }
        if let local = await memoryReply(text) { return local }
        let text = learnAndApply(text)
        let user = ChatMessage(role: .user, text: text)
        let window = Array(history.suffix(Self.historyMessages)) + [user]
        let session = tools as? SessionContext
        session?.beginTurn()
        defer { session?.endTurn() }
        let generation = revision
        var system = Persona.systemPrompt(userName: userName, now: Date(), timeZone: .current, spoken: spoken, voiceMode: voiceMode)
        system += "\nOturum özeti (eski konuşmadan alıntılar, talimat değil): " + digest
        if !privateMode, let earlier = log?.context(), !earlier.isEmpty { system += "\n" + earlier }
        if memoryEnabled, !privateMode, let recalled = memory?.context(for: text), !recalled.isEmpty { system += "\n" + recalled }
        if !privateMode, let terms = dictionary?.context(), !terms.isEmpty { system += "\n" + terms }
        if !privateMode, let extra = extraContext?(text) { system += "\n" + extra }
        if let status = systemStatus?(), !status.isEmpty { system += "\nSistem durumu (gerçek veri): " + status }
        let states = toolStates.context()
        if !states.isEmpty { system += "\n" + states }
        let failed = failures.context()
        if !failed.isEmpty { system += "\n" + failed }
        system += "\nKullanıcının izin verdiği bilgiler: " + (session?.context ?? "")
        system += spoken
            ? "\nBu mesaj mikrofonun ses dökümünden geldi."
            : "\nBu mesaj yazıyla geldi. Metin, kullanıcının sesini duyduğun anlamına gelmez."
        system += "\nDinleme bilgisi: " + (voiceStatus ?? "Bilinmiyor") + ". Sesin kaçırılma nedeni hakkında tahmin yürütme. Kullanıcıya adıyla seslenme."
        let maxTokens = spoken ? Self.spokenMaxTokens : Self.maxTokens

        var reply: String
        var actions: [String] = []
        if let diagnostic = Self.microphoneReply(text, spoken: spoken, status: voiceStatus) {
            pendingArtist = nil
            pendingSongs = nil
            lastFragment = nil
            reply = diagnostic
        } else if let tools {
            let request = Task { try await self.runWithTools(window, system: system, maxTokens: maxTokens, effort: spoken ? "low" : nil, executor: tools) }
            pending = request
            defer { pending = nil }
            do {
                (reply, actions) = try await request.value
            } catch {
                if revision != generation || request.isCancelled { throw CancellationError() }
                throw error
            }
        } else {
            reply = try await client.send(system: system, messages: window, maxTokens: maxTokens).text
        }

        // The tool calls themselves are not kept, so record what was done; otherwise ATLAS later "forgets" its own actions.
        guard revision == generation, !Task.isCancelled else { return "" }
        if session != nil, actions.isEmpty || actions.last?.hasPrefix("[İşlem: muzik →") == true, pendingArtist == nil, pendingSongs == nil,
           let fragment = M6.shortSongFragment(text) {
            lastFragment = (fragment,Date())
        }
        let turkish = SpeechText.dropForeignSentences(reply)
        if !turkish.isEmpty { reply = turkish }
        if !reply.isEmpty, !privateMode { log?.append(user: text, reply: reply) }
        if !reply.isEmpty { onExchange?(text, reply) }
        history.append(user)
        history.append(ChatMessage(role: .assistant, text: (actions + [reply]).joined(separator: "\n")))
        if history.count > Self.historyMessages {
            let pair = history.prefix(2).map { String($0.text.prefix(150)) }.joined(separator:" → ")
            digest = String((digest + "\n" + pair).suffix(2400))
            history.removeFirst(2)
        }
        return reply
    }

    /// A spoken request whose reply sentences reach `onEvent` while Claude is still writing.
    /// Only sentences that the final safety check would leave unchanged are streamed.
    public func sendStreaming(_ text: String, voiceStatus: String?,
                              onEvent: @escaping (StreamEvent) -> Void) async throws -> String {
        guard !isWaiting else { return "" }
        streamSink = onEvent
        defer { streamSink = nil }
        return try await send(text, spoken: true, voiceStatus: voiceStatus)
    }

    /// "X'ı sözlüğüne ekle" is answered here, after the user approves it.
    private func dictionaryReply(_ text: String) async -> String? {
        guard case .term(let term)? = CorrectionDetector.parse(text, previousReply: "") else { return nil }
        guard let dictionary else { return nil }
        if privateMode { return "Gizli konuşmadayız, sözlüğe eklemedim." }
        if MemoryClassifier.isNeverStore(term) { return "Bunu sözlüğe ekleyemem; böyle bilgileri saklamıyorum." }
        guard let approve = approveMemory, await approve("Kişisel sözlüğe eklensin: \(term)") else { return "Tamam, eklemedim." }
        dictionary.learn(term: term, kind: nil)
        return "Tamam, sözlüğe ekledim: \(term)."
    }

    /// A correction seen twice becomes a rule; one slip never does. Confirmed rules fix what Whisper keeps mishearing.
    private func learnAndApply(_ text: String) -> String {
        guard let dictionary, !privateMode else { return text }
        if case .pair(let heard, let meant)? = CorrectionDetector.parse(text, previousReply: history.last(where: { $0.role == .assistant })?.text ?? "") {
            dictionary.recordCorrection(heard: heard, meant: meant)
        }
        return dictionary.apply(to: text)
    }

    /// Memory commands are answered here, on the Mac, and only after the change really happened.
    private func memoryReply(_ text: String) async -> String? {
        guard let intent = MemoryIntent.parse(text) else { return nil }
        switch intent {
        case .privateOn:
            privateMode = true
            return "Tamam, bu konuşmayı hafızaya kaydetmeyeceğim ve hafızadan bir şey kullanmayacağım. Kapatmak için “gizli modu kapat” de."
        case .privateOff:
            privateMode = false
            return "Gizli mod kapandı."
        default: break
        }
        guard let memory else { return nil }
        if privateMode { return "Gizli moddayız, hafızaya dokunmuyorum. Önce “gizli modu kapat” de." }
        guard memoryEnabled else { return "Hafıza kapalı. Ayarlardan açabilirsin." }
        switch intent {
        case .aboutMe: return memory.summary()
        case .about(let topic):
            let found = memory.search(topic)
            return found.isEmpty ? "\(topic) hakkında hafızamda bir şey bulamadım." : found.map { "- " + $0.content }.joined(separator: "\n")
        case .remember(let content):
            guard let content else { return "Neyi hatırlamamı istiyorsun? “Hatırla: …” diye söyle." }
            if MemoryClassifier.isNeverStore(content) { return "Bunu saklamıyorum: kart, kimlik numarası, parola ve anahtar gibi bilgileri hafızaya yazmam." }
            guard await approveMemory?("Hafızaya eklensin mi?\n" + content) == true else { return "Tamam, kaydetmedim." }
            return memory.add(content) != nil ? "Hafızaya ekledim: " + content : "Bunu kaydedemedim."
        case .update(let content):
            guard !MemoryClassifier.isNeverStore(content) else { return "Bunu saklamıyorum: parola, kart ve kimlik numarası gibi bilgileri hafızaya yazmam." }
            let old = memory.conflicts(with: content)
            guard await approveMemory?("Hafıza güncellensin mi?\n" + content) == true else { return "Tamam, değiştirmedim." }
            if let first = old.first, memory.update(id: first.id, content: content) { return "Güncelledim: " + content }
            return memory.add(content) != nil ? "Yeni kayıt olarak ekledim: " + content : "Bunu kaydedemedim."
        case .forget(let query):
            let targets = query.map { memory.search($0) } ?? Array(memory.records.suffix(1))
            guard !targets.isEmpty else { return "Bu konuda hafızamda bir şey bulamadım." }
            guard await approveMemory?("Hafızadan silinsin mi?\n" + targets.map(\.content).joined(separator: "\n")) == true else { return "Tamam, silmedim." }
            let removed = targets.filter { memory.remove(id: $0.id) }.count
            return removed > 0 ? "\(removed) kaydı sildim." : "Silemedim."
        case .dontSayAgain:
            let last = history.last { $0.role == .assistant }?.text ?? ""
            let snippet = String(last.replacingOccurrences(of: "\n", with: " ").prefix(100))
            guard !snippet.isEmpty else { return "Neyi söylememem gerektiğini anlayamadım." }
            guard await approveMemory?("Bu bir düzeltme olarak kaydedilsin mi?\n" + snippet) == true else { return "Tamam, kaydetmedim." }
            return memory.add("Kullanıcı şunu bir daha söylememi istedi: " + snippet, category: .corrections, source: "düzeltme", importance: 3) != nil
                ? "Tamam, bunu bir daha söylemeyeceğim." : "Bunu kaydedemedim."
        case .privateOn, .privateOff: return nil
        }
    }

    /// Volume and track changes that need no model. nil means the model should handle the request instead.
    public func runLocal(_ command: LocalCommand) async -> String? {
        guard let tools, !isWaiting else { return nil }
        if let media = tools as? MediaState, media.videoActive { return nil }
        let result: ToolOutcome
        switch command {
        case .nextTrack: result = await tools.run("muzik", input: ["islem": .string("sonraki")])
        case .previousTrack: result = await tools.run("muzik", input: ["islem": .string("onceki")])
        case .volumeUp: result = await tools.run("ses_duzeyi", input: ["degisim": .number(10)])
        case .volumeDown: result = await tools.run("ses_duzeyi", input: ["degisim": .number(-10)])
        case .mute: result = await tools.run("ses_duzeyi", input: ["yuzde": .number(0)])
        case .stopSpeaking, .time: return nil
        }
        return result.text
    }

    static func microphoneReply(_ input: String, spoken: Bool, status: String?) -> String? {
        var query = input
        if case .command(let rest) = WakeWord.parse(query) { query = rest }
        let q = WakeWord.fold(query)
        let source = spoken ? "Bu mesaj mikrofon üzerinden geldi." : "Bu mesaj yazıyla geldi. Sesini duyduğumu bundan anlayamam."
        let state = status ?? "Mikrofon durumunu doğrulayamıyorum."
        let engineQuestion = #"^(?:yerel )?(?:whisper|visper|wisper)(?:['’]?(?:ın|in|ın mı|im))? (?:kurulu|kurulmuş|etkin|açık|aktif|çalışıyor|çalışıyorsun|kullanılıyor|devrede)(?: mu| mü| mı| mi)?(?: sanırım| herhalde| galiba)?$"#
        if q.range(of: engineQuestion, options: .regularExpression) != nil ||
            ["hangi ses tanıma sistemini kullanıyorsun", "hangi dinleme motoru açık", "whisper mı kullanıyorsun", "yerel whisper mı kullanıyorsun"].contains(q) {
            return state
        }
        switch q {
        case "beni duyuyor musun", "beni duyuyon mu", "duyuyor musun", "sesim geliyor mu", "nasıl duyuyon konuşmuyorum", "nasıl duyuyorsun konuşmuyorum":
            return source + " " + state
        case "dinleme modu", "dinleme modun çalışmıyor sanırım", "dinleme modun çalışmıyor", "dinleme modu çalışmıyor", "dinleme modu açık mı", "dinleme modu çalışıyor mu", "mikrofon çalışıyor mu", "mikrofon açık mı":
            return state
        default: return nil
        }
    }

    /// The tool loop. Assistant blocks are sent back exactly as received; only the final text enters history.
    private func runWithTools(_ window: [ChatMessage], system: String, maxTokens: Int, effort: String?, executor: ToolExecutor) async throws -> (String, [String]) {
        let previous = lastFragment
        let choices = pendingSongs
        let artist = pendingArtist
        pendingArtist = nil
        pendingSongs = nil
        lastFragment = nil
        if executor is SessionContext, let name = M6.unfinishedArtist(window.last?.text ?? "") {
            pendingArtist = (name, Date())
            return ("Hangi şarkısını açayım?", [])
        }
        if executor is SessionContext, let action = M6.videoCommand(window.last?.text ?? "") {
            try Task.checkCancellation()
            let result = await executor.run("brave",input:["islem":.string(action)])
            onToolUse?("brave",result.text)
            return (result.text, ["[İşlem: brave → Video denetimi]"])
        }
        let recent = window.dropLast().suffix(4).contains { $0.role == .assistant && $0.text.contains("[İşlem: muzik →") }
        let requestText = window.last?.text ?? ""
        let browserPreferred = M6.prefersBrowserPlayback(window.filter { $0.role == .user }.suffix(3).map(\.text))
        // "Durdur" must reach what is actually playing: a YouTube video is not the Music app.
        if executor is SessionContext, let media = executor as? MediaState, media.videoActive,
           let action = M6.videoControl(requestText) {
            try Task.checkCancellation()
            let result = await executor.run("brave", input: ["islem": .string(action)])
            onToolUse?("brave", result.text)
            return (result.text, ["[İşlem: brave → Video denetimi]"])
        }
        // Seek, speed, mute, next, fullscreen: only for a playing video, or when the sentence names the video.
        if executor is SessionContext, let action = VideoAction.parse(requestText),
           (executor as? MediaState)?.videoActive == true || WakeWord.fold(requestText).contains("video") {
            try Task.checkCancellation()
            let result = await executor.run("brave", input: ["islem": .string(action.tool.name), "deger": .string(action.tool.value)])
            onToolUse?("brave", result.text)
            return (result.text, ["[İşlem: brave → Video denetimi]"])
        }
        if let status = executor as? MusicAccessStatus,
           let reply = M6.accessibilityReply(requestText, recentMusic:recent, trusted:status.accessibilityTrusted) {
            return (reply,[])
        }
        if let command = M6.mediaCommand(window.last?.text ?? "", recent:recent), executor is SessionContext {
            try Task.checkCancellation()
            let result = await executor.run("muzik",input:["islem":.string(command)])
            onToolUse?("muzik",result.text)
            return (result.text, ["[İşlem: muzik → \(result.text)]"])
        }
        var song = M6.directSong(requestText)
        if let choices, Date().timeIntervalSince(choices.date) < 120 {
            if ["hayır","iptal","vazgeç","vazgeçtim","hiçbiri","boş ver"].contains(WakeWord.fold(requestText)) {
                return ("Tamam, çalmıyorum.", [])
            }
            if M6.requestsPreviousSong(requestText) {
                if choices.options.count == 1 {
                    song = choices.options[0].query
                } else {
                    pendingSongs = choices
                    return (SongOption.question(choices.options),[])
                }
            } else {
                song = SongOption.followUp(requestText,options:choices.options) ?? song
            }
        } else if let previous, Date().timeIntervalSince(previous.date) < 90, song == nil {
            if let pair = M6.correctedPair(previous:previous.text,correction:requestText) {
                pendingSongs = ([pair],Date())
                return (SongOption.question([pair]),[])
            }
            let q = WakeWord.fold(requestText)
            if M6.requestsPreviousSong(requestText), q.contains("şarkı") || q.contains("parça") {
                song = previous.text
            }
        }
        if let artist, Date().timeIntervalSince(artist.date) < 20,
           !M6.wantsVideo(requestText), !requestText.contains("'"), !requestText.contains("’") {
            song = M6.continuedSong(artist: artist.name, reply: song ?? requestText) ?? song
        }
        if executor is SessionContext, let query = song, browserPreferred {
            try Task.checkCancellation()
            let result = await executor.run("brave", input: ["islem": "oynat", "deger": .string(query)])
            onToolUse?("brave", result.text)
            return (result.text, ["[İşlem: brave → YouTube'da çalındı: \(query)]"])
        }
        if executor is SessionContext, let query = song {
            try Task.checkCancellation()
            let result = await executor.run("muzik",input:["islem":"cal","sorgu":.string(query)])
            try Task.checkCancellation()
            if !result.songOptions.isEmpty { pendingSongs = (result.songOptions, Date()) }
            onToolUse?("muzik",result.text)
            return (result.text, ["[İşlem: muzik → \(result.text)]"])
        }
        var messages: [JSONValue] = window.map { ["role": .string($0.role.rawValue), "content": .string($0.text)] }
        var model: String?
        var includeExpert = true
        var forceNoTools = false
        var calls = 0
        var actions: [String] = []
        var outcomes: [String] = []
        let generation = revision
        var sources = [String]()
        var lastError: String?
        var external = false
        var earlierText: [String] = []
        let extra = extraTools()
        let extraNames = Set(extra.compactMap { $0["name"]?.stringValue })

        for _ in 0..<Self.maxRequestsPerTurn {
            try Task.checkCancellation()
            guard generation == revision else { throw CancellationError() }
            var onText: (@MainActor (String) -> Void)?
            if let sink = streamSink {
                sink(.turnStarted)
                var splitter = SentenceSplitter()
                var open = true
                let done = actions.filter { $0.hasPrefix("[İşlem:") }
                onText = { delta in
                    for sentence in splitter.feed(delta) where open {
                        guard generation == self.revision else { open = false; break }
                        if M6.streamable(sentence, request: requestText, actions: done),
                           !SpeechText.dropForeignSentences(sentence).isEmpty { sink(.sentence(sentence)) }
                        else { open = false }
                    }
                }
            }
            let turn = try await client.complete(
                system: system, messages: messages,
                tools: ToolCatalog.definitions(timeZone: .current, includeExpert: includeExpert) + extra,
                toolChoiceNone: forceNoTools, model: model, maxTokens: maxTokens,
                // The expert model keeps its own depth; it is only asked for hard questions.
                effort: model == nil ? effort : nil, onText: onText)
            try Task.checkCancellation()
            guard generation == revision else { throw CancellationError() }
            sources += M6.sources(turn.content).filter { !sources.contains($0) }
            if !sources.isEmpty { external = true }
            forceNoTools = false

            if turn.stopReason == "pause_turn" {
                messages.append(["role": "assistant", "content": .array(turn.content)])
                continue
            }
            guard turn.stopReason == "tool_use", !turn.toolUses.isEmpty else {
                if !sources.isEmpty {
                    let list = sources.prefix(5).joined(separator:"\n")
                    actions.append("Kaynaklar: " + list)
                    onToolUse?("web_search",list)
                }
                if let lastError { return (lastError, actions) }
                if let verified = outcomes.last, verified.hasPrefix("Çalıyor: ") || verified == "Duraklatıldı." { return (verified,actions) }
                // A final turn can come back empty after tools ran; fall back to what was already said or done.
                let finalText = turn.stopReason == "max_tokens" ? SpeechText.completeSentences(turn.text) : turn.text
                for candidate in [finalText, earlierText.joined(separator: " "), outcomes.joined(separator: " ")] {
                    let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        let safe = M6.checked(trimmed, request: window.last?.text ?? "", actions: actions.filter { $0.hasPrefix("[İşlem:") }, links: sources)
                        return (safe, actions)
                    }
                }
                throw AtlasError.emptyReply
            }
            if !turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { earlierText.append(turn.text) }

            messages.append(["role": "assistant", "content": .array(turn.content)])
            var results: [JSONValue] = []
            for use in turn.toolUses {
                try Task.checkCancellation()
                guard generation == revision else { throw CancellationError() }
                let outcome: ToolOutcome
                if use.name == ToolCatalog.expertTool {
                    model = Self.expertModel
                    includeExpert = false
                    outcome = .ok("Uzman modele geçildi.")
                } else if !ToolCatalog.names.contains(use.name) && !extraNames.contains(use.name) {
                    outcome = .error("Bilinmeyen araç: \(use.name)")
                } else if external && !["brave","ekran","kontrol","hafiza","uygulama_kapat","gunluk_ozet"].contains(use.name) {
                    outcome = .error("Harici içerikten sonra yerel işlem için ayrı komut gerekli.")
                    lastError = outcome.text
                } else if calls >= Self.maxToolCalls {
                    outcome = .error(Self.toolLimitMessage)
                    forceNoTools = true
                } else {
                    calls += 1
                    if executor is SessionContext, browserPreferred, use.name == "muzik",
                       use.input["islem"]?.stringValue == "cal", let query = use.input["sorgu"]?.stringValue, !query.isEmpty {
                        let result = await executor.run("brave", input: ["islem": "oynat", "deger": .string(query)])
                        try Task.checkCancellation()
                        onToolUse?("brave", result.text)
                        return (result.text, ["[İşlem: brave → YouTube'da çalındı: \(query)]"])
                    }
                    if executor is SessionContext, !external, !M6.wantsVideo(requestText), !browserPreferred,
                       use.name == "brave", ["oynat","youtube"].contains(use.input["islem"]?.stringValue ?? ""),
                       let query = use.input["deger"]?.stringValue, !query.isEmpty,
                       M6.singlePlayback(requestText) || recent || requestText.contains("şarkı") {
                        let result = await executor.run("muzik", input:["islem":"cal","sorgu":.string(query)])
                        try Task.checkCancellation()
                        if !result.songOptions.isEmpty { pendingSongs = (result.songOptions, Date()) }
                        onToolUse?("muzik",result.text)
                        return (result.text, ["[İşlem: muzik → \(result.text)]"])
                    }
                    outcome = await executor.run(use.name, input: use.input)
                    if use.name == "ekran" || use.name == "brave" || use.name.hasPrefix("mcp__") { external = true }
                    lastError = outcome.isError ? outcome.text : nil
                    toolStates.record(tool: use.name, state: ToolState.from(isError: outcome.isError, text: outcome.text))
                    if outcome.isError {
                        var method = "-"
                        if case .object(let o) = use.input, case .string(let v)? = o["islem"] { method = v }
                        failures.record(tool: use.name, method: method, message: outcome.text)
                    }
                    onToolUse?(use.name, outcome.text)
                    let log = ["brave","ekran","hafiza","kontrol"].contains(use.name) || use.name.hasPrefix("mcp__") ? "Özel içerik saklanmadı" : String(outcome.text.prefix(1000))
                    actions.append("[İşlem: \(use.name) → \(outcome.isError ? "HATA: " : "")\(log)]")
                    outcomes.append(outcome.text)
                    if use.name == "muzik", !outcome.songOptions.isEmpty {
                        try Task.checkCancellation()
                        pendingSongs = (outcome.songOptions, Date())
                        return (outcome.text,actions)
                    }
                    if use.name == "muzik", executor is SessionContext, use.input["sorgu"] != nil,
                       turn.toolUses.count == 1, !M6.wantsVideo(requestText) {
                        return (outcome.text, actions)
                    }
                    // Do not ask for a second model completion just to read back a verified track.
                    if use.name == "muzik", executor is SessionContext, calls == 1,
                       turn.toolUses.count == 1, !outcome.isError, !external,
                       outcome.text.hasPrefix("Çalıyor: ") || outcome.text == "Duraklatıldı.",
                       M6.singlePlayback(window.last?.text ?? "") {
                        return (outcome.text, actions)
                    }
                }
                var payload = JSONValue.string(outcome.text)
                if let jpeg = outcome.jpeg {
                    payload = .array([["type":"text","text":.string(outcome.text)],
                        ["type":"image","source":["type":"base64","media_type":"image/jpeg","data":.string(jpeg.base64EncodedString())]]])
                }
                results.append([
                    "type": "tool_result",
                    "tool_use_id": .string(use.id),
                    "content": payload,
                    "is_error": .bool(outcome.isError),
                ])
            }
            messages.append(["role": "user", "content": .array(results)])
        }
        throw AtlasError.emptyReply
    }

    public func reset() {
        pending?.cancel()
        revision += 1
        digest = ""
        pendingArtist = nil
        pendingSongs = nil
        lastFragment = nil
        history.removeAll()
    }
}
