import Foundation

struct PyComplex: Equatable, Hashable, Sendable {
    var real: Double
    var imag: Double
}

struct PyRange: Equatable, Hashable, Sendable {
    let start: Int
    let stop: Int
    let step: Int

    /// Element count, computed in 128-bit arithmetic so extreme bounds cannot trap.
    /// Saturates at `Int.max` (CPython raises OverflowError for such `len()` calls).
    var count: Int {
        let (a, b, s) = (Int128(start), Int128(stop), Int128(step))
        let n: Int128
        if s > 0 { n = a < b ? (b - a - 1) / s + 1 : 0 }
        else { n = a > b ? (a - b - 1) / (-s) + 1 : 0 }
        return n > Int128(Int.max) ? Int.max : Int(n)
    }

    func contains(_ value: Int) -> Bool {
        let (v, a, b, s) = (Int128(value), Int128(start), Int128(stop), Int128(step))
        if s > 0 {
            return v >= a && v < b && (v - a) % s == 0
        } else {
            return v <= a && v > b && (a - v) % (-s) == 0
        }
    }

    subscript(index: Int) -> Int? {
        let len = count
        let normalized = index < 0 ? Int128(index) + Int128(len) : Int128(index)
        guard normalized >= 0 && normalized < Int128(len) else { return nil }
        let value = Int128(start) + normalized * Int128(step)
        guard value >= Int128(Int.min), value <= Int128(Int.max) else { return nil }
        return Int(value)
    }
}

struct PySlice: Equatable, Sendable {
    let start: Int?
    let stop: Int?
    let step: Int?

    func indices(length: Int) -> (start: Int, stop: Int, step: Int) {
        // A step larger than the sequence selects at most one element, so clamping it is
        // equivalent and keeps index arithmetic from overflowing.
        let s = max(-(length + 1), min(length + 1, step ?? 1))
        if s > 0 {
            var lo = start ?? 0
            var hi = stop ?? length
            if lo < 0 { lo += length }
            if hi < 0 { hi += length }
            lo = max(0, min(length, lo))
            hi = max(0, min(length, hi))
            return (lo, hi, s)
        } else {
            var lo = start ?? (length - 1)
            var hi = stop ?? (-length - 1)
            if lo < 0 { lo += length }
            if hi < 0 { hi += length }
            lo = max(-1, min(length - 1, lo))
            hi = max(-1, min(length - 1, hi))
            return (lo, hi, s)
        }
    }
}

final class PyList {
    var items: [PyValue]
    init(_ items: [PyValue] = []) { self.items = items }
    deinit { PyValueReleaser.release(&items) }
}

/// Frees nested Python values with an explicit worklist. Swift releases object graphs
/// recursively, so dropping a deeply nested structure (a 100k-node linked list or an
/// `a = [a]` chain) would otherwise overflow the stack and crash the app.
///
/// The outermost container deinit on a thread drains a per-thread queue; container deinits
/// that run while it drains just hand their children to the queue instead of recursing.
enum PyValueReleaser {
    private final class Queue {
        var pending: [PyValue] = []
        var draining = false
    }

    private static let key: pthread_key_t = {
        var key = pthread_key_t()
        pthread_key_create(&key) { raw in
            Unmanaged<AnyObject>.fromOpaque(raw).release()
        }
        return key
    }()

    private static func queue() -> Queue {
        if let raw = pthread_getspecific(key) {
            return Unmanaged<Queue>.fromOpaque(raw).takeUnretainedValue()
        }
        let queue = Queue()
        pthread_setspecific(key, Unmanaged.passRetained(queue).toOpaque())
        return queue
    }

    static func release(_ values: inout [PyValue]) {
        guard !values.isEmpty else { return }
        let queue = queue()
        queue.pending.append(contentsOf: values)
        values.removeAll()
        guard !queue.draining else { return }
        queue.draining = true
        while !queue.pending.isEmpty {
            // Dropping the value may run another container deinit, which only enqueues.
            let value = queue.pending.removeLast()
            _ = consume value
        }
        queue.draining = false
    }
}

