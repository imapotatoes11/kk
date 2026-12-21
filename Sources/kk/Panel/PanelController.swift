import AppKit
import Combine
import OSLog
import SwiftUI

@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    private(set) var panel: KKPanel?
    private var screen: NSScreen?
    private let preferences: Preferences
    private var preferenceSubscription: AnyCancellable?
    private var lastPopupSize: PopupSize
    private var lastPlacementSelection: PlacementSelection
    private(set) var expandsToFit = false
    private var expansionAnchor: NSRect?
    private var hasExpanded = false
    private var responseContentHeight: CGFloat?
    private var responseWidth: CGFloat?
    private var responseStreaming = false
    private var layoutUpdate: Task<Void, Never>?
    private var lastOpeningWidth: CGFloat = 0
    private var minimumContentHeight: CGFloat = 64
    private var frameAnimation: Task<Void, Never>?
    private var animationTarget: NSRect?
    private let alignmentGuides = PanelAlignmentGuides()
    let originalOutline = OriginalPlacementOutlineController()
    private(set) var isDragging = false
    private(set) var currentSnap: PanelSnapResult?
    private var dragScreen: NSScreen?
    /// The latest blank-space scan: quiet cells, where kk may go, and the chosen spot.
    private struct BlankPlacement: Sendable {
        let map: BlankMap
        let region: CGRect
        let base: CGRect
        let original: CGRect
    }
    private var blankPlacement: BlankPlacement?
    var hasBlankPlacement: Bool { blankPlacement != nil }
    /// The window the user was working in when kk opened. Blank-space placement avoids it.
    var avoidedWindowFrame: CGRect?
    /// Reliably known focused-editor or caret bounds in global AppKit coordinates, if provided.
    /// Never requests additional permissions.
    var protectedEditorRect: CGRect?
    private var placementTask: Task<Void, Never>?
    private var modelPlacementTask: Task<Void, Never>?
    private(set) var hasTypedInInvocation = false
    private(set) var lastPlacementDecision: PlacementDecisionResult?
    enum PlacementOutcome: Equatable, Sendable {
        case heuristicOnly(reason: String)
        case moved(winnerLabel: String, margin: Float?, answerMass: Float, latencyMs: Double, totalMs: Double)
        case keptOriginal(winnerLabel: String, margin: Float?, answerMass: Float, latencyMs: Double, totalMs: Double, fallbackReason: String?)
        case timedOut(budgetMs: Int, elapsedMs: Double)
        case failed(reason: String, elapsedMs: Double)
    }
    private(set) var lastPlacementOutcome: PlacementOutcome?
    private static let placementLog = Logger(subsystem: "dev.kw2.kk", category: "placement")
    let earlyTyping = EarlyTypingBuffer()
    private var placementID = UUID()
    private let placementCapture: @Sendable (CGDirectDisplayID?) async throws -> CGImage
    private let placementScorer: (any PlacementScoring)?
    private let placementStorageDirectory: URL
    private let placementDeadlineOverride: Duration?
    var onDismiss: (() -> Void)?
    var annotationLayerActive = false {
        didSet { applyWindowAppearance(); if isVisible { applyLayout() } }
    }
    /// The model's marks are on screen. kk floats so it stays above them.
    var screenMarksActive = false {
        didSet { if oldValue != screenMarksActive { applyWindowAppearance() } }
    }
    /// Where kk moved to uncover the model's marks. Layout keeps it there until the marks are
    /// hidden or the user moves or resizes kk.
    private var dodgedFrame: NSRect?
    private(set) var isPeeking = false
    private(set) var hasUserResized = false

    var isVisible: Bool { panel?.isVisible == true }
    var isAnimatingLayout: Bool { frameAnimation != nil }
    var alignmentGuidesVisible: Bool { alignmentGuides.panel?.isVisible == true }
    static let expansionDuration: TimeInterval = 0.28
    /// The narrowest kk gets, by manual resizing or blank-space placement.
    static let minimumWidth: CGFloat = 360
    /// The shortest a chat with answers gets, so the answer and composer stay usable.
    static let minimumChatHeight: CGFloat = 220
    /// The smallest usable size for the current content. Kept here because the hosting view's
    /// layout resets the window's own `minSize`.
    private(set) var minimumSize = NSSize(width: minimumWidth, height: 56)

    init(
        preferences: Preferences = Preferences(),
        placementCapture: @escaping @Sendable (CGDirectDisplayID?) async throws -> CGImage = { try await ScreenCaptureService().capturePlacementImage(displayID: $0) },
        placementScorer: (any PlacementScoring)? = nil,
        placementStorageDirectory: URL = PlacementStorage.defaultBaseDirectory,
        placementDeadlineOverride: Duration? = nil
    ) {
        self.preferences = preferences
        self.placementCapture = placementCapture
        self.placementScorer = placementScorer
        self.placementStorageDirectory = placementStorageDirectory
        self.placementDeadlineOverride = placementDeadlineOverride
        lastPopupSize = preferences.popupSize
        lastPlacementSelection = preferences.placementSelection
        super.init()
        earlyTyping.onUserTyping = { [weak self] in self?.notifyUserTyping() }
        preferenceSubscription = preferences.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.applyPreferences() }
    }

    func show(rootView: AnyView, on screen: NSScreen, cursorLocation: NSPoint? = nil) {
        dodgedFrame = nil
        setPeeking(false)
        endDrag(restoreLayout: false)
        stopFrameAnimation()
        self.screen = screen
        hasUserResized = false
        expandsToFit = false
        expansionAnchor = nil
        hasExpanded = false
        responseContentHeight = nil
        responseWidth = nil
        responseStreaming = false
        blankPlacement = nil
        lastPlacementDecision = nil
        lastPlacementOutcome = nil
        hasTypedInInvocation = false
        originalOutline.hide()
        lastOpeningWidth = preferences.openingWidth
        minimumContentHeight = preferences.popupSize == .compact ? 56 : 121
        lastPopupSize = preferences.popupSize

        let panel = panel ?? makePanel()
        // Keep keys typed while the question field is still being created and placed.
        earlyTyping.begin(for: panel)
        applyWindowAppearance()
        let hostingView = PanelHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        let compact = preferences.popupSize == .compact
        panel.setFrame(PanelPositioning.initialFrame(
            on: screen,
            contentHeight: compact ? 56 : 121,
            contentWidth: preferences.openingWidth,
            position: preferences.popupOpeningPosition,
            cursor: cursorLocation ?? NSEvent.mouseLocation
        ), display: false)
        panel.minSize.width = min(preferences.openingWidth, screen.visibleFrame.width - 32)
        minimumSize = NSSize(width: panel.minSize.width, height: minimumContentHeight)
        panel.maxSize = NSSize(width: max(UIConstants.panelWidth, preferences.openingWidth), height: UIConstants.panelMaxHeight)
        panel.focusPrompt()
        NSApp.activate(ignoringOtherApps: true)
        moveToBlankSpace()
    }

    func hide() {
        dodgedFrame = nil
        setPeeking(false)
        earlyTyping.end()
        cancelPlacement()
        blankPlacement = nil
        lastPlacementDecision = nil
        lastPlacementOutcome = nil
        originalOutline.hide()
        endDrag(restoreLayout: false)
        stopFrameAnimation()
        panel?.orderOut(nil)
    }

    /// Called on the first keystroke or text edit during an invocation so the panel never moves while typing.
    func notifyUserTyping() {
        guard !hasTypedInInvocation else { return }
        hasTypedInInvocation = true
        cancelModelPlacement()
    }

    /// Re-scan only on explicit open/send events, never on streaming tokens.
    func moveToBlankSpace() {
        cancelPlacement()
        originalOutline.hide()
        lastPlacementDecision = nil
        lastPlacementOutcome = nil
        hasTypedInInvocation = false
        // A size or position the user chose by hand stays put for follow-up questions.
        guard !hasUserResized else { return }
        guard preferences.placeInBlankSpace, let panel, panel.isVisible,
              let screen = panel.screen ?? screen else { return }
        let displayID = DisplayResolver.displayID(for: screen)
        let screenFrame = screen.frame, visibleFrame = screen.visibleFrame
        let safeBounds = automaticBounds(on: screen)
        let preferred = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let avoided = avoidedWindowFrame
        let protectedRect = protectedEditorRect
        let width = min(preferences.openingWidth, visibleFrame.width - 32)
        let minimum = CGSize(width: min(Self.minimumWidth, width), height: Self.minimumChatHeight)
        let id = placementID
        let selection = preferences.placementSelection
        lastPlacementSelection = selection
        let scorer = placementScorer
        let storageDir = placementStorageDirectory
        let deadlineOverride = placementDeadlineOverride
        placementTask = Task { @MainActor [weak self, placementCapture] in
            do {
                let image = try await placementCapture(displayID)
                try Task.checkCancellation()
                let placement = await Task.detached(priority: .userInitiated) { () -> BlankPlacement? in
                    guard let map = BlankSpaceFinder.map(from: image, screenFrame: screenFrame, visibleFrame: visibleFrame) else { return nil }
                    let region = BlankSpaceFinder.allowedRegion(in: map.bounds.intersection(safeBounds), avoiding: avoided,
                        minimum: minimum)
                    // Score a typical chat height, so the spot also has room to grow after sending.
                    let probe = BlankSpaceFinder.placement(of: CGSize(width: width, height: min(region.height, 360)),
                        in: map, region: region, avoiding: avoided, near: preferred)
                    return BlankPlacement(map: map, region: region, base: probe, original: probe)
                }.value
                try Task.checkCancellation()
                guard let self, self.placementID == id, self.preferences.placeInBlankSpace,
                      self.isVisible, !self.isDragging,
                      let currentScreen = self.panel?.screen,
                      DisplayResolver.displayID(for: currentScreen) == displayID,
                      currentScreen.frame == screenFrame, currentScreen.visibleFrame == visibleFrame else { return }
                self.placementTask = nil
                guard let placement else { return }
                self.stopFrameAnimation()
                self.blankPlacement = placement
                self.hasUserResized = false
                self.applyLayout()

                // Optional local decision-model refinement: never downloads, never blocks cold loads,
                // runs at most one off-main-thread inference, and applies only before deadline & typing.
                guard let spec = selection.modelSpec, let scorer else {
                    return
                }
                guard !self.hasTypedInInvocation else {
                    self.recordPlacementOutcome(.heuristicOnly(reason: "typed_before_model"), modelID: spec.id)
                    return
                }
                guard self.preferences.placementSelection == selection else {
                    self.recordPlacementOutcome(.heuristicOnly(reason: "selection_changed"), modelID: spec.id)
                    return
                }
                guard PlacementStorage.isModelReady(spec, baseDirectory: storageDir) else {
                    self.recordPlacementOutcome(.heuristicOnly(reason: "model_not_ready"), modelID: spec.id)
                    return
                }
                let isWarm = await scorer.isModelLoaded(spec)
                guard !Task.isCancelled, self.placementID == id else { return }
                guard isWarm else {
                    self.recordPlacementOutcome(.heuristicOnly(reason: "cold"), modelID: spec.id)
                    return
                }
                guard !self.hasTypedInInvocation else {
                    self.recordPlacementOutcome(.heuristicOnly(reason: "typed_after_warm_check"), modelID: spec.id)
                    return
                }
                guard self.preferences.placementSelection == selection,
                      self.isVisible, !self.isDragging, !self.hasUserResized, !self.expandsToFit else {
                    self.recordPlacementOutcome(.heuristicOnly(reason: "panel_state_changed"), modelID: spec.id)
                    return
                }

                let budgetDuration = deadlineOverride ?? .milliseconds(spec.deadlineMilliseconds)
                let budgetMs = Self.roundedMilliseconds(from: budgetDuration)
                self.modelPlacementTask = Task { @MainActor [weak self] in
                    let prepStart = ContinuousClock.now
                    let candidateSet = await Task.detached(priority: .userInitiated) {
                        PlacementCandidateGenerator.candidates(
                            original: placement.original,
                            map: placement.map,
                            region: placement.region,
                            screenFrame: screenFrame,
                            visibleFrame: visibleFrame,
                            avoidedWindow: avoided,
                            protectedRect: protectedRect
                        )
                    }.value
                    guard let self, self.placementID == id else { return }
                    guard !Task.isCancelled else {
                        self.modelPlacementTask = nil
                        return
                    }
                    guard !self.hasTypedInInvocation else {
                        self.modelPlacementTask = nil
                        self.recordPlacementOutcome(.heuristicOnly(reason: "typed_during_candidates"), modelID: spec.id)
                        return
                    }
                    guard let bundle = await Task.detached(priority: .userInitiated, operation: {
                        PlacementOverlayRenderer.render(screenshot: image, candidateSet: candidateSet)
                    }).value else {
                        if self.placementID == id {
                            self.modelPlacementTask = nil
                            self.recordPlacementOutcome(.heuristicOnly(reason: "overlay_render_failed"), modelID: spec.id)
                        }
                        return
                    }
                    let prepMs = Self.elapsedMilliseconds(since: prepStart)
                    guard self.placementID == id else { return }
                    guard !Task.isCancelled else {
                        self.modelPlacementTask = nil
                        return
                    }
                    guard !self.hasTypedInInvocation else {
                        self.modelPlacementTask = nil
                        self.recordPlacementOutcome(.heuristicOnly(reason: "typed_before_score"), modelID: spec.id)
                        return
                    }

                    // Start the scoring budget after candidate generation and overlay rendering
                    // so CPU drawing overhead does not eat into the model inference deadline.
                    let scoreStart = ContinuousClock.now
                    let deadlineAt = scoreStart.advanced(by: budgetDuration)
                    let attempt = await Self.scoreWithinDeadline(
                        scorer: scorer,
                        bundle: bundle,
                        spec: spec,
                        deadlineAt: deadlineAt
                    )
                    let scoreElapsedMs = Self.elapsedMilliseconds(since: scoreStart)
                    let totalMs = prepMs + scoreElapsedMs
                    guard self.placementID == id else { return }
                    self.modelPlacementTask = nil

                    let output: PlacementScoreOutput
                    switch attempt {
                    case .scored(let scored):
                        output = scored
                    case .timedOut:
                        self.recordPlacementOutcome(.timedOut(budgetMs: budgetMs, elapsedMs: totalMs), modelID: spec.id, prepMs: prepMs)
                        return
                    case .cancelled:
                        if self.hasTypedInInvocation {
                            self.recordPlacementOutcome(.heuristicOnly(reason: "typed_during_score"), modelID: spec.id, prepMs: prepMs)
                        }
                        return
                    case .failed(let message):
                        self.recordPlacementOutcome(.failed(reason: message, elapsedMs: totalMs), modelID: spec.id, prepMs: prepMs)
                        return
                    }

                    guard !Task.isCancelled else { return }
                    guard !self.hasTypedInInvocation else {
                        self.recordPlacementOutcome(.heuristicOnly(reason: "typed_after_score"), modelID: spec.id, prepMs: prepMs)
                        return
                    }
                    guard self.preferences.placeInBlankSpace,
                          self.preferences.placementSelection == selection,
                          self.isVisible, !self.isDragging, !self.hasUserResized, !self.expandsToFit,
                          let currentScreen = self.panel?.screen,
                          DisplayResolver.displayID(for: currentScreen) == displayID,
                          currentScreen.frame == screenFrame,
                          currentScreen.visibleFrame == visibleFrame,
                          let panel = self.panel else {
                        self.recordPlacementOutcome(.heuristicOnly(reason: "panel_state_changed_after_score"), modelID: spec.id, prepMs: prepMs)
                        return
                    }

                    let decision = PlacementDecisionResolver.resolve(bundle: bundle, output: output)
                    self.lastPlacementDecision = decision
                    let coincides = PlacementCandidateGenerator.rectsCoincide(decision.selectedRect, placement.original, tolerance: 1.0)
                    guard !decision.usedFallback, !coincides else {
                        self.originalOutline.hide()
                        self.recordPlacementOutcome(
                            .keptOriginal(
                                winnerLabel: decision.winnerLabel,
                                margin: decision.logitMarginOverOriginal,
                                answerMass: decision.answerMass,
                                latencyMs: decision.latencyMs,
                                totalMs: totalMs,
                                fallbackReason: decision.usedFallback ? decision.fallbackReason : "original_selected"
                            ),
                            modelID: spec.id,
                            prepMs: prepMs
                        )
                        return
                    }
                    self.recordPlacementOutcome(
                        .moved(
                            winnerLabel: decision.winnerLabel,
                            margin: decision.logitMarginOverOriginal,
                            answerMass: decision.answerMass,
                            latencyMs: decision.latencyMs,
                            totalMs: totalMs
                        ),
                        modelID: spec.id,
                        prepMs: prepMs
                    )
                    self.stopFrameAnimation()
                    self.blankPlacement = BlankPlacement(
                        map: placement.map,
                        region: placement.region,
                        base: decision.selectedRect,
                        original: placement.original
                    )
                    self.applyLayout()
                    if self.preferences.showOriginalPlacementOutline {
                        let outlineTarget = self.animationTarget ?? panel.frame
                        self.originalOutline.show(
                            originalRect: placement.original,
                            chosenRect: decision.selectedRect,
                            on: currentScreen,
                            popup: panel
                        )
                        if PlacementCandidateGenerator.rectsCoincide(placement.original, outlineTarget, tolerance: 1.0) {
                            self.originalOutline.hide()
                        }
                    } else {
                        self.originalOutline.hide()
                    }
                }
            } catch {
                // Placement is optional. Permission/capture failures must not interrupt chat.
                guard let self, self.placementID == id else { return }
                self.placementTask = nil
                if !(error is CancellationError) {
                    self.recordPlacementOutcome(.heuristicOnly(reason: "capture_failed: \(error.localizedDescription)"), modelID: selection.rawValue)
                }
            }
        }
    }

    private func recordPlacementOutcome(_ outcome: PlacementOutcome, modelID: String, prepMs: Double? = nil) {
        lastPlacementOutcome = outcome
        let prepPart = prepMs.map { String(format: " prep=%.1fms", $0) } ?? ""
        switch outcome {
        case .heuristicOnly(let reason):
            Self.placementLog.notice("model=\(modelID, privacy: .public) outcome=heuristic reason=\(reason, privacy: .public)\(prepPart, privacy: .public)")
        case .moved(let winner, let margin, let mass, let latencyMs, let totalMs):
            let marginText = margin.map { String(format: "%.3f", $0) } ?? "nil"
            Self.placementLog.notice("model=\(modelID, privacy: .public) outcome=moved winner=\(winner, privacy: .public) margin=\(marginText, privacy: .public) mass=\(mass, format: .fixed(precision: 3)) latency=\(latencyMs, format: .fixed(precision: 1))ms total=\(totalMs, format: .fixed(precision: 1))ms\(prepPart, privacy: .public)")
        case .keptOriginal(let winner, let margin, let mass, let latencyMs, let totalMs, let fallbackReason):
            let marginText = margin.map { String(format: "%.3f", $0) } ?? "nil"
            let reason = fallbackReason ?? "unknown"
            Self.placementLog.notice("model=\(modelID, privacy: .public) outcome=original reason=\(reason, privacy: .public) winner=\(winner, privacy: .public) margin=\(marginText, privacy: .public) mass=\(mass, format: .fixed(precision: 3)) latency=\(latencyMs, format: .fixed(precision: 1))ms total=\(totalMs, format: .fixed(precision: 1))ms\(prepPart, privacy: .public)")
        case .timedOut(let budgetMs, let elapsedMs):
            Self.placementLog.notice("model=\(modelID, privacy: .public) outcome=timeout budget=\(budgetMs)ms elapsed=\(elapsedMs, format: .fixed(precision: 1))ms\(prepPart, privacy: .public)")
        case .failed(let reason, let elapsedMs):
            Self.placementLog.notice("model=\(modelID, privacy: .public) outcome=error reason=\(reason, privacy: .public) elapsed=\(elapsedMs, format: .fixed(precision: 1))ms\(prepPart, privacy: .public)")
        }
    }

    private nonisolated static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Double {
        milliseconds(from: start.duration(to: ContinuousClock.now))
    }

    private nonisolated static func milliseconds(from duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1e15
    }

    private nonisolated static func roundedMilliseconds(from duration: Duration) -> Int {
        Int(milliseconds(from: duration).rounded())
    }

    private enum ScoreAttemptResult: Sendable {
        case scored(PlacementScoreOutput)
        case timedOut
        case cancelled
        case failed(String)
    }

    private nonisolated static func scoreWithinDeadline(
        scorer: any PlacementScoring,
        bundle: PlacementPromptBundle,
        spec: PlacementModelSpec,
        deadlineAt: ContinuousClock.Instant
    ) async -> ScoreAttemptResult {
        if Task.isCancelled { return .cancelled }
        let remaining = ContinuousClock.now.duration(to: deadlineAt)
        guard remaining > .zero else { return .timedOut }

        final class ScoreAttemptGate: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<ScoreAttemptResult, Never>?
            private var scoreTask: Task<Void, Never>?
            private var timeoutTask: Task<Void, Never>?
            private var cancelled = false
            private var pendingResult: ScoreAttemptResult?

            func attachContinuation(_ continuation: CheckedContinuation<ScoreAttemptResult, Never>) -> Bool {
                let immediate: ScoreAttemptResult? = lock.withLock {
                    if let pendingResult {
                        self.pendingResult = nil
                        return pendingResult
                    }
                    if cancelled { return .cancelled }
                    self.continuation = continuation
                    return nil
                }
                if let immediate {
                    continuation.resume(returning: immediate)
                    return false
                }
                return true
            }

            func attachTasks(scoreTask: Task<Void, Never>, timeoutTask: Task<Void, Never>) {
                let cancelNow: Bool = lock.withLock {
                    if cancelled || continuation == nil {
                        return true
                    }
                    self.scoreTask = scoreTask
                    self.timeoutTask = timeoutTask
                    return false
                }
                if cancelNow {
                    scoreTask.cancel()
                    timeoutTask.cancel()
                }
            }

            func finish(with result: ScoreAttemptResult) {
                let (cont, s, t): (CheckedContinuation<ScoreAttemptResult, Never>?, Task<Void, Never>?, Task<Void, Never>?) = lock.withLock {
                    guard continuation != nil else {
                        if pendingResult == nil { pendingResult = result }
                        return (nil, nil, nil)
                    }
                    let cont = continuation
                    continuation = nil
                    let s = scoreTask
                    let t = timeoutTask
                    scoreTask = nil
                    timeoutTask = nil
                    return (cont, s, t)
                }
                s?.cancel()
                t?.cancel()
                cont?.resume(returning: result)
            }

            func cancel() {
                let (cont, s, t): (CheckedContinuation<ScoreAttemptResult, Never>?, Task<Void, Never>?, Task<Void, Never>?) = lock.withLock {
                    cancelled = true
                    let cont = continuation
                    continuation = nil
                    let s = scoreTask
                    let t = timeoutTask
                    scoreTask = nil
                    timeoutTask = nil
                    return (cont, s, t)
                }
                s?.cancel()
                t?.cancel()
                cont?.resume(returning: .cancelled)
            }
        }

        // Do not use withTaskGroup here because a task group waits for synchronous, non-cancellable
        // model inference to exit even after cancelAll(). Racing unstructured tasks with a
        // cancellation handler returns immediately on deadline or cancellation, cancels any queued
        // scorer call before performScore starts, and drops any late result from an in-flight pass.
        let gate = ScoreAttemptGate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard gate.attachContinuation(continuation) else { return }
                let scoreTask = Task {
                    do {
                        let output = try await scorer.score(bundle: bundle, spec: spec)
                        gate.finish(with: .scored(output))
                    } catch is CancellationError {
                        gate.finish(with: .cancelled)
                    } catch {
                        gate.finish(with: .failed(error.localizedDescription))
                    }
                }
                let timeoutTask = Task {
                    do {
                        try await Task.sleep(for: remaining)
                        gate.finish(with: .timedOut)
                    } catch {
                        return
                    }
                }
                gate.attachTasks(scoreTask: scoreTask, timeoutTask: timeoutTask)
            }
        } onCancel: {
            gate.cancel()
        }
    }

    private func cancelModelPlacement() {
        modelPlacementTask?.cancel()
        modelPlacementTask = nil
    }

    private func cancelPlacement() {
        placementID = UUID()
        placementTask?.cancel()
        placementTask = nil
        cancelModelPlacement()
    }

    /// Measurements coalesce while streaming. An active transition always finishes before
    /// applying a newer target, rather than restarting at every token or intermediate frame.
    func updateLayout(hasResponse: Bool, minimumHeight: CGFloat, contentHeight: CGFloat? = nil, preferredWidth: CGFloat? = nil, streaming: Bool = false) {
        hasExpanded = hasExpanded || hasResponse
        minimumContentHeight = minimumHeight
        if let contentHeight { responseContentHeight = contentHeight }
        if let preferredWidth { responseWidth = preferredWidth }
        responseStreaming = streaming
        if hasResponse && contentHeight != nil {
            guard layoutUpdate == nil else { return }
            layoutUpdate = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled, let self else { return }
                self.layoutUpdate = nil
                self.applyLayout()
            }
        } else { applyLayout() }
    }

    private func automaticBounds(on screen: NSScreen) -> NSRect {
        PanelPositioning.automaticBounds(in: screen.visibleFrame,
            palette: annotationLayerActive ? preferences.palettePosition : nil,
            paletteWidth: preferences.openingWidth,
            contentSize: NSSize(width: responseWidth ?? preferences.openingWidth, height: responseContentHeight ?? minimumContentHeight))
    }

    func expandToFit() {
        guard let panel, panel.isVisible else { return }
        dodgedFrame = nil
        stopFrameAnimation()
        hasUserResized = false
        expandsToFit = true
        expansionAnchor = panel.frame
        applyLayout()
    }

    private func applyLayout() {
        guard !isDragging, let panel, let screen = panel.screen ?? screen else { return }
        if let dodgedFrame {
            guard !isAnimatingLayout else { return }
            setFrame(dodgedFrame, animated: panel.isVisible)
            return
        }
        let bounds = automaticBounds(on: screen)
        let openingWidth = min(preferences.openingWidth, bounds.width)
        let minHeight = min(max(minimumContentHeight, hasExpanded ? Self.minimumChatHeight : 0), UIConstants.panelMaxHeight, bounds.height)
        let adaptive = preferences.placeInBlankSpace ? blankPlacement : nil
        let expansionWidth = min(bounds.width, floor(screen.frame.width * CGFloat(preferences.expandWidthPercent) / 100))
        let minimumWidth = expandsToFit ? min(openingWidth, expansionWidth)
            : (preferences.placeInBlankSpace ? min(Self.minimumWidth, openingWidth) : openingWidth)
        minimumSize = NSSize(width: minimumWidth, height: minHeight)
        panel.minSize = minimumSize
        let maximumHeight = expandsToFit || preferences.placeInBlankSpace ? bounds.height : min(UIConstants.panelMaxHeight, bounds.height)
        panel.maxSize = NSSize(width: min(max(UIConstants.panelWidth, openingWidth), screen.visibleFrame.width - 32), height: maximumHeight)
        if expandsToFit {
            guard !isAnimatingLayout else { return }
            panel.maxSize = NSSize(width: expansionWidth, height: bounds.height)
            let size = NSSize(width: min(expansionWidth, max(openingWidth, responseWidth ?? openingWidth)),
                              height: min(bounds.height, max(minHeight, responseContentHeight ?? minHeight)))
            let anchor = expansionAnchor ?? panel.frame
            var frame = PanelPositioning.fitted(anchor, size: size, in: bounds)
            if let adaptive {
                // Keep the requested size, but score every direction across the display.
                frame = BlankSpaceFinder.placement(of: size, in: adaptive.map, region: bounds,
                    avoiding: avoidedWindowFrame, near: NSPoint(x: anchor.midX, y: anchor.midY))
                frame = PanelPositioning.fitted(frame, size: size, in: bounds)
            }
            // Integralizing a half-point origin can otherwise add a point to the width.
            frame.origin.x = floor(frame.minX)
            frame.size.width = floor(frame.width)
            setFrame(frame, animated: panel.isVisible)
            return
        }
        if let adaptive, !hasUserResized {
            guard !isAnimatingLayout else { return }
            // Quiet space is a ceiling, not an instruction to consume it before
            // the response needs it. Grow from its top as measured text arrives.
            var frame = CGRect(x: adaptive.base.minX, y: adaptive.base.maxY - minHeight, width: adaptive.base.width, height: minHeight)
            if hasExpanded {
                let available = BlankSpaceFinder.expanded(frame, in: adaptive.map, region: adaptive.region, minimumHeight: minHeight)
                var height = max(minHeight, responseContentHeight ?? minHeight)
                if responseStreaming { height = max(height, panel.frame.height) }
                let area = adaptive.region.intersection(adaptive.map.bounds)
                frame = BlankSpaceFinder.fitted(available, height: min(height, maximumHeight),
                    within: area.isNull ? adaptive.map.bounds : area)
            }
            setFrame(PanelPositioning.fitted(frame, size: frame.size, in: bounds), animated: panel.isVisible)
            return
        }
        if hasUserResized {
            panel.maxSize = screen.visibleFrame.size
            if panel.frame.height < minHeight {
                var frame = panel.frame
                frame.origin.y = frame.maxY - minHeight
                frame.size.height = minHeight
                setFrame(frame, animated: false)
            }
            return
        }
        guard !isAnimatingLayout else { return }
        var width = hasExpanded ? (responseWidth ?? max(UIConstants.panelWidth, openingWidth)) : openingWidth
        var height = hasExpanded ? (responseContentHeight ?? minHeight) : minHeight
        width = min(panel.maxSize.width, max(openingWidth, width))
        height = min(panel.maxSize.height, max(minHeight, height))
        if hasExpanded && responseStreaming {
            width = max(width, panel.frame.width)
            height = max(height, panel.frame.height)
        }
        let frame = NSRect(x: panel.frame.midX - width / 2, y: panel.frame.maxY - height, width: width, height: height)
        setFrame(PanelPositioning.fitted(frame, size: frame.size, in: bounds), animated: panel.isVisible)
    }

    func resize(height: CGFloat, minimumHeight: CGFloat = 200, animated: Bool = true) {
        guard let panel, let screen = panel.screen ?? screen else { return }
        let bounds = automaticBounds(on: screen)
        let minimum = min(minimumHeight, bounds.height)
        panel.minSize.height = minimum
        minimumSize.height = minimum
        guard !hasUserResized || panel.frame.height < minimum else { return }
        let targetHeight = hasUserResized ? minimum : max(minimum, min(height, UIConstants.panelMaxHeight))
        var frame = panel.frame
        frame.origin.y = frame.maxY - targetHeight
        frame.size.height = targetHeight
        setFrame(PanelPositioning.fitted(frame, size: frame.size, in: bounds), animated: animated)
    }

    /// Clamps every manual resize step to the size the current content needs. The window's own
    /// `minSize` can't be relied on: SwiftUI's hosting view resets it during layout.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(width: max(frameSize.width, minimumSize.width), height: max(frameSize.height, minimumSize.height))
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        dodgedFrame = nil
        cancelPlacement()
        blankPlacement = nil
        originalOutline.hide()
        endDrag(restoreLayout: false)
        stopFrameAnimation()
        hasUserResized = true
        expandsToFit = false
        panel?.maxSize = (panel?.screen ?? screen)?.visibleFrame.size ?? NSSize(width: 10000, height: 10000)
    }

    func windowDidMove(_ notification: Notification) {
        if let activeScreen = panel?.screen, activeScreen != screen {
            cancelPlacement()
            blankPlacement = nil
            originalOutline.hide()
        }
        screen = panel?.screen ?? screen
    }

    func beginDrag() {
        dodgedFrame = nil
        if blankPlacement != nil || expandsToFit { hasUserResized = true }
        expandsToFit = false
        cancelPlacement()
        blankPlacement = nil
        originalOutline.hide()
        stopFrameAnimation()
        isDragging = true
        currentSnap = nil
        dragScreen = nil
    }

    func drag(to proposedFrame: NSRect, cursor: NSPoint) {
        guard isDragging, let panel else { return }
        let activeScreen = NSScreen.screens.first { $0.frame.contains(cursor) } ?? panel.screen ?? screen
        guard let activeScreen else { return }
        if dragScreen?.frame != activeScreen.frame { currentSnap = nil }
        dragScreen = activeScreen
        screen = activeScreen
        if preferences.snapToDefaultPosition {
            let result = PanelPositioning.snapping(proposedFrame, in: activeScreen.visibleFrame, previous: currentSnap)
            currentSnap = result
            panel.setFrame(result.frame, display: false)
            alignmentGuides.show(for: result, on: activeScreen, above: panel)
        } else {
            currentSnap = nil
            alignmentGuides.hide()
            panel.setFrame(proposedFrame, display: false)
        }
    }

    func endDrag(restoreLayout: Bool = true) {
        let wasDragging = isDragging
        isDragging = false
        currentSnap = nil
        dragScreen = nil
        alignmentGuides.hide()
        if wasDragging && restoreLayout && isVisible {
            applyLayout()
        }
    }

    private func applyPreferences() {
        applyWindowAppearance()
        if !preferences.placeInBlankSpace {
            cancelPlacement()
            blankPlacement = nil
            originalOutline.hide()
        }
        if preferences.placementSelection != lastPlacementSelection {
            lastPlacementSelection = preferences.placementSelection
            cancelModelPlacement()
            originalOutline.hide()
        }
        if preferences.placementSelection == .original || !preferences.showOriginalPlacementOutline {
            originalOutline.hide()
        }
        if !preferences.snapToDefaultPosition {
            currentSnap = nil
            alignmentGuides.hide()
        }
        if preferences.popupSize != lastPopupSize || preferences.openingWidth != lastOpeningWidth {
            lastOpeningWidth = preferences.openingWidth
            lastPopupSize = preferences.popupSize
            hasUserResized = false
        }
        guard isVisible else { return }
        applyLayout()
    }

    private func applyWindowAppearance() {
        panel?.appearance = preferences.appearance.nsAppearance
        // Setting isFloatingPanel can reset AppKit's window level, so apply the explicit level last.
        panel?.isFloatingPanel = annotationLayerActive || screenMarksActive || preferences.alwaysOnTop
        panel?.level = annotationLayerActive ? NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
            : (preferences.alwaysOnTop || screenMarksActive ? .floating : .normal)
    }

    // MARK: - Screen marks

    /// Moves kk so it doesn't cover `marks` (global screen rectangles), keeping its size when
    /// possible. Returns false when some marks stay covered. Never fights a drag in progress.
    @discardableResult
    func dodge(avoiding marks: [CGRect]) -> Bool {
        guard let panel, panel.isVisible, let screen = panel.screen ?? screen else { return true }
        let current = animationTarget ?? panel.frame
        guard marks.contains(where: { $0.insetBy(dx: -PanelDodging.clearance, dy: -PanelDodging.clearance).intersects(current) }) else { return true }
        guard !isDragging else { return false }
        let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let minimum = NSSize(width: max(minimumSize.width, min(Self.minimumWidth, current.width)), height: max(minimumSize.height, min(Self.minimumChatHeight, current.height)))
        let result = PanelDodging.frame(current: current, bounds: bounds, avoiding: marks, minimum: minimum)
        guard result.frame != current else { return result.overlap == 0 }
        cancelPlacement()
        blankPlacement = nil
        originalOutline.hide()
        expandsToFit = false
        stopFrameAnimation()
        dodgedFrame = result.frame.integral
        setFrame(result.frame, animated: true)
        return result.overlap == 0
    }

    /// Lets normal layout place kk again, without moving it back.
    func endDodge() {
        dodgedFrame = nil
    }

    /// Fades kk almost out and lets clicks pass through, to see marks underneath it.
    func setPeeking(_ peeking: Bool) {
        guard let panel, isPeeking != peeking else { return }
        isPeeking = peeking
        panel.ignoresMouseEvents = peeking
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0 : 0.15
            panel.animator().alphaValue = peeking ? 0.08 : 1
        }
    }

    private func setFrame(_ target: NSRect, animated: Bool) {
        guard let panel else { return }
        let target = target.integral
        if isAnimatingLayout, animationTarget == target { return }
        if !isAnimatingLayout, panel.frame == target { return }
        stopFrameAnimation()
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.setFrame(target, display: true)
            return
        }
        let startFrame = panel.frame
        animationTarget = target
        // Drive the actual window frame, including its hosting view, on the main actor.
        // A cancellable transition also prevents an old expansion from resizing a reopened popup.
        frameAnimation = Task { @MainActor [weak self, weak panel] in
            let clock = ContinuousClock()
            let start = clock.now
            while !Task.isCancelled {
                let elapsed = start.duration(to: clock.now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                let progress = min(1, seconds / Self.expansionDuration)
                let eased = CGFloat(progress * progress * (3 - 2 * progress))
                let frame = NSRect(
                    x: startFrame.minX + (target.minX - startFrame.minX) * eased,
                    y: startFrame.minY + (target.minY - startFrame.minY) * eased,
                    width: startFrame.width + (target.width - startFrame.width) * eased,
                    height: startFrame.height + (target.height - startFrame.height) * eased
                )
                panel?.setFrame(frame, display: progress >= 1)
                if progress >= 1 { break }
                do { try await Task.sleep(for: .milliseconds(16)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            self?.frameAnimation = nil
            self?.animationTarget = nil
            self?.applyLayout()
        }
    }

    private func stopFrameAnimation() {
        layoutUpdate?.cancel()
        layoutUpdate = nil
        frameAnimation?.cancel()
        frameAnimation = nil
        animationTarget = nil
    }

    private func makePanel() -> KKPanel {
        let panel = KKPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovableByWindowBackground = false
        panel.isMovable = true
        panel.minSize = NSSize(width: 440, height: 56)
        panel.delegate = self
        panel.hidesOnDeactivate = false
        panel.onExpandShortcut = { [weak self] event in
            guard let self, self.preferences.windowBindings["expand"]?.matches(event) == true else { return false }
            self.expandToFit()
            return true
        }
        panel.onEscape = { [weak self] in self?.onDismiss?() }
        panel.onPromptFocus = { [weak self] in self?.earlyTyping.promptDidFocus() }
        panel.onUserTyping = { [weak self] in self?.notifyUserTyping() }
        panel.onBeginDrag = { [weak self] in self?.beginDrag() }
        panel.onDragFrame = { [weak self] frame, cursor in self?.drag(to: frame, cursor: cursor) }
        panel.onEndDrag = { [weak self] in self?.endDrag() }
        self.panel = panel
        return panel
    }
}
