import CoreGraphics
import CoreImage
import Foundation
import MLX
import MLXLMCommon
import MLXVLM
import Tokenizers

private struct PlacementHFTokenizerBridge: MLXLMCommon.Tokenizer {
    let upstream: any Tokenizers.Tokenizer

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    func convertTokenToId(_ token: String) -> Int? {
        upstream.convertTokenToId(token)
    }

    func convertIdToToken(_ id: Int) -> String? {
        upstream.convertIdToToken(id)
    }

    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(
        messages: [[String: any Sendable]],
        tools: [[String: any Sendable]]?,
        additionalContext: [String: any Sendable]?
    ) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(
                messages: messages, tools: tools, additionalContext: additionalContext)
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}

private struct PlacementHFTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        let upstream = try await Tokenizers.AutoTokenizer.from(modelFolder: directory)
        return PlacementHFTokenizerBridge(upstream: upstream)
    }
}

enum PlacementEngineError: LocalizedError {
    case unsupportedProcessor
    case modelNotLoaded
    case invalidLabelTokenization(String)
    case placeholderMismatch(Int)
    case shapeMismatch(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedProcessor: "This model does not use the expected Qwen3-VL processor."
        case .modelNotLoaded: "The selected placement model is not loaded."
        case .invalidLabelTokenization(let label): "Option label '\(label)' did not resolve to a single expected token."
        case .placeholderMismatch(let count): "Expected exactly 1 image placeholder in prompt, found \(count)."
        case .shapeMismatch(let detail): "Unexpected model output shape: \(detail)."
        }
    }
}

