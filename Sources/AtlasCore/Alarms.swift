import Foundation

public struct AlarmItem: Codable, Equatable {
    public enum Kind: String, Codable { case timer, alarm }
    public let id: String
    public let kind: Kind
    public let label: String?
    public var fireAt: Date
    public let daily: Bool
}

/// Timers and alarms. Kept in a small file, so they survive a restart or a crash of ATLAS.
public final class AlarmBook {
    public static let limit = 20
    private let url: URL?
    private let now: () -> Date
    private let timeZone: () -> TimeZone
    public private(set) var items: [AlarmItem] = []

    public init(url: URL?, now: @escaping () -> Date = Date.init, timeZone: @escaping () -> TimeZone = { .current }) {
        self.url = url
        self.now = now
        self.timeZone = timeZone
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let url, let data = try? Data(contentsOf: url), let saved = try? decoder.decode([AlarmItem].self, from: data) { items = saved }
    }

    private func save() {
        items.sort { $0.fireAt < $1.fireAt }
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(items) { try? data.write(to: url, options: .atomic) }
    }

    private func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.timeZone = timeZone()
        formatter.dateFormat = "HH.mm"
        return formatter.string(from: date)
    }

    private func add(_ kind: AlarmItem.Kind, _ label: String?, _ date: Date, daily: Bool) -> Bool {
        guard items.count < Self.limit else { return false }
        let clean = label.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }
        items.append(AlarmItem(id: UUID().uuidString, kind: kind, label: clean?.isEmpty == false ? clean : nil, fireAt: date, daily: daily))
        save()
        return true
    }

    public static func duration(_ seconds: Int) -> String {
        let hours = seconds / 3600, minutes = seconds % 3600 / 60, rest = seconds % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) saat") }
        if minutes > 0 { parts.append("\(minutes) dakika") }
        if rest > 0 || parts.isEmpty { parts.append("\(rest) saniye") }
        return parts.joined(separator: " ")
    }

    public func startTimer(seconds: Int, label: String?) -> String {
        guard (1...86_400).contains(seconds) else { return "Süre 1 saniye ile 24 saat arasında olmalı." }
        guard add(.timer, label, now().addingTimeInterval(TimeInterval(seconds)), daily: false) else { return "En fazla \(Self.limit) zamanlayıcı ve alarm olabilir." }
        return Self.duration(seconds) + " sonra haber vereceğim" + (label.map { " (\($0))" } ?? "") + "."
    }

    /// The next time the clock shows `hour`:`minute`.
    public func setAlarm(hour: Int, minute: Int, label: String?, daily: Bool) -> String {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return "Bu saati anlayamadım." }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone()
        guard let date = calendar.nextDate(after: now(), matching: DateComponents(hour: hour, minute: minute, second: 0), matchingPolicy: .nextTime) else {
            return "Bu saati anlayamadım."
        }
        guard add(.alarm, label, date, daily: daily) else { return "En fazla \(Self.limit) zamanlayıcı ve alarm olabilir." }
        let day = daily ? "Her gün" : (calendar.isDate(date, inSameDayAs: now()) ? "Bugün" : "Yarın")
        return "\(day) \(clock(date)) için alarm kuruldu. Mac uykudaysa çalmaz, uyanınca haber veririm."
    }

    public func status() -> String {
        guard !items.isEmpty else { return "Kurulu zamanlayıcı ya da alarm yok." }
        return items.prefix(5).map { item in
            let name = item.label.map { $0 + ": " } ?? ""
            if item.kind == .alarm { return name + (item.daily ? "her gün " : "") + clock(item.fireAt) + " alarmı." }
            return name + Self.duration(roundedRemaining(item)) + " kaldı."
        }.joined(separator: " ")
    }

    private func roundedRemaining(_ item: AlarmItem) -> Int {
        let left = max(0, Int(item.fireAt.timeIntervalSince(now()).rounded(.up)))
        return left > 90 ? Int((Double(left) / 60).rounded(.up)) * 60 : left
    }

    /// Without a name: the only one, or all of the given kind when several run.
    public func cancel(_ kind: AlarmItem.Kind?, label: String?) -> String {
        let wanted = label.map(WakeWord.fold)
        let hit = items.filter { item in
            (kind == nil || item.kind == kind) && (wanted.map { WakeWord.fold(item.label ?? "").contains($0) } ?? true)
        }
        guard !hit.isEmpty else { return kind == .alarm ? "Kurulu alarm yok." : "Çalışan zamanlayıcı yok." }
        items.removeAll { item in hit.contains { $0.id == item.id } }
        save()
        return hit.count == 1 ? (hit[0].kind == .alarm ? "Alarmı iptal ettim." : "Zamanlayıcıyı iptal ettim.") : "\(hit.count) kaydı iptal ettim."
    }

    public var next: Date? { items.map(\.fireAt).min() }

    /// Everything that is due. Daily alarms move on to the next day. `late` is true when the Mac slept through it.
    public func takeDue() -> [(item: AlarmItem, late: Bool)] {
        let current = now()
        let due = items.filter { $0.fireAt <= current }
        guard !due.isEmpty else { return [] }
        items.removeAll { $0.fireAt <= current }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone()
        for var item in due where item.daily {
            while item.fireAt <= current { item.fireAt = calendar.date(byAdding: .day, value: 1, to: item.fireAt) ?? current.addingTimeInterval(86_400) }
            items.append(item)
        }
        save()
        return due.map { ($0, current.timeIntervalSince($0.fireAt) > 60) }
    }

    public static func announcement(_ item: AlarmItem, late: Bool, clock: String) -> String {
        let name = item.label.map { ": \($0)" } ?? ""
        if late { return "Mac uykudayken \(clock) \(item.kind == .alarm ? "alarmı" : "zamanlayıcısı") doldu\(name)." }
        return item.kind == .alarm ? "Alarm\(name). Saat \(clock)." : "Süre doldu\(name)."
    }
}

