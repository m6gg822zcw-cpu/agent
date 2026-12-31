import Foundation
import XCTest
@testable import Wujie

final class WebSearchTests: XCTestCase {
    func testDefaultIsKeylessAndEscapesUnicodeAndLiteralPlus() throws {
        let config = SearchConfig()
        XCTAssertTrue(config.enabled)
        XCTAssertEqual(config.provider, .mwmbl)
        XCTAssertTrue(config.fallbackToWiki)
        let text = "C++ & 苦茶 #2"
        let request = try SearchWire.request(" " + text + " ", config: config, key: "unused-secret")
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "api.mwmbl.org")
        XCTAssertTrue(url.absoluteString.contains("/api/v2/search/?q=C%2B%2B"))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, text)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Subscription-Token"))
        XCTAssertNil(request.httpBody)
        XCTAssertThrowsError(try SearchWire.request(" \n ", config: config, key: "")) {
            XCTAssertEqual($0 as? SearchFailure, .invalidQuery)
        }
    }

    func testConfigurationStoresNoCredentialAndClampsResultCount() throws {
        var config = SearchConfig(provider: .brave, resultCount: 200)
        let secret = "test-credential"
        let brave = try SearchWire.request("swift", config: config, key: secret)
        XCTAssertEqual(brave.url?.host, "api.search.brave.com")
        XCTAssertEqual(brave.httpMethod, "GET")
        XCTAssertEqual(brave.value(forHTTPHeaderField: "X-Subscription-Token"), secret)
        XCTAssertNil(brave.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(brave.url?.absoluteString.contains("count=10") == true)
        XCTAssertFalse(brave.url?.absoluteString.contains(secret) == true)
        config.provider = .tavily
        config.resultCount = 0
        let tavily = try SearchWire.request("swift", config: config, key: secret)
        XCTAssertEqual(tavily.url?.absoluteString, "https://api.tavily.com/search")
        XCTAssertEqual(tavily.httpMethod, "POST")
        XCTAssertEqual(tavily.value(forHTTPHeaderField: "Authorization"), "Bearer " + secret)
        XCTAssertNil(tavily.value(forHTTPHeaderField: "X-Subscription-Token"))
        let body = try XCTUnwrap(tavily.httpBody)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["max_results"] as? Int, 1)
        XCTAssertEqual(json["query"] as? String, "swift")
        XCTAssertFalse(String(decoding: body, as: UTF8.self).contains(secret))
        let saved = try JSONEncoder().encode(config)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains(secret))
        XCTAssertEqual(try JSONDecoder().decode(SearchConfig.self, from: saved), config)
        for provider in [SearchProvider.tavily, .brave] {
            config.provider = provider
            for invalid in ["", "bad\r\nheader"] {
                XCTAssertThrowsError(try SearchWire.request("swift", config: config, key: invalid)) {
                    XCTAssertEqual($0 as? SearchFailure, .missingKey)
                }
            }
        }
    }

    func testSearxngAcceptsHTTPSBaseAndSearchPathOnly() throws {
        var config = SearchConfig(provider: .searxng)
        for address in ["https://example.org/private", "https://example.org/private/search",
                        "https://example.org/private/search/"] {
            config.instance = address
            let request = try SearchWire.request("tea", config: config, key: "unused-secret")
            XCTAssertEqual(request.url?.absoluteString, "https://example.org/private/search?q=tea&format=json")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Subscription-Token"))
        }
        for invalid in ["", "http://example.org", "https://user:pass@example.org", "https://example.org/?x=1",
                        "https://example.org/#frag", "https://example.org:77777"] {
            XCTAssertThrowsError(try SearchWire.instanceURL(invalid))
        }
    }

    func testRowsFilterURLsStripMarkupDeduplicateAndLimit() throws {
        let data = Data(#"""
        {"results":[
           {"url":"javascript:alert(1)"},
           {"url":"https://name:password@example.org/"},
           {"url":"https://example.org/a#one","title":"<b>Tea</b> &amp; Co.","content":"  Spring  tea  "},
           {"url":"https://example.org/a#two","title":"duplicate"},
           {"url":"https://example.net/b","content":"第二条"},
           {"url":"https://example.net/c"}]}
        """#.utf8)
        for provider in [SearchProvider.mwmbl, .tavily, .searxng] {
            let rows = try SearchWire.results(data, config: SearchConfig(provider: provider, resultCount: 2))
            XCTAssertEqual(rows.map(\.title), ["Tea & Co.", "example.net"])
            XCTAssertEqual(rows.map(\.snippet), ["Spring tea", "第二条"])
            XCTAssertEqual(rows.first?.provider, provider.label)
        }
    }

    func testBraveFiltersEchoedSecretAndParsesDescription() throws {
        let data = Data(#"""
        {"web":{"results":[
            {"url":"https://example.org/?token=test-secret"},
            {"url":"https://example.org/?token=test%2Dsecret"},
            {"url":"https://example.org/safe","title":"test-secret","description":"Hello <b>test-secret</b>"}]}}
        """#.utf8)
        let rows = try SearchWire.results(data, config: SearchConfig(provider: .brave), key: "test-secret")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.snippet, "Hello [已隐藏]")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("test-secret"))
    }

    func testHTTPAndSchemaErrorsAvoidRemoteErrorText() throws {
        for (code, expected) in [(401, SearchFailure.authorization), (403, .authorization), (429, .quota),
                                 (302, .http(302)), (500, .http(500))] {
            XCTAssertThrowsError(try SearchWire.check(status: code, size: 8)) {
                XCTAssertEqual($0 as? SearchFailure, expected)
            }
        }
        XCTAssertThrowsError(try SearchWire.check(status: 200, size: Int64(SearchWire.maxBytes + 1))) {
            XCTAssertEqual($0 as? SearchFailure, .tooLarge)
        }
        for payload in ["<html>test-secret</html>", #"{"error":"test-secret"}"#, "{}"] {
            XCTAssertThrowsError(try SearchWire.results(Data(payload.utf8), config: SearchConfig())) {
                XCTAssertEqual($0 as? SearchFailure, .invalidResponse)
                XCTAssertFalse($0.localizedDescription.contains("test-secret"))
            }
        }
    }

    func testWikipediaFallbackIdentifiesEmptyVersusFailedWebSource() async throws {
        for failed in [false, true] {
            let rows = try await SearchWire.search("西湖", config: SearchConfig(), key: "") { request in
                if request.url?.host == "api.mwmbl.org" {
                    if failed { throw SearchFailure.timeout }
                    return Data(#"{"results":[]}"#.utf8)
                }
                XCTAssertEqual(request.url?.host, "zh.wikipedia.org")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertTrue(request.url?.absoluteString.contains("srsearch=") == true)
                return Data(#"{"query":{"search":[{"pageid":42,"snippet":"<b>杭州</b>","title":"西湖"}]}}"#.utf8)
            }
            XCTAssertEqual(rows.first?.provider, failed ? "中文维基百科 · 网页源不可用" : "中文维基百科 · 网页无匹配")
            XCTAssertEqual(rows.first?.snippet, "杭州")
            XCTAssertEqual(rows.first?.url, "https://zh.wikipedia.org/?curid=42")
        }
    }

    func testFallbackRespectsProviderAndUserChoice() async throws {
        for config in [SearchConfig(fallbackToWiki: false), SearchConfig(provider: .tavily)] {
            do {
                _ = try await SearchWire.search("tea", config: config, key: "test-key") { request in
                    XCTAssertNotEqual(request.url?.host, "zh.wikipedia.org")
                    return Data(#"{"results":[]}"#.utf8)
                }
                XCTFail("An empty response is not a successful search")
            } catch {
                XCTAssertEqual(error as? SearchFailure, .empty)
            }
        }
    }

    func testOfflineCancellationAndDisabledDoNotRetry() async throws {
        do {
            _ = try await SearchWire.search("tea", config: SearchConfig(), key: "") { request in
                XCTAssertEqual(request.url?.host, "api.mwmbl.org")
                throw SearchFailure.changed
            }
            XCTFail("An obsolete configuration must block fallback")
        } catch {
            XCTAssertEqual(error as? SearchFailure, .changed)
        }
        do {
            _ = try await SearchWire.search("tea", config: SearchConfig(enabled: false), key: "") { _ in
                XCTFail("A disabled service must make no requests")
                return Data()
            }
            XCTFail("Expected a disabled service")
        } catch {
            XCTAssertEqual(error as? SearchFailure, .disabled)
        }
        for code in [URLError.Code.notConnectedToInternet, .cancelled] {
            do {
                _ = try await SearchWire.search("tea", config: SearchConfig(), key: "") { request in
                    XCTAssertEqual(request.url?.host, "api.mwmbl.org")
                    throw URLError(code)
                }
                XCTFail("Expected an error")
            } catch {
                if code == .cancelled { XCTAssertTrue(error is CancellationError) }
                else { XCTAssertEqual(error as? SearchFailure, .offline) }
            }
        }
    }
}
