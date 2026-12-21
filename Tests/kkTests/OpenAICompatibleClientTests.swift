import Foundation
import XCTest
@testable import kk

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let chunk = "data: {\"choices\":[{\"delta\":{\"content\":\"Hello\"}}]}\r\n\r\n"
        let second = "data: {\"choices\":[{\"delta\":{\"content\":\" world\"}}]}\r\n\r\n"
        let body = url.path.contains("complete") ? chunk + second + "data: [DONE]\r\n\r\n" : chunk
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class RetryStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) static var responses: [(status: Int, body: String)] = []
    nonisolated(unsafe) static var attempts = 0

    static func configure(_ queue: [(status: Int, body: String)]) {
        lock.withLock {
            responses = queue
            attempts = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let next: (status: Int, body: String) = Self.lock.withLock {
            Self.attempts += 1
            return Self.responses.isEmpty ? (500, "") : Self.responses.removeFirst()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: next.status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(next.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class OpenAICompatibleClientTests: XCTestCase {
    private func makeRetryClient() -> (OpenAICompatibleClient, URLSession) {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [RetryStubProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        let client = OpenAICompatibleClient(session: session, retryDelay: { _ in })
        return (client, session)
    }

    private func response(path: String) async throws -> String {
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: sessionConfiguration)
        defer { session.invalidateAndCancel() }
        let client = OpenAICompatibleClient(session: session)
        let config = APIConfiguration(baseURL: "https://example.test/\(path)", apiKey: "", model: "test")
        let request = ChatCompletionRequest(model: "test", messages: [], stream: true)
        var answer = ""
        for try await delta in client.streamCompletion(request: request, configuration: config) {
            if case .content(let text) = delta { answer += text }
        }
        return answer
    }

    func testCompleteStreamSucceeds() async throws {
        let answer = try await response(path: "complete")
        XCTAssertEqual(answer, "Hello world")
    }

    func testTruncatedStreamFails() async {
        do {
            _ = try await response(path: "truncated")
            XCTFail("A truncated response must not be reported as complete")
        } catch let error as KKError {
            guard case .streamFailed = error else { return XCTFail("Unexpected error: \(error)") }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testProviderErrorRetriesAndRecovers() async throws {
        RetryStubProtocol.configure([
            (500, ""),
            (502, "<html>bad gateway</html>"),
            (200, "data: {\"choices\":[{\"delta\":{\"content\":\"recovered\"}}]}\n\ndata: [DONE]\n\n")
        ])
        let (client, session) = makeRetryClient()
        defer { session.invalidateAndCancel() }
        let config = APIConfiguration(baseURL: "https://example.test/v1", apiKey: "", model: "test")
        var answer = ""
        for try await delta in client.streamCompletion(request: .init(model: "test", messages: [], stream: true), configuration: config) {
            if case .content(let text) = delta { answer += text }
        }
        XCTAssertEqual(answer, "recovered")
        XCTAssertEqual(RetryStubProtocol.attempts, 3)
    }

    func testProviderErrorStopsAfterFiveRetriesAndShowsHTTPStatus() async {
        RetryStubProtocol.configure(Array(repeating: (502, "<html>bad gateway</html>"), count: 10))
        let (client, session) = makeRetryClient()
        defer { session.invalidateAndCancel() }
        let config = APIConfiguration(baseURL: "https://example.test/v1", apiKey: "", model: "test")
        do {
            for try await _ in client.streamCompletion(request: .init(model: "test", messages: [], stream: true), configuration: config) {}
            XCTFail("Expected provider error after 5 retries")
        } catch let error as KKError {
            XCTAssertEqual(RetryStubProtocol.attempts, 6, "Initial attempt plus 5 retries")
            XCTAssertEqual(error, .server(status: 502, message: nil))
            XCTAssertTrue(error.errorDescription?.contains("HTTP 502") == true, "\(error.errorDescription ?? "")")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testSharedRetryBudgetCapsRetriesAcrossMultipleRounds() async throws {
        let budget = ProviderRetryBudget()
        let (client, session) = makeRetryClient()
        defer { session.invalidateAndCancel() }
        let config = APIConfiguration(baseURL: "https://example.test/v1", apiKey: "", model: "test")

        // Round 1 uses 3 retries before succeeding.
        RetryStubProtocol.configure([
            (503, ""),
            (503, ""),
            (503, ""),
            (200, "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n")
        ])
        for try await _ in client.streamCompletion(request: .init(model: "test", messages: [], stream: true), configuration: config, retryBudget: budget) {}
        XCTAssertEqual(budget.remainingCount, 2)

        // Round 2 gets only the remaining 2 retries (3 total attempts).
        RetryStubProtocol.configure(Array(repeating: (500, "upstream failure"), count: 10))
        do {
            for try await _ in client.streamCompletion(request: .init(model: "test", messages: [], stream: true), configuration: config, retryBudget: budget) {}
            XCTFail("Expected exhaustion after remaining 2 retries")
        } catch let error as KKError {
            XCTAssertEqual(RetryStubProtocol.attempts, 3)
            XCTAssertEqual(error, .server(status: 500, message: "upstream failure"))
            XCTAssertEqual(budget.remainingCount, 0)
        }
    }

    func testUnauthorizedDoesNotRetryAndRateLimitShowsHTTP429() async {
        RetryStubProtocol.configure([(401, "{\"detail\":\"bad token\"}"), (200, "")])
        let (client, session) = makeRetryClient()
        defer { session.invalidateAndCancel() }
        let config = APIConfiguration(baseURL: "https://example.test/v1", apiKey: "", model: "test")
        do {
            for try await _ in client.streamCompletion(request: .init(model: "test", messages: [], stream: true), configuration: config) {}
            XCTFail("Expected unauthorized error")
        } catch let error as KKError {
            XCTAssertEqual(error, .unauthorized)
            XCTAssertEqual(RetryStubProtocol.attempts, 1)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertTrue(KKError.rateLimited.errorDescription?.contains("HTTP 429") == true)
        XCTAssertTrue(KKError.server(status: 503, message: nil).errorDescription?.contains("HTTP 503") == true)
    }

    func testBadRequestDoesNotRetryAndExtractsGeminiArrayError() async {
        let geminiError = "[{\"error\":{\"code\":400,\"message\":\"Function call is missing a thought_signature\",\"status\":\"INVALID_ARGUMENT\"}}]"
        RetryStubProtocol.configure([(400, geminiError), (200, "")])
        let (client, session) = makeRetryClient()
        defer { session.invalidateAndCancel() }
        let config = APIConfiguration(baseURL: "https://example.test/v1", apiKey: "", model: "gemini-2.5-flash")
        do {
            for try await _ in client.streamCompletion(request: .init(model: "gemini-2.5-flash", messages: [], stream: true), configuration: config) {}
            XCTFail("Expected HTTP 400 error")
        } catch let error as KKError {
            XCTAssertEqual(RetryStubProtocol.attempts, 1, "HTTP 400 must not burn 5 retries")
            XCTAssertEqual(error, .server(status: 400, message: "Function call is missing a thought_signature"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testToolCallExtraContentRoundTripsThroughAccumulatorAndMessage() throws {
        let deltaJSON = """
        {"index":0,"id":"call_1","type":"function","extra_content":{"google":{"thought_signature":"sig_abc123"}},"function":{"name":"web_search","arguments":"{\\"query\\":\\"swift\\"}"}}
        """
        let delta = try JSONDecoder().decode(APIToolCallDelta.self, from: Data(deltaJSON.utf8))
        var accumulator = ToolCallAccumulator()
        accumulator.append(delta)
        let calls = accumulator.build()
        XCTAssertEqual(calls.count, 1)
        let sig: String? = {
            guard case .object(let extra)? = calls[0].extraContent,
                  case .object(let google)? = extra["google"],
                  case .string(let value)? = google["thought_signature"] else { return nil }
            return value
        }()
        XCTAssertEqual(sig, "sig_abc123")

        let message = APIMessage(role: "assistant", content: nil, toolCalls: calls)
        let encoded = try JSONEncoder().encode(message)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let toolCalls = try XCTUnwrap(json["tool_calls"] as? [[String: Any]])
        let extra = try XCTUnwrap(toolCalls[0]["extra_content"] as? [String: Any])
        let google = try XCTUnwrap(extra["google"] as? [String: Any])
        XCTAssertEqual(google["thought_signature"] as? String, "sig_abc123")
    }

    func testToolCallAccumulatorSplitsParallelCallsSharingIndexAndDeduplicatesRepeatedNames() throws {
        // 1. Gemini-style parallel tool calls omitting/reusing index 0 with distinct IDs and thought signatures.
        var parallel = ToolCallAccumulator()
        let firstJSON = #"{"id":"call_1","type":"function","extra_content":{"google":{"thought_signature":"sig_1"}},"function":{"name":"web_search","arguments":"{\"query\":\"sparkle\"}"}}"#
        let secondJSON = #"{"id":"call_2","type":"function","extra_content":{"google":{"thought_signature":"sig_2"}},"function":{"name":"web_search","arguments":"{\"query\":\"dflash\"}"}}"#
        parallel.append(try JSONDecoder().decode(APIToolCallDelta.self, from: Data(firstJSON.utf8)))
        parallel.append(try JSONDecoder().decode(APIToolCallDelta.self, from: Data(secondJSON.utf8)))
        let calls = parallel.build()
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls.map(\.id), ["call_1", "call_2"])
        XCTAssertEqual(calls.map(\.function.name), ["web_search", "web_search"])
        XCTAssertEqual(calls.map(\.function.arguments), [#"{"query":"sparkle"}"#, #"{"query":"dflash"}"#])
        XCTAssertNotEqual(calls[0].extraContent, calls[1].extraContent)

        // 2. Parallel tool calls with no ID and same index 0 split once prior arguments form a complete JSON object.
        var noIDs = ToolCallAccumulator()
        noIDs.append(APIToolCallDelta(index: 0, name: "web_search", arguments: #"{"query":"one"}"#))
        noIDs.append(APIToolCallDelta(index: 0, name: "web_search", arguments: #"{"query":"two"}"#))
        let noIDCalls = noIDs.build()
        XCTAssertEqual(noIDCalls.count, 2)
        XCTAssertEqual(noIDCalls.map(\.function.name), ["web_search", "web_search"])

        // 3. Repeated full name across fragments of a single call is not doubled.
        var repeated = ToolCallAccumulator()
        repeated.append(APIToolCallDelta(index: 0, id: "call_r", name: "web_search", arguments: #"{"query":""#))
        repeated.append(APIToolCallDelta(index: 0, id: "call_r", name: "web_search", arguments: #"swift"}"#))
        let repeatedCalls = repeated.build()
        XCTAssertEqual(repeatedCalls.count, 1)
        XCTAssertEqual(repeatedCalls[0].function.name, "web_search")
        XCTAssertEqual(repeatedCalls[0].function.arguments, #"{"query":"swift"}"#)

        // 4. Standard incremental OpenAI-style name + argument fragments still assemble normally.
        var incremental = ToolCallAccumulator()
        incremental.append(APIToolCallDelta(index: 0, id: "call_inc", name: "web_", arguments: ""))
        incremental.append(APIToolCallDelta(index: 0, name: "search", arguments: #"{"que"#))
        incremental.append(APIToolCallDelta(index: 0, arguments: #"ry":"kk"}"#))
        let incCalls = incremental.build()
        XCTAssertEqual(incCalls.count, 1)
        XCTAssertEqual(incCalls[0].function.name, "web_search")
        XCTAssertEqual(incCalls[0].function.arguments, #"{"query":"kk"}"#)

        // 5. Follow-up fragments after a split route to the new slot.
        var splitFollowUp = ToolCallAccumulator()
        splitFollowUp.append(APIToolCallDelta(index: 0, id: "c1", name: "web_search", arguments: #"{"query":"a"}"#))
        splitFollowUp.append(APIToolCallDelta(index: 0, id: "c2", name: "web_search", arguments: #"{"query":"#))
        splitFollowUp.append(APIToolCallDelta(index: 0, arguments: #""b"}"#))
        let followUpCalls = splitFollowUp.build()
        XCTAssertEqual(followUpCalls.count, 2)
        XCTAssertEqual(followUpCalls[0].function.arguments, #"{"query":"a"}"#)
        XCTAssertEqual(followUpCalls[1].function.arguments, #"{"query":"b"}"#)

        // 6. Final metadata-only chunk repeating the same name/ID attaches extra_content without duplicating.
        var metadataTail = ToolCallAccumulator()
        metadataTail.append(APIToolCallDelta(index: 0, id: "call_m", name: "web_search", arguments: #"{"query":"swift"}"#))
        metadataTail.append(APIToolCallDelta(index: 0, id: "call_m", name: "web_search", arguments: nil, extraContent: .object(["google": .object(["thought_signature": .string("sig_tail")])])))
        let metadataCalls = metadataTail.build()
        XCTAssertEqual(metadataCalls.count, 1)
        XCTAssertEqual(metadataCalls[0].function.name, "web_search")
        XCTAssertEqual(metadataCalls[0].function.arguments, #"{"query":"swift"}"#)
        XCTAssertEqual(metadataCalls[0].extraContent, .object(["google": .object(["thought_signature": .string("sig_tail")])]))
    }
}
