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
    var isInferred = false
    var previousVersions: [MessageVersion] = []
    var reasoning = ""
    var generationStartedAt: Date?
    var reasoningStartedAt: Date?
    var reasoningEndedAt: Date?
    var toolActivities: [ToolActivity] = []
    var toolTurns: [ToolTurnRecord] = []

    var version: MessageVersion {
        MessageVersion(content: content, reasoning: reasoning, generationStartedAt: generationStartedAt,
            reasoningStartedAt: reasoningStartedAt, reasoningEndedAt: reasoningEndedAt, isInferred: isInferred,
            toolActivities: toolActivities, toolTurns: toolTurns)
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
    }

    private mutating func apply(_ version: MessageVersion) {
        content = version.content
        reasoning = version.reasoning
        generationStartedAt = version.generationStartedAt
        reasoningStartedAt = version.reasoningStartedAt
        reasoningEndedAt = version.reasoningEndedAt
        isInferred = version.isInferred
        toolActivities = version.toolActivities
        toolTurns = version.toolTurns
    }

    func thinkingDuration(at now: Date = .now) -> TimeInterval {
        guard let reasoningStartedAt else { return 0 }
        return max(0, (reasoningEndedAt ?? now).timeIntervalSince(reasoningStartedAt))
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
