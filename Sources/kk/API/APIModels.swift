import Foundation

struct ChatCompletionRequest: Encodable, Sendable {
    let model: String
    let messages: [APIMessage]
    let stream: Bool
    var responseFormat: ResponseFormat? = nil
    var tools: [APIToolDefinition]? = nil

    private enum CodingKeys: String, CodingKey {
        case model, messages, stream, tools
        case responseFormat = "response_format"
    }

    struct ResponseFormat: Encodable, Sendable {
        let type: String
        static let jsonObject = Self(type: "json_object")
    }
}

struct APIToolDefinition: Encodable, Equatable, Sendable {
    let type: String
    let function: APIToolFunction

    init(function: APIToolFunction) {
        self.type = "function"
        self.function = function
    }
}

struct APIToolFunction: Encodable, Equatable, Sendable {
    let name: String
    let description: String
    let parameters: JSONValue
}

enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }
}

struct APIToolCall: Codable, Equatable, Sendable {
    let id: String
    let type: String
    let function: FunctionCall
    /// Provider extension metadata echoed back verbatim on subsequent turns (e.g. Gemini's
    /// `extra_content.google.thought_signature`, required to avoid HTTP 400 INVALID_ARGUMENT).
    var extraContent: JSONValue? = nil

    private enum CodingKeys: String, CodingKey {
        case id, type, function
        case extraContent = "extra_content"
    }

    struct FunctionCall: Codable, Equatable, Sendable {
        let name: String
        let arguments: String
    }

    init(id: String, type: String = "function", name: String, arguments: String, extraContent: JSONValue? = nil) {
        self.id = id
        self.type = type
        self.function = FunctionCall(name: name, arguments: arguments)
        self.extraContent = extraContent
    }
}

struct APIToolCallDelta: Decodable, Equatable, Sendable {
    let index: Int
    let id: String?
    let type: String?
    let name: String?
    let arguments: String?
    let extraContent: JSONValue?

    private enum CodingKeys: String, CodingKey {
        case index, id, type, function
        case extraContent = "extra_content"
    }

    private struct FunctionDelta: Decodable {
        let name: String?
        let arguments: String?
    }

    init(index: Int, id: String? = nil, type: String? = nil, name: String? = nil, arguments: String? = nil, extraContent: JSONValue? = nil) {
        self.index = index
        self.id = id
        self.type = type
        self.name = name
        self.arguments = arguments
        self.extraContent = extraContent
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        index = (try? container.decodeIfPresent(Int.self, forKey: .index)) ?? 0
        id = try? container.decodeIfPresent(String.self, forKey: .id)
        type = try? container.decodeIfPresent(String.self, forKey: .type)
        let function = try? container.decodeIfPresent(FunctionDelta.self, forKey: .function)
        name = function?.name
        arguments = function?.arguments
        extraContent = try? container.decodeIfPresent(JSONValue.self, forKey: .extraContent)
    }
}

struct APIMessage: Encodable, Sendable {
    let role: String
    let content: MessageContent?
    var toolCalls: [APIToolCall]? = nil
    var toolCallID: String? = nil
    var name: String? = nil

    private enum CodingKeys: String, CodingKey {
        case role, content, name
        case toolCalls = "tool_calls"
        case toolCallID = "tool_call_id"
    }

    init(
        role: String,
        content: MessageContent?,
        toolCalls: [APIToolCall]? = nil,
        toolCallID: String? = nil,
        name: String? = nil
    ) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.name = name
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        if let content {
            try container.encode(content, forKey: .content)
        } else {
            try container.encodeNil(forKey: .content)
        }
        try container.encodeIfPresent(toolCalls, forKey: .toolCalls)
        try container.encodeIfPresent(toolCallID, forKey: .toolCallID)
        try container.encodeIfPresent(name, forKey: .name)
    }
}

enum MessageContent: Encodable, Sendable {
    case text(String)
    case parts([ContentPart])

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let value):
            try container.encode(value)
        case .parts(let parts):
            try container.encode(parts)
        }
    }
}

enum ContentPart: Encodable, Sendable {
    case text(String)
    case imageURL(String)

    private enum CodingKeys: String, CodingKey {
        case type
        case text
        case imageURL = "image_url"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let value):
            try container.encode("text", forKey: .type)
            try container.encode(value, forKey: .text)
        case .imageURL(let value):
            try container.encode("image_url", forKey: .type)
            try container.encode(["url": value], forKey: .imageURL)
        }
    }
}

struct StreamChunk: Decodable {
    struct Choice: Decodable {
        let delta: AssistantDelta
        let finishReason: String?

        private enum CodingKeys: String, CodingKey {
            case delta
            case finishReason = "finish_reason"
        }
    }

    let choices: [Choice]
}

