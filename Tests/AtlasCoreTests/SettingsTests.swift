import XCTest
@testable import AtlasCore

final class SettingsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        suite = "atlas-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testKeyIsTrimmed() throws {
        let settings = Settings(defaults: defaults, secrets: MemorySecretStore())
        try settings.saveKey(" sk-ant-abc\n")
        XCTAssertEqual(settings.apiKey, "sk-ant-abc")
        XCTAssertTrue(settings.hasKey)
    }

    func testEmptyKeyRejected() {
        let settings = Settings(defaults: defaults, secrets: MemorySecretStore())
        XCTAssertThrowsError(try settings.saveKey("  \n")) { error in
            XCTAssertEqual(error as? AtlasError, .missingKey)
        }
        XCTAssertFalse(settings.hasKey)
    }

    func testRemoveKey() throws {
        let settings = Settings(defaults: defaults, secrets: MemorySecretStore())
        try settings.saveKey("sk-ant-abc")
        try settings.removeKey()
        XCTAssertNil(settings.apiKey)
        XCTAssertFalse(settings.hasKey)
    }

    func testBlankNameIsNil() {
        let settings = Settings(defaults: defaults, secrets: MemorySecretStore())
        settings.userName = "   "
        XCTAssertNil(settings.userName)
        settings.userName = " Deniz "
        XCTAssertEqual(settings.userName, "Deniz")
    }

    func testKeyNeverInDefaults() throws {
        let settings = Settings(defaults: defaults, secrets: MemorySecretStore())
        settings.userName = "Deniz"
        try settings.saveKey("sk-ant-secret")
        let stored = defaults.persistentDomain(forName: suite) ?? [:]
        XCTAssertFalse(stored.values.contains { "\($0)".contains("sk-ant") })
    }
}
