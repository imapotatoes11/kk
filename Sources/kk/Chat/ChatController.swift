import AppKit
import Combine
import CoreGraphics
import Foundation

@MainActor
final class ChatController: ObservableObject {
    @Published var prompt = ""
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var editingMessageID: UUID?
    @Published var editedPrompt = ""
    private struct ActiveRevision {
        let operation: ConversationRevisionRequest
        let startIndex: Int
        let answerIndex: Int
        let isSingleTurnRetry: Bool
    }
    @Published private(set) var revisionPreview: [ChatMessage]?
    @Published private(set) var revisionProgress: String?
    @Published private(set) var revisionNotice: String?
    @Published private var activeRevision: ActiveRevision?
    private var revisionTask: Task<Void, Never>?
    private var revisionID = UUID()
    private var failedRevision: ConversationRevisionRequest?
    var isRevising: Bool { activeRevision != nil }
    var composerDisabled: Bool { editingMessageID != nil || isRevising || isPreparingScreen }
    var visibleMessages: [ChatMessage] { revisionPreview ?? messages }

    @Published private(set) var screenContextState: ScreenContextState = .disabled
    @Published private(set) var generationState: GenerationState = .idle
    @Published var isPreviewPresented = false
    @Published private(set) var isPreparingScreen = false
    var onCaptureReady: ((ScreenSnapshot) -> Void)?
    var onRemoveScreen: (() -> Bool)?
    var onAnnotate: (() -> Void)?
    var onSubmit: (() -> Void)?
    var onStartRevision: (() -> Void)?
    var onPrepareFollowUp: (() -> Void)?
    var preparePreview: ((Data) -> Data)?
    @Published private var annotatedPreviewData: Data?
    var prepareAdditionalScreens: (() async throws -> [Data])?
    @Published private(set) var additionalScreenData: [Data] = []
    @Published private(set) var capturedScreenNames: [String] = []
    /// The displays being captured, in the same order as the images.
    private(set) var capturedDisplays: [CapturedDisplay] = []
    private var captureAdditionalScreens: [NSScreen] = []
    var prepareScreen: ((Data) async throws -> Data)?
    var onPickFiles: (() -> Void)?
    @Published private(set) var pendingAttachments: [Attachment] = []
    @Published var isDropTargeted = false
    @Published private(set) var attachmentNotice: String?
    private var attachmentTasks: [UUID: Task<Void, Never>] = [:]
    private var attachmentNoticeTask: Task<Void, Never>?
    let diagramRepairs = MermaidRepairStore()
    /// The model's screen marks per answer (experimental).
    let screenAnnotations = AIAnnotationStore()
    /// Rounds of showing the model its marks; a second round runs only after a large correction.
    static let annotationCheckRounds = 2
    /// Returns the Mermaid parser's error, or nil for a valid diagram. Replaceable in tests.
    var validateDiagram: @MainActor (String) async -> String? = { await MermaidRenderer.shared.validate($0) }
    private var diagramTasks: [UUID: Task<Void, Never>] = [:]
    /// Interactive widgets being fixed on request (experimental generative UI).
    let widgetRepairs = MermaidRepairStore()
    private var widgetTasks: [UUID: Task<Void, Never>] = [:]
    let equationRepairs = MathRepairStore()
    private var equationTasks: [UUID: Task<Void, Never>] = [:]
    /// Equations sent in one repair request; more are left to the Fix button.
    static let equationRepairLimit = 12
    private var currentPreparationTask: Task<Void, Never>?
    private var activePreparationID = UUID()

    let preferences: Preferences

    private let keychain: APIKeyStoring
    private let captureService: ScreenCaptureService
    private let captureSnapshot: @Sendable (CGDirectDisplayID?) async throws -> ScreenSnapshot
    private let apiClient: OpenAICompatibleClient
    let toolExecutor: ToolExecutor
    /// Maximum tool-calling rounds within a single assistant turn before forcing a final synthesis.
    static let maxToolRounds = 8
    private var currentCaptureTask: Task<Void, Never>?
    private var currentGenerationTask: Task<Void, Never>?
    private var activeGenerationID = UUID()
    private var activeCaptureID = UUID()
    var screenCaptureSuspended = false
    private var captureScreen: NSScreen?
    private var captureDeniedWithGrantedPreflight = false

