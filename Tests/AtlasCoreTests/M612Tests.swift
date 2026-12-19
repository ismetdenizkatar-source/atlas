import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

@MainActor
private final class VideoSession: ToolExecutor, SessionContext, MediaState {
    var videoActive: Bool
    var calls: [(String, JSONValue)] = []
    init(videoActive: Bool) { self.videoActive = videoActive }
    var context: String { "" }
    func beginTurn() {}
    func endTurn() {}
    func run(_ name: String, input: JSONValue) async -> ToolOutcome {
        calls.append((name, input))
        return .ok(name == "brave" ? "Video duraklatıldı." : "Çalıyor: x — y")
    }
}

final class M612Tests: XCTestCase {
    func testVideoControlPhrases() {
        for phrase in ["durdur", "Duraklat.", "şarkıyı durdur", "müziği durdur", "Atlas, videoyu durdur", "sustur"] {
            XCTAssertEqual(M6.videoControl(phrase), "duraklat", phrase)
        }
        for phrase in ["devam et", "devam ettir", "videoya devam et", "müziği devam ettir"] {
            XCTAssertEqual(M6.videoControl(phrase), "devam", phrase)
        }
        XCTAssertNil(M6.videoControl("müzik aç"))
        XCTAssertNil(M6.videoControl("hava nasıl"))
    }

    func testBrowserPreference() {
        XCTAssertTrue(M6.prefersBrowserPlayback(["Bana Brave üzerinden müzik açar mısın?", "Rauf?", "mama şarkısını aç"]))
        XCTAssertTrue(M6.prefersBrowserPlayback(["YouTube'dan aç şunu"]))
        XCTAssertFalse(M6.prefersBrowserPlayback(["Brave'de aç", "Apple Music'ten aç"]))
        XCTAssertFalse(M6.prefersBrowserPlayback(["Rauf Faik Mama çal"]))
        XCTAssertFalse(M6.prefersBrowserPlayback([]))
    }

    @MainActor
    func testStopGoesToVideoWhenVideoIsPlaying() async throws {
        let session = VideoSession(videoActive: true)
        let transport = FakeTransport()
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil, tools: session)
        let reply = try await conversation.send("şarkıyı durdur", spoken: true)
        XCTAssertEqual(session.calls.first?.0, "brave")
        XCTAssertEqual(session.calls.first?.1["islem"], "duraklat")
        XCTAssertEqual(reply, "Video duraklatıldı.")
        XCTAssertTrue(transport.requests.isEmpty)
    }

    @MainActor
    func testStopStillGoesToMusicWithoutVideo() async throws {
        let session = VideoSession(videoActive: false)
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: FakeTransport()), userName: nil, tools: session)
        _ = try await conversation.send("müziği durdur", spoken: true)
        XCTAssertEqual(session.calls.first?.0, "muzik")
    }

    @MainActor
    func testSongGoesToBraveWhenUserAskedForBrave() async throws {
        let session = VideoSession(videoActive: false)
        let tool = #"{"content":[{"type":"tool_use","id":"tu_1","name":"muzik","input":{"islem":"cal","sorgu":"Rauf Faik Mama"}}],"stop_reason":"tool_use"}"#
        let transport = FakeTransport([(200, endResponse("Hangi şarkı?")), (200, tool), (200, endResponse("Açtım."))])
        let conversation = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil, tools: session)
        _ = try await conversation.send("Bana Brave üzerinden müzik açar mısın?", spoken: true)
        _ = try await conversation.send("Rauf Faik Mama", spoken: true)
        let names = session.calls.map(\.0)
        XCTAssertEqual(names, ["brave"])
        XCTAssertEqual(session.calls.first?.1["islem"], "oynat")
        XCTAssertEqual(session.calls.first?.1["deger"], "Rauf Faik Mama")
    }
}
