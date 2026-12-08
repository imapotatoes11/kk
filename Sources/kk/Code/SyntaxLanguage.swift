import Foundation

/// Languages kk highlights in code blocks, resolved from a fence's info string.
enum SyntaxLanguage: String, CaseIterable, Sendable {
    case python, java, swift, c, cpp, csharp, objectivec, javascript, typescript, jsx, tsx
    case mermaid, json, bash, html, xml, css, scss, sql, rust, go, kotlin, ruby, php, yaml
    case latex, diff, dart, scala, lua

    /// Fence names and file extensions that refer to each language.
    private static let aliases: [String: SyntaxLanguage] = [
        "python": .python, "py": .python, "python3": .python, "py3": .python, "pyi": .python, "ipython": .python,
        "java": .java,
        "swift": .swift,
        "c": .c, "h": .c,
        "cpp": .cpp, "c++": .cpp, "cc": .cpp, "cxx": .cpp, "hpp": .cpp, "hh": .cpp, "hxx": .cpp, "cuda": .cpp, "cu": .cpp, "arduino": .cpp, "ino": .cpp,
        "csharp": .csharp, "cs": .csharp, "c#": .csharp,
        "objectivec": .objectivec, "objective-c": .objectivec, "objc": .objectivec, "m": .objectivec, "mm": .objectivec, "objective-c++": .objectivec,
        "javascript": .javascript, "js": .javascript, "mjs": .javascript, "cjs": .javascript, "node": .javascript, "es6": .javascript,
        "typescript": .typescript, "ts": .typescript, "mts": .typescript, "cts": .typescript,
        "jsx": .jsx, "react": .jsx,
        "tsx": .tsx,
        "mermaid": .mermaid, "mmd": .mermaid,
        "json": .json, "jsonc": .json, "json5": .json, "geojson": .json, "kk-annotate": .json,
        "bash": .bash, "sh": .bash, "shell": .bash, "zsh": .bash, "console": .bash, "shellsession": .bash, "fish": .bash, "ksh": .bash,
        "html": .html, "htm": .html, "xhtml": .html, "vue": .html, "svelte": .html, "kk-ui": .html,
        "xml": .xml, "svg": .xml, "plist": .xml, "xsd": .xml, "xsl": .xml, "rss": .xml,
        "css": .css,
        "scss": .scss, "sass": .scss, "less": .scss,
        "sql": .sql, "mysql": .sql, "postgresql": .sql, "postgres": .sql, "psql": .sql, "sqlite": .sql, "plsql": .sql, "tsql": .sql,
        "rust": .rust, "rs": .rust,
        "go": .go, "golang": .go,
        "kotlin": .kotlin, "kt": .kotlin, "kts": .kotlin,
        "ruby": .ruby, "rb": .ruby, "erb": .ruby,
        "php": .php,
        "yaml": .yaml, "yml": .yaml,
        "latex": .latex, "tex": .latex, "math": .latex, "katex": .latex,
        "diff": .diff, "patch": .diff,
        "dart": .dart, "scala": .scala, "sc": .scala, "lua": .lua
    ]

    /// The language for a fence's info string, or nil for plain text and unknown languages.
    static func resolve(_ fence: String?) -> SyntaxLanguage? {
        guard let fence else { return nil }
        let name = fence.trimmingCharacters(in: .whitespaces).split(whereSeparator: { $0 == " " || $0 == "{" || $0 == "," }).first
            .map { $0.lowercased() } ?? ""
        if let language = aliases[name] { return language }
        // Fences like ```file.py or ```python:main.py name a file instead.
        for separator in [":", "."] {
            if let ext = name.split(separator: Character(separator)).last.map(String.init), ext != name, let language = aliases[ext] {
                return language
            }
        }
        return nil
    }

    var displayName: String {
        switch self {
        case .python: "Python"
        case .java: "Java"
        case .swift: "Swift"
        case .c: "C"
        case .cpp: "C++"
        case .csharp: "C#"
        case .objectivec: "Objective-C"
        case .javascript: "JavaScript"
        case .typescript: "TypeScript"
        case .jsx: "JSX"
        case .tsx: "TSX"
        case .mermaid: "Mermaid"
        case .json: "JSON"
        case .bash: "Shell"
        case .html: "HTML"
        case .xml: "XML"
        case .css: "CSS"
        case .scss: "SCSS"
        case .sql: "SQL"
        case .rust: "Rust"
        case .go: "Go"
        case .kotlin: "Kotlin"
        case .ruby: "Ruby"
        case .php: "PHP"
        case .yaml: "YAML"
        case .latex: "LaTeX"
        case .diff: "Diff"
        case .dart: "Dart"
        case .scala: "Scala"
        case .lua: "Lua"
        }
    }

    /// The fence label to show for a code block: a known language's name, or the fence as written.
    static func label(for fence: String?) -> String? {
        let raw = fence?.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        guard !raw.isEmpty else { return nil }
        if let language = resolve(raw), aliases[raw.lowercased()] != nil, !raw.lowercased().hasPrefix("kk-") { return language.displayName }
        return raw
    }
}
