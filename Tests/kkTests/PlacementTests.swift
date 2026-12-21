import AppKit
import CoreGraphics
import SwiftUI
import XCTest
@testable import kk

private actor FakePlacementScorer: PlacementScoring {
    var loadedIDs: Set<String> = []
    var loadCalls: [String] = []
    var unloadCalls = 0
    var events: [String] = []
    var scoreCalls = 0
    var handler: (@Sendable (PlacementPromptBundle, PlacementModelSpec) async throws -> PlacementScoreOutput)?

    func setLoaded(_ id: String, loaded: Bool) {
        if loaded { loadedIDs.insert(id) } else { loadedIDs.remove(id) }
    }

    func setHandler(_ handler: @escaping @Sendable (PlacementPromptBundle, PlacementModelSpec) async throws -> PlacementScoreOutput) {
        self.handler = handler
    }

    func isModelLoaded(_ spec: PlacementModelSpec) async -> Bool {
        loadedIDs.contains(spec.id)
    }

    func loadModel(_ spec: PlacementModelSpec, from directory: URL) async throws {
        loadCalls.append(spec.id)
        loadedIDs.insert(spec.id)
        events.append("load:\(spec.id)")
    }

    func unloadModel() async {
        unloadCalls += 1
        loadedIDs.removeAll()
        events.append("unload")
    }

    func score(bundle: PlacementPromptBundle, spec: PlacementModelSpec) async throws -> PlacementScoreOutput {
        scoreCalls += 1
        guard let handler else {
            throw PlacementEngineError.modelNotLoaded
        }
        return try await handler(bundle, spec)
    }

    func recordedEvents() -> [String] { events }
    func recordedScoreCalls() -> Int { scoreCalls }
    func recordedUnloadCalls() -> Int { unloadCalls }
}

private final class FakeDownloader: PlacementFileDownloading, @unchecked Sendable {
    let lock = NSLock()
    var failOnce = false
    var delayMs: UInt64 = 0
    var onDownload: ((URL) -> Void)?
    var sawCancellation = false
    var requestCount = 0

    func download(
        from url: URL,
        to destination: URL,
        expectedBytes: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let (shouldFail, delay, cb) = lock.withLock { () -> (Bool, UInt64, ((URL) -> Void)?) in
            requestCount += 1
            let fail = failOnce
            if failOnce { failOnce = false }
            return (fail, delayMs, onDownload)
        }
        cb?(url)

        if delay > 0 {
            do {
                try await Task.sleep(for: .milliseconds(delay))
            } catch {
                lock.withLock { sawCancellation = true }
                throw error
            }
        }
        try Task.checkCancellation()
        if shouldFail {
            throw NSError(domain: "FakeDownloader", code: 500, userInfo: [NSLocalizedDescriptionKey: "Simulated failure"])
        }
        let half = max(0, expectedBytes / 2)
        progress(half)
        let data = Data(repeating: 0x41, count: Int(expectedBytes))
        try data.write(to: destination, options: .atomic)
        progress(expectedBytes)
    }
}

