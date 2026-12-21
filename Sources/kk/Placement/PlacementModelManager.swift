import Combine
import Foundation

enum PlacementModelState: Equatable, Sendable {
    case notDownloaded
    case downloading(progress: Double, bytesReceived: Int64, totalBytes: Int64)
    case verifying
    case ready
    case failed(String)
}

protocol PlacementFileDownloading: Sendable {
    func download(
        from url: URL,
        to destination: URL,
        expectedBytes: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws
}

final class URLSessionPlacementDownloader: NSObject, PlacementFileDownloading, URLSessionDownloadDelegate, @unchecked Sendable {
    private final class Transfer: @unchecked Sendable {
        let destination: URL
        let expectedBytes: Int64
        let progress: @Sendable (Int64) -> Void
        let continuation: CheckedContinuation<Void, Error>
        var completed = false

        init(
            destination: URL,
            expectedBytes: Int64,
            progress: @escaping @Sendable (Int64) -> Void,
            continuation: CheckedContinuation<Void, Error>
        ) {
            self.destination = destination
            self.expectedBytes = expectedBytes
            self.progress = progress
            self.continuation = continuation
        }
    }

    private let lock = NSLock()
    private var transfers: [Int: Transfer] = [:]
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 1800
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func download(
        from url: URL,
        to destination: URL,
        expectedBytes: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        var task: URLSessionDownloadTask?
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let newTask = session.downloadTask(with: url)
                let transfer = Transfer(
                    destination: destination,
                    expectedBytes: expectedBytes,
                    progress: progress,
                    continuation: continuation
                )
                lock.lock()
                transfers[newTask.taskIdentifier] = transfer
                task = newTask
                lock.unlock()
                newTask.resume()
            }
        } onCancel: {
            lock.lock()
            let active = task
            lock.unlock()
            active?.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        lock.lock()
        let transfer = transfers[downloadTask.taskIdentifier]
        lock.unlock()
        transfer?.progress(totalBytesWritten)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        lock.lock()
        guard let transfer = transfers.removeValue(forKey: downloadTask.taskIdentifier), !transfer.completed else {
            lock.unlock()
            return
        }
        transfer.completed = true
        lock.unlock()

        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            transfer.continuation.resume(throwing: NSError(
                domain: "PlacementDownloader",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Server returned HTTP \(http.statusCode) for \(downloadTask.originalRequest?.url?.lastPathComponent ?? "model file")."]
            ))
            return
        }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: transfer.destination.path) {
                try fm.removeItem(at: transfer.destination)
            }
            try fm.moveItem(at: location, to: transfer.destination)
            let attrs = try fm.attributesOfItem(atPath: transfer.destination.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
            if transfer.expectedBytes > 0 && size != transfer.expectedBytes {
                try? fm.removeItem(at: transfer.destination)
                throw NSError(
                    domain: "PlacementDownloader",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "Downloaded file size mismatch (\(size) vs \(transfer.expectedBytes) bytes)."]
                )
            }
            transfer.progress(size)
            transfer.continuation.resume(returning: ())
        } catch {
            transfer.continuation.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        lock.lock()
        guard let transfer = transfers.removeValue(forKey: task.taskIdentifier), !transfer.completed else {
            lock.unlock()
            return
        }
        transfer.completed = true
        lock.unlock()
        transfer.continuation.resume(throwing: error)
    }
}

/// Manages explicit user-initiated downloads, offline verification, single-model loading,
/// selection, and safe deletion of local placement models in app-managed storage.
@MainActor
final class PlacementModelManager: ObservableObject {
    @Published private(set) var states: [String: PlacementModelState] = [:]
    @Published private(set) var loadedModelID: String?
    @Published private(set) var isLoadingModelID: String?
    @Published private(set) var lastLoadError: String?

    let preferences: Preferences
    let storageBaseDirectory: URL
    let engine: any PlacementScoring
    private let downloader: any PlacementFileDownloading
    private var downloadTasks: [String: Task<Void, Never>] = [:]
    private var downloadAttempts: [String: UUID] = [:]
    private var loadTask: Task<Void, Never>?
    private var loadAttemptID: UUID?

    init(
        preferences: Preferences,
        storageBaseDirectory: URL = PlacementStorage.defaultBaseDirectory,
        engine: any PlacementScoring = CompositePlacementEngine(),
        downloader: any PlacementFileDownloading = URLSessionPlacementDownloader()
    ) {
        self.preferences = preferences
        self.storageBaseDirectory = storageBaseDirectory
        self.engine = engine
        self.downloader = downloader
        refreshStates()
    }

