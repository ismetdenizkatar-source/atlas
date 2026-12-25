import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class M94CloudVoiceTests: XCTestCase {
    func testRequestCarriesTheChosenVoiceAndHidesTheKey() throws {
        let r = CloudVoice.request("Günaydın", key: "gizli", speed: .fast)
        XCTAssertEqual(r.url?.absoluteString, "https://texttospeech.googleapis.com/v1/text:synthesize")
        XCTAssertEqual(r.value(forHTTPHeaderField: "X-Goog-Api-Key"), "gizli")
        let body = try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(r.httpBody))
        XCTAssertEqual(body["voice"]?["name"]?.stringValue, "tr-TR-Chirp3-HD-Achird")
        XCTAssertEqual(body["input"]?["text"]?.stringValue, "Günaydın")
        XCTAssertEqual(try XCTUnwrap(body["audioConfig"]?["speakingRate"]?.doubleValue), 1.15, accuracy: 0.001)
        XCTAssertFalse(String(decoding: r.httpBody!, as: UTF8.self).contains("gizli"))
    }

    func testAnswers() {
        let wav = Data(repeating: 1, count: 60)
        XCTAssertEqual(CloudVoice.audio(Data(#"{"audioContent":"\#(wav.base64EncodedString())"}"#.utf8), status: 200), .success(wav))
        XCTAssertEqual(CloudVoice.audio(Data("{}".utf8), status: 200), .failure(.offline))
        XCTAssertEqual(CloudVoice.audio(Data(#"{"error":{"message":"API key not valid."}}"#.utf8), status: 400), .failure(.badKey))
        XCTAssertEqual(CloudVoice.audio(Data(), status: 403), .failure(.notAllowed))
        XCTAssertEqual(CloudVoice.audio(Data(), status: 429), .failure(.limit))
        XCTAssertEqual(CloudVoice.audio(Data(), status: 503), .failure(.offline))
    }

    func testMeterStopsBeforeTheFreeMillionAndStartsOverEachMonth() {
        let name = "meter-\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        var now = ISO8601DateFormatter().date(from: "2026-12-25T12:00:00Z")!
        let meter = CloudMeter(defaults: defaults, now: { now })
        XCTAssertTrue(meter.spend(String(repeating: "a", count: 899_990)))
        XCTAssertFalse(meter.spend("on bir harf!"))
        XCTAssertEqual(CloudMeter(defaults: defaults, now: { now }).used, 899_990)
        now = ISO8601DateFormatter().date(from: "2027-01-02T12:00:00Z")!
        XCTAssertEqual(meter.used, 0)
        XCTAssertTrue(meter.spend("şğ"))
        XCTAssertEqual(meter.used, 2)
        XCTAssertLessThan(CloudMeter.limit, 1_000_000)
    }
}