struct CompletionResponse: Decodable {
    struct Choice: Decodable {
        let message: AssistantDelta
        let finishReason: String?

        private enum CodingKeys: String, CodingKey {
            case message
            case finishReason = "finish_reason"
        }
    }

    let choices: [Choice]
}

enum CompletionDelta: Equatable, Sendable {
    case content(String)
    case reasoning(String)
    case toolCallDelta(APIToolCallDelta)
}

struct AssistantDelta: Decodable {
    let content: String?
    let reasoning: String?
    let toolCalls: [APIToolCallDelta]?

    private enum CodingKeys: String, CodingKey {
        case content, reasoning
        case reasoningContent = "reasoning_content"
        case reasoningDetails = "reasoning_details"
        case toolCalls = "tool_calls"
    }
    private struct ReasoningDetail: Decodable {
        let type: String?
        let text: String?
        let summary: String?
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        content = try? values.decodeIfPresent(String.self, forKey: .content)
        toolCalls = try? values.decodeIfPresent([APIToolCallDelta].self, forKey: .toolCalls)
        let direct = (try? values.decodeIfPresent(String.self, forKey: .reasoningContent))
            ?? (try? values.decodeIfPresent(String.self, forKey: .reasoning))
        let details = (try? values.decodeIfPresent([ReasoningDetail].self, forKey: .reasoningDetails)) ?? []
        let text = details.compactMap { detail -> String? in
            switch detail.type {
            case "reasoning.text": detail.text
            case "reasoning.summary": detail.summary
            default: nil // Encrypted/redacted blocks are not displayable thinking.
            }
        }.joined()
        reasoning = direct?.isEmpty == false ? direct : (text.isEmpty ? nil : text)
    }
}

/// Accumulates streamed tool-call fragments into complete tool calls.
/// Handles providers (such as Gemini's OpenAI-compatible SSE endpoint) that omit or reuse
/// `index: 0` across parallel tool calls, or repeat the full function `name` on follow-up chunks.
struct ToolCallAccumulator: Sendable {
    private struct Partial {
        var id: String = ""
        var type: String = "function"
        var name: String = ""
        var arguments: String = ""
        var extraContent: JSONValue? = nil
    }

    private var entries: [Partial] = []
    private var slotByIndex: [Int: Int] = [:]

    mutating func append(_ delta: APIToolCallDelta) {
        let slot: Int
        if let existingSlot = slotByIndex[delta.index] {
            let existing = entries[existingSlot]
            let hasSameID = delta.id.map { !$0.isEmpty && !existing.id.isEmpty && $0 == existing.id } ?? false
            let hasDifferentID = delta.id.map { !$0.isEmpty && !existing.id.isEmpty && $0 != existing.id } ?? false
            // Only treat a repeated name after complete JSON arguments as a new call when the delta
            // is NOT explicitly tied to the same call ID and carries arguments for a new call (so a
            // final metadata-only chunk attaching `extra_content` / `thought_signature` stays on the call).
            let startsAnotherCallAfterCompleteArgs = !hasSameID
                && delta.name.map { !$0.isEmpty } == true
                && delta.arguments.map { !$0.isEmpty } == true
                && !existing.name.isEmpty
                && Self.isCompleteJSONObject(existing.arguments)
            if hasDifferentID || startsAnotherCallAfterCompleteArgs {
                slot = entries.count
                entries.append(Partial())
                slotByIndex[delta.index] = slot
            } else {
                slot = existingSlot
            }
        } else {
            slot = entries.count
            entries.append(Partial())
            slotByIndex[delta.index] = slot
        }

        var entry = entries[slot]
        if let id = delta.id, !id.isEmpty { entry.id = id }
        if let type = delta.type, !type.isEmpty { entry.type = type }
        if let name = delta.name, !name.isEmpty {
            // Avoid doubling when a provider repeats the complete function name instead of streaming fragments.
            if entry.name != name {
                entry.name += name
            }
        }
        if let arguments = delta.arguments { entry.arguments += arguments }
        if let extraContent = delta.extraContent { entry.extraContent = extraContent }
        entries[slot] = entry
    }

    var isEmpty: Bool { entries.isEmpty }

    func build() -> [APIToolCall] {
        entries.enumerated().compactMap { offset, entry in
            guard !entry.name.isEmpty else { return nil }
            let callID = entry.id.isEmpty ? "call_\(offset)_\(UUID().uuidString.prefix(8))" : entry.id
            return APIToolCall(id: callID, type: entry.type, name: entry.name, arguments: entry.arguments, extraContent: entry.extraContent)
        }
    }

    private static func isCompleteJSONObject(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
              let data = trimmed.data(using: .utf8) else {
            return false
        }
        return (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    }
}

struct APIErrorResponse: Decodable {
    struct APIError: Decodable {
        let message: String?
    }

    let error: APIError?
}
