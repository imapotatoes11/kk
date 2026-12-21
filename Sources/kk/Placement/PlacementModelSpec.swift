import Foundation

enum PlacementBackend: String, Sendable {
    case mlx
    case gguf
}

/// User-selected placement strategy. Persisted by raw value; unknown values fall back to `.original`.
enum PlacementSelection: String, CaseIterable, Identifiable, Sendable {
    case original
    case jevVision08B = "jev-vision-0.8b"
    case jevVision08BGGUFQ8 = "jev-vision-0.8b-gguf-q8"
    case qwen35Stock08B = "qwen3.5-0.8b-4bit"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "Original"
        case .jevVision08B: "Jev-Vision-0.8B"
        case .jevVision08BGGUFQ8: "Jev-Vision-0.8B (Q8_0 GGUF)"
        case .qwen35Stock08B: "Qwen3.5-0.8B-4bit"
        }
    }

    var modelSpec: PlacementModelSpec? {
        switch self {
        case .original: nil
        case .jevVision08B: .jevVision08B
        case .jevVision08BGGUFQ8: .jevVision08BGGUFQ8
        case .qwen35Stock08B: .qwen35Stock08B
        }
    }

    static var modelCases: [PlacementSelection] { [.jevVision08B, .jevVision08BGGUFQ8, .qwen35Stock08B] }
}

struct PlacementModelFile: Equatable, Sendable {
    let filename: String
    let expectedBytes: Int64
}

struct PlacementModelSpec: Identifiable, Equatable, Sendable {
    let selection: PlacementSelection
    let id: String
    let displayName: String
    let repository: String
    let revision: String
    let backend: PlacementBackend
    let formatSummary: String
    let licenseSummary: String
    let licenseNotice: String?
    let files: [PlacementModelFile]
    let synthesizePreprocessorConfig: Bool
    let minPixels: Int
    let maxPixels: Int
    let deadlineMilliseconds: Int

    init(
        selection: PlacementSelection,
        id: String,
        displayName: String,
        repository: String,
        revision: String,
        backend: PlacementBackend = .mlx,
        formatSummary: String,
        licenseSummary: String,
        licenseNotice: String?,
        files: [PlacementModelFile],
        synthesizePreprocessorConfig: Bool,
        minPixels: Int,
        maxPixels: Int,
        deadlineMilliseconds: Int
    ) {
        self.selection = selection
        self.id = id
        self.displayName = displayName
        self.repository = repository
        self.revision = revision
        self.backend = backend
        self.formatSummary = formatSummary
        self.licenseSummary = licenseSummary
        self.licenseNotice = licenseNotice
        self.files = files
        self.synthesizePreprocessorConfig = synthesizePreprocessorConfig
        self.minPixels = minPixels
        self.maxPixels = maxPixels
        self.deadlineMilliseconds = deadlineMilliseconds
    }

    var totalBytes: Int64 {
        files.reduce(0) { $0 + $1.expectedBytes }
    }

    var shortRevision: String { String(revision.prefix(10)) }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    var directoryName: String { "\(id)-\(shortRevision)" }

    func directoryURL(baseDirectory: URL = PlacementStorage.defaultBaseDirectory) -> URL {
        baseDirectory.appendingPathComponent(directoryName, isDirectory: true)
    }