    var hasSubmitted: Bool { !messages.isEmpty }
    var isStreaming: Bool { generationState.isStreaming }
    var hasPromptText: Bool { !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasProcessingAttachments: Bool { pendingAttachments.contains(where: \.isProcessing) }
    var readyAttachments: [Attachment] { pendingAttachments.filter(\.isReady) }
    /// Attachments can be sent without a question when that is enabled in Settings → Advanced.
    var canSend: Bool {
        guard !composerDisabled, hasPromptText || (preferences.allowAttachmentOnlySend && !readyAttachments.isEmpty),
              !hasProcessingAttachments, !isStreaming, !isPreparingScreen else { return false }
        switch screenContextState {
        case .capturing: return false
        default: return true
        }
    }

    var currentPreviewData: Data? { isPreviewPresented ? (annotatedPreviewData ?? screenContextState.previewData) : screenContextState.previewData }

    var currentPreviewImages: [Data] { currentPreviewData.map { [$0] + additionalScreenData } ?? [] }

    var endpointHost: String {
        APIConfiguration(baseURL: preferences.baseURL, apiKey: "", model: preferences.model).host ?? "configured endpoint"
    }

    init(
        preferences: Preferences,
        keychain: APIKeyStoring,
        captureService: ScreenCaptureService,
        apiClient: OpenAICompatibleClient,
        toolExecutor: ToolExecutor = ToolExecutor(),
        initialScreenContext: ScreenContextState = .disabled,
        capture: (@Sendable (CGDirectDisplayID?) async throws -> ScreenSnapshot)? = nil
    ) {
        self.preferences = preferences
        self.keychain = keychain
        self.captureService = captureService
        self.captureSnapshot = capture ?? { displayID in try await captureService.captureSnapshot(displayID: displayID) }
        self.apiClient = apiClient
        self.toolExecutor = toolExecutor
        self.screenContextState = initialScreenContext
        markStyleSubscription = Publishers.CombineLatest3(preferences.$screenMarkColor, preferences.$screenMarkTextScale, preferences.$screenMarkLineWidth)
            .map { ScreenMarkStyle(color: $0, textScale: CGFloat($1), lineWidth: CGFloat($2)) }
            .removeDuplicates()
            .sink { [weak self] style in self?.screenAnnotations.markStyle = style }
        staleOverlaySubscription = preferences.$showStaleMarksOnOriginalScreenshot
            .removeDuplicates()
            .sink { [weak self] enabled in self?.screenAnnotations.showStaleMarksOnOriginalScreenshot = enabled }
        reverseArrowSubscription = preferences.$reverseArrowOnAnnotationHover
            .removeDuplicates()
            .sink { [weak self] enabled in self?.screenAnnotations.reverseArrowOnAnnotationHover = enabled }
    }
    private var markStyleSubscription: AnyCancellable?
    private var staleOverlaySubscription: AnyCancellable?
    private var reverseArrowSubscription: AnyCancellable?

    func reset() {
        cancelRevision()
        revisionNotice = nil
        failedRevision = nil
        editingMessageID = nil
        editedPrompt = ""
        currentPreparationTask?.cancel()
        currentPreparationTask = nil
        activePreparationID = UUID()
        isPreparingScreen = false
        currentCaptureTask?.cancel()
        currentGenerationTask?.cancel()
        currentCaptureTask = nil
        currentGenerationTask = nil
        activeGenerationID = UUID()
        activeCaptureID = UUID()
        captureScreen = nil
        captureAdditionalScreens = []
        additionalScreenData = []
        capturedScreenNames = []
        capturedDisplays = []
        captureDeniedWithGrantedPreflight = false
        cancelAttachmentTasks()
        screenAnnotations.reset()
        diagramTasks.values.forEach { $0.cancel() }
        diagramTasks = [:]
        diagramRepairs.reset()
        equationTasks.values.forEach { $0.cancel() }
        equationTasks = [:]
        equationRepairs.reset()
        widgetTasks.values.forEach { $0.cancel() }
        widgetTasks = [:]
        widgetRepairs.reset()
        pendingAttachments = []
        isDropTargeted = false
        attachmentNotice = nil
        prompt = ""
        messages = []
        screenContextState = .disabled
        generationState = .idle
        isPreviewPresented = false
        annotatedPreviewData = nil
        let session = toolExecutor.pythonSession
        Task { await session.reset() }
    }

    func dismiss() {
        reset()
    }

    func beginCapture(for screen: NSScreen, additionalScreens: [NSScreen] = []) {
        guard !screenCaptureSuspended else { return }
        currentCaptureTask?.cancel()
        captureScreen = screen
        captureAdditionalScreens = additionalScreens
        additionalScreenData = []
        annotatedPreviewData = nil
        isPreviewPresented = false
        capturedScreenNames = ([screen] + additionalScreens).map(\.localizedName)
        capturedDisplays = ([screen] + additionalScreens).map(CapturedDisplay.init(screen:))
        let captureID = UUID()
        activeCaptureID = captureID
        guard captureService.hasPassiveAccess, !captureDeniedWithGrantedPreflight else {
            screenContextState = .permissionRequired
            return
        }
        screenContextState = .capturing
        let displayID = DisplayResolver.displayID(for: screen)
        let additionalIDs = additionalScreens.map { DisplayResolver.displayID(for: $0) }
        currentCaptureTask = Task { [weak self, captureService, captureSnapshot] in
            do {
                let snapshot = try await captureSnapshot(displayID)
                var additional: [Data] = []
                for id in additionalIDs {
                    try Task.checkCancellation()
                    additional.append(try await captureSnapshot(id).data)
                }
                try Task.checkCancellation()
                guard let self, self.activeCaptureID == captureID else { return }
                self.additionalScreenData = additional
                self.screenContextState = .ready(snapshot.data)
                self.onCaptureReady?(snapshot)
            } catch is CancellationError {
                return
            } catch let error as KKError {
                guard let self, !Task.isCancelled, self.activeCaptureID == captureID else { return }
                if case .screenCapturePermission = error {
                    // A disagreement between the APIs must not turn polling into repeated requests.
                    self.captureDeniedWithGrantedPreflight = captureService.hasPassiveAccess
                    self.screenContextState = .permissionRequired
                } else {
                    self.screenContextState = .failed(error.localizedDescription)
                }
            } catch {
                guard let self, !Task.isCancelled, self.activeCaptureID == captureID else { return }
                self.screenContextState = .failed(error.localizedDescription)
            }
        }
    }

    func removeScreen() {
        guard !isStreaming, !isPreparingScreen else { return }
        guard onRemoveScreen?() ?? true else { return }
        annotatedPreviewData = nil
        currentCaptureTask?.cancel()
        currentCaptureTask = nil
        activeCaptureID = UUID()
        captureScreen = nil
        captureAdditionalScreens = []
        additionalScreenData = []
        capturedScreenNames = []
        capturedDisplays = []
        isPreviewPresented = false
        screenContextState = .disabled
    }

    func suspendCaptureForPermissionSetup() {
        screenCaptureSuspended = true
        currentCaptureTask?.cancel()
        currentCaptureTask = nil
        activeCaptureID = UUID()
    }

    func requestScreenAccess() {
        captureDeniedWithGrantedPreflight = false
        _ = captureService.requestAccess()
        resumeCaptureIfPermitted()
    }

    func resumeCaptureIfPermitted() {
        guard !screenCaptureSuspended, !isStreaming, case .permissionRequired = screenContextState,
              captureService.hasPassiveAccess, let screen = captureScreen else { return }
        beginCapture(for: screen, additionalScreens: captureAdditionalScreens)
    }

    func refreshScreenAccess() async {
        guard !screenCaptureSuspended, !isStreaming, captureScreen != nil, case .permissionRequired = screenContextState else { return }
        if await captureService.hasAccess() { resumeCaptureIfPermitted() }
    }

    func openSystemSettings() {
        captureService.openSystemSettings()
    }

    func togglePreview() {
        guard let data = screenContextState.previewData, !isPreparingScreen else { return }
        if isPreviewPresented {
            isPreviewPresented = false
            annotatedPreviewData = nil
        } else {
            annotatedPreviewData = preparePreview?(data)
            isPreviewPresented = true
        }
    }

    func submit() {
        guard canSend else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)

        let configuration = preferences.inferenceConfiguration(apiKey: keychain.loadAPIKey() ?? "")

        do {
            _ = try configuration.validated()
        } catch let error as KKError {
            generationState = .error(error)
            return
        } catch {
            generationState = .error(.invalidBaseURL)
            return
        }

        if case .ready(let data) = screenContextState, let prepareScreen {
            isPreparingScreen = true
            let id = UUID()
            activePreparationID = id
            let retainedAdditional = additionalScreenData
            let prepareAdditional = prepareAdditionalScreens
            currentPreparationTask = Task { [weak self] in
                do {
                    // Refresh other displays first, so a failure cannot clear unsent marks.
                    let additional = try await prepareAdditional?() ?? retainedAdditional
                    try Task.checkCancellation()
                    let prepared = try await prepareScreen(data)
                    try Task.checkCancellation()
                    guard let self, self.activePreparationID == id else { return }
                    self.isPreparingScreen = false
                    self.currentPreparationTask = nil
                    self.additionalScreenData = additional
                    self.screenContextState = .ready(prepared)
                    self.send(text: text, configuration: configuration)
                } catch {
                    guard let self, self.activePreparationID == id else { return }
                    self.isPreparingScreen = false
                    self.currentPreparationTask = nil
                    if error is CancellationError { return }
                    self.generationState = .error((error as? KKError) ?? .screenCaptureFailed(error.localizedDescription))
                }
            }
            return
        }
        send(text: text, configuration: configuration)
    }

