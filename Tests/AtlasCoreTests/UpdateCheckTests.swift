import XCTest
@testable import AtlasCore

final class UpdateCheckTests: XCTestCase {
    private func release(tag: String, asset: String = "ATLAS.zip") -> Data {
        Data(#"{"tag_name":"\#(tag)","name":"ATLAS 2.0.0-m4 (1031)","body":"Yenilikler","assets":[{"name":"\#(asset)","browser_download_url":"https://github.com/ismetdenizkatar-source/atlas/releases/download/\#(tag)/\#(asset)"}]}"#.utf8)
    }

    func testParsesRelease() throws {
        let parsed = try XCTUnwrap(UpdateCheck.parse(release(tag: "b1031")))
        XCTAssertEqual(parsed.build, 1031)
        XCTAssertEqual(parsed.title, "ATLAS 2.0.0-m4 (1031)")
        XCTAssertEqual(parsed.notes, "Yenilikler")
        XCTAssertEqual(parsed.zipURL.lastPathComponent, "ATLAS.zip")
    }

    func testBadTagIgnored() {
        XCTAssertNil(UpdateCheck.parse(release(tag: "v2.0")))
        XCTAssertNil(UpdateCheck.parse(Data("<html>".utf8)))
    }

    func testMissingAssetIgnored() {
        XCTAssertNil(UpdateCheck.parse(release(tag: "b1031", asset: "notes.txt")))
    }

    func testNewerComparison() throws {
        let parsed = try XCTUnwrap(UpdateCheck.parse(release(tag: "b1031")))
        XCTAssertTrue(UpdateCheck.isNewer(parsed, than: "300"))
        XCTAssertFalse(UpdateCheck.isNewer(parsed, than: "1031"))
        XCTAssertFalse(UpdateCheck.isNewer(parsed, than: "1040"))
        XCTAssertTrue(UpdateCheck.isNewer(parsed, than: "abc"))
    }
}
