import Foundation
import XCTest
@testable import kk

private final class MultiTurnAgentProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var llmCalls: [[String: Any]] = []
    nonisolated(unsafe) static var rejectTools = false
    private static let lock = NSLock()

    static func reset() {
        lock.lock()
        llmCalls = []
        rejectTools = false
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let host = url.host ?? ""

        // Mock web search & browse endpoints
        if host.contains("duckduckgo.com") {
            let html = """
            <div class="result">
              <a class="result__a" href="https://metrics.example.org/q4">Q4 Metrics</a>
              <a class="result__snippet">Revenue numbers for Q4.</a>
            </div>
            """
            respond(url: url, status: 200, contentType: "text/html", body: html)
            return
        }
        if host.contains("metrics.example.org") {
            let html = "<html><head><title>Q4 Metrics</title></head><body><main><p>Values: 120, 150, 180</p></main></body></html>"
            respond(url: url, status: 200, contentType: "text/html", body: html)
            return
        }

        // Mock OpenAI-compatible LLM endpoint
        let bodyData = readBody(from: request)
        let json = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any] ?? [:]

        Self.lock.lock()
        Self.llmCalls.append(json)
        let callNumber = Self.llmCalls.count
        let shouldReject = Self.rejectTools
        Self.lock.unlock()

        if shouldReject && json["tools"] != nil {
            respond(url: url, status: 400, contentType: "application/json", body: "{\"error\":{\"message\":\"This model does not support tools\"}}")
            return
        }

        if shouldReject {
            respond(url: url, status: 200, contentType: "text/event-stream", body: sseText("Fallback answer without tools."))
            return
        }

        let messages = json["messages"] as? [[String: Any]] ?? []
        let lastUser = messages.last(where: { ($0["role"] as? String) == "user" })?["content"] as? String ?? ""

        if lastUser.contains("multiply") {
            // Follow-up turn reusing Python session variable `avg`
            if callNumber == 4 {
                let sse = sseToolCall(id: "call_py_2", name: "python", arguments: "{\"code\":\"avg * 2\"}")
                respond(url: url, status: 200, contentType: "text/event-stream", body: sse)
            } else {
                let toolMsg = messages.last(where: { ($0["role"] as? String) == "tool" })?["content"] as? String ?? ""
                respond(url: url, status: 200, contentType: "text/event-stream", body: sseText("Doubled average is \(toolMsg)."))
            }
            return
        }

        // Turn 1: call web_search -> Turn 2: call web_browse + python -> Turn 3: final answer
        switch callNumber {
        case 1:
            // Streamed tool_calls split across chunks
            let c1 = "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_s1\",\"type\":\"function\",\"function\":{\"name\":\"web_search\",\"arguments\":\"{\\\"query\\\":\"}}]}}]}\n\n"
            let c2 = "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\"Q4 metrics\\\"}\"}}]}}]}\n\n"
            respond(url: url, status: 200, contentType: "text/event-stream", body: c1 + c2 + "data: [DONE]\n\n")
        case 2:
            let browseArgs = #"{"url":"https://metrics.example.org/q4"}"#
            let pyArgs = #"{"code":"vals = [120, 150, 180]\navg = sum(vals) / len(vals)\navg"}"#
            let sse = sseMultiToolCalls([
                ("call_b1", "web_browse", browseArgs),
                ("call_p1", "python", pyArgs)
            ])
            respond(url: url, status: 200, contentType: "text/event-stream", body: sse)
        default:
            let toolContents = messages.filter { ($0["role"] as? String) == "tool" }.compactMap { $0["content"] as? String }
            let joined = toolContents.joined(separator: " | ")
            let ok = joined.contains("150.0") && joined.contains("Values: 120, 150, 180")
            respond(url: url, status: 200, contentType: "text/event-stream", body: sseText(ok ? "The Q4 average is 150.0." : "Missing tool outputs"))
        }
    }

    override func stopLoading() {}

    private func respond(url: URL, status: Int, contentType: String, body: String) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": contentType])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(contentsOf: buf.prefix(n))
        }
        return data
    }

    private func sseText(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "data: {\"choices\":[{\"delta\":{\"content\":\"\(escaped)\"}}]}\n\ndata: [DONE]\n\n"
    }

    private func sseToolCall(id: String, name: String, arguments: String) -> String {
        sseMultiToolCalls([(id, name, arguments)])
    }

    private func sseMultiToolCalls(_ calls: [(String, String, String)]) -> String {
        var out = ""
        for (idx, call) in calls.enumerated() {
            let payload: [String: Any] = [
                "choices": [[
                    "delta": [
                        "tool_calls": [[
                            "index": idx,
                            "id": call.0,
                            "type": "function",
                            "function": ["name": call.1, "arguments": call.2]
                        ]]
                    ]
                ]]
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload),
               let str = String(data: data, encoding: .utf8) {
                out += "data: \(str)\n\n"
            }
        }
        return out + "data: [DONE]\n\n"
    }
}

