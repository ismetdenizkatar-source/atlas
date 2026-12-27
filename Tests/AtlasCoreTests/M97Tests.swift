import XCTest
@testable import AtlasCore

final class M97MusicScriptTests: XCTestCase {
    private var all: [String] {
        MusicScripts.filters.map(MusicScripts.playlists) + [
            MusicScripts.tracks("AB12"), MusicScripts.play("AB12", track: nil, shuffle: nil),
            MusicScripts.play("AB12", track: nil, shuffle: true), MusicScripts.play("AB12", track: 7, shuffle: false)]
    }

    func testPlaylistsAreChosenByNumberNotByName() {
        for script in all.dropFirst(2) {
            XCTAssertTrue(script.contains("persistent ID is"))
            XCTAssertFalse(script.contains("whose name is"))
        }
        XCTAssertTrue(MusicScripts.play("A\"B", track: 7, shuffle: false).contains("\"A\\\"B\""))
        XCTAssertTrue(MusicScripts.play("A", track: 7, shuffle: false).contains("play track 7 of wanted"))
    }

    #if os(macOS)
    func testMusicUnderstandsEveryScript() {
        for source in all {
            var error: NSDictionary?
            XCTAssertEqual(NSAppleScript(source: source)?.compileAndReturnError(&error), true, "\(error ?? [:])\n\(source)")
        }
    }
    #endif
}
