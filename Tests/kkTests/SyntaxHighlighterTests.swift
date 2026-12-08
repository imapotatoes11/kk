import AppKit
import SwiftUI
import XCTest
@testable import kk

final class SyntaxHighlighterTests: XCTestCase {
    /// The text of each colored token with its kind.
    private func tokens(_ code: String, _ language: SyntaxLanguage) -> [(String, SyntaxTokenKind)] {
        let scalars = Array(code.unicodeScalars)
        return SyntaxTokenizer.tokenize(code, language: language).map { token in
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[token.range])
            return (String(view), token.kind)
        }
    }

    private func kind(of text: String, in code: String, _ language: SyntaxLanguage, file: StaticString = #filePath, line: UInt = #line) -> SyntaxTokenKind? {
        tokens(code, language).first(where: { $0.0 == text })?.1
    }

    func testLanguageAliases() {
        XCTAssertEqual(SyntaxLanguage.resolve("py"), .python)
        XCTAssertEqual(SyntaxLanguage.resolve("Python3"), .python)
        XCTAssertEqual(SyntaxLanguage.resolve("c++"), .cpp)
        XCTAssertEqual(SyntaxLanguage.resolve("h"), .c)
        XCTAssertEqual(SyntaxLanguage.resolve("ts"), .typescript)
        XCTAssertEqual(SyntaxLanguage.resolve("jsx"), .jsx)
        XCTAssertEqual(SyntaxLanguage.resolve("tsx {title=App}"), .tsx)
        XCTAssertEqual(SyntaxLanguage.resolve("mermaid"), .mermaid)
        XCTAssertEqual(SyntaxLanguage.resolve("main.swift"), .swift)
        XCTAssertEqual(SyntaxLanguage.resolve("python:app.py"), .python)
        XCTAssertNil(SyntaxLanguage.resolve("text"))
        XCTAssertNil(SyntaxLanguage.resolve(nil))
        XCTAssertEqual(SyntaxLanguage.label(for: "js"), "JavaScript")
        XCTAssertEqual(SyntaxLanguage.label(for: "brainfuck"), "brainfuck")
        XCTAssertNil(SyntaxLanguage.label(for: ""))
    }

    func testPython() {
        let code = """
        @dataclass
        class Point:
            \"\"\"A point. It's "quoted".\"\"\"
            def norm(self, x=0x1F, y=1.5e-3):  # comment
                return f"{self.x!r} and {y}" + r'\\d+' if True else None
        """
        let t = tokens(code, .python)
        XCTAssertEqual(kind(of: "@dataclass", in: code, .python), .attribute)
        XCTAssertEqual(kind(of: "class", in: code, .python), .keyword)
        XCTAssertEqual(kind(of: "Point", in: code, .python), .type)
        XCTAssertTrue(t.contains { $0.1 == .string && $0.0.contains("It's \"quoted\"") }, "Triple-quoted docstrings span quotes")
        XCTAssertEqual(kind(of: "norm", in: code, .python), .function)
        XCTAssertEqual(kind(of: "0x1F", in: code, .python), .number)
        XCTAssertEqual(kind(of: "1.5e-3", in: code, .python), .number)
        XCTAssertEqual(kind(of: "# comment", in: code, .python), .comment)
        XCTAssertEqual(kind(of: "self", in: code, .python), .literal)
        XCTAssertTrue(t.contains { $0 == ("{", .interpolation) }, "f-string braces are interpolations")
        XCTAssertEqual(kind(of: "x", in: code, .python), .property, "Code inside f-string braces is highlighted")
        XCTAssertTrue(t.contains { $0.1 == .string && $0.0 == "r'\\d+'" })
        XCTAssertEqual(kind(of: "None", in: code, .python), .literal)
    }

    func testSwiftNestedCommentsInterpolationAndRawStrings() {
        let code = """
        /* outer /* inner */ still comment */
        @MainActor struct View: Equatable {
            let name = "Hi \\(user.name + "!")"
            let raw = #"no \\(interpolation) "here""#
            #if DEBUG
            func run<T>(_ value: T) async throws -> Int { 0..<5; return 42 }
        }
        """
        let t = tokens(code, .swift)
        XCTAssertEqual(t.first?.0, "/* outer /* inner */ still comment */", "Swift block comments nest")
        XCTAssertEqual(kind(of: "@MainActor", in: code, .swift), .attribute)
        XCTAssertEqual(kind(of: "View", in: code, .swift), .type)
        XCTAssertEqual(kind(of: "Equatable", in: code, .swift), .type)
        XCTAssertTrue(t.contains { $0 == ("\\(", .interpolation) })
        XCTAssertEqual(kind(of: "name", in: "x.name", .swift), .property)
        XCTAssertTrue(t.contains { $0 == ("\"!\"", .string) }, "Strings inside interpolations")
        XCTAssertTrue(t.contains { $0 == ("#\"no \\(interpolation) \"here\"\"#", .string) }, "Raw strings ignore escapes and quotes")
        XCTAssertEqual(kind(of: "#if", in: code, .swift), .attribute)
        XCTAssertEqual(kind(of: "run", in: code, .swift), .function)
        XCTAssertEqual(kind(of: "42", in: code, .swift), .number)
        XCTAssertTrue(t.contains { $0 == ("0", .number) } && t.contains { $0 == ("5", .number) }, "Ranges split into two numbers")
    }

    func testJavaAndC() {
        let java = "@Override public String toString() { return \"x\" + count; } // done"
        XCTAssertEqual(kind(of: "@Override", in: java, .java), .attribute)
        XCTAssertEqual(kind(of: "String", in: java, .java), .type)
        XCTAssertEqual(kind(of: "toString", in: java, .java), .function)
        XCTAssertEqual(kind(of: "// done", in: java, .java), .comment)

        let c = """
        #include <stdio.h>
        #define MAX 10
        int main(void) { char c = 'a'; printf("%d\\n", MAX); return 0; }
        """
        XCTAssertEqual(kind(of: "#include", in: c, .c), .attribute)
        XCTAssertEqual(kind(of: "<stdio.h>", in: c, .c), .string)
        XCTAssertEqual(kind(of: "int", in: c, .c), .type)
        XCTAssertEqual(kind(of: "'a'", in: c, .c), .string)
        XCTAssertEqual(kind(of: "printf", in: c, .c), .function)
        XCTAssertEqual(kind(of: "MAX", in: c, .c), .function, "Macro names are highlighted where defined")

        let cpp = "auto s = R\"json({\"a\": \"b\"})json\"; std::vector<int> v; nullptr;"
        XCTAssertTrue(tokens(cpp, .cpp).contains { $0 == ("R\"json({\"a\": \"b\"})json\"", .string) }, "C++ raw strings")
        XCTAssertEqual(kind(of: "nullptr", in: cpp, .cpp), .literal)
        XCTAssertEqual(kind(of: "vector", in: cpp, .cpp), .type)
    }

    func testJavaScriptTemplatesAndTypeScript() {
        let js = "const greet = (name) => `Hello ${name.toUpperCase()}!`; // hi"
        let t = tokens(js, .javascript)
        XCTAssertEqual(kind(of: "const", in: js, .javascript), .keyword)
        XCTAssertTrue(t.contains { $0 == ("`Hello ", .string) })
        XCTAssertTrue(t.contains { $0 == ("${", .interpolation) })
        XCTAssertEqual(kind(of: "toUpperCase", in: js, .javascript), .function)
        XCTAssertTrue(t.contains { $0 == ("!`", .string) })

        let ts = "interface User { id: number } function f<T extends User>(x: T): T { return x < 3 ? x : x }"
        XCTAssertEqual(kind(of: "interface", in: ts, .typescript), .keyword)
        XCTAssertEqual(kind(of: "User", in: ts, .typescript), .type)
        XCTAssertEqual(kind(of: "number", in: ts, .typescript), .type)
        XCTAssertNil(tokens(ts, .tsx).first { $0.1 == .tag }, "Generics and comparisons aren't JSX")
    }

    func testJSX() {
        let code = """
        function App({ items }) {
          return (
            <List className="list" onClick={() => setOpen(!open)}>
              {items.map(item => <Item key={item.id} {...item} />)}
              <>Text with a < sign</>
            </List>
          );
        }
        const less = a < b;
        """
        let t = tokens(code, .jsx)
        XCTAssertEqual(t.filter { $0.0 == "List" }.map(\.1), [.tag, .tag], "Opening and closing tags")
        XCTAssertEqual(kind(of: "className", in: code, .jsx), .attributeName)
        XCTAssertEqual(kind(of: "\"list\"", in: code, .jsx), .string)
        XCTAssertEqual(kind(of: "setOpen", in: code, .jsx), .function, "Expressions in props are code")
        XCTAssertEqual(kind(of: "Item", in: code, .jsx), .tag, "Nested elements inside expressions")
        XCTAssertEqual(kind(of: "map", in: code, .jsx), .function)
        XCTAssertNil(t.first { $0.0 == "b" && $0.1 == .tag }, "A comparison after the element isn't a tag")
    }

    func testMermaid() {
        let code = """
        %% A comment
        flowchart LR
          A["Start $$\\frac{1}{2}$$"] -->|yes| B(Process)
          B -.-> C{Decide}:::hot
          C ==> D[(Store)]
          classDef hot fill:#f96,stroke:#333
        """
        let t = tokens(code, .mermaid)
        XCTAssertEqual(kind(of: "%% A comment", in: code, .mermaid), .comment)
        XCTAssertEqual(kind(of: "flowchart", in: code, .mermaid), .keyword)
        XCTAssertEqual(kind(of: "LR", in: code, .mermaid), .keyword)
        XCTAssertTrue(t.contains { $0 == ("$$\\frac{1}{2}$$", .math) }, "Math inside labels")
        XCTAssertTrue(t.contains { $0.1 == .operatorSymbol && $0.0.hasPrefix("-->") }, "Adjacent same-color tokens merge with the label's pipe")
        XCTAssertTrue(t.contains { $0 == ("-.->", .operatorSymbol) })
        XCTAssertTrue(t.contains { $0 == ("==>", .operatorSymbol) })
        XCTAssertEqual(kind(of: "yes", in: code, .mermaid), .string, "Edge labels")
        XCTAssertEqual(kind(of: "Process", in: code, .mermaid), .string, "Node labels")
        XCTAssertEqual(kind(of: ":::hot", in: code, .mermaid), .attribute)
        XCTAssertEqual(kind(of: "classDef", in: code, .mermaid), .keyword)
        XCTAssertEqual(kind(of: "fill", in: code, .mermaid), .property)
        XCTAssertEqual(kind(of: "#f96", in: code, .mermaid), .number)

        let sequence = "sequenceDiagram\n  participant A as Alice\n  A->>B: Hello $$x^2$$\n  B-->>A: Hi\n  Note over A,B: done"
        let s = tokens(sequence, .mermaid)
        XCTAssertTrue(s.contains { $0 == ("->>", .operatorSymbol) })
        XCTAssertTrue(s.contains { $0 == ("-->>", .operatorSymbol) })
        XCTAssertTrue(s.contains { $0 == ("$$x^2$$", .math) })
        XCTAssertTrue(s.contains { $0 == (" Hi", .string) }, "Message text")
        XCTAssertEqual(kind(of: "participant", in: sequence, .mermaid), .keyword)
    }

    func testMarkupStylesAndData() {
        let html = "<!-- c --><div class=\"a\" hidden>&amp;<script>let x = 1;</script><style>.a { color: red; }</style></div>"
        XCTAssertEqual(kind(of: "<!-- c -->", in: html, .html), .comment)
        XCTAssertEqual(kind(of: "div", in: html, .html), .tag)
        XCTAssertEqual(kind(of: "class", in: html, .html), .attributeName)
        XCTAssertEqual(kind(of: "&amp;", in: html, .html), .literal)
        XCTAssertEqual(kind(of: "let", in: html, .html), .keyword, "Scripts are highlighted as JavaScript")
        XCTAssertEqual(kind(of: "color", in: html, .html), .property, "Styles are highlighted as CSS")

        let css = "@media (max-width: 600px) { .card:hover > a { margin: 0 auto !important; color: #fff; transform: rotate(4deg); } }"
        XCTAssertEqual(kind(of: "@media", in: css, .css), .keyword)
        XCTAssertEqual(kind(of: ".card", in: css, .css), .type)
        XCTAssertEqual(kind(of: ":hover", in: css, .css), .keyword)
        XCTAssertEqual(kind(of: "margin", in: css, .css), .property)
        XCTAssertEqual(kind(of: "#fff", in: css, .css), .number)
        XCTAssertEqual(kind(of: "rotate", in: css, .css), .function)
        XCTAssertEqual(kind(of: "4deg", in: css, .css), .number)

        let json = "{\"name\": \"kk\", \"n\": -1.5, \"ok\": true, \"none\": null}"
        XCTAssertEqual(kind(of: "\"name\"", in: json, .json), .property)
        XCTAssertEqual(kind(of: "\"kk\"", in: json, .json), .string)
        XCTAssertEqual(kind(of: "true", in: json, .json), .literal)

        let yaml = "# config\nname: kk\nport: 8080\nenabled: true\nitems:\n  - \"a\"\nscript: |\n  echo hi\n"
        XCTAssertEqual(kind(of: "# config", in: yaml, .yaml), .comment)
        XCTAssertEqual(kind(of: "name", in: yaml, .yaml), .property)
        XCTAssertEqual(kind(of: "8080", in: yaml, .yaml), .number)
        XCTAssertEqual(kind(of: "true", in: yaml, .yaml), .literal)
        XCTAssertEqual(kind(of: "echo hi", in: yaml, .yaml), .string, "Block scalars")
    }

    func testShellSQLRustGoAndOthers() {
        let sh = "export PATH=\"$HOME/bin:$PATH\" # set\nif [ -f ~/.zshrc ]; then echo \"${USER}\" | grep -i kk; fi"
        XCTAssertEqual(kind(of: "# set", in: sh, .bash), .comment)
        XCTAssertEqual(kind(of: "$HOME", in: sh, .bash), .variable)
        XCTAssertEqual(kind(of: "-f", in: sh, .bash), .attributeName)
        XCTAssertEqual(kind(of: "echo", in: sh, .bash), .function)
        XCTAssertEqual(kind(of: "grep", in: sh, .bash), .function)
        XCTAssertNil(tokens("echo a#b", .bash).first { $0.1 == .comment }, "# inside a word isn't a comment")

        let sql = "SELECT name, COUNT(*) FROM users WHERE age > 21 -- adults"
        XCTAssertEqual(kind(of: "SELECT", in: sql, .sql), .keyword)
        XCTAssertEqual(kind(of: "COUNT", in: sql, .sql), .function)
        XCTAssertEqual(kind(of: "-- adults", in: sql, .sql), .comment)

        let rust = "fn longest<'a>(x: &'a str) -> &'a str { let c = 'z'; let r = r#\"raw \"q\"\"#; x }"
        XCTAssertEqual(kind(of: "'a", in: rust, .rust), .attribute, "Lifetimes")
        XCTAssertEqual(kind(of: "'z'", in: rust, .rust), .string, "Characters")
        XCTAssertEqual(kind(of: "r#\"raw \"q\"\"#", in: rust, .rust), .string)
        XCTAssertEqual(kind(of: "longest", in: rust, .rust), .function)

        let go = "func main() { fmt.Println(`raw\nstring`) }"
        XCTAssertEqual(kind(of: "`raw\nstring`", in: go, .go), .string)

        let kotlin = "val s = \"Hi $name and ${user.id}\""
        XCTAssertEqual(kind(of: "$name", in: kotlin, .kotlin), .variable)

        let latex = "\\begin{aligned} x &= \\frac{1}{2} % note \\end{aligned}"
        XCTAssertEqual(kind(of: "\\frac", in: latex, .latex), .keyword)
        XCTAssertEqual(kind(of: "aligned", in: latex, .latex), .type)

        let diff = "--- a\n+++ b\n@@ -1 +1 @@\n-old\n+new\n same"
        XCTAssertEqual(kind(of: "-old", in: diff, .diff), .deleted)
        XCTAssertEqual(kind(of: "+new", in: diff, .diff), .inserted)
    }

    func testIncompleteStreamingCodeNeverOverruns() {
        // Unterminated constructs end at the line or the code; no ranges leave the text.
        let samples: [(String, SyntaxLanguage)] = [
            ("let s = \"unterminated\nnext", .swift), ("/* open comment", .c), ("x = '''doc", .python),
            ("const t = `a ${b", .javascript), ("<div className={", .jsx), ("A[\"label", .mermaid),
            ("<a href=\"x", .html), (".a { color: ", .css), ("key: \"v", .yaml), ("\\frac{", .latex),
            ("\"\\(", .swift), ("f\"{", .python), ("R\"(", .cpp), ("$(", .bash), ("#", .c), ("@", .python)
        ]
        for (code, language) in samples {
            let count = code.unicodeScalars.count
            for token in SyntaxTokenizer.tokenize(code, language: language) {
                XCTAssertTrue(token.range.lowerBound >= 0 && token.range.upperBound <= count, "\(language): \(code)")
            }
        }
        let tokens = tokens("let s = \"open\nlet x = 1", .swift)
        XCTAssertTrue(tokens.contains { $0 == ("let", .keyword) && true })
        XCTAssertEqual(tokens.filter { $0.0 == "let" }.count, 2, "An unterminated string stops at the line end")
    }

    func testAttributedTextPreservesCodeAndColorsTokens() {
        let code = "func greet() -> String { \"hi\" } // ✓ ünïcode 👋"
        for dark in [false, true] {
            let text = SyntaxHighlighter.attributed(code, language: .swift, theme: SyntaxTheme(isDark: dark))
            XCTAssertEqual(String(text.characters), code)
            let colors = Set(text.runs.compactMap { $0.foregroundColor.map { "\($0)" } })
            XCTAssertGreaterThan(colors.count, 3, "Distinct colors for keyword, function, type, string, and comment")
        }
        XCTAssertEqual(String(SyntaxHighlighter.attributed("plain", language: nil, theme: SyntaxTheme(isDark: false)).characters), "plain")
    }

    func testLargeInputIsFast() {
        let line = "for (let i = 0; i < items.length; i++) { total += items[i].price * 1.08; } // sum\n"
        let code = String(repeating: line, count: 400)
        let start = ContinuousClock.now
        _ = SyntaxHighlighter.attributed(code, language: .javascript, theme: SyntaxTheme(isDark: false))
        XCTAssertLessThan(start.duration(to: .now), .milliseconds(800), "About 33 KB highlights quickly")
    }

    /// Colored tokens draw in their own colors on top of the answer's white dark-mode text.
    @MainActor
    func testCodeBlockDrawsSyntaxColorsInBothAppearances() async throws {
        _ = NSApplication.shared
        let markdown = "```swift\nfunc greet(name: String) -> Int { return 42 } // comment\n```"
        for dark in [false, true] {
            let content = ResponseView(markdown: markdown, isStreaming: false)
                .padding(16).frame(width: 420)
                .background(dark ? Color.black : Color.white)
                .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: 420, height: 160)), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.orderFront(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            if let directory = ProcessInfo.processInfo.environment["KK_RENDER_DIR"] {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent("code-\(dark ? "dark" : "light").png"))
            }
            let keyword = NSColor(SyntaxTheme(isDark: dark).color(.keyword)).usingColorSpace(.sRGB)!
            var hits = 0
            for y in 0..<image.pixelsHigh {
                for x in 0..<image.pixelsWide {
                    guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if abs(color.redComponent - keyword.redComponent) < 0.08 && abs(color.greenComponent - keyword.greenComponent) < 0.08
                        && abs(color.blueComponent - keyword.blueComponent) < 0.08 { hits += 1 }
                }
            }
            XCTAssertGreaterThan(hits, 10, "Keyword color must survive the answer's foreground style (\(dark ? "dark" : "light"))")
        }
    }
}
