import XCTest
@testable import AtlasCore

final class M76FixTests: XCTestCase {
    private let tz = TimeZone(identifier: "Europe/Istanbul")!
    private func date(_ text: String) -> Date { Agenda.parseDate(text, timeZone: tz)! }

    func testOverdueRemindersCarryTheirDate() {
        let reminders = [AgendaReminder(title: "Otomol ara", due: date("2026-12-19T10:00")),
                         AgendaReminder(title: "Seminer", due: date("2026-12-20T14:00"))]
        let text = Agenda.describe(events: [], reminders: reminders, timeZone: tz, now: date("2026-12-20T03:00"))
        XCTAssertTrue(text.contains("Hatırlatıcı: Otomol ara (gecikmiş, 19 Ara 10:00)"), text)
        XCTAssertTrue(text.contains("Hatırlatıcı: Seminer (14:00)"), text)
    }

    func testWakeGateIsLenientForAccents() {
        XCTAssertEqual(WakeGate.decide(0.2), .accept)
        XCTAssertEqual(WakeGate.decide(0.05), .accept) // Turkish "Hey Atlas" often scores this low
        XCTAssertEqual(WakeGate.decide(0.005), .reject)
        XCTAssertEqual(WakeGate.label(0.0812), "Hey Atlas puanı 0,08 (eşik 0,02)")
    }

    func testNewsSearchesAreDatedAndHaveRoom() {
        let prompt = Persona.systemPrompt(userName: nil, now: date("2026-12-20T09:00"), timeZone: tz)
        XCTAssertTrue(prompt.contains("Haber"))
        XCTAssertTrue(prompt.contains("bugünün tarihini"))
        let search = ToolCatalog.definitions(timeZone: tz, includeExpert: false).first { $0["name"]?.stringValue == "web_search" }
        XCTAssertEqual(search?["max_uses"]?.doubleValue, 5)
    }
}