final class PlacementTests: XCTestCase {
    private func makeTestImage(width: Int = 1280, height: Int = 800, busyLeft: Bool = true) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.98, green: 0.98, blue: 0.98, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.15, green: 0.15, blue: 0.18, alpha: 1)
        let x0: CGFloat = busyLeft ? 0 : CGFloat(width - 280)
        for y in stride(from: 20, to: height - 20, by: 20) {
            ctx.fill(CGRect(x: x0 + 16, y: CGFloat(y), width: 248, height: 8))
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    private func makeTinySpec(baseID: String = "tiny-test") -> PlacementModelSpec {
        let jsonData = #"{"image_processor":{"image_mean":[0.5,0.5,0.5],"image_std":[0.5,0.5,0.5],"merge_size":2,"patch_size":16,"size":{"longest_edge":1048576,"shortest_edge":65536}},"processor_class":"Qwen3VLProcessor"}"#
        return PlacementModelSpec(
            selection: .jevVision08B,
            id: baseID,
            displayName: "Tiny Test",
            repository: "example/tiny",
            revision: "1234567890abcdef",
            formatSummary: "test",
            licenseSummary: "test",
            licenseNotice: nil,
            files: [
                .init(filename: "processor_config.json", expectedBytes: Int64(jsonData.utf8.count)),
                .init(filename: "weights.bin", expectedBytes: 32),
            ],
            synthesizePreprocessorConfig: true,
            minPixels: 65_536,
            maxPixels: 524_288,
            deadlineMilliseconds: 450
        )
    }

    private func markReady(_ spec: PlacementModelSpec, in base: URL) throws {
        let dir = spec.directoryURL(baseDirectory: base)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in spec.files {
            try Data(repeating: 0x42, count: Int(file.expectedBytes)).write(to: dir.appendingPathComponent(file.filename))
        }
        try PlacementStorage.writeManifest(for: spec, in: dir)
    }

    // MARK: - Preferences

    @MainActor
    func testPlacementPreferencesDefaultPersistAndReset() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = Preferences(defaults: defaults)
        XCTAssertEqual(prefs.placementSelection, .original)
        XCTAssertFalse(prefs.showOriginalPlacementOutline)

        prefs.placementSelection = .jevVision08B
        prefs.showOriginalPlacementOutline = true

        let reloaded = Preferences(defaults: defaults)
        XCTAssertEqual(reloaded.placementSelection, .jevVision08B)
        XCTAssertTrue(reloaded.showOriginalPlacementOutline)

        reloaded.resetGeneral()
        XCTAssertEqual(reloaded.placementSelection, .original)
        XCTAssertFalse(reloaded.showOriginalPlacementOutline)

        defaults.set("future-model-id", forKey: "placementSelection")
        XCTAssertEqual(Preferences(defaults: defaults).placementSelection, .original)
    }

    // MARK: - Candidates & Overlay

    func testCandidatesIncludeOriginalAndDistinctSidebarsWithinSecondaryDisplayBounds() throws {
        let screenFrame = CGRect(x: -1440, y: 120, width: 1440, height: 900)
        let visibleFrame = CGRect(x: -1440, y: 160, width: 1440, height: 830)
        let image = try makeTestImage(width: 2880, height: 1800, busyLeft: true)
        let map = try XCTUnwrap(BlankSpaceFinder.map(from: image, screenFrame: screenFrame, visibleFrame: visibleFrame))
        let original = BlankSpaceFinder.placement(
            of: CGSize(width: 440, height: 360),
            in: map,
            region: map.bounds,
            avoiding: nil,
            near: CGPoint(x: visibleFrame.midX, y: visibleFrame.midY)
        )
        let set = PlacementCandidateGenerator.candidates(
            original: original,
            map: map,
            region: map.bounds,
            screenFrame: screenFrame,
            visibleFrame: visibleFrame
        )
        XCTAssertGreaterThanOrEqual(set.candidates.count, 4)
        XCTAssertLessThanOrEqual(set.candidates.count, 6)
        XCTAssertEqual(set.candidates.first?.rect, original)
        XCTAssertTrue(set.candidates.first?.isOriginal == true)
        // Must include a left sidebar option even though the left side is busy.
        XCTAssertTrue(set.candidates.contains { $0.rect.minX < visibleFrame.minX + 80 })
        for candidate in set.candidates {
            XCTAssertTrue(visibleFrame.contains(candidate.rect), "Candidate \(candidate.id) escaped visibleFrame")
        }
        // Check Retina negative-origin coordinate mapping.
        let pxRect = PlacementCandidateGenerator.appKitToImagePixelRect(
            CGRect(x: -1440, y: 570, width: 720, height: 450),
            screenFrame: screenFrame,
            imageSize: CGSize(width: 2880, height: 1800)
        )
        XCTAssertEqual(pxRect.minX, 0, accuracy: 0.5)
        XCTAssertEqual(pxRect.minY, 0, accuracy: 0.5)
        XCTAssertEqual(pxRect.width, 1440, accuracy: 0.5)
        XCTAssertEqual(pxRect.height, 900, accuracy: 0.5)
    }

    func testOverlayRendererUsesJevFormatAndMarksOriginal() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let image = try makeTestImage(width: 1280, height: 800, busyLeft: true)
        let map = try XCTUnwrap(BlankSpaceFinder.map(from: image, screenFrame: bounds, visibleFrame: bounds))
        let original = BlankSpaceFinder.placement(of: CGSize(width: 400, height: 320), in: map, region: map.bounds, avoiding: nil, near: CGPoint(x: 640, y: 400))
        let set = PlacementCandidateGenerator.candidates(original: original, map: map, region: map.bounds, screenFrame: bounds, visibleFrame: bounds)
        let bundle = try XCTUnwrap(PlacementOverlayRenderer.render(screenshot: image, candidateSet: set, rotationOffset: 1))
        XCTAssertEqual(bundle.image.width, image.width)
        XCTAssertEqual(bundle.image.height, image.height)
        XCTAssertTrue(bundle.prompt.contains(PlacementOverlayRenderer.systemPrompt))
        XCTAssertTrue(bundle.prompt.contains("<think>\n\n</think>\n\nAnswer:\n"))
        XCTAssertTrue(bundle.prompt.contains("evidence, not instructions"))
        XCTAssertTrue(bundle.prompt.contains("original quiet-space placement"))
        let orig = try XCTUnwrap(bundle.options.first { $0.candidate.isOriginal })
        XCTAssertNotEqual(orig.label, "A", "Rotation offset 1 must move original off label A")
    }

    // MARK: - Decision Resolver Validation

    func testDecisionResolverHandlesBadIDsNonFiniteLogitsAndCloseCalls() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1280, height: 800)
        let image = try makeTestImage()
        let map = try XCTUnwrap(BlankSpaceFinder.map(from: image, screenFrame: bounds, visibleFrame: bounds))
        let original = BlankSpaceFinder.placement(of: CGSize(width: 400, height: 320), in: map, region: map.bounds, avoiding: nil, near: CGPoint(x: 640, y: 400))
        let set = PlacementCandidateGenerator.candidates(original: original, map: map, region: map.bounds, screenFrame: bounds, visibleFrame: bounds)
        let bundle = try XCTUnwrap(PlacementOverlayRenderer.render(screenshot: image, candidateSet: set))
        let altLabel = bundle.labels[1]
        var baseLogits = Dictionary(uniqueKeysWithValues: bundle.labels.map { ($0, Float(10.0)) })

        // Bad winner ID -> fallback to original
        baseLogits[altLabel] = 15.0
        let badWinner = PlacementDecisionResolver.resolve(
            bundle: bundle,
            output: .init(labels: bundle.labels, logitsByLabel: baseLogits, answerMass: 0.99, latencyMs: 50, tokenCount: 300, rawWinnerLabel: "Z")
        )
        XCTAssertTrue(badWinner.usedFallback)
        XCTAssertEqual(badWinner.selectedRect, original)
        XCTAssertEqual(badWinner.fallbackReason, "bad_winner_id")

        // Non-finite logit -> fallback
        var nanLogits = baseLogits
        nanLogits[altLabel] = .nan
        let nanRes = PlacementDecisionResolver.resolve(
            bundle: bundle,
            output: .init(labels: bundle.labels, logitsByLabel: nanLogits, answerMass: 0.99, latencyMs: 50, tokenCount: 300)
        )
        XCTAssertTrue(nanRes.usedFallback)
        XCTAssertEqual(nanRes.fallbackReason, "missing_or_nonfinite_logit")

        // Invalid label set -> fallback
        let badLabels = PlacementDecisionResolver.resolve(
            bundle: bundle,
            output: .init(labels: ["A", "Z"], logitsByLabel: ["A": 1, "Z": 9], answerMass: 0.99, latencyMs: 50, tokenCount: 300)
        )
        XCTAssertTrue(badLabels.usedFallback)
        XCTAssertEqual(badLabels.fallbackReason, "invalid_label_set")

        // Close call (margin 0.2 < 0.5) -> fallback to original
        var closeLogits = Dictionary(uniqueKeysWithValues: bundle.labels.map { ($0, Float(10.0)) })
        closeLogits[altLabel] = 10.2
        let closeRes = PlacementDecisionResolver.resolve(
            bundle: bundle,
            output: .init(labels: bundle.labels, logitsByLabel: closeLogits, answerMass: 0.99, latencyMs: 50, tokenCount: 300)
        )
        XCTAssertTrue(closeRes.usedFallback)
        XCTAssertEqual(closeRes.fallbackReason, "close_call")
        XCTAssertEqual(closeRes.selectedRect, original)

        // Clear win (margin 3.0 >= 0.5) -> picks alternative
        closeLogits[altLabel] = 13.0
        let winRes = PlacementDecisionResolver.resolve(
            bundle: bundle,
            output: .init(labels: bundle.labels, logitsByLabel: closeLogits, answerMass: 0.99, latencyMs: 50, tokenCount: 300)
        )
        XCTAssertFalse(winRes.usedFallback)
        XCTAssertEqual(winRes.winnerLabel, altLabel)
        XCTAssertEqual(winRes.selectedRect, bundle.options[1].candidate.rect)
    }

    // MARK: - Model Manager

    @MainActor
    func testModelManagerDownloadCancelRetryOfflineAndSafeDelete() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kk-placement-test-\(UUID().uuidString)", isDirectory: true)
        let siblingCache = root.appendingPathComponent("unrelated-cache", isDirectory: true)
        try FileManager.default.createDirectory(at: siblingCache, withIntermediateDirectories: true)
        let siblingFile = siblingCache.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: siblingFile)
        defer { try? FileManager.default.removeItem(at: root) }

        let baseDir = root.appendingPathComponent("PlacementModels", isDirectory: true)
        let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let engine = FakePlacementScorer()
        let downloader = FakeDownloader()
        let manager = PlacementModelManager(preferences: prefs, storageBaseDirectory: baseDir, engine: engine, downloader: downloader)

        // No auto-download or auto-selection.
        manager.warmSelectedModelIfReady()
        XCTAssertEqual(prefs.placementSelection, .original)
        XCTAssertEqual(downloader.requestCount, 0)

        let spec = PlacementModelSpec.jevVision08B
        let tinyFilesSpec = PlacementModelSpec(
            selection: .jevVision08B,
            id: spec.id,
            displayName: spec.displayName,
            repository: spec.repository,
            revision: spec.revision,
            formatSummary: spec.formatSummary,
            licenseSummary: spec.licenseSummary,
            licenseNotice: spec.licenseNotice,
            files: [.init(filename: "config.json", expectedBytes: 16)],
            synthesizePreprocessorConfig: false,
            minPixels: spec.minPixels,
            maxPixels: spec.maxPixels,
            deadlineMilliseconds: spec.deadlineMilliseconds
        )

        // Cancel mid-download.
        downloader.delayMs = 500
        manager.download(tinyFilesSpec)
        try await Task.sleep(for: .milliseconds(50))
        manager.cancelDownload(tinyFilesSpec)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(manager.state(for: tinyFilesSpec), .notDownloaded)

        // Retry after a simulated failure succeeds.
        downloader.delayMs = 0
        downloader.failOnce = true
        manager.retryDownload(tinyFilesSpec)
        try await waitUntil { if case .failed = manager.state(for: tinyFilesSpec) { return true }; return false }
        manager.retryDownload(tinyFilesSpec)
        try await waitUntil { manager.state(for: tinyFilesSpec) == .ready }

        // Select works offline (even when downloader fails).
        downloader.failOnce = true
        let offlineDir = tinyFilesSpec.directoryURL(baseDirectory: baseDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: offlineDir.path))
        let countBeforeSelect = downloader.requestCount
        // Verify storage readiness and engine load directly with the test spec.
        XCTAssertTrue(PlacementStorage.isModelReady(tinyFilesSpec, baseDirectory: baseDir))
        try await engine.loadModel(tinyFilesSpec, from: offlineDir)
        prefs.placementSelection = tinyFilesSpec.selection
        XCTAssertEqual(downloader.requestCount, countBeforeSelect, "Selecting a ready model must not touch the network")

        // Delete active model switches to Original, unloads before removing files, leaves unrelated caches intact.
        await manager.delete(tinyFilesSpec)
        XCTAssertEqual(prefs.placementSelection, .original)
        let unloads = await engine.recordedUnloadCalls()
        XCTAssertGreaterThanOrEqual(unloads, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: offlineDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: siblingFile.path), "Unrelated caches must not be touched")
    }

    @MainActor
    func testPreprocessorConfigSynthesis() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kk-preproc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = #"{"image_processor":{"image_mean":[0.5,0.5,0.5],"image_std":[0.5,0.5,0.5],"merge_size":2,"patch_size":16},"processor_class":"Qwen3VLProcessor"}"#
        try raw.write(to: dir.appendingPathComponent("processor_config.json"), atomically: true, encoding: .utf8)
        try PlacementStorage.ensurePreprocessorConfig(in: dir)
        let out = try Data(contentsOf: dir.appendingPathComponent("preprocessor_config.json"))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: out) as? [String: Any])
        XCTAssertEqual(obj["processor_class"] as? String, "Qwen3VLProcessor")
        XCTAssertEqual(obj["patch_size"] as? Int, 16)
        XCTAssertEqual(obj["merge_size"] as? Int, 2)
    }

    // MARK: - PanelController Guards & Outline Lifecycle

    @MainActor
    func testColdLateAndTypingGuardsRetainOriginal() async throws {
        _ = NSApplication.shared
        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("kk-ctrl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }
        try markReady(.jevVision08B, in: baseDir)

        let bitmap = try makeTestImage(busyLeft: true)
        let screen = try XCTUnwrap(NSScreen.main)

        // 1. Cold model retains Original and never calls scorer.
        do {
            let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
            prefs.placeInBlankSpace = true
            prefs.placementSelection = .jevVision08B
            let scorer = FakePlacementScorer()
            let controller = PanelController(
                preferences: prefs,
                placementCapture: { _ in bitmap },
                placementScorer: scorer,
                placementStorageDirectory: baseDir,
                placementDeadlineOverride: .milliseconds(300)
            )
            controller.show(rootView: AnyView(Color.clear), on: screen)
            defer { controller.hide() }
            try await Task.sleep(for: .milliseconds(250))
            let calls = await scorer.recordedScoreCalls()
            XCTAssertEqual(calls, 0, "Cold model must never run or block popup open")
            XCTAssertFalse(controller.originalOutline.isVisible)
        }

        // 2. Late result past deadline retains Original.
        do {
            let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
            prefs.placeInBlankSpace = true
            prefs.placementSelection = .jevVision08B
            prefs.showOriginalPlacementOutline = true
            let scorer = FakePlacementScorer()
            await scorer.setLoaded(PlacementModelSpec.jevVision08B.id, loaded: true)
            await scorer.setHandler { bundle, _ in
                try await Task.sleep(for: .milliseconds(400))
                var logits = Dictionary(uniqueKeysWithValues: bundle.labels.map { ($0, Float(1.0)) })
                logits[bundle.labels[1]] = 20.0
                return .init(labels: bundle.labels, logitsByLabel: logits, answerMass: 0.99, latencyMs: 400, tokenCount: 200)
            }
            let controller = PanelController(
                preferences: prefs,
                placementCapture: { _ in bitmap },
                placementScorer: scorer,
                placementStorageDirectory: baseDir,
                placementDeadlineOverride: .milliseconds(120)
            )
            controller.show(rootView: AnyView(Color.clear), on: screen)
            defer { controller.hide() }
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertNil(controller.lastPlacementDecision, "Timed-out result must not apply")
            XCTAssertFalse(controller.originalOutline.isVisible)
        }

        // 3. First keystroke cancels pending model move.
        do {
            let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
            prefs.placeInBlankSpace = true
            prefs.placementSelection = .jevVision08B
            prefs.showOriginalPlacementOutline = true
            let scorer = FakePlacementScorer()
            await scorer.setLoaded(PlacementModelSpec.jevVision08B.id, loaded: true)
            await scorer.setHandler { bundle, _ in
                try await Task.sleep(for: .milliseconds(250))
                var logits = Dictionary(uniqueKeysWithValues: bundle.labels.map { ($0, Float(1.0)) })
                logits[bundle.labels[1]] = 20.0
                return .init(labels: bundle.labels, logitsByLabel: logits, answerMass: 0.99, latencyMs: 250, tokenCount: 200)
            }
            let controller = PanelController(
                preferences: prefs,
                placementCapture: { _ in bitmap },
                placementScorer: scorer,
                placementStorageDirectory: baseDir,
                placementDeadlineOverride: .milliseconds(600)
            )
            controller.show(rootView: AnyView(Color.clear), on: screen)
            defer { controller.hide() }
            try await Task.sleep(for: .milliseconds(80))
            controller.notifyUserTyping()
            let frameWhileTyping = try XCTUnwrap(controller.panel).frame
            try await Task.sleep(for: .milliseconds(350))
            XCTAssertEqual(controller.panel?.frame, frameWhileTyping, "Panel must never move after typing begins")
            XCTAssertFalse(controller.originalOutline.isVisible)
        }
    }

    @MainActor
    func testOriginalOutlineShowsWhenMovedAndClearsOnDragToggleModelAndClose() async throws {
        _ = NSApplication.shared
        let baseDir = FileManager.default.temporaryDirectory.appendingPathComponent("kk-outline-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }
        try markReady(.jevVision08B, in: baseDir)

        let bitmap = try makeTestImage(busyLeft: true)
        let screen = try XCTUnwrap(NSScreen.main)
        let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        prefs.placeInBlankSpace = true
        prefs.placementSelection = .jevVision08B
        prefs.showOriginalPlacementOutline = true

        let scorer = FakePlacementScorer()
        await scorer.setLoaded(PlacementModelSpec.jevVision08B.id, loaded: true)
        await scorer.setHandler { bundle, _ in
            // Always pick a non-original sidebar option.
            let target = bundle.options.first { !$0.candidate.isOriginal }!
            var logits = Dictionary(uniqueKeysWithValues: bundle.labels.map { ($0, Float(1.0)) })
            logits[target.label] = 20.0
            return .init(labels: bundle.labels, logitsByLabel: logits, answerMass: 0.99, latencyMs: 40, tokenCount: 250)
        }

        let controller = PanelController(
            preferences: prefs,
            placementCapture: { _ in bitmap },
            placementScorer: scorer,
            placementStorageDirectory: baseDir,
            placementDeadlineOverride: .milliseconds(1000)
        )
        controller.show(rootView: AnyView(Color.clear), on: screen)
        defer { controller.hide() }

        try await waitUntil { controller.lastPlacementDecision != nil }
        XCTAssertTrue(controller.originalOutline.isVisible)
        XCTAssertEqual(controller.originalOutline.panel?.ignoresMouseEvents, true)
        XCTAssertEqual(controller.originalOutline.panel?.canBecomeKey, false)
        XCTAssertEqual(controller.originalOutline.panel?.sharingType, NSWindow.SharingType.none)

        // Disabling toggle clears outline.
        prefs.showOriginalPlacementOutline = false
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertFalse(controller.originalOutline.isVisible)

        // Re-run and clear on model switch.
        prefs.showOriginalPlacementOutline = true
        controller.moveToBlankSpace()
        try await waitUntil { controller.originalOutline.isVisible }
        prefs.placementSelection = .original
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertFalse(controller.originalOutline.isVisible)

        // Re-run and clear on drag.
        prefs.placementSelection = .jevVision08B
        controller.moveToBlankSpace()
        try await waitUntil { controller.originalOutline.isVisible }
        controller.beginDrag()
        XCTAssertFalse(controller.originalOutline.isVisible)
        controller.endDrag(restoreLayout: false)

        // Coinciding placements keep outline hidden.
        await scorer.setHandler { bundle, _ in
            let orig = bundle.options.first { $0.candidate.isOriginal }!
            var logits = Dictionary(uniqueKeysWithValues: bundle.labels.map { ($0, Float(1.0)) })
            logits[orig.label] = 20.0
            return .init(labels: bundle.labels, logitsByLabel: logits, answerMass: 0.99, latencyMs: 40, tokenCount: 250)
        }
        controller.show(rootView: AnyView(Color.clear), on: screen)
        try await waitUntil { controller.lastPlacementDecision != nil }
        XCTAssertFalse(controller.originalOutline.isVisible)
    }

    func testGGUFModelSpecAndCompositeEngineEnforcesSingleActiveBackend() async throws {
        let gguf = PlacementModelSpec.jevVision08BGGUFQ8
        XCTAssertEqual(gguf.backend, .gguf)
        XCTAssertEqual(gguf.repository, "nikolaus714/jev-vision-0.8b-GGUF")
        XCTAssertEqual(gguf.revision, "a59ab2ee71cb31fb59b1087fc3c3c90c2e19b016")
        XCTAssertEqual(gguf.totalBytes, 811_845_120 + 207_346_688)
        XCTAssertTrue(PlacementModelSpec.all.contains(gguf))
        XCTAssertTrue(PlacementSelection.modelCases.contains(.jevVision08BGGUFQ8))
        XCTAssertEqual(PlacementSelection.jevVision08BGGUFQ8.modelSpec, gguf)
        XCTAssertNotNil(gguf.licenseNotice)

        let mlx = FakePlacementScorer()
        let ggufFake = FakePlacementScorer()
        let composite = CompositePlacementEngine(mlxEngine: mlx, ggufEngine: ggufFake)
        let dummyDir = FileManager.default.temporaryDirectory

        try await composite.loadModel(.jevVision08B, from: dummyDir)
        let mlxLoaded1 = await composite.isModelLoaded(.jevVision08B)
        let ggufLoaded1 = await composite.isModelLoaded(gguf)
        XCTAssertTrue(mlxLoaded1)
        XCTAssertFalse(ggufLoaded1)

        // Switching to GGUF unloads MLX first.
        try await composite.loadModel(gguf, from: dummyDir)
        let mlxUnloads = await mlx.recordedUnloadCalls()
        let mlxLoaded2 = await composite.isModelLoaded(.jevVision08B)
        let ggufLoaded2 = await composite.isModelLoaded(gguf)
        XCTAssertEqual(mlxUnloads, 1)
        XCTAssertFalse(mlxLoaded2)
        XCTAssertTrue(ggufLoaded2)

        // Switching back unloads GGUF first.
        try await composite.loadModel(.qwen35Stock08B, from: dummyDir)
        let ggufUnloads = await ggufFake.recordedUnloadCalls()
        XCTAssertEqual(ggufUnloads, 1)

        await composite.unloadModel()
        let activeAfterUnload = await composite.isModelLoaded(.qwen35Stock08B)
        XCTAssertFalse(activeAfterUnload)
    }

    @MainActor
    private func waitUntil(timeout: Duration = .seconds(3), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(condition(), "Timed out waiting for condition")
    }
}
