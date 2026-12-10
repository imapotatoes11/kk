import Foundation

struct ToolTurnRecord: Equatable, Sendable {
    struct ToolResult: Equatable, Sendable {
        let toolCallID: String
        let toolName: String
        let content: String
    }
    let assistantContent: String?
    let toolCalls: [APIToolCall]
    let results: [ToolResult]
}

struct ChatMessage: Identifiable, Equatable, Sendable {
    enum StreamingPhase: Equatable, Sendable {
        case idle
        case waiting
        case thinking
        case runningTool
        case analyzing
        case writing
    }

    let id: UUID
    let role: Role
    var content: String
    var screenData: Data?
    var additionalScreenData: [Data] = []
    var screenNames: [String] = []
    /// The displays the screen captures show, in the same order, for placing the model's marks.
    var screenDisplays: [CapturedDisplay] = []
    var attachments: [Attachment] = []
    var isComplete = true
    var isInterrupted = false
    var isInferred = false
    var previousVersions: [MessageVersion] = []
    var reasoning = ""
    var generationStartedAt: Date?
    var reasoningStartedAt: Date?
    var reasoningEndedAt: Date?
    var accumulatedThinkingDuration: TimeInterval = 0
    var toolActivities: [ToolActivity] = []
    var toolTurns: [ToolTurnRecord] = []
    /// Live phase of an in-flight assistant turn; `.idle` once complete or stopped.
    var streamingPhase: StreamingPhase = .idle

    var version: MessageVersion {
        MessageVersion(content: content, reasoning: reasoning, generationStartedAt: generationStartedAt,
            reasoningStartedAt: reasoningStartedAt, reasoningEndedAt: reasoningEndedAt,
            accumulatedThinkingDuration: accumulatedThinkingDuration, isInferred: isInferred,
            isInterrupted: isInterrupted, toolActivities: toolActivities, toolTurns: toolTurns)
    }

    func displayingVersion(_ index: Int?) -> ChatMessage {
        guard let index, previousVersions.indices.contains(index) else { return self }
        var message = self
        message.apply(previousVersions[index])
        return message
    }

    mutating func replace(with replacement: ChatMessage) {
        if version != replacement.version { previousVersions.append(version) }
        apply(replacement.version)
        isComplete = replacement.isComplete
        isInterrupted = replacement.isInterrupted
    }

    private mutating func apply(_ version: MessageVersion) {
        content = version.content
        reasoning = version.reasoning
        generationStartedAt = version.generationStartedAt
        reasoningStartedAt = version.reasoningStartedAt
        reasoningEndedAt = version.reasoningEndedAt
        accumulatedThinkingDuration = version.accumulatedThinkingDuration
        isInferred = version.isInferred
        isInterrupted = version.isInterrupted
        toolActivities = version.toolActivities
        toolTurns = version.toolTurns
        streamingPhase = .idle
    }

    func thinkingDuration(at now: Date = .now) -> TimeInterval {
        let current: TimeInterval
        if let reasoningStartedAt {
            current = max(0, (reasoningEndedAt ?? now).timeIntervalSince(reasoningStartedAt))
        } else {
            current = 0
        }
        return accumulatedThinkingDuration + current
    }

    init(id: UUID = UUID(), role: Role, content: String, screenData: Data? = nil, additionalScreenData: [Data] = [], screenNames: [String] = [], screenDisplays: [CapturedDisplay] = [], attachments: [Attachment] = []) {
        self.id = id
        self.screenDisplays = screenDisplays
        self.role = role
        self.content = content
        self.screenData = screenData
        self.additionalScreenData = additionalScreenData
        self.screenNames = screenNames
        self.attachments = attachments
    }
}

enum Role: String, Sendable {
    case user
    case assistant
}