/// Single-model native Apple Silicon runtime powered by MLX Swift (`MLXVLM`).
/// Keeps at most one model loaded in unified memory at a time and runs all scoring off the main actor.
actor MLXPlacementEngine: PlacementScoring {
    private struct LoadedModel {
        let spec: PlacementModelSpec
        let context: ModelContext
        let processor: Qwen3VLProcessor
        let letterIDs: [String: Int]
        let visionStartID: Int
        let imagePadID: Int
        let visionEndID: Int
    }

    private var loaded: LoadedModel?
    private var loadingSpecID: String?
    private var loadGeneration: UInt64 = 0
    private var activeLoadTask: Task<Void, Never>?

    func isModelLoaded(_ spec: PlacementModelSpec) async -> Bool {
        loaded?.spec.id == spec.id
    }

    func loadedModelID() -> String? {
        loaded?.spec.id
    }

    func loadModel(_ spec: PlacementModelSpec, from directory: URL) async throws {
        if loaded?.spec.id == spec.id { return }
        if loadingSpecID == spec.id { return }

        loadGeneration &+= 1
        let generation = loadGeneration
        loadingSpecID = spec.id
        let previousLoad = activeLoadTask

        // Strictly enforce one model resident at a time and serialize loads across suspensions.
        loaded = nil
        Memory.clearCache()

        let (doneStream, doneContinuation) = AsyncStream.makeStream(of: Void.self)
        activeLoadTask = Task {
            for await _ in doneStream { break }
        }
        defer {
            doneContinuation.finish()
            if loadGeneration == generation {
                loadingSpecID = nil
                activeLoadTask = nil
            }
        }

        if let previousLoad {
            await previousLoad.value
        }
        guard loadGeneration == generation, !Task.isCancelled else {
            throw CancellationError()
        }

        if spec.synthesizePreprocessorConfig {
            try PlacementStorage.ensurePreprocessorConfig(in: directory)
        }

        let context = try await VLMModelFactory.shared.load(from: directory, using: PlacementHFTokenizerLoader())
        guard loadGeneration == generation, !Task.isCancelled else {
            Memory.clearCache()
            throw CancellationError()
        }
        guard let processor = context.processor as? Qwen3VLProcessor else {
            throw PlacementEngineError.unsupportedProcessor
        }

        let tokenizer = context.tokenizer
        let prefix = "Answer:\n"
        let prefixIDs = tokenizer.encode(text: prefix, addSpecialTokens: false)
        var letterIDs: [String: Int] = [:]
        for label in PlacementOverlayRenderer.allowedLetters {
            let ids = tokenizer.encode(text: label, addSpecialTokens: false)
            let combined = tokenizer.encode(text: prefix + label, addSpecialTokens: false)
            guard ids.count == 1, combined == prefixIDs + ids else {
                throw PlacementEngineError.invalidLabelTokenization(label)
            }
            letterIDs[label] = ids[0]
        }

        let visionStartID = tokenizer.convertTokenToId("<|vision_start|>") ?? 248_053
        let imagePadID = tokenizer.convertTokenToId("<|image_pad|>") ?? 248_056
        let visionEndID = tokenizer.convertTokenToId("<|vision_end|>") ?? 248_054

        let entry = LoadedModel(
            spec: spec,
            context: context,
            processor: processor,
            letterIDs: letterIDs,
            visionStartID: visionStartID,
            imagePadID: imagePadID,
            visionEndID: visionEndID
        )

        // Warm up Metal kernels once during explicit load, never on popup open.
        if loadGeneration == generation, !Task.isCancelled, let warmupImage = Self.makeWarmupImage() {
            let warmupPrompt =
                "<|im_start|>system\n\(PlacementOverlayRenderer.systemPrompt)<|im_end|>\n"
                + "<|im_start|>user\n<|vision_start|><|image_pad|><|vision_end|>"
                + "Context: {\"task\":\"warmup\"}\n\nQuestion: warmup\nA. one\nB. two\nAnswer with one option letter only.<|im_end|>\n"
                + "<|im_start|>assistant\n<think>\n\n</think>\n\nAnswer:\n"
            _ = try? performScore(
                model: entry,
                image: warmupImage,
                prompt: warmupPrompt,
                labels: ["A", "B"],
                minPixels: spec.minPixels,
                maxPixels: spec.maxPixels
            )
        }

        guard loadGeneration == generation, !Task.isCancelled else {
            Memory.clearCache()
            throw CancellationError()
        }
        loaded = entry
    }

    func unloadModel() async {
        loadGeneration &+= 1
        loadingSpecID = nil
        loaded = nil
        Memory.clearCache()
    }

    func score(bundle: PlacementPromptBundle, spec: PlacementModelSpec) async throws -> PlacementScoreOutput {
        try Task.checkCancellation()
        guard let model = loaded, model.spec.id == spec.id else {
            throw PlacementEngineError.modelNotLoaded
        }
        let result = try score(bundle: bundle, minPixels: spec.minPixels, maxPixels: spec.maxPixels)
        try Task.checkCancellation()
        return result
    }

    /// Scores a prompt bundle using the currently loaded model with explicit pixel bounds.
    /// Used by both live placement and offline fixture evaluation.
    func score(bundle: PlacementPromptBundle, minPixels: Int, maxPixels: Int) throws -> PlacementScoreOutput {
        guard let model = loaded else {
            throw PlacementEngineError.modelNotLoaded
        }
        return try performScore(
            model: model,
            image: bundle.image,
            prompt: bundle.prompt,
            labels: bundle.labels,
            minPixels: minPixels,
            maxPixels: maxPixels
        )
    }

    private func performScore(
        model: LoadedModel,
        image: CGImage,
        prompt: String,
        labels: [String],
        minPixels: Int,
        maxPixels: Int
    ) throws -> PlacementScoreOutput {
        let clock = ContinuousClock()
        let start = clock.now

        let tokenIDs = try labels.map { label -> Int in
            guard let id = model.letterIDs[label] else {
                throw PlacementEngineError.invalidLabelTokenization(label)
            }
            return id
        }

        let baseTokens = model.context.tokenizer.encode(text: prompt, addSpecialTokens: false)
        let processing = UserInput.Processing(minPixels: minPixels, maxPixels: maxPixels)
        let (pixels, grid) = try model.processor.preprocess(images: [CIImage(cgImage: image)], processing: processing)
        let padCount = (grid.t * grid.h * grid.w) / 4
        let expandedTokens = try Self.replaceImagePlaceholder(
            in: baseTokens,
            visionStartID: model.visionStartID,
            imagePadID: model.imagePadID,
            visionEndID: model.visionEndID,
            count: padCount
        )

        let promptArray = MLXArray(expandedTokens).expandedDimensions(axis: 0)
        let mask = ones(like: promptArray).asType(.int8)
        let lmInput = LMInput(
            text: .init(tokens: promptArray, mask: mask),
            image: .init(pixels: pixels, frames: [grid])
        )
        let cache = try model.context.model.newCache(parameters: nil)
        let prepared = try model.context.model.prepare(
            lmInput,
            cache: cache,
            state: nil,
            prefill: .init(stepSize: max(512, expandedTokens.count + 16))
        )

        let rawLogits: MLXArray
        switch prepared {
        case .logits(let out):
            rawLogits = out.logits
        case .tokens(let remaining):
            rawLogits = model.context.model(remaining, cache: cache, state: nil).logits
        }

        let last: MLXArray
        if rawLogits.ndim == 3 {
            last = rawLogits[0, -1, 0...]
        } else if rawLogits.ndim == 2 {
            last = rawLogits[0, 0...]
        } else {
            throw PlacementEngineError.shapeMismatch("\(rawLogits.shape)")
        }

        let lastF32 = last.asType(.float32)
        eval(lastF32)
        let vocab = lastF32.asArray(Float.self)

        var logitsByLabel: [String: Float] = [:]
        var maxLetterLogit: Float = -.infinity
        for (label, id) in zip(labels, tokenIDs) {
            guard id >= 0, id < vocab.count else {
                throw PlacementEngineError.shapeMismatch("token id \(id) out of bounds \(vocab.count)")
            }
            let value = vocab[id]
            logitsByLabel[label] = value
            if value > maxLetterLogit { maxLetterLogit = value }
        }

        let maxVocab = Double(vocab.max() ?? 0)
        let logSumVocab = maxVocab + Foundation.log(vocab.reduce(0.0) { $0 + Foundation.exp(Double($1) - maxVocab) })
        let letterLogSum = Double(maxLetterLogit) + Foundation.log(labels.reduce(0.0) {
            $0 + Foundation.exp(Double(logitsByLabel[$1] ?? 0) - Double(maxLetterLogit))
        })
        let answerMass = Float(Foundation.exp(letterLogSum - logSumVocab))

        var bestIndex = 0
        var bestLogit: Float = -.infinity
        for (index, value) in vocab.enumerated() where value > bestLogit {
            bestLogit = value
            bestIndex = index
        }
        let topToken = model.context.tokenizer.decode(tokenIds: [bestIndex], skipSpecialTokens: false)

        let elapsed = start.duration(to: clock.now).components
        let latencyMs = Double(elapsed.seconds) * 1000.0 + Double(elapsed.attoseconds) / 1e15

        return PlacementScoreOutput(
            labels: labels,
            logitsByLabel: logitsByLabel,
            answerMass: answerMass,
            latencyMs: latencyMs,
            tokenCount: expandedTokens.count,
            imageGrid: (grid.t, grid.h, grid.w),
            topTokenText: topToken
        )
    }

    private static func replaceImagePlaceholder(
        in tokens: [Int],
        visionStartID: Int,
        imagePadID: Int,
        visionEndID: Int,
        count: Int
    ) throws -> [Int] {
        var result: [Int] = []
        result.reserveCapacity(tokens.count + count)
        var replaced = 0
        var index = 0
        while index < tokens.count {
            if index + 2 < tokens.count,
               tokens[index] == visionStartID,
               tokens[index + 1] == imagePadID,
               tokens[index + 2] == visionEndID {
                result.append(visionStartID)
                result.append(contentsOf: repeatElement(imagePadID, count: count))
                result.append(visionEndID)
                replaced += 1
                index += 3
            } else {
                result.append(tokens[index])
                index += 1
            }
        }
        guard replaced == 1 else {
            throw PlacementEngineError.placeholderMismatch(replaced)
        }
        return result
    }

    private static func makeWarmupImage() -> CGImage? {
        let width = 1280, height = 800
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
