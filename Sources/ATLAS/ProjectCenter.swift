import AppKit
import AtlasCore

/// Project records and the GitHub builds that belong to them.
@MainActor
final class ProjectCenter {
    static let keyStore = KeychainSecretStore(account: "github-read-key")
    let book: ProjectBook
    /// Says something on its own; the app decides whether it is spoken.
    var onNews: ((String) -> Void)?
    private let settings: Settings
    private let hub: GitHub
    private var repos: [String] = []
    private var reposRead = Date.distantPast
    private var timer: Timer?
    private let defaults = UserDefaults.standard

    init(settings: Settings) {
        self.settings = settings
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ATLAS")
        book = ProjectBook(url: base.appendingPathComponent("projects.json"))
        hub = GitHub(transport: URLSessionTransport(), key: { ProjectCenter.keyStore.read() })
    }

    func start() {
        Task { await watch() }
        // Without a key GitHub allows 60 requests an hour; this stays far below it.
        timer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.watch() }
        }
    }

    // MARK: Commands

    func reply(to text: String, privateMode: Bool) async -> String? {
        guard let command = ProjectCommand.parse(text, projects: book.projects.map(\.name)) else { return nil }
        switch command {
        case .overview: return book.overview()
        case .status(let name): return await status(name)
        case .list(let name, let kind): return book.list(kind, in: name)
        case .build(let name): return await build(name)
        case .changes(let name): return await changes(name)
        case .create, .add, .finish:
            if privateMode { return "Gizli konuşmadayız, proje kayıtlarını değiştirmedim." }
        }
        switch command {
        case .create(let name): return book.create(name) ? "\(name) projesini ekledim." : "Bu projeyi ekleyemedim; aynı adda biri olabilir."
        case .add(let name, let kind, let entry): return book.add(kind, entry, to: name)
        case .finish(let name, let entry): return book.finish(entry, in: name)
        default: return nil
        }
    }

    func status(_ name: String) async -> String {
        guard var text = book.summary(name) else { return "\(name) adında bir proje yok. " + book.overview() }
        if let repo = await repo(for: name), let last = try? await hub.commits(repo).first {
            text += " Son kod değişikliği \(GitHub.ago(last.date, now: Date())): \(last.title)."
        }
        return text
    }

    func build(_ name: String?) async -> String {
        let name = name ?? "ATLAS"
        guard let repo = await repo(for: name) else { return noRepo(name) }
        do { return GitHub.sentence(try await hub.runs(repo), project: name, now: Date()) }
        catch { return (error as? GitHub.Failure ?? .offline).text }
    }

    func changes(_ name: String) async -> String {
        guard let repo = await repo(for: name) else { return noRepo(name) }
        do { return GitHub.sentence(try await hub.commits(repo), project: name, now: Date()) }
        catch { return (error as? GitHub.Failure ?? .offline).text }
    }

    private func noRepo(_ name: String) -> String {
        Self.keyStore.read() == nil
            ? "\(name) için GitHub deposu bilmiyorum. Depo özelse Ayarlar → Hafıza bölümüne salt okunur bir GitHub anahtarı ekle; adından kendim bulurum."
            : "\(name) adında bir GitHub deposu bulamadım. Projeler penceresinde “depo: sahip/ad” yazabilirsin."
    }

    private func repo(for name: String) async -> String? {
        guard let project = book.project(name) else { return nil }
        if let repo = project.repo { return repo }
        guard Self.keyStore.read() != nil else { return nil }
        if Date().timeIntervalSince(reposRead) > 3600 {
            reposRead = Date()
            repos = (try? await hub.repositories()) ?? repos
        }
        guard let found = GitHub.match(name, in: repos) else { return nil }
        book.setRepo(found, for: name)
        return found
    }

    // MARK: Watching builds

    private func watch() async {
        guard settings.watchBuilds else { return }
        for project in book.projects.prefix(8) {
            guard let repo = await repo(for: project.name), let runs = try? await hub.runs(repo) else { continue }
            let key = "lastBuild." + repo
            let news = GitHub.news(runs, lastSeen: defaults.object(forKey: key) as? Int)
            if let last = news.lastSeen { defaults.set(last, forKey: key) }
            if let failure = news.failure { onNews?("\(project.name) derlemesi başarısız oldu: \(failure.title).") }
        }
    }

    /// Checks a pasted key before it is stored. nil: stored.
    func saveKey(_ typed: String) async -> String? {
        let key = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let probe = GitHub(transport: URLSessionTransport(), key: { key })
        do {
            repos = try await probe.repositories()
            reposRead = Date()
        } catch { return (error as? GitHub.Failure ?? .offline).text }
        do { try Self.keyStore.write(key) } catch { return "Anahtar, Anahtar Zinciri'ne kaydedilemedi." }
        return nil
    }

    func removeKey() {
        try? Self.keyStore.delete()
        repos = []
        reposRead = .distantPast
    }

    // MARK: Window

    func edit() {
        var text = book.text, warning = ""
        while true {
            let alert = NSAlert()
            alert.messageText = "Projeler"
            alert.informativeText = warning + "[Proje adı] satırının altına kayıtlarını yaz. Satır başları: yapılacak: · bitti: · karar: · not: · fikir: · depo:"
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
            view.isRichText = false
            view.font = .systemFont(ofSize: 13)
            view.isAutomaticTextReplacementEnabled = false
            view.string = text
            let scroll = NSScrollView(frame: view.frame)
            scroll.hasVerticalScroller = true
            scroll.documentView = view
            alert.accessoryView = scroll
            alert.addButton(withTitle: "Vazgeç")
            alert.addButton(withTitle: "Kaydet")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            guard let bad = book.replace(with: view.string) else { return }
            text = view.string
            warning = "Anlaşılamayan satır: “\(bad.prefix(80))”. Hiçbir şey kaydedilmedi.\n\n"
        }
    }
}