    func state(for spec: PlacementModelSpec) -> PlacementModelState {
        states[spec.id] ?? .notDownloaded
    }

    func isReady(_ spec: PlacementModelSpec) -> Bool {
        if case .ready = state(for: spec) { return true }
        return false
    }

    func refreshStates() {
        for spec in PlacementModelSpec.all {
            if downloadTasks[spec.id] != nil { continue }
            if PlacementStorage.isModelReady(spec, baseDirectory: storageBaseDirectory) {
                states[spec.id] = .ready
            } else if case .failed = states[spec.id] {
                continue
            } else {
                states[spec.id] = .notDownloaded
            }
        }
    }

    /// Loads the currently selected model from local disk if it is already downloaded and ready.
    /// Never initiates a download or network request.
    func warmSelectedModelIfReady() {
        guard let spec = preferences.placementSelection.modelSpec,
              PlacementStorage.isModelReady(spec, baseDirectory: storageBaseDirectory) else {
            return
        }
        loadIntoMemory(spec)
    }

    func download(_ spec: PlacementModelSpec) {
        guard downloadTasks[spec.id] == nil else { return }
        if PlacementStorage.isModelReady(spec, baseDirectory: storageBaseDirectory) {
            states[spec.id] = .ready
            return
        }

        let attemptID = UUID()
        let base = storageBaseDirectory
        let staging = base.appendingPathComponent(".staging-\(spec.directoryName)-\(attemptID.uuidString)", isDirectory: true)
        let finalDir = spec.directoryURL(baseDirectory: base)
        let total = spec.totalBytes
        let downloader = self.downloader

        downloadAttempts[spec.id] = attemptID
        states[spec.id] = .downloading(progress: 0, bytesReceived: 0, totalBytes: total)

        downloadTasks[spec.id] = Task { [weak self] in
            defer {
                if let self, self.downloadAttempts[spec.id] == attemptID {
                    self.downloadTasks[spec.id] = nil
                    self.downloadAttempts[spec.id] = nil
                }
            }
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: base, withIntermediateDirectories: true)
                if fm.fileExists(atPath: staging.path) {
                    try fm.removeItem(at: staging)
                }
                try fm.createDirectory(at: staging, withIntermediateDirectories: true)

                var completedBytes: Int64 = 0
                for file in spec.files {
                    try Task.checkCancellation()
                    let destination = staging.appendingPathComponent(file.filename)
                    let baseOffset = completedBytes
                    try await downloader.download(
                        from: spec.downloadURL(for: file),
                        to: destination,
                        expectedBytes: file.expectedBytes
                    ) { [weak self] written in
                        let aggregate = min(total, baseOffset + written)
                        let fraction = total > 0 ? Double(aggregate) / Double(total) : 0
                        Task { @MainActor [weak self] in
                            guard let self, self.downloadAttempts[spec.id] == attemptID else { return }
                            self.states[spec.id] = .downloading(
                                progress: fraction,
                                bytesReceived: aggregate,
                                totalBytes: total
                            )
                        }
                    }
                    completedBytes += file.expectedBytes
                }

                try Task.checkCancellation()
                guard let self, self.downloadAttempts[spec.id] == attemptID else {
                    try? fm.removeItem(at: staging)
                    return
                }
                self.states[spec.id] = .verifying

                if spec.synthesizePreprocessorConfig {
                    try PlacementStorage.ensurePreprocessorConfig(in: staging)
                }
                try PlacementStorage.writeManifest(for: spec, in: staging)

                guard self.downloadAttempts[spec.id] == attemptID else {
                    try? fm.removeItem(at: staging)
                    return
                }
                if fm.fileExists(atPath: finalDir.path) {
                    try fm.removeItem(at: finalDir)
                }
                try fm.moveItem(at: staging, to: finalDir)

                guard PlacementStorage.isModelReady(spec, baseDirectory: base) else {
                    throw NSError(domain: "PlacementModelManager", code: -4, userInfo: [NSLocalizedDescriptionKey: "Model files failed verification after download."])
                }

                self.states[spec.id] = .ready
            } catch is CancellationError {
                try? fm.removeItem(at: staging)
                if let self, self.downloadAttempts[spec.id] == attemptID {
                    self.states[spec.id] = PlacementStorage.isModelReady(spec, baseDirectory: base) ? .ready : .notDownloaded
                }
            } catch {
                try? fm.removeItem(at: staging)
                if let self, self.downloadAttempts[spec.id] == attemptID {
                    self.states[spec.id] = .failed(error.localizedDescription)
                }
            }
        }
    }

    func cancelDownload(_ spec: PlacementModelSpec) {
        downloadAttempts[spec.id] = nil
        downloadTasks[spec.id]?.cancel()
        downloadTasks[spec.id] = nil
        if PlacementStorage.isModelReady(spec, baseDirectory: storageBaseDirectory) {
            states[spec.id] = .ready
        } else {
            states[spec.id] = .notDownloaded
        }
    }

    func retryDownload(_ spec: PlacementModelSpec) {
        cancelDownload(spec)
        download(spec)
    }

    func select(_ selection: PlacementSelection) {
        lastLoadError = nil
        guard let spec = selection.modelSpec else {
            let unloadToken = UUID()
            loadAttemptID = unloadToken
            loadTask?.cancel()
            loadTask = nil
            preferences.placementSelection = .original
            isLoadingModelID = nil
            Task { [weak self] in
                await self?.engine.unloadModel()
                guard let self, self.loadAttemptID == unloadToken else { return }
                self.loadedModelID = nil
                self.loadAttemptID = nil
            }
            return
        }
        guard PlacementStorage.isModelReady(spec, baseDirectory: storageBaseDirectory) else {
            return
        }
        preferences.placementSelection = selection
        loadIntoMemory(spec)
    }

    /// Switches to Original and unloads the active model before removing only that model's files.
    func delete(_ spec: PlacementModelSpec) async {
        cancelDownload(spec)

        let wasSelected = preferences.placementSelection == spec.selection
        let wasLoadingThisSpec = isLoadingModelID == spec.id
        let wasLoadedThisSpec = loadedModelID == spec.id

        if wasSelected {
            preferences.placementSelection = .original
        }
        // Only cancel an in-flight load if the deleted model is the one being loaded (or selected).
        // If model A is loaded and model B is currently loading, deleting A must NOT cancel B.
        if wasLoadingThisSpec || wasSelected {
            loadAttemptID = nil
            loadTask?.cancel()
            loadTask = nil
            isLoadingModelID = nil
        }
        if wasLoadedThisSpec {
            loadedModelID = nil
            if isLoadingModelID == nil {
                await engine.unloadModel()
            }
        } else if (wasLoadingThisSpec || wasSelected), isLoadingModelID == nil, loadedModelID == nil {
            await engine.unloadModel()
        }

        let directory = spec.directoryURL(baseDirectory: storageBaseDirectory)
        // Safety guard: delete strictly inside our app-managed base directory.
        let standardizedBase = storageBaseDirectory.standardizedFileURL.path
        let standardizedTarget = directory.standardizedFileURL.path
        if standardizedTarget.hasPrefix(standardizedBase + "/"),
           FileManager.default.fileExists(atPath: standardizedTarget) {
            try? FileManager.default.removeItem(at: directory)
        }
        states[spec.id] = .notDownloaded
    }

    private func loadIntoMemory(_ spec: PlacementModelSpec) {
        if loadedModelID == spec.id || isLoadingModelID == spec.id { return }
        loadTask?.cancel()
        let attemptID = UUID()
        loadAttemptID = attemptID
        isLoadingModelID = spec.id
        lastLoadError = nil
        let directory = spec.directoryURL(baseDirectory: storageBaseDirectory)
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.engine.loadModel(spec, from: directory)
                guard !Task.isCancelled, self.loadAttemptID == attemptID else { return }
                self.loadedModelID = spec.id
                self.isLoadingModelID = nil
                self.loadAttemptID = nil
            } catch is CancellationError {
                if self.loadAttemptID == attemptID {
                    self.isLoadingModelID = nil
                    self.loadAttemptID = nil
                }
            } catch {
                guard !Task.isCancelled, self.loadAttemptID == attemptID else { return }
                self.loadedModelID = nil
                self.isLoadingModelID = nil
                self.loadAttemptID = nil
                self.lastLoadError = error.localizedDescription
                if self.preferences.placementSelection == spec.selection {
                    self.preferences.placementSelection = .original
                }
            }
        }
    }
}
