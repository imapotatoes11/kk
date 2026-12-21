import CoreGraphics
import Foundation

struct PlacementScoreOutput: Equatable, Sendable {
    let labels: [String]
    let logitsByLabel: [String: Float]
    let answerMass: Float
    let latencyMs: Double
    let tokenCount: Int
    let imageGrid: (t: Int, h: Int, w: Int)?
    let topTokenText: String?
    /// Optional explicit override for testing malformed or unexpected label outputs.
    let rawWinnerLabel: String?

    init(
        labels: [String],
        logitsByLabel: [String: Float],
        answerMass: Float,
        latencyMs: Double,
        tokenCount: Int,
        imageGrid: (t: Int, h: Int, w: Int)? = nil,
        topTokenText: String? = nil,
        rawWinnerLabel: String? = nil
    ) {
        self.labels = labels
        self.logitsByLabel = logitsByLabel
        self.answerMass = answerMass
        self.latencyMs = latencyMs
        self.tokenCount = tokenCount
        self.imageGrid = imageGrid
        self.topTokenText = topTokenText
        self.rawWinnerLabel = rawWinnerLabel
    }

    static func == (lhs: PlacementScoreOutput, rhs: PlacementScoreOutput) -> Bool {
        lhs.labels == rhs.labels &&
        lhs.logitsByLabel == rhs.logitsByLabel &&
        lhs.answerMass == rhs.answerMass &&
        lhs.latencyMs == rhs.latencyMs &&
        lhs.tokenCount == rhs.tokenCount &&
        lhs.imageGrid?.t == rhs.imageGrid?.t &&
        lhs.imageGrid?.h == rhs.imageGrid?.h &&
        lhs.imageGrid?.w == rhs.imageGrid?.w &&
        lhs.topTokenText == rhs.topTokenText &&
        lhs.rawWinnerLabel == rhs.rawWinnerLabel
    }
}

struct PlacementDecisionResult: Equatable, Sendable {
    let selectedCandidateID: String
    let selectedRect: CGRect
    let originalRect: CGRect
    let winnerLabel: String
    let originalLabel: String
    let usedFallback: Bool
    let fallbackReason: String?
    /// Raw logit difference: bestAlternative - original. Not treated as calibrated confidence.
    let logitMarginOverOriginal: Float?
    let answerMass: Float
    let latencyMs: Double
    let relativeProbabilities: [String: Float]
}

protocol PlacementScoring: Sendable {
    func isModelLoaded(_ spec: PlacementModelSpec) async -> Bool
    func loadModel(_ spec: PlacementModelSpec, from directory: URL) async throws
    func unloadModel() async
    func score(bundle: PlacementPromptBundle, spec: PlacementModelSpec) async throws -> PlacementScoreOutput
}

enum PlacementDecisionResolver {
    /// Default conservative raw-logit margin required to leave the original placement.
    /// Raw normalized probabilities are NOT treated as calibrated confidence.
    static let defaultCloseCallMargin: Float = 0.5
    /// Minimum total probability mass on declared option letters (A..F) required to trust a move.
    /// Kept conservative so both specialized decision models (~0.999+) and 4-bit control models (~0.30) work,
    /// while completely confused or non-answer outputs fall back to Original.
    static let defaultMinimumAnswerMass: Float = 0.15

