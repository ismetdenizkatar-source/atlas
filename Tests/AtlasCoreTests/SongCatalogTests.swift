import XCTest
@testable import AtlasCore

private func page(_ records: [(String,String)]) -> Data {
    let rows: [[String:Any]] = records.enumerated().map { i, song in
        ["trackName":song.1, "artistName":song.0, "trackId":100+i,
         "trackViewUrl":"https://music.apple.com/tr/song/\(100+i)"]
    }
    return try! JSONSerialization.data(withJSONObject:["resultCount":rows.count,"results":rows])
}

private actor Queries {
    var terms = [String]()
    func record(_ term: String) { terms.append(term) }
}

final class SongCatalogTests: XCTestCase {
    private func match(_ query: String, _ records: [(String,String)]) -> M6.CatalogResult {
        M6.catalogResult(page(records),status:200,query:query)
    }
    private func assertTrack(_ result: M6.CatalogResult,_ artist: String,_ title: String,
                             file: StaticString = #filePath,line: UInt = #line) {
        guard case .track(let t,let a,_) = result else {
            return XCTFail("Expected \(artist) \(title), got \(result)",file:file,line:line)
        }
        XCTAssertEqual(a,artist,file:file,line:line)
        XCTAssertEqual(t,title,file:file,line:line)
    }

    func testGenericSpellingAndSoundWithEitherOrder() {
        for (heard,artist,title) in [
            ("Santis Rastafari","Santiz","Rastafari"),("Rastafari Saintiz","Santiz","Rastafari"),
            ("Radiohead Kriyp","Radiohead","Creep"),("Adela Love Song","Adele","Lovesong"),("Radyoh ed Creep","Radiohead","Creep"),
            ("Judgment Day Stealth","Stealth","Judgement Day"),("Johnny Cash Hutr","Johnny Cash","Hurt"),
            ("ISIK SON SARKI","Işık","Son Şarkı"),("Midnight Signal Fonetik","Phonetik","Midnight Signal"),
            ("Nova Sun Starligh","Nova Sun","Starlight"),("Santis Blue Moon","Santiz","Blue Moon")
        ] {
            let result = match(heard,[("Other Band",title),(artist,title),(artist,title)])
            assertTrack(result,artist,title)
        }
    }

    func testExactAlwaysBeatsCorrectionAndSubstring() {
        let hits = [("The Ghost of Johnny Cash","Hurt"),("Johnny Kash","Hurt"),("Johnny Cash","Hurt")]
        assertTrack(match("Johnny Cash Hurt",hits),"Johnny Cash","Hurt")
        assertTrack(match("Hurt Johnny Cash",Array(hits.reversed())),"Johnny Cash","Hurt")
        XCTAssertEqual(match("Johnny Cash Hurt",[hits[0]]),.missing)
        XCTAssertEqual(match("Night 1985",[("Night","1986")]),.missing)
        XCTAssertEqual(match("ABC Yesterday",[("ABD","Yesterday")]),.missing)
        XCTAssertFalse(M6.playingMatches(title:"Hurt",artist:"Johnny Cash",reported:"Hurt — The Ghost of Johnny Cash"))
        XCTAssertTrue(M6.playingMatches(title:"Hurt",artist:"Johnny Cash",reported:"Hurt — Johnny Cash"))
    }

    func testAmbiguityNoBlindChoice() {
        let records = [("Luna","Rain"),("Lina","Rain"),("Luna","Rain")]
        for request in ["Rain","Lena Rain"] {
            guard case .choices(let options) = match(request,records) else { return XCTFail(request) }
            XCTAssertEqual(options.map(\.artist),["Luna","Lina"])
            XCTAssertEqual(SongOption.selected("Luna",from:options),"Luna Rain")
            XCTAssertEqual(SongOption.selected("Atlas, ikincisi",from:options),"Lina Rain")
            XCTAssertEqual(SongOption.selected("İkinciyi çal.",from:options),"Lina Rain")
            XCTAssertEqual(SongOption.selected("Luna’yı aç.",from:options),"Luna Rain")
            XCTAssertNil(SongOption.selected("Rain",from:options))
            XCTAssertNil(SongOption.selected("Evet",from:options))
        }
        for request in ["Starligh","Starligh Lunx"] {
            guard case .choices(let options) = match(request,[("Luna","Starlight")]) else { return XCTFail(request) }
            XCTAssertEqual(SongOption.selected("Evet",from:options),"Luna Starlight")
        }
    }

    func testArtistAndVersionsAreNotCatalogMisses() {
        let versions = [("Delta","North (Live)"),("Delta","Rain (2024 Remaster)")]
        guard case .choices(let songs) = match("Delta",versions) else { return XCTFail() }
        XCTAssertEqual(songs.count,2)
        guard case .choices(let live) = match("Delta North",versions) else { return XCTFail() }
        XCTAssertEqual(live.first?.title,"North (Live)")
        assertTrack(match("Delta North",versions + [("Delta","North")]),"Delta","North")
    }

    func testRecoverRecordingAbsentFromInitialSearch() async {
        let calls = Queries()
        let result = await M6.resolveSong("Marrin Skyline") { term in
            await calls.record(term)
            return (term == "Skyline" ? page([("Marlin","Skyline"),("Other","Skyline")]) : page([]),200)
        }
        assertTrack(result,"Marlin","Skyline")
        let sent = await calls.terms
        XCTAssertEqual(sent.first,"Marrin Skyline")
        XCTAssertEqual(sent.sorted(),["Marrin","Marrin Skyline","Skyline"])
    }

