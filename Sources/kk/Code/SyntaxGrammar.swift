import Foundation

/// How a C-family style language spells comments, strings, and identifiers. Markup, styles,
/// YAML, LaTeX, diffs, and Mermaid have their own scanners in `SyntaxTokenizer`.
struct SyntaxGrammar: Sendable {
    enum Interpolation: Sendable {
        case none
        /// `\(expression)` (Swift).
        case swift
        /// `${expression}` and `$name` (Kotlin, Dart, Scala `s"..."`, shell, PHP).
        case dollar
        /// `#{expression}` (Ruby).
        case hash
    }

    var lineComments: [String] = ["//"]
    var blockComment: (open: String, close: String)? = ("/*", "*/")
    var nestedBlockComments = false
    /// `#` starts a comment only at the start of a word (shells), not inside one.
    var hashCommentNeedsBoundary = false
    var keywords: Set<String> = []
    var types: Set<String> = []
    var literals: Set<String> = []
    var builtins: Set<String> = []
    /// Words after which the next identifier is the name being declared.
    var declarations: Set<String> = []
    var caseInsensitive = false
    var quotes: Set<Unicode.Scalar> = ["\"", "'"]
    /// Strings that may span lines (template literals, shell strings).
    var multilineQuotes: Set<Unicode.Scalar> = []
    var tripleQuotes = false
    var interpolation: Interpolation = .none
    /// Template literals with `${…}` (JavaScript and TypeScript backticks).
    var templateLiterals = false
    /// Prefixes such as Python's `r`, `f`, `b` or C++'s `u8` that can precede a quote.
    var stringPrefixes: Set<String> = []
    var rawStrings = false
    /// `'a` is a lifetime or label unless it closes like a character literal (Rust).
    var lifetimes = false
    var decorators = false
    var preprocessor = false
    /// `#if`, `#available`, `#selector` and similar compiler directives (Swift).
    var hashDirectives = false
    var capitalizedTypes = true
    var identifierExtras: Set<Unicode.Scalar> = ["_"]
    /// `$name` is a variable (shells, PHP).
    var dollarVariables = false
    /// `@name` and `@@name` are instance variables (Ruby).
    var atVariables = false
    var jsx = false
    /// A string followed by `:` is an object key (JSON).
    var keyedStrings = false
    /// `-flag` and `--flag` options (shells).
    var flags = false
    /// Words at the start of a command are commands (shells).
    var commandWords = false
}

