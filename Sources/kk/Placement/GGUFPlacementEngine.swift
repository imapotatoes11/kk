import CoreGraphics
import Foundation
import llama

/// Single-model native Apple Silicon GGUF runtime powered by `llama.cpp` (`llama.xcframework`) + `mtmd` on Metal.
/// Scores exact next-token letter logits in one forward pass with thinking disabled and no text generation.
actor GGUFPlacementEngine: PlacementScoring {
    private final class LoadedModel: @unchecked Sendable {
        let spec: PlacementModelSpec
        let model: OpaquePointer
        let vocab: OpaquePointer
        let context: OpaquePointer
        let mtmdContext: OpaquePointer
        let letterIDs: [String: llama_token]
        let marker: String
        let nVocab: Int

        init(
            spec: PlacementModelSpec,
            model: OpaquePointer,
            vocab: OpaquePointer,
            context: OpaquePointer,
            mtmdContext: OpaquePointer,
            letterIDs: [String: llama_token],
            marker: String
        ) {
            self.spec = spec
            self.model = model
            self.vocab = vocab
            self.context = context
            self.mtmdContext = mtmdContext
            self.letterIDs = letterIDs
            self.marker = marker
            self.nVocab = Int(llama_vocab_n_tokens(vocab))
        }

        deinit {
            mtmd_free(mtmdContext)
            llama_free(context)
            llama_model_free(model)
        }
    }

    private static let backendInit: Void = {
        llama_log_set({ _, _, _ in }, nil)
        mtmd_log_set({ _, _, _ in }, nil)
        llama_backend_init()
    }()

    private var loaded: LoadedModel?
    private var loadingSpecID: String?

    func isModelLoaded(_ spec: PlacementModelSpec) async -> Bool {
        loaded?.spec.id == spec.id
    }

    func loadedModelID() -> String? {
        loaded?.spec.id
    }

    func loadModel(_ spec: PlacementModelSpec, from directory: URL) async throws {
        if loaded?.spec.id == spec.id { return }
        if loadingSpecID == spec.id { return }
        loadingSpecID = spec.id
        defer { loadingSpecID = nil }

        // Release any previously loaded GGUF model before loading the new one.
        loaded = nil
        _ = Self.backendInit

        guard let modelFile = spec.files.first(where: { $0.filename.hasSuffix(".gguf") && !$0.filename.localizedCaseInsensitiveContains("mmproj") }),
              let mmprojFile = spec.files.first(where: { $0.filename.hasSuffix(".gguf") && $0.filename.localizedCaseInsensitiveContains("mmproj") }) else {
            throw PlacementEngineError.shapeMismatch("GGUF spec missing model or mmproj file.")
        }

        let modelURL = directory.appendingPathComponent(modelFile.filename)
        let mmprojURL = directory.appendingPathComponent(mmprojFile.filename)

        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = 99
        guard let model = llama_model_load_from_file(modelURL.path, modelParams) else {
            throw PlacementEngineError.shapeMismatch("Failed to load GGUF model from disk.")
        }
        guard let vocab = llama_model_get_vocab(model) else {
            llama_model_free(model)
            throw PlacementEngineError.shapeMismatch("GGUF model has no vocabulary.")
        }

        var ctxParams = llama_context_default_params()
        ctxParams.n_ctx = 4096
        ctxParams.n_batch = 512
        ctxParams.n_ubatch = 512
        ctxParams.n_threads = 4
        ctxParams.n_threads_batch = 4
        guard let context = llama_init_from_model(model, ctxParams) else {
            llama_model_free(model)
            throw PlacementEngineError.shapeMismatch("Failed to create llama context.")
        }

        var mtmdParams = mtmd_context_params_default()
        mtmdParams.use_gpu = true
        mtmdParams.n_threads = 4
        mtmdParams.image_min_tokens = Int32(max(1, spec.minPixels / 1024))
        mtmdParams.image_max_tokens = Int32(max(64, spec.maxPixels / 1024))
        mtmdParams.print_timings = false
        mtmdParams.warmup = false
        guard let mtmdContext = mtmd_init_from_file(mmprojURL.path, model, mtmdParams) else {
            llama_free(context)
            llama_model_free(model)
            throw PlacementEngineError.shapeMismatch("Failed to load GGUF vision projector (mmproj).")
        }
        guard mtmd_support_vision(mtmdContext) else {
            mtmd_free(mtmdContext)
            llama_free(context)
            llama_model_free(model)
            throw PlacementEngineError.unsupportedProcessor
        }

        let prefix = "Answer:\n"
        let prefixIDs = Self.tokenize(vocab, prefix)
        var letterIDs: [String: llama_token] = [:]
        for label in PlacementOverlayRenderer.allowedLetters {
            let ids = Self.tokenize(vocab, label)
            let combined = Self.tokenize(vocab, prefix + label)
            guard ids.count == 1, combined == prefixIDs + ids else {
                mtmd_free(mtmdContext)
                llama_free(context)
                llama_model_free(model)
                throw PlacementEngineError.invalidLabelTokenization(label)
            }
            letterIDs[label] = ids[0]
        }

        let marker = String(cString: mtmd_get_marker(mtmdContext))
        let entry = LoadedModel(
            spec: spec,
            model: model,
            vocab: vocab,
            context: context,
            mtmdContext: mtmdContext,
            letterIDs: letterIDs,
            marker: marker
        )

        // Warm up Metal kernels once during explicit load, never on popup open.
        if let warmupImage = Self.makeWarmupImage() {
            let warmupPrompt =
                "<|im_start|>system\n\(PlacementOverlayRenderer.systemPrompt)<|im_end|>\n"
                + "<|im_start|>user\n<|vision_start|><|image_pad|><|vision_end|>"
                + "Context: {\"task\":\"warmup\"}\n\nQuestion: warmup\nA. one\nB. two\nAnswer with one option letter only.<|im_end|>\n"
                + "<|im_start|>assistant\n<think>\n\n</think>\n\nAnswer:\n"
            _ = try? Self.performScore(
                model: entry,
                image: warmupImage,
                prompt: warmupPrompt,
                labels: ["A", "B"]
            )
        }

        loaded = entry
    }

    func unloadModel() async {
        loaded = nil
    }

    func score(bundle: PlacementPromptBundle, spec: PlacementModelSpec) async throws -> PlacementScoreOutput {
        try Task.checkCancellation()
        guard let model = loaded, model.spec.id == spec.id else {
            throw PlacementEngineError.modelNotLoaded
        }
        let result = try Self.performScore(
            model: model,
            image: bundle.image,
            prompt: bundle.prompt,
            labels: bundle.labels
        )
        try Task.checkCancellation()
        return result
    }

    private static func performScore(
        model: LoadedModel,
        image: CGImage,
        prompt: String,
        labels: [String]
    ) throws -> PlacementScoreOutput {
        let clock = ContinuousClock()
        let start = clock.now

        let tokenIDs = try labels.map { label -> llama_token in
            guard let id = model.letterIDs[label] else {
                throw PlacementEngineError.invalidLabelTokenization(label)
            }
            return id
        }

        // `mtmd_tokenize` automatically wraps the default marker with <|vision_start|>/<|vision_end|>.
        let placeholder = "<|vision_start|><|image_pad|><|vision_end|>"
        let parts = prompt.components(separatedBy: placeholder)
        guard parts.count == 2 else {
            throw PlacementEngineError.placeholderMismatch(parts.count - 1)
        }
        let mtmdPrompt = parts[0] + model.marker + parts[1]

        let width = image.width
        let height = image.height
        guard let rgb = rgb24Bytes(from: image) else {
            throw PlacementEngineError.shapeMismatch("Failed to convert image to RGB24.")
        }

        llama_memory_clear(llama_get_memory(model.context), true)

        guard let bitmap = rgb.withUnsafeBufferPointer({ buf in
            mtmd_bitmap_init(UInt32(width), UInt32(height), buf.baseAddress)
        }) else {
            throw PlacementEngineError.shapeMismatch("Failed to allocate mtmd bitmap.")
        }
        defer { mtmd_bitmap_free(bitmap) }

        guard let chunks = mtmd_input_chunks_init() else {
            throw PlacementEngineError.shapeMismatch("Failed to allocate mtmd input chunks.")
        }
        defer { mtmd_input_chunks_free(chunks) }

        let tokenizeResult: Int32 = mtmdPrompt.withCString { cstr in
            var input = mtmd_input_text(
                text: cstr,
                text_len: strlen(cstr),
                add_special: false,
                parse_special: true
            )
            var bitmapPointer: OpaquePointer? = bitmap
            return withUnsafePointer(to: &input) { inputPtr in
                withUnsafePointer(to: &bitmapPointer) { bitmapPtrPtr in
                    mtmd_tokenize(model.mtmdContext, chunks, inputPtr, bitmapPtrPtr, 1)
                }
            }
        }
        guard tokenizeResult == 0 else {
            throw PlacementEngineError.shapeMismatch("mtmd_tokenize failed with code \(tokenizeResult).")
        }

        let tokenCount = Int(mtmd_helper_get_n_tokens(chunks))
        var nPast: llama_pos = 0
        let evalResult = mtmd_helper_eval_chunks(
            model.mtmdContext,
            model.context,
            chunks,
            0,
            0,
            512,
            true,
            &nPast
        )
        guard evalResult == 0 else {
            throw PlacementEngineError.shapeMismatch("mtmd_helper_eval_chunks failed with code \(evalResult).")
        }

        guard let logitsPtr = llama_get_logits_ith(model.context, -1) else {
            throw PlacementEngineError.shapeMismatch("Missing output logits from llama context.")
        }

        let nVocab = model.nVocab
        var maxAll: Float = -.infinity
        var bestIndex = 0
        for i in 0..<nVocab {
            let value = logitsPtr[i]
            if value > maxAll {
                maxAll = value
                bestIndex = i
            }
        }

        var sumAll = 0.0
        for i in 0..<nVocab {
            sumAll += Foundation.exp(Double(logitsPtr[i] - maxAll))
        }
        let logSumAll = Double(maxAll) + Foundation.log(sumAll)

        var logitsByLabel: [String: Float] = [:]
        var maxLetterLogit: Float = -.infinity
        for (label, id) in zip(labels, tokenIDs) {
            let idx = Int(id)
            guard idx >= 0, idx < nVocab else {
                throw PlacementEngineError.shapeMismatch("token id \(idx) out of bounds \(nVocab)")
            }
            let value = logitsPtr[idx]
            logitsByLabel[label] = value
            if value > maxLetterLogit { maxLetterLogit = value }
        }

        let letterLogSum = Double(maxLetterLogit) + Foundation.log(labels.reduce(0.0) {
            $0 + Foundation.exp(Double((logitsByLabel[$1] ?? 0) - maxLetterLogit))
        })
        let answerMass = Float(Foundation.exp(letterLogSum - logSumAll))
        let topToken = tokenPiece(vocab: model.vocab, token: llama_token(bestIndex))

        let elapsed = start.duration(to: clock.now).components
        let latencyMs = Double(elapsed.seconds) * 1000.0 + Double(elapsed.attoseconds) / 1e15

        return PlacementScoreOutput(
            labels: labels,
            logitsByLabel: logitsByLabel,
            answerMass: answerMass,
            latencyMs: latencyMs,
            tokenCount: tokenCount,
            imageGrid: nil,
            topTokenText: topToken
        )
    }

    private static func tokenize(_ vocab: OpaquePointer, _ text: String) -> [llama_token] {
        let utf8Length = Int32(text.utf8.count)
        let capacity = max(16, text.utf8.count + 8)
        var buffer = [llama_token](repeating: 0, count: capacity)
        let count = llama_tokenize(vocab, text, utf8Length, &buffer, Int32(capacity), false, false)
        guard count >= 0 else { return [] }
        return Array(buffer.prefix(Int(count)))
    }

    private static func tokenPiece(vocab: OpaquePointer, token: llama_token) -> String {
        var buffer = [CChar](repeating: 0, count: 64)
        let len = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, true)
        guard len > 0 else { return "" }
        let bytes = buffer.prefix(Int(len)).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func rgb24Bytes(from image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let rgbaBytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * rgbaBytesPerRow)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let drawn = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: rgbaBytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        let pixelCount = width * height
        for i in 0..<pixelCount {
            rgb[i * 3] = rgba[i * 4]
            rgb[i * 3 + 1] = rgba[i * 4 + 1]
            rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return rgb
    }

    private static func makeWarmupImage() -> CGImage? {
        let width = 512, height = 512
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(red: 0.94, green: 0.94, blue: 0.94, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}

/// Routes scoring requests to the appropriate native backend while strictly enforcing
/// that at most one placement model is resident in unified memory at a time.
actor CompositePlacementEngine: PlacementScoring {
    private let mlxEngine: any PlacementScoring
    private let ggufEngine: any PlacementScoring
    private var activeBackend: PlacementBackend?
    private var activeModelID: String?
    private var loadGeneration: UInt64 = 0

    init(
        mlxEngine: any PlacementScoring = MLXPlacementEngine(),
        ggufEngine: any PlacementScoring = GGUFPlacementEngine()
    ) {
        self.mlxEngine = mlxEngine
        self.ggufEngine = ggufEngine
    }

    func isModelLoaded(_ spec: PlacementModelSpec) async -> Bool {
        // Check cached state without awaiting the child engine so a same-backend switch
        // never blocks warm checks behind an in-flight loadModel().
        activeBackend == spec.backend && activeModelID == spec.id
    }

    func loadModel(_ spec: PlacementModelSpec, from directory: URL) async throws {
        loadGeneration &+= 1
        let generation = loadGeneration
        activeModelID = nil
        if let current = activeBackend, current != spec.backend {
            await engine(for: current).unloadModel()
            guard loadGeneration == generation, !Task.isCancelled else { throw CancellationError() }
            activeBackend = nil
        }
        try await engine(for: spec.backend).loadModel(spec, from: directory)
        guard loadGeneration == generation, !Task.isCancelled else {
            if loadGeneration == generation {
                await engine(for: spec.backend).unloadModel()
                activeBackend = nil
                activeModelID = nil
            }
            throw CancellationError()
        }
        activeBackend = spec.backend
        activeModelID = spec.id
    }

    func unloadModel() async {
        loadGeneration &+= 1
        activeBackend = nil
        activeModelID = nil
        await mlxEngine.unloadModel()
        await ggufEngine.unloadModel()
    }

    func score(bundle: PlacementPromptBundle, spec: PlacementModelSpec) async throws -> PlacementScoreOutput {
        guard activeBackend == spec.backend, activeModelID == spec.id else {
            throw PlacementEngineError.modelNotLoaded
        }
        return try await engine(for: spec.backend).score(bundle: bundle, spec: spec)
    }

    private func engine(for backend: PlacementBackend) -> any PlacementScoring {
        switch backend {
        case .mlx: mlxEngine
        case .gguf: ggufEngine
        }
    }
}
