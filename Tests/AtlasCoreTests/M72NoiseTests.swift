import XCTest
@testable import AtlasCore

final class M72NoiseTests: XCTestCase {
    private func make() -> Settings {
        let defaults = UserDefaults(suiteName: "m72-\(UUID().uuidString)")!
        return Settings(defaults: defaults, secrets: MemorySecretStore())
    }

    func testNoiseReductionIsOffByDefaultAndPersists() {
        let settings = make()
        XCTAssertFalse(settings.noiseReduction)
        settings.noiseReduction = true
        XCTAssertTrue(settings.noiseReduction)
    }

    func testFailureTurnsItOffForTheSession() {
        var policy = VoiceProcessingPolicy(enabled: true)
        XCTAssertTrue(policy.shouldEnable)
        policy.failed()
        XCTAssertFalse(policy.shouldEnable)
        XCTAssertEqual(policy.notice, "Gürültü engelleme bu mikrofonla açılamadı, normal dinlemeye döndüm.")
        XCTAssertFalse(VoiceProcessingPolicy(enabled: false).shouldEnable)
    }
}
