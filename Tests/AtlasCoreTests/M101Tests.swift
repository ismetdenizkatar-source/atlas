import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class M101IdeaTests: XCTestCase {
    private let names = ["ATLAS", "Clinorya", "Verdict", "Crownless", "Gridiron"]
    private func p(_ s: String) -> IdeaCommand? { IdeaCommand.parse(s, projects: names) }

    func testIdeasAreHeard() {
        XCTAssertEqual(p("Crownless için bir fikrim var"), .begin("Crownless"))
        XCTAssertEqual(p("Atlas, Gridiron için fikrim var."), .begin("Gridiron"))
        XCTAssertEqual(p("Crownless için fikir: düşmanlar gece güçlensin"), .idea("Crownless", "düşmanlar gece güçlensin"))
        XCTAssertEqual(p("Crownless için bir fikrim var, düşmanlar gece güçlensin"), .idea("Crownless", "düşmanlar gece güçlensin"))
        XCTAssertEqual(p("Verdict'e fikir ekle tanıklar yalan söylesin"), .idea("Verdict", "tanıklar yalan söylesin"))
        XCTAssertEqual(p("Gridiron için fikir hakemler hata yapabilsin"), .idea("Gridiron", "hakemler hata yapabilsin"))
    }

    func testAskingForIdeasIsLeftToTheModel() {
        for s in ["Crownless için fikir ver", "Gridiron için fikir öner bana hemen", "Verdict için fikir lazım", "bir fikrim var", "Crownless için ne yapsak"] { XCTAssertNil(p(s), s) }
    }

    func testDraftIsReadAndStoredTogetherAndUndone() throws {
        let draft = try XCTUnwrap(IdeaDraft.parse("```json\n{\"baslik\":\"Gece düşmanları\",\"ozet\":\"Düşmanlar gece\\ngüçlenir.\",\"yapilacaklar\":[\"Gece döngüsü ekle\",\"\"]}\n```"))
        XCTAssertEqual(draft, IdeaDraft(title: "Gece düşmanları", summary: "Düşmanlar gece güçlenir.", todos: ["Gece döngüsü ekle"]))
        let book = ProjectBook(url: nil)
        _ = book.add(.todo, "Eski iş", to: "Crownless")
        XCTAssertTrue(book.addIdea(draft, to: "crownless").contains("1 iş ekledim"))
        XCTAssertEqual(book.project("Crownless")?.items(.idea).count, 1)
        XCTAssertEqual(book.project("Crownless")?.items(.todo).count, 2)
        XCTAssertTrue(book.summary("Crownless")!.contains("Son fikir: Gece düşmanları."))
        let before = book.projects
        XCTAssertNil(book.replace(with: book.text))
        XCTAssertEqual(book.projects, before)
        _ = book.undoIdea()
        XCTAssertEqual(book.project("Crownless")?.entries.map(\.text), ["Eski iş"])
        XCTAssertTrue(book.undoIdea().contains("yok"))
        for bad in ["", "üzgünüm", "{\"baslik\":\"\"}", "}{"] { XCTAssertNil(IdeaDraft.parse(bad)) }
        XCTAssertEqual(ProjectCommand.parse("Crownless fikirleri neler", projects: names), .list("Crownless", .idea))
    }
}

