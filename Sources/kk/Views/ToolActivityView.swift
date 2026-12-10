import AppKit
import SwiftUI

/// Compact, expandable disclosure showing web searches, browsed sources, and Python runs for an answer.
struct ToolActivityView: View {
    let activities: [ToolActivity]
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeActivity: ToolActivity? {
        activities.last(where: { $0.status.isRunning })
    }

    private var isRunning: Bool { activeActivity != nil }

    private var uniqueSources: [ToolActivity.Source] {
        var seen: Set<String> = []
        var result: [ToolActivity.Source] = []
        for activity in activities {
            for source in activity.sources where seen.insert(source.url).inserted {
                result.append(source)
            }
        }
        return result
    }

    private var summaryLabel: String {
        if let active = activeActivity {
            return active.activeLabel
        }
        let hasWeb = activities.contains { $0.kind == .webSearch || $0.kind == .webBrowse }
        let hasPython = activities.contains { $0.kind == .python }
        let sourceCount = uniqueSources.count

        if hasWeb && hasPython {
            return sourceCount > 0
                ? "Searched web (\(sourceCount) \(sourceCount == 1 ? "source" : "sources")) & ran Python"
                : "Used web search & Python"
        }
        if hasWeb {
            if sourceCount > 0 {
                return "Searched the web · \(sourceCount) \(sourceCount == 1 ? "source" : "sources")"
            }
            return activities.count == 1 ? activities[0].completedLabel : "Searched the web"
        }
        if hasPython {
            let runs = activities.filter { $0.kind == .python }.count
            return runs == 1 ? "Ran Python" : "Ran Python (\(runs) steps)"
        }
        return activities.count == 1 ? activities[0].completedLabel : "Used \(activities.count) tools"
    }

    private var summarySymbol: String {
        let hasWeb = activities.contains { $0.kind == .webSearch || $0.kind == .webBrowse }
        let hasPython = activities.contains { $0.kind == .python }
        if hasWeb && !hasPython { return "globe" }
        if hasPython && !hasWeb { return "terminal" }
        return "wrench.and.screwdriver"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                expanded.toggle()
            } label: {
                if let active = activeActivity {
                    HStack(spacing: 6) {
                        ThinkingGlyph().frame(width: 20, height: 14)
                        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
                            let pulse: Double = reduceMotion
                                ? 0.9
                                : 0.55 + 0.45 * (0.5 + 0.5 * sin(timeline.date.timeIntervalSinceReferenceDate * 3.0))
                            HStack(spacing: 6) {
                                Image(systemName: active.activeSymbol)
                                    .font(.system(size: 11, weight: .medium))
                                Text(summaryLabel)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .opacity(pulse)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: summarySymbol)
                            .font(.system(size: 11, weight: .medium))
                        Text(summaryLabel)
                            .lineLimit(1)
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")

            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(activities) { activity in
                        ToolActivityRow(activity: activity)
                        if activity.id != activities.last?.id {
                            Divider().opacity(0.5)
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

private struct ToolActivityRow: View {
    let activity: ToolActivity

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                statusIcon
                Text(activity.status.isRunning ? activity.activeLabel : activity.completedLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }

            if activity.kind == .python {
                if !activity.inputSummary.isEmpty {
                    Text(activity.inputSummary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.9))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                } else if activity.status.isRunning {
                    Text("Preparing code…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if !activity.outputSummary.isEmpty {
                    Text(activity.outputSummary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(isFailed ? Color.red : Color.secondary)
                        .textSelection(.enabled)
                        .lineLimit(12)
                }
            } else {
                if !activity.sources.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(activity.sources.prefix(6)) { source in
                            if let url = URL(string: source.url) {
                                Button {
                                    NSWorkspace.shared.open(url)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "arrow.up.right.square")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                        Text(source.title)
                                            .font(.system(size: 11))
                                            .lineLimit(1)
                                            .foregroundStyle(.primary)
                                        Text("· \(source.domain)")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                                .help(source.url)
                            }
                        }
                    }
                } else if case .failed(let message) = activity.status {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var isFailed: Bool {
        if case .failed = activity.status { return true }
        return false
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch activity.status {
        case .running:
            ProgressView().controlSize(.mini)
        case .completed:
            Image(systemName: activity.kind == .python ? "terminal" : "globe")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
        }
    }
}
