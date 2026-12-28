import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class M102RadioCommandTests: XCTestCase {
    private func p(_ s: String, active: Bool = false) -> RadioCommand? { RadioCommand.parse(s, active: active) }
    private func genre(_ s: String) -> String? { if case .genre(let g)? = p(s) { return g.title }; return nil }

    func testStationsAndGenres() {
        for s in ["haber kanalı aç", "Atlas, bana bir haber kanalı aç.", "haber kanalını aç", "haberleri dinleyelim", "haber aç", "haberleri aç", "Haber radyosu aç", "Atlas, radyoda haber aç", "radyodan haberleri aç"] { XCTAssertEqual(genre(s), "haber", s) }
        XCTAssertEqual(genre("radyoda caz bir şey aç"), "caz")
        XCTAssertEqual(genre("radyoda türkü çal"), "türkü")
        XCTAssertEqual(genre("spor kanalı aç"), "spor")
        XCTAssertNil(p("YouTube kanalı aç"))
        XCTAssertEqual(p("Kral FM aç"), .station("kral fm"))
        XCTAssertEqual(p("NTV radyoyu aç"), .station("ntv"))
        XCTAssertEqual(p("TRT Haber radyosunu aç"), .station("trt haber"))
        XCTAssertEqual(p("radyo Voyage aç"), .station("voyage"))
        XCTAssertEqual(p("radyoyu aç"), .resume)
    }

    func testControls() {
        XCTAssertEqual(p("radyoyu kapat"), .stop)
        XCTAssertEqual(p("sonraki radyo"), .next)
        XCTAssertEqual(p("başka radyo aç"), .next)
        XCTAssertEqual(p("önceki radyoya dön"), .previous)
        XCTAssertEqual(p("bu radyoyu favorilere ekle"), .favorite)
        XCTAssertEqual(p("favori radyolarım neler"), .favorites)
        XCTAssertEqual(p("favori radyomu aç"), .resume)
        XCTAssertEqual(p("müziği durdur", active: true), .stop)
        XCTAssertNil(p("müziği durdur"))
        XCTAssertEqual(p("bu ne çalıyor", active: true), .playing)
    }

    func testOtherRequestsAreLeftAlone() {
        for s in ["haberleri oku", "Tarkan aç", "Müslüm Gürses çal", "sesi aç", "bugün haberlerde ne var", "Safari'yi aç", "radyo nedir", "yeni sekme aç"] { XCTAssertNil(p(s), s) }
    }

    func testToolCallsAndRoutineStep() {
        XCTAssertEqual(RadioCommand.tool(["islem": "cal", "ad": "haber"]), .genre(RadioCommand.newsGenre))
        XCTAssertEqual(RadioCommand.tool(["islem": "cal", "ad": "Kral FM"]), .station("Kral FM"))
        XCTAssertNil(RadioCommand.tool(["islem": "sil"]))
        let routine = Routine.parse("Sabah: ses 30; radyo haber")
        XCTAssertEqual(routine?.steps.last, .radio("haber"))
        XCTAssertEqual(routine?.steps.last?.tool?.name, "radyo")
        XCTAssertTrue(ToolCatalog.names.contains("radyo"))
    }
}

final class M102DirectoryTests: XCTestCase {
    private func row(_ name: String, _ url: String, clicks: Int = 1, codec: String = "MP3") -> String {
        #"{"stationuuid":"d28420a4-eccf-47a2-ace1-088c7e7cb7e0","name":"\#(name)","url":"http://eski.example.com/x","url_resolved":"\#(url)","codec":"\#(codec)","clickcount":\#(clicks)}"#
    }

