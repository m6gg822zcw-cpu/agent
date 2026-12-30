import Foundation
import XCTest
@testable import Wujie

final class ExternalToolTests: XCTestCase {
    private let endpoint = "https://api.example.com/v2/library/search"
    private let marker = "demo-placeholder-value"

    func testDisabledByDefault() {
        let config = ExternalConfig()
        XCTAssertFalse(config.enabled)
        XCTAssertThrowsError(try ExternalWire.request("青渡站", config: config, secret: ""))
    }

    func testOnlyConfiguredURLAndText() throws {
        let config = ExternalConfig(enabled: true, url: endpoint)
        let text = "青渡站\n{\"url\":\"https://other.example.com\",\"extra\":true}"
        let request = try ExternalWire.request(text, config: config, secret: "")
        XCTAssertEqual(request.url?.absoluteString, endpoint)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let data = try XCTUnwrap(request.httpBody)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: data), ["text": text])
        XCTAssertThrowsError(try ExternalWire.request("   \n", config: config, secret: ""))
    }

    func testURLMustBeFixedAndHTTPS() throws {
        XCTAssertEqual(try ExternalWire.address(endpoint).absoluteString, endpoint)
        for bad in [
            "", "file:///var/tmp/result", "http://127.0.0.1/search", "https:///search",
            "https://name@example.com", "https://name:secret@example.com",
            "https://api.example.com/search?key=test", "https://api.example.com/#key",
            "https://api.example.com/{text}", "https://api.example.com/hello world",
            "https://api.example.com:67890/"
        ] {
            XCTAssertThrowsError(try ExternalWire.address(bad))
        }
    }

    func testBearerOnlyInHeader() throws {
        var config = ExternalConfig(enabled: true, url: endpoint)
        config.requiresBearer = true
        let request = try ExternalWire.request("青渡站", config: config, secret: marker)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + marker)
        let saved = String(decoding: try JSONEncoder().encode(config), as: UTF8.self)
        XCTAssertFalse(saved.contains(marker))
        XCTAssertFalse(String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self).contains(marker))
        XCTAssertThrowsError(try ExternalWire.request("x", config: config, secret: ""))
        XCTAssertThrowsError(try ExternalWire.request("x", config: config, secret: "bad\nheader"))
        config.url += "/" + marker
        XCTAssertThrowsError(try ExternalWire.request("x", config: config, secret: marker))
        config.url = endpoint
        config.description += marker
        XCTAssertThrowsError(try ExternalWire.request("x", config: config, secret: marker))
    }

    func testStrictUTF8AndEchoRedaction() throws {
        let original = "中文结果\n" + marker
        let result = try ExternalWire.decode(Data(original.utf8), secret: marker)
        XCTAssertTrue(result.contains("中文结果"))
        XCTAssertFalse(result.contains(marker))
        XCTAssertThrowsError(try ExternalWire.decode(Data([0xFF]), secret: ""))
        XCTAssertThrowsError(try ExternalWire.decode(Data([0]), secret: ""))
    }

    func testBoundedBodyEvenIfSizeIsUnknown() throws {
        let limit = ExternalWire.responseLimit
        XCTAssertNoThrow(try ExternalWire.check(status: 200, length: -1))
        XCTAssertNoThrow(try ExternalWire.check(status: 200, length: Int64(limit)))
        XCTAssertThrowsError(try ExternalWire.check(status: 200, length: Int64(limit + 1)))
        XCTAssertThrowsError(try ExternalWire.decode(Data(repeating: 65, count: limit + 1), secret: ""))
    }

    func testNonSuccessDoesNotConfirmAction() {
        for status: Int? in [nil, 101, 301, 302, 307, 308, 400, 403, 429, 500, 502] {
            XCTAssertThrowsError(try ExternalWire.check(status: status, length: 0)) { error in
                guard case ExternalToolError.unconfirmed(let value) = error else {
                    return XCTFail("Unexpected error type")
                }
                XCTAssertEqual(status, value)
                XCTAssertTrue(error.localizedDescription.contains("未确认"))
            }
        }
    }
}
