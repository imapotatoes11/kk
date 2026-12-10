import SwiftUI

struct AssistantLiveActivity: Equatable, Sendable {
    let icon: String?
    let label: String

    static func resolve(
        message: ChatMessage,
        isStreaming: Bool,
        showThinking: Bool,
        streamStalled: Bool
    ) -> AssistantLiveActivity? {
        guard isStreaming else { return nil }
        let activeTool = message.toolActivities.last(where: { $0.status.isRunning })
        let hasToolActivity = !message.toolActivities.isEmpty
        let hasThinking = showThinking && !message.reasoning.isEmpty

        if !message.content.isEmpty {
            if let activeTool {
                return AssistantLiveActivity(icon: activeTool.activeSymbol, label: activeTool.activeLabel)
            }
            switch message.streamingPhase {
            case .runningTool:
                return AssistantLiveActivity(icon: "wrench.and.screwdriver", label: "Running tool…")
            case .analyzing:
                return AssistantLiveActivity(icon: "sparkles", label: "Analyzing…")
            case .thinking:
                return AssistantLiveActivity(icon: "sparkles", label: hasToolActivity ? "Analyzing…" : "Thinking…")
            case .waiting, .writing:
                if streamStalled {
                    return AssistantLiveActivity(icon: "sparkles", label: hasToolActivity ? "Analyzing…" : "Thinking…")
                }
                return nil
            case .idle:
                return nil
            }
        }

        // Content is still empty: ToolActivityView already renders an active tool in-place.
        if activeTool != nil { return nil }
        if hasToolActivity {
            if message.streamingPhase == .runningTool {
                return AssistantLiveActivity(icon: "wrench.and.screwdriver", label: "Running tool…")
            }
            let label = (message.streamingPhase == .thinking && !hasThinking) ? "Thinking…" : "Analyzing…"
            return AssistantLiveActivity(icon: "sparkles", label: label)
        }
        return nil
    }
}

struct AssistantMessageView: View {
    let message: ChatMessage
    let isStreaming: Bool
    @ObservedObject var preferences: Preferences
    let onCopy: () -> Void
    var onRetry: (() -> Void)? = nil
    var onEdit: (() -> Void)? = nil
    var actionsDisabled = false
    @State private var expanded = false
    @State private var showActivity = false
    @State private var streamStalled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct StallTimerKey: Equatable {
        let isStreaming: Bool
        let contentCount: Int
        let reasoningCount: Int
        let toolCount: Int
        let phase: ChatMessage.StreamingPhase
    }

