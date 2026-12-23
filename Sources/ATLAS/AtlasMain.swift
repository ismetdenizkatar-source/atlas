import AppKit
import AtlasCore

@main
enum AtlasMain {
    @MainActor
    static func main() {
        if let dir = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT"] { snapshot(dir); return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    @MainActor
    static func snapshot(_ dir: String) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let settings = Settings(defaults: UserDefaults(suiteName: "snap")!, secrets: KeychainSecretStore())
        let chat = ChatWindowController()
        let voice = VoiceController(settings: settings, chat: chat, conversation: { nil })
        let tools = MacToolExecutor()
        let w = SettingsWindowController(settings: settings)
        w.voice = voice
        w.preferences = tools.memory
        w.healthText = { HealthReport.text(settings: settings, voice: voice, conversation: nil, tools: tools, updateStatus: "güncel") + "\n\n" + Diagnostics.report(version: AtlasInfo.version, voiceMode: .balanced, memoryCount: 1, dictionaryCount: 2, listening: "", latency: LatencyStats()) }
        w.refresh()
        w.window?.orderFrontRegardless()
        func shot(_ window: NSWindow, _ name: String) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            let v = window.contentView!.superview ?? window.contentView!
            v.layoutSubtreeIfNeeded()
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        }
        for c in SettingsCategory.allCases { w.select(c); shot(w.window!, String(format: "%02d", c.rawValue)) }
        let orb = FloatingOrb(source: chat.orb)
        orb.setVisible(true)
        chat.window?.orderFrontRegardless()
        for (i, st) in ["Dinliyorum · “Atlas” de", "İşlem yapıyorum…", "Mikrofon bağlantısı yenileniyor…"].enumerated() {
            chat.setStatus(st)
            if let p = NSApp.windows.first(where: { $0 is NSPanel }) { shot(p, "orb\(i)") }
        }
        shot(chat.window!, "chat")
        let lp = AirDeckListPanel()
        var dl = DeckList(title: "Playlist'lerin", rows: ["🕘 Son çaldıkların", "👑", "Gece Sürüşü", "gym 💪", "Rock Classics", "Rock Türkçe", "Çalışma 📚", "Yaz 2026", "Uzun yol için çok ama çok uzun adı olan bir çalma listesi örneği", "Pop"])
        dl.move(2); lp.show(dl); shot(lp.window!, "list0")
        dl.move(4); lp.show(dl); shot(lp.window!, "list1")
        let own = (0..<160).map { _ in Float.random(in: -0.1...0.1) }
        let ec = EchoCanceller(); let t = Date()
        for _ in 0..<1000 { _ = ec.process(own, reference: own) }
        try? "10 sn ses icin ms: \(Int(Date().timeIntervalSince(t) * 1000))".write(toFile: dir + "/aec.txt", atomically: true, encoding: .utf8)
        exit(0)
    }
}
