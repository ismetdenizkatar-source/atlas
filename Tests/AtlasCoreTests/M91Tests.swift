import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class M91AlarmTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/Istanbul")!
    private var url: URL!
    override func setUp() { url = FileManager.default.temporaryDirectory.appendingPathComponent("alarms-\(UUID().uuidString).json") }
    override func tearDown() { try? FileManager.default.removeItem(at: url) }
    private func date(_ s: String) -> Date { Agenda.parseDate(s, timeZone: zone)! }

    func testSeveralTimersSurviveARestart() {
        var t = date("2026-12-24T10:00")
        let book = AlarmBook(url: url, now: { t }, timeZone: { self.zone })
        XCTAssertEqual(book.startTimer(seconds: 600, label: "çay"), "10 dakika sonra haber vereceğim (çay).")
        _ = book.startTimer(seconds: 90, label: nil)
        let again = AlarmBook(url: url, now: { t }, timeZone: { self.zone })
        XCTAssertEqual(again.items.count, 2)
        XCTAssertTrue(again.status().contains("çay: 10 dakika kaldı"))
        t = t.addingTimeInterval(95)
        let due = again.takeDue()
        XCTAssertEqual(due.count, 1)
        XCTAssertFalse(due[0].late)
        XCTAssertEqual(again.cancel(.timer, label: "çay"), "Zamanlayıcıyı iptal ettim.")
        XCTAssertEqual(again.status(), "Kurulu zamanlayıcı ya da alarm yok.")
    }

    func testAlarmIsTheNextTimeThatClockShowsAndDailyRepeats() {
        var t = date("2026-12-24T10:00")
        let book = AlarmBook(url: url, now: { t }, timeZone: { self.zone })
        XCTAssertTrue(book.setAlarm(hour: 7, minute: 30, label: nil, daily: false).hasPrefix("Yarın 07.30"))
        XCTAssertTrue(book.setAlarm(hour: 22, minute: 0, label: "ilaç", daily: true).hasPrefix("Her gün 22.00"))
        t = date("2026-12-24T22:00")
        XCTAssertEqual(book.takeDue().map(\.item.label), ["ilaç"])
        XCTAssertEqual(book.items.last?.fireAt, date("2026-12-25T22:00"))
        t = date("2026-12-25T09:00")
        XCTAssertEqual(book.takeDue().map(\.late), [true])
        XCTAssertEqual(book.setAlarm(hour: 25, minute: 0, label: nil, daily: false), "Bu saati anlayamadım.")
    }

    func testLimits() {
        let book = AlarmBook(url: nil)
        for _ in 0..<30 { _ = book.startTimer(seconds: 60, label: nil) }
        XCTAssertEqual(book.items.count, AlarmBook.limit)
        XCTAssertTrue(book.startTimer(seconds: 0, label: nil).contains("arasında"))
        XCTAssertEqual(AlarmBook.duration(5400), "1 saat 30 dakika")
    }
}

final class M91CommandTests: XCTestCase {
    func testTimersAndAlarms() {
        XCTAssertEqual(DayCommand.parse("10 dakika sonra haber ver."), .timer(seconds: 600))
        XCTAssertEqual(DayCommand.parse("Atlas, on beş dakikalık zamanlayıcı kur"), .timer(seconds: 900))
        XCTAssertEqual(DayCommand.parse("yarım saat sonra beni uyar"), .timer(seconds: 1800))
        XCTAssertEqual(DayCommand.parse("bir buçuk saat say"), .timer(seconds: 5400))
        XCTAssertEqual(DayCommand.parse("Sabah 7.30'a alarm kur"), .alarm(hour: 7, minute: 30, daily: false))
        XCTAssertEqual(DayCommand.parse("yarın sabah 7'de beni uyandır"), .alarm(hour: 7, minute: 0, daily: false))
        XCTAssertEqual(DayCommand.parse("akşam 8'e alarm kur"), .alarm(hour: 20, minute: 0, daily: false))
        XCTAssertEqual(DayCommand.parse("her gün saat 08:15'te alarm kur"), .alarm(hour: 8, minute: 15, daily: true))
        XCTAssertEqual(DayCommand.parse("zamanlayıcıyı iptal et"), .cancelTimers)
        XCTAssertEqual(DayCommand.parse("alarmı kapat"), .stopRinging)
        XCTAssertEqual(DayCommand.parse("ne kadar kaldı?"), .timerStatus)
    }

