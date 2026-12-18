import XCTest
@testable import AtlasCore

final class AtlasErrorTests: XCTestCase {
    private func json(_ s: String) -> Data { Data(s.utf8) }

    func test401IsInvalidKey() {
        let body = json(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)
        XCTAssertEqual(AtlasError.from(status: 401, body: body), .invalidKey)
    }

    func testCreditMessageIsNoCredit() {
        let body = json(#"{"type":"error","error":{"type":"invalid_request_error","message":"Your credit balance is too low to access the Anthropic API."}}"#)
        XCTAssertEqual(AtlasError.from(status: 400, body: body), .noCredit)
    }

    func test529IsOverloaded() {
        XCTAssertEqual(AtlasError.from(status: 529, body: Data()), .overloaded)
    }

    func test500IsServer() {
        XCTAssertEqual(AtlasError.from(status: 500, body: Data()), .server(status: 500))
    }

    func test418HTMLBodyIsUnexpected() {
        let error = AtlasError.from(status: 418, body: json("<html>Bad gateway</html>"))
        XCTAssertEqual(error, .unexpected(status: 418))
        XCTAssertTrue(error.turkishMessage.contains("418"))
    }

    func testOfflineURLError() {
        XCTAssertEqual(AtlasError.from(urlError: URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(AtlasError.from(urlError: URLError(.timedOut)), .offline)
        XCTAssertEqual(AtlasError.from(urlError: URLError(.badURL)), .unexpected(status: -1))
    }

    func testNoCreditHasBillingLink() {
        XCTAssertEqual(AtlasError.noCredit.helpLink?.absoluteString, "https://platform.claude.com/settings/billing")
        XCTAssertEqual(AtlasError.noCredit.turkishMessage,
                       "Claude hesabında bakiye kalmamış. Bakiye sayfasından yükleme yapabilirsin.")
        XCTAssertNil(AtlasError.rateLimited.helpLink)
    }
}
