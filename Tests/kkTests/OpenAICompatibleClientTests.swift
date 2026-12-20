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
}