    func testFindPrefersTheExactNameAndAsksTurkeyFirst() async throws {
        let list = "[" + [row("Kral Pop", "http://a.example.com/1", clicks: 900), row("KRAL FM", "https://a.example.com/2", clicks: 5),
                          row("Kral FM 92.0", "https://a.example.com/3", clicks: 50)].joined(separator: ",") + "]"
        let transport = FakeTransport([(200, list)])
        let found = await RadioDirectory(transport: transport).find("kral fm")
        XCTAssertEqual(found?.map(\.name), ["Kral FM 92.0", "KRAL FM", "Kral Pop"])
        let url = try XCTUnwrap(transport.requests[0].url?.absoluteString)
        XCTAssertTrue(url.hasPrefix("https://all.api.radio-browser.info/json/stations/search?"))
        XCTAssertTrue(url.contains("countrycode=TR"))
        XCTAssertTrue(url.contains("name=kral"))
    }

    func testTurkishLettersAreAskedBothWays() async {
        let transport = FakeTransport([(200, "[]"), (200, "[" + row("CNN Turk Radyo", "https://a.example.com/1") + "]")])
        let found = await RadioDirectory(transport: transport).find("cnn türk")
        XCTAssertEqual(found?.count, 1)
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testUnreachableIsNotTheSameAsNothingFound() async {
        let down = await RadioDirectory(transport: FakeTransport(error: URLError(.notConnectedToInternet))).popular()
        XCTAssertNil(down)
        let empty = await RadioDirectory(transport: FakeTransport([(200, "[]"), (200, "[]")])).genre(RadioCommand.newsGenre)
        XCTAssertEqual(empty, [])
    }

    func testGenreIsSortedByListenersWithOneEntryEach() async {
        let a = "[" + row("X Haber", "https://a.example.com/1", clicks: 3) + "," + row("Y Haber", "https://a.example.com/2", clicks: 9) + "]"
        let b = "[" + row("Y Haber FM", "https://a.example.com/3", clicks: 2) + "]"
        let found = await RadioDirectory(transport: FakeTransport([(200, a), (200, b)])).genre(RadioCommand.newsGenre)
        XCTAssertEqual(found?.map(\.name), ["Y Haber", "X Haber"])
    }

    func testAddressesInTheHomeNetworkAndUnplayableSoundAreDropped() {
        for bad in ["http://127.0.0.1:5591/", "http://192.168.1.1/x", "http://10.0.0.2/a", "http://localhost/x", "file:///etc/passwd", "http://a:b@x.com/", "http://mac.local/x", ""] {
            XCTAssertFalse(RadioDirectory.isPublic(bad), bad)
        }
        XCTAssertTrue(RadioDirectory.isPublic("http://stream.example.com:8000/live"))
        XCTAssertTrue(RadioDirectory.isPublic("http://5.6.7.8:8000/live"))
        let ogg = try? JSONDecoder().decode(JSONValue.self, from: Data(row("A", "https://a.example.com/1", codec: "OGG").utf8))
        XCTAssertNil(ogg.flatMap(RadioDirectory.station))
    }

    func testFavorites() {
        let name = "radio-\(UUID().uuidString)", defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let shelf = RadioShelf(defaults: defaults), s = RadioStation(id: "1", name: "Kral FM", url: "https://a.example.com/1", clicks: 1)
        XCTAssertTrue(shelf.add(s).contains("eklendi"))
        XCTAssertTrue(shelf.add(s).contains("zaten"))
        shelf.last = s
        XCTAssertEqual(RadioShelf(defaults: defaults).favorites, [s])
        XCTAssertEqual(RadioShelf(defaults: defaults).last, s)
        XCTAssertTrue(shelf.remove(s).contains("çıkarıldı"))
        XCTAssertTrue(shelf.favorites.isEmpty)
        let other = RadioStation(id: "2", name: "NTV Radyo", url: "https://a.example.com/2", clicks: 9), news = RadioCommand.newsGenre
        XCTAssertEqual(shelf.order([other, s], for: news), [other, s])
        shelf.remember(s, for: news)
        XCTAssertEqual(shelf.order([other, s], for: news), [s, other])
        XCTAssertEqual(shelf.order([], for: news), [s])
        XCTAssertTrue(WakeNames.same("NTV Radyo", "ntv"))
    }
}
