import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class M73WakeModelTests: XCTestCase {
    func testGateAcceptsRejectsOrFallsBack() {
        XCTAssertEqual(WakeGate.decide(0.72), .accept)
        XCTAssertEqual(WakeGate.decide(0.005), .reject)
        XCTAssertEqual(WakeGate.decide(nil), .fallback)
    }

    func testWakeRequestStaysLocal() {
        let request = WhisperRequest.wake(wav: Data([1, 2]), port: 5592)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:5592/wake")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.httpBody, Data([1, 2]))
    }

    func testScoreIsParsed() {
        XCTAssertEqual(WhisperRequest.parseScore(Data(#"{"score":0.81}"#.utf8)), 0.81)
        XCTAssertNil(WhisperRequest.parseScore(Data(#"{"error":"yok"}"#.utf8)))
    }

    func testModelNeedsVenvAndMarker() {
        let paths = PiperPaths(base: URL(fileURLWithPath: "/tmp/atlas"))
        XCTAssertEqual(paths.wakeModel.path, "/tmp/atlas/wake/hey_atlas.onnx")
        XCTAssertFalse(paths.isWakeModelInstalled(fileExists: { $0 == paths.python.path }))
        XCTAssertTrue(paths.isWakeModelInstalled(fileExists: { [paths.python.path, paths.wakeModel.path, paths.wakeMarker.path].contains($0) }))
    }

    func testSettingIsOffByDefault() {
        let settings = Settings(defaults: UserDefaults(suiteName: "m73-\(UUID().uuidString)")!, secrets: MemorySecretStore())
        XCTAssertFalse(settings.heyAtlasModel)
        settings.heyAtlasModel = true
        XCTAssertTrue(settings.heyAtlasModel)
    }
}
