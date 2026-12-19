import XCTest
@testable import AtlasCore

final class M6Tests: XCTestCase {
    func testEvidence() {
        XCTAssertFalse(M6.checked("[İşlem: muzik] Durdurdum.",request:"durdur",actions:[],links:[]).contains("Durdurdum"))
        XCTAssertFalse(M6.checked("8 derece.",request:"Hava nasıl?",actions:[],links:[]).contains("8"))
        XCTAssertEqual(M6.sources([["type":"web_search_tool_result","content":[["url":"https://example.com/weather"]]]]),["https://example.com/weather"])
        for bad in ["javascript:alert(1)","file:///etc","https://a@b.com","http://localhost","https://127.0.0.1"] {
            XCTAssertNil(M6.webURL(bad))
        }
    }
    func testMusic() {
        XCTAssertEqual(M6.mediaCommand("Atlas, durdur.",recent:true),"duraklat")
        XCTAssertNil(M6.mediaCommand("Durdur",recent:false))
        XCTAssertNil(M6.mediaCommand("Tuyo",recent:true))
        XCTAssertTrue(M6.tracksMatch("Judgment Day Stealth","Judgement Day — Stealth"))
        XCTAssertFalse(M6.tracksMatch("Tuyo","Hurt — Johnny Cash"))
        XCTAssertEqual(M6.playlist("Taç emojisi"),"👑")
        XCTAssertEqual(M6.playlist("Touch emoji"),"👑")
    }
    func testOptIn() {
        let key = UUID().uuidString
        let suite = UserDefaults(suiteName:key)!
        defer { suite.removePersistentDomain(forName:key) }
        let p = Preferences(suite)
        p.notes = "Kısa cevap"
        XCTAssertEqual(Preferences(suite).notes,p.notes)
        p.record("A")
        XCTAssertTrue(p.favorites.isEmpty)
        p.learnMusic = true
        p.record("B")
        XCTAssertEqual(p.favorites,["B"])
        p.learnMusic = false
        XCTAssertTrue(p.favorites.isEmpty)
    }
}

@MainActor
final class M6LoopTests: XCTestCase {
    func testFakeActionAndSources() async throws {
        let fake = FakeTransport([(200,endResponse("[İşlem: muzik → durdu] Durdurdum.")),
                                  (200,endResponse("Hava 12 derece."))])
        let c = Conversation(client:ClaudeClient(apiKey:"k",transport:fake),userName:nil,tools:FakeExecutor())
        let pause = try await c.send("Durdur")
        XCTAssertFalse(pause.contains("Durdurdum"))
        let weather = try await c.send("Hava nasıl?")
        XCTAssertFalse(weather.contains("12"))
    }

    func testImageUsedOnlyInTurn() async throws {
        let fake = FakeTransport([(200,toolUseResponse([("a","ekran")])), (200,endResponse("Gördüm."))])
        let executor = FakeExecutor()
        executor.outcome = .ok("özel-pencere")
        executor.outcome.jpeg = Data([1,2,3])
        let c = Conversation(client:ClaudeClient(apiKey:"k",transport:fake),userName:nil,tools:executor)
        _ = try await c.send("Ekrana bak")
        let body = try XCTUnwrap(fake.requests.last?.httpBody)
        XCTAssertTrue(String(decoding:body,as:UTF8.self).contains("AQID"))
        XCTAssertFalse(c.history.contains { $0.text.contains("özel-pencere") || $0.text.contains("AQID") })
    }
}

extension M6Tests {
    func testYouTubeActivePageAndFollowUp() {
        XCTAssertEqual(M6.videoCommand("Videoyu başlatabilirsin bu arada."), "oynat")
        XCTAssertEqual(M6.videoCommand("Atlas, videoyu duraklat."), "duraklat")
        XCTAssertNil(M6.videoCommand("Videoyu başlatma."))
        for query in ["Santis%20Rastafari", "Santis+Rastafari"] {
            XCTAssertEqual(M6.youtubePage("https://www.youtube.com/results?search_query=" + query + "&sp=abc"), .results("Santis Rastafari"))
        }
        XCTAssertEqual(M6.youtubePage("https://www.youtube.com/watch?t=2&v=abc-5678_01"), .video("abc-5678_01"))
        for invalid in ["https://www.youtube.com.evil.test/watch?v=abc-5678_01", "https://www.youtube.com/watch?v=short", "https://youtube.com:8080/results?search_query=abc", "https://youtube.com/watch?v=abc%22%205678_01"] {
            XCTAssertNil(M6.youtubePage(invalid))
        }
    }
}

