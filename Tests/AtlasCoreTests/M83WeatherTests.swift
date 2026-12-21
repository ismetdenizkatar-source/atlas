import XCTest
@testable import AtlasCore

final class M83WeatherTests: XCTestCase {
    private var prompt: String {
        Persona.systemPrompt(userName: "Deniz", now: Date(), timeZone: TimeZone(identifier: "Europe/Istanbul")!, spoken: true)
    }

    func testWeatherRuleAsksForShortSingleAnswer() {
        XCTAssertTrue(prompt.contains("Hava durumunda"))
        XCTAssertTrue(prompt.contains("tek kaynağa dayan"))
        XCTAssertTrue(prompt.contains("Kaynak adı sayma"))
    }

    func testWeatherRuleOnlyMentionsConflictsOverThreeDegrees() {
        XCTAssertTrue(prompt.contains("3 dereceden fazla"))
    }

    func testWeatherRuleKeepsLocationVerification() {
        XCTAssertTrue(prompt.contains("ilçeyi sor"))
    }

    func testSourcedWeatherReplyIsKept() {
        let reply = "Zekeriyaköy'de şu an 8 derece, parçalı bulutlu. Akşam yağmur ihtimali düşük."
        XCTAssertEqual(M6.checked(reply, request: "hava nasıl", actions: [], links: ["https://example.com/hava"]), reply)
    }
}
