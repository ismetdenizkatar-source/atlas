import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import AtlasCore

final class M92ProjectTests: XCTestCase {
    private var url: URL!
    override func setUp() { url = FileManager.default.temporaryDirectory.appendingPathComponent("projects-\(UUID().uuidString).json") }
    override func tearDown() { try? FileManager.default.removeItem(at: url) }

    func testEachProjectKeepsItsOwnRecords() {
        let book = ProjectBook(url: url)
        XCTAssertEqual(book.add(.todo, "Yeni harita çiz", to: "gridiron"), "Gridiron için yapılacak ekledim: Yeni harita çiz")
        _ = book.add(.todo, "Menü müziği", to: "Gridiron")
        _ = book.add(.decision, "Tek oyunculu kalacak", to: "Gridiron")
        let again = ProjectBook(url: url)
        let summary = again.summary("Gridiron")!
        XCTAssertTrue(summary.contains("2 açık iş var: Yeni harita çiz; Menü müziği."), summary)
        XCTAssertTrue(summary.contains("Son karar: Tek oyunculu kalacak."))
        XCTAssertTrue(again.summary("Verdict")!.contains("henüz kayıt yok"))
        XCTAssertNotNil(again.finish("haritayı", in: "Gridiron"))
        XCTAssertNil(again.finish("olmayan iş", in: "Gridiron"))
        XCTAssertEqual(again.project("Gridiron")?.items(.todo).count, 1)
    }

    func testContextOnlyForTheNamedProject() {
        let book = ProjectBook(url: nil)
        _ = book.add(.note, "Kart dengesi", to: "Crownless")
        XCTAssertTrue(book.context(for: "Crownless'a yeni bir düşman düşün")!.contains("Kart dengesi"))
        XCTAssertNil(book.context(for: "hava nasıl"))
        XCTAssertNil(book.context(for: "Crownless mı Gridiron mı"))
    }

    func testSecretsAreRefusedAndTextRoundTrips() {
        let book = ProjectBook(url: nil)
        XCTAssertTrue(book.add(.note, "şifre 1234", to: "Verdict").contains("saklamıyorum"))
        _ = book.add(.done, "Logo: son hâli", to: "Verdict")
        let before = book.projects
        XCTAssertNil(book.replace(with: book.text))
        XCTAssertEqual(book.projects, before)
        XCTAssertEqual(book.replace(with: "[A oyunu]\nsaçma satır"), "saçma satır")
        XCTAssertEqual(book.projects, before)
        XCTAssertEqual(book.replace(with: "[A oyunu]\ndepo: kötü depo"), "depo: kötü depo")
    }
}

final class M92CommandTests: XCTestCase {
    private let names = ["ATLAS", "Clinorya", "Verdict", "Crownless", "Gridiron"]
    private func p(_ s: String) -> ProjectCommand? { ProjectCommand.parse(s, projects: names) }

    func testCommands() {
        XCTAssertEqual(p("Gridiron'da nerede kalmıştım?"), .status("Gridiron"))
        XCTAssertEqual(p("Atlas, Gridiron projesinde ne kaldı"), .status("Gridiron"))
        XCTAssertEqual(p("Crownless için karar ekle: harita küçük olacak"), .add("Crownless", .decision, "harita küçük olacak"))
        XCTAssertEqual(p("Verdict'e yapılacak ekle yeni kapak"), .add("Verdict", .todo, "yeni kapak"))
        XCTAssertEqual(p("Gridiron yapılacaklar neler"), .list("Gridiron", .todo))
        XCTAssertEqual(p("Gridiron'da menü müziği bitti"), .finish("Gridiron", "menü müziği"))
        XCTAssertEqual(p("Son derleme geçti mi?"), .build(nil))
        XCTAssertEqual(p("Crownless derlemesi geçti mi"), .build("Crownless"))
        XCTAssertEqual(p("Crownless son değişiklikler neler"), .changes("Crownless"))
        XCTAssertEqual(p("yeni proje ekle Uzay Oyunu"), .create("Uzay Oyunu"))
        XCTAssertEqual(p("projelerim neler"), .overview)
    }

    func testOtherSentencesGoToTheModel() {
        for s in ["Gridiron için not alma uygulaması öner", "Gridiron için yeni takım adı bul", "yeni bir proje fikri ver", "hava ne durumda", "Crownless ne demek"] {
            XCTAssertNil(p(s), s)
        }
    }
}