    private func send(text: String, configuration: APIConfiguration) {
        isPreviewPresented = false
        annotatedPreviewData = nil
        failedRevision = nil
        revisionNotice = nil
        onSubmit?()
        let image: Data?
        if case .ready(let data) = screenContextState {
            image = data
            screenContextState = .sent(data)
        } else { image = nil }

        let attachments = readyAttachments
        cancelAttachmentTasks()
        pendingAttachments = []
        let screens = image.map { [$0] + additionalScreenData } ?? []
        let displays = image == nil ? [] : capturedDisplays
        // Marks need a capture to place them on; without one the model isn't told about them.
        let markScreens = preferences.screenAnnotationsEnabled ? screens.count : 0
        let requestMessages = ChatRequestBuilder.messages(
            for: messages,
            firstImage: nil,
            appendingUserText: text,
            appendingImage: image,
            additionalImages: image == nil ? [] : additionalScreenData,
            appendingAttachments: attachments,
            systemPrompt: systemPrompt(screens: markScreens)
        )
        let webEnabled = preferences.webSearchEnabled
        let pythonEnabled = preferences.pythonInterpreterEnabled
        let activeTools = ToolExecutor.toolDefinitions(webSearch: webEnabled, pythonInterpreter: pythonEnabled)

        currentGenerationTask?.cancel()
        let generationID = UUID()
        activeGenerationID = generationID
        prompt = ""
        messages.append(ChatMessage(role: .user, content: text, screenData: image, additionalScreenData: image == nil ? [] : additionalScreenData,
            screenNames: image == nil ? [] : capturedScreenNames, screenDisplays: displays, attachments: attachments))
        let assistantID = UUID()
        var assistant = ChatMessage(id: assistantID, role: .assistant, content: "")
        assistant.generationStartedAt = .now
        assistant.isComplete = false
        assistant.streamingPhase = .waiting
        messages.append(assistant)
        generationState = .streaming

        currentGenerationTask = Task { [weak self, apiClient, toolExecutor] in
            defer {
                if self?.activeGenerationID == generationID {
                    self?.finishThinking()
                    self?.onPrepareFollowUp?()
                }
            }
            do {
                var workingMessages = requestMessages
                let retryBudget = ProviderRetryBudget()
                for round in 0...Self.maxToolRounds {
                    try Task.checkCancellation()
                    let roundTools = (round < Self.maxToolRounds && !activeTools.isEmpty) ? activeTools : nil
                    let roundRequest = ChatCompletionRequest(
                        model: configuration.model,
                        messages: workingMessages,
                        stream: true,
                        tools: roundTools
                    )
                    var turnContent = ""
                    var turnReasoning = ""
                    var accumulator = ToolCallAccumulator()
                    let activityBase: Int
                    if let index = self?.messages.firstIndex(where: { $0.id == assistantID }) {
                        activityBase = self?.messages[index].toolActivities.count ?? 0
                        if round > 0 {
                            self?.messages[index].streamingPhase = .analyzing
                        }
                    } else {
                        activityBase = 0
                    }

                    for try await delta in apiClient.streamCompletion(request: roundRequest, configuration: configuration, retryBudget: retryBudget) {
                        try Task.checkCancellation()
                        guard let self, self.activeGenerationID == generationID else { return }
                        if let index = self.messages.firstIndex(where: { $0.id == assistantID }) {
                            var updated = self.messages[index]
                            if Self.applyStreamDelta(
                                delta,
                                round: round,
                                roundActivityBase: activityBase,
                                turnContent: &turnContent,
                                turnReasoning: &turnReasoning,
                                accumulator: &accumulator,
                                to: &updated
                            ) {
                                self.messages[index] = updated
                            }
                        }
                    }

                    guard let self, self.activeGenerationID == generationID else { return }
                    let calls = accumulator.build()
                    guard !calls.isEmpty else { break }

                    // Populate full parsed arguments for running tool activities before executing.
                    if let index = self.messages.firstIndex(where: { $0.id == assistantID }) {
                        var updated = self.messages[index]
                        Self.finalizeInitialToolActivities(for: calls, baseIndex: activityBase, into: &updated.toolActivities)
                        updated.streamingPhase = .runningTool
                        self.messages[index] = updated
                    }

                    // Execute all tool calls in this round concurrently (preserving original order).
                    let outcomes = await self.executeToolCalls(
                        calls,
                        executor: toolExecutor,
                        webEnabled: webEnabled,
                        pythonEnabled: pythonEnabled,
                        onUpdate: { [weak self] index, activity in
                            guard let self, self.activeGenerationID == generationID,
                                  let msgIdx = self.messages.firstIndex(where: { $0.id == assistantID }) else { return }
                            let actIdx = activityBase + index
                            guard self.messages[msgIdx].toolActivities.indices.contains(actIdx) else { return }
                            var updated = activity
                            updated.id = self.messages[msgIdx].toolActivities[actIdx].id
                            self.messages[msgIdx].toolActivities[actIdx] = updated
                        }
                    )

                    try Task.checkCancellation()
                    guard self.activeGenerationID == generationID else { return }

                    let assistantMsgContent: MessageContent? = turnContent.isEmpty ? nil : .text(turnContent)
                    workingMessages.append(APIMessage(role: "assistant", content: assistantMsgContent, toolCalls: calls))
                    var recordResults: [ToolTurnRecord.ToolResult] = []
                    for outcome in outcomes {
                        workingMessages.append(APIMessage(
                            role: "tool",
                            content: .text(outcome.contentForModel),
                            toolCallID: outcome.toolCallID,
                            name: outcome.toolName
                        ))
                        recordResults.append(ToolTurnRecord.ToolResult(
                            toolCallID: outcome.toolCallID,
                            toolName: outcome.toolName,
                            content: outcome.contentForModel
                        ))
                    }
                    if let index = self.messages.firstIndex(where: { $0.id == assistantID }) {
                        self.messages[index].toolTurns.append(ToolTurnRecord(
                            assistantContent: turnContent.isEmpty ? nil : turnContent,
                            toolCalls: calls,
                            results: recordResults
                        ))
                        self.messages[index].streamingPhase = .analyzing
                    }
                }

                guard let self else { return }
                guard self.activeGenerationID == generationID else { return }
                if let index = self.messages.firstIndex(where: { $0.id == assistantID }) {
                    self.messages[index].isComplete = true
                    self.messages[index].streamingPhase = .idle
                }
                if markScreens > 0 {
                    // Runs before the answer counts as finished, so Stop cancels it and the
                    // follow-up capture and drawing canvas wait until the marks are placed.
                    self.checkAnswer(assistantID)
                    try await self.placeScreenAnnotations(for: assistantID, request: requestMessages, images: screens,
                        displays: displays, configuration: configuration, generationID: generationID)
                    guard self.activeGenerationID == generationID else { return }
                    self.generationState = .completed
                    self.currentGenerationTask = nil
                } else {
                    self.generationState = .completed
                    self.currentGenerationTask = nil
                    self.checkAnswer(assistantID)
                }
            } catch is CancellationError {
                guard let self else { return }
                guard self.activeGenerationID == generationID else { return }
                if let index = self.messages.firstIndex(where: { $0.id == assistantID }) {
                    Self.settleRunningToolActivities(in: &self.messages[index], reason: "Cancelled")
                }
                self.generationState = .completed
                self.currentGenerationTask = nil
            } catch let error as KKError {
                guard let self else { return }
                guard self.activeGenerationID == generationID else { return }
                if let index = self.messages.firstIndex(where: { $0.id == assistantID }) {
                    Self.settleRunningToolActivities(in: &self.messages[index], reason: error.localizedDescription)
                }
                self.generationState = .error(error)
                self.currentGenerationTask = nil
            } catch let error as URLError {
                guard let self else { return }
                guard self.activeGenerationID == generationID else { return }
                if let index = self.messages.firstIndex(where: { $0.id == assistantID }) {
                    Self.settleRunningToolActivities(in: &self.messages[index], reason: error.localizedDescription)
                }
                self.generationState = .error(.network(error.localizedDescription))
                self.currentGenerationTask = nil
            } catch {
                guard let self else { return }
                guard self.activeGenerationID == generationID else { return }
                if let index = self.messages.firstIndex(where: { $0.id == assistantID }) {
                    Self.settleRunningToolActivities(in: &self.messages[index], reason: error.localizedDescription)
                }
                self.generationState = .error(.streamFailed(error.localizedDescription))
                self.currentGenerationTask = nil
            }
        }
    }

