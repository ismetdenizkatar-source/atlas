import XCTest
@testable import AtlasCore

final class LocalToolTests: XCTestCase {
    private let apps = [
        AppCandidate(name: "Takvim", path: "/System/Applications/Calendar.app"),
        AppCandidate(name: "Notlar", path: "/System/Applications/Notes.app"),
        AppCandidate(name: "Notlar Plus", path: "/Applications/Notlar Plus.app"),
        AppCandidate(name: "Spotify", path: "/Applications/Spotify.app"),
        AppCandidate(name: "Visual Studio Code", path: "/Applications/Visual Studio Code.app"),
    ]

    func testAppMatcherTurkishAndFiller() {
        XCTAssertEqual(AppMatcher.best("Takvim uygulamasını aç", among: apps)?.name, "Takvim")
        XCTAssertEqual(AppMatcher.best("TAKVİM", among: apps)?.name, "Takvim")
        XCTAssertEqual(AppMatcher.best("Spotify'ı", among: apps)?.name, "Spotify")
        XCTAssertEqual(AppMatcher.best("vs code", among: apps + [AppCandidate(name: "Code", path: "/x/Code.app")])?.name, "Code")
        XCTAssertEqual(AppMatcher.best("visual studio", among: apps)?.name, "Visual Studio Code")
    }

    func testAppMatcherPrefersExact() {
        XCTAssertEqual(AppMatcher.best("notlar", among: apps)?.name, "Notlar")
    }

    func testAppMatcherNone() {
        XCTAssertNil(AppMatcher.best("photoshop", among: apps))
        XCTAssertNil(AppMatcher.best("  ", among: apps))
    }

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("atlas-\(UUID().uuidString)/notes.json")
    }

    func testNotesAddSearchNewestFirst() throws {
        var t = Date(timeIntervalSince1970: 1000)
        let store = NoteStore(url: tempURL(), now: { t })
        _ = try store.add("sunumu kontrol et")
        t += 10
        _ = try store.add("süt al")
        t += 10
        _ = try store.add("Sunum slaytlarını gönder")
        XCTAssertEqual(store.search("sunum").map(\.text), ["Sunum slaytlarını gönder", "sunumu kontrol et"])
        XCTAssertEqual(store.search(nil).first?.text, "Sunum slaytlarını gönder")
        XCTAssertThrowsError(try store.add("   "))
        let reopened = NoteStore(url: store.url)
        XCTAssertEqual(reopened.count, 3)
    }

    func testNotesCorruptFileKeptAsBak() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("bozuk{".utf8).write(to: url)
        let store = NoteStore(url: url)
        XCTAssertEqual(store.count, 0)
        XCTAssertEqual(try String(contentsOf: url.appendingPathExtension("bak"), encoding: .utf8), "bozuk{")
        _ = try store.add("yeni")
        XCTAssertEqual(NoteStore(url: url).count, 1)
    }

    func testNotesLimit500() throws {
        let store = NoteStore(url: tempURL())
        for i in 0..<505 { _ = try store.add("not \(i)") }
        XCTAssertEqual(store.count, 500)
        XCTAssertEqual(store.search("not 0").count, 0)
        XCTAssertEqual(store.search(nil).first?.text, "not 504")
    }

    func testTimerStartStatusCancel() {
        var t = Date(timeIntervalSince1970: 0)
        let book = TimerBook(now: { t })
        XCTAssertTrue(book.status().contains("yok"))
        XCTAssertTrue(book.start(minutes: 25, label: "odak").contains("25 dakika"))
        t += 60
        let status = book.status()
        XCTAssertTrue(status.contains("24") && status.contains("kaldı"), status)
        XCTAssertEqual(book.deadline, Date(timeIntervalSince1970: 1500))
        XCTAssertTrue(book.cancel().contains("iptal"))
        XCTAssertNil(book.deadline)
    }

    func testFileSafety() {
        XCTAssertFalse(FileSafety.mayOpen(path: "/Users/d/Desktop/deneme.command", isExecutable: false))
        XCTAssertFalse(FileSafety.mayOpen(path: "/Users/d/Desktop/Kur.APP", isExecutable: false))
        XCTAssertFalse(FileSafety.mayOpen(path: "/Users/d/a.sh", isExecutable: false))
        XCTAssertFalse(FileSafety.mayOpen(path: "/Users/d/program", isExecutable: true))
        XCTAssertTrue(FileSafety.mayOpen(path: "/Users/d/Rapor.pdf", isExecutable: false))
    }

    func testToolArgsRange() {
        let input: JSONValue = ["yuzde": 150, "dakika": 25, "ad": "  Safari ", "ac": true, "bos": "  "]
        XCTAssertNil(ToolArgs.int(input, "yuzde", range: 0...100))
        XCTAssertEqual(ToolArgs.int(input, "dakika", range: 1...240), 25)
        XCTAssertEqual(ToolArgs.string(input, "ad"), "Safari")
        XCTAssertNil(ToolArgs.string(input, "bos"))
        XCTAssertEqual(ToolArgs.bool(input, "ac"), true)
        XCTAssertNil(ToolArgs.string(input, "yok"))
    }
}

final class MusicToolTests: XCTestCase {
    func testMusicToolAcceptsQuery() {
        let tools = ToolCatalog.definitions(timeZone: .current, includeExpert: false)
        let music = tools.first { $0["name"]?.stringValue == "muzik" }
        XCTAssertNotNil(music?["input_schema"]?["properties"]?["sorgu"])
    }

    func testAppleScriptEscaping() {
        XCTAssertEqual(ToolArgs.appleScriptString(#"Don't "Stop" \ me"#), #""Don't \"Stop\" \\ me""#)
    }
}