extension SyntaxGrammar {
    private static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
    }

    static func grammar(for language: SyntaxLanguage) -> SyntaxGrammar? {
        switch language {
        case .python: python
        case .java: java
        case .swift: swift
        case .c: c
        case .cpp: cpp
        case .csharp: csharp
        case .objectivec: objectivec
        case .javascript: javascript
        case .typescript: typescript
        case .jsx: jsx
        case .tsx: tsx
        case .json: json
        case .bash: bash
        case .sql: sql
        case .rust: rust
        case .go: go
        case .kotlin: kotlin
        case .ruby: ruby
        case .php: php
        case .dart: dart
        case .scala: scala
        case .lua: lua
        case .mermaid, .html, .xml, .css, .scss, .yaml, .latex, .diff: nil
        }
    }

    static let python: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.lineComments = ["#"]
        g.blockComment = nil
        g.keywords = words("and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield match case")
        g.literals = words("True False None NotImplemented Ellipsis __name__ __main__ self cls")
        g.types = words("int float str bool list dict set tuple bytes bytearray object complex frozenset range type Exception ValueError TypeError KeyError IndexError RuntimeError")
        g.builtins = words("len abs all any enumerate filter map max min open print range reversed sorted sum zip isinstance issubclass super getattr setattr hasattr input iter next round repr format id hash vars dir")
        g.declarations = words("def class")
        g.tripleQuotes = true
        g.stringPrefixes = words("r u b f br rb fr rf R U B F BR RB FR RF Rb rB Fr fR")
        g.decorators = true
        return g
    }()

    static let java: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.keywords = words("abstract assert break case catch class continue default do else enum extends final finally for if implements import instanceof interface native new package private protected public return static strictfp super switch synchronized this throw throws transient try void volatile while var record yield sealed permits non-sealed goto const")
        g.types = words("boolean byte char double float int long short String Object Integer Long Double Boolean List Map Set ArrayList HashMap Optional")
        g.literals = words("true false null")
        g.declarations = words("class interface enum record")
        g.tripleQuotes = true
        g.decorators = true
        return g
    }()

    static let swift: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.nestedBlockComments = true
        g.keywords = words("associatedtype class deinit enum extension fileprivate func import init inout internal let open operator private precedencegroup protocol public rethrows static struct subscript typealias var break case catch continue default defer do else fallthrough for guard if in repeat return throw throws switch where while as is try await async any some actor nonisolated isolated consume borrowing consuming copy discard macro package each convenience dynamic final infix lazy mutating nonmutating optional override postfix prefix required unowned weak get set willSet didSet sending")
        g.literals = words("true false nil self Self super")
        g.types = words("Int Double Float String Bool Character Array Dictionary Set Optional Void Any AnyObject Never Int8 Int16 Int32 Int64 UInt UInt8 UInt16 UInt32 UInt64 CGFloat")
        g.declarations = words("func class struct enum protocol extension actor typealias associatedtype macro")
        g.tripleQuotes = true
        g.interpolation = .swift
        g.quotes = ["\""]
        g.rawStrings = true
        g.decorators = true
        g.hashDirectives = true
        return g
    }()

    static let c: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.keywords = words("auto break case const continue default do else enum extern for goto if inline register restrict return sizeof static struct switch typedef union volatile while _Alignas _Alignof _Atomic _Bool _Complex _Generic _Noreturn _Static_assert _Thread_local")
        g.types = words("char double float int long short signed unsigned void bool size_t ssize_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t uintptr_t intptr_t FILE ptrdiff_t wchar_t")
        g.literals = words("true false NULL EOF stdin stdout stderr")
        g.builtins = words("printf scanf malloc calloc realloc free memcpy memset strlen strcmp strcpy fprintf sprintf snprintf puts fopen fclose")
        g.declarations = words("struct enum union")
        g.stringPrefixes = words("L u U u8")
        g.preprocessor = true
        g.capitalizedTypes = false
        return g
    }()

    static let cpp: SyntaxGrammar = {
        var g = c
        g.keywords.formUnion(words("alignas alignof and and_eq asm bitand bitor catch class compl concept consteval constexpr constinit const_cast co_await co_return co_yield decltype delete dynamic_cast explicit export friend mutable namespace new noexcept not not_eq operator or or_eq private protected public reinterpret_cast requires static_assert static_cast template this thread_local throw try typeid typename using virtual xor xor_eq override final import module"))
        g.types.formUnion(words("std string vector map unordered_map set unique_ptr shared_ptr array optional auto wstring string_view pair tuple"))
        g.literals.formUnion(words("nullptr"))
        g.builtins.formUnion(words("cout cin cerr endl make_unique make_shared move forward"))
        g.declarations.formUnion(words("class namespace"))
        g.stringPrefixes.formUnion(words("R LR uR UR u8R"))
        g.rawStrings = true
        g.capitalizedTypes = true
        return g
    }()

    static let csharp: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.keywords = words("abstract as base break case catch checked class const continue default delegate do else enum event explicit extern finally fixed for foreach goto if implicit in interface internal is lock namespace new operator out override params private protected public readonly ref return sealed sizeof stackalloc static struct switch this throw try typeof unchecked unsafe using virtual volatile while async await var dynamic record init get set yield when where with")
        g.types = words("bool byte char decimal double float int long object sbyte short string uint ulong ushort void String List Dictionary Task")
        g.literals = words("true false null")
        g.declarations = words("class interface enum struct record namespace")
        g.stringPrefixes = ["@", "$", "$@", "@$"]
        g.preprocessor = true
        g.decorators = false
        return g
    }()

    static let objectivec: SyntaxGrammar = {
        var g = c
        g.keywords.formUnion(words("@interface @implementation @end @property @synthesize @protocol @class @selector @autoreleasepool @try @catch @finally @import self super id instancetype nonatomic atomic strong weak copy assign readonly readwrite nullable nonnull"))
        g.literals.formUnion(words("YES NO nil Nil"))
        g.types.formUnion(words("NSString NSArray NSDictionary NSInteger NSUInteger BOOL CGFloat"))
        g.stringPrefixes.insert("@")
        g.decorators = true
        g.capitalizedTypes = true
        return g
    }()

    static let javascript: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.keywords = words("async await break case catch class const continue debugger default delete do else export extends finally for from function get if import in instanceof let new of return set static super switch this throw try typeof var void while with yield as")
        g.literals = words("true false null undefined NaN Infinity")
        g.builtins = words("console document window Math JSON Object Array String Number Promise Map Set Symbol Date RegExp Error require module exports globalThis")
        g.declarations = words("function class")
        g.templateLiterals = true
        g.identifierExtras = ["_", "$"]
        g.decorators = true
        return g
    }()

    static let typescript: SyntaxGrammar = {
        var g = javascript
        g.keywords.formUnion(words("abstract declare enum implements interface keyof namespace private protected public readonly type is infer satisfies unique override asserts"))
        g.types = words("string number boolean any unknown never void object bigint symbol Record Partial Readonly Pick Omit Promise Array")
        g.declarations.formUnion(words("interface type enum namespace"))
        return g
    }()

    static let jsx: SyntaxGrammar = { var g = javascript; g.jsx = true; return g }()
    static let tsx: SyntaxGrammar = { var g = typescript; g.jsx = true; return g }()

    static let json: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.literals = words("true false null")
        g.quotes = ["\""]
        g.keyedStrings = true
        g.capitalizedTypes = false
        return g
    }()

    static let bash: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.lineComments = ["#"]
        g.blockComment = nil
        g.hashCommentNeedsBoundary = true
        g.keywords = words("if then else elif fi for while until do done case esac in function select return local export readonly declare unset shift break continue exit source alias time coproc")
        g.literals = words("true false")
        g.builtins = words("echo printf cd ls pwd cat grep sed awk find xargs sort uniq head tail cut tr wc mkdir rm cp mv touch chmod chown ln curl wget git npm npx yarn pnpm brew pip pip3 python python3 node swift xcodebuild make cmake docker kubectl sudo ssh scp tar unzip zip open read test set eval exec kill ps env which man diff less more tee")
        g.multilineQuotes = ["\"", "'"]
        g.interpolation = .dollar
        g.dollarVariables = true
        g.flags = true
        g.commandWords = true
        g.capitalizedTypes = false
        g.identifierExtras = ["_", "-"]
        return g
    }()

    static let sql: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.lineComments = ["--"]
        g.caseInsensitive = true
        g.keywords = words("select from where and or not insert into values update set delete create table drop alter add column primary key foreign references index view join inner left right full outer cross on as group by order having limit offset distinct union all exists in is like between case when then else end with returning default unique check constraint asc desc if begin commit rollback transaction grant revoke truncate natural using over partition window recursive cascade")
        g.types = words("int integer bigint smallint tinyint serial bigserial decimal numeric real float double precision char varchar text boolean bool date time timestamp timestamptz interval uuid json jsonb blob bytea")
        g.literals = words("true false null")
        g.builtins = words("count sum avg min max coalesce nullif cast now lower upper length substring trim round abs concat date_trunc row_number rank dense_rank")
        g.quotes = ["'", "\"", "`"]
        g.capitalizedTypes = false
        return g
    }()

    static let rust: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.nestedBlockComments = true
        g.keywords = words("as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return static struct super trait type unsafe use where while yield macro_rules union")
        g.literals = words("true false self Self None Some Ok Err")
        g.types = words("i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str String Vec Option Result Box Rc Arc HashMap HashSet")
        g.declarations = words("fn struct enum trait type mod union")
        g.quotes = ["\"", "'"]
        g.stringPrefixes = words("r b br rb")
        g.rawStrings = true
        g.lifetimes = true
        return g
    }()

    static let go: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.keywords = words("break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var")
        g.literals = words("true false nil iota")
        g.types = words("bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr any")
        g.builtins = words("append cap close copy delete len make new panic print println recover fmt")
        g.declarations = words("func type")
        g.multilineQuotes = ["`"]
        g.quotes = ["\"", "'", "`"]
        return g
    }()

    static let kotlin: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.keywords = words("as break class continue do else for fun if in interface is object package return super this throw try typealias typeof val var when while by catch constructor delegate dynamic field file finally get import init param property receiver set setparam where actual abstract annotation companion const crossinline data enum expect external final infix inline inner internal lateinit noinline open operator out override private protected public reified sealed suspend tailrec vararg")
        g.literals = words("true false null")
        g.types = words("Int Long Short Byte Double Float Boolean Char String Unit Any Nothing List Map Set Array")
        g.declarations = words("fun class interface object typealias")
        g.tripleQuotes = true
        g.interpolation = .dollar
        g.decorators = true
        return g
    }()

    static let ruby: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.lineComments = ["#"]
        g.blockComment = nil
        g.keywords = words("alias and begin break case class def defined? do else elsif end ensure for if in module next not or redo rescue retry return self super then undef unless until when while yield require require_relative include extend attr_accessor attr_reader attr_writer private protected public lambda proc puts")
        g.literals = words("true false nil")
        g.declarations = words("def class module")
        g.interpolation = .hash
        g.atVariables = true
        g.identifierExtras = ["_", "?", "!"]
        return g
    }()

    static let php: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.lineComments = ["//", "#"]
        g.keywords = words("abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enddeclare endfor endforeach endif endswitch endwhile extends final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new or print private protected public readonly require require_once return static switch throw trait try unset use var while xor yield")
        g.literals = words("true false null TRUE FALSE NULL")
        g.declarations = words("function class interface trait")
        g.interpolation = .dollar
        g.dollarVariables = true
        return g
    }()

    static let dart: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.keywords = words("abstract as assert async await break case catch class const continue covariant default deferred do dynamic else enum export extends extension external factory final finally for get hide if implements import in interface is late library mixin new of on operator part required rethrow return set show static super switch sync this throw try typedef var void while with yield")
        g.literals = words("true false null")
        g.types = words("int double num String bool List Map Set Future Stream Object dynamic")
        g.declarations = words("class enum mixin extension typedef")
        g.tripleQuotes = true
        g.interpolation = .dollar
        g.decorators = true
        return g
    }()

    static let scala: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.keywords = words("abstract case catch class def do else extends final finally for forSome if implicit import lazy match new object override package private protected return sealed super this throw trait try type val var while with yield given using enum then export end")
        g.literals = words("true false null")
        g.declarations = words("def class object trait type")
        g.tripleQuotes = true
        g.interpolation = .dollar
        g.decorators = true
        return g
    }()

    static let lua: SyntaxGrammar = {
        var g = SyntaxGrammar()
        g.lineComments = ["--"]
        g.blockComment = ("--[[", "]]")
        g.keywords = words("and break do else elseif end for function goto if in local not or repeat return then until while")
        g.literals = words("true false nil self")
        g.builtins = words("print pairs ipairs require tostring tonumber type table string math os io setmetatable getmetatable error assert pcall")
        g.declarations = words("function")
        g.capitalizedTypes = false
        return g
    }()
}
