import XCTest
@testable import AtlasCore
final class LiveProbeTests: XCTestCase {
    func testLive() async {
        for q in ["pompalamasyonu", "bombalamasyon"] {
            for v in M6.songVariants(q) { print("PROBE", q, "->", v, "=>", await M6.appleCatalog(v.query)); try? await Task.sleep(nanoseconds: 2_500_000_000) }
        }
    }
}
