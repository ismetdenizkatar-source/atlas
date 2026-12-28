import AppKit
import AtlasCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let settings = Settings(defaults: .standard, secrets: KeychainSecretStore())
    private lazy var chat = ChatWindowController()
    private lazy var settingsWindow = SettingsWindowController(settings: settings)
    private lazy var voice = VoiceController(settings: settings, chat: chat, conversation: { [weak self] in self?.chat.conversation })
    private var hotKey: HotKey?
    private let tools = MacToolExecutor()
    private let updater = Updater()
    private var listeningItem: NSMenuItem?
    private var guestItem: NSMenuItem?
    private lazy var projects = ProjectCenter(settings: settings)
    private lazy var assist = AssistCenter(chat: chat, book: projects.book)
    private lazy var studio = StudioCenter(chat: chat, tools: tools, voice: voice, book: projects.book, settings: settings)
    private lazy var day = DayCenter(settings: settings, tools: tools, voice: voice, chat: chat)
    private lazy var airDeck = AirDeckController(settings: settings)
    private var airDeckItem: NSMenuItem?
    private var presentItem: NSMenuItem?
    private lazy var floating = FloatingOrb(source: chat.orb)

    private let conversationLog = ConversationLog(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ATLAS/conversations.json"))

    private let memoryStore = MemoryStore(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ATLAS/memory.json"))

    private let dictionary = PersonalDictionary(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ATLAS/dictionary.json"))

    func applicationDidFinishLaunching(_ notification: Notification) {
        tools.memoryStore = memoryStore
        tools.currentConversation = { [weak self] in self?.chat.conversation }
        if !tools.memory.memoryMigrated {
            memoryStore.migrateLegacy(notes: tools.memory.notes)
            tools.memory.memoryMigrated = true
        }
        buildMainMenu()
        buildStatusItem()

        settingsWindow.onChange = { [weak self] in self?.rebuildConversation() }
        settingsWindow.onConnected = { [weak self] in self?.openChat() }
        chat.onNeedSettings = { [weak self] in self?.openSettings() }
        chat.onTalk = { [weak self] in self?.voice.toggleTalk() }
        floating.onClick = { [weak self] in self?.voice.toggleTalk() }
        floating.onDoubleClick = { [weak self] in self?.openChat() }
        floating.setVisible(settings.floatingOrb)
        tools.knownArtists = { [weak self] in
            self?.dictionary.entries.filter { $0.kind.map { $0.lowercased().hasPrefix("sanat") } ?? false }.map(\.meant) ?? []
        }
        tools.onRunning = { [weak self] in self?.chat.orb.update("İşlem yapıyorum…") }
        airDeck.isSpeaking = { [weak self] in self?.voice.isSpeaking ?? false }
        airDeck.silence = { [weak self] in self?.voice.silence() }
        airDeck.perform = { [weak self] action in await self?.airDeckAction(action) }
        airDeck.performTaught = { [weak self] in self?.taughtGesture() }
        settingsWindow.airDeck = airDeck
        settingsWindow.routineNames = { [weak self] in self?.day.routines.routines.map(\.name) ?? [] }
        airDeck.firstPage = { [weak self] in self?.firstDeckPage() }
        airDeck.choose = { [weak self] page, row in await self?.chooseDeckRow(page, row) }
        airDeck.onStatus = { [weak self] text in self?.settingsWindow.showAirDeck(text) }
        settingsWindow.projects = projects
        settingsWindow.onEventReminder = { [weak self] in self?.day.eventReminderChanged() }
        settingsWindow.preferences = tools.memory
        settingsWindow.voice = voice
        settingsWindow.onOpenMemory = { [weak self] in self?.openMemory() }
        settingsWindow.onOpenDictionary = { [weak self] in self?.openDictionary() }
        settingsWindow.onCheckUpdates = { [weak self] in self?.checkUpdates() }
        settingsWindow.updateStatus = { [weak self] in self?.updater.status ?? "" }
        settingsWindow.healthText = { [weak self] in self?.healthReport() ?? "" }
        settingsWindow.onAppearanceChanged = { [weak self] in
            guard let self else { return }
            self.floating.setVisible(self.settings.floatingOrb)
            self.guestItem?.state = self.settings.guestMode ? .on : .off
            self.airDeckItem?.state = self.settings.airDeck ? .on : .off
            self.airDeck.refresh()
        }
        voice.speaker.isPrivate = { [weak self] in self?.chat.conversation?.privateMode ?? false }
        settingsWindow.speaker = voice.speaker
        settingsWindow.onTestVoice = { [weak self] in self?.voice.testVoice() }
        settingsWindow.onVoiceInstalled = { [weak self] in
            self?.voice.speaker.shutdown()
            self?.voice.speaker.resetNotice()
        }
        settingsWindow.onListenChanged = { [weak self] in
            guard let self else { return }
            self.voice.stopAll()
            self.voice.whisper.shutdown()
            if self.settings.listenOnLaunch { self.voice.autoStart() }
        }
        voice.lowerMusic = { [weak self] lower in self?.tools.duckMusic(lower) }
        tools.onPlayback = { [weak self] playing in self?.voice.musicPlaying = playing }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(musicChanged(_:)),
            name: Notification.Name("com.apple.Music.playerInfo"), object: nil)
        voice.onStateChange = { [weak self] in
            self?.listeningItem?.state = (self?.voice.listeningMode ?? false) ? .on : .off
        }
        tools.day = day
        tools.startRadio()
        tools.radio.onNews = { [weak self] text in self?.chat.append("BİLGİ", text) }
        tools.projects = projects
        day.start()
        projects.onNews = { [weak self] text in self?.day.notify(text) }
        projects.start()
        assist.announce = { [weak self] text in await self?.voice.announce(text, waitUpTo: 60) }
        assist.start()
        hotKey = HotKey { [weak self] in
            self?.openChat()
            self?.voice.toggleTalk()
        }

        updater.onInfo = { [weak self] message in self?.chat.append("BİLGİ", message) }
        updater.start()

        rebuildConversation()
        if settings.hasKey { openChat() } else { openSettings() }
        if settings.listenOnLaunch { voice.autoStart() }
        airDeck.refresh()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
            name: NSWorkspace.didWakeNotification, object: nil)
        scheduleBriefingCheck(after: 8)
        settingsWindow.mcp = tools.mcp
        Task { await tools.mcp.reload() }
    }

    @objc private func didWake() {
        day.check()
        scheduleBriefingCheck(after: 10)
    }

    /// The automatic morning briefing: once a day between 05:00 and 12:00, if switched on in Ayarlar.
    private func scheduleBriefingCheck(after seconds: Double) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, self.settings.morningBriefing, self.settings.hasKey,
                  Agenda.briefingDue(now: Date(), lastDay: self.settings.lastBriefingDay, timeZone: .current) else { return }
            self.settings.lastBriefingDay = Agenda.dayKey(Date(), timeZone: .current)
            self.voice.briefing()
        }
    }

    @objc func morningBriefing() {
        openChat()
        voice.briefing()
    }

    @objc private func musicChanged(_ notification: Notification) {
        guard let state = notification.userInfo?["Player State"] as? String,
              ["Playing","Paused","Stopped"].contains(state) else { return }
        tools.musicStateChanged(state == "Playing")
    }

    private func rebuildConversation() {
        let hadConversation = chat.conversation != nil
        if let key = settings.apiKey, !key.isEmpty {
            chat.conversation = Conversation(
                client: ClaudeClient(apiKey: key, transport: URLSessionTransport()),
                userName: settings.userName,
                tools: tools,
                onToolUse: { [weak self] _, result in self?.chat.append("İŞLEM", result) })
            chat.conversation?.extraTools = { [weak tools] in tools?.mcp.definitions ?? [] }
            chat.conversation?.log = conversationLog
            chat.conversation?.localReply = { [weak self] text in
                guard let self else { return nil }
                if let answer = self.slideReply(text) { return answer }
                if let answer = await self.studio.reply(to: text) { return answer }
                if let answer = await self.radioReply(text) { return answer }
                if let answer = await self.assist.reply(to: text) { return answer }
                if let answer = await self.day.reply(to: text) { return answer }
                return await self.projects.reply(to: text, privateMode: self.chat.conversation?.privateMode ?? false)
            }
            chat.conversation?.extraContext = { [weak self] text in self?.studio.context ?? self?.projects.book.context(for: text) }
            chat.conversation?.onExchange = { [weak self] user, reply in self?.studio.heard(user, reply) }
            chat.conversation?.memory = memoryStore
            chat.conversation?.dictionary = dictionary
            chat.conversation?.systemStatus = { [weak self] in
                guard let self else { return "" }
                return Diagnostics.statusLine(version: AtlasInfo.version, voiceMode: self.settings.voiceMode,
                                              memoryCount: self.memoryStore.records.count, listening: self.voice.healthInfo.listening)
            }
            chat.conversation?.voiceModeProvider = { [weak self] in self?.settings.voiceMode ?? .balanced }
            chat.conversation?.memoryEnabled = tools.memory.memoryEnabled
            chat.conversation?.approveMemory = { [weak tools] text in tools?.approve("Hafıza", text) ?? false }
        } else {
            chat.conversation = nil
        }
        if hadConversation {
            chat.newConversation()
            chat.append("BİLGİ", "Ayarlar güncellendi, yeni bir sohbet başladı.")
        }
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "ATLAS"

        let menu = NSMenu()
        menu.addItem(item("ATLAS'ı Aç", #selector(openChat), ""))
        menu.addItem(item("Yeni Sohbet", #selector(newChat), ""))
        menu.addItem(.separator())
        menu.addItem(item("Konuş (⌥Space)", #selector(talk), ""))
        menu.addItem(item("İşlemi durdur", #selector(stopTask), "."))
        let listening = item("Dinleme Modu (\"Atlas\")", #selector(toggleListening), "")
        listeningItem = listening
        menu.addItem(listening)
        let guest = item("Misafir Modu", #selector(toggleGuest), "")
        guest.state = settings.guestMode ? .on : .off
        guest.toolTip = "Açıkken ATLAS herkesin sesini dinler. Yalnızca ses profili kullanıyorsan fark eder."
        guestItem = guest
        menu.addItem(guest)
        let deck = item("AirDeck (kamerayla el kontrolü)", #selector(toggleAirDeck), "")
        deck.state = settings.airDeck ? .on : .off
        airDeckItem = deck
        let present = item("Sunum Modu", #selector(togglePresenting), "")
        presentItem = present
        menu.addItem(present)
        menu.addItem(deck)
        menu.addItem(item("Alarmı Sustur", #selector(stopRinging), ""))
        menu.addItem(item("Projeler…", #selector(openProjects), ""))
        menu.addItem(item("Rutinler…", #selector(openRoutines), ""))
        menu.addItem(item("Sabah Özeti", #selector(morningBriefing), ""))
        menu.addItem(.separator())
        menu.addItem(item("Hafıza…", #selector(openMemory), ""))
        menu.addItem(item("Sözlük ve Öğrenme…", #selector(openDictionary), ""))
        menu.addItem(item("Sağlık ve Performans…", #selector(openHealth), ""))
        menu.addItem(item("Ayarlar…", #selector(openSettings), ","))
        menu.addItem(item("Güncellemeleri Denetle…", #selector(checkUpdates), ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "ATLAS'tan Çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    /// Accessory apps still need an Edit menu, or ⌘C / ⌘V / ⌘A do nothing in text fields.
    private func buildMainMenu() {
        let main = NSMenu()

        let appMenu = NSMenu(title: "ATLAS")
        appMenu.addItem(item("Ayarlar…", #selector(openSettings), ","))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "ATLAS'tan Çık", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        let chatMenu = NSMenu(title: "Sohbet")
        chatMenu.addItem(item("Yeni Sohbet", #selector(newChat), "n"))

        let edit = NSMenu(title: "Düzen")
        edit.addItem(NSMenuItem(title: "Geri Al", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Yinele", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "Kes", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "Kopyala", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Yapıştır", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Tümünü Seç", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))

        for submenu in [appMenu, chatMenu, edit] {
            let holder = NSMenuItem()
            holder.submenu = submenu
            main.addItem(holder)
        }
        NSApp.mainMenu = main
    }

    private func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
        menuItem.target = self
        return menuItem
    }

    @objc func openChat() {
        NSApp.activate(ignoringOtherApps: true)
        chat.showWindow(nil)
        chat.window?.makeKeyAndOrderFront(nil)
        chat.focusInput()
    }

    @objc func newChat() {
        chat.newConversation()
        openChat()
    }

    @objc func checkUpdates() {
        openChat()
        Task { await updater.check(userInitiated: true) }
    }

    @objc func stopTask() { voice.stopAll() }

    @objc func talk() {
        openChat()
        voice.toggleTalk()
    }

    @objc func toggleListening() {
        voice.toggleListeningMode()
    }

    func applicationWillTerminate(_ notification: Notification) {
        voice.shutdown()
        airDeck.stop()
        tools.radio.stop()
        tools.mcp.stopAll()
    }

    @objc func openMemory() { tools.editMemory() }
    @objc func openHealth() {
        openSettings()
        settingsWindow.select(.performance)
    }

    @objc func stopRinging() { chat.append("BİLGİ", day.stopRinging() ? "Alarmı susturdum." : "Çalan bir alarm yok.") }
    @objc func openProjects() { projects.edit() }
    @objc func openRoutines() { day.editRoutines() }

    @objc func toggleAirDeck() {
        settings.airDeck.toggle()
        airDeckItem?.state = settings.airDeck ? .on : .off
        airDeck.refresh()
        settingsWindow.refresh()
    }

    /// Songs ATLAS just asked about come first; otherwise the playlists.
    private func firstDeckPage() -> DeckPage? {
        guard chat.conversation?.isWaiting != true else { return nil }
        let options = chat.conversation?.openSongOptions ?? []
        if !options.isEmpty {
            return DeckPage(kind: .options(options), list: DeckList(title: "Hangisini çalayım?", rows: options.map { $0.artist + " – " + $0.title }))
        }
        let lists = tools.deckPlaylists()
        let recent = !tools.memory.favorites.isEmpty
        if lists.isEmpty { chat.append("BİLGİ", "AirDeck: Müzik uygulamasından playlist okuyamadım. Ayarlar → İzinler'den Otomasyon iznine bak.") }
        return DeckPage(kind: .playlists(lists, recent: recent), list: DeckList(title: "Playlist'lerin", rows: ["📻 Radyolar"] + (recent ? ["🕘 Son çaldıkların"] : []) + lists.map(\.name)))
    }

    private func chooseDeckRow(_ page: DeckPage, _ row: Int) async -> DeckPage? {
        guard chat.conversation?.isWaiting != true else { return nil }
        let name = page.list.rows[row]
        var result: ToolOutcome
        switch page.kind {
        case .playlists(let lists, let recent):
            if row == 0 {
                let own = tools.radio.shelf.favorites.map { "★ " + $0.name }
                return DeckPage(kind: .radios, list: DeckList(title: "Radyolar", rows: ["📰 Haber radyoları", "🔥 Çok dinlenenler"] + own + (tools.radio.isPlaying ? ["⏹ Radyoyu kapat"] : [])))
            }
            if recent, row == 1 { return DeckPage(kind: .recent, list: DeckList(title: "Son çaldıkların", rows: tools.memory.favorites)) }
            let picked = lists[row - (recent ? 2 : 1)]
            return DeckPage(kind: .tracks(picked), list: DeckList(title: name, rows: ["▶︎ Baştan çal", "🔀 Karışık çal"] + tools.deckTracks(picked)))
        case .tracks(let playlist):
            result = tools.deckPlay(playlist, track: row < 2 ? nil : row - 1, shuffle: row == 1)
        case .radios:
            let own = tools.radio.shelf.favorites
            if row < 2 {
                let found = row == 0 ? await tools.radio.news() : await tools.radio.popular()
                guard let found, !found.isEmpty else {
                    chat.append("BİLGİ", "AirDeck: " + (found == nil ? "Radyo rehberine ulaşamadım." : "Rehberde radyo bulamadım."))
                    return nil
                }
                return DeckPage(kind: .stations(found), list: DeckList(title: name, rows: found.map(\.name)))
            }
            result = row - 2 < own.count ? await tools.radio.play(row - 2, of: own) : await tools.radio.run(.stop)
        case .stations(let found):
            result = await tools.radio.play(row, of: found)
        case .recent:
            tools.beginTurn()
            result = await tools.run("muzik", input: ["islem": "cal", "sorgu": .string(name.replacingOccurrences(of: " — ", with: " "))])
            tools.endTurn()
        case .options(let songs):
            chat.conversation?.clearSongOptions()
            tools.beginTurn()
            result = await tools.run("muzik", input: ["islem": "cal", "sorgu": .string(songs[row].query)])
            tools.endTurn()
        }
        voice.refreshStatus()
        chat.append("BİLGİ", "AirDeck: " + result.text)
        return nil
    }

    private func taughtGesture() {
        let target = settings.handTarget
        if target.hasPrefix("rutin:"), let routine = day.routines.named(String(target.dropFirst(6))) {
            guard chat.conversation?.isWaiting != true else { return }
            Task {
                tools.beginTurn()
                defer { tools.endTurn() }
                chat.append("BİLGİ", await day.run(routine))
            }
        } else if let action = AirDeckAction(rawValue: target) { airDeck.run(action) }
    }

    private func radioReply(_ text: String) async -> String? {
        guard let answer = await tools.radio.reply(to: text) else { return nil }
        voice.refreshStatus()
        return answer
    }

    private func slideReply(_ text: String) -> String? {
        guard let command = SlideCommand.parse(text) else { return nil }
        switch command {
        case .next: return tools.slide(next: true).text
        case .previous: return tools.slide(next: false).text
        case .modeOn: return setPresenting(true)
        case .modeOff: return setPresenting(false)
        }
    }

    private func setPresenting(_ on: Bool) -> String {
        airDeck.setPresenting(on)
        presentItem?.state = on ? .on : .off
        guard on else { return "Sunum modu kapandı." }
        return settings.airDeck
            ? "Sunum modu açık. Açık elini sağa savurunca sonraki, sola savurunca önceki slayta geçerim."
            : "Sunum modu hazır ama kamera kapalı. Elle kontrol için AirDeck'i aç; “sonraki slayt” demek kamerasız da çalışır."
    }

    @objc func togglePresenting() { chat.append("BİLGİ", setPresenting(!airDeck.presenting)) }

    private func airDeckAction(_ action: AirDeckAction) async {
        if action == .talk { voice.toggleTalk(); return }
        // The tools belong to the running request; a gesture must not mix into it.
        guard chat.conversation?.isWaiting != true else { return }
        tools.beginTurn()
        defer { tools.endTurn() }
        let result: ToolOutcome
        switch action {
        case .playPause: result = await tools.togglePlayback()
        case .next: result = tools.videoActive ? await tools.run("brave", input: ["islem": "sonraki_video"]) : await tools.run("muzik", input: ["islem": "sonraki"])
        case .previous: result = tools.videoActive ? await tools.run("brave", input: ["islem": "bastan"]) : await tools.run("muzik", input: ["islem": "onceki"])
        case .louder: result = await tools.run("ses_duzeyi", input: ["degisim": 6])
        case .quieter: result = await tools.run("ses_duzeyi", input: ["degisim": -6])
        case .nextSlide, .previousSlide:
            // During a talk nothing is spoken or shown for a slide that turned.
            result = tools.slide(next: action == .nextSlide)
        case .silence, .talk, .list, .nothing: return
        }
        voice.refreshStatus()
        if result.isError { chat.append("BİLGİ", "AirDeck: " + result.text) }
    }

    @objc func toggleGuest() {
        settings.guestMode.toggle()
        guestItem?.state = settings.guestMode ? .on : .off
        settingsWindow.refresh()
        chat.append("BİLGİ", settings.guestMode ? "Misafir modu açık. Herkesin sesini dinliyorum." : "Misafir modu kapalı.")
    }

    private func healthReport() -> String {
        let info = voice.healthInfo
        return HealthReport.text(settings: settings, voice: voice, conversation: chat.conversation, tools: tools, updateStatus: updater.status)
            + "\n\n" + Diagnostics.report(version: AtlasInfo.version + " (" + updater.currentBuild + ")", voiceMode: settings.voiceMode,
                                          memoryCount: memoryStore.records.count, dictionaryCount: dictionary.entries.count,
                                          listening: info.listening, latency: info.latency)
    }
    @objc func openDictionary() { DictionaryCenter(dictionary: dictionary).run() }

    @objc func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow.refresh()
        settingsWindow.showWindow(nil)
        settingsWindow.window?.makeKeyAndOrderFront(nil)
    }
}
