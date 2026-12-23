import AppKit
import AtlasCore
import EventKit

/// Apple Calendar and Reminders through EventKit. Reading needs macOS permission; adding also needs ATLAS's own approval.
@MainActor
final class AgendaStore {
    private let store = EKEventStore()

    static let calendarDenied = "Takvime erişim izni yok. Sistem Ayarları → Gizlilik ve Güvenlik → Takvimler bölümünden ATLAS'a tam erişim ver."
    static let remindersDenied = "Anımsatıcılara erişim izni yok. Sistem Ayarları → Gizlilik ve Güvenlik → Anımsatıcılar bölümünden ATLAS'a tam erişim ver."

    func access(_ type: EKEntityType) async -> Bool {
        if #available(macOS 14.0, *) {
            do {
                return type == .event ? try await store.requestFullAccessToEvents() : try await store.requestFullAccessToReminders()
            } catch { return false }
        }
        return (try? await store.requestAccess(to: type)) ?? false
    }

    /// True when the calendar can be read without asking the user now.
    var mayReadEvents: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14.0, *) { return status == .fullAccess }
        return status == .authorized
    }

    func events(from start: Date, to end: Date) async -> [AgendaEvent]? {
        guard await access(.event) else { return nil }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).map {
            AgendaEvent(title: $0.title ?? "", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay)
        }
    }

    func reminders(until end: Date) async -> [AgendaReminder]? {
        guard await access(.reminder) else { return nil }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)
        return await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { items in
                let mapped = (items ?? []).map { reminder -> AgendaReminder in
                    let due = reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
                    return AgendaReminder(title: reminder.title ?? "", due: due)
                }
                continuation.resume(returning: mapped.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) })
            }
        }
    }

    func addEvent(title: String, start: Date, minutes: Int) throws {
        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.endDate = start.addingTimeInterval(TimeInterval(minutes * 60))
        event.calendar = store.defaultCalendarForNewEvents
        try store.save(event, span: .thisEvent)
    }

    func addReminder(title: String, due: Date?) throws {
        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.calendar = store.defaultCalendarForNewReminders()
        if let due {
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            reminder.addAlarm(EKAlarm(absoluteDate: due))
        }
        try store.save(reminder, commit: true)
    }
}

extension MacToolExecutor {
    func agenda(_ name: String, input: JSONValue) async -> ToolOutcome {
        let zone = TimeZone.current
        let now = Date()
        switch (name, ToolArgs.string(input, "islem") ?? "listele") {
        case ("gunluk_ozet", _):
            let today = Agenda.range("bugun", now: now, timeZone: zone)
            let events = await agendaStore.events(from: today.start, to: today.end)
            let reminders = await agendaStore.reminders(until: today.end)
            if events == nil && reminders == nil { return .error(AgendaStore.calendarDenied) }
            var text = Agenda.describe(events: events ?? [], reminders: reminders ?? [], timeZone: zone, now: now)
            if events == nil { text += "\n" + AgendaStore.calendarDenied }
            if reminders == nil { text += "\n" + AgendaStore.remindersDenied }
            return .ok(text)
        case ("takvim", "listele"):
            let day = ToolArgs.string(input, "gun") ?? "bugun"
            let range = Agenda.range(day, now: now, timeZone: zone)
            guard let events = await agendaStore.events(from: range.start, to: range.end) else { return .error(AgendaStore.calendarDenied) }
            return .ok(Agenda.describe(events: events, reminders: [], timeZone: zone, showDay: day == "hafta"))
        case ("takvim", "ekle"):
            guard let title = ToolArgs.string(input, "baslik"),
                  let raw = ToolArgs.string(input, "baslangic"),
                  let start = Agenda.parseDate(raw, timeZone: zone) else {
                return .error("Etkinlik için ad ve 2026-12-21T15:00 biçiminde başlangıç gerekli.")
            }
            let minutes = ToolArgs.int(input, "sure_dk", range: 5...1440) ?? 60
            guard await agendaStore.access(.event) else { return .error(AgendaStore.calendarDenied) }
            let when = Self.agendaFormat.string(from: start)
            guard approve("Takvime eklensin mi?", "\(title)\n\(when) · \(minutes) dakika") else { return denied() }
            do {
                try agendaStore.addEvent(title: title, start: start, minutes: minutes)
                return .ok("Takvime eklendi: \(title), \(when).")
            } catch {
                return .error("Etkinlik kaydedilemedi. Takvim uygulamasında varsayılan bir takvim seçili mi, kontrol et.")
            }
        case ("hatirlatici", "listele"):
            let today = Agenda.range("bugun", now: now, timeZone: zone)
            guard let reminders = await agendaStore.reminders(until: today.end) else { return .error(AgendaStore.remindersDenied) }
            return .ok(Agenda.describe(events: [], reminders: reminders, timeZone: zone, now: now))
        case ("hatirlatici", "ekle"):
            guard let title = ToolArgs.string(input, "baslik") else { return .error("Hatırlatıcı için metin gerekli.") }
            var due: Date?
            if let raw = ToolArgs.string(input, "zaman") {
                guard let parsed = Agenda.parseDate(raw, timeZone: zone) else { return .error("Zaman 2026-12-21T09:00 biçiminde olmalı.") }
                due = parsed
            }
            guard await agendaStore.access(.reminder) else { return .error(AgendaStore.remindersDenied) }
            let when = due.map { Self.agendaFormat.string(from: $0) } ?? "zamansız"
            guard approve("Hatırlatıcı eklensin mi?", "\(title)\n\(when)") else { return denied() }
            do {
                try agendaStore.addReminder(title: title, due: due)
                return .ok("Hatırlatıcı eklendi: \(title) (\(when)).")
            } catch {
                return .error("Hatırlatıcı kaydedilemedi. Anımsatıcılar uygulamasında varsayılan bir liste seçili mi, kontrol et.")
            }
        default:
            return .error("Bilinmeyen işlem.")
        }
    }

    static let agendaFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "tr_TR")
        formatter.dateFormat = "d MMMM EEEE HH:mm"
        return formatter
    }()
}
