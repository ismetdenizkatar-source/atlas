import AppKit
import AtlasCore

/// Timers, alarms, notes, routines and calendar reminders: everything ATLAS does by the clock.
@MainActor
final class DayCenter {
    let alarms: AlarmBook
    let routines: RoutineStore
    private let settings: Settings
    private unowned let tools: MacToolExecutor
    private unowned let voice: VoiceController
    private unowned let chat: ChatWindowController
    private var timer: Timer?
    private var announced = Set<String>()
    private var ringing: Task<Void, Never>?
    private var lastEventCheck = Date.distantPast
    private var runningRoutine = false
    /// Reminders that waited for the end of a focus session.
    private var held: [String] = []
    private let defaults = UserDefaults.standard
    private var focus: (until: Date, minutes: Int, music: Bool)? {
        get {
            let until = defaults.double(forKey: "focus.until")
            return until > 0 ? (Date(timeIntervalSince1970: until), defaults.integer(forKey: "focus.minutes"), defaults.bool(forKey: "focus.music")) : nil
        }
        set {
            defaults.set(newValue?.until.timeIntervalSince1970 ?? 0, forKey: "focus.until")
            defaults.set(newValue?.minutes ?? 0, forKey: "focus.minutes")
            defaults.set(newValue?.music ?? false, forKey: "focus.music")
        }
    }

    init(settings: Settings, tools: MacToolExecutor, voice: VoiceController, chat: ChatWindowController) {
        self.settings = settings
        self.tools = tools
        self.voice = voice
        self.chat = chat
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ATLAS")
        alarms = AlarmBook(url: base.appendingPathComponent("alarms.json"))
        routines = RoutineStore(url: base.appendingPathComponent("routines.txt"))
    }

    func start() { check() }

    // MARK: Clock

    /// Handles what is due and sleeps until the next alarm, at most 30 seconds (for calendar reminders).
    func check() {
        for (item, late) in alarms.takeDue() { fire(item, late: late) }
        if Date().timeIntervalSince(lastEventCheck) >= 29 {
            lastEventCheck = Date()
            Task { await checkEvents() }
        }
        timer?.invalidate()
        let wait = min(30, max(0.05, alarms.next.map { $0.timeIntervalSinceNow } ?? 30))
        timer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
    }

    private func fire(_ item: AlarmItem, late: Bool) {
        let ends = item.kind == .timer && item.label == FocusCommand.label && focus != nil
        let text = ends ? endFocus(finished: true) : AlarmBook.announcement(item, late: late, clock: Self.clock.string(from: late ? item.fireAt : Date()))
        chat.append("BİLGİ", text)
        ringing?.cancel()
        // An alarm rings until it is stopped, for two minutes at most. A timer speaks once.
        let rounds = item.kind == .alarm && !late ? 8 : 1
        ringing = Task { [weak self] in
            for round in 0..<rounds {
                guard !Task.isCancelled else { return }
                NSSound(named: "Glass")?.play()
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled else { return }
                await self?.voice.announce(text + (round > 0 ? " Susturmak için “alarmı kapat” de." : ""), waitUpTo: 6)
                if round + 1 < rounds { try? await Task.sleep(nanoseconds: 12_000_000_000) }
            }
            if !Task.isCancelled { self?.ringing = nil }
        }
    }

    func stopRinging() -> Bool {
        guard let ringing else { return false }
        ringing.cancel()
        self.ringing = nil
        voice.speaker.stop()
        return true
    }

    private func checkEvents() async {
        let lead = settings.eventLeadMinutes
        guard lead > 0, tools.agendaStore.mayReadEvents else { return }
        let now = Date()
        guard let events = await tools.agendaStore.events(from: now, to: now.addingTimeInterval(TimeInterval(lead * 60 + 60))) else { return }
        for event in EventReminder.due(events, now: now, leadMinutes: lead, announced: announced) {
            announced.insert(EventReminder.key(event))
            let text = EventReminder.text(event, now: now)
            await speakUp(text)
        }
    }

    /// Something worth telling that nobody asked for: written always, spoken outside the quiet hours.
    func notify(_ text: String) { Task { await speakUp(text) } }

    private func speakUp(_ text: String) async {
        chat.append("HATIRLATMA", text)
        // A session that should have ended long ago (ATLAS was closed) must not silence anything.
        if let focus, Date() < focus.until.addingTimeInterval(60) { held.append(text); return }
        guard !(settings.quietNights && EventReminder.isQuiet(now: Date(), timeZone: .current)) else { return }
        NSSound(named: "Glass")?.play()
        await voice.announce(text, waitUpTo: 60)
    }

    /// The user chose a reminder time: ask for calendar access now, not at some random moment.
    func eventReminderChanged() {
        announced = []
        guard settings.eventLeadMinutes > 0 else { return }
        Task {
            if await tools.agendaStore.access(.event) { lastEventCheck = .distantPast; check() }
            else { chat.append("BİLGİ", AgendaStore.calendarDenied) }
        }
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.dateFormat = "HH.mm"
        return formatter
    }()

    // MARK: Focus

