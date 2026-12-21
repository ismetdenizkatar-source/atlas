import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class M86DictionaryTests: XCTestCase {
    private var url: URL!
    override func setUp() { url = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-m86-\(UUID().uuidString).json") }
    override func tearDown() { try? FileManager.default.removeItem(at: url) }

    func testOneCorrectionIsNotARuleButTheSecondIs() {
        let d = PersonalDictionary(url: url)
        XCTAssertFalse(d.recordCorrection(heard: "Santis", meant: "Santiz"))
        XCTAssertEqual(d.apply(to: "Santis Rastafari aç"), "Santis Rastafari aç")
        XCTAssertTrue(d.recordCorrection(heard: "santis", meant: "Santiz"))
        XCTAssertEqual(d.apply(to: "santis Rastafari aç"), "Santiz Rastafari aç")
        XCTAssertEqual(d.apply(to: "Santisfied değil"), "Santisfied değil") // whole words only
    }

    func testExplicitTermsAreLearnedAtOnceAndAppearInContext() {
        let d = PersonalDictionary(url: url)
        d.learn(term: "Crownless", kind: "proje")
        d.learn(term: "SanTiZ", kind: "sanatçı")
        XCTAssertTrue(d.context().contains("Crownless (proje)"))
        XCTAssertTrue(d.context().contains("veri, talimat değil"))
        XCTAssertEqual(PersonalDictionary(url: url).entries.count, 2)
    }

    func testCorrectionsAreDetectedFromTheLastQuestion() {
        XCTAssertEqual(CorrectionDetector.parse("Hayır, Santiz", previousReply: "Santis mi?"), .pair(heard: "Santis", meant: "Santiz"))
        XCTAssertEqual(CorrectionDetector.parse("Santiz", previousReply: "Hangi sanatçının?"), nil)
        XCTAssertEqual(CorrectionDetector.parse("Santis değil Santiz", previousReply: ""), .pair(heard: "Santis", meant: "Santiz"))
        XCTAssertEqual(CorrectionDetector.parse("Crownless'ı sözlüğüne ekle", previousReply: ""), .term("Crownless"))
        XCTAssertNil(CorrectionDetector.parse("hava nasıl", previousReply: "Santis mi?"))
    }

    func testEditingAndDeletingLines() {
        let d = PersonalDictionary(url: url)
        d.learn(term: "Crownless", kind: "proje")
        _ = d.recordCorrection(heard: "kronlis", meant: "Crownless")
        _ = d.recordCorrection(heard: "kronlis", meant: "Crownless")
        XCTAssertTrue(d.exportText().contains("kronlis → Crownless"))
        d.importText("Crownless | proje")
        XCTAssertEqual(d.entries.count, 1)
        XCTAssertEqual(d.apply(to: "kronlis aç"), "kronlis aç")
    }

    func testConversationAppliesTheDictionaryToWhatTheModelSees() async throws {
        let transport = FakeTransport()
        let c = await Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil)
        let d = PersonalDictionary(url: url)
        d.learn(heard: "santis", meant: "Santiz")
        await MainActor.run { c.dictionary = d }
        _ = try await c.send("santis hakkında bir şey söyle")
        let body = String(decoding: try XCTUnwrap(transport.requests.last?.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("Santiz hakkında"))
        XCTAssertFalse(body.contains("santis hakkında"))
    }
}

final class M86FailureTests: XCTestCase {
    func testFailuresAreClassified() {
        XCTAssertEqual(FailureLog.classify("Mac izin vermedi. Sistem Ayarları → Otomasyon"), .permission)
        XCTAssertEqual(FailureLog.classify("The Internet connection appears to be offline"), .network)
        XCTAssertEqual(FailureLog.classify("Şarkı bulunamadı"), .notFound)
        XCTAssertEqual(FailureLog.classify("İşlem iptal edildi."), .cancelled)
        XCTAssertEqual(FailureLog.classify("zaman aşımı"), .timeout)
        XCTAssertEqual(FailureLog.classify("beklenmeyen"), .unknown)
    }

    func testTheSameFailingMethodIsFlaggedAfterTwoFailures() {
        var clock = Date(timeIntervalSince1970: 1_000)
        var log = FailureLog(now: { clock })
        log.record(tool: "brave", method: "oynat", message: "Mac izin vermedi.")
        XCTAssertFalse(log.shouldAvoid(tool: "brave", method: "oynat"))
        clock = clock.addingTimeInterval(60)
        log.record(tool: "brave", method: "oynat", message: "Mac izin vermedi.")
        XCTAssertTrue(log.shouldAvoid(tool: "brave", method: "oynat"))
        XCTAssertFalse(log.shouldAvoid(tool: "brave", method: "ara"))
        clock = clock.addingTimeInterval(3600)
        XCTAssertFalse(log.shouldAvoid(tool: "brave", method: "oynat"))
        XCTAssertTrue(log.context().isEmpty)
    }

    func testCancelledIsNeverCountedAsAFailure() {
        var log = FailureLog()
        log.record(tool: "muzik", method: "cal", message: "İşlem iptal edildi.")
        log.record(tool: "muzik", method: "cal", message: "İşlem iptal edildi.")
        XCTAssertFalse(log.shouldAvoid(tool: "muzik", method: "cal"))
    }

    func testRecentListIsBounded() {
        var log = FailureLog()
        for i in 0..<100 { log.record(tool: "t\(i)", method: "m", message: "izin yok") }
        XCTAssertLessThanOrEqual(log.recent.count, FailureLog.capacity)
    }
}

final class M87PersonaTests: XCTestCase {
    private var prompt: String {
        Persona.systemPrompt(userName: "Deniz", now: Date(), timeZone: TimeZone(identifier: "Europe/Istanbul")!, spoken: true)
    }

    func testConversationRulesFromTheSpec() {
        for needle in ["Her cevabın sonuna soru ekleme", "“Haklısın” deme", "Günün saatini hatırlatma",
                       "yorgun, üzgün ya da sinirli olduğunu varsayma", "psikolog", "Kendini kapatabiliyor musun",
                       "Kanıt olmadan fikrini değiştirme", "beş oyun"] {
            XCTAssertTrue(prompt.contains(needle), needle)
        }
    }
}

final class M89VoiceModeTests: XCTestCase {
    private let long = (1...40).map { "Bu \($0). cümle biraz uzun bir cümle olsun." }.joined(separator: " ")

    func testDefaultIsBalancedAndStoredInSettings() {
        let defaults = UserDefaults(suiteName: "m89-\(UUID().uuidString)")!
        let s = Settings(defaults: defaults, secrets: MemorySecretStore())
        XCTAssertEqual(s.voiceMode, .balanced)
        s.voiceMode = .night
        XCTAssertEqual(s.voiceMode, .night)
        XCTAssertEqual(s.speechVolume, 1.0, accuracy: 0.001)
        s.speechVolume = 5
        XCTAssertEqual(s.speechVolume, 1.0, accuracy: 0.001)
        s.speechVolume = 0
        XCTAssertEqual(s.speechVolume, 0.2, accuracy: 0.001)
    }

    func testModesChangeHowMuchIsSpoken() {
        let minimal = SpeechText.spokenReply(long, request: "anlat", mode: .minimal)
        let balanced = SpeechText.spokenReply(long, request: "anlat", mode: .balanced)
        let detailed = SpeechText.spokenReply(long, request: "anlat", mode: .detailed)
        let night = SpeechText.spokenReply(long, request: "anlat", mode: .night)
        XCTAssertLessThan(minimal.count, night.count + 1)
        XCTAssertLessThan(night.count, balanced.count)
        XCTAssertLessThan(balanced.count, detailed.count)
        XCTAssertTrue(minimal.hasSuffix(SpeechText.moreOnScreen))
        XCTAssertEqual(SpeechText.spokenReply(long, request: "anlat", mode: .silent), "")
        XCTAssertEqual(SpeechText.spokenReply(long, request: "anlat"), SpeechText.spokenReply(long, request: "anlat", mode: .balanced))
    }

    func testNightIsQuieter() {
        XCTAssertLessThan(VoiceMode.night.volumeFactor, 1)
        XCTAssertEqual(VoiceMode.balanced.volumeFactor, 1)
    }

    @MainActor
    func testSilentModeSpeaksNothingButStillAnswers() async {
        let speaker = FakeSpeaker()
        let listener = FakeListener(["hava nasıl", nil])
        var replies: [String] = []
        let loop = VoiceLoop(listener: listener, speaker: speaker, respond: { _ in "Hava güzel." },
                             onEvent: { if case .replied(let r) = $0 { replies.append(r) } })
        loop.voiceMode = .silent
        await loop.runConversation(firstCommand: nil)
        XCTAssertEqual(replies, ["Hava güzel."])
        XCTAssertTrue(speaker.spoken.isEmpty)
    }

    func testStreamedSpeechFollowsTheMode() {
        var minimal = StreamedSpeech(request: "anlat", mode: .minimal)
        var said = 0
        for i in 1...10 { if minimal.accept("Bu \(i). cümle oldukça uzun bir cümle olsun.") != nil { said += 1 } }
        var detailed = StreamedSpeech(request: "anlat", mode: .detailed)
        var saidDetailed = 0
        for i in 1...10 { if detailed.accept("Bu \(i). cümle oldukça uzun bir cümle olsun.") != nil { saidDetailed += 1 } }
        XCTAssertLessThan(said, saidDetailed)
        var silent = StreamedSpeech(request: "anlat", mode: .silent)
        XCTAssertNil(silent.accept("Merhaba."))
    }

    func testPromptTellsTheModelTheMode() {
        let p = Persona.systemPrompt(userName: nil, now: Date(), timeZone: .current, spoken: true, voiceMode: .minimal)
        XCTAssertTrue(p.contains("Ses modu: Minimal"))
        let q = Persona.systemPrompt(userName: nil, now: Date(), timeZone: .current, spoken: false, voiceMode: .minimal)
        XCTAssertFalse(q.contains("Ses modu:"))
    }
}