final class ToolCallingIntegrationTests: XCTestCase {
    override func tearDown() {
        MultiTurnAgentProtocol.reset()
        super.tearDown()
    }

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MultiTurnAgentProtocol.self]
        return URLSession(configuration: config)
    }

    @MainActor
    func testMultiTurnWebSearchBrowseAndPersistentPythonAcrossFollowUp() async throws {
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }

        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let prefs = Preferences(defaults: defaults)
        prefs.baseURL = "https://llm.example.test/v1"
        prefs.model = "test-model"
        XCTAssertTrue(prefs.webSearchEnabled)
        XCTAssertTrue(prefs.pythonInterpreterEnabled)

        let executor = ToolExecutor(
            webService: WebSearchService(session: session),
            pythonSession: PythonSession()
        )
        let chat = ChatController(
            preferences: prefs,
            keychain: TestKeychain(),
            captureService: ScreenCaptureService(permissionCheck: { false }),
            apiClient: OpenAICompatibleClient(session: session),
            toolExecutor: executor
        )
        defer { chat.reset() }

        // Turn 1: multi-step tool loop (web_search -> web_browse + python -> final answer)
        chat.prompt = "Find Q4 metrics and compute the average"
        chat.submit()
        try await waitUntil { !chat.isStreaming }

        let firstAssistant = try XCTUnwrap(chat.messages.last(where: { $0.role == .assistant }))
        XCTAssertEqual(firstAssistant.content, "The Q4 average is 150.0.")
        XCTAssertEqual(firstAssistant.toolActivities.count, 3)
        XCTAssertEqual(firstAssistant.toolActivities.map(\.kind), [.webSearch, .webBrowse, .python])
        XCTAssertTrue(firstAssistant.toolActivities.allSatisfy { $0.status == .completed })
        XCTAssertEqual(firstAssistant.toolTurns.count, 2)

        // Follow-up user turn reuses persistent Python variable `avg` and replays prior tool turns
        chat.prompt = "Now multiply it by 2"
        chat.submit()
        try await waitUntil { !chat.isStreaming && chat.messages.filter { $0.role == .assistant }.count == 2 }

        let secondAssistant = try XCTUnwrap(chat.messages.last(where: { $0.role == .assistant }))
        XCTAssertEqual(secondAssistant.content, "Doubled average is 300.0.")
    }

    @MainActor
    func testEndpointRejectingToolsFallsBackCleanly() async throws {
        MultiTurnAgentProtocol.rejectTools = true
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }

        let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        prefs.baseURL = "https://llm.example.test/v1"
        prefs.model = "legacy-model"

        let chat = ChatController(
            preferences: prefs,
            keychain: TestKeychain(),
            captureService: ScreenCaptureService(permissionCheck: { false }),
            apiClient: OpenAICompatibleClient(session: session)
        )
        defer { chat.reset() }

        chat.prompt = "Hello"
        chat.submit()
        try await waitUntil { !chat.isStreaming }

        let assistant = try XCTUnwrap(chat.messages.last(where: { $0.role == .assistant }))
        XCTAssertEqual(assistant.content, "Fallback answer without tools.")
        XCTAssertEqual(MultiTurnAgentProtocol.llmCalls.count, 2)
        XCTAssertNotNil(MultiTurnAgentProtocol.llmCalls[0]["tools"])
        XCTAssertNil(MultiTurnAgentProtocol.llmCalls[1]["tools"])
    }

    @MainActor
    func testPreferencesToggleToolsAndResetAdvanced() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let prefs = Preferences(defaults: defaults)
        XCTAssertTrue(prefs.webSearchEnabled)
        XCTAssertTrue(prefs.pythonInterpreterEnabled)

        prefs.webSearchEnabled = false
        prefs.pythonInterpreterEnabled = false
        let restored = Preferences(defaults: defaults)
        XCTAssertFalse(restored.webSearchEnabled)
        XCTAssertFalse(restored.pythonInterpreterEnabled)

        XCTAssertTrue(ToolExecutor.toolDefinitions(webSearch: false, pythonInterpreter: false).isEmpty)
        XCTAssertEqual(ToolExecutor.toolDefinitions(webSearch: true, pythonInterpreter: false).map(\.function.name), ["web_search", "web_browse"])
        XCTAssertEqual(ToolExecutor.toolDefinitions(webSearch: false, pythonInterpreter: true).map(\.function.name), ["python"])

        restored.resetAdvanced()
        XCTAssertTrue(restored.webSearchEnabled)
        XCTAssertTrue(restored.pythonInterpreterEnabled)
    }

    @MainActor
    func testStreamingToolCallUpdatesActivityBeforeStreamEndsAndShowsAnalyzingBetweenRounds() async throws {
        StreamingToolPhaseProtocol.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StreamingToolPhaseProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            StreamingToolPhaseProtocol.reset()
        }

        let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        prefs.baseURL = "https://stream-phase.example.test/v1"
        prefs.model = "test-model"

        let chat = ChatController(
            preferences: prefs,
            keychain: TestKeychain(),
            captureService: ScreenCaptureService(permissionCheck: { false }),
            apiClient: OpenAICompatibleClient(session: session),
            toolExecutor: ToolExecutor(webService: WebSearchService(session: session), pythonSession: PythonSession())
        )
        defer { chat.reset() }

        chat.prompt = "Run two python steps"
        chat.submit()

        // 1. Partial content followed by first chunk of a streaming python tool call (stream still open).
        try await waitUntil {
            guard let msg = chat.messages.last(where: { $0.role == .assistant }) else { return false }
            return !msg.content.isEmpty && msg.toolActivities.count == 1 && msg.toolActivities[0].status.isRunning
        }
        let duringFirstStream = try XCTUnwrap(chat.messages.last(where: { $0.role == .assistant }))
        XCTAssertEqual(duringFirstStream.streamingPhase, .runningTool)
        XCTAssertEqual(duringFirstStream.toolActivities[0].kind, .python)
        XCTAssertEqual(
            AssistantLiveActivity.resolve(message: duringFirstStream, isStreaming: true, showThinking: true, streamStalled: false),
            AssistantLiveActivity(icon: "terminal", label: "Running Python…")
        )

        // 2. First python call completes and round 2 pauses before emitting tokens -> Analyzing…
        try await waitUntil {
            guard let msg = chat.messages.last(where: { $0.role == .assistant }) else { return false }
            return msg.toolActivities.count == 1 && msg.toolActivities[0].status == .completed && msg.streamingPhase == .analyzing
        }
        let betweenRounds = try XCTUnwrap(chat.messages.last(where: { $0.role == .assistant }))
        XCTAssertEqual(
            AssistantLiveActivity.resolve(message: betweenRounds, isStreaming: true, showThinking: true, streamStalled: false),
            AssistantLiveActivity(icon: "sparkles", label: "Analyzing…")
        )

        // 3. Round 2 starts streaming a second python tool call -> immediately registers a 2nd running activity.
        try await waitUntil {
            guard let msg = chat.messages.last(where: { $0.role == .assistant }) else { return false }
            return msg.toolActivities.count == 2 && msg.toolActivities[1].status.isRunning
        }
        let duringSecondTool = try XCTUnwrap(chat.messages.last(where: { $0.role == .assistant }))
        XCTAssertEqual(duringSecondTool.toolActivities[0].status, .completed)
        XCTAssertEqual(duringSecondTool.toolActivities[1].kind, .python)
        XCTAssertEqual(
            AssistantLiveActivity.resolve(message: duringSecondTool, isStreaming: true, showThinking: true, streamStalled: false),
            AssistantLiveActivity(icon: "terminal", label: "Running Python…")
        )

        // 4. Completion settles phase and clears the live indicator.
        try await waitUntil { !chat.isStreaming }
        let finalAssistant = try XCTUnwrap(chat.messages.last(where: { $0.role == .assistant }))
        XCTAssertTrue(finalAssistant.isComplete)
        XCTAssertEqual(finalAssistant.streamingPhase, .idle)
        XCTAssertEqual(finalAssistant.toolActivities.count, 2)
        XCTAssertTrue(finalAssistant.toolActivities.allSatisfy { $0.status == .completed })
        XCTAssertNil(AssistantLiveActivity.resolve(message: finalAssistant, isStreaming: false, showThinking: true, streamStalled: true))
    }

    func testAssistantLiveActivityResolutionStates() {
        var msg = ChatMessage(role: .assistant, content: "Let me check that.")
        msg.streamingPhase = .writing
        XCTAssertNil(AssistantLiveActivity.resolve(message: msg, isStreaming: true, showThinking: true, streamStalled: false))
        XCTAssertEqual(
            AssistantLiveActivity.resolve(message: msg, isStreaming: true, showThinking: true, streamStalled: true),
            AssistantLiveActivity(icon: "sparkles", label: "Thinking…")
        )

        msg.toolActivities = [ToolActivity(id: "1", kind: .webSearch, label: "Web search", inputSummary: "", status: .running)]
        XCTAssertEqual(
            AssistantLiveActivity.resolve(message: msg, isStreaming: true, showThinking: true, streamStalled: false),
            AssistantLiveActivity(icon: "magnifyingglass", label: "Searching the web…")
        )

        msg.toolActivities[0].status = .completed
        msg.streamingPhase = .analyzing
        XCTAssertEqual(
            AssistantLiveActivity.resolve(message: msg, isStreaming: true, showThinking: true, streamStalled: false),
            AssistantLiveActivity(icon: "sparkles", label: "Analyzing…")
        )

        // When content is still empty and a tool is actively running, ToolActivityView itself shows it.
        var emptyWithRunningTool = ChatMessage(role: .assistant, content: "")
        emptyWithRunningTool.streamingPhase = .runningTool
        emptyWithRunningTool.toolActivities = [ToolActivity(id: "2", kind: .python, label: "Python", inputSummary: "", status: .running)]
        XCTAssertNil(AssistantLiveActivity.resolve(message: emptyWithRunningTool, isStreaming: true, showThinking: true, streamStalled: false))

        // Once that tool completes before any content arrives, show Analyzing… underneath it.
        emptyWithRunningTool.toolActivities[0].status = .completed
        emptyWithRunningTool.streamingPhase = .analyzing
        XCTAssertEqual(
            AssistantLiveActivity.resolve(message: emptyWithRunningTool, isStreaming: true, showThinking: true, streamStalled: false),
            AssistantLiveActivity(icon: "sparkles", label: "Analyzing…")
        )
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition())
    }
}