    private func startFocus(_ minutes: Int) async -> String {
        _ = alarms.cancel(.timer, label: FocusCommand.label)
        held = []
        let started = startTimer(seconds: minutes * 60, label: FocusCommand.label)
        guard alarms.items.contains(where: { $0.label == FocusCommand.label }) else { return started }
        focus = (Date().addingTimeInterval(TimeInterval(minutes * 60)), minutes, false)
        let calm = "Odak başladı, \(AlarmBook.duration(minutes * 60)). Hatırlatmaları sessiz tutuyorum, alarmlar çalar."
        // The user's own routine decides what happens; otherwise a playlist made for it.
        if let own = routines.named("Odak") { return calm + " " + (await run(own)) }
        let list = tools.deckPlaylists().first { l in ["odak", "focus", "çalışma", "lofi", "lo-fi", "study"].contains { WakeWord.fold(l.name).contains($0) } }
        guard let list else { return calm + " Müzik de istersen “Odak” adında bir playlist ya da rutin yap." }
        let music = tools.deckPlay(list, track: nil, shuffle: true)
        guard !music.isError else { return calm + " " + music.text }
        focus?.music = true
        return calm
    }

    private func endFocus(finished: Bool) -> String {
        guard let session = focus else { return "Odak modu açık değil." }
        focus = nil
        _ = alarms.cancel(.timer, label: FocusCommand.label)
        check()
        if session.music { Task { _ = await tools.run("muzik", input: ["islem": "duraklat"]) } }
        defer { held = [] }
        return FocusCommand.ending(minutes: finished ? session.minutes : nil, held: held)
    }

    // MARK: Commands

    func startTimer(seconds: Int, label: String?) -> String {
        defer { check() }
        return alarms.startTimer(seconds: seconds, label: label)
    }

    func setAlarm(hour: Int, minute: Int, label: String?, daily: Bool) -> String {
        defer { check() }
        return alarms.setAlarm(hour: hour, minute: minute, label: label, daily: daily)
    }

    func cancel(_ kind: AlarmItem.Kind?, label: String?) -> String {
        defer { check() }
        return alarms.cancel(kind, label: label)
    }

    /// nil: not one of these commands, so the model answers.
    func reply(to text: String) async -> String? {
        switch FocusCommand.parse(text) {
        case .start(let minutes): return await startFocus(minutes)
        case .stop: return endFocus(finished: false)
        case nil: break
        }
        guard let command = DayCommand.parse(text, routines: routines.routines.map(\.name)) else { return nil }
        switch command {
        case .timer(let seconds): return startTimer(seconds: seconds, label: nil)
        case .alarm(let hour, let minute, let daily): return setAlarm(hour: hour, minute: minute, label: nil, daily: daily)
        case .timerStatus: return alarms.status()
        case .cancelTimers: return cancel(.timer, label: nil)
        case .cancelAlarms: return cancel(.alarm, label: nil)
        case .stopRinging: return stopRinging() ? "Tamam, susturdum." : "Çalan bir alarm yok. Kurulu alarmı silmek için “alarmı iptal et” de."
        case .note(let note):
            if chat.conversation?.privateMode == true { return "Gizli konuşmadayız, not almadım." }
            return await tools.run("not_al", input: ["metin": .string(note)]).text
        case .todaysNotes:
            let notes = tools.notes.today()
            return notes.isEmpty ? "Bugün not almadın." : "Bugün \(notes.count) not aldın. " + notes.map(\.text).joined(separator: ". ") + "."
        case .allNotes:
            let notes = tools.notes.search(nil)
            return notes.isEmpty ? "Henüz not yok." : "Son notların: " + notes.map(\.text).joined(separator: ". ") + "."
        case .routine(let name):
            guard let routine = routines.named(name) else { return nil }
            return await run(routine)
        case .routineList: return routineList()
        }
    }

    // MARK: Routines

    func routineList() -> String {
        routines.routines.isEmpty ? "Henüz rutin yok. Menüden Rutinler'i açabilir ya da bana tarif edebilirsin."
            : "Rutinlerin: " + routines.routines.map(\.name).joined(separator: ", ") + "."
    }

    /// Runs every step and says exactly which ones failed.
    func run(_ routine: Routine) async -> String {
        guard !runningRoutine else { return "Bir rutin zaten çalışıyor." }
        runningRoutine = true
        defer { runningRoutine = false }
        var failed: [String] = [], words: [String] = []
        for step in routine.steps {
            if case .say(let text) = step { words.append(text); continue }
            guard let tool = step.tool else { continue }
            let result = await tools.run(tool.name, input: tool.input)
            chat.append("İŞLEM", result.text)
            if result.isError { failed.append(result.text) }
        }
        if failed.isEmpty { return words.isEmpty ? "\(routine.name) hazır." : words.joined(separator: " ") }
        return "\(routine.name) kısmen çalıştı. " + failed.joined(separator: " ")
    }

    func editRoutines() {
        var text = routines.text.isEmpty ? RoutineStore.example : routines.text
        var warning = ""
        while true {
            let alert = NSAlert()
            alert.messageText = "Rutinler"
            alert.informativeText = warning + "Her satır bir rutin: “Ad: adım; adım”. Adını söyleyince çalışır.\nAdımlar: aç <uygulama> · playlist <ad> · şarkı <ad> · ses <0-100> · zamanlayıcı <dakika> · duraklat · söyle <cümle>"
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 200))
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
            let bad = routines.replace(with: view.string)
            guard !bad.isEmpty else { return }
            // Keep the user's text so a typo can be corrected.
            text = view.string
            warning = "Anlaşılamayan satır: “\(bad[0].prefix(80))”. Düzeltilene kadar kaydedilmedi.\n\n"
        }
    }
}
