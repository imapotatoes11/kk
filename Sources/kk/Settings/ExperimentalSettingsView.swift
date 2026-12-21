import SwiftUI

struct ExperimentalSettingsView: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject var placementManager: PlacementModelManager

    var body: some View {
        Form {
            Section {
                Toggle("Remove custom instructions character limit", isOn: $preferences.unlimitedCustomInstructions)
                CustomInstructionsLimitWarning(preferences: preferences)
                Toggle("Interactive widgets in answers", isOn: $preferences.generativeUIEnabled)
                Toggle("Let the model point at your screen", isOn: $preferences.screenAnnotationsEnabled)
                Group {
                    Toggle("Check mark placement before showing", isOn: $preferences.verifyScreenAnnotations)
                    Toggle("Show original screenshot when hovering stale marks", isOn: $preferences.showStaleMarksOnOriginalScreenshot)
                        .help("When the screen has changed since capture, hovering underlined text or the mark card overlays the original screenshot with its marks.")
                    Toggle("Draw arrow from hovered mark to answer text", isOn: $preferences.reverseArrowOnAnnotationHover)
                        .help("When hovering a screen mark or its chip, draws a reversed arrow back to the matching underlined text in the answer (only when a visible underline exists).")
                    Picker("Preferred mark color", selection: $preferences.screenMarkColor) {
                        ForEach(ScreenMarkColor.allCases) { color in
                            Label {
                                Text(color.title)
                            } icon: {
                                Image(systemName: "circle.fill").foregroundStyle(color.annotationColor.color)
                            }
                            .tag(color)
                        }
                    }
                    .help("Default color for marks without a semantic color (checkmarks stay green, X marks stay red, and model-chosen colors are kept). kk still shifts each mark's hue, saturation, or brightness slightly where it would blend into what's behind it.")
                    Stepper(value: $preferences.screenMarkTextScale, in: ScreenMarkStyle.textScales, step: 0.1) {
                        HStack {
                            Text("Mark text size")
                            Spacer()
                            Text("\(Int((preferences.screenMarkTextScale * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityValue("\(Int((preferences.screenMarkTextScale * 100).rounded())) percent")
                    Stepper(value: $preferences.screenMarkLineWidth, in: ScreenMarkStyle.lineWidths, step: 0.5) {
                        HStack {
                            Text("Mark line weight")
                            Spacer()
                            Text(preferences.screenMarkLineWidth.formatted(.number.precision(.fractionLength(0...1))) + " pt").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityValue("\(preferences.screenMarkLineWidth.formatted()) points")
                }
                .disabled(!preferences.screenAnnotationsEnabled)
                .padding(.leading, 18)
            } header: {
                Text("Features")
            } footer: {
                Text("Removing the limit lets custom instructions in Inference grow past \(KKCopy.customInstructionsLimit.formatted()) characters. They're sent with every question and follow-up, so long instructions add cost and latency and use up the model's context. Turning the limit back on never cuts longer instructions; they're sent in full until you shorten them.\n\nInteractive widgets let answers include small tools such as calculators, sliders, and quizzes. They run on your Mac in a sandbox with no network access and are written by your model, so treat them like any other answer.\n\nPointing lets the model draw boxes, circles, straight or curved arrows, checkmarks, X marks, and text notes over your screen when a screen capture is attached; clicks pass through them. Checking placement sends your capture with the proposed marks back to your endpoint once more, which adds a request and a few seconds before marks appear. Turning on stale-mark hover lets you hover underlined text or the mark card after the screen changes to temporarily overlay the original capture with its marks. Drawing an arrow from a hovered mark points from the screen mark or its chip back to its visible underlined text in the answer.")
            }

            PlacementSettingsSection(preferences: preferences, manager: placementManager)
        }
        .formStyle(.grouped)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

private struct PlacementSettingsSection: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject var manager: PlacementModelManager

    var body: some View {
        Section {
            if !preferences.placeInBlankSpace {
                Label("Turn on “Move chat to largest blank space” in General to enable placement models.", systemImage: "info.circle")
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

            if let loadError = manager.lastLoadError {
                Label("Couldn't load placement model; reverted to Original. \(loadError)", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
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
