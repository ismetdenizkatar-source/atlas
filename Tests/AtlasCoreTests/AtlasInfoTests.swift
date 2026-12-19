import XCTest
@testable import AtlasCore

final class AtlasInfoTests: XCTestCase {
    func testVersionAndBundleID() {
        XCTAssertEqual(AtlasInfo.version, "2.0.0-m6.11")
        XCTAssertEqual(AtlasInfo.bundleID, "com.bruperlabs.atlas")
    }
}
