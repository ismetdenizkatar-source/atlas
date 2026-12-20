import XCTest
@testable import AtlasCore

final class AtlasInfoTests: XCTestCase {
    func testVersionAndBundleID() {
        XCTAssertEqual(AtlasInfo.version, "2.0.0-m7.7")
        XCTAssertEqual(AtlasInfo.bundleID, "com.bruperlabs.atlas")
    }
}