/// Insertion-ordered hash table matching Python 3.7+ `dict`.
final class PyDict {
    struct Entry {
        let key: PyValue
        var value: PyValue
    }
    private var entries: [Entry] = []
    private var indexByHash: [PyHashKey: Int] = [:]

    deinit {
        var values: [PyValue] = []
        drainValues(into: &values)
        PyValueReleaser.release(&values)
    }

    /// Moves every value out (for iterative release); leaves the dict empty.
    func drainValues(into out: inout [PyValue]) {
        guard !entries.isEmpty else { return }
        out.reserveCapacity(out.count + entries.count)
        for entry in entries {
            out.append(entry.key)
            out.append(entry.value)
        }
        entries.removeAll()
        indexByHash.removeAll()
    }

    init(_ pairs: [(PyValue, PyValue)] = []) {
        for (k, v) in pairs {
            try? set(k, to: v)
        }
    }

    var count: Int { entries.count }
    var isEmpty: Bool { entries.isEmpty }
    var allEntries: [Entry] { entries }

    func get(_ key: PyValue) throws -> PyValue? {
        let hk = try PyHashKey(key)
        guard let idx = indexByHash[hk] else { return nil }
        return entries[idx].value
    }

    func contains(_ key: PyValue) throws -> Bool {
        let hk = try PyHashKey(key)
        return indexByHash[hk] != nil
    }

    func set(_ key: PyValue, to value: PyValue) throws {
        let hk = try PyHashKey(key)
        if let idx = indexByHash[hk] {
            entries[idx].value = value
        } else {
            indexByHash[hk] = entries.count
            entries.append(Entry(key: key, value: value))
        }
    }

    @discardableResult
    func remove(_ key: PyValue) throws -> PyValue? {
        let hk = try PyHashKey(key)
        guard let idx = indexByHash[hk] else { return nil }
        let removed = entries.remove(at: idx)
        rebuildIndex()
        return removed.value
    }

    func popLast() -> Entry? {
        guard let last = entries.popLast() else { return nil }
        rebuildIndex()
        return last
    }

    func popFirst() -> Entry? {
        guard !entries.isEmpty else { return nil }
        let first = entries.removeFirst()
        rebuildIndex()
        return first
    }

    func moveToEnd(_ key: PyValue, last: Bool = true) throws -> Bool {
        let hk = try PyHashKey(key)
        guard let idx = indexByHash[hk] else { return false }
        let entry = entries.remove(at: idx)
        if last { entries.append(entry) } else { entries.insert(entry, at: 0) }
        rebuildIndex()
        return true
    }

    func clear() {
        entries.removeAll()
        indexByHash.removeAll()
    }

    func copy() -> PyDict {
        let d = PyDict()
        d.entries = entries
        d.indexByHash = indexByHash
        return d
    }

    private func rebuildIndex() {
        indexByHash.removeAll(keepingCapacity: true)
        for (i, entry) in entries.enumerated() {
            if let hk = try? PyHashKey(entry.key) {
                indexByHash[hk] = i
            }
        }
    }
}

final class PySet {
    let isFrozen: Bool
    private var items: [PyValue] = []
    private var indexByHash: [PyHashKey: Int] = [:]

    init(_ elements: [PyValue] = [], frozen: Bool = false) throws {
        self.isFrozen = frozen
        for e in elements { try add(e) }
    }

    var count: Int { items.count }
    var elements: [PyValue] { items }

    func contains(_ value: PyValue) throws -> Bool {
        indexByHash[try PyHashKey(value)] != nil
    }

    func add(_ value: PyValue) throws {
        let hk = try PyHashKey(value)
        if indexByHash[hk] == nil {
            indexByHash[hk] = items.count
            items.append(value)
        }
    }

    @discardableResult
    func remove(_ value: PyValue) throws -> Bool {
        let hk = try PyHashKey(value)
        guard let idx = indexByHash[hk] else { return false }
        items.remove(at: idx)
        rebuildIndex()
        return true
    }

