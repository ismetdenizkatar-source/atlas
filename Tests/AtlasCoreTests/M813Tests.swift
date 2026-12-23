import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

@MainActor
final class M813RequestSpeedTests: XCTestCase {
    private let ok = #"{"content":[{"type":"text","text":"Tamam."}],"usage":{"input_tokens":1,"output_tokens":1}}"#

    private final class Mac: ToolExecutor, SessionContext {
        var context = ""
        func beginTurn() {}
        func endTurn() {}
        func run(_ name: String, input: JSONValue) async -> ToolOutcome { .ok("Tamam.") }
    }

    private func bodies(spoken: Bool, _ texts: [String]) async throws -> [JSONValue] {
        let transport = FakeTransport(texts.map { _ in (200, ok) })
        let c = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil, tools: Mac())
        for text in texts { _ = try await c.send(text, spoken: spoken) }
        return try transport.requests.map { try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap($0.httpBody)) }
    }

    func testSpokenTurnsThinkLess() async throws {
        let spoken = try await bodies(spoken: true, ["bana bir fıkra anlat"])
        XCTAssertEqual(spoken[0]["output_config"]?["effort"]?.stringValue, "low")
        let typed = try await bodies(spoken: false, ["bana bir fıkra anlat"])
        XCTAssertNil(typed[0]["output_config"])
    }

    func testStableInstructionsAreCachedAndTheChangingPartIsNot() async throws {
        let sent = try await bodies(spoken: true, ["bana bir fıkra anlat", "bir tane daha anlat"])
        let first = try XCTUnwrap(sent[0]["system"]?.arrayValue), second = try XCTUnwrap(sent[1]["system"]?.arrayValue)
        XCTAssertEqual(first.count, 2)
        XCTAssertEqual(first[0]["cache_control"]?["type"]?.stringValue, "ephemeral")
        XCTAssertNil(first[1]["cache_control"])
        XCTAssertEqual(first[0], second[0])
        XCTAssertEqual(sent[0]["tools"], sent[1]["tools"])
        XCTAssertFalse(first[0]["text"]?.stringValue?.contains("Şu anki tarih ve saat") ?? true)
        XCTAssertTrue(first[1]["text"]?.stringValue?.hasPrefix("Şu anki tarih ve saat") ?? false)
    }

    func testAPromptWithoutTheMarkerStaysPlain() async {
        XCTAssertEqual(ClaudeClient.systemValue("Kısa."), .string("Kısa."))
    }
}

final class M813WakeShortcutTests: XCTestCase {
    func testAClearShortCallNeedsNoWhisper() {
        XCTAssertTrue(WakeGate.isClearCall(score: 0.9, clipSeconds: 1.7))
        XCTAssertFalse(WakeGate.isClearCall(score: 0.3, clipSeconds: 1.7)) // unsure: Whisper checks
        XCTAssertFalse(WakeGate.isClearCall(score: 0.9, clipSeconds: 2.6)) // a command may follow
        XCTAssertFalse(WakeGate.isClearCall(score: nil, clipSeconds: 1.7))
    }
}

final class M813CrashSummaryTests: XCTestCase {
    private let report = """
    {"app_name":"ATLAS","timestamp":"2026-12-23 21:10:02.00 +0300","app_version":"2.0.0-m8.12","bug_type":"309"}
    {"exception":{"type":"EXC_CRASH","signal":"SIGABRT"},"termination":{"indicator":"Abort trap: 6"},
     "asi":{"CoreFoundation":["*** Terminating app due to uncaught exception 'com.apple.coreaudio.avfaudio', reason: 'required condition is false: nullptr == Tap()'"]},
     "faultingThread":0,
     "threads":[{"frames":[{"imageOffset":10,"symbol":"__pthread_kill","imageIndex":1},{"imageOffset":4242,"symbol":"startEngine","imageIndex":0},{"imageOffset":77,"imageIndex":0}]}],
     "lastExceptionBacktrace":[{"imageOffset":5,"symbol":"objc_exception_throw","imageIndex":1},{"imageOffset":4242,"symbol":"startEngine","imageIndex":0}],
     "usedImages":[{"name":"ATLAS"},{"name":"libsystem_kernel.dylib"}]}
    """

    func testSummaryNamesTheReasonAndOurFrames() throws {
        let text = try XCTUnwrap(CrashSummary.parse(report))
        XCTAssertTrue(text.contains("2.0.0-m8.12"))
        XCTAssertTrue(text.contains("SIGABRT"))
        XCTAssertTrue(text.contains("nullptr == Tap()"))
        XCTAssertTrue(text.contains("ATLAS startEngine +4242"))
        XCTAssertTrue(text.contains("objc_exception_throw"))
        XCTAssertLessThan(text.count, 1500)
    }

    func testFaultingThreadIsUsedWithoutAnException() throws {
        let plain = report.replacingOccurrences(of: "lastExceptionBacktrace", with: "other")
        let text = try XCTUnwrap(CrashSummary.parse(plain))
        XCTAssertTrue(text.contains("ATLAS +77"))
    }

    func testTheCallRightBeforeOursIsShown() throws {
        let deep = report.replacingOccurrences(of: #""lastExceptionBacktrace":["#, with: #""lastExceptionBacktrace":["#
            + (0..<8).map { #"{"imageOffset":\#($0),"symbol":"sys\#($0)","imageIndex":1},"# }.joined())
            .replacingOccurrences(of: #"{"imageOffset":5,"symbol":"objc_exception_throw","imageIndex":1}"#, with: #"{"imageOffset":5,"symbol":"drawText","imageIndex":1}"#)
        XCTAssertTrue(try XCTUnwrap(CrashSummary.parse(deep)).contains("drawText"))
    }

    func testOneLineForOlderCrashes() {
        XCTAssertEqual(CrashSummary.line(report), "sürüm 2.0.0-m8.12 · startEngine")
        XCTAssertNil(CrashSummary.line("x"))
    }

    func testBrokenFilesGiveNothing() {
        XCTAssertNil(CrashSummary.parse(""))
        XCTAssertNil(CrashSummary.parse("{}\nabc"))
    }

    func testHomePathsAreHidden() throws {
        let text = try XCTUnwrap(CrashSummary.parse(report.replacingOccurrences(of: "nullptr == Tap()", with: "/Users/deniz/x.txt")))
        XCTAssertFalse(text.contains("deniz"))
    }
}
