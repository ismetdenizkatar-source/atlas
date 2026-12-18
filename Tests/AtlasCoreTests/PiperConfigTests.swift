import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class PiperConfigTests: XCTestCase {
    private let paths = PiperPaths(base: URL(fileURLWithPath: "/Users/x/Library/Application Support/ATLAS/piper"))

    func testServerArgumentsBindLocalhost() {
        let args = paths.serverArguments(voice: .dfki, port: 5591)
        XCTAssertEqual(Array(args.prefix(4)), ["-m", "piper_tts.http_server", "-m", "tr_TR-dfki-medium"])
        XCTAssertTrue(args.contains("127.0.0.1"))
        XCTAssertFalse(args.contains("0.0.0.0"))
        XCTAssertEqual(args.last, "5591")
        XCTAssertTrue(args.contains("/Users/x/Library/Application Support/ATLAS/piper/voices"))
    }

    func testSynthesizeRequest() throws {
        let request = PiperRequest.synthesize(text: "Merhaba", voice: .dfki, speed: .fast, port: 5591)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:5591/synthesize")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["text"] as? String, "Merhaba")
        XCTAssertEqual(body["voice"] as? String, "tr_TR-dfki-medium")
        XCTAssertEqual(body["length_scale"] as? Double, 0.87)
        XCTAssertEqual(PiperRequest.health(port: 5591).url?.absoluteString, "http://127.0.0.1:5591/health")
    }

    func testIsInstalled() {
        let python = paths.python.path
        let voice = paths.voices.appendingPathComponent("tr_TR-dfki-medium.onnx").path
        XCTAssertTrue(paths.isInstalled(fileExists: { [python, voice].contains($0) }))
        XCTAssertFalse(paths.isInstalled(fileExists: { $0 == python }))
        XCTAssertTrue(python.hasSuffix("piper/venv/bin/python"))
    }

    func testVoiceNames() {
        // Only voices published on rhasspy/piper-voices main can be downloaded; for Turkish that is DFKI alone.
        XCTAssertEqual(VoiceChoice.allCases.map(\.rawValue), ["tr_TR-dfki-medium"])
        XCTAssertEqual(VoiceChoice.dfki.displayName, "DFKI (erkek)")
        XCTAssertEqual(VoiceSpeed.allCases.map(\.displayName), ["Yavaş", "Normal", "Hızlı"])
        XCTAssertEqual(VoiceSpeed.slow.lengthScale, 1.15)
        XCTAssertEqual(VoiceSpeed.normal.lengthScale, 1.0)
    }
}
