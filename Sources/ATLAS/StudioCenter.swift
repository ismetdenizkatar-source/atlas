import AppKit
import AtlasCore

/// Explains what is on the screen, opens live television and talks a project through.
@MainActor
final class StudioCenter {
    private unowned let chat: ChatWindowController
    private unowned let tools: MacToolExecutor
    private unowned let voice: VoiceController
    private let book: ProjectBook
    private let settings: Settings
    private var talk: Discussion?
    private var idle: Task<Void, Never>?

    init(chat: ChatWindowController, tools: MacToolExecutor, voice: VoiceController, book: ProjectBook, settings: Settings) {
        self.chat = chat
        self.tools = tools
        self.voice = voice
        self.book = book
        self.settings = settings
    }

    /// Goes into every request while a project is being discussed.
    var context: String? { talk.map { Discussion.context(project: $0.project, records: book.records($0.project)) } }

    func heard(_ user: String, _ reply: String) {
        guard talk != nil, chat.conversation?.privateMode != true else { return }
        talk?.add(user: user, reply: reply)
        waitForMore()
    }

    func reply(to text: String) async -> String? {
        if talk != nil, Discussion.isEnd(text) { return await finish() }
        if let project = Discussion.start(text, projects: book.projects.map(\.name)) {
            guard chat.conversation?.privateMode != true else { return "Gizli konuşmadayız; proje kayıtlarını kullanmam gerektiği için tartışmayı başlatmadım." }
            // An open talk about another project is written down first.
            if let open = talk, open.project != project, !open.isEmpty { chat.append("PROJE", await finish()) }
            if talk?.project != project { talk = Discussion(project: project) }
            voice.patience = 30
            chat.append("BİLGİ", "\(project) tartışması başladı. Bitirmek için “tartışmayı bitir” de.")
            waitForMore()
            return nil // the model opens the talk, with the project's records
        }
        if let question = LookCommand.question(text) { return await look(question, asked: text) }
        if let command = TVCommand.parse(text) { return await television(command) }
        return nil
    }

    // MARK: Screen

    private func look(_ question: String, asked: String) async -> String {
        guard let conversation = chat.conversation else { return "Önce Ayarlar’dan Claude anahtarını eklemen gerekiyor." }
        tools.beginTurn()
        let shot = tools.look()
        tools.endTurn()
        guard let jpeg = shot.jpeg else { return shot.text }
        chat.setStatus("Ekrana bakıyorum…")
        do {
            let answer = try await conversation.look(system: LookCommand.system,
                                                     question: question.isEmpty ? "Bu pencerede ne sorun var ve ne yapmalıyım?" : question, jpeg: jpeg)
            conversation.keep(user: asked, reply: answer)
            return answer
        } catch {
            return "Ekrana bakamadım. " + ((error as? AtlasError) ?? .unexpected(status: -1)).turkishMessage
        }
    }

    // MARK: Television

    private func television(_ command: TVCommand) async -> String {
        tools.beginTurn()
        defer { tools.endTurn(); voice.refreshStatus() }
        let name: String?
        switch command {
        case .stop:
            let result = await tools.run("brave", input: ["islem": "duraklat"])
            return result.isError ? result.text : "Yayını durdurdum. Sekme açık duruyor."
        case .channel(let wanted): name = wanted
        case .news: name = nil
        case .last: name = settings.lastTV
        }
        let result = await tools.television(name)
        if let channel = result.channel { settings.lastTV = name ?? channel }
        return result.outcome.text
    }

    // MARK: Discussion

    private func waitForMore() {
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20 * 60 * 1_000_000_000)
            guard !Task.isCancelled, let self, self.talk != nil else { return }
            let text = await self.finish()
            self.chat.append("PROJE", "Tartışma yarım kaldı, buraya kadarını yazdım. " + text)
        }
    }

    private func finish() async -> String {
        idle?.cancel()
        voice.patience = nil
        guard let done = talk else { return "Açık bir tartışma yok." }
        talk = nil
        guard !done.isEmpty else { return "Tartışmayı kapattım. Yazılacak bir şey konuşmadık." }
        guard let answer = try? await chat.conversation?.oneShot(system: Discussion.closing, text: done.transcript),
              let results = Discussion.results(answer.text) else {
            talk = done // nothing is lost; the user can try again
            waitForMore()
            return "Kararları şu an çıkaramadım. Biraz sonra yeniden “tartışmayı bitir” de."
        }
        let written = book.addAll(results, to: done.project)
        return results.isEmpty ? "Tartışmayı kapattım. " + written : written + " Yanlışsa “kararları geri al” de."
    }
}
