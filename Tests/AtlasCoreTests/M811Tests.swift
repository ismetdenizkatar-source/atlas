import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class M811SpeakerTests: XCTestCase {
    private var url: URL!
    override func setUp() { url = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-voice-\(UUID().uuidString).json") }
    override func tearDown() { try? FileManager.default.removeItem(at: url) }

    private let me: [[Double]] = [[1, 0.1, 0], [1, 0, 0.1], [0.9, 0.1, 0.1], [1, 0.05, 0]]

    func testProfileAcceptsTheUserAndRejectsOthers() throws {
        let store = VoiceProfileStore(url: url)
        XCTAssertNil(store.verdict([1, 0, 0], clipSeconds: 2).similarity)
        XCTAssertEqual(store.verdict([1, 0, 0], clipSeconds: 2).decision, .unknown)
        XCTAssertTrue(store.enroll(me))
        XCTAssertEqual(store.verdict([1, 0, 0], clipSeconds: 2).decision, .user)
        XCTAssertEqual(store.verdict([0, 1, 0], clipSeconds: 2).decision, .other)
        XCTAssertEqual(VoiceProfileStore(url: url).verdict([1, 0, 0], clipSeconds: 2).decision, .user)
    }

    func testDoubtNeverSilencesTheUser() {
        let store = VoiceProfileStore(url: url)
        XCTAssertTrue(store.enroll(me))
        XCTAssertEqual(store.verdict([0, 1, 0], clipSeconds: 0.9).decision, .unknown) // too short to judge
        XCTAssertEqual(store.verdict([0.38, 0.92, 0], clipSeconds: 2).decision, .unknown) // between the limits
        XCTAssertEqual(store.verdict([], clipSeconds: 2).decision, .unknown)
        XCTAssertEqual(store.verdict([1, 0], clipSeconds: 2).decision, .unknown)
    }

    func testInconsistentOrTooFewSamplesAreRefused() {
        let store = VoiceProfileStore(url: url)
        XCTAssertFalse(store.enroll(Array(me.prefix(2))))
        XCTAssertFalse(store.enroll([[1, 0, 0], [0, 1, 0], [0, 0, 1], [-1, 0, 0]]))
        XCTAssertFalse(store.exists)
    }

    func testDeleteRemovesTheFileAndNoAudioIsStored() throws {
        let store = VoiceProfileStore(url: url)
        XCTAssertTrue(store.enroll(me))
        let saved = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(saved.contains("wav"))
        XCTAssertLessThan(saved.count, 500)
        store.delete()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(store.exists)
    }

    func testEmbeddingParsingAndLocalOnlyRequest() {
        XCTAssertEqual(WhisperRequest.parseEmbedding(Data(#"{"embedding":[0.5,-1]}"#.utf8)), [0.5, -1])
        XCTAssertNil(WhisperRequest.parseEmbedding(Data(#"{"embedding":[]}"#.utf8)))
        XCTAssertEqual(WhisperRequest.speaker(wav: Data(), port: 5592).url?.absoluteString, "http://127.0.0.1:5592/speaker")
    }

    func testServerIsReusedOnlyWithTheSameScriptAndModels() {
        let data = Data(#"{"ok":true,"model":"m","wake":true,"speaker":true,"version":3}"#.utf8)
        XCTAssertTrue(WhisperRequest.healthMatches(data, model: "m", wake: true, speaker: true))
        XCTAssertFalse(WhisperRequest.healthMatches(data, model: "m", wake: true, speaker: false))
        let old = Data(#"{"ok":true,"model":"m","wake":true}"#.utf8)
        XCTAssertFalse(WhisperRequest.healthMatches(old, model: "m", wake: true, speaker: false))
    }
}

final class M811PlaylistTests: XCTestCase {
    private let names = ["👑", "Gece Sürüşü", "gym 💪", "Rock Classics", "Rock Türkçe", "Çalışma 📚", "Yaz 2026"]

    func testExactEmojiAndSpokenDescriptions() {
        XCTAssertEqual(PlaylistMatcher.find("gece sürüşü", in: names), .one("Gece Sürüşü"))
        XCTAssertEqual(PlaylistMatcher.find("Taç emojisi", in: names), .one("👑"))
        XCTAssertEqual(PlaylistMatcher.find("taç emojisi olan playlist", in: names), .one("👑"))
        XCTAssertEqual(PlaylistMatcher.find("kas emojili liste", in: names), .one("gym 💪"))
        XCTAssertEqual(PlaylistMatcher.find("kitap emojisi", in: names), .one("Çalışma 📚"))
        XCTAssertEqual(PlaylistMatcher.find("👑", in: names), .one("👑"))
    }

    func testMisheardAndPartialNames() {
        XCTAssertEqual(PlaylistMatcher.find("Gece Sürüsü", in: names), .one("Gece Sürüşü"))
        XCTAssertEqual(PlaylistMatcher.find("gece", in: names), .one("Gece Sürüşü"))
        XCTAssertEqual(PlaylistMatcher.find("rock klasiks", in: names), .one("Rock Classics"))
    }

    func testAmbiguityAsksAndUnknownIsNotGuessed() {
        XCTAssertEqual(PlaylistMatcher.find("rock", in: names), .many(["Rock Classics", "Rock Türkçe"]))
        XCTAssertEqual(PlaylistMatcher.find("arabesk", in: names), .missing)
        XCTAssertEqual(PlaylistMatcher.find("", in: names), .missing)
        XCTAssertEqual(PlaylistMatcher.find("bilinmeyen emojisi", in: names), .missing)
    }

    func testMoreThanFortyPlaylistsAreSearched() {
        let many = (1...300).map { "Liste \($0)" } + ["Zeytin"]
        XCTAssertEqual(PlaylistMatcher.find("zeytin", in: many), .one("Zeytin"))
    }
}

final class M811SongChoiceTests: XCTestCase {
    private let options = [SongOption(title: "Rastafari", artist: "Someone"), SongOption(title: "Rastafari", artist: "SanTiZ"),
                           SongOption(title: "Rastafari", artist: "Another")]

    func testAKnownArtistSettlesTheSameTitle() {
        XCTAssertEqual(SongOption.familiar(options, artists: ["santiz"]), options[1])
        XCTAssertNil(SongOption.familiar(options, artists: []))
        XCTAssertNil(SongOption.familiar(options, artists: ["santiz", "another"]))
        XCTAssertNil(SongOption.familiar(options, artists: ["tarkan"]))
    }

    func testDifferentTitlesAreNeverDecidedForTheUser() {
        let mixed = [SongOption(title: "A", artist: "SanTiZ"), SongOption(title: "B", artist: "Other")]
        XCTAssertNil(SongOption.familiar(mixed, artists: ["SanTiZ"]))
        XCTAssertNil(SongOption.familiar([options[1]], artists: ["SanTiZ"])) // a single doubtful match is still asked
    }
}

final class M811VideoCommandTests: XCTestCase {
    func testSpecExamples() {
        XCTAssertEqual(VideoAction.parse("Sonraki videoya geç."), .next)
        XCTAssertEqual(VideoAction.parse("Tam ekran yap"), .fullscreen)
        XCTAssertEqual(VideoAction.parse("Videoyu 30 saniye ileri sar."), .seek(30))
        XCTAssertEqual(VideoAction.parse("Atlas, videoyu otuz saniye ileri sar"), .seek(30))
        XCTAssertEqual(VideoAction.parse("on beş saniye geri sar"), .seek(-15))
        XCTAssertEqual(VideoAction.parse("2 dakika ileri al"), .seek(120))
        XCTAssertEqual(VideoAction.parse("ileri sar"), .seek(10))
        XCTAssertEqual(VideoAction.parse("Videoyu baştan başlat"), .restart)
        XCTAssertEqual(VideoAction.parse("Sesi kapat"), .mute(true))
        XCTAssertEqual(VideoAction.parse("videonun sesini aç"), .mute(false))
        XCTAssertEqual(VideoAction.parse("Oynatma hızını 1.5 yap"), .speed(1.5))
        XCTAssertEqual(VideoAction.parse("hızı 1,25 yap"), .speed(1.25))
        XCTAssertEqual(VideoAction.parse("oynatma hızını bir buçuk yap"), .speed(1.5))
        XCTAssertEqual(VideoAction.parse("oynatma hızını normal yap"), .speed(1))
    }

    func testOtherSentencesAreNotVideoCommands() {
        for text in ["videoyu durdur", "ışık hızı nedir", "sesi yüzde 30 yap", "bana ileri sarma nedir anlat", "oynatma hızını 9 yap",
                     "sonraki toplantım ne zaman", "zamanı geri alabilseydik"] {
            XCTAssertNil(VideoAction.parse(text), text)
        }
    }

    func testToolArgumentsRoundTripAndAreValidated() {
        for action in [VideoAction.next, .fullscreen, .seek(-15), .restart, .mute(true), .mute(false), .speed(1.5)] {
            XCTAssertEqual(VideoAction.from(tool: action.tool.name, value: action.tool.value), action)
        }
        XCTAssertNil(VideoAction.from(tool: "sar", value: "1; alert(1)"))
        XCTAssertNil(VideoAction.from(tool: "hiz", value: "50"))
        XCTAssertNil(VideoAction.from(tool: "oku", value: ""))
        for name in VideoAction.toolNames { XCTAssertFalse(BrowserPolicy.needsApproval(action: name), name) }
    }
}

@MainActor
private final class VideoMac: ToolExecutor, SessionContext, MediaState {
    var context = ""
    var videoActive: Bool
    var calls: [(String, JSONValue)] = []
    init(_ active: Bool) { videoActive = active }
    func beginTurn() {}
    func endTurn() {}
    func run(_ name: String, input: JSONValue) async -> ToolOutcome {
        calls.append((name, input))
        return .ok("Tamam.")
    }
}

@MainActor
final class M811ConversationTests: XCTestCase {
    func testVideoCommandGoesStraightToTheVideoWithoutTheModel() async throws {
        let transport = FakeTransport()
        let mac = VideoMac(true)
        let c = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil, tools: mac)
        _ = try await c.send("30 saniye ileri sar")
        XCTAssertEqual(mac.calls.first?.0, "brave")
        XCTAssertEqual(mac.calls.first?.1["islem"]?.stringValue, "sar")
        XCTAssertEqual(mac.calls.first?.1["deger"]?.stringValue, "30")
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testWithoutAVideoOnlySentencesNamingItAreRouted() async throws {
        let ok = #"{"content":[{"type":"text","text":"Tamam."}],"usage":{"input_tokens":1,"output_tokens":1}}"#
        let mac = VideoMac(false)
        let c = Conversation(client: ClaudeClient(apiKey: "k", transport: FakeTransport([(200, ok)])), userName: nil, tools: mac)
        _ = try await c.send("tam ekran yap")
        XCTAssertTrue(mac.calls.isEmpty)
        _ = try await c.send("videoyu 30 saniye ileri sar")
        XCTAssertEqual(mac.calls.first?.1["islem"]?.stringValue, "sar")
    }
}

final class M811SettingsAndHealthTests: XCTestCase {
    func testNewSettingsAreOffByDefault() {
        let s = Settings(defaults: UserDefaults(suiteName: "m811-\(UUID().uuidString)")!, secrets: MemorySecretStore())
        XCTAssertFalse(s.onlyMyVoice)
        XCTAssertFalse(s.guestMode)
        XCTAssertFalse(s.floatingOrb)
        s.onlyMyVoice = true
        XCTAssertTrue(s.checksSpeaker)
        s.guestMode = true
        XCTAssertFalse(s.checksSpeaker)
    }

    func testCategoriesFollowTheSpec() {
        XCTAssertEqual(SettingsCategory.allCases.map(\.title), ["Genel", "Ses", "Dinleme", "Kişilik", "Hafıza", "Öğrenme", "Medya",
            "Gizlilik", "İzinler", "Performans", "Güncellemeler", "Geliştirici"])
    }

    func testProcessUsageIsParsedAndUnknownStaysUnknown() {
        let usage = Diagnostics.usage(psOutput: "  3.5 204800\n 12.0 1048576\n")
        XCTAssertEqual(usage?.cpu ?? 0, 15.5, accuracy: 0.01)
        XCTAssertEqual(usage?.megabytes, 1224)
        XCTAssertNil(Diagnostics.usage(psOutput: ""))
        XCTAssertNil(Diagnostics.usage(psOutput: "ps: hata"))
    }

    func testHealthRowsAndFailuresShowNoContent() {
        var log = FailureLog()
        log.record(tool: "muzik", method: "cal", message: "Gizli şarkı adı bulunamadı")
        let text = Diagnostics.failures(log)
        XCTAssertTrue(text.contains("muzik"))
        XCTAssertTrue(text.contains("bulunamadı"))
        XCTAssertFalse(text.contains("Gizli"))
        XCTAssertEqual(Diagnostics.failures(FailureLog()), "yok")
    }
}