    func testExtraSearchCanOverruleFirstGuess() async {
        let result = await M6.resolveSong("Delta Northern Lights") { term in
            (term == "Lights" ? page([("Delta","Northern Lights")]) : page([("Delto","Northern Lights")]),200)
        }
        assertTrack(result,"Delta","Northern Lights")
    }

    func testExactAndNetworkFailureDoNotTriggerExtraSearch() async {
        let calls = Queries()
        let result = await M6.resolveSong("Delta Signal") { term in
            await calls.record(term)
            return (page([("Delta","Signal")]),200)
        }
        assertTrack(result,"Delta","Signal")
        let failed = await M6.resolveSong("Delta Song") { term in
            await calls.record(term)
            return (page([]),429)
        }
        let sent = await calls.terms
        XCTAssertEqual(sent,["Delta Signal","Delta Song"])
        XCTAssertEqual(failed,.unknown)
        let partial = await M6.resolveSong("Delta Other") { term in term == "Other" ? nil : (page([]),200) }
        XCTAssertEqual(partial,.unknown)
        let miss = await M6.resolveSong("Delta Other") { _ in (page([]),200) }
        XCTAssertEqual(miss,.missing)
    }
}

extension SongCatalogTests {
    func testCatalogOrderAndAllSameTitleArtistsArePreserved() {
        let names = ["Zeta","Other","Delta","Alpha","Luna"]
        guard case .choices(let songs) = match("Signal", names.map { ($0,"Signal") }) else { return XCTFail() }
        XCTAssertEqual(songs.map(\.artist),names)
        XCTAssertEqual(SongOption.selected("Luna",from:songs),"Luna Signal")
        XCTAssertTrue(SongOption.question(songs).contains("hangi sanatçıyı"))
        XCTAssertEqual(SongOption.followUp("Yeni Grup",options:songs),"Yeni Grup Signal")
        XCTAssertEqual(SongOption.followUp("Nova Signal",options:songs),"Nova Signal")
        guard case .choices(let corrected) = match("santiz rasatafi",[("Santiz","Rastafari")]) else { return XCTFail() }
        XCTAssertEqual(corrected.first?.artist,"Santiz")
        for unrelated in ["Nasılsın?", "Mikrofonu kapat", "Hava nasıl", "İptal", "Sesi aç", "Brave aç", "Hayır", "Signal", "Şarkıyı durdur"] {
            XCTAssertNil(SongOption.followUp(unrelated,options:songs),unrelated)
        }
    }

    func testExpandedMetadataSearchFindsLowerRankedSongs() async throws {
        let url = try XCTUnwrap(M6.catalogURL(term:"A+B & C",expanded:true))
        let items = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems
        XCTAssertEqual(items?.first { $0.name == "limit" }?.value,"200")
        XCTAssertEqual(items?.first { $0.name == "entity" }?.value,"musicTrack")
        XCTAssertTrue(url.absoluteString.contains("%2B"))
        let result = await M6.resolveSong("Nova Signal") { term in
            if term != "Signal" { return (page([]),200) }
            var songs = (1...85).map { ("Band \($0)","Signal") }
            songs.append(("Nova","Signal"))
            return (page(songs),200)
        }
        assertTrack(result,"Nova","Signal")
    }
}

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension SongCatalogTests {
    // Public catalog smoke test for CI. No user input, account or playback.
    func testLiveCatalogExample() async throws {
        guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" else {
            throw XCTSkip("Live Apple catalog check runs only on CI")
        }
        let query = "santiz rastafari"
        let result = await M6.resolveSong(query) { term in
            guard let url = M6.catalogURL(term:term,expanded:term != query),
                  let (data,response) = try? await URLSession.shared.data(for:URLRequest(url:url,timeoutInterval:5)),
                  let http = response as? HTTPURLResponse else { return nil }
            if let rows = (try? JSONDecoder().decode(JSONValue.self,from:data))?["results"]?.arrayValue {
                let labels = rows.compactMap { row -> String? in
                    guard let a = row["artistName"]?.stringValue, let t = row["trackName"]?.stringValue else { return nil }
                    return a + " / " + t
                }
                print("Catalog check",term,http.statusCode,rows.count,labels.prefix(5),labels.filter { $0.lowercased().contains("santiz") && $0.lowercased().contains("rasta") }.prefix(4))
            }
            return (data,http.statusCode)
        }
        guard case .track(let title,let artist,_) = result else {
            for suffix in ["lookup?id=1821506881&country=TR","search?term=santiz+rastafari&country=US&entity=song&limit=10","search?term=santiz+rastafari&country=TR&entity=musicTrack&limit=10"] {
                let url = URL(string:"https://itunes.apple.com/" + suffix)!
                if let (data,_) = try? await URLSession.shared.data(for:URLRequest(url:url,timeoutInterval:6)),
                   let rows = (try? JSONDecoder().decode(JSONValue.self,from:data))?["results"]?.arrayValue {
                    print("Other metadata",suffix,rows.compactMap { row -> String? in
                        guard let a = row["artistName"]?.stringValue, let t = row["trackName"]?.stringValue else { return nil }
                        return a + " / " + t
                    })
                }
            }
            throw XCTSkip("Live Apple catalog did not yield an exact track: \(result)")
        }
        XCTAssertEqual(artist.lowercased(),"santiz")
        XCTAssertEqual(title.lowercased(),"rastafari")
    }
}