final class M92GitHubTests: XCTestCase {
    private func run(_ id: Int, _ conclusion: String?, branch: String = "main", at: Double = 0) -> BuildRun {
        BuildRun(id: id, name: "derleme", title: "Değişiklik", branch: branch, status: conclusion == nil ? "in_progress" : "completed",
                 conclusion: conclusion, created: Date(timeIntervalSince1970: at))
    }

    func testRunsAreReadAndTheKeyOnlyGoesToGitHub() async throws {
        let body = #"{"workflow_runs":[{"id":7,"name":"build","display_title":"Harita","head_branch":"main","status":"completed","conclusion":"failure","created_at":"2026-12-24T10:00:00Z"}]}"#
        let transport = FakeTransport([(200, body), (404, "{}"), (401, "{}")])
        let hub = GitHub(transport: transport, key: { "gizli" })
        let runs = try await hub.runs("a/b")
        XCTAssertEqual(runs.first?.failed, true)
        XCTAssertEqual(transport.requests[0].url?.host, "api.github.com")
        XCTAssertEqual(transport.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer gizli")
        XCTAssertFalse(transport.requests[0].url!.absoluteString.contains("gizli"))
        do { _ = try await hub.runs("a/b"); XCTFail() } catch { XCTAssertEqual(error as? GitHub.Failure, .notFound) }
        do { _ = try await hub.runs("a/b"); XCTFail() } catch { XCTAssertEqual(error as? GitHub.Failure, .badKey) }
        do { _ = try await hub.runs("../../x"); XCTFail() } catch { XCTAssertEqual(transport.requests.count, 3) }
    }

    func testSentences() {
        let now = Date(timeIntervalSince1970: 7200)
        XCTAssertEqual(GitHub.sentence([run(1, "success", at: 0), run(2, "failure", at: 3600)], project: "ATLAS", now: now),
                       "ATLAS: son derleme başarısız oldu (1 saat önce): Değişiklik.")
        XCTAssertTrue(GitHub.sentence([run(3, nil, at: 7000)], project: "X", now: now).contains("sürüyor"))
        XCTAssertTrue(GitHub.sentence([BuildRun](), project: "X", now: now).contains("kaydı yok"))
    }

    func testOnlyNewFailuresOnMainAreNews() {
        XCTAssertNil(GitHub.news([run(5, "failure")], lastSeen: nil).failure)
        XCTAssertEqual(GitHub.news([run(5, "failure")], lastSeen: nil).lastSeen, 5)
        XCTAssertEqual(GitHub.news([run(6, "failure"), run(5, "failure")], lastSeen: 5).failure?.id, 6)
        XCTAssertNil(GitHub.news([run(6, "failure")], lastSeen: 6).failure)
        XCTAssertNil(GitHub.news([run(9, "failure", branch: "deneme"), run(8, "success"), run(10, "cancelled")], lastSeen: 6).failure)
    }

    func testRepoMatchedByProjectName() {
        XCTAssertEqual(GitHub.match("Crownless", in: ["a/Crownless", "a/bruper-labs"]), "a/Crownless")
        XCTAssertNil(GitHub.match("Verdict", in: ["a/Crownless"]))
        XCTAssertTrue(GitHub.isRepo("ismetdenizkatar-source/atlas"))
        XCTAssertFalse(GitHub.isRepo("a/b/c"))
    }
}

@MainActor
final class M92ConversationTests: XCTestCase {
    func testProjectNotesReachTheModelOnlyOutsidePrivateMode() async throws {
        let transport = FakeTransport()
        let c = Conversation(client: ClaudeClient(apiKey: "k", transport: transport), userName: nil)
        c.extraContext = { $0.contains("Gridiron") ? "PROJE-KAYDI" : nil }
        _ = try await c.send("Gridiron için fikir ver")
        XCTAssertTrue(String(decoding: transport.requests[0].httpBody!, as: UTF8.self).contains("PROJE-KAYDI"))
        c.privateMode = true
        _ = try await c.send("Gridiron için fikir ver")
        XCTAssertFalse(String(decoding: transport.requests[1].httpBody!, as: UTF8.self).contains("PROJE-KAYDI"))
    }
}