    func pop() -> PyValue? {
        guard let last = items.popLast() else { return nil }
        rebuildIndex()
        return last
    }

    func clear() {
        items.removeAll()
        indexByHash.removeAll()
    }

    private func rebuildIndex() {
        indexByHash.removeAll(keepingCapacity: true)
        for (i, item) in items.enumerated() {
            if let hk = try? PyHashKey(item) { indexByHash[hk] = i }
        }
    }
}

final class PyScope {
    var vars: [String: PyValue]
    let parent: PyScope?
    var globals: Set<String> = []
    var nonlocals: Set<String> = []

    init(vars: [String: PyValue] = [:], parent: PyScope? = nil) {
        self.vars = vars
        self.parent = parent
    }

    func lookup(_ name: String) -> PyValue? {
        if let v = vars[name] { return v }
        return parent?.lookup(name)
    }
}

final class PyFunction {
    let name: String
    let params: [PyParam]
    let defaults: [String: PyValue]
    let body: [PyStmt]
    let closure: PyScope
    let isGenerator: Bool

    init(name: String, params: [PyParam], defaults: [String: PyValue], body: [PyStmt], closure: PyScope, isGenerator: Bool) {
        self.name = name
        self.params = params
        self.defaults = defaults
        self.body = body
        self.closure = closure
        self.isGenerator = isGenerator
    }
}

typealias PyNativeCallable = (PythonRuntime, [PyValue], [String: PyValue]) throws -> PyValue

final class PyNativeFunction {
    let name: String
    let call: PyNativeCallable

    init(name: String, _ call: @escaping PyNativeCallable) {
        self.name = name
        self.call = call
    }
}

final class PyClass {
    let name: String
    let bases: [PyClass]
    var attributes: [String: PyValue]
    /// Optional native constructor override for builtin/stdlib classes.
    var nativeInit: PyNativeCallable?

    init(name: String, bases: [PyClass] = [], attributes: [String: PyValue] = [:], nativeInit: PyNativeCallable? = nil) {
        self.name = name
        self.bases = bases
        self.attributes = attributes
        self.nativeInit = nativeInit
    }

    /// Linearized method resolution order (simplified C3/DFS).
    var mro: [PyClass] {
        var result: [PyClass] = [self]
        var seen: Set<ObjectIdentifier> = [ObjectIdentifier(self)]
        func visit(_ cls: PyClass) {
            for base in cls.bases {
                let oid = ObjectIdentifier(base)
                if seen.insert(oid).inserted {
                    result.append(base)
                    visit(base)
                }
            }
        }
        visit(self)
        return result
    }

    func lookupAttribute(_ name: String) -> PyValue? {
        for cls in mro {
            if let val = cls.attributes[name] { return val }
        }
        return nil
    }

    func isSubclass(of other: PyClass) -> Bool {
        mro.contains { $0 === other }
    }
}

final class PyInstance {
    let pyClass: PyClass
    var attributes: [String: PyValue] = [:]
    /// Native backing payload for stdlib classes (Counter, deque, datetime, Fraction, Match, etc.).
    var nativeData: Any?

    deinit {
        guard !attributes.isEmpty else { return }
        var values = Array(attributes.values)
        attributes.removeAll()
        PyValueReleaser.release(&values)
    }

    init(pyClass: PyClass, nativeData: Any? = nil) {
        self.pyClass = pyClass
        self.nativeData = nativeData
    }
}

final class PyModule {
    let name: String
    var attributes: [String: PyValue]

    init(name: String, attributes: [String: PyValue] = [:]) {
        self.name = name
        self.attributes = attributes
    }
}

final class PyIterator {
    private var nextFn: (PythonRuntime) throws -> PyValue?

    init(_ nextFn: @escaping (PythonRuntime) throws -> PyValue?) {
        self.nextFn = nextFn
    }