extension M6Tests {
    func testNamedMusicUsesCatalog() {
        XCTAssertEqual(M6.directSong("Santis'den Rastafari açar mısın?"),"Santis Rastafari")
        XCTAssertEqual(M6.directSong("Adela Love Song açar mısın?"),"Adela Love Song")
        XCTAssertEqual(M6.directSong("Müzik uygulaması üzerinden Adele Love Song açar mısın?"),"Adele Love Song")
        XCTAssertEqual(M6.directSong("Atlas, Tuyo çal."),"Tuyo")
        XCTAssertNil(M6.directSong("Brave üzerinden YouTube'da Hurt çal"))
        XCTAssertNil(M6.directSong("Müzik uygulamasını açar mısın?"))
        XCTAssertEqual(M6.musicSearch("A&B + Şarkı")?.absoluteString,"music://music.apple.com/search?term=A%26B%20%2B%20%C5%9Eark%C4%B1")
    }

    func testOnlySuccessWithNoMatchFallsBackToVideo() {
        let result = Data(#"{"resultCount":1,"results":[{"trackId":12345,"trackName":"Lovesong","artistName":"Adele","trackViewUrl":"https://music.apple.com/tr/album/lovesong/12345"}]}"#.utf8)
        XCTAssertEqual(M6.catalogResult(result,status:200,query:"Adele Love Song"), .track("Lovesong","Adele",URL(string:"music://music.apple.com/tr/song/12345?app=music&play=1")!))
        XCTAssertEqual(M6.catalogResult(result,status:200,query:"Santis Rastafari"), .missing)
        let empty = Data(#"{"resultCount":0,"results":[]}"#.utf8)
        XCTAssertEqual(M6.catalogResult(empty,status:200,query:"Tuyo"), .missing)
        XCTAssertEqual(M6.catalogResult(empty,status:429,query:"Tuyo"), .unknown)
        XCTAssertEqual(M6.catalogResult(Data(),status:200,query:"Tuyo"), .unknown)
    }

    func testPreserveManualLevel() {
        let volume = TemporaryMusicVolume(original:80)
        XCTAssertEqual(volume?.lowered,16)
        XCTAssertNil(volume?.restore(current:47))
        XCTAssertEqual(volume?.restore(current:16),80)
        XCTAssertNil(TemporaryMusicVolume(original:0))
    }
}

extension M6Tests {
    func testAppleMusicSpellingAndSplitRequests() {
        // Keep the original name until there is evidence from Apple.
        XCTAssertEqual(M6.directSong("Atlas bana Apple Music üzerinden... ...Saintiz Rastafari açar mısın?"),"Saintiz Rastafari")
        XCTAssertEqual(M6.directSong("Apple Music üzerinden Santis Rastafari."),"Santis Rastafari")
        XCTAssertNil(M6.directSong("Nasılsın?"))
        XCTAssertNil(M6.musicSearch("Hurt\n"))
        XCTAssertNil(M6.unfinishedArtist("Apple Music üzerinden... Adele Lovesong çal."))
        for reply in ["Boş ver.", "Atlas, mikrofonu kapat.", "YouTube aç", "Hava nasıl?", "İptal", "Kalsın", "Hayır vazgeçtim."] {
            XCTAssertNil(M6.continuedSong(artist:"Adele",reply:reply))
        }
        XCTAssertEqual(M6.continuedSong(artist:"Adele",reply:"Love Song."),"Adele Love Song")
        let fixture = Data(#"{"resultCount":2,"results":[{"trackName":"Rastafari","artistName":"DronGo"},{"trackName":"Rastafari","artistName":"Santiz","trackId":1821506881,"trackViewUrl":"https://music.apple.com/tr/song/1821506881"}]}"#.utf8)
        guard case .track("Rastafari","Santiz",_) = M6.catalogResult(fixture,status:200,query:"Santis Rastafari") else {
            return XCTFail("Wrong artist or fallback")
        }
    }
}

@MainActor
private final class MusicSession: ToolExecutor, SessionContext, MusicAccessStatus {
    var accessibilityTrusted = false
    var options: [SongOption] = []
    var calls: [(String, JSONValue)] = []
    var context: String { "" }
    func beginTurn() {}
    func endTurn() {}
    func run(_ name: String, input: JSONValue) async -> ToolOutcome {
        calls.append((name,input))
        var result = ToolOutcome.ok("Arama gönderildi.")
        result.songOptions = options
        options = []
        return result
    }
}

extension M6LoopTests {
    func testArtistAndTitleInTwoVoiceTurns() async throws {
        let fake = FakeTransport([(200,endResponse("Bekliyorum.")),(200,endResponse("Tamam."))])
        let session = MusicSession()
        let c = Conversation(client:ClaudeClient(apiKey:"k",transport:fake),userName:nil,tools:session)
        let first = try await c.send("Atlas bana Apple Music üzerinden... ...Saintiz...",spoken:true)
        XCTAssertEqual(first,"Hangi şarkısını açayım?")
        XCTAssertTrue(session.calls.isEmpty)
        _ = try await c.send("Rastafari",spoken:true)
        XCTAssertEqual(session.calls.map(\.0),["muzik"])
        XCTAssertEqual(session.calls.first?.1["sorgu"]?.stringValue,"Saintiz Rastafari")
        XCTAssertTrue(fake.requests.isEmpty)
        _ = try await c.send("Apple Music üzerinden Adele…",spoken:true)
        c.cancelPending()
        _ = try await c.send("Hurt",spoken:true)
        XCTAssertEqual(session.calls.count,1)
    }
}

extension M6LoopTests {
    func testSongChoiceOnlyAppliesToNextTurn() async throws {
        let fake = FakeTransport([(200,endResponse("Tamam."))])
        let session = MusicSession()
        let c = Conversation(client:ClaudeClient(apiKey:"k",transport:fake),userName:nil,tools:session)
        let options = [SongOption(title:"Signal",artist:"Echo"),SongOption(title:"Signal",artist:"Delta")]
        session.options = options
        _ = try await c.send("Signal çal",spoken:true)
        _ = try await c.send("İkincisi.",spoken:true)
        XCTAssertEqual(session.calls.map { $0.1["sorgu"]?.stringValue }, ["Signal","Delta Signal"])
        session.options = options
        _ = try await c.send("Signal çal")
        _ = try await c.send("Hayır.")
        XCTAssertEqual(session.calls.count,3)
        XCTAssertTrue(fake.requests.isEmpty)
        _ = try await c.send("İkincisi.")
        XCTAssertEqual(session.calls.count,3)
        XCTAssertEqual(fake.requests.count,1)
    }
}

extension M6LoopTests {
    func testTypedCorrectionPlayThenArtistOutsideOptions() async throws {
        let fake = FakeTransport([(200,endResponse("Bir şey mi açmamı istiyorsun?"))])
        let session = MusicSession()
        let c = Conversation(client:ClaudeClient(apiKey:"k",transport:fake),userName:nil,tools:session)
        _ = try await c.send("santiz rasatafi")
        let prompt = try await c.send("rastafari")
        XCTAssertTrue(prompt.lowercased().contains("santiz"))
        XCTAssertTrue(prompt.lowercased().contains("rastafari"))
        XCTAssertTrue(session.calls.isEmpty)
        session.options = ["Alien8ed","Alpha & Omega","Andrew Tosh"].map { SongOption(title:"Rastafari",artist:$0) }
        _ = try await c.send("bana açar mısın şarkıyı")
        _ = try await c.send("santiz")
        XCTAssertEqual(session.calls.map { $0.1["sorgu"]?.stringValue?.lowercased() }, ["santiz rastafari","santiz rastafari"])
        XCTAssertEqual(session.calls.map(\.0),["muzik","muzik"])
        let denied = try await c.send("açık izinin")
        XCTAssertTrue(denied.contains("bu kopya"))
        session.accessibilityTrusted = true
        let allowed = try await c.send("Erişilebilirlik iznin açık mı?")
        XCTAssertTrue(allowed.contains("Erişilebilirlik izni veriyor"))
        XCTAssertEqual(fake.requests.count,1)
    }

    func testUnlistedArtistWithNoPriorArtistAndNoModel() async throws {
        let fake = FakeTransport()
        let session = MusicSession()
        let c = Conversation(client:ClaudeClient(apiKey:"k",transport:fake),userName:nil,tools:session)
        session.options = ["A","B","C"].map { SongOption(title:"Hurt",artist:$0) }
        _ = try await c.send("Hurt çal",spoken:true)
        _ = try await c.send("Johnny Cash",spoken:true)
        XCTAssertEqual(session.calls.last?.1["sorgu"]?.stringValue,"Johnny Cash Hurt")
        XCTAssertTrue(fake.requests.isEmpty)
    }
}