    func testLabelledOrUnclearRequestsGoToTheModel() {
        for text in ["10 dakika sonra çaya bakmamı hatırlat", "yarın toplantım kaçta", "saat kaç", "iki saat önce ne dedin", "alarm nedir", "not defterini aç"] {
            XCTAssertNil(DayCommand.parse(text), text)
        }
    }

    func testNotes() {
        XCTAssertEqual(DayCommand.parse("Not al: Crownless için yeni harita fikri"), .note("Crownless için yeni harita fikri"))
        XCTAssertEqual(DayCommand.parse("Atlas, not al yarın süt alınacak"), .note("yarın süt alınacak"))
        XCTAssertEqual(DayCommand.parse("bugün ne not aldım?"), .todaysNotes)
        XCTAssertNil(DayCommand.parse("not al"))
    }

    func testRoutinesByName() {
        let names = ["Çalışma modu", "Gece"]
        XCTAssertEqual(DayCommand.parse("çalışma modu", routines: names), .routine("Çalışma modu"))
        XCTAssertEqual(DayCommand.parse("Çalışma modunu başlat", routines: names), .routine("Çalışma modu"))
        XCTAssertEqual(DayCommand.parse("çalışma moduna geç", routines: names), .routine("Çalışma modu"))
        XCTAssertNil(DayCommand.parse("çalışma modu nedir", routines: names))
        XCTAssertNil(DayCommand.parse("çalışma modu"))
    }
}

final class M91RoutineTests: XCTestCase {
    func testLinesRoundTripAndBadOnesAreReported() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("routines-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = RoutineStore(url: url)
        let bad = store.replace(with: "Çalışma modu: playlist Gece Sürüşü; ses 30; aç Unity; zamanlayıcı 50; söyle Kolay gelsin\nKötü: sil her şeyi\nyarım satır\nSes: ses 400")
        XCTAssertEqual(bad.count, 3)
        XCTAssertEqual(RoutineStore(url: url).routines, store.routines)
        XCTAssertEqual(store.named("çalışma")?.steps.count, 5)
        XCTAssertEqual(store.routines[0].steps[0], .playlist("Gece Sürüşü"))
        XCTAssertNotNil(Routine.parse(RoutineStore.example))
    }

    func testStepsUseOnlyHarmlessTools() {
        let line = "X modu: aç A; playlist B; şarkı C; ses 10; zamanlayıcı 5; duraklat; söyle D"
        let tools = Set(Routine.parse(line)!.steps.compactMap { $0.tool?.name })
        XCTAssertEqual(tools, ["uygulama_ac", "muzik", "ses_duzeyi", "zamanlayici_kur"])
        for name in tools { XCTAssertTrue(ToolCatalog.names.contains(name)) }
    }
}

final class M91ReminderTests: XCTestCase {
    func testEventsAreAnnouncedOnceBeforeTheyStart() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let soon = AgendaEvent(title: "Toplantı", start: now.addingTimeInterval(540), end: now.addingTimeInterval(4000), allDay: false)
        let later = AgendaEvent(title: "Sonra", start: now.addingTimeInterval(4000), end: now.addingTimeInterval(5000), allDay: false)
        let day = AgendaEvent(title: "Tatil", start: now.addingTimeInterval(60), end: now.addingTimeInterval(86_000), allDay: true)
        XCTAssertEqual(EventReminder.due([later, day, soon], now: now, leadMinutes: 10, announced: []), [soon])
        XCTAssertTrue(EventReminder.due([soon], now: now, leadMinutes: 10, announced: [EventReminder.key(soon)]).isEmpty)
        XCTAssertTrue(EventReminder.due([soon], now: now, leadMinutes: 0, announced: []).isEmpty)
        XCTAssertEqual(EventReminder.text(soon, now: now), "9 dakika sonra: Toplantı.")
    }

    func testQuietNights() {
        let zone = TimeZone(identifier: "Europe/Istanbul")!
        func at(_ s: String) -> Bool { EventReminder.isQuiet(now: Agenda.parseDate(s, timeZone: zone)!, timeZone: zone) }
        XCTAssertTrue(at("2026-12-24T23:30"))
        XCTAssertTrue(at("2026-12-24T03:00"))
        XCTAssertFalse(at("2026-12-24T08:00"))
    }
}

@MainActor
final class M91ConversationTests: XCTestCase {
    func testLocalAnswersNeverReachTheModel() async throws {
        let transport = FakeTransport()
        let c = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil)
        c.localReply = { $0.contains("dakika") ? "Tamam." : nil }
        let reply = try await c.send("10 dakika sonra haber ver", spoken: true)
        XCTAssertEqual(reply, "Tamam.")
        XCTAssertTrue(transport.requests.isEmpty)
    }
}
