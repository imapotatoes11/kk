import Foundation
import XCTest
@testable import kk

/// Opt-in smoke tests against real search engines and sites. They hit the network, so they are
/// skipped unless `KK_LIVE_WEB=1` is set:
///
///     KK_LIVE_WEB=1 swift test --filter LiveWebSmokeTests
///
/// Output is printed for manual inspection of extraction quality.
final class LiveWebSmokeTests: XCTestCase {
    private var service: WebSearchService!

    override func setUp() async throws {
        guard ProcessInfo.processInfo.environment["KK_LIVE_WEB"] == "1" else {
            throw XCTSkip("Set KK_LIVE_WEB=1 to run live web smoke tests.")
        }
        service = WebSearchService()
    }

    func testLiveSearch() async throws {
        for query in ["swift structured concurrency task group", "python asyncio gather timeout", "population of canada 2025"] {
            let output = try await service.search(query: query, maxResults: 5)
            print("\n=== SEARCH \(query) via \(output.engine) ===")
            if let notice = output.notice { print("notice: \(notice)") }
            for result in output.results {
                print("- \(result.title)\n  \(result.url)\n  \(result.snippet.prefix(160))")
            }
            XCTAssertFalse(output.results.isEmpty)
        }
    }

    func testLiveBrowserFallbacks() async throws {
        let renderer = WebKitPageRenderer()
        let results = try await renderer.searchDuckDuckGo(query: "swift actor reentrancy", maxResults: 5, timeout: 10)
        print("\n=== WEBKIT DDG ===")
        for result in results { print("- \(result.title)\n  \(result.url)\n  \(result.snippet.prefix(120))") }
        XCTAssertFalse(results.isEmpty)

        let page = try await service.browse(urlString: "https://stackoverflow.com/questions/tagged/swift", maxChars: 1_200)
        print("\n=== CLOUDFLARE PAGE via \(page.via ?? "fetch") total \(page.totalLength) ===\n\(page.excerpt)")
        XCTAssertEqual(page.via, "headless browser")
    }

    func testLiveBrowse() async throws {
        let urls = ProcessInfo.processInfo.environment["KK_LIVE_URLS"].map { $0.split(separator: " ").map(String.init) } ?? [
            "https://en.wikipedia.org/wiki/Structured_concurrency",
            "https://docs.python.org/3/library/asyncio-task.html",
            "https://stackoverflow.com/questions/54427248/wrapping-asyncio-gather-in-a-timeout",
            "https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Promise/all",
            "https://developer.apple.com/documentation/swift/taskgroup",
            "https://github.com/apple/swift/blob/main/README.md",
            "https://arxiv.org/pdf/1706.03762"
        ]
        for url in urls {
            do {
                let page = try await service.browse(urlString: url, maxChars: 2_500)
                print("\n=== BROWSE \(url) ===\ntitle: \(page.title)\nvia: \(page.via ?? "fetch") total: \(page.totalLength) links: \(page.links.count)\n---\n\(page.excerpt)\n")
                XCTAssertGreaterThan(page.totalLength, 200, url)
            } catch {
                print("\n=== BROWSE \(url) FAILED: \(error.localizedDescription)")
                XCTFail("\(url): \(error.localizedDescription)")
            }
        }
    }
}
