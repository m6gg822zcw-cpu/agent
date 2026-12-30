import Foundation
import XCTest
@testable import Wujie

final class TransportTests: XCTestCase {
    func testTextDeltasAndUsagePacket() throws {
        var parser = ChatStreamDecoder()
        let lines = [
            ": heartbeat", "event: message", "", "id: 1",
            #"data: {"choices":[{"delta":{"role":"assistant"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"青渡"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"站"}}]}"#,
            #"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#,
            #"data: {"choices":[],"usage":{"completion_tokens":3}}"#,
            "data: [DONE]"
        ]
        let chunks = try lines.map { try parser.ingest(line: $0) }.filter { !$0.isEmpty }
        XCTAssertEqual(chunks, ["青渡", "站"])
        XCTAssertTrue(parser.done)
        let answer = try parser.finish(allowTools: false)
        XCTAssertEqual(answer.text, "青渡站")
        XCTAssertEqual(answer.finishReason, "stop")
        XCTAssertTrue(answer.calls.isEmpty)
    }

    func testInterleavedToolCalls() throws {
        var parser = ChatStreamDecoder()
        let lines = [
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"B","function":{"name":"book","arguments":"{\"q\":"}},{"index":0,"id":"A","function":{"name":"look","arguments":"{"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"up","arguments":"\"a\":42}"}},{"index":1,"function":{"arguments":"\"站台\"}"}}]}}]}"#,
            #"data: {"choices":[{"finish_reason":"tool_calls","delta":{}}]}"#,
            "data: [DONE]"
        ]
        for line in lines { _ = try parser.ingest(line: line) }
        let answer = try parser.finish(allowTools: true)
        XCTAssertEqual(answer.calls, [
            FunctionCall(id: "A", name: "lookup", arguments: #"{"a":42}"#),
            FunctionCall(id: "B", name: "book", arguments: #"{"q":"站台"}"#)
        ])
        XCTAssertEqual(answer.finishReason, "tool_calls")
    }

    func testJSONFallbackAndTextBlocks() throws {
        var parser = ChatStreamDecoder()
        _ = try parser.ingest(line: #"{"choices":["#)
        _ = try parser.ingest(line: #"{"message":{"content":[{"type":"text","text":"OK"}]},"finish_reason":"stop"}]}"#)
        let answer = try parser.finish(allowTools: false)
        XCTAssertEqual(answer.text, "OK")
        XCTAssertFalse(parser.sawEvent)
    }

    func testEmptyPacketsDoNotCreateAnAnswer() throws {
        var parser = ChatStreamDecoder()
        _ = try parser.ingest(line: #"data: {"choices":[]}"#)
        _ = try parser.ingest(line: "data: [DONE]")
        XCTAssertThrowsError(try parser.finish(allowTools: true))
        var empty = ChatStreamDecoder()
        XCTAssertThrowsError(try empty.finish(allowTools: true))
    }

    func testUnexpectedEOFIsNotSuccess() throws {
        var parser = ChatStreamDecoder()
        let delta = try parser.ingest(line: #"data: {"choices":[{"delta":{"content":"半段"}}]}"#)
        XCTAssertEqual(delta, "半段")
        XCTAssertThrowsError(try parser.finish(allowTools: true)) { error in
            guard case ModelAPIError.interrupted = error else { return XCTFail("Unexpected error") }
        }
    }

    func testExplicitFinishWithoutDone() throws {
        var parser = ChatStreamDecoder()
        _ = try parser.ingest(line: #"data: {"choices":[{"delta":{"content":"一段"},"finish_reason":"length"}]}"#)
        XCTAssertEqual(try parser.finish(allowTools: false).finishReason, "length")
    }

    func testIncompleteToolJSONIsRejected() throws {
        var parser = ChatStreamDecoder()
        _ = try parser.ingest(line: #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"1","function":{"name":"book","arguments":"{"}}]}}]}"#)
        _ = try parser.ingest(line: "data: [DONE]")
        XCTAssertThrowsError(try parser.finish(allowTools: true))
    }

    func testInvalidEventBeforeDoneIsRejected() throws {
        var parser = ChatStreamDecoder()
        _ = try parser.ingest(line: #"data: {"choices":[{"delta":{"content":"半段"}}]}"#)
        _ = try parser.ingest(line: #"data: {"choices":["#)
        _ = try parser.ingest(line: "data: [DONE]")
        XCTAssertThrowsError(try parser.finish(allowTools: true))
    }

    func testToolsDisabled() throws {
        var parser = ChatStreamDecoder()
        _ = try parser.ingest(line: #"{"choices":[{"message":{"tool_calls":[{"id":"C","function":{"name":"book","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"#)
        XCTAssertThrowsError(try parser.finish(allowTools: false)) { error in
            guard case ModelAPIError.toolsOff = error else { return XCTFail("Unexpected error") }
        }
    }

    func testCancellationPreventsDispatch() {
        let complete = expectation(description: "cancelled")
        Task.detached {
            defer { complete.fulfill() }
            var parser = ChatStreamDecoder()
            do {
                _ = try parser.ingest(line: #"data: {"choices":[{"delta":{"tool_calls":[{"id":"C","function":{"name":"book","arguments":"{}"}}]}}]}"#)
                _ = try parser.ingest(line: "data: [DONE]")
                withUnsafeCurrentTask { $0?.cancel() }
                _ = try parser.finish(allowTools: true)
                XCTFail("Cancelled run produced an answer")
            } catch is CancellationError {
                // Expected even if a complete tool call had already arrived.
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
        wait(for: [complete], timeout: 5)
    }

    func testServiceRootAndTransportScheme() throws {
        var endpoint = ModelEndpoint()
        endpoint.baseURL = "https://example.com/api/v1/chat/completions/"
        XCTAssertEqual(try endpoint.apiRoot().absoluteString, "https://example.com/api/v1")
        endpoint.baseURL = "http://127.0.0.1:8080"
        XCTAssertEqual(try endpoint.apiRoot().absoluteString, "http://127.0.0.1:8080/v1")
        for invalid in ["http://example.com/v1", "https://name@host.test/v1", "https://example.com?q=1", "file:///tmp/"] {
            endpoint.baseURL = invalid
            XCTAssertThrowsError(try endpoint.apiRoot())
        }
    }
}