    convenience init(array: [PyValue]) {
        var idx = 0
        self.init { _ in
            guard idx < array.count else { return nil }
            let val = array[idx]
            idx += 1
            return val
        }
    }

    func next(in runtime: PythonRuntime) throws -> PyValue? {
        try nextFn(runtime)
    }
}

final class PyStaticMethod {
    let callable: PyValue
    init(_ callable: PyValue) { self.callable = callable }
}

final class PyClassMethod {
    let callable: PyValue
    init(_ callable: PyValue) { self.callable = callable }
}

final class PyProperty {
    let getter: PyValue
    let setter: PyValue?
    init(getter: PyValue, setter: PyValue? = nil) {
        self.getter = getter
        self.setter = setter
    }
}

final class PySuper {
    let startClass: PyClass
    let instance: PyInstance
    init(startClass: PyClass, instance: PyInstance) {
        self.startClass = startClass
        self.instance = instance
    }
}

final class PyExceptionValue {
    let typeName: String
    let message: String
    let args: [PyValue]
    let line: Int?

    init(typeName: String, message: String, args: [PyValue]? = nil, line: Int? = nil) {
        self.typeName = typeName
        self.message = message
        self.args = args ?? (message.isEmpty ? [] : [.string(message)])
        self.line = line
    }
}