    func downloadURL(for file: PlacementModelFile) -> URL {
        URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file.filename)")!
    }

    static let jevVision08B = PlacementModelSpec(
        selection: .jevVision08B,
        id: "jev-vision-0.8b",
        displayName: "Jev-Vision-0.8B",
        repository: "IntelligenceLab/Jev-Vision-0.8B",
        revision: "1d52bbfef7b21f267d7c8d63ed64ab856a87105d",
        formatSummary: "BF16 safetensors (MLX Swift)",
        licenseSummary: "mixed-source-research (prototype only)",
        licenseNotice: "Research-use weights with mixed upstream terms. Prototype only; do not redistribute or ship without license review.",
        files: [
            .init(filename: "config.json", expectedBytes: 2_699),
            .init(filename: "generation_config.json", expectedBytes: 116),
            .init(filename: "processor_config.json", expectedBytes: 1_219),
            .init(filename: "tokenizer.json", expectedBytes: 19_989_339),
            .init(filename: "tokenizer_config.json", expectedBytes: 1_554),
            .init(filename: "chat_template.jinja", expectedBytes: 7_755),
            .init(filename: "model.safetensors", expectedBytes: 1_706_030_528),
        ],
        synthesizePreprocessorConfig: true,
        minPixels: 65_536,
        maxPixels: 524_288,
        deadlineMilliseconds: 450
    )

    static let jevVision08BGGUFQ8 = PlacementModelSpec(
        selection: .jevVision08BGGUFQ8,
        id: "jev-vision-0.8b-gguf-q8",
        displayName: "Jev-Vision-0.8B (Q8_0 GGUF)",
        repository: "nikolaus714/jev-vision-0.8b-GGUF",
        revision: "a59ab2ee71cb31fb59b1087fc3c3c90c2e19b016",
        backend: .gguf,
        formatSummary: "Q8_0 GGUF + BF16 mmproj (llama.cpp Metal)",
        licenseSummary: "mixed-source-research (prototype only)",
        licenseNotice: "Research-use weights with mixed upstream terms. Prototype only; do not redistribute or ship without license review.",
        files: [
            .init(filename: "jev-vision-0.8b-Q8_0.gguf", expectedBytes: 811_845_120),
            .init(filename: "mmproj-jev-vision-0.8b-bf16.gguf", expectedBytes: 207_346_688),
        ],
        synthesizePreprocessorConfig: false,
        minPixels: 65_536,
        maxPixels: 524_288,
        deadlineMilliseconds: 450
    )

    static let qwen35Stock08B = PlacementModelSpec(
        selection: .qwen35Stock08B,
        id: "qwen3.5-0.8b-4bit",
        displayName: "Qwen3.5-0.8B-4bit",
        repository: "mlx-community/Qwen3.5-0.8B-4bit",
        revision: "da28692b5f139cb0ec58a356b437486b7dac7462",
        formatSummary: "4-bit MLX safetensors (control)",
        licenseSummary: "Apache-2.0",
        licenseNotice: "Stock baseline control model.",
        files: [
            .init(filename: "config.json", expectedBytes: 3_112),
            .init(filename: "preprocessor_config.json", expectedBytes: 390),
            .init(filename: "processor_config.json", expectedBytes: 1_300),
            .init(filename: "model.safetensors.index.json", expectedBytes: 71_473),
            .init(filename: "tokenizer.json", expectedBytes: 19_989_343),
            .init(filename: "tokenizer_config.json", expectedBytes: 1_139),
            .init(filename: "chat_template.jinja", expectedBytes: 7_755),
            .init(filename: "vocab.json", expectedBytes: 6_722_759),
            .init(filename: "model.safetensors", expectedBytes: 625_229_487),
        ],
        synthesizePreprocessorConfig: false,
        minPixels: 65_536,
        maxPixels: 524_288,
        deadlineMilliseconds: 450
    )

    static let all: [PlacementModelSpec] = [.jevVision08B, .jevVision08BGGUFQ8, .qwen35Stock08B]
}

enum PlacementStorage {
    static let manifestFilename = "kk-placement-manifest.json"

    static var defaultBaseDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("kk", isDirectory: true)
            .appendingPathComponent("PlacementModels", isDirectory: true)
    }

    struct Manifest: Codable, Equatable, Sendable {
        let modelID: String
        let repository: String
        let revision: String
        let completedFiles: [String: Int64]
    }

    /// Verifies that a model directory holds the exact pinned revision and all expected file sizes.
    static func isModelReady(_ spec: PlacementModelSpec, baseDirectory: URL = defaultBaseDirectory) -> Bool {
        let directory = spec.directoryURL(baseDirectory: baseDirectory)
        let fm = FileManager.default
        let manifestURL = directory.appendingPathComponent(manifestFilename)
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.modelID == spec.id,
              manifest.repository == spec.repository,
              manifest.revision == spec.revision else {
            return false
        }
        for file in spec.files {
            let fileURL = directory.appendingPathComponent(file.filename)
            guard let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
                  let size = (attrs[.size] as? NSNumber)?.int64Value,
                  size == file.expectedBytes,
                  manifest.completedFiles[file.filename] == file.expectedBytes else {
                return false
            }
        }
        return true
    }

    /// Synthesizes a flattened `preprocessor_config.json` from Hugging Face's nested `processor_config.json`
    /// when a raw HF checkpoint (like `IntelligenceLab/Jev-Vision-0.8B`) does not ship one.
    static func ensurePreprocessorConfig(in directory: URL) throws {
        let preprocessorURL = directory.appendingPathComponent("preprocessor_config.json")
        if FileManager.default.fileExists(atPath: preprocessorURL.path) { return }
        let processorURL = directory.appendingPathComponent("processor_config.json")
        let data = try Data(contentsOf: processorURL)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var imageProcessor = root["image_processor"] as? [String: Any] else {
            throw NSError(
                domain: "PlacementStorage",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Missing image_processor object in processor_config.json."]
            )
        }
        if let processorClass = root["processor_class"] as? String {
            imageProcessor["processor_class"] = processorClass
        }
        let encoded = try JSONSerialization.data(withJSONObject: imageProcessor, options: [.prettyPrinted, .sortedKeys])
        try encoded.write(to: preprocessorURL, options: .atomic)
    }

    static func writeManifest(for spec: PlacementModelSpec, in directory: URL) throws {
        var sizes: [String: Int64] = [:]
        for file in spec.files {
            sizes[file.filename] = file.expectedBytes
        }
        let manifest = Manifest(
            modelID: spec.id,
            repository: spec.repository,
            revision: spec.revision,
            completedFiles: sizes
        )
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: directory.appendingPathComponent(manifestFilename), options: .atomic)
    }
}