/// Everyday commands answered on the Mac, without the model.
public enum DayCommand: Equatable {
    case timer(seconds: Int), alarm(hour: Int, minute: Int, daily: Bool), timerStatus, cancelTimers, cancelAlarms, stopRinging
    case note(String), todaysNotes, allNotes, routine(String), routineList

    public static func parse(_ input: String, routines: [String] = []) -> DayCommand? {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .command(let rest) = WakeWord.parse(raw) { raw = rest }
        func match(_ pattern: String, _ text: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$", options: [.caseInsensitive]),
                  let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
        // The note keeps the user's own spelling.
        if let g = match(#"(?:lütfen )?(?:(?:hızlı )?not (?:al|ekle|et|düş)|şunu not (?:al|et))\s*[:,.…]*\s+(.+)"#, raw) {
            let text = g[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return .note(text) }
        }
        let q = SpeechText.collapse(raw.lowercased(with: Locale(identifier: "tr_TR"))
            .replacingOccurrences(of: #"[!?…]|[.,](?=\s|$)"#, with: " ", options: .regularExpression))
        if ["bugün ne not aldım", "bugünkü notlarım", "bugünkü notlarımı oku", "bugün hangi notları aldım", "bugün aldığım notlar"].contains(q) { return .todaysNotes }
        if ["notlarım", "notlarımı oku", "notlarımı göster", "son notlarım"].contains(q) { return .allNotes }
        if ["rutinlerim", "rutinlerim neler", "hangi rutinler var", "hangi rutinlerim var"].contains(q) { return .routineList }
        if ["alarmı kapat", "alarmı sustur", "alarmı durdur", "uyandım"].contains(q) { return .stopRinging }
        if match(#"(?:zamanlayıcıyı|zamanlayıcıları|süreyi|sayacı) (?:iptal et|durdur|kapat|sil)"#, q) != nil { return .cancelTimers }
        if match(#"alarm(?:ı|ları|ımı|larımı) (?:iptal et|sil)"#, q) != nil { return .cancelAlarms }
        if ["ne kadar kaldı", "kaç dakika kaldı", "zamanlayıcıda ne kadar kaldı", "sürenin bitmesine ne kadar var", "alarmlarım", "alarmlarım neler", "zamanlayıcılarım"].contains(q) { return .timerStatus }

        // "on dakika sonra haber ver", "10 dakikalık zamanlayıcı kur", "yarım saat say"
        if let g = match(#"(?:bana )?(.+?) (saniye|dakika|saat)(?:lık|lik)?(?: (?:sonra|sonraya))?(?: bana)? (?:haber ver|uyar|beni uyar|hatırlat|zamanlayıcı kur|zamanlayıcı başlat|süre tut|say|geri say|alarm kur)"#, q),
           let value = VideoAction.number(g[0]), value > 0 {
            let seconds = Int((value * (g[1] == "saat" ? 3600 : g[1] == "dakika" ? 60 : 1)).rounded())
            return (1...86_400).contains(seconds) ? .timer(seconds: seconds) : nil
        }
        // "sabah 7.30'a alarm kur", "her gün saat 8'de uyandır"
        if let g = match(#"(her gün |her sabah )?(?:yarın |bugün )?(sabah |akşam |gece |öğlen |öğleden sonra )?(?:saat )?(\d{1,2})(?:[.: ](\d{2}))?['’]?(?:y?[ae]|d[ae]|t[ae]|n?[ae])? (?:alarm kur|alarm koy|beni uyandır|uyandır|alarm)"#, q),
           var hour = Int(g[2]), hour <= 24 {
            let part = g[1].trimmingCharacters(in: .whitespaces)
            if ["akşam", "öğleden sonra", "öğlen"].contains(part), hour < 12, !(part == "öğlen" && hour >= 10) { hour += 12 }
            if part == "gece", (8..<12).contains(hour) { hour += 12 }
            if hour == 24 || (part == "gece" && hour == 12) { hour = 0 }
            let minute = Int(g[3]) ?? 0
            guard minute < 60 else { return nil }
            return .alarm(hour: hour, minute: minute, daily: !g[0].isEmpty)
        }
        // A routine runs by its name: "çalışma modu", "çalışma modunu başlat".
        let spoken = q.replacingOccurrences(of: #"(?:nu|na|unu|u|a|ını|ı|i|ü)? (?:başlat|aç|geç|çalıştır|rutinini başlat|rutinini çalıştır)$"#, with: "", options: .regularExpression)
        for name in routines {
            let key = SpeechText.collapse(name.lowercased(with: Locale(identifier: "tr_TR")))
            if q == key || spoken == key || q == key + " rutini" { return .routine(name) }
        }
        return nil
    }
}

/// A calendar event that is about to start, announced once.
public enum EventReminder {
    public static func key(_ event: AgendaEvent) -> String { "\(Int(event.start.timeIntervalSince1970))|\(event.title)" }

    public static func due(_ events: [AgendaEvent], now: Date, leadMinutes: Int, announced: Set<String>) -> [AgendaEvent] {
        guard leadMinutes > 0 else { return [] }
        return events.filter { event in
            let left = event.start.timeIntervalSince(now)
            return !event.allDay && left > 0 && left <= Double(leadMinutes * 60) && !announced.contains(key(event))
        }.sorted { $0.start < $1.start }
    }

    public static func text(_ event: AgendaEvent, now: Date) -> String {
        let minutes = max(1, Int((event.start.timeIntervalSince(now) / 60).rounded(.up)))
        let title = String(event.title.replacingOccurrences(of: "\n", with: " ").prefix(100))
        return "\(minutes) dakika sonra: \(title.isEmpty ? "adsız etkinlik" : title)."
    }

    /// 23:00–08:00 by default: reminders are written, not spoken.
    public static func isQuiet(now: Date, timeZone: TimeZone, from: Int = 23, to: Int = 8) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = calendar.component(.hour, from: now)
        return from > to ? (hour >= from || hour < to) : (from..<to).contains(hour)
    }
}

extension Settings {
    public static let eventLeadChoices = [0, 5, 10, 15, 30]
    /// Minutes before a calendar event; 0 switches the reminder off.
    public var eventLeadMinutes: Int {
        get { defaults.object(forKey: "eventLeadMinutes") as? Int ?? 10 }
        set { defaults.set(Self.eventLeadChoices.contains(newValue) ? newValue : 10, forKey: "eventLeadMinutes") }
    }
    public var quietNights: Bool {
        get { defaults.object(forKey: "quietNights") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "quietNights") }
    }
}
