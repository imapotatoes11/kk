import AppKit
import XCTest
@testable import kk

final class MermaidMathTests: XCTestCase {
    func testSpacesNextToMathSurviveLabelLayout() {
        let nbsp = "\u{00A0}"
        XCTAssertEqual(MermaidRenderer.preservingMathSpacing("A[\"Energy $$E=mc^2$$ here\"] --> B"),
                       "A[\"Energy\(nbsp)$$E=mc^2$$\(nbsp)here\"] --> B")
        XCTAssertEqual(MermaidRenderer.preservingMathSpacing("A[\"$$x^2$$\"] --> B[\"$$y$$\"]"), "A[\"$$x^2$$\"] --> B[\"$$y$$\"]",
                       "Math alone in a label is unchanged")
        XCTAssertEqual(MermaidRenderer.preservingMathSpacing("A->>B: $$\\sqrt{x}$$ message"), "A->>B: $$\\sqrt{x}$$\(nbsp)message")
        XCTAssertEqual(MermaidRenderer.preservingMathSpacing("flowchart LR\n  A --> B"), "flowchart LR\n  A --> B")
        XCTAssertEqual(MermaidRenderer.preservingMathSpacing("A[\"a $$x$$ b $$y$$ c\"]"), "A[\"a\(nbsp)$$x$$\(nbsp)b\(nbsp)$$y$$\(nbsp)c\"]")
    }

    /// Mermaid's bundled KaTeX draws $$…$$ labels as MathML in flowcharts, sequence diagrams,
    /// and edge labels; words beside the math keep their spaces.
    @MainActor
    func testMathLabelsRenderAsMathML() async throws {
        _ = NSApplication.shared
        let diagrams = [
            "flowchart LR\n  A[\"$$\\frac{1}{2}mv^2$$\"] -->|\"$$\\alpha$$\"| B[\"Energy $$E=mc^2$$ here\"]",
            "sequenceDiagram\n  A->>B: $$\\sqrt{x}$$ message\n  Note over A,B: $$\\sum_{i=1}^n i$$"
        ]
        for code in diagrams {
            for dark in [false, true] {
                let result = await MermaidRenderer.shared.render(code, theme: MermaidTheme(isDark: dark, accent: nil))
                guard case .diagram(let svg, let size) = result else { return XCTFail("\(result)") }
                XCTAssertTrue(svg.contains("<math"), "Math renders as MathML")
                XCTAssertFalse(svg.contains("MathML is unsupported"))
                XCTAssertGreaterThan(size.width, 0)
            }
        }
        if case .diagram(let svg, _) = await MermaidRenderer.shared.render(diagrams[0], theme: MermaidTheme(isDark: false, accent: nil)) {
            XCTAssertTrue(svg.contains("Energy\u{00A0}") || svg.contains("Energy&nbsp;"), "The space before inline math is kept")
        }
    }
}
