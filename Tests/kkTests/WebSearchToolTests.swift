import Foundation
import XCTest
@testable import kk

private final class WebMockProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], String))?
    nonisolated(unsafe) static var recordedRequests: [URLRequest] = []
    private static let lock = NSLock()

    static func reset() {
        lock.lock()
        recordedRequests = []
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recordedRequests.append(request)
        let fn = Self.handler
        Self.lock.unlock()

        let (status, headers, body) = fn?(request) ?? (404, [:], "")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class WebSearchToolTests: XCTestCase {
    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebMockProtocol.self]
        return URLSession(configuration: config)
    }

    override func tearDown() {
        WebMockProtocol.reset()
        super.tearDown()
    }

    func testDuckDuckGoHTMLParsingUnwrapsRedirectSkipsAdsAndDecodesEntities() {
        let html = """
        <div class="result result--ad">
            <a class="result__a" href="https://duckduckgo.com/y.js?ad=1">Sponsored Ad</a>
            <a class="result__snippet">Buy stuff</a>
        </div>
        <div class="result results_links">
            <a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fswift.org%2Fdocumentation%2F&amp;rut=abc">Swift &amp; Concurrency &#8212; Docs</a>
            <a class="result__snippet">Learn structured concurrency &amp; actors in Swift 6.</a>
        </div>
        <div class="result results_links">
            <a class="result__a" href="https://developer.apple.com/xcode">Xcode Releases</a>
            <div class="result__snippet">Release notes &quot;latest&quot; SDKs.</div>
        </div>
        """
        let results = WebHTMLParser.parseDuckDuckGoHTML(html, maxResults: 5)
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].url, "https://swift.org/documentation/")
        XCTAssertEqual(results[0].title, "Swift & Concurrency — Docs")
        XCTAssertEqual(results[0].snippet, "Learn structured concurrency & actors in Swift 6.")
        XCTAssertEqual(results[0].domain, "swift.org")
        XCTAssertEqual(results[1].url, "https://developer.apple.com/xcode")
        XCTAssertEqual(results[1].snippet, "Release notes \"latest\" SDKs.")
    }

    func testDuckDuckGoLiteAndBingRSSParsers() {
        let liteHTML = """
        <table>
          <tr><td><a class='result-link' href='//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.org%2Fa'>Example A</a></td></tr>
          <tr><td class='result-snippet'>Snippet for A &amp; more.</td></tr>
        </table>
        """
        let lite = WebHTMLParser.parseDuckDuckGoLite(liteHTML, maxResults: 3)
        XCTAssertEqual(lite.count, 1)
        XCTAssertEqual(lite[0].url, "https://example.org/a")
        XCTAssertEqual(lite[0].snippet, "Snippet for A & more.")

        let rss = """
        <rss><channel>
          <item>
            <title><![CDATA[Python 3.13 Release]]></title>
            <link>https://docs.python.org/3.13/</link>
            <description>What&#x27;s new in Python 3.13.</description>
          </item>
        </channel></rss>
        """
        let bing = WebHTMLParser.parseBingRSS(rss, maxResults: 3)
        XCTAssertEqual(bing.count, 1)
        XCTAssertEqual(bing[0].title, "Python 3.13 Release")
        XCTAssertEqual(bing[0].url, "https://docs.python.org/3.13/")
        XCTAssertEqual(bing[0].snippet, "What's new in Python 3.13.")
    }

    func testSearchFallbackChainUserAgentAndCaching() async throws {
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let service = WebSearchService(session: session)

        WebMockProtocol.handler = { req in
            let host = req.url?.host ?? ""
            if host.contains("html.duckduckgo.com") {
                return (202, ["Content-Type": "text/html"], "<html>anomaly-modal</html>")
            }
            if host.contains("lite.duckduckgo.com") {
                return (503, ["Content-Type": "text/html"], "")
            }
            if host.contains("bing.com") {
                let xml = """
                <rss><channel><item>
                  <title>Swift 6 Overview</title>
                  <link>https://swift.org/swift6</link>
                  <description>Data race safety by default.</description>
                </item></channel></rss>
                """
                return (200, ["Content-Type": "application/rss+xml"], xml)
            }
            return (404, [:], "")
        }

        let first = try await service.search(query: "swift 6 overview", maxResults: 4)
        XCTAssertEqual(first.engine, "Bing")
        XCTAssertFalse(first.fromCache)
        XCTAssertEqual(first.results.count, 1)
        XCTAssertEqual(first.results[0].url, "https://swift.org/swift6")

        // Verify realistic browser User-Agent header was sent with no API key headers.
        XCTAssertEqual(WebMockProtocol.recordedRequests.count, 3)
        for req in WebMockProtocol.recordedRequests {
            XCTAssertEqual(req.value(forHTTPHeaderField: "User-Agent"), WebSearchService.browserUserAgent)
            XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
        }

        // Second identical search hits in-memory cache without network requests.
        let cached = try await service.search(query: "Swift 6 Overview", maxResults: 4)
        XCTAssertTrue(cached.fromCache)
        XCTAssertEqual(WebMockProtocol.recordedRequests.count, 3)
    }

    func testBrowseExtractsReadableContentLinksPaginationFindAndCaches() async throws {
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let service = WebSearchService(session: session)

        let filler = String(repeating: "Alpha paragraph content for testing pagination. ", count: 30)
        let html = """
        <html>
          <head>
            <title>Benchmark Report</title>
            <meta name="description" content="Quarterly latency results.">
            <style>.hidden { display: none; }</style>
            <script>console.log('ignored script');</script>
          </head>
          <body>
            <nav><a href="/home">Nav</a></nav>
            <main>
              <h1>Latency Analysis</h1>
              <p>\(filler)</p>
              <h2>Target Section</h2>
              <p>The p99 latency dropped to 14.2ms after caching.</p>
              <p>Read the <a href="/details/cache">cache architecture guide</a> or visit <a href="https://example.org/specs">full specs</a>.</p>
            </main>
            <footer>Copyright 2026</footer>
          </body>
        </html>
        """

        WebMockProtocol.handler = { _ in
            (200, ["Content-Type": "text/html; charset=utf-8"], html)
        }

        let page1 = try await service.browse(urlString: "https://bench.example.com/report", maxChars: 600, offset: 0)
        XCTAssertEqual(page1.title, "Benchmark Report")
        XCTAssertEqual(page1.description, "Quarterly latency results.")
        XCTAssertTrue(page1.excerpt.contains("# Latency Analysis"))
        XCTAssertFalse(page1.excerpt.contains("ignored script"))
        XCTAssertLessThan(page1.returnedLength, page1.totalLength)
        XCTAssertEqual(page1.links.map(\.url), [
            "https://bench.example.com/details/cache",
            "https://example.org/specs"
        ])

        // Multi-turn find jumps straight to matching section using cache (still only 1 network request!).
        let found = try await service.browse(urlString: "https://bench.example.com/report", maxChars: 600, find: "14.2ms")
        XCTAssertTrue(found.fromCache)
        XCTAssertTrue(found.excerpt.contains("14.2ms"))
        XCTAssertEqual(WebMockProtocol.recordedRequests.count, 1)
    }

    func testBrowseBlocksPrivateAndNonHTTPURLs() async {
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let service = WebSearchService(session: session)

        let blocked = [
            "file:///etc/passwd",
            "http://localhost:8080/secret",
            "http://127.0.0.1/admin",
            "http://169.254.169.254/latest/meta-data/",
            "http://192.168.1.1/",
            "http://10.0.0.1/",
            "http://172.16.0.5/",
            "http://myprinter.local/"
        ]
        for raw in blocked {
            do {
                _ = try await service.browse(urlString: raw)
                XCTFail("Expected \(raw) to be blocked")
            } catch let error as WebToolError {
                guard case .blockedURL = error else {
                    return XCTFail("Expected blockedURL for \(raw), got \(error)")
                }
            } catch {
                XCTFail("Unexpected error for \(raw): \(error)")
            }
        }
        XCTAssertTrue(WebMockProtocol.recordedRequests.isEmpty)
    }
}