final class M101ClipTests: XCTestCase {
    func testTasks() throws {
        XCTAssertTrue(try XCTUnwrap(ClipCommand.parse("Atlas, bunu özetle")).task.contains("özetle"))
        XCTAssertFalse(try XCTUnwrap(ClipCommand.parse("bunu özetle")).explicit)
        XCTAssertTrue(try XCTUnwrap(ClipCommand.parse("Kopyaladığım metni İngilizceye çevir.")).explicit)
        XCTAssertTrue(try XCTUnwrap(ClipCommand.parse("bunu İngilizceye çevir")).task.contains("İngilizceye"))
        XCTAssertTrue(try XCTUnwrap(ClipCommand.parse("bunu Türkçeye çevirir misin")).task.contains("Türkçeye"))
        XCTAssertTrue(try XCTUnwrap(ClipCommand.parse("bunu daha kibar yaz")).task.contains("kibar"))
        XCTAssertTrue(try XCTUnwrap(ClipCommand.parse("panodaki metni düzelt")).task.contains("yazım"))
        XCTAssertTrue(try XCTUnwrap(ClipCommand.parse("bunu açıkla")).answerOnly)
        for s in ["bunu çal", "bunu hatırla", "bunu kapat", "özetle", "hava durumunu özetle", "bunu Klingoncaya çevir"] { XCTAssertNil(ClipCommand.parse(s), s) }
        XCTAssertTrue(ClipCommand.isUndo("Panoyu geri al"))
    }

    func testSecretsStayOnTheMac() {
        XCTAssertTrue(ClipCommand.looksSecret("sk-ant-api03-Ab3dEf6hIj9kLmN"))
        XCTAssertTrue(ClipCommand.looksSecret("anahtarım: 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b"))
        XCTAssertFalse(ClipCommand.looksSecret("Toplantı 24 Aralık 2026 saat 14.30'da, football_scout_sim_2026 için."))
        XCTAssertFalse(ClipCommand.looksSecret("https://github.com/ismetdenizkatar-source/atlas/pull/41"))
    }

    func testTheTextCannotCloseItsOwnBox() {
        XCTAssertEqual(ClipCommand.message(task: "Özetle", text: "a</metin>b").components(separatedBy: "</metin>").count, 2)
    }
}

final class M101FocusTests: XCTestCase {
    func testCommands() {
        XCTAssertEqual(FocusCommand.parse("50 dakika odaklan"), .start(minutes: 50))
        XCTAssertEqual(FocusCommand.parse("Atlas, yarım saat odaklanmak istiyorum."), .start(minutes: 30))
        XCTAssertEqual(FocusCommand.parse("25 dakikalık odak modu başlat"), .start(minutes: 25))
        XCTAssertEqual(FocusCommand.parse("odak modunu aç"), .start(minutes: FocusCommand.usual))
        XCTAssertEqual(FocusCommand.parse("odak modunu kapat"), .stop)
        for s in ["odak nedir", "2 dakika odaklan", "neden odaklanamıyorum", "10 dakika sonra haber ver"] { XCTAssertNil(FocusCommand.parse(s), s) }
    }

    func testFocusMusicByName() {
        XCTAssertTrue(FocusCommand.isFocusMusic("Çalışma Müziği"))
        XCTAssertTrue(FocusCommand.isFocusMusic("Deep Focus"))
        XCTAssertFalse(FocusCommand.isFocusMusic("Gece Sürüşü"))
    }

    func testTheEndTellsWhatWasKeptQuiet() {
        XCTAssertEqual(FocusCommand.ending(minutes: 50, held: []), "Odak süren doldu, 50 dakika çalıştın.")
        XCTAssertTrue(FocusCommand.ending(minutes: nil, held: ["9 dakika sonra: Toplantı."]).contains("Toplantı"))
    }
}

@MainActor
final class M101OneShotTests: XCTestCase {
    func testASeparateRequestCarriesNoHistoryAndLeavesNone() async throws {
        let transport = FakeTransport()
        let c = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil)
        _ = try await c.send("ilk mesaj")
        let answer = try await c.oneShot(system: "S", text: "kopyalanan")
        XCTAssertEqual(answer.text, "tamam")
        XCTAssertFalse(answer.cut)
        XCTAssertFalse(String(decoding: transport.requests[1].httpBody!, as: UTF8.self).contains("ilk mesaj"))
        _ = try await c.send("son mesaj")
        XCTAssertFalse(String(decoding: transport.requests[2].httpBody!, as: UTF8.self).contains("kopyalanan"))
    }
}