    static func resolve(
        bundle: PlacementPromptBundle,
        output: PlacementScoreOutput,
        closeCallMargin: Float = defaultCloseCallMargin,
        minimumAnswerMass: Float = defaultMinimumAnswerMass
    ) -> PlacementDecisionResult {
        let optionsByLabel = Dictionary(uniqueKeysWithValues: bundle.options.map { ($0.label, $0) })
        let originalOption = bundle.options.first { $0.candidate.isOriginal }
        let originalRect = originalOption?.candidate.rect ?? bundle.options[0].candidate.rect
        let originalID = originalOption?.candidate.id ?? bundle.options[0].candidate.id
        let originalLabel = originalOption?.label ?? bundle.labels[0]

        func fallback(_ reason: String, probs: [String: Float] = [:], margin: Float? = nil) -> PlacementDecisionResult {
            PlacementDecisionResult(
                selectedCandidateID: originalID,
                selectedRect: originalRect,
                originalRect: originalRect,
                winnerLabel: originalLabel,
                originalLabel: originalLabel,
                usedFallback: true,
                fallbackReason: reason,
                logitMarginOverOriginal: margin,
                answerMass: output.answerMass,
                latencyMs: output.latencyMs,
                relativeProbabilities: probs
            )
        }

        // Validate allowed labels and finite logits.
        guard !bundle.labels.isEmpty,
              Set(output.labels) == Set(bundle.labels),
              output.labels.count == bundle.labels.count else {
            return fallback("invalid_label_set")
        }
        var labelLogits: [(String, Float)] = []
        for label in bundle.labels {
            guard let logit = output.logitsByLabel[label], logit.isFinite, optionsByLabel[label] != nil else {
                return fallback("missing_or_nonfinite_logit")
            }
            labelLogits.append((label, logit))
        }
        if let rawWinner = output.rawWinnerLabel, optionsByLabel[rawWinner] == nil {
            return fallback("bad_winner_id")
        }

        // Relative softmax strictly over the declared labels (for diagnostics, not calibrated confidence).
        let maxLogit = labelLogits.map(\.1).max() ?? 0
        let expValues = labelLogits.map { ($0.0, Foundation.exp($0.1 - maxLogit)) }
        let expSum = expValues.reduce(Float(0)) { $0 + $1.1 }
        let probs = Dictionary(uniqueKeysWithValues: expValues.map { ($0.0, expSum > 0 ? $0.1 / expSum : 0) })

        let best = labelLogits.max { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            // Deterministic tie-break favoring the original option.
            return lhs.0 != originalLabel && rhs.0 == originalLabel
        }!

        if let rawWinner = output.rawWinnerLabel, rawWinner != best.0 {
            return fallback("winner_mismatch", probs: probs)
        }

        guard let originalLogit = output.logitsByLabel[originalLabel] else {
            return fallback("missing_original_logit", probs: probs)
        }

        let margin = best.1 - originalLogit
        if best.0 == originalLabel {
            return PlacementDecisionResult(
                selectedCandidateID: originalID,
                selectedRect: originalRect,
                originalRect: originalRect,
                winnerLabel: originalLabel,
                originalLabel: originalLabel,
                usedFallback: false,
                fallbackReason: nil,
                logitMarginOverOriginal: 0,
                answerMass: output.answerMass,
                latencyMs: output.latencyMs,
                relativeProbabilities: probs
            )
        }

        // Gate on answer mass and top token so uncertain or non-answer outputs fall back to Original.
        if !output.answerMass.isFinite || output.answerMass < minimumAnswerMass {
            return fallback("low_answer_mass", probs: probs, margin: margin)
        }
        if let rawTop = output.topTokenText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawTop.isEmpty,
           optionsByLabel[rawTop] == nil,
           output.answerMass < 0.5 {
            return fallback("non_answer_top_token", probs: probs, margin: margin)
        }

        // Default to original on close calls rather than churning window position.
        if margin < closeCallMargin {
            return fallback("close_call", probs: probs, margin: margin)
        }

        guard let chosenOption = optionsByLabel[best.0] else {
            return fallback("unknown_candidate_mapping", probs: probs)
        }

        return PlacementDecisionResult(
            selectedCandidateID: chosenOption.candidate.id,
            selectedRect: chosenOption.candidate.rect,
            originalRect: originalRect,
            winnerLabel: chosenOption.label,
            originalLabel: originalLabel,
            usedFallback: false,
            fallbackReason: nil,
            logitMarginOverOriginal: margin,
            answerMass: output.answerMass,
            latencyMs: output.latencyMs,
            relativeProbabilities: probs
        )
    }
}
