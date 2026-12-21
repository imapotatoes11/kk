import Foundation

final class ProviderRetryBudget: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int

    init(limit: Int = OpenAICompatibleClient.maxProviderRetries) {
        remaining = max(0, limit)
    }

    func consume() -> Bool {
        lock.withLock {
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
    }

    var remainingCount: Int {
        lock.withLock { remaining }
    }
}

struct OpenAICompatibleClient: Sendable {
    static let maxProviderRetries = 5
    static let defaultRetryDelays: [Duration] = [
        .milliseconds(150),
        .milliseconds(300),
        .milliseconds(600),
        .milliseconds(1000),
        .milliseconds(1500)
    ]

    var session: URLSession = .shared
    var retryDelay: @Sendable (Int) async throws -> Void = { attempt in
        let index = min(max(0, attempt - 1), Self.defaultRetryDelays.count - 1)
        try await Task.sleep(for: Self.defaultRetryDelays[index])
    }

    func streamCompletion(
        request: ChatCompletionRequest,
        configuration: APIConfiguration,
        retryBudget: ProviderRetryBudget? = nil
    ) -> AsyncThrowingStream<CompletionDelta, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var config = configuration
                // Explicit JSON overrides remain authoritative, including null.
                let customReasoning = (try? InferenceParameters.parse(config.customParameters))?.keys.contains("reasoning_effort") == true
                if customReasoning {
                    config.reasoningEffort = nil
                    config.retryWithoutReasoning = false
                } else if let policy = config.reasoningPolicy {
                    let attempt = await policy()
                    config.reasoningEffort = attempt.effort
                    config.retryWithoutReasoning = attempt.trial
                }
                var emitted = false
                var currentRequest = request
                let budget = retryBudget ?? ProviderRetryBudget(limit: Self.maxProviderRetries)
                var triedWithoutTools = false
                var triedWithoutReasoning = false
                var providerRetryAttempt = 0
                do {
                    while true {
                        do {
                            for try await delta in streamOnce(request: currentRequest, configuration: config) {
                                emitted = true
                                continuation.yield(delta)
                            }
                            continuation.finish()
                            return
                        } catch {
                            // Only retry server/response errors before any output. Cancellation,
                            // transport failures and partial answers must never duplicate a request.
                            let responseError: Bool
                            switch error as? KKError {
                            case .server, .unauthorized, .rateLimited, .streamFailed, .invalidResponse: responseError = true
                            default: responseError = false
                            }
                            guard responseError, !Task.isCancelled, !emitted else { throw error }

                            // If the provider explicitly rejects tool definitions, retry once without them.
                            if !triedWithoutTools, let tools = currentRequest.tools, !tools.isEmpty, Self.isToolsRejection(error) {
                                triedWithoutTools = true
                                currentRequest.tools = nil
                                try Task.checkCancellation()
                                continue
                            }

                            if !triedWithoutReasoning, config.retryWithoutReasoning, config.reasoningEffort != nil {
                                triedWithoutReasoning = true
                                await config.onReasoningFailure?()
                                try Task.checkCancellation()
                                config.reasoningEffort = nil
                                continue
                            }

                            guard Self.isRetryableProviderError(error), budget.consume() else { throw error }
                            providerRetryAttempt += 1
                            try Task.checkCancellation()
                            try await retryDelay(providerRetryAttempt)
                            try Task.checkCancellation()
                        }
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func streamOnce(
        request: ChatCompletionRequest,
        configuration: APIConfiguration
    ) -> AsyncThrowingStream<CompletionDelta, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let validated = try configuration.validated()
                    let urlRequest = try makeURLRequest(request: request, configuration: validated)
                    let (bytes, response) = try await session.bytes(for: urlRequest)
                    guard let httpResponse = response as? HTTPURLResponse else {
                        throw KKError.invalidResponse
                    }

                    if !(200..<300).contains(httpResponse.statusCode) {
                        let body = try await collect(bytes)
                        throw serverError(status: httpResponse.statusCode, body: body)
                    }

                    var parser = SSEParser()
                    var rawLines: [String] = []
                    var emittedContent = false
                    var emittedAnswer = false
                    var emittedToolCalls = false
                    var finished = false

                    func consumeLine(_ line: String) throws {
                        rawLines.append(line)
                        let events = parser.consume(line: line)
                        for event in events {
                            if event == "[DONE]" {
                                finished = true
                                break
                            }
                            let emitted = try emit(event: event, continuation: continuation)
                            emittedContent = emittedContent || emitted.any
                            emittedAnswer = emittedAnswer || emitted.answer
                            emittedToolCalls = emittedToolCalls || emitted.toolCalls
                        }
                    }

                    // AsyncBytes.lines omits empty lines on macOS, but SSE uses
                    // them to delimit events. Split the bytes explicitly.
                    var lineBytes: [UInt8] = []
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        if byte == 10 {
                            if lineBytes.last == 13 { lineBytes.removeLast() }
                            try consumeLine(String(decoding: lineBytes, as: UTF8.self))
                            lineBytes.removeAll(keepingCapacity: true)
                            if finished { break }
                        } else {
                            lineBytes.append(byte)
                        }
                    }
                    if !finished && !lineBytes.isEmpty {
                        if lineBytes.last == 13 { lineBytes.removeLast() }
                        try consumeLine(String(decoding: lineBytes, as: UTF8.self))
                    }

                    if !finished {
                        for event in parser.finish() {
                            if event == "[DONE]" {
                                finished = true
                            } else {
                                let emitted = try emit(event: event, continuation: continuation)
                                emittedContent = emittedContent || emitted.any
                                emittedAnswer = emittedAnswer || emitted.answer
                                emittedToolCalls = emittedToolCalls || emitted.toolCalls
                            }
                        }
                    }

                    if emittedContent && !finished {
                        throw KKError.streamFailed("The connection ended before the answer was complete. Please retry.")
                    }
                    if !emittedContent {
                        let rawData = Data(rawLines.joined(separator: "\n").utf8)
                        if let completion = try? JSONDecoder().decode(CompletionResponse.self, from: rawData),
                           let message = completion.choices.first?.message {
                            let hasContent = message.content?.isEmpty == false
                            let hasToolCalls = message.toolCalls?.isEmpty == false
                            if hasContent || hasToolCalls {
                                if let reasoning = message.reasoning, !reasoning.isEmpty {
                                    continuation.yield(.reasoning(reasoning))
                                }
                                if let content = message.content, !content.isEmpty {
                                    continuation.yield(.content(content))
                                    emittedAnswer = true
                                }
                                if let toolCalls = message.toolCalls, !toolCalls.isEmpty {
                                    for (idx, call) in toolCalls.enumerated() {
                                        let normalized = APIToolCallDelta(
                                            index: call.index == 0 && idx > 0 ? idx : call.index,
                                            id: call.id,
                                            type: call.type,
                                            name: call.name,
                                            arguments: call.arguments,
                                            extraContent: call.extraContent
                                        )
                                        continuation.yield(.toolCallDelta(normalized))
                                    }
                                    emittedToolCalls = true
                                }
                            } else {
                                throw KKError.invalidResponse
                            }
                        } else if let apiError = try? JSONDecoder().decode(APIErrorResponse.self, from: rawData),
                                  let message = apiError.error?.message {
                            throw KKError.streamFailed(message)
                        } else {
                            throw KKError.invalidResponse
                        }
                    }

                    guard emittedAnswer || emittedToolCalls else {
                        throw KKError.streamFailed("The provider returned thinking without an answer. Please retry.")
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func makeURLRequest(
        request: ChatCompletionRequest,
        configuration: APIConfiguration
    ) throws -> URLRequest {
        let configuration = try configuration.validated()
        guard let url = configuration.endpointURL else { throw KKError.invalidBaseURL }

        var result = URLRequest(url: url)
        result.httpMethod = "POST"
        result.setValue("application/json", forHTTPHeaderField: "Content-Type")
        result.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if !configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        }
        var body = try InferenceParameters.parse(configuration.customParameters)
        let core = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as! [String: Any]
        body.merge(core) { _, core in core }
        if body["reasoning_effort"] == nil, let effort = configuration.reasoningEffort {
            body["reasoning_effort"] = effort
        }
        result.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return result
    }

    private func emit(event: String, continuation: AsyncThrowingStream<CompletionDelta, Error>.Continuation) throws -> (any: Bool, answer: Bool, toolCalls: Bool) {
        guard let data = event.data(using: .utf8) else { return (false, false, false) }
        if let apiError = try? JSONDecoder().decode(APIErrorResponse.self, from: data),
           let message = apiError.error?.message {
            throw KKError.streamFailed(message)
        }
        guard let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data),
              let delta = chunk.choices.first?.delta else { return (false, false, false) }
        var emitted = false
        var answer = false
        var toolCalls = false
        if let reasoning = delta.reasoning, !reasoning.isEmpty {
            continuation.yield(.reasoning(reasoning))
            emitted = true
        }
        if let content = delta.content, !content.isEmpty {
            continuation.yield(.content(content))
            emitted = true
            answer = true
        }
        if let calls = delta.toolCalls, !calls.isEmpty {
            for call in calls {
                continuation.yield(.toolCallDelta(call))
            }
            emitted = true
            toolCalls = true
        }
        return (emitted, answer, toolCalls)
    }

