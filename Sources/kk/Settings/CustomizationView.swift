import SwiftUI

struct CustomizationView: View {
    @ObservedObject var preferences: Preferences
    var placementManager: PlacementModelManager? = nil

    var body: some View {
        Form {
            Section {
                Picker("Opening size", selection: $preferences.popupSize) {
                    ForEach(PopupSize.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if preferences.popupSize == .fullSize {
                    BarWidthControl(title: "Full-size width", level: $preferences.fullWidthLevel, widths: BarWidths.full, defaultLevel: BarWidths.fullDefault)
                } else {
                    BarWidthControl(title: "Compact width", level: $preferences.compactWidthLevel, widths: BarWidths.compact, defaultLevel: BarWidths.compactDefault)
                }
                Picker("Open popup", selection: $preferences.popupOpeningPosition) {
                    ForEach(PopupOpeningPosition.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(preferences.placeInBlankSpace)
                Toggle("Move chat to largest blank space", isOn: $preferences.placeInBlankSpace)
                    .help("Scan this display locally when chat opens and each message is sent. Requires Screen Recording access.")
                Picker("Popup material", selection: $preferences.popupMaterial) {
                    ForEach(PopupMaterial.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Popup")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Compact opens small and smoothly expands when you ask. Either layout can be resized.")
                    Text("At cursor opens below the pointer. Window, button, and attachment options are in Advanced.")
                    if preferences.placeInBlankSpace {
                        Text("Blank-space placement scans the chat’s display on open and send, and reduces width and height to fit. Scans stay local. Without Screen Recording access, the normal opening position is used.")
                    }
                    if #unavailable(macOS 26) {
                        Text("Liquid Glass uses translucency on this version of macOS.")
                    }
                    Text("Uses your macOS Reduce Motion and Reduce Transparency settings.")
                }
            }

            if let placementManager {
                PlacementSettingsSection(preferences: preferences, manager: placementManager)
            }

            Section {
                Picker("Appearance", selection: $preferences.appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Accent color") {
                    HStack(spacing: 6) {
                        ForEach(AppAccent.allCases) { accent in
                            AccentSwatch(accent: accent, isSelected: preferences.accent == accent) {
                                preferences.accent = accent
                            }
                        }
                    }
                }
                LabeledContent("Chat text size") {
                    HStack(spacing: 8) {
                        Text("\(Int(preferences.answerTextSize.points)) pt")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 38)
                        Slider(value: Binding(
                            get: { Double(preferences.answerTextSize.points) },
                            set: { preferences.answerTextSize = AnswerTextSize(points: CGFloat($0)) }
                        ), in: AnswerTextSize.range, step: 1)
                            .frame(width: 140)
                            .accessibilityLabel("Chat text size")
                            .accessibilityValue("\(Int(preferences.answerTextSize.points)) points")
                        Button("Reset") { preferences.answerTextSize = .standard }
                            .buttonStyle(.borderless)
                            .disabled(preferences.answerTextSize == .standard)
                            .help("Reset chat text size to the default (14 pt)")
                            .accessibilityLabel("Reset chat text size to default")
                    }
                }
                Toggle("Show model thinking", isOn: $preferences.showThinking)
            } header: {
                Text("Appearance")
            }

            Section {
                Picker("Attach screen", selection: $preferences.captureDisplayMode) {
                    ForEach(CaptureDisplayMode.allCases) { Text($0.title).tag($0) }
                }
                Picker("Capture flash", selection: $preferences.captureFlash) {
                    ForEach(CaptureFlash.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Briefly flash the captured display after a desktop screenshot. Low uses 25% opacity. Placement scans do not flash.")
            } header: {
                Text("Screen capture")
            } footer: {
                HStack(alignment: .top, spacing: 16) {
                    Text("Active uses the focused window’s display; cursor uses the pointer’s display. All attaches a separate image of each display’s visible desktop. Applies to the next capture.")
                    Spacer(minLength: 0)
                    Button("Restore defaults") { preferences.resetGeneral() }
                        .help("Reset General settings. Advanced settings, your connection, and shortcuts stay unchanged.")
                        .fixedSize()
                }
            }
        }
        .formStyle(.grouped)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

private struct AccentSwatch: View {
    let accent: AppAccent
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if accent == .system {
                    Circle()
                        .fill(AngularGradient(colors: [.blue, .purple, .pink, .red, .orange, .yellow, .green, .blue], center: .center))
                } else {
                    Circle().fill(accent.color ?? .primary)
                }
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
                }
            }
            .frame(width: 22, height: 22)
            .padding(4)
            .overlay {
                Circle().strokeBorder(isSelected ? Color.primary : Color.clear, lineWidth: 1.5)
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(accent == .system ? "Follow the macOS accent color" : accent.title)
        .accessibilityLabel(accent.title + " accent color")
        .accessibilityValue(isSelected ? "Selected" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct BarWidthControl: View {
    let title: String
    @Binding var level: Int
    let widths: [CGFloat]
    let defaultLevel: Int

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Text("\(Int(widths[BarWidths.clamp(level)])) pt")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 46)
                Slider(value: Binding(get: { Double(level) }, set: { level = Int($0) }), in: 0...5, step: 1)
                    .frame(width: 140).accessibilityLabel(title)
                Button { level = defaultLevel } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.borderless).help("Reset \(title.lowercased())")
                    .accessibilityLabel("Reset \(title.lowercased())")
            }
        }
    }
}

private struct PlacementSettingsSection: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject var manager: PlacementModelManager

    var body: some View {
        Section {
            if !preferences.placeInBlankSpace {
                Label("Turn on “Move chat to largest blank space” above to enable placement models.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Original")
                        .fontWeight(.medium)
                    Text("Quiet-space heuristic (default)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if preferences.placementSelection == .original {
                    Label("Selected", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button("Select") { manager.select(.original) }
                }
            }

            ForEach(PlacementModelSpec.all) { spec in
                PlacementModelRow(spec: spec, preferences: preferences, manager: manager)
            }

            Toggle("Show original placement outline", isOn: $preferences.showOriginalPlacementOutline)
                .disabled(preferences.placementSelection == .original)
                .help("Draws a dotted, click-through outline where Original would have placed kk when a model chooses a different spot.")
        } header: {
            Text("Placement")
        } footer: {
            Text("Models download only when you click Download, stay in app-managed storage, and run offline after download. At most one model is loaded at a time. Missing, cold, late, or uncertain decisions keep Original.")
        }
    }
}

private struct PlacementModelRow: View {
    let spec: PlacementModelSpec
    @ObservedObject var preferences: Preferences
    @ObservedObject var manager: PlacementModelManager

    private var state: PlacementModelState { manager.state(for: spec) }
    private var isSelected: Bool { preferences.placementSelection == spec.selection }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(spec.displayName).fontWeight(.medium)
                        if isSelected {
                            if manager.isLoadingModelID == spec.id {
                                Text("Loading…").font(.caption).foregroundStyle(.secondary)
                            } else if manager.loadedModelID == spec.id {
                                Label("Active", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Label("Selected", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("\(spec.formatSummary) · \(spec.formattedSize) · rev \(spec.shortRevision)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("License: \(spec.licenseSummary)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let notice = spec.licenseNotice {
                        Text(notice)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                controls
            }
            if case .downloading(let progress, let received, let total) = state {
                VStack(alignment: .leading, spacing: 2) {
                    ProgressView(value: progress)
                    Text("\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if case .failed(let message) = state {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var controls: some View {
        switch state {
        case .notDownloaded:
            Button("Download") { manager.download(spec) }
        case .downloading:
            Button("Cancel") { manager.cancelDownload(spec) }
        case .verifying:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Verifying…").font(.caption).foregroundStyle(.secondary)
            }
        case .failed:
            Button("Retry") { manager.retryDownload(spec) }
        case .ready:
            HStack(spacing: 8) {
                if !isSelected {
                    Button("Select") { manager.select(spec.selection) }
                }
                Button("Delete", role: .destructive) {
                    Task { await manager.delete(spec) }
                }
                .help("Switches back to Original if active, unloads the model, and removes only its files.")
            }
        }
    }
}