    private var waiting: Bool { isStreaming && message.content.isEmpty }
    private var hasThinking: Bool { preferences.showThinking && !message.reasoning.isEmpty }
    private var hasToolActivity: Bool { !message.toolActivities.isEmpty }
    private var hasRunningTool: Bool { message.toolActivities.contains { $0.status.isRunning } }
    private var isActivelyThinking: Bool {
        guard isStreaming else { return false }
        if message.streamingPhase == .thinking { return true }
        return waiting && !message.reasoning.isEmpty && !hasRunningTool && message.streamingPhase != .analyzing
    }
    private var liveActivity: AssistantLiveActivity? {
        AssistantLiveActivity.resolve(
            message: message,
            isStreaming: isStreaming,
            showThinking: preferences.showThinking,
            streamStalled: streamStalled
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if hasThinking {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        if isActivelyThinking && (showActivity || !message.content.isEmpty || hasToolActivity) {
                            ThinkingGlyph().frame(width: 20, height: 16)
                        }
                        TimelineView(.animation(minimumInterval: isActivelyThinking && !reduceMotion ? 1.0 / 30 : 1, paused: !isActivelyThinking)) { timeline in
                            let pulse: Double = (!isActivelyThinking || reduceMotion)
                                ? 1.0
                                : 0.6 + 0.4 * (0.5 + 0.5 * sin(timeline.date.timeIntervalSinceReferenceDate * 3.0))
                            HStack(spacing: 8) {
                                Text(isActivelyThinking ? "Thinking… " + ThinkingDuration.label(message.thinkingDuration(at: timeline.date)) : "Thought for " + ThinkingDuration.label(message.thinkingDuration()))
                                Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .medium))
                            }
                            .opacity(pulse)
                        }
                    }
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                if expanded {
                    ResponseView(markdown: message.reasoning, isStreaming: isActivelyThinking, textSize: preferences.answerTextSize.points - 1)
                        .padding(12)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                }
            } else if waiting && !hasToolActivity {
                HStack(spacing: 8) {
                    if showActivity { ThinkingGlyph().frame(width: 20, height: 16) }
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !showActivity || reduceMotion)) { timeline in
                        let pulse: Double = (!showActivity || reduceMotion)
                            ? 1.0
                            : 0.55 + 0.45 * (0.5 + 0.5 * sin(timeline.date.timeIntervalSinceReferenceDate * 3.0))
                        Text(message.streamingPhase == .thinking ? "Thinking…" : "Working…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .opacity(pulse)
                    }
                }
                .accessibilityLabel("Waiting for an answer")
            }
            if hasToolActivity {
                ToolActivityView(activities: message.toolActivities)
            }
            if !message.content.isEmpty {
                ResponseView(markdown: message.content, isStreaming: isStreaming, textSize: preferences.answerTextSize.points, messageID: message.id)
            }
            if let liveActivity {
                PulsingActivityRow(icon: liveActivity.icon, label: liveActivity.label)
            }
            if !message.content.isEmpty {
                HStack(spacing: 14) {
                    Button(action: onCopy) { Label("Copy", systemImage: "doc.on.doc") }
                        .accessibilityLabel("Copy answer")
                        .help("Copy the newest answer, including when viewing an older version")
                    if let onRetry { Button(action: onRetry) { Label("Retry", systemImage: "arrow.clockwise") }.accessibilityLabel("Retry generation") }
                    if let onEdit { Button(action: onEdit) { Label("Edit prompt", systemImage: "pencil") }.accessibilityLabel("Edit prompt") }
                    if !isStreaming && message.isInterrupted {
                        Text("Stopped")
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.borderless).font(.system(size: 11)).foregroundStyle(.secondary)
                .disabled(actionsDisabled)
            }
        }
        .task(id: waiting) {
            showActivity = false
            guard waiting else { return }
            let elapsed = Date.now.timeIntervalSince(message.generationStartedAt ?? .now)
            let delay = max(0, 0.5 - elapsed)
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            showActivity = true
        }
        .task(id: StallTimerKey(
            isStreaming: isStreaming,
            contentCount: message.content.count,
            reasoningCount: message.reasoning.count,
            toolCount: message.toolActivities.count,
            phase: message.streamingPhase
        )) {
            streamStalled = false
            guard isStreaming, !message.content.isEmpty,
                  message.streamingPhase == .writing || message.streamingPhase == .waiting else { return }
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            streamStalled = true
        }
    }
}

/// Pulsing status pill shown beneath partial output while running tools, analyzing, or thinking.
struct PulsingActivityRow: View {
    let icon: String?
    let label: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 7) {
            ThinkingGlyph().frame(width: 18, height: 14)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
                let pulse: Double = reduceMotion
                    ? 0.9
                    : 0.52 + 0.48 * (0.5 + 0.5 * sin(timeline.date.timeIntervalSinceReferenceDate * 3.0))
                HStack(spacing: 5) {
                    if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 11, weight: .medium))
                    }
                    Text(label)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
                .opacity(pulse)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.045), in: Capsule())
        .accessibilityLabel(label)
    }
}

enum ThinkingDuration {
    static func label(_ seconds: TimeInterval) -> String {
        let seconds = max(0, Int(seconds))
        if seconds == 0 { return "<1 sec" }
        if seconds < 60 { return "\(seconds) sec" }
        let minutes = seconds / 60
        let remainder = seconds % 60
        return remainder == 0 ? "\(minutes) min" : "\(minutes) min \(remainder) sec"
    }
}

/// Three quiet, phase-shifted strokes fold toward the center while a response is pending.
struct ThinkingGlyph: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            Canvas { context, size in
                let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                for index in 0..<3 {
                    let phase = sin(time * 2.4 - Double(index) * 0.9)
                    let height = 4 + (phase + 1) * 3
                    let rect = CGRect(x: Double(index) * 6 + 1, y: (size.height - height) / 2, width: 2, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(.secondary.opacity(0.5 + Double(index) * 0.15)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