/// Core Python runtime value representation.
indirect enum PyValue {
    case none
    case bool(Bool)
    case int(PyBigInt)
    case float(Double)
    case complex(PyComplex)
    case string(String)
    case bytes([UInt8])
    case list(PyList)
    case tuple([PyValue])
    case dict(PyDict)
    case set(PySet)
    case range(PyRange)
    case slice(PySlice)
    case function(PyFunction)
    case boundMethod(receiver: PyValue, callable: PyValue)
    case nativeFunction(PyNativeFunction)
    case classObject(PyClass)
    case instance(PyInstance)
    case module(PyModule)
    case iterator(PyIterator)
    case staticMethod(PyStaticMethod)
    case classMethod(PyClassMethod)
    case property(PyProperty)
    case superProxy(PySuper)
    case exception(PyExceptionValue)
    case ellipsis

    var typeName: String {
        switch self {
        case .none: "NoneType"
        case .bool: "bool"
        case .int: "int"
        case .float: "float"
        case .complex: "complex"
        case .string: "str"
        case .bytes: "bytes"
        case .list: "list"
        case .tuple: "tuple"
        case .dict: "dict"
        case .set(let s): s.isFrozen ? "frozenset" : "set"
        case .range: "range"
        case .slice: "slice"
        case .function, .nativeFunction: "function"
        case .boundMethod: "method"
        case .classObject: "type"
        case .instance(let i): i.pyClass.name
        case .module: "module"
        case .iterator: "iterator"
        case .staticMethod: "staticmethod"
        case .classMethod: "classmethod"
        case .property: "property"
        case .superProxy: "super"
        case .exception(let e): e.typeName
        case .ellipsis: "ellipsis"
        }
    }

    var asBigInt: PyBigInt? {
        switch self {
        case .int(let n): n
        case .bool(let b): b ? .one : .zero
        default: nil
        }
    }

    var asInt: Int? {
        asBigInt?.intValue
    }

    var asDouble: Double? {
        switch self {
        case .float(let f): f
        case .int(let n): n.doubleValue
        case .bool(let b): b ? 1.0 : 0.0
        default: nil
        }
    }

    var asComplex: PyComplex? {
        switch self {
        case .complex(let c): c
        case .float(let f): PyComplex(real: f, imag: 0)
        case .int(let n): PyComplex(real: n.doubleValue, imag: 0)
        case .bool(let b): PyComplex(real: b ? 1.0 : 0.0, imag: 0)
        default: nil
        }
    }

    var isTruthy: Bool {
        switch self {
        case .none: false
        case .bool(let b): b
        case .int(let n): !n.isZero
        case .float(let f): f != 0.0
        case .complex(let c): c.real != 0.0 || c.imag != 0.0
        case .string(let s): !s.isEmpty
        case .bytes(let b): !b.isEmpty
        case .list(let l): !l.items.isEmpty
        case .tuple(let t): !t.isEmpty
        case .dict(let d): !d.isEmpty
        case .set(let s): s.count > 0
        case .range(let r): r.count > 0
        default: true
        }
    }

    func repr() -> String {
        var active = Set<ObjectIdentifier>()
        var budget = 1_000_000
        return repr(active: &active, depth: 0, budget: &budget)
    }

    /// `active` holds the containers currently being formatted, so self-referencing
    /// structures print as `[...]` / `{...}` like CPython instead of recursing forever.
    /// `budget` bounds total nodes visited, so shared sub-structures (a DAG like
    /// `a = [a, a]` repeated) can't expand exponentially.
    private func repr(active: inout Set<ObjectIdentifier>, depth: Int, budget: inout Int) -> String {
        budget -= 1
        if depth > 200 || budget < 0 { return "..." }
        switch self {
        case .none: return "None"
        case .bool(let b): return b ? "True" : "False"
        case .int(let n): return n.description
        case .float(let f): return Self.formatFloat(f)
        case .complex(let c):
            let imagStr = Self.formatFloat(abs(c.imag))
            if c.real == 0 {
                return c.imag < 0 ? "-\(imagStr)j" : "\(imagStr)j"
            }
            let sign = c.imag < 0 ? "-" : "+"
            return "(\(Self.formatFloat(c.real))\(sign)\(imagStr)j)"
        case .string(let s): return Self.quoteString(s)
        case .bytes(let b):
            var out = "b'"
            for byte in b {
                switch byte {
                case 9: out += "\\t"
                case 10: out += "\\n"
                case 13: out += "\\r"
                case 39: out += "\\'"
                case 92: out += "\\\\"
                case 32...126: out.append(Character(UnicodeScalar(byte)))
                default: out += String(format: "\\x%02x", byte)
                }
            }
            return out + "'"
        case .list(let l):
            let id = ObjectIdentifier(l)
            guard active.insert(id).inserted else { return "[...]" }
            defer { active.remove(id) }
            var parts: [String] = []
            for item in l.items { parts.append(item.repr(active: &active, depth: depth + 1, budget: &budget)) }
            return "[" + parts.joined(separator: ", ") + "]"
        case .tuple(let t):
            var parts: [String] = []
            for item in t { parts.append(item.repr(active: &active, depth: depth + 1, budget: &budget)) }
            if parts.count == 1 { return "(\(parts[0]),)" }
            return "(" + parts.joined(separator: ", ") + ")"
        case .dict(let d):
            let id = ObjectIdentifier(d)
            guard active.insert(id).inserted else { return "{...}" }
            defer { active.remove(id) }
            var pairs: [String] = []
            for entry in d.allEntries {
                pairs.append(entry.key.repr(active: &active, depth: depth + 1, budget: &budget) + ": " + entry.value.repr(active: &active, depth: depth + 1, budget: &budget))
            }
            return "{" + pairs.joined(separator: ", ") + "}"
        case .set(let s):
            if s.count == 0 { return s.isFrozen ? "frozenset()" : "set()" }
            var parts: [String] = []
            for item in s.elements { parts.append(item.repr(active: &active, depth: depth + 1, budget: &budget)) }
            let body = "{" + parts.joined(separator: ", ") + "}"
            return s.isFrozen ? "frozenset(\(body))" : body
        case .range(let r):
            return r.step == 1 ? "range(\(r.start), \(r.stop))" : "range(\(r.start), \(r.stop), \(r.step))"
        case .slice(let s):
            let a = s.start.map(String.init) ?? "None"
            let b = s.stop.map(String.init) ?? "None"
            let c = s.step.map(String.init) ?? "None"
            return "slice(\(a), \(b), \(c))"
        case .function(let fn): return "<function \(fn.name)>"
        case .nativeFunction(let fn): return "<built-in function \(fn.name)>"
        case .boundMethod(_, let c): return "<bound method \(c.repr())>"
        case .classObject(let cls): return "<class '\(cls.name)'>"
        case .instance(let inst): return "<\(inst.pyClass.name) object>"
        case .module(let m): return "<module '\(m.name)'>"
        case .iterator: return "<iterator>"
        case .staticMethod(let s): return "<staticmethod(\(s.callable.repr()))>"
        case .classMethod(let c): return "<classmethod(\(c.callable.repr()))>"
        case .property: return "<property>"
        case .superProxy: return "<super>"
        case .exception(let e): return "\(e.typeName)(\(Self.quoteString(e.message)))"
        case .ellipsis: return "Ellipsis"
        }
    }

    func str() -> String {
        switch self {
        case .string(let s): return s
        case .exception(let e): return e.message
        default: return repr()
        }
    }

    static func formatFloat(_ f: Double) -> String {
        if f.isNaN { return "nan" }
        if f.isInfinite { return f > 0 ? "inf" : "-inf" }
        if f == 0 { return f.sign == .minus ? "-0.0" : "0.0" }
        let s = String(f)
        if !s.contains(".") && !s.contains("e") && !s.contains("E") {
            return s + ".0"
        }
        return s
    }

    static func quoteString(_ s: String) -> String {
        let quote: Character = (s.contains("'") && !s.contains("\"")) ? "\"" : "'"
        var out = String(quote)
        for ch in s {
            switch ch {
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case quote: out += "\\\(quote)"
            default: out.append(ch)
            }
        }
        out.append(quote)
        return out
    }
}