    private static func isRetryableProviderError(_ error: Error) -> Bool {
        switch error as? KKError {
        case .server(let status, _):
            return status == 408 || (500...599).contains(status)
        case .rateLimited, .invalidResponse, .streamFailed:
            return true
        default:
            return false
        }
    }

    private static func isToolsRejection(_ error: Error) -> Bool {
        guard case .server(let status, let message) = error as? KKError,
              [400, 422].contains(status),
              let lowered = message?.lowercased() else { return false }
        return ["tool", "function calling", "functions"].contains(where: lowered.contains)
    }

    private func collect(_ bytes: URLSession.AsyncBytes) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
        }
        return data
    }

    private func serverError(status: Int, body: Data) -> KKError {
        let message = Self.extractErrorMessage(from: body)
        switch status {
        case 401, 403: return .unauthorized
        case 429: return .rateLimited
        default: return .server(status: status, message: message)
        }
    }

    private static func extractErrorMessage(from body: Data) -> String? {
        if let decoded = try? JSONDecoder().decode(APIErrorResponse.self, from: body),
           let message = decoded.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines),
           !message.isEmpty {
            return message
        }
        // Google Gemini OpenAI-compatible endpoints sometimes wrap errors in a single-element array.
        if let decodedArray = try? JSONDecoder().decode([APIErrorResponse].self, from: body),
           let message = decodedArray.first?.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines),
           !message.isEmpty {
            return message
        }
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            for key in ["message", "detail", "error"] {
                if let text = object[key] as? String {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return String(trimmed.prefix(240)) }
                }
            }
        }
        let plain = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty, !plain.hasPrefix("<"), plain.count <= 240 else { return nil }
        return plain
    }
}