private final class StreamingToolPhaseProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var callCount = 0
    private static let lock = NSLock()
    private var scheduled: [DispatchWorkItem] = []

    static func reset() {
        lock.lock()
        callCount = 0
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.callCount += 1
        let round = Self.callCount
        Self.lock.unlock()

        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

        func emit(_ text: String, after delay: TimeInterval, finish: Bool = false) {
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.client?.urlProtocol(self, didLoad: Data(text.utf8))
                if finish {
                    self.client?.urlProtocolDidFinishLoading(self)
                }
            }
            scheduled.append(item)
            DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: item)
        }

        switch round {
        case 1:
            emit("data: {\"choices\":[{\"delta\":{\"content\":\"Let me check with Python.\"}}]}\n\n", after: 0.01)
            emit("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_p1\",\"type\":\"function\",\"function\":{\"name\":\"python\",\"arguments\":\"{\\\"code\\\":\\\"import time; \"}}]}}]}\n\n", after: 0.04)
            emit("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"time.sleep(0.15); 2 + 2\\\"}\"}}]}}]}\n\ndata: [DONE]\n\n", after: 0.30, finish: true)
        case 2:
            // Pause briefly so the test observes `.analyzing` after round 1 completes.
            emit("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_p2\",\"type\":\"function\",\"function\":{\"name\":\"python\",\"arguments\":\"{\\\"code\\\":\"}}]}}]}\n\n", after: 0.25)
            emit("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\"3 + 3\\\"}\"}}]}}]}\n\ndata: [DONE]\n\n", after: 0.50, finish: true)
        default:
            emit("data: {\"choices\":[{\"delta\":{\"content\":\"All done: 4 and 6.\"}}]}\n\ndata: [DONE]\n\n", after: 0.05, finish: true)
        }
    }

    override func stopLoading() {
        scheduled.forEach { $0.cancel() }
        scheduled.removeAll()
    }
}