/// Hashable key wrapper for Python `dict` and `set`, preserving Python's rule that
/// `True == 1 == 1.0` hash identically.
enum PyHashKey: Hashable {
    case none
    case int(PyBigInt)
    case float(Double)
    case complex(PyComplex)
    case string(String)
    case bytes([UInt8])
    case tuple([PyHashKey])
    case frozenSet(Set<PyHashKey>)
    case identity(ObjectIdentifier)

    init(_ value: PyValue) throws {
        switch value {
        case .none: self = .none
        case .bool(let b): self = .int(b ? .one : .zero)
        case .int(let n): self = .int(n)
        case .float(let f):
            if f.isFinite, f == f.rounded(.towardZero), let big = PyBigInt.fromDoubleTruncating(f) {
                self = .int(big)
            } else {
                self = .float(f == 0 ? 0.0 : f)
            }
        case .complex(let c):
            if c.imag == 0 {
                self = try PyHashKey(.float(c.real))
            } else {
                self = .complex(c)
            }
        case .string(let s): self = .string(s)
        case .bytes(let b): self = .bytes(b)
        case .tuple(let items):
            self = .tuple(try items.map { try PyHashKey($0) })
        case .set(let s) where s.isFrozen:
            self = .frozenSet(Set(try s.elements.map { try PyHashKey($0) }))
        case .function(let o): self = .identity(ObjectIdentifier(o))
        case .nativeFunction(let o): self = .identity(ObjectIdentifier(o))
        case .classObject(let o): self = .identity(ObjectIdentifier(o))
        case .instance(let o): self = .identity(ObjectIdentifier(o))
        case .module(let o): self = .identity(ObjectIdentifier(o))
        case .range(let r): self = .tuple([.string("__range__"), .int(PyBigInt(r.start)), .int(PyBigInt(r.stop)), .int(PyBigInt(r.step))])
        default:
            throw PyRuntimeError.exception("TypeError", "unhashable type: '\(value.typeName)'")
        }
    }
}

/// Control-flow and runtime error signals inside the interpreter.
/// Only thrown and caught synchronously within a single `PythonRuntime.execute` call.
enum PyRuntimeError: Error, @unchecked Sendable {
    case exception(String, String, line: Int? = nil)
    case raisedValue(PyExceptionValue)
    case returnSignal(PyValue)
    case breakSignal
    case continueSignal

