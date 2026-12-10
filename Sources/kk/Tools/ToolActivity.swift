import Foundation

/// Tracks a single tool invocation made by the LLM while answering a message.
struct ToolActivity: Identifiable, Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case webSearch = "web_search"
        case webBrowse = "web_browse"
        case python = "python"
        case unknown
    }

    enum Status: Equatable, Sendable {
        case running
        case completed
        case failed(String)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }
    }

    struct Source: Identifiable, Equatable, Sendable {
        var id: String { url }
        let title: String
        let url: String
        let domain: String
    }

    /// Unique per activity (not the tool-call ID: some local servers reuse IDs like `call_0`
    /// across rounds, which would collide in SwiftUI lists and status updates).
    var id: String
    let kind: Kind
    let label: String
    let inputSummary: String
    var outputSummary: String = ""
    var sources: [Source] = []
    var status: Status = .running

    var activeLabel: String {
        switch kind {
        case .webSearch:
            inputSummary.isEmpty ? "Searching the web…" : "Searching “\(inputSummary)”…"
        case .webBrowse:
            inputSummary.isEmpty ? "Reading page…" : "Reading \(displayHost(for: inputSummary))…"
        case .python:
            "Running Python…"
        case .unknown:
            "Running \(label)…"
        }
    }

    var activeSymbol: String {
        switch kind {
        case .webSearch: "magnifyingglass"
        case .webBrowse: "globe"
        case .python: "terminal"
        case .unknown: "wrench.and.screwdriver"
        }
    }

    var completedLabel: String {
        switch kind {
        case .webSearch:
            let count = sources.count
            if inputSummary.isEmpty {
                return count == 0 ? "Searched the web" : "Searched the web (\(count) \(count == 1 ? "result" : "results"))"
            }
            return count == 0 ? "Searched “\(inputSummary)”" : "Searched “\(inputSummary)” (\(count) \(count == 1 ? "result" : "results"))"
        case .webBrowse:
            return inputSummary.isEmpty ? "Read page" : "Read \(displayHost(for: inputSummary))"
        case .python:
            return "Ran Python"
        case .unknown:
            return "Ran \(label)"
        }
    }

    private func displayHost(for rawURL: String) -> String {
        URL(string: rawURL)?.host?.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression) ?? rawURL
    }
}
