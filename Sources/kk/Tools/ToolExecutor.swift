import Foundation

/// Defines schemas and executes built-in LLM tools (`web_search`, `web_browse`, `python`).
struct ToolExecutor: Sendable {
    let webService: WebSearchService
    let pythonSession: PythonSession

    init(webService: WebSearchService = WebSearchService(), pythonSession: PythonSession = PythonSession()) {
        self.webService = webService
        self.pythonSession = pythonSession
    }

    static func toolDefinitions(webSearch: Bool, pythonInterpreter: Bool) -> [APIToolDefinition] {
        var defs: [APIToolDefinition] = []
        if webSearch {
            defs.append(webSearchDefinition)
            defs.append(webBrowseDefinition)
        }
        if pythonInterpreter {
            defs.append(pythonDefinition)
        }
        return defs
    }

    static let webSearchDefinition = APIToolDefinition(
        function: APIToolFunction(
            name: "web_search",
            description: "Search the public web for up-to-date facts, documentation, news, or sources. Returns titles, URLs, and snippets. Use one focused query per call (prefer sequential, refined queries over many parallel ones), then use web_browse on the most relevant URLs to read them; snippets alone are often incomplete.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object([
                        "type": .string("string"),
                        "description": .string("Concise search query.")
                    ]),
                    "max_results": .object([
                        "type": .string("integer"),
                        "description": .string("Number of results to return (1-8, default 5).")
                    ])
                ]),
                "required": .array([.string("query")])
            ])
        )
    )

    static let webBrowseDefinition = APIToolDefinition(
        function: APIToolFunction(
            name: "web_browse",
            description: "Read a public URL (web page, PDF, JSON, or text file) as clean Markdown-style text (headings, lists, tables, code blocks) plus key outgoing links. JavaScript-heavy and bot-protected pages are rendered in a headless browser automatically; Stack Exchange questions include top answers. Long pages are paginated: continue with offset, or jump to a section with find.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "url": .object([
                        "type": .string("string"),
                        "description": .string("Full http:// or https:// URL to fetch.")
                    ]),
                    "max_chars": .object([
                        "type": .string("integer"),
                        "description": .string("Maximum characters to return (500-16000, default 8000).")
                    ]),
                    "offset": .object([
                        "type": .string("integer"),
                        "description": .string("Character offset into the extracted page text for reading further sections.")
                    ]),
                    "find": .object([
                        "type": .string("string"),
                        "description": .string("Optional keyword or phrase to jump to the matching section of a long page (searches from offset onward, so combine with offset to step through repeated matches).")
                    ])
                ]),
                "required": .array([.string("url")])
            ])
        )
    )

    static let pythonDefinition = APIToolDefinition(
        function: APIToolFunction(
            name: "python",
            description: "Execute Python 3 code in a fast, sandboxed in-memory interpreter for calculations, data analysis, statistics, string/regex parsing, and simulations. Variables persist across calls in the same conversation. Includes math, cmath, statistics, random, collections, itertools, functools, heapq, bisect, operator, time, datetime, json, re, string, fractions, decimal, csv, io, base64, hashlib, urllib.parse, copy, textwrap, dataclasses, and enum.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "code": .object([
                        "type": .string("string"),
                        "description": .string("Python 3 source code to run. Both print() output and the final expression value are returned.")
                    ]),
                    "reset": .object([
                        "type": .string("boolean"),
                        "description": .string("Set true to clear variables from earlier calls before running.")
                    ])
                ]),
                "required": .array([.string("code")])
            ])
        )
    )

    struct ExecutionOutcome: Sendable {
        let toolCallID: String
        let toolName: String
        let contentForModel: String
        let activity: ToolActivity
    }

    /// Creates the initial `.running` activity record for UI display before execution begins.
    static func initialActivity(for call: APIToolCall) -> ToolActivity {
        let args = parseArguments(call.function.arguments)
        switch call.function.name {
        case "web_search":
            let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return ToolActivity(id: call.id, kind: .webSearch, label: "Web search", inputSummary: query)
        case "web_browse":
            let url = (args["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return ToolActivity(id: call.id, kind: .webBrowse, label: "Browse source", inputSummary: url)
        case "python":
            let code = (args["code"] as? String) ?? ""
            return ToolActivity(id: call.id, kind: .python, label: "Python", inputSummary: code)
        default:
            return ToolActivity(id: call.id, kind: .unknown, label: call.function.name, inputSummary: call.function.arguments)
        }
    }

    func execute(_ call: APIToolCall, webSearchEnabled: Bool, pythonEnabled: Bool) async -> ExecutionOutcome {
        var activity = Self.initialActivity(for: call)
        let args = Self.parseArguments(call.function.arguments)

        switch call.function.name {
        case "web_search":
            guard webSearchEnabled else {
                let msg = "Web search is disabled in Settings."
                activity.status = .failed(msg)
                activity.outputSummary = msg
                return ExecutionOutcome(toolCallID: call.id, toolName: call.function.name, contentForModel: "Error: \(msg)", activity: activity)
            }
            let query = (args["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let maxResults = (args["max_results"] as? Int) ?? (args["max_results"] as? Double).map(Int.init) ?? 5
            do {
                let output = try await webService.search(query: query, maxResults: maxResults)
                activity.sources = output.results.map {
                    ToolActivity.Source(title: $0.title, url: $0.url, domain: $0.domain)
                }
                activity.status = .completed
                activity.outputSummary = output.results.map { "\($0.title) (\($0.domain))" }.joined(separator: "\n")
                let formatted = formatSearchOutput(output)
                return ExecutionOutcome(toolCallID: call.id, toolName: call.function.name, contentForModel: formatted, activity: activity)
            } catch is CancellationError {
                activity.status = .failed("Cancelled")
                return ExecutionOutcome(toolCallID: call.id, toolName: call.function.name, contentForModel: "Error: Cancelled", activity: activity)
            } catch {
                let msg = error.localizedDescription
                activity.status = .failed(msg)
                activity.outputSummary = msg
                return ExecutionOutcome(toolCallID: call.id, toolName: call.function.name, contentForModel: "Error: \(msg)", activity: activity)
            }

        case "web_browse":
            guard webSearchEnabled else {
                let msg = "Web browsing is disabled in Settings."
                activity.status = .failed(msg)
                activity.outputSummary = msg
                return ExecutionOutcome(toolCallID: call.id, toolName: call.function.name, contentForModel: "Error: \(msg)", activity: activity)
            }
            let url = (args["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let maxChars = (args["max_chars"] as? Int) ?? (args["max_chars"] as? Double).map(Int.init) ?? 8_000
            let offset = (args["offset"] as? Int) ?? (args["offset"] as? Double).map(Int.init) ?? 0
            let find = args["find"] as? String
            do {
                let page = try await webService.browse(urlString: url, maxChars: maxChars, offset: offset, find: find)
                let domain = URL(string: page.url)?.host?.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression) ?? page.url
                let title = page.title.isEmpty ? domain : page.title
                activity.sources = [ToolActivity.Source(title: title, url: page.url, domain: domain)]
                activity.status = .completed
                activity.outputSummary = String(page.excerpt.prefix(240))
                let formatted = formatBrowseOutput(page)
                return ExecutionOutcome(toolCallID: call.id, toolName: call.function.name, contentForModel: formatted, activity: activity)
            } catch is CancellationError {
                activity.status = .failed("Cancelled")
                return ExecutionOutcome(toolCallID: call.id, toolName: call.function.name, contentForModel: "Error: Cancelled", activity: activity)
            } catch {
                let msg = error.localizedDescription
                activity.status = .failed(msg)
                activity.outputSummary = msg
                return ExecutionOutcome(toolCallID: call.id, toolName: call.function.name, contentForModel: "Error: \(msg)", activity: activity)
            }

        case "python":
            guard pythonEnabled else {
                let msg = "Python interpreter is disabled in Settings."
                activity.status = .failed(msg)
                activity.outputSummary = msg
                return ExecutionOutcome(toolCallID: call.id, toolName: call.function.name, contentForModel: "Error: \(msg)", activity: activity)
            }
            let code = (args["code"] as? String) ?? ""
            let reset = (args["reset"] as? Bool) ?? false
            let result = await pythonSession.execute(code, reset: reset)
            let formatted = result.formattedOutput
            activity.outputSummary = formatted
            if let error = result.error {
                activity.status = .failed(error)
            } else {
                activity.status = .completed
            }
            return ExecutionOutcome(toolCallID: call.id, toolName: call.function.name, contentForModel: formatted, activity: activity)

        default:
            let msg = "Unknown tool '\(call.function.name)'."
            activity.status = .failed(msg)
            activity.outputSummary = msg
            return ExecutionOutcome(toolCallID: call.id, toolName: call.function.name, contentForModel: "Error: \(msg)", activity: activity)
        }
    }

    private func formatSearchOutput(_ output: WebSearchOutput) -> String {
        var lines = ["Search results for \"\(output.query)\" (via \(output.engine)):"]
        if let notice = output.notice {
            lines.append("Note: \(notice)")
        }
        if output.results.isEmpty {
            lines.append("No results found. Try rephrasing the query or using fewer, more specific keywords.")
            return lines.joined(separator: "\n\n")
        }
        var blocks: [String] = []
        for (idx, item) in output.results.enumerated() {
            var block = "[\(idx + 1)] \(item.title)\nURL: \(item.url)"
            if !item.snippet.isEmpty {
                block += "\nSnippet: \(item.snippet)"
            }
            blocks.append(block)
        }
        lines.append(Self.wrapUntrusted(blocks.joined(separator: "\n\n")))
        return lines.joined(separator: "\n\n")
    }

    private func formatBrowseOutput(_ page: WebBrowseOutput) -> String {
        // Tool-generated facts stay outside the untrusted block; everything the page controls
        // (title, description, body, link labels) goes inside it.
        var header = ["URL: \(page.url)"]
        if let via = page.via { header.append("Retrieved via: \(via)") }
        if page.findMatched == false { header.append("Note: the find phrase was not found on this page; showing text from the requested offset instead.") }
        let endOffset = page.offset + page.returnedLength
        if endOffset < page.totalLength {
            header.append("Showing characters \(page.offset)–\(endOffset) of \(page.totalLength). Call web_browse with offset=\(endOffset) to continue reading.")
        } else {
            header.append("Showing characters \(page.offset)–\(endOffset) of \(page.totalLength).")
        }

        var pageParts: [String] = []
        if !page.title.isEmpty { pageParts.append("Title: \(String(page.title.prefix(300)))") }
        if !page.description.isEmpty { pageParts.append("Description: \(String(page.description.prefix(500)))") }
        pageParts.append(page.excerpt)
        if !page.links.isEmpty {
            let linkList = page.links.prefix(12).map { "- \(String($0.text.prefix(120))): \($0.url)" }.joined(separator: "\n")
            pageParts.append("Links on page:\n\(linkList)")
        }
        return header.joined(separator: "\n") + "\n\n" + Self.wrapUntrusted(pageParts.joined(separator: "\n\n"))
    }

    static let untrustedOpenTag = "<untrusted_web_content>"
    static let untrustedCloseTag = "</untrusted_web_content>"

    /// Wraps fetched text in the untrusted-content markers, defusing any copies of the
    /// markers inside it so a page can't close the block early and pose as tool output.
    static func wrapUntrusted(_ text: String) -> String {
        let defused = text.replacingOccurrences(
            of: #"<\s*/?\s*untrusted_web_content\s*>"#,
            with: "[removed marker]",
            options: [.regularExpression, .caseInsensitive]
        )
        return "\(untrustedOpenTag)\n\(defused)\n\(untrustedCloseTag)"
    }

    static func parseArguments(_ raw: String) -> [String: Any] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        if let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        // Fallback: extract the first JSON object if wrapped in markdown fences.
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start < end {
            let slice = String(trimmed[start...end])
            if let data = slice.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
        }
        return [:]
    }
}