    var exceptionValue: PyExceptionValue {
        switch self {
        case .exception(let type, let msg, let line):
            return PyExceptionValue(typeName: type, message: msg, line: line)
        case .raisedValue(let val):
            return val
        case .returnSignal:
            return PyExceptionValue(typeName: "SyntaxError", message: "'return' outside function")
        case .breakSignal:
            return PyExceptionValue(typeName: "SyntaxError", message: "'break' outside loop")
        case .continueSignal:
            return PyExceptionValue(typeName: "SyntaxError", message: "'continue' not properly in loop")
        }
    }
}

/// Implements Python's format specification mini-language (`[[fill]align][sign][#][0][width][grouping][.precision][type]`).
enum PyFormat {
    static func format(_ value: PyValue, spec: String) throws -> String {
        if spec.isEmpty { return value.str() }
        let chars = Array(spec)
        var i = 0

        var fill: Character = " "
        var align: Character? = nil
        if chars.count >= 2 && ["<", ">", "^", "="].contains(chars[1]) {
            fill = chars[0]
            align = chars[1]
            i = 2
        } else if !chars.isEmpty && ["<", ">", "^", "="].contains(chars[0]) {
            align = chars[0]
            i = 1
        }

        var sign: Character = "-"
        if i < chars.count && ["+", "-", " "].contains(chars[i]) {
            sign = chars[i]
            i += 1
        }

        var altForm = false
        if i < chars.count && chars[i] == "#" {
            altForm = true
            i += 1
        }

        var zeroPad = false
        if i < chars.count && chars[i] == "0" {
            zeroPad = true
            if align == nil { align = "="; fill = "0" }
            i += 1
        }

        var widthStr = ""
        while i < chars.count && chars[i].isASCII && chars[i].isNumber {
            widthStr.append(chars[i])
            i += 1
        }
        guard widthStr.count <= 7 else { throw PyRuntimeError.exception("ValueError", "format width too large") }
        let width = Int(widthStr) ?? 0

        var grouping: Character? = nil
        if i < chars.count && (chars[i] == "," || chars[i] == "_") {
            grouping = chars[i]
            i += 1
        }

        var precision: Int? = nil
        if i < chars.count && chars[i] == "." {
            i += 1
            var pStr = ""
            while i < chars.count && chars[i].isASCII && chars[i].isNumber {
                pStr.append(chars[i])
                i += 1
            }
            guard pStr.count <= 4 else { throw PyRuntimeError.exception("ValueError", "format precision too large") }
            precision = Int(pStr) ?? 0
        }

        var typeChar: Character? = nil
        if i < chars.count {
            typeChar = chars[i]
        }

        let isNumeric: Bool
        var signPrefix = ""
        var basePrefix = ""
        var body: String

        switch (value, typeChar) {
        case (.string(let s), nil), (.string(let s), "s"):
            isNumeric = false
            body = precision.map { String(s.prefix($0)) } ?? s
        case (_, "s"):
            isNumeric = false
            let s = value.str()
            body = precision.map { String(s.prefix($0)) } ?? s
        case (_, "d") where value.asBigInt != nil,
             (.int, nil), (.bool, nil):
            isNumeric = true
            let n = value.asBigInt!
            signPrefix = n.isNegative ? "-" : (sign == "+" ? "+" : (sign == " " ? " " : ""))
            body = applyGrouping(n.magnitude.toString(radix: 10), sep: grouping, groupSize: 3)
        case (_, "b") where value.asBigInt != nil,
             (_, "o") where value.asBigInt != nil,
             (_, "x") where value.asBigInt != nil,
             (_, "X") where value.asBigInt != nil:
            isNumeric = true
            let n = value.asBigInt!
            signPrefix = n.isNegative ? "-" : (sign == "+" ? "+" : (sign == " " ? " " : ""))
            let radix = typeChar == "b" ? 2 : (typeChar == "o" ? 8 : 16)
            if altForm {
                basePrefix = typeChar == "b" ? "0b" : (typeChar == "o" ? "0o" : (typeChar == "X" ? "0X" : "0x"))
            }
            let raw = n.magnitude.toString(radix: radix, uppercase: typeChar == "X")
            body = applyGrouping(raw, sep: grouping, groupSize: 4)
        case (_, "c") where value.asInt != nil:
            isNumeric = false
            guard let cp = value.asInt, cp >= 0, let scalar = UnicodeScalar(cp) else {
                throw PyRuntimeError.exception("OverflowError", "%c arg not in range(0x110000)")
            }
            body = String(scalar)
        case (_, let t) where value.asDouble != nil && (t == nil || ["f", "F", "e", "E", "g", "G", "%"].contains(t!)):
            isNumeric = true
            let rawNum = value.asDouble!
            let num = t == "%" ? rawNum * 100.0 : rawNum
            let negative = num.sign == .minus && !num.isNaN
            signPrefix = negative ? "-" : (sign == "+" ? "+" : (sign == " " ? " " : ""))
            let mag = abs(num)
            let prec = precision ?? 6
            if mag.isNaN {
                body = (t == "F" || t == "E" || t == "G") ? "NAN" : "nan"
            } else if mag.isInfinite {
                body = (t == "F" || t == "E" || t == "G") ? "INF" : "inf"
            } else {
                let fmt: String
                switch t {
                case "f", "F", "%": fmt = String(format: "%.\(prec)f", mag)
                case "e": fmt = String(format: "%.\(prec)e", mag)
                case "E": fmt = String(format: "%.\(prec)E", mag)
                case "g": fmt = String(format: "%.\(max(1, prec))g", mag)
                case "G": fmt = String(format: "%.\(max(1, prec))G", mag)
                default: fmt = precision != nil ? String(format: "%.\(prec)g", mag) : PyValue.formatFloat(mag)
                }
                if let dot = fmt.firstIndex(of: ".") {
                    let intPart = String(fmt[..<dot])
                    let fracPart = String(fmt[dot...])
                    body = applyGrouping(intPart, sep: grouping, groupSize: 3) + fracPart
                } else {
                    body = applyGrouping(fmt, sep: grouping, groupSize: 3)
                }
                if t == "%" { body += "%" }
            }
        default:
            isNumeric = false
            body = value.str()
        }

        let effectiveAlign: Character = align ?? (isNumeric ? ">" : "<")
        let fullLen = signPrefix.count + basePrefix.count + body.count
        if fullLen >= width {
            return signPrefix + basePrefix + body
        }
        let padCount = width - fullLen
        guard padCount <= PythonRuntime.maxStringBytes / max(1, String(fill).utf8.count) else {
            throw PyRuntimeError.exception("ValueError", "format padding too large")
        }
        let pad = String(repeating: fill, count: padCount)
        switch effectiveAlign {
        case "<": return signPrefix + basePrefix + body + pad
        case ">": return pad + signPrefix + basePrefix + body
        case "=":
            _ = zeroPad
            return signPrefix + basePrefix + pad + body
        case "^":
            let left = padCount / 2
            let right = padCount - left
            return String(repeating: fill, count: left) + signPrefix + basePrefix + body + String(repeating: fill, count: right)
        default:
            return signPrefix + basePrefix + body
        }
    }

    private static func applyGrouping(_ digits: String, sep: Character?, groupSize: Int) -> String {
        guard let sep, digits.count > groupSize else { return digits }
        var out: [Character] = []
        var count = 0
        for ch in digits.reversed() {
            if count > 0 && count % groupSize == 0 { out.append(sep) }
            out.append(ch)
            count += 1
        }
        return String(out.reversed())
    }
}

extension Array where Element == PyValue {
    /// Positional argument access for native functions that throws a Python `TypeError`
    /// instead of trapping when the caller passed too few arguments.
    func arg(_ index: Int) throws -> PyValue {
        guard index >= 0, index < count else {
            throw PyRuntimeError.exception("TypeError", "missing required positional argument (expected at least \(index + 1), got \(count))")
        }
        return self[index]
    }
}
