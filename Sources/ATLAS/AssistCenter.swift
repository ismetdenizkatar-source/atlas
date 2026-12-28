import AppKit
import AtlasCore

/// Ideas told out loud and work on copied text. Both go to Claude only when the user asks.
@MainActor
final class AssistCenter {
    /// Speaks when no conversation is running any more.
    var announce: ((String) async -> Void)?
    private unowned let chat: ChatWindowController
    private let book: ProjectBook
    private var telling: (project: String, parts: [String])?
    private var silence: Task<Void, Never>?
    private var copies = NSPasteboard.general.changeCount
    private var copiedAt = Date.distantPast
    private var before: String?
    private var watch: Timer?

    init(chat: ChatWindowController, book: ProjectBook) {
        self.chat = chat
        self.book = book
    }

    /// Notices that something was copied, never what: "bunu özetle" means the clipboard only right after a copy.
    func start() {
        watch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.look() }
        }
    }

    private func look() {
        let count = NSPasteboard.general.changeCount
        if count != copies { copies = count; copiedAt = Date() }
    }

    func reply(to text: String) async -> String? {
        if let telling { return await go(on: telling, text) }
        if IdeaCommand.isUndo(text) { return book.undoIdea() }
        if ClipCommand.isUndo(text) { return restore() }
        if let command = IdeaCommand.parse(text, projects: book.projects.map(\.name)) {
            guard chat.conversation?.privateMode != true else { return "Gizli konuşmadayız, fikri yazmadım." }
            switch command {
            case .begin(let project):
                telling = (project, [])
                wait()
                return "Dinliyorum, anlat. Bitince “bitti” de."
            case .idea(let project, let idea): return await keep(idea, project)
            }
        }
        if let command = ClipCommand.parse(text) { return await work(command) }
        return nil
    }

    // MARK: Ideas

    private func go(on told: (project: String, parts: [String]), _ text: String) async -> String {
        silence?.cancel()
        if IdeaCommand.isCancelled(text) { telling = nil; return "Tamam, yazmadım." }
        if IdeaCommand.isFinished(text) {
            telling = nil
            return told.parts.isEmpty ? "Bir şey anlatmadın, yazmadım." : await keep(told.parts.joined(separator: " "), told.project)
        }
        telling = (told.project, told.parts + [text])
        wait()
        return "Devam et."
    }

    /// The user stopped talking without saying so: keep what was told.
    private func wait() {
        silence?.cancel()
        silence = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard !Task.isCancelled, let self, let told = self.telling else { return }
            self.telling = nil
            guard !told.parts.isEmpty else { return }
            let answer = await self.keep(told.parts.joined(separator: " "), told.project)
            self.chat.append("ATLAS", answer)
            await self.announce?("Anlattığın fikri \(told.project) projesine yazdım.")
        }
    }

    private func keep(_ idea: String, _ project: String) async -> String {
        if MemoryClassifier.isNeverStore(idea) { return "Bunu saklamıyorum: parola, kart ve kimlik numarası gibi bilgileri yazmam." }
        if let answer = try? await chat.conversation?.oneShot(system: IdeaDraft.system, text: "Proje: \(project)\nAnlatılan: \(idea)"),
           let draft = IdeaDraft.parse(answer.text) {
            return book.addIdea(draft, to: project) + " Yanlışsa “fikri geri al” de."
        }
        // Never lose the idea because the network failed.
        return "Şu an toparlayamadım, söylediğin gibi yazdım. " + book.add(.idea, idea, to: project)
    }

    // MARK: Clipboard

    private func work(_ command: ClipCommand) async -> String? {
        look()
        guard command.explicit || Date().timeIntervalSince(copiedAt) < 180 else { return nil }
        let board = NSPasteboard.general
        if board.types?.contains(where: { $0.rawValue == "org.nspasteboard.ConcealedType" }) == true {
            return "Kopyaladığın şey bir parola yöneticisinden gelmiş, ona dokunmuyorum."
        }
        guard let text = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return "Panoda metin yok. Önce metni seçip ⌘C ile kopyala."
        }
        guard text.count <= 20_000 else { return "Metin çok uzun (\(text.count) karakter). En çok 20 bin karakterle çalışabiliyorum." }
        guard !ClipCommand.looksSecret(text) else { return "Metinde anahtar ya da parola gibi görünen bir şey var, o yüzden göndermedim." }
        guard let conversation = chat.conversation else { return nil }
        do {
            let answer = try await conversation.oneShot(system: ClipCommand.system, text: ClipCommand.message(task: command.task, text: text))
            if command.answerOnly { return answer.text }
            // Something else was copied while Claude was working: keep that and only show the result.
            let changed = board.changeCount != copies
            chat.append("PANO", answer.text)
            if changed { look(); return "Bu arada başka bir şey kopyaladın, panoya dokunmadım. Sonuç sohbet penceresinde." }
            before = text
            board.clearContents()
            board.setString(answer.text, forType: .string)
            look()
            return command.done + (answer.cut ? " Metin uzundu, sonu eksik olabilir." : "")
        } catch {
            return "Yapamadım, panon olduğu gibi duruyor. " + ((error as? AtlasError) ?? .unexpected(status: -1)).turkishMessage
        }
    }

    private func restore() -> String {
        guard let before else { return "Geri koyacak eski bir metin yok." }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(before, forType: .string)
        self.before = nil
        look()
        return "Önceki metin yeniden panoda."
    }
}