    func stop() {
        if isRevising {
            let active = activeRevision
            let preview = revisionPreview
            cancelRevision()
            if let active, active.isSingleTurnRetry, let preview, preview.indices.contains(active.answerIndex) {
                var partial = preview[active.answerIndex]
                let hasContent = !partial.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if hasContent {
                    Self.settleRunningToolActivities(in: &partial, reason: "Stopped")
                    if partial.reasoningStartedAt != nil && partial.reasoningEndedAt == nil {
                        partial.reasoningEndedAt = .now
                    }
                    partial.isComplete = false
                    partial.isInterrupted = true
                    partial.streamingPhase = .idle
                    messages[active.answerIndex].replace(with: partial)
                    revisionNotice = nil
                    failedRevision = nil
                    generationState = .completed
                    registerStoppedScreenAnnotations(messages[active.answerIndex].id)
                    checkAnswer(messages[active.answerIndex].id)
                    onPrepareFollowUp?()
                    return
                } else {
                    // Empty or thinking-only retry: discard it and return to the previous completed response.
                    revisionNotice = nil
                    failedRevision = nil
                    generationState = .completed
                    for message in messages where message.role == .assistant { checkAnswer(message.id) }
                    onPrepareFollowUp?()
                    return
                }
            }
            revisionNotice = "Revision cancelled. The original conversation was kept."
            failedRevision = nil
            generationState = .completed
            for message in messages where message.role == .assistant { checkAnswer(message.id) }
            onPrepareFollowUp?()
            return
        }
        guard isStreaming else { return }
        let stoppedID = messages.last(where: { $0.role == .assistant })?.id
        defer { if let stoppedID { checkAnswer(stoppedID) } }
        // Tool updates are ignored once the generation ID rotates, so settle spinners now.
        if let stoppedID, let index = messages.firstIndex(where: { $0.id == stoppedID }) {
            Self.settleRunningToolActivities(in: &messages[index], reason: "Stopped")
            if !messages[index].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                messages[index].isInterrupted = true
            }
        }
        if let stoppedID { registerStoppedScreenAnnotations(stoppedID) }
        finishThinking()
        activeGenerationID = UUID()
        currentGenerationTask?.cancel()
        currentGenerationTask = nil
        generationState = .completed
        onPrepareFollowUp?()
    }

    func retry() {
        if let failedRevision { startRevision(failedRevision); return }
        if !hasSubmitted { submit(); return }
        guard let lastUser = messages.last(where: { $0.role == .user }) else { return }
        guard !isStreaming, !composerDisabled else { return }
        let configuration = preferences.inferenceConfiguration(apiKey: keychain.loadAPIKey() ?? "")
        do { _ = try configuration.validated() }
        catch { generationState = .error((error as? KKError) ?? .invalidBaseURL); return }
        currentCaptureTask?.cancel()
        activeCaptureID = UUID()
        if let lastIndex = messages.lastIndex(where: { $0.role == .assistant }) {
            screenAnnotations.remove(messages[lastIndex].id)
            diagramTasks.removeValue(forKey: messages[lastIndex].id)?.cancel()
            equationTasks.removeValue(forKey: messages[lastIndex].id)?.cancel()
            widgetTasks.removeValue(forKey: messages[lastIndex].id)?.cancel()
            messages.remove(at: lastIndex)
        }
        if messages.last?.role == .user { messages.removeLast() }
        capturedScreenNames = lastUser.screenNames
        capturedDisplays = lastUser.screenDisplays
        additionalScreenData = lastUser.additionalScreenData
        screenContextState = lastUser.screenData.map(ScreenContextState.ready) ?? .disabled
        cancelAttachmentTasks()
        pendingAttachments = lastUser.attachments
        send(text: lastUser.content, configuration: configuration)
    }

    var isMultiTurn: Bool { messages.filter { $0.role == .user }.count >= 2 }

    var clipboardTranscript: String {
        messages.filter { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.attachments.isEmpty }
            .map { message in
                let attached = message.attachments.map { "_Attached: \($0.filename) (\($0.detail))_" }
                let content = message.role == .assistant ? AIAnnotationParser.stripping(message.content) : message.content
                let body = ([content] + attached).filter { !$0.isEmpty }.joined(separator: "\n\n")
                return "## \(message.role == .user ? "You" : "kk")\n\n\(body)"
            }
            .joined(separator: "\n\n")
    }

    // MARK: - Conversation revisions

    func userIndex(forResponse responseID: UUID) -> Int? {
        guard let index = messages.firstIndex(where: { $0.id == responseID }), index > 0,
              messages[index].role == .assistant, messages[index - 1].role == .user else { return nil }
        return index - 1
    }

    func beginEditing(responseID: UUID) {
        guard !isStreaming, !composerDisabled, let index = userIndex(forResponse: responseID),
              messages[index + 1].isComplete || messages[index + 1].isInterrupted else { return }
        failedRevision = nil
        editedPrompt = messages[index].content
        editingMessageID = messages[index].id
    }

    func cancelEditing() {
        editingMessageID = nil
        editedPrompt = ""
    }

    var canSendEdit: Bool {
        guard let id = editingMessageID, let user = messages.first(where: { $0.id == id }) else { return false }
        return !editedPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !user.attachments.isEmpty
    }

    func sendEdit() {
        guard canSendEdit, let id = editingMessageID,
              let index = messages.firstIndex(where: { $0.id == id }), index + 1 < messages.count else { return }
        startRevision(ConversationRevisionRequest(responseID: messages[index + 1].id, editedPrompt: editedPrompt.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    func retry(responseID: UUID) {
        guard !isStreaming, !composerDisabled, let index = userIndex(forResponse: responseID),
              messages[index + 1].isComplete || messages[index + 1].isInterrupted else { return }
        startRevision(ConversationRevisionRequest(responseID: responseID, editedPrompt: nil))
    }

    private func cancelRevision() {
        revisionID = UUID()
        revisionTask?.cancel()
        revisionTask = nil
        activeRevision = nil
        revisionPreview = nil
        revisionProgress = nil
    }

    private static func blankRevisionAnswer(from original: ChatMessage) -> ChatMessage {
        var answer = original
        answer.previousVersions.append(original.version)
        answer.content = ""
        answer.reasoning = ""
        answer.generationStartedAt = .now
        answer.reasoningStartedAt = nil
        answer.reasoningEndedAt = nil
        answer.accumulatedThinkingDuration = 0
        answer.toolActivities = []
        answer.toolTurns = []
        answer.isComplete = false
        answer.isInterrupted = false
        answer.streamingPhase = .waiting
        return answer
    }

    private func startRevision(_ operation: ConversationRevisionRequest) {
        guard !isStreaming, !isRevising, !isPreparingScreen, let start = userIndex(forResponse: operation.responseID) else { return }
        let configuration = preferences.inferenceConfiguration(apiKey: keychain.loadAPIKey() ?? "")
        do { _ = try configuration.validated() }
        catch { generationState = .error((error as? KKError) ?? .invalidBaseURL); return }
        let original = messages
        let startAnswerIndex = start + 1
        let isSingleTurnRetry = operation.editedPrompt == nil && startAnswerIndex == original.count - 1
        // Pause diagram repair before taking over these messages. A late repair must not
        // overwrite a revision or mutate the source branch during the transaction.
        for message in original {
            diagramTasks.removeValue(forKey: message.id)?.cancel()
            equationTasks.removeValue(forKey: message.id)?.cancel()
            widgetTasks.removeValue(forKey: message.id)?.cancel()
        }
        diagramRepairs.reset()
        equationRepairs.reset()
        widgetRepairs.reset()
        screenAnnotations.hide()
        onStartRevision?()
        cancelEditing()
        failedRevision = nil
        let id = UUID()
        revisionID = id
        revisionNotice = nil
        activeRevision = ActiveRevision(
            operation: operation,
            startIndex: start,
            answerIndex: startAnswerIndex,
            isSingleTurnRetry: isSingleTurnRetry
        )
        revisionProgress = isSingleTurnRetry ? nil : "Revising answer…"
        var initialPreview = original
        if let prompt = operation.editedPrompt {
            var replacement = initialPreview[start]
            replacement.content = prompt
            replacement.isInferred = false
            initialPreview[start].replace(with: replacement)
        }
        initialPreview[startAnswerIndex] = Self.blankRevisionAnswer(from: original[startAnswerIndex])
        revisionPreview = initialPreview
        generationState = .streaming
        revisionTask = Task { [weak self, apiClient] in
            guard let self else { return }
            var revised = original
            var assessor = ConversationRevision.Assessor(client: apiClient, configuration: configuration)
            do {
                if let prompt = operation.editedPrompt {
                    var replacement = revised[start]
                    replacement.content = prompt
                    replacement.isInferred = false
                    revised[start].replace(with: replacement)
                }
                for userIndex in stride(from: start, to: original.count - 1, by: 2) {
                    try Task.checkCancellation()
                    guard self.revisionID == id else { return }
                    let answerIndex = userIndex + 1
                    var needsAnswer = true
                    if userIndex > start {
                        self.revisionProgress = "Checking later turn \(userIndex / 2 + 1)…"
                        let assessment = try await assessor.assess(original: original, revised: revised, userIndex: userIndex)
                        if assessment.prompt != original[userIndex].content {
                            var replacement = revised[userIndex]
                            replacement.content = assessment.prompt
                            replacement.isInferred = true
                            revised[userIndex].replace(with: replacement)
                        }
                        needsAnswer = assessment.regenerateAnswer || !original[answerIndex].isComplete
                    }
                    guard self.revisionID == id else { return }
                    if needsAnswer {
                        self.revisionProgress = (isSingleTurnRetry && userIndex == start)
                            ? nil
                            : (userIndex == start ? "Revising answer…" : "Revising later answer \(userIndex / 2 + 1)…")
                        var answer = Self.blankRevisionAnswer(from: original[answerIndex])
                        var startPreview = revised
                        startPreview[answerIndex] = answer
                        self.revisionPreview = startPreview
                        let webEnabled = self.preferences.webSearchEnabled
                        let pythonEnabled = self.preferences.pythonInterpreterEnabled
                        let activeTools = ToolExecutor.toolDefinitions(webSearch: webEnabled, pythonInterpreter: pythonEnabled)
                        var workingMessages = ChatRequestBuilder.messages(
                            for: Array(revised[...userIndex]),
                            firstImage: nil,
                            systemPrompt: self.systemPrompt(screens: self.preferences.screenAnnotationsEnabled && revised[userIndex].screenData != nil ? 1 + revised[userIndex].additionalScreenData.count : 0)
                        )
                        let retryBudget = ProviderRetryBudget()
                        for round in 0...Self.maxToolRounds {
                            try Task.checkCancellation()
                            let roundTools = (round < Self.maxToolRounds && !activeTools.isEmpty) ? activeTools : nil
                            let request = ChatCompletionRequest(model: configuration.model, messages: workingMessages, stream: true, tools: roundTools)
                            var turnContent = ""
                            var turnReasoning = ""
                            var accumulator = ToolCallAccumulator()
                            let activityBase = answer.toolActivities.count
                            if round > 0 {
                                answer.streamingPhase = .analyzing
                                var preview = revised
                                preview[answerIndex] = answer
                                self.revisionPreview = preview
                            }
                            for try await delta in apiClient.streamCompletion(request: request, configuration: configuration, retryBudget: retryBudget) {
                                try Task.checkCancellation()
                                guard self.revisionID == id else { return }
                                if Self.applyStreamDelta(
                                    delta,
                                    round: round,
                                    roundActivityBase: activityBase,
                                    turnContent: &turnContent,
                                    turnReasoning: &turnReasoning,
                                    accumulator: &accumulator,
                                    to: &answer
                                ) {
                                    var preview = revised
                                    preview[answerIndex] = answer
                                    self.revisionPreview = preview
                                }
                            }
                            try Task.checkCancellation()
                            guard self.revisionID == id else { return }
                            let calls = accumulator.build()
                            guard !calls.isEmpty else { break }
                            Self.finalizeInitialToolActivities(for: calls, baseIndex: activityBase, into: &answer.toolActivities)
                            answer.streamingPhase = .runningTool
                            var preview = revised
                            preview[answerIndex] = answer
                            self.revisionPreview = preview

                            let outcomes = await self.executeToolCalls(
                                calls,
                                executor: self.toolExecutor,
                                webEnabled: webEnabled,
                                pythonEnabled: pythonEnabled,
                                onUpdate: { index, activity in
                                    // A cancelled revision must not resurrect its preview.
                                    guard self.revisionID == id else { return }
                                    let actIdx = activityBase + index
                                    guard answer.toolActivities.indices.contains(actIdx) else { return }
                                    var updated = activity
                                    updated.id = answer.toolActivities[actIdx].id
                                    answer.toolActivities[actIdx] = updated
                                    var p = revised
                                    p[answerIndex] = answer
                                    self.revisionPreview = p
                                }
                            )
                            try Task.checkCancellation()
                            guard self.revisionID == id else { return }
                            workingMessages.append(APIMessage(role: "assistant", content: turnContent.isEmpty ? nil : .text(turnContent), toolCalls: calls))
                            var recordResults: [ToolTurnRecord.ToolResult] = []
                            for outcome in outcomes {
                                workingMessages.append(APIMessage(role: "tool", content: .text(outcome.contentForModel), toolCallID: outcome.toolCallID, name: outcome.toolName))
                                recordResults.append(ToolTurnRecord.ToolResult(toolCallID: outcome.toolCallID, toolName: outcome.toolName, content: outcome.contentForModel))
                            }
                            answer.toolTurns.append(ToolTurnRecord(assistantContent: turnContent.isEmpty ? nil : turnContent, toolCalls: calls, results: recordResults))
                            answer.streamingPhase = .analyzing
                            var postToolPreview = revised
                            postToolPreview[answerIndex] = answer
                            self.revisionPreview = postToolPreview
                        }
                        try Task.checkCancellation()
                        guard self.revisionID == id else { return }
                        answer.isComplete = true
                        answer.isInterrupted = false
                        answer.streamingPhase = .idle
                        if answer.reasoningStartedAt != nil && answer.reasoningEndedAt == nil { answer.reasoningEndedAt = .now }
                        revised[answerIndex].replace(with: answer)
                    }
                    try Task.checkCancellation()
                    guard self.revisionID == id else { return }
                    self.revisionPreview = revised
                }
                try Task.checkCancellation()
                guard self.revisionID == id else { return }
                self.messages = revised
                self.activeRevision = nil
                self.revisionPreview = nil
                self.revisionProgress = nil
                self.revisionTask = nil
                self.generationState = .completed
                for message in revised where message.role == .assistant { self.checkAnswer(message.id) }
                self.registerScreenAnnotations(in: revised)
            } catch {
                guard self.revisionID == id, !Task.isCancelled else { return }
                self.activeRevision = nil
                self.revisionPreview = nil
                self.revisionProgress = nil
                self.revisionTask = nil
                self.failedRevision = operation
                self.revisionNotice = "Revision failed. The original conversation was kept."
                self.generationState = .error((error as? KKError) ?? .streamFailed("Revision failed. The original conversation was kept. \(error.localizedDescription)"))
                for message in self.messages where message.role == .assistant { self.checkAnswer(message.id) }
            }
        }
    }

    private static func applyStreamDelta(
        _ delta: CompletionDelta,
        round: Int,
        roundActivityBase: Int,
        turnContent: inout String,
        turnReasoning: inout String,
        accumulator: inout ToolCallAccumulator,
        to message: inout ChatMessage
    ) -> Bool {
        switch delta {
        case .content(let text):
            if message.reasoningStartedAt != nil && message.reasoningEndedAt == nil {
                message.reasoningEndedAt = .now
            }
            if round > 0 && turnContent.isEmpty && !message.content.isEmpty && !message.content.hasSuffix("\n") {
                message.content.append("\n\n")
            }
            turnContent.append(text)
            message.content.append(text)
            message.streamingPhase = .writing
            return true
        case .reasoning(let text):
            if let started = message.reasoningStartedAt, let ended = message.reasoningEndedAt {
                message.accumulatedThinkingDuration += max(0, ended.timeIntervalSince(started))
                message.reasoningStartedAt = .now
                message.reasoningEndedAt = nil
            } else if message.reasoningStartedAt == nil {
                message.reasoningStartedAt = .now
            }
            if round > 0 && turnReasoning.isEmpty && !message.reasoning.isEmpty && !message.reasoning.hasSuffix("\n") {
                message.reasoning.append("\n\n")
            }
            turnReasoning.append(text)
            message.reasoning.append(text)
            message.streamingPhase = .thinking
            return true
        case .toolCallDelta(let tcDelta):
            var changed = false
            if message.reasoningStartedAt != nil && message.reasoningEndedAt == nil {
                message.reasoningEndedAt = .now
                changed = true
            }
            if message.streamingPhase != .runningTool {
                message.streamingPhase = .runningTool
                changed = true
            }
            accumulator.append(tcDelta)
            if syncStreamingToolActivities(from: accumulator, baseIndex: roundActivityBase, into: &message.toolActivities) {
                changed = true
            }
            return changed
        }
    }

    private static func syncStreamingToolActivities(
        from accumulator: ToolCallAccumulator,
        baseIndex: Int,
        into activities: inout [ToolActivity]
    ) -> Bool {
        let streamedCalls = accumulator.build()
        var changed = false
        for (offset, call) in streamedCalls.enumerated() {
            let actIdx = baseIndex + offset
            var candidate = ToolExecutor.initialActivity(for: call)
            if activities.indices.contains(actIdx) {
                let existing = activities[actIdx]
                let shouldRefreshSummary = candidate.kind != .python && !candidate.inputSummary.isEmpty && existing.inputSummary != candidate.inputSummary
                if existing.kind != candidate.kind || existing.label != candidate.label || shouldRefreshSummary || !existing.status.isRunning {
                    candidate.id = existing.id
                    activities[actIdx] = candidate
                    changed = true
                }
            } else {
                activities.append(uniqueInitialActivity(for: call))
                changed = true
            }
        }
        return changed
    }

    private static func finalizeInitialToolActivities(
        for calls: [APIToolCall],
        baseIndex: Int,
        into activities: inout [ToolActivity]
    ) {
        let targetCount = baseIndex + calls.count
        if activities.count > targetCount {
            activities.removeSubrange(targetCount...)
        }
        for (offset, call) in calls.enumerated() {
            let actIdx = baseIndex + offset
            var activity = ToolExecutor.initialActivity(for: call)
            if activities.indices.contains(actIdx) {
                activity.id = activities[actIdx].id
                activities[actIdx] = activity
            } else {
                activities.append(uniqueInitialActivity(for: call))
            }
        }
    }

    private static func settleRunningToolActivities(in message: inout ChatMessage, reason: String) {
        for actIdx in message.toolActivities.indices where message.toolActivities[actIdx].status.isRunning {
            message.toolActivities[actIdx].status = .failed(reason)
        }
        message.streamingPhase = .idle
    }

    private static func uniqueInitialActivity(for call: APIToolCall) -> ToolActivity {
        var activity = ToolExecutor.initialActivity(for: call)
        activity.id = "\(call.id)#\(UUID().uuidString)"
        return activity
    }

    private func executeToolCalls(
        _ calls: [APIToolCall],
        executor: ToolExecutor,
        webEnabled: Bool,
        pythonEnabled: Bool,
        onUpdate: @MainActor (Int, ToolActivity) -> Void
    ) async -> [ToolExecutor.ExecutionOutcome] {
        var results = Array<ToolExecutor.ExecutionOutcome?>(repeating: nil, count: calls.count)
        await withTaskGroup(of: (Int, ToolExecutor.ExecutionOutcome).self) { group in
            for (index, call) in calls.enumerated() {
                group.addTask {
                    let outcome = await executor.execute(call, webSearchEnabled: webEnabled, pythonEnabled: pythonEnabled)
                    return (index, outcome)
                }
            }
            for await (index, outcome) in group {
                results[index] = outcome
                onUpdate(index, outcome.activity)
            }
        }
        return results.compactMap { $0 }
    }

    private func systemPrompt(screens: Int) -> String {
        KKCopy.systemPrompt(
            diagrams: preferences.renderDiagrams,
            generativeUI: preferences.generativeUIEnabled,
            screenAnnotations: screens,
            preferredMarkColor: preferences.screenMarkColor,
            customInstructions: preferences.customInstructions,
            webSearch: preferences.webSearchEnabled,
            pythonInterpreter: preferences.pythonInterpreterEnabled
        )
    }

    // MARK: - Screen marks

    /// Reads the finished answer's marks, has the model check them on its own capture, and shows
    /// them. Errors in checking keep the first placement; cancellation (Stop) propagates.
    private func placeScreenAnnotations(for messageID: UUID, request: [APIMessage], images: [Data], displays: [CapturedDisplay],
                                        configuration: APIConfiguration, generationID: UUID) async throws {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        let content = messages[index].content
        let blocks = AIAnnotationParser.blocks(in: content)
        guard !blocks.isEmpty else { return }
        var marks = AIAnnotationParser.annotations(in: content).filter { $0.display < images.count }
        let verify = preferences.verifyScreenAnnotations && !marks.isEmpty
        screenAnnotations.register(AIAnnotationStore.Entry(messageID: messageID, marks: marks, displays: displays, images: images,
            phase: verify ? .checking(pass: 1) : .ready(.skipped), codes: Set(blocks.map { MermaidExtractor.key($0.code) })))
        guard !marks.isEmpty else { return }
        var verification = AIAnnotationStore.Verification.skipped
        if verify {
            var corrected = false
            rounds: for round in 1...Self.annotationCheckRounds {
                screenAnnotations.update(messageID) { $0.phase = .checking(pass: round) }
                let reply: String
                do {
                    reply = try await requestAnnotationCheck(marks, answer: content, request: request, images: images, displays: displays, configuration: configuration)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    verification = corrected ? .corrected : .unverified("Couldn't check placement: \(error.localizedDescription)")
                    break rounds
                }
                try Task.checkCancellation()
                guard activeGenerationID == generationID else { return }
                switch AIAnnotationParser.verdict(reply) {
                case .confirmed:
                    verification = corrected ? .corrected : .verified
                    break rounds
                case .corrected(let fixed):
                    let valid = fixed.filter { $0.display < images.count }
                    guard !valid.isEmpty else {
                        verification = corrected ? .corrected : .unverified("The check didn't return usable marks.")
                        break rounds
                    }
                    let moved = AIAnnotationParser.largestMove(from: marks, to: valid)
                    marks = valid
                    corrected = true
                    verification = .corrected
                    replaceScreenAnnotations(valid, in: messageID)
                    // Small nudges don't need another look; large moves get one more round.
                    if moved < 40 { break rounds }
                case .unclear:
                    verification = corrected ? .corrected : .unverified("The placement check was inconclusive.")
                    break rounds
                }
            }
        }
        screenAnnotations.update(messageID) {
            $0.marks = marks
            $0.phase = .ready(verification)
        }
        screenAnnotations.show(messageID)
    }

    private func requestAnnotationCheck(_ marks: [AIAnnotation], answer: String, request: [APIMessage], images: [Data],
                                        displays: [CapturedDisplay], configuration: APIConfiguration) async throws -> String {
        let indices = Array(Set(marks.map(\.display))).sorted()
        let widths = displays.map(\.frame.width)
        // Drawn exactly as the user will see them: same colors, text size, and line weight.
        let style = screenAnnotations.markStyle
        let composites: [(Int, Data)] = try await Task.detached(priority: .userInitiated) {
            let colored = AIAnnotationStore.colored(marks, mode: style.color, images: images)
            return try indices.compactMap { index -> (Int, Data)? in
                guard index < images.count, let image = ImageProcessor.cgImage(from: images[index]),
                      let drawn = AIAnnotationRenderer.verificationImage(colored.filter { $0.display == index }, on: image,
                        displayWidth: index < widths.count ? widths[index] : nil, markStyle: style) else { return nil }
                return (index, try ImageProcessor.jpegData(from: drawn, longEdge: 2048, quality: 0.82))
            }
        }.value
        guard !composites.isEmpty else { throw KKError.screenCaptureFailed("Couldn't draw the marks for checking.") }
        var parts: [ContentPart] = [.text(KKCopy.screenAnnotationVerificationPrompt + (images.count > 1 ? " Each image is labeled with its display index." : "")
            + " Marks tagged with an id are yours; any other drawings were made by the user.")]
        for (index, data) in composites {
            if images.count > 1 { parts.append(.text("Display \(index):")) }
            parts.append(.imageURL("data:image/jpeg;base64,\(data.base64EncodedString())"))
        }
        let check = ChatCompletionRequest(model: configuration.model, messages: request + [
            APIMessage(role: "assistant", content: .text(answer)),
            APIMessage(role: "user", content: .parts(parts))
        ], stream: true)
        var reply = ""
        for try await delta in apiClient.streamCompletion(request: check, configuration: configuration) {
            try Task.checkCancellation()
            if case .content(let text) = delta { reply += text }
        }
        return reply
    }

    private func replaceScreenAnnotations(_ marks: [AIAnnotation], in messageID: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        let updated = AIAnnotationParser.replacingBlocks(in: messages[index].content, with: marks)
        messages[index].content = updated
        screenAnnotations.update(messageID) { entry in
            entry.marks = marks
            entry.codes.formUnion(AIAnnotationParser.blocks(in: updated).map { MermaidExtractor.key($0.code) })
        }
    }

    /// Answers whose marks weren't checked (stopped or revised) still get a card with Preview
    /// and Show, without appearing on screen by themselves.
    private func registerStoppedScreenAnnotations(_ messageID: UUID) {
        if case .checking = screenAnnotations.entries[messageID]?.phase {
            screenAnnotations.update(messageID) { $0.phase = .ready(.unverified("Stopped before checking placement.")) }
            return
        }
        registerScreenAnnotations(in: messages, only: messageID, reason: "Stopped before checking placement.")
    }

    private func registerScreenAnnotations(in conversation: [ChatMessage], only: UUID? = nil, reason: String = "Not checked after revising.") {
        guard preferences.screenAnnotationsEnabled else { return }
        for (index, message) in conversation.enumerated() where message.role == .assistant && (only == nil || message.id == only) {
            let blocks = AIAnnotationParser.blocks(in: message.content)
            guard !blocks.isEmpty, index > 0 else { continue }
            let codes = Set(blocks.map { MermaidExtractor.key($0.code) })
            if let existing = screenAnnotations.entries[message.id], existing.codes.isSuperset(of: codes) { continue }
            let user = conversation[index - 1]
            let images = user.screenData.map { [$0] + user.additionalScreenData } ?? []
            let marks = AIAnnotationParser.annotations(in: message.content).filter { $0.display < images.count }
            screenAnnotations.register(AIAnnotationStore.Entry(messageID: message.id, marks: marks, displays: user.screenDisplays,
                images: images, phase: .ready(marks.isEmpty ? .skipped : .unverified(reason)), codes: codes))
        }
    }

    /// Checks a finished answer's diagrams and equations, repairing what can't render.
    func checkAnswer(_ messageID: UUID) {
        checkDiagrams(in: messageID)
        checkEquations(in: messageID)
    }

    // MARK: - Diagrams

    /// Checks the finished answer's Mermaid diagrams. Each one that fails to parse gets a single
    /// hidden repair request; a valid fix replaces the diagram in the message, so copies and
    /// follow-up requests use it too.
    func checkDiagrams(in messageID: UUID) {
        guard preferences.renderDiagrams, diagramTasks[messageID] == nil,
              let index = messages.firstIndex(where: { $0.id == messageID }), messages[index].role == .assistant else { return }
        var codes: [String] = []
        for block in MermaidExtractor.blocks(in: messages[index].content) {
            let key = MermaidExtractor.key(block.code)
            if !key.isEmpty && !codes.contains(key) && diagramRepairs.status(for: key) == nil { codes.append(key) }
        }
        guard !codes.isEmpty else { return }
        // Mark diagrams first, so views show progress rather than a brief error.
        codes.forEach { diagramRepairs.set($0, .checking) }
        let question = messages[..<index].last(where: { $0.role == .user })?.content ?? ""
        let repair = preferences.repairDiagrams
        let configuration = preferences.inferenceConfiguration(apiKey: keychain.loadAPIKey() ?? "")
        diagramTasks[messageID] = Task { [weak self] in
            for code in codes {
                guard let self, !Task.isCancelled else { return }
                let validationError = await self.validateDiagram(code)
                guard !Task.isCancelled else { return }
                guard let error = validationError else {
                    self.diagramRepairs.set(code, nil)
                    continue
                }
                guard !Task.isCancelled else { return }
                guard repair else {
                    self.diagramRepairs.set(code, .failed(error))
                    continue
                }
                self.diagramRepairs.set(code, .repairing)
                let fixed = await self.requestDiagramRepair(code: code, error: error, question: question, configuration: configuration)
                guard !Task.isCancelled else { return }
                if let fixed, fixed != code, await self.validateDiagram(fixed) == nil, !Task.isCancelled,
                   self.replaceDiagram(code, with: fixed, in: messageID) {
                    self.diagramRepairs.set(code, nil)
                } else if !Task.isCancelled {
                    self.diagramRepairs.set(code, .failed(error))
                }
            }
            self?.diagramTasks[messageID] = nil
        }
    }

    private func requestDiagramRepair(code: String, error: String, question: String, configuration: APIConfiguration) async -> String? {
        var prompt = "This Mermaid diagram fails to parse.\n\nParser error:\n```\n\(error.prefix(1_000))\n```\n\nDiagram:\n```mermaid\n\(code)\n```"
        let context = question.trimmingCharacters(in: .whitespacesAndNewlines)
        if !context.isEmpty { prompt += "\n\nThe diagram answers this question: \(context.prefix(600))" }
        let request = ChatCompletionRequest(model: configuration.model, messages: [
            APIMessage(role: "system", content: .text(KKCopy.diagramRepairPrompt)),
            APIMessage(role: "user", content: .text(prompt))
        ], stream: true)
        var reply = ""
        do {
            for try await delta in apiClient.streamCompletion(request: request, configuration: configuration) {
                if case .content(let text) = delta { reply += text }
            }
        } catch {
            return nil
        }
        return MermaidExtractor.diagram(inReply: reply)
    }

    private func replaceDiagram(_ original: String, with fixed: String, in messageID: UUID) -> Bool {
        guard let index = messages.firstIndex(where: { $0.id == messageID }),
              let updated = MermaidExtractor.replacing(original, with: fixed, in: messages[index].content) else { return false }
        messages[index].content = updated
        return true
    }

    // MARK: - Equations

    /// Checks the finished answer's math. Equations that still can't render after compatibility
    /// fixes get one hidden repair request together; a valid fix replaces the equation in the
    /// message, so copies and follow-up requests use it too.
    func checkEquations(in messageID: UUID) {
        guard preferences.repairMath, equationTasks[messageID] == nil,
              let index = messages.firstIndex(where: { $0.id == messageID }), messages[index].role == .assistant else { return }
        let failures = MathMarkdown.failures(in: messages[index].content).filter { equationRepairs.status(for: $0.source) == nil }
        guard !failures.isEmpty else { return }
        repairEquations(failures, in: messageID)
    }

    /// Fixes one equation on request, such as from its Fix button. Works with automatic
    /// repair off, since the user asked for it.
    func repairEquation(_ source: String) {
        guard !isStreaming, !isRevising else { return }
        for message in messages.reversed() where message.role == .assistant && equationTasks[message.id] == nil {
            let matching = MathMarkdown.failures(in: message.content).filter { MathMarkdown.key($0.source) == MathMarkdown.key(source) }
            if !matching.isEmpty {
                repairEquations(matching, in: message.id)
                return
            }
        }
    }

    private func repairEquations(_ failures: [MathMarkdown.Failure], in messageID: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        let batch = Array(failures.prefix(Self.equationRepairLimit))
        // Mark equations first, so their views show progress immediately.
        batch.forEach { equationRepairs.set($0.source, .repairing) }
        let question = messages[..<index].last(where: { $0.role == .user })?.content ?? ""
        let configuration = preferences.inferenceConfiguration(apiKey: keychain.loadAPIKey() ?? "")
        equationTasks[messageID] = Task { [weak self] in
            guard let self else { return }
            let fixes = await self.requestEquationRepairs(batch, question: question, configuration: configuration)
            guard !Task.isCancelled else {
                for failure in batch where self.equationRepairs.status(for: failure.source) == .repairing {
                    self.equationRepairs.set(failure.source, nil)
                }
                return
            }
            for (failure, fix) in zip(batch, fixes) {
                if let fix, MathMarkdown.renders(fix, display: failure.display),
                   self.replaceEquation(failure.source, with: fix, in: messageID) {
                    self.equationRepairs.set(failure.source, nil)
                } else {
                    self.equationRepairs.set(failure.source, .failed(failure.error))
                }
            }
            self.equationTasks[messageID] = nil
        }
    }

    /// One request for all the equations. Returns a fix per equation, in order, or nil where
    /// the reply has none.
    private func requestEquationRepairs(_ failures: [MathMarkdown.Failure], question: String, configuration: APIConfiguration) async -> [String?] {
        var prompt = failures.count == 1
            ? "This LaTeX math fails to render."
            : "These \(failures.count) LaTeX math expressions fail to render. Fix each one."
        for (number, failure) in failures.enumerated() {
            prompt += "\n\n\(number + 1). \(failure.display ? "Display" : "Inline") math. Renderer error: \(failure.error.prefix(300))\n```latex\n\(failure.body.prefix(4_000))\n```"
        }
        let context = question.trimmingCharacters(in: .whitespacesAndNewlines)
        if !context.isEmpty { prompt += "\n\nThe math is part of an answer to this question: \(context.prefix(600))" }
        let request = ChatCompletionRequest(model: configuration.model, messages: [
            APIMessage(role: "system", content: .text(KKCopy.mathRepairPrompt)),
            APIMessage(role: "user", content: .text(prompt))
        ], stream: true)
        var reply = ""
        do {
            for try await delta in apiClient.streamCompletion(request: request, configuration: configuration) {
                if case .content(let text) = delta { reply += text }
            }
        } catch {
            return failures.map { _ in nil }
        }
        let blocks = MermaidExtractor.fencedBlocks(in: reply).map { MathMarkdown.strippingDelimiters($0.code) }
        if blocks.count == failures.count { return blocks.map { $0.isEmpty ? nil : $0 } }
        if failures.count == 1 {
            let bare = MathMarkdown.strippingDelimiters(blocks.first ?? reply)
            return [bare.isEmpty ? nil : bare]
        }
        return failures.map { _ in nil }
    }

    private func replaceEquation(_ source: String, with fix: String, in messageID: UUID) -> Bool {
        guard let index = messages.firstIndex(where: { $0.id == messageID }),
              let updated = MathMarkdown.replacing(source, withBody: fix, in: messages[index].content) else { return false }
        messages[index].content = updated
        return true
    }

    // MARK: - Widgets

    /// Fixes an interactive widget whose script failed, on the user's request. One hidden
    /// request; a fix replaces the widget in the message, so copies and follow-ups use it too.
    func repairWidget(_ code: String, error: String) {
        guard !isStreaming, !isRevising, widgetRepairs.status(for: code) != .repairing else { return }
        let key = MermaidExtractor.key(code)
        guard let message = messages.last(where: { message in
            message.role == .assistant && MermaidExtractor.fencedBlocks(in: message.content)
                .contains { $0.language == GenerativeUI.language && MermaidExtractor.key($0.code) == key }
        }) else { return }
        let messageID = message.id
        widgetTasks[messageID]?.cancel()
        widgetRepairs.set(key, .repairing)
        let configuration = preferences.inferenceConfiguration(apiKey: keychain.loadAPIKey() ?? "")
        let question = messages.prefix { $0.id != messageID }.last(where: { $0.role == .user })?.content ?? ""
        widgetTasks[messageID] = Task { [weak self, apiClient] in
            var prompt = "This interactive widget fails when it runs.\n\nError:\n```\n\(error.prefix(1_000))\n```\n\nWidget:\n```kk-ui\n\(key.prefix(40_000))\n```"
            let context = question.trimmingCharacters(in: .whitespacesAndNewlines)
            if !context.isEmpty { prompt += "\n\nThe widget is part of an answer to this question: \(context.prefix(600))" }
            let request = ChatCompletionRequest(model: configuration.model, messages: [
                APIMessage(role: "system", content: .text(KKCopy.widgetRepairPrompt)),
                APIMessage(role: "user", content: .text(prompt))
            ], stream: true)
            var reply = ""
            do {
                for try await delta in apiClient.streamCompletion(request: request, configuration: configuration) {
                    if case .content(let text) = delta { reply += text }
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.widgetRepairs.set(key, .failed(error.localizedDescription))
                self.widgetTasks[messageID] = nil
                return
            }
            guard let self, !Task.isCancelled else { return }
            let fences = MermaidExtractor.fencedBlocks(in: reply)
            let fixed = MermaidExtractor.key((fences.first { $0.language == GenerativeUI.language } ?? fences.first)?.code ?? "")
            if !fixed.isEmpty, fixed != key, let index = self.messages.firstIndex(where: { $0.id == messageID }),
               let updated = MermaidExtractor.replacing(key, with: fixed, in: self.messages[index].content, language: GenerativeUI.language) {
                self.messages[index].content = updated
                self.widgetRepairs.set(key, nil)
            } else {
                self.widgetRepairs.set(key, .failed("The model didn't return a corrected widget."))
            }
            self.widgetTasks[messageID] = nil
        }
    }

    // MARK: - Attachments

    /// Adds files or pasted data. Each one loads in the background; sending waits for them.
    func addAttachments(_ sources: [AttachmentSource]) {
        guard !sources.isEmpty, !isPreparingScreen else { return }
        let room = AttachmentLimits.maxPerTurn - pendingAttachments.count
        if sources.count > room {
            showAttachmentNotice("You can attach up to \(AttachmentLimits.maxPerTurn) files per question.")
        }
        let options = preferences.attachmentOptions
        for source in sources.prefix(max(0, room)) {
            let attachment = Attachment(filename: source.filename, kind: source.expectedKind)
            let id = attachment.id
            pendingAttachments.append(attachment)
            let progress: @Sendable (String) -> Void = { [weak self] message in
                Task { @MainActor in self?.updateAttachment(id) { if $0.isProcessing { $0.status = .processing(message) } } }
            }
            attachmentTasks[id] = Task { [weak self] in
                // A detached task doesn't inherit cancellation, so forward it to stop OCR early.
                let work = Task.detached(priority: .userInitiated) {
                    Result { try AttachmentLoader.load(source, options: options, progress: progress) }
                }
                let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
                guard let self, !Task.isCancelled else { return }
                self.attachmentTasks[id] = nil
                self.updateAttachment(id) { attachment in
                    switch result {
                    case .success(let loaded):
                        attachment.kind = loaded.kind
                        attachment.content = loaded.content
                        attachment.status = .ready
                    case .failure(let error):
                        attachment.status = .failed((error as? LocalizedError)?.errorDescription ?? "Couldn't read this file")
                    }
                }
            }
        }
    }

    /// Returns true when the pasteboard held attachments (files, images, or PDF data).
    @discardableResult
    func addAttachments(from pasteboard: NSPasteboard) -> Bool {
        let sources = AttachmentPasteboard.sources(from: pasteboard)
        if !sources.isEmpty {
            addAttachments(sources)
            return true
        }
        return AttachmentPasteboard.receivePromisedFiles(from: pasteboard) { [weak self] sources in self?.addAttachments(sources) }
    }

    func removeAttachment(_ id: UUID) {
        attachmentTasks[id]?.cancel()
        attachmentTasks[id] = nil
        pendingAttachments.removeAll { $0.id == id }
    }

    func pickFiles() {
        guard !isPreparingScreen else { return }
        onPickFiles?()
    }

    private func updateAttachment(_ id: UUID, _ change: (inout Attachment) -> Void) {
        guard let index = pendingAttachments.firstIndex(where: { $0.id == id }) else { return }
        change(&pendingAttachments[index])
    }

    private func cancelAttachmentTasks() {
        attachmentTasks.values.forEach { $0.cancel() }
        attachmentTasks = [:]
    }

    private func showAttachmentNotice(_ message: String) {
        attachmentNotice = message
        attachmentNoticeTask?.cancel()
        attachmentNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.attachmentNotice = nil
        }
    }

    private func finishThinking() {
        guard let index = messages.lastIndex(where: { $0.role == .assistant }),
              messages[index].reasoningStartedAt != nil,
              messages[index].reasoningEndedAt == nil else { return }
        messages[index].reasoningEndedAt = .now
    }

}
