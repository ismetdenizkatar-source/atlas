import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class M104LookTests: XCTestCase {
    func testRequests() {
        XCTAssertEqual(LookCommand.question("Atlas, buna bak."), "")
        XCTAssertEqual(LookCommand.question("ekrana bakar mısın"), "")
        XCTAssertEqual(LookCommand.question("Ekrana bak, karakter neden düşmüyor?"), "karakter neden düşmüyor")
        XCTAssertNotNil(LookCommand.question("bu hata ne demek"))
        XCTAssertNotNil(LookCommand.question("ekranda ne yazıyor"))
        for s in ["takvime bak", "havaya bak", "hata yaptım", "buna bakma", "ekranı kapat"] { XCTAssertNil(LookCommand.question(s), s) }
    }
}

final class M104TVTests: XCTestCase {
    func testChannels() {
        XCTAssertEqual(TVCommand.parse("NTV'yi aç"), .channel("ntv"))
        XCTAssertEqual(TVCommand.parse("Atlas, TRT Haber'i açar mısın?"), .channel("trt haber"))
        XCTAssertEqual(TVCommand.parse("Halk TV canlı yayınını aç"), .channel("halk tv"))
        XCTAssertEqual(TVCommand.parse("televizyonu aç"), .last)
        XCTAssertEqual(TVCommand.parse("canlı haber aç"), .news)
        XCTAssertEqual(TVCommand.parse("televizyonu kapat"), .stop)
        XCTAssertEqual(TVCommand.parse("Bloomberg televizyonunu aç"), .channel("bloomberg"))
    }

    func testRadioAndAppsAreLeftAlone() {
        for s in ["haber kanalı aç", "NTV radyoyu aç", "Kral FM aç", "Safari'yi aç", "radyoyu aç", "sesi aç", "ntv nedir"] { XCTAssertNil(TVCommand.parse(s), s) }
    }

    func testOnlyTheChannelItselfIsPicked() throws {
        let list = TVCommand.read("AAAAAAAAAA1\tHaber İzle 7/24\nAAAAAAAAAA2\tNTV\nkisa\tNTV\nAAAAAAAAAA3\tCNN TÜRK")
        XCTAssertEqual(list.count, 3)
        XCTAssertEqual(TVCommand.pick(list, for: "ntv")?.id, "AAAAAAAAAA2")
        XCTAssertEqual(TVCommand.pick(list, for: "cnn türk")?.id, "AAAAAAAAAA3")
        XCTAssertNil(TVCommand.pick(list, for: "trt haber"))
        let url = try XCTUnwrap(TVCommand.search("cnn türk"))
        XCTAssertEqual(M6.youtubePage(url), .results("cnn türk canlı yayın"))
    }
}

final class M104DiscussionTests: XCTestCase {
    private let names = ["ATLAS", "Crownless", "Gridiron"]

    func testStartAndEnd() {
        XCTAssertEqual(Discussion.start("Crownless'ı tartışalım", projects: names), "Crownless")
        XCTAssertEqual(Discussion.start("Atlas, Gridiron'ın sezon modunu tartışalım.", projects: names), "Gridiron")
        XCTAssertEqual(Discussion.start("Crownless hakkında beyin fırtınası yapalım", projects: names), "Crownless")
        for s in ["bunu tartışalım", "Crownless ne durumda", "Crownless'ı aç"] { XCTAssertNil(Discussion.start(s, projects: names), s) }
        XCTAssertTrue(Discussion.isEnd("Tartışmayı bitir."))
        XCTAssertFalse(Discussion.isEnd("bu kısmı bitir"))
    }

    func testResultsAreStoredAndUndoneTogether() throws {
        let results = try XCTUnwrap(Discussion.results(#"{"kararlar":["Tek oyunculu kalacak"],"yapilacaklar":["Prototip yap",""],"notlar":["Süre belirsiz"]}"#))
        XCTAssertEqual(results.map(\.kind), [.decision, .todo, .note])
        let book = ProjectBook(url: nil)
        _ = book.add(.note, "Eski", to: "Crownless")
        XCTAssertTrue(book.addAll(results, to: "Crownless").contains("Kararlar: Tek oyunculu kalacak."))
        XCTAssertTrue(book.records("Crownless")!.contains("Prototip yap"))
        XCTAssertTrue(IdeaCommand.isUndo("kararları geri al"))
        _ = book.undoIdea()
        XCTAssertEqual(book.project("Crownless")?.entries.map(\.text), ["Eski"])
        XCTAssertNil(Discussion.results("olmadı"))
        XCTAssertNil(Discussion.results("{\"baska\":1}"))
        XCTAssertTrue(book.addAll([], to: "Crownless").contains("çıkmadı"))
    }

    func testTranscriptStaysBounded() {
        var talk = Discussion(project: "Crownless")
        XCTAssertTrue(talk.isEmpty)
        for i in 0..<60 { talk.add(user: "\(i) " + String(repeating: "a", count: 800), reply: String(repeating: "b", count: 800)) }
        XCTAssertLessThan(talk.transcript.count, 25_000)
        XCTAssertTrue(talk.transcript.contains("59 aaa"))
        XCTAssertFalse(talk.transcript.contains("Kullanıcı: 0 aaa"))
    }
}

@MainActor
final class M104ConversationTests: XCTestCase {
    func testLookSendsOnlyThePictureAndTheAnswerIsRemembered() async throws {
        let transport = FakeTransport()
        let c = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil)
        var seen: [String] = []
        c.onExchange = { user, _ in seen.append(user) }
        _ = try await c.send("eski mesaj")
        let answer = try await c.look(system: "S", question: "ne sorun var", jpeg: Data([1, 2, 3]))
        c.keep(user: "buna bak", reply: answer)
        let body = String(decoding: transport.requests[1].httpBody!, as: UTF8.self)
        XCTAssertTrue(body.contains("AQID"))
        XCTAssertTrue(body.contains(Conversation.expertModel))
        XCTAssertFalse(body.contains("eski mesaj"))
        _ = try await c.send("peki nasıl düzeltirim")
        XCTAssertTrue(String(decoding: transport.requests[2].httpBody!, as: UTF8.self).contains("buna bak"))
        XCTAssertEqual(seen, ["eski mesaj", "peki nasıl düzeltirim"])
    }
}
