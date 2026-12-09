import Foundation

struct PythonExecutionResult: Equatable, Sendable {
    let stdout: String
    let result: String?
    let error: String?
    let stepsExecuted: Int

    var isSuccess: Bool { error == nil }

    var formattedOutput: String {
        var parts: [String] = []
        if !stdout.isEmpty {
            parts.append(stdout.hasSuffix("\n") ? String(stdout.dropLast()) : stdout)
        }
        if let result, !result.isEmpty {
            parts.append(result)
        }
        if let error {
            parts.append(error)
        }
        if parts.isEmpty {
            return "(no output)"
        }
        return parts.joined(separator: "\n")
    }
}

/// Thread-safe actor wrapper holding a persistent Python session for a conversation.
///
/// Code runs on a dedicated thread with a large stack rather than on Swift's cooperative pool,
/// so a long-running or deeply recursive snippet can't starve other async work. Runs are
/// serialized; if a run ignores its deadline (e.g. stuck inside a single native call), the
/// session abandons it, reports a timeout, and continues with a fresh interpreter.
actor PythonSession {
    private var runtime: PythonRuntime
    private let maxSteps: Int
    private let timeout: TimeInterval
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Extra time past the interpreter's own deadline before a run is abandoned.
    static let abandonGrace: TimeInterval = 3.0

    init(maxSteps: Int = 500_000, timeout: TimeInterval = 5.0) {
        self.maxSteps = maxSteps
        self.timeout = timeout
        self.runtime = PythonRuntime(maxSteps: maxSteps, timeout: timeout)
    }

    func execute(_ code: String, reset: Bool = false) async -> PythonExecutionResult {
        await acquire()
        defer { release() }
        let outcome = await runOnInterpreterThread { runtime, isCancelled in
            if reset { runtime.reset() }
            return runtime.execute(code, isCancelled: isCancelled)
        }
        switch outcome {
        case .finished(let result):
            return result
        case .abandoned:
            return PythonExecutionResult(
                stdout: "",
                result: nil,
                error: "TimeoutError: execution did not stop within \(Int(timeout + Self.abandonGrace))s and was abandoned; the Python session was reset (earlier variables are gone).",
                stepsExecuted: 0
            )
        }
    }

    func reset() async {
        await acquire()
        defer { release() }
        // Tearing down user data can recurse deeply (e.g. long tuple chains), so do it on the
        // big-stack interpreter thread rather than the cooperative pool.
        _ = await runOnInterpreterThread { runtime, _ in
            runtime.reset()
            return PythonExecutionResult(stdout: "", result: nil, error: nil, stepsExecuted: 0)
        }
    }

    private func runOnInterpreterThread(
        _ work: @escaping @Sendable (PythonRuntime, @escaping () -> Bool) -> PythonExecutionResult
    ) async -> PythonJob.Outcome {
        let job = PythonJob(runtime: runtime, work: work)
        let outcome = await withTaskCancellationHandler {
            await job.run(hardLimit: timeout + Self.abandonGrace)
        } onCancel: {
            job.cancel()
        }
        if case .abandoned = outcome {
            // The old interpreter may still be unwinding on its thread; never touch it again.
            runtime = PythonRuntime(maxSteps: maxSteps, timeout: timeout)
        }
        return outcome
    }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// One unit of interpreter work on its own thread. The runtime is only touched by that thread
/// while the job is live, and the owning session waits (or abandons it) before reuse.
private final class PythonJob: @unchecked Sendable {
    enum Outcome: Sendable {
        case finished(PythonExecutionResult)
        case abandoned
    }

    private let lock = NSLock()
    private var runtime: PythonRuntime?
    private let work: @Sendable (PythonRuntime, @escaping () -> Bool) -> PythonExecutionResult
    private var cancelled = false
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var completed = false
    private var watchdog: DispatchWorkItem?

    /// Deep recursion in a tree-walking interpreter needs far more stack than a pool thread's 512 KB.
    static let stackSize = 256 * 1024 * 1024

    init(runtime: PythonRuntime, work: @escaping @Sendable (PythonRuntime, @escaping () -> Bool) -> PythonExecutionResult) {
        self.runtime = runtime
        self.work = work
    }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    /// Hands the runtime to the worker thread and drops the job's reference, so if the session
    /// abandons this run, the interpreter is freed on the big-stack thread when it finishes.
    private func takeRuntime() -> PythonRuntime? {
        lock.lock(); defer { lock.unlock() }
        let taken = runtime
        runtime = nil
        return taken
    }

    func run(hardLimit: TimeInterval) async -> Outcome {
        await withCheckedContinuation { (cont: CheckedContinuation<Outcome, Never>) in
            let watchdog = DispatchWorkItem { [weak self] in
                self?.cancel()
                self?.finish(.abandoned)
            }
            lock.lock()
            continuation = cont
            self.watchdog = watchdog
            lock.unlock()

            let thread = Thread { [self] in
                guard let runtime = takeRuntime() else {
                    finish(.abandoned)
                    return
                }
                let result = work(runtime, { [weak self] in self?.isCancelled ?? true })
                finish(.finished(result))
            }
            thread.stackSize = Self.stackSize
            thread.qualityOfService = .userInitiated
            thread.name = "kk.python"
            thread.start()

            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + hardLimit, execute: watchdog)
        }
    }

    private func finish(_ outcome: Outcome) {
        lock.lock()
        guard !completed, let cont = continuation else {
            lock.unlock()
            return
        }
        completed = true
        continuation = nil
        let watchdog = self.watchdog
        self.watchdog = nil
        lock.unlock()
        watchdog?.cancel()
        cont.resume(returning: outcome)
    }
}

/// Bare-bones, sandboxed embedded Python 3 tree-walking runtime.
final class PythonRuntime {
    let maxSteps: Int
    let maxRecursionDepth: Int
    let timeout: TimeInterval
    let maxOutputChars: Int
    let maxCollectionSize: Int
    /// Upper bound for any single str/bytes value the sandbox will build.
    static let maxStringBytes = 10_000_000

    var globals: PyScope
    var builtins: [String: PyValue] = [:]
    var exceptionClasses: [String: PyClass] = [:]
    var loadedModules: [String: PyModule] = [:]

    private(set) var stdout = ""
    private var outputTruncated = false
    private(set) var steps = 0
    private var recursionDepth = 0
    private var deadline: Date = .distantFuture
    private var cancelCheck: () -> Bool = { false }
    private var currentLine = 1

    /// Active yield buffer when executing a generator function.
    private var yieldBuffers: [[PyValue]] = []

    init(
        maxSteps: Int = 500_000,
        maxRecursionDepth: Int = 128,
        timeout: TimeInterval = 5.0,
        maxOutputChars: Int = 32_768,
        maxCollectionSize: Int = 200_000
    ) {
        self.maxSteps = maxSteps
        self.maxRecursionDepth = maxRecursionDepth
        self.timeout = timeout
        self.maxOutputChars = maxOutputChars
        self.maxCollectionSize = maxCollectionSize
        self.globals = PyScope()
        setupBuiltins()
    }

    func reset() {
        globals = PyScope()
        loadedModules.removeAll()
        stdout = ""
        outputTruncated = false
        steps = 0
        recursionDepth = 0
        yieldBuffers.removeAll()
    }

    func writeStdout(_ text: String) {
        guard !outputTruncated else { return }
        if stdout.count + text.count > maxOutputChars {
            let remaining = max(0, maxOutputChars - stdout.count)
            stdout.append(contentsOf: text.prefix(remaining))
            stdout.append("\n... (output truncated at \(maxOutputChars) characters)")
            outputTruncated = true
        } else {
            stdout.append(text)
        }
    }

    func execute(_ source: String, isCancelled: @escaping () -> Bool = { false }) -> PythonExecutionResult {
        stdout = ""
        outputTruncated = false
        steps = 0
        recursionDepth = 0
        yieldBuffers.removeAll()
        deadline = Date().addingTimeInterval(timeout)
        cancelCheck = isCancelled
        currentLine = 1

        do {
            let statements = try PythonParser.parse(source)
            var lastExprValue: PyValue? = nil
            for (index, stmt) in statements.enumerated() {
                if index == statements.count - 1, case .expr(let expr, let line) = stmt {
                    currentLine = line
                    lastExprValue = try evalExpr(expr, in: globals)
                } else {
                    try execStmt(stmt, in: globals)
                }
            }
            var resultString: String? = nil
            if let value = lastExprValue, case .none = value {
                resultString = nil
            } else if let value = lastExprValue {
                resultString = try reprValue(value)
            }
            return PythonExecutionResult(stdout: stdout, result: resultString, error: nil, stepsExecuted: steps)
        } catch let syntax as PySyntaxError {
            return PythonExecutionResult(stdout: stdout, result: nil, error: syntax.localizedDescription, stepsExecuted: steps)
        } catch let err as PyRuntimeError {
            let exc = err.exceptionValue
            let lineSuffix = (exc.line ?? currentLine) > 0 ? " (line \(exc.line ?? currentLine))" : ""
            let msg = exc.message.isEmpty ? "\(exc.typeName)\(lineSuffix)" : "\(exc.typeName)\(lineSuffix): \(exc.message)"
            return PythonExecutionResult(stdout: stdout, result: nil, error: msg, stepsExecuted: steps)
        } catch {
            return PythonExecutionResult(stdout: stdout, result: nil, error: "RuntimeError: \(error.localizedDescription)", stepsExecuted: steps)
        }
    }

    func tick() throws {
        steps += 1
        if steps > maxSteps {
            throw PyRuntimeError.exception("RuntimeError", "Execution step limit (\(maxSteps)) exceeded.")
        }
        if (steps & 255) == 0 {
            try checkInterrupts()
        }
    }

    /// Raises if the run was cancelled or passed its deadline. Native functions that block
    /// (e.g. `time.sleep`) call this directly instead of waiting for the next step check.
    func checkInterrupts() throws {
        if cancelCheck() {
            throw PyRuntimeError.exception("KeyboardInterrupt", "Execution cancelled.")
        }
        if Date() > deadline {
            throw PyRuntimeError.exception("TimeoutError", "Execution exceeded \(Int(timeout))s time limit.")
        }
    }

    /// Seconds left before this run's deadline (never negative).
    var remainingTime: TimeInterval { max(0, deadline.timeIntervalSinceNow) }

    // MARK: - Statement execution

    func execBlock(_ stmts: [PyStmt], in scope: PyScope) throws {
        for stmt in stmts {
            try execStmt(stmt, in: scope)
        }
    }

    func execStmt(_ stmt: PyStmt, in scope: PyScope) throws {
        try tick()
        switch stmt {
        case .pass:
            return
        case .expr(let expr, let line):
            currentLine = line
            _ = try evalExpr(expr, in: scope)
        case .assign(let targets, let valueExpr, let line):
            currentLine = line
            let value = try evalExpr(valueExpr, in: scope)
            for target in targets {
                try assignTarget(target, value: value, in: scope)
            }
        case .augAssign(let target, let op, let valueExpr, let line):
            currentLine = line
            let rhs = try evalExpr(valueExpr, in: scope)
            try execAugAssign(target: target, op: op, rhs: rhs, in: scope)
        case .del(let targets, let line):
            currentLine = line
            for target in targets {
                try deleteTarget(target, in: scope)
            }
        case .if(let branches, let elseBody, let line):
            currentLine = line
            for (cond, body) in branches {
                if try truthy(evalExpr(cond, in: scope)) {
                    try execBlock(body, in: scope)
                    return
                }
            }
            try execBlock(elseBody, in: scope)
        case .while(let condition, let body, let elseBody, let line):
            currentLine = line
            var broke = false
            while try truthy(evalExpr(condition, in: scope)) {
                try tick()
                do {
                    try execBlock(body, in: scope)
                } catch PyRuntimeError.breakSignal {
                    broke = true
                    break
                } catch PyRuntimeError.continueSignal {
                    continue
                }
            }
            if !broke {
                try execBlock(elseBody, in: scope)
            }
        case .for(let target, let iterableExpr, let body, let elseBody, let line):
            currentLine = line
            let iterable = try evalExpr(iterableExpr, in: scope)
            let iter = try makeIterator(iterable)
            var broke = false
            while let item = try iter.next(in: self) {
                try tick()
                try assignTarget(target, value: item, in: scope)
                do {
                    try execBlock(body, in: scope)
                } catch PyRuntimeError.breakSignal {
                    broke = true
                    break
                } catch PyRuntimeError.continueSignal {
                    continue
                }
            }
            if !broke {
                try execBlock(elseBody, in: scope)
            }
        case .break(let line):
            currentLine = line
            throw PyRuntimeError.breakSignal
        case .continue(let line):
            currentLine = line
            throw PyRuntimeError.continueSignal
        case .return(let expr, let line):
            currentLine = line
            let val = try expr.map { try evalExpr($0, in: scope) } ?? .none
            throw PyRuntimeError.returnSignal(val)
        case .raise(let expr, _, let line):
            currentLine = line
            guard let expr else {
                throw PyRuntimeError.exception("RuntimeError", "No active exception to reraise", line: line)
            }
            let val = try evalExpr(expr, in: scope)
            switch val {
            case .exception(let exc):
                throw PyRuntimeError.raisedValue(exc)
            case .classObject(let cls):
                throw PyRuntimeError.raisedValue(PyExceptionValue(typeName: cls.name, message: "", line: line))
            case .instance(let inst):
                let msg = (try? strValue(val)) ?? ""
                throw PyRuntimeError.raisedValue(PyExceptionValue(typeName: inst.pyClass.name, message: msg, line: line))
            default:
                throw PyRuntimeError.exception("TypeError", "exceptions must derive from BaseException", line: line)
            }
        case .assert(let test, let message, let line):
            currentLine = line
            if try !truthy(evalExpr(test, in: scope)) {
                let msg = try message.map { try strValue(evalExpr($0, in: scope)) } ?? ""
                throw PyRuntimeError.exception("AssertionError", msg, line: line)
            }
        case .funcDef(let name, let params, let body, let decorators, let line):
            currentLine = line
            var defaults: [String: PyValue] = [:]
            for p in params {
                if let defExpr = p.defaultValue {
                    defaults[p.name] = try evalExpr(defExpr, in: scope)
                }
            }
            let fn = PyFunction(
                name: name,
                params: params,
                defaults: defaults,
                body: body,
                closure: scope,
                isGenerator: Self.bodyContainsYield(body)
            )
            var result: PyValue = .function(fn)
            for decExpr in decorators.reversed() {
                let dec = try evalExpr(decExpr, in: scope)
                result = try callValue(dec, args: [result], kwargs: [:])
            }
            bindName(name, value: result, in: scope)
        case .classDef(let name, let baseExprs, let body, let decorators, let line):
            currentLine = line
            var bases: [PyClass] = []
            for baseExpr in baseExprs {
                let baseVal = try evalExpr(baseExpr, in: scope)
                if case .classObject(let cls) = baseVal {
                    bases.append(cls)
                } else {
                    throw PyRuntimeError.exception("TypeError", "bases must be classes, got '\(baseVal.typeName)'", line: line)
                }
            }
            let classScope = PyScope(parent: scope)
            try execBlock(body, in: classScope)
            let cls = PyClass(name: name, bases: bases, attributes: classScope.vars)
            var result: PyValue = .classObject(cls)
            for decExpr in decorators.reversed() {
                let dec = try evalExpr(decExpr, in: scope)
                result = try callValue(dec, args: [result], kwargs: [:])
            }
            bindName(name, value: result, in: scope)
        case .try(let body, let handlers, let elseBody, let finallyBody, let line):
            currentLine = line
            var caughtError: Error? = nil
            var handled = false
            do {
                try execBlock(body, in: scope)
            } catch let err as PyRuntimeError {
                switch err {
                case .returnSignal, .breakSignal, .continueSignal:
                    caughtError = err
                case .exception, .raisedValue:
                    let excVal = err.exceptionValue
                    var matched = false
                    for handler in handlers {
                        if try exceptionMatches(excVal, typeExpr: handler.type, in: scope) {
                            matched = true
                            handled = true
                            if let bind = handler.name {
                                bindName(bind, value: .exception(excVal), in: scope)
                            }
                            do {
                                try execBlock(handler.body, in: scope)
                            } catch {
                                caughtError = error
                            }
                            break
                        }
                    }
                    if !matched { caughtError = err }
                }
            } catch {
                caughtError = error
            }
            if !handled && caughtError == nil {
                do {
                    try execBlock(elseBody, in: scope)
                } catch {
                    caughtError = error
                }
            }
            if !finallyBody.isEmpty {
                try execBlock(finallyBody, in: scope)
            }
            if let caughtError { throw caughtError }
        case .with(let items, let body, let line):
            currentLine = line
            var managers: [PyValue] = []
            for (expr, target) in items {
                let mgr = try evalExpr(expr, in: scope)
                let enterFn = try getAttribute(mgr, name: "__enter__")
                let entered = try callValue(enterFn, args: [], kwargs: [:])
                managers.append(mgr)
                if let target {
                    try assignTarget(target, value: entered, in: scope)
                }
            }
            var bodyError: Error? = nil
            do {
                try execBlock(body, in: scope)
            } catch {
                bodyError = error
            }
            // return/break/continue unwind through `with` as signals; __exit__ sees them as a
            // normal exit (None, None, None) and can't suppress them, matching CPython.
            var raisedException: PyRuntimeError? = nil
            if let err = bodyError as? PyRuntimeError {
                switch err {
                case .returnSignal, .breakSignal, .continueSignal: break
                default: raisedException = err
                }
            }
            var suppressed = false
            for mgr in managers.reversed() {
                if let exitFn = try? getAttribute(mgr, name: "__exit__") {
                    let exitArgs: [PyValue]
                    if let err = raisedException {
                        let ev = err.exceptionValue
                        exitArgs = [.string(ev.typeName), .exception(ev), .none]
                    } else {
                        exitArgs = [.none, .none, .none]
                    }
                    let res = try callValue(exitFn, args: exitArgs, kwargs: [:])
                    if raisedException != nil, try truthy(res) {
                        suppressed = true
                    }
                }
            }
            if let bodyError, !suppressed { throw bodyError }
        case .import(let aliases, let line):
            currentLine = line
            for (moduleName, alias) in aliases {
                let mod = try importModule(moduleName)
                if let alias {
                    bindName(alias, value: .module(mod), in: scope)
                } else if moduleName.contains(".") {
                    let topName = String(moduleName.split(separator: ".").first!)
                    let topMod = try importModule(topName)
                    bindName(topName, value: .module(topMod), in: scope)
                } else {
                    bindName(moduleName, value: .module(mod), in: scope)
                }
            }
        case .fromImport(let moduleName, let names, let line):
            currentLine = line
            let mod = try importModule(moduleName)
            for (item, alias) in names {
                if item == "*" {
                    for (k, v) in mod.attributes where !k.hasPrefix("_") {
                        bindName(k, value: v, in: scope)
                    }
                } else if let val = mod.attributes[item] {
                    bindName(alias ?? item, value: val, in: scope)
                } else {
                    throw PyRuntimeError.exception("ImportError", "cannot import name '\(item)' from '\(moduleName)'", line: line)
                }
            }
        case .global(let names, _):
            scope.globals.formUnion(names)
        case .nonlocal(let names, _):
            scope.nonlocals.formUnion(names)
        }
    }

    func importModule(_ name: String) throws -> PyModule {
        if let cached = loadedModules[name] { return cached }
        guard let mod = PythonStdlib.loadModule(named: name, runtime: self) else {
            throw PyRuntimeError.exception("ModuleNotFoundError", "No module named '\(name)'")
        }
        loadedModules[name] = mod
        return mod
    }

    private func bindName(_ name: String, value: PyValue, in scope: PyScope) {
        if scope.globals.contains(name) {
            globals.vars[name] = value
            return
        }
        if scope.nonlocals.contains(name) {
            var cur = scope.parent
            while let parent = cur {
                if parent.vars[name] != nil {
                    parent.vars[name] = value
                    return
                }
                cur = parent.parent
            }
        }
        scope.vars[name] = value
    }

    private func assignTarget(_ target: PyTarget, value: PyValue, in scope: PyScope) throws {
        switch target {
        case .name(let name):
            bindName(name, value: value, in: scope)
        case .attribute(let objExpr, let attr):
            let obj = try evalExpr(objExpr, in: scope)
            try setAttribute(obj, name: attr, value: value)
        case .subscript(let objExpr, let key):
            let obj = try evalExpr(objExpr, in: scope)
            try setSubscript(obj, key: key, value: value, in: scope)
        case .tuple(let targets):
            let items = try collectIterable(value)
            if let starIdx = targets.firstIndex(where: { if case .starred = $0 { return true }; return false }) {
                let before = starIdx
                let after = targets.count - starIdx - 1
                guard items.count >= before + after else {
                    throw PyRuntimeError.exception("ValueError", "not enough values to unpack (expected at least \(before + after), got \(items.count))")
                }
                for i in 0..<before { try assignTarget(targets[i], value: items[i], in: scope) }
                let starSlice = Array(items[before..<(items.count - after)])
                if case .starred(let inner) = targets[starIdx] {
                    try assignTarget(inner, value: .list(PyList(starSlice)), in: scope)
                }
                for j in 0..<after {
                    try assignTarget(targets[starIdx + 1 + j], value: items[items.count - after + j], in: scope)
                }
            } else {
                guard items.count == targets.count else {
                    throw PyRuntimeError.exception("ValueError", "cannot unpack \(items.count) values into \(targets.count) targets")
                }
                for (t, v) in zip(targets, items) {
                    try assignTarget(t, value: v, in: scope)
                }
            }
        case .starred(let inner):
            try assignTarget(inner, value: value, in: scope)
        }
    }

    private func execAugAssign(target: PyTarget, op: String, rhs: PyValue, in scope: PyScope) throws {
        switch target {
        case .name(let name):
            let lhs = try lookupName(name, in: scope)
            if op == "+", case .list(let l) = lhs {
                let extra = try collectIterable(rhs)
                guard l.items.count + extra.count <= maxCollectionSize else {
                    throw PyRuntimeError.exception("MemoryError", "list size limit exceeded")
                }
                l.items.append(contentsOf: extra)
                return
            }
            if op == "|", case .dict(let d) = lhs, case .dict(let other) = rhs {
                for entry in other.allEntries { try d.set(entry.key, to: entry.value) }
                return
            }
            let result = try evalBinaryOp(op, lhs: lhs, rhs: rhs)
            bindName(name, value: result, in: scope)
        case .attribute(let objExpr, let attr):
            let obj = try evalExpr(objExpr, in: scope)
            let lhs = try getAttribute(obj, name: attr)
            let result = try evalBinaryOp(op, lhs: lhs, rhs: rhs)
            try setAttribute(obj, name: attr, value: result)
        case .subscript(let objExpr, let key):
            let obj = try evalExpr(objExpr, in: scope)
            let lhs = try evalSubscript(obj, key: key, in: scope)
            let result = try evalBinaryOp(op, lhs: lhs, rhs: rhs)
            try setSubscript(obj, key: key, value: result, in: scope)
        default:
            throw PyRuntimeError.exception("SyntaxError", "illegal expression for augmented assignment")
        }
    }

    private func deleteTarget(_ target: PyTarget, in scope: PyScope) throws {
        switch target {
        case .name(let name):
            if scope.globals.contains(name) {
                guard globals.vars.removeValue(forKey: name) != nil else {
                    throw PyRuntimeError.exception("NameError", "name '\(name)' is not defined")
                }
            } else {
                guard scope.vars.removeValue(forKey: name) != nil else {
                    throw PyRuntimeError.exception("NameError", "name '\(name)' is not defined")
                }
            }
        case .attribute(let objExpr, let attr):
            let obj = try evalExpr(objExpr, in: scope)
            if case .instance(let inst) = obj {
                guard inst.attributes.removeValue(forKey: attr) != nil else {
                    throw PyRuntimeError.exception("AttributeError", "'\(inst.pyClass.name)' object has no attribute '\(attr)'")
                }
            } else {
                throw PyRuntimeError.exception("TypeError", "cannot delete attribute on '\(obj.typeName)'")
            }
        case .subscript(let objExpr, let key):
            let obj = try evalExpr(objExpr, in: scope)
            switch (obj, key) {
            case (.list(let l), .index(let idxExpr)):
                let idx = try normalizeIndex(evalExpr(idxExpr, in: scope), count: l.items.count)
                l.items.remove(at: idx)
            case (.list(let l), .slice(let s, let e, let st)):
                let slice = try evalSlice(start: s, stop: e, step: st, in: scope)
                let (lo, hi, step) = slice.indices(length: l.items.count)
                var indices: [Int] = []
                var cur = lo
                while (step > 0 && cur < hi) || (step < 0 && cur > hi) {
                    indices.append(cur)
                    cur += step
                }
                for i in indices.sorted(by: >) { l.items.remove(at: i) }
            case (.dict(let d), .index(let kExpr)):
                let k = try evalExpr(kExpr, in: scope)
                guard try d.remove(k) != nil else {
                    throw PyRuntimeError.exception("KeyError", k.repr())
                }
            case (.instance(let inst), .index(let kExpr)):
                let k = try evalExpr(kExpr, in: scope)
                if let delitem = inst.pyClass.lookupAttribute("__delitem__") {
                    _ = try callBound(delitem, receiver: obj, args: [k], kwargs: [:])
                } else {
                    throw PyRuntimeError.exception("TypeError", "'\(inst.pyClass.name)' object does not support item deletion")
                }
            default:
                throw PyRuntimeError.exception("TypeError", "'\(obj.typeName)' object does not support item deletion")
            }
        case .tuple(let list):
            for t in list { try deleteTarget(t, in: scope) }
        case .starred:
            throw PyRuntimeError.exception("SyntaxError", "cannot delete starred expression")
        }
    }

    // MARK: - Expression evaluation

    func evalExpr(_ expr: PyExpr, in scope: PyScope) throws -> PyValue {
        try tick()
        switch expr {
        case .none: return .none
        case .bool(let b): return .bool(b)
        case .int(let n): return .int(n)
        case .float(let f): return .float(f)
        case .imag(let im): return .complex(PyComplex(real: 0, imag: im))
        case .string(let s): return .string(s)
        case .bytes(let b): return .bytes(b)
        case .ellipsis: return .ellipsis
        case .fstring(let segments):
            var out = ""
            for seg in segments {
                switch seg {
                case .literal(let s): out += s
                case .expression(let e, let debugPrefix, let conv, let spec):
                    if let debugPrefix { out += debugPrefix }
                    let val = try evalExpr(e, in: scope)
                    let converted: PyValue
                    switch conv {
                    case "r", "a": converted = .string(try reprValue(val))
                    case "s": converted = .string(try strValue(val))
                    default: converted = val
                    }
                    if let spec {
                        out += try PyFormat.format(converted, spec: spec)
                    } else {
                        out += try strValue(converted)
                    }
                }
            }
            return .string(out)
        case .name(let name, let line):
            currentLine = line
            return try lookupName(name, in: scope)
        case .tuple(let items):
            return .tuple(try evalCollectionItems(items, in: scope))
        case .list(let items):
            return .list(PyList(try evalCollectionItems(items, in: scope)))
        case .set(let items):
            return .set(try PySet(evalCollectionItems(items, in: scope)))
        case .dict(let items):
            let dict = PyDict()
            for item in items {
                switch item {
                case .pair(let kExpr, let vExpr):
                    let k = try evalExpr(kExpr, in: scope)
                    let v = try evalExpr(vExpr, in: scope)
                    try dict.set(k, to: v)
                case .unpack(let mapExpr):
                    let m = try evalExpr(mapExpr, in: scope)
                    for (k, v) in try extractDictPairs(m) {
                        try dict.set(k, to: v)
                    }
                }
            }
            return .dict(dict)
        case .listComp(let element, let clauses):
            let results = try evalComprehension(clauses: clauses, in: scope) { compScope in
                try self.evalExpr(element, in: compScope)
            }
            return .list(PyList(results))
        case .setComp(let element, let clauses):
            let results = try evalComprehension(clauses: clauses, in: scope) { compScope in
                try self.evalExpr(element, in: compScope)
            }
            return .set(try PySet(results))
        case .dictComp(let keyExpr, let valExpr, let clauses):
            let dict = PyDict()
            _ = try evalComprehension(clauses: clauses, in: scope) { compScope in
                let k = try self.evalExpr(keyExpr, in: compScope)
                let v = try self.evalExpr(valExpr, in: compScope)
                try dict.set(k, to: v)
                return .none
            }
            return .dict(dict)
        case .genExpr(let element, let clauses):
            if clauses.count == 1 {
                // Truly lazy iterator for single-clause generator expressions!
                let clause = clauses[0]
                let iter = try makeIterator(evalExpr(clause.iterable, in: scope))
                let compScope = PyScope(parent: scope)
                return .iterator(PyIterator { rt in
                    while let item = try iter.next(in: rt) {
                        try rt.tick()
                        try rt.assignTarget(clause.target, value: item, in: compScope)
                        var passed = true
                        for cond in clause.conditions {
                            if try !rt.truthy(rt.evalExpr(cond, in: compScope)) {
                                passed = false
                                break
                            }
                        }
                        if passed {
                            return try rt.evalExpr(element, in: compScope)
                        }
                    }
                    return nil
                })
            } else {
                let results = try evalComprehension(clauses: clauses, in: scope) { compScope in
                    try self.evalExpr(element, in: compScope)
                }
                return .iterator(PyIterator(array: results))
            }
        case .unary(let op, let operand, let line):
            currentLine = line
            let val = try evalExpr(operand, in: scope)
            return try evalUnaryOp(op, value: val)
        case .binary(let op, let leftExpr, let rightExpr, let line):
            currentLine = line
            let lhs = try evalExpr(leftExpr, in: scope)
            let rhs = try evalExpr(rightExpr, in: scope)
            return try evalBinaryOp(op, lhs: lhs, rhs: rhs)
        case .boolOp(let op, let values, let line):
            currentLine = line
            var last: PyValue = .none
            for expr in values {
                last = try evalExpr(expr, in: scope)
                let t = try truthy(last)
                if op == "and" && !t { return last }
                if op == "or" && t { return last }
            }
            return last
        case .compare(let leftExpr, let ops, let line):
            currentLine = line
            var left = try evalExpr(leftExpr, in: scope)
            for (op, rightExpr) in ops {
                let right = try evalExpr(rightExpr, in: scope)
                if try !evalCompareOp(op, lhs: left, rhs: right) {
                    return .bool(false)
                }
                left = right
            }
            return .bool(true)
        case .ternary(let body, let condition, let elseBody):
            if try truthy(evalExpr(condition, in: scope)) {
                return try evalExpr(body, in: scope)
            }
            return try evalExpr(elseBody, in: scope)
        case .walrus(let name, let valueExpr, let line):
            currentLine = line
            let val = try evalExpr(valueExpr, in: scope)
            bindName(name, value: val, in: scope)
            return val
        case .lambda(let params, let body, let line):
            currentLine = line
            var defaults: [String: PyValue] = [:]
            for p in params {
                if let d = p.defaultValue { defaults[p.name] = try evalExpr(d, in: scope) }
            }
            let fn = PyFunction(
                name: "<lambda>",
                params: params,
                defaults: defaults,
                body: [.return(body, line: line)],
                closure: scope,
                isGenerator: false
            )
            return .function(fn)
        case .call(let calleeExpr, let argSpecs, let line):
            currentLine = line
            let callee = try evalExpr(calleeExpr, in: scope)
            var args: [PyValue] = []
            var kwargs: [String: PyValue] = [:]
            for spec in argSpecs {
                switch spec {
                case .positional(let e):
                    args.append(try evalExpr(e, in: scope))
                case .keyword(let k, let e):
                    kwargs[k] = try evalExpr(e, in: scope)
                case .starArgs(let e):
                    args.append(contentsOf: try collectIterable(evalExpr(e, in: scope)))
                case .doubleStarKwargs(let e):
                    let m = try evalExpr(e, in: scope)
                    for (k, v) in try extractDictPairs(m) {
                        guard case .string(let keyStr) = k else {
                            throw PyRuntimeError.exception("TypeError", "keywords must be strings")
                        }
                        kwargs[keyStr] = v
                    }
                }
            }
            return try callValue(callee, args: args, kwargs: kwargs)
        case .attribute(let objExpr, let attr, let line):
            currentLine = line
            let obj = try evalExpr(objExpr, in: scope)
            return try getAttribute(obj, name: attr)
        case .subscript(let objExpr, let key, let line):
            currentLine = line
            let obj = try evalExpr(objExpr, in: scope)
            return try evalSubscript(obj, key: key, in: scope)
        case .yield(let expr, let line):
            currentLine = line
            guard !yieldBuffers.isEmpty else {
                throw PyRuntimeError.exception("SyntaxError", "'yield' outside function", line: line)
            }
            let val = try expr.map { try evalExpr($0, in: scope) } ?? .none
            yieldBuffers[yieldBuffers.count - 1].append(val)
            return .none
        case .yieldFrom(let expr, let line):
            currentLine = line
            guard !yieldBuffers.isEmpty else {
                throw PyRuntimeError.exception("SyntaxError", "'yield' outside function", line: line)
            }
            let items = try collectIterable(evalExpr(expr, in: scope))
            yieldBuffers[yieldBuffers.count - 1].append(contentsOf: items)
            return .none
        }
    }

    private func evalCollectionItems(_ items: [PyCollectionItem], in scope: PyScope) throws -> [PyValue] {
        var result: [PyValue] = []
        for item in items {
            switch item {
            case .value(let e):
                result.append(try evalExpr(e, in: scope))
            case .starred(let e):
                let seq = try collectIterable(evalExpr(e, in: scope))
                guard result.count + seq.count <= maxCollectionSize else {
                    throw PyRuntimeError.exception("MemoryError", "collection size limit exceeded")
                }
                result.append(contentsOf: seq)
            }
        }
        return result
    }

    private func evalComprehension(
        clauses: [PyCompClause],
        in scope: PyScope,
        emit: (PyScope) throws -> PyValue
    ) throws -> [PyValue] {
        var results: [PyValue] = []
        let compScope = PyScope(parent: scope)

        func run(clauseIndex: Int) throws {
            let clause = clauses[clauseIndex]
            let iter = try makeIterator(evalExpr(clause.iterable, in: clauseIndex == 0 ? scope : compScope))
            while let item = try iter.next(in: self) {
                try tick()
                try assignTarget(clause.target, value: item, in: compScope)
                var ok = true
                for cond in clause.conditions {
                    if try !truthy(evalExpr(cond, in: compScope)) {
                        ok = false
                        break
                    }
                }
                guard ok else { continue }
                if clauseIndex + 1 < clauses.count {
                    try run(clauseIndex: clauseIndex + 1)
                } else {
                    guard results.count < maxCollectionSize else {
                        throw PyRuntimeError.exception("MemoryError", "comprehension size limit exceeded")
                    }
                    results.append(try emit(compScope))
                }
            }
        }

        try run(clauseIndex: 0)
        return results
    }

    func lookupName(_ name: String, in scope: PyScope) throws -> PyValue {
        if let v = scope.lookup(name) { return v }
        if let v = builtins[name] { return v }
        throw PyRuntimeError.exception("NameError", "name '\(name)' is not defined")
    }

    // MARK: - Calls

    func callValue(_ callee: PyValue, args: [PyValue], kwargs: [String: PyValue]) throws -> PyValue {
        try tick()
        recursionDepth += 1
        defer { recursionDepth -= 1 }
        if recursionDepth > maxRecursionDepth {
            throw PyRuntimeError.exception("RecursionError", "maximum recursion depth exceeded")
        }

        switch callee {
        case .nativeFunction(let fn):
            return try fn.call(self, args, kwargs)
        case .boundMethod(let receiver, let method):
            return try callValue(method, args: [receiver] + args, kwargs: kwargs)
        case .function(let fn):
            return try invokeUserFunction(fn, args: args, kwargs: kwargs)
        case .classObject(let cls):
            if let nativeInit = cls.nativeInit {
                return try nativeInit(self, args, kwargs)
            }
            if isExceptionClass(cls) {
                let msg = try args.first.map { try strValue($0) } ?? ""
                return .exception(PyExceptionValue(typeName: cls.name, message: msg, args: args))
            }
            let inst = PyInstance(pyClass: cls)
            if let initMethod = cls.lookupAttribute("__init__") {
                _ = try callBound(initMethod, receiver: .instance(inst), args: args, kwargs: kwargs)
            } else if !args.isEmpty || !kwargs.isEmpty {
                throw PyRuntimeError.exception("TypeError", "\(cls.name)() takes no arguments")
            }
            return .instance(inst)
        case .instance(let inst):
            if let callMethod = inst.pyClass.lookupAttribute("__call__") {
                return try callBound(callMethod, receiver: callee, args: args, kwargs: kwargs)
            }
            throw PyRuntimeError.exception("TypeError", "'\(inst.pyClass.name)' object is not callable")
        default:
            throw PyRuntimeError.exception("TypeError", "'\(callee.typeName)' object is not callable")
        }
    }

    func callBound(_ attr: PyValue, receiver: PyValue, args: [PyValue], kwargs: [String: PyValue]) throws -> PyValue {
        switch attr {
        case .staticMethod(let sm):
            return try callValue(sm.callable, args: args, kwargs: kwargs)
        case .classMethod(let cm):
            let clsVal: PyValue = if case .instance(let i) = receiver { .classObject(i.pyClass) } else { receiver }
            return try callValue(cm.callable, args: [clsVal] + args, kwargs: kwargs)
        default:
            return try callValue(attr, args: [receiver] + args, kwargs: kwargs)
        }
    }

    private func invokeUserFunction(_ fn: PyFunction, args: [PyValue], kwargs: [String: PyValue]) throws -> PyValue {
        let localScope = PyScope(parent: fn.closure)
        var posIdx = 0
        var remainingKwargs = kwargs

        let normalParams = fn.params.filter { $0.kind == .normal }
        let varArgsParam = fn.params.first { $0.kind == .varArgs }
        let kwOnlyParams = fn.params.filter { $0.kind == .kwOnly }
        let kwArgsParam = fn.params.first { $0.kind == .kwArgs }

        for param in normalParams {
            if posIdx < args.count {
                if remainingKwargs[param.name] != nil {
                    throw PyRuntimeError.exception("TypeError", "\(fn.name)() got multiple values for argument '\(param.name)'")
                }
                localScope.vars[param.name] = args[posIdx]
                posIdx += 1
            } else if let kw = remainingKwargs.removeValue(forKey: param.name) {
                localScope.vars[param.name] = kw
            } else if let def = fn.defaults[param.name] {
                localScope.vars[param.name] = def
            } else {
                throw PyRuntimeError.exception("TypeError", "\(fn.name)() missing required positional argument: '\(param.name)'")
            }
        }

        if let varArgsParam {
            let extra = posIdx < args.count ? Array(args[posIdx...]) : []
            localScope.vars[varArgsParam.name] = .tuple(extra)
        } else if posIdx < args.count {
            throw PyRuntimeError.exception("TypeError", "\(fn.name)() takes \(normalParams.count) positional arguments but \(args.count) were given")
        }

        for param in kwOnlyParams {
            if let kw = remainingKwargs.removeValue(forKey: param.name) {
                localScope.vars[param.name] = kw
            } else if let def = fn.defaults[param.name] {
                localScope.vars[param.name] = def
            } else {
                throw PyRuntimeError.exception("TypeError", "\(fn.name)() missing required keyword-only argument: '\(param.name)'")
            }
        }

        if let kwArgsParam {
            let dict = PyDict()
            for (k, v) in remainingKwargs { try dict.set(.string(k), to: v) }
            localScope.vars[kwArgsParam.name] = .dict(dict)
        } else if let unexpected = remainingKwargs.keys.first {
            throw PyRuntimeError.exception("TypeError", "\(fn.name)() got an unexpected keyword argument '\(unexpected)'")
        }

        if fn.isGenerator {
            yieldBuffers.append([])
            do {
                try execBlock(fn.body, in: localScope)
            } catch PyRuntimeError.returnSignal {
                // Generator return ends iteration
            } catch {
                _ = yieldBuffers.popLast()
                throw error
            }
            let yielded = yieldBuffers.popLast() ?? []
            return .iterator(PyIterator(array: yielded))
        }

        do {
            try execBlock(fn.body, in: localScope)
            return .none
        } catch PyRuntimeError.returnSignal(let value) {
            return value
        }
    }

    private static func bodyContainsYield(_ stmts: [PyStmt]) -> Bool {
        for s in stmts {
            switch s {
            case .expr(let e, _): if exprContainsYield(e) { return true }
            case .assign(_, let v, _): if exprContainsYield(v) { return true }
            case .augAssign(_, _, let v, _): if exprContainsYield(v) { return true }
            case .if(let branches, let els, _):
                for (_, b) in branches where bodyContainsYield(b) { return true }
                if bodyContainsYield(els) { return true }
            case .while(_, let b, let els, _):
                if bodyContainsYield(b) || bodyContainsYield(els) { return true }
            case .for(_, _, let b, let els, _):
                if bodyContainsYield(b) || bodyContainsYield(els) { return true }
            case .try(let b, let h, let els, let fin, _):
                if bodyContainsYield(b) || bodyContainsYield(els) || bodyContainsYield(fin) { return true }
                for handler in h where bodyContainsYield(handler.body) { return true }
            case .with(_, let b, _):
                if bodyContainsYield(b) { return true }
            default: break
            }
        }
        return false
    }

    private static func exprContainsYield(_ expr: PyExpr) -> Bool {
        switch expr {
        case .yield, .yieldFrom: return true
        case .unary(_, let o, _): return exprContainsYield(o)
        case .binary(_, let l, let r, _): return exprContainsYield(l) || exprContainsYield(r)
        case .ternary(let b, let c, let e): return exprContainsYield(b) || exprContainsYield(c) || exprContainsYield(e)
        default: return false
        }
    }

    // MARK: - Attributes, Subscripts & Operators

    func getAttribute(_ obj: PyValue, name: String) throws -> PyValue {
        switch obj {
        case .module(let mod):
            if let v = mod.attributes[name] { return v }
            throw PyRuntimeError.exception("AttributeError", "module '\(mod.name)' has no attribute '\(name)'")
        case .classObject(let cls):
            if name == "__name__" { return .string(cls.name) }
            if let v = cls.lookupAttribute(name) {
                switch v {
                case .staticMethod(let sm): return sm.callable
                case .classMethod(let cm): return .boundMethod(receiver: obj, callable: cm.callable)
                default: return v
                }
            }
            throw PyRuntimeError.exception("AttributeError", "type object '\(cls.name)' has no attribute '\(name)'")
        case .instance(let inst):
            if name == "__class__" { return .classObject(inst.pyClass) }
            if name == "__dict__" {
                let d = PyDict()
                for (k, v) in inst.attributes { try d.set(.string(k), to: v) }
                return .dict(d)
            }
            if let clsAttr = inst.pyClass.lookupAttribute(name), case .property(let prop) = clsAttr {
                return try callValue(prop.getter, args: [obj], kwargs: [:])
            }
            if let v = inst.attributes[name] { return v }
            if let clsAttr = inst.pyClass.lookupAttribute(name) {
                switch clsAttr {
                case .function, .nativeFunction:
                    return .boundMethod(receiver: obj, callable: clsAttr)
                case .staticMethod(let sm):
                    return sm.callable
                case .classMethod(let cm):
                    return .boundMethod(receiver: .classObject(inst.pyClass), callable: cm.callable)
                default:
                    return clsAttr
                }
            }
            throw PyRuntimeError.exception("AttributeError", "'\(inst.pyClass.name)' object has no attribute '\(name)'")
        case .superProxy(let sup):
            let mro = sup.instance.pyClass.mro
            if let idx = mro.firstIndex(where: { $0 === sup.startClass }) {
                for base in mro[(idx + 1)...] {
                    if let attr = base.attributes[name] {
                        switch attr {
                        case .function, .nativeFunction:
                            return .boundMethod(receiver: .instance(sup.instance), callable: attr)
                        case .staticMethod(let sm): return sm.callable
                        case .classMethod(let cm): return .boundMethod(receiver: .classObject(sup.instance.pyClass), callable: cm.callable)
                        default: return attr
                        }
                    }
                }
            }
            throw PyRuntimeError.exception("AttributeError", "'super' object has no attribute '\(name)'")
        case .exception(let exc):
            if name == "args" { return .tuple(exc.args) }
            throw PyRuntimeError.exception("AttributeError", "'\(exc.typeName)' object has no attribute '\(name)'")
        case .complex(let c):
            if name == "real" { return .float(c.real) }
            if name == "imag" { return .float(c.imag) }
            if name == "conjugate" {
                return .nativeFunction(PyNativeFunction(name: "conjugate") { _, _, _ in
                    .complex(PyComplex(real: c.real, imag: -c.imag))
                })
            }
            throw PyRuntimeError.exception("AttributeError", "'complex' object has no attribute '\(name)'")
        case .range(let r):
            if name == "start" { return .int(PyBigInt(r.start)) }
            if name == "stop" { return .int(PyBigInt(r.stop)) }
            if name == "step" { return .int(PyBigInt(r.step)) }
            throw PyRuntimeError.exception("AttributeError", "'range' object has no attribute '\(name)'")
        case .slice(let s):
            if name == "start" { return s.start.map { .int(PyBigInt($0)) } ?? .none }
            if name == "stop" { return s.stop.map { .int(PyBigInt($0)) } ?? .none }
            if name == "step" { return s.step.map { .int(PyBigInt($0)) } ?? .none }
            throw PyRuntimeError.exception("AttributeError", "'slice' object has no attribute '\(name)'")
        default:
            if let method = lookupBuiltinMethod(on: obj, name: name) {
                return method
            }
            throw PyRuntimeError.exception("AttributeError", "'\(obj.typeName)' object has no attribute '\(name)'")
        }
    }

    func setAttribute(_ obj: PyValue, name: String, value: PyValue) throws {
        switch obj {
        case .instance(let inst):
            if let clsAttr = inst.pyClass.lookupAttribute(name), case .property(let prop) = clsAttr {
                guard let setter = prop.setter else {
                    throw PyRuntimeError.exception("AttributeError", "property '\(name)' has no setter")
                }
                _ = try callValue(setter, args: [obj, value], kwargs: [:])
                return
            }
            inst.attributes[name] = value
        case .classObject(let cls):
            cls.attributes[name] = value
        case .module(let mod):
            mod.attributes[name] = value
        default:
            throw PyRuntimeError.exception("AttributeError", "'\(obj.typeName)' object attribute '\(name)' cannot be set")
        }
    }

    func evalSubscript(_ obj: PyValue, key: PySubscriptKey, in scope: PyScope) throws -> PyValue {
        switch key {
        case .index(let idxExpr):
            let indexVal = try evalExpr(idxExpr, in: scope)
            return try getItem(obj, key: indexVal)
        case .slice(let s, let e, let st):
            let slice = try evalSlice(start: s, stop: e, step: st, in: scope)
            return try getSlice(obj, slice: slice)
        }
    }

    func getItem(_ obj: PyValue, key: PyValue) throws -> PyValue {
        if case .slice(let slice) = key {
            return try getSlice(obj, slice: slice)
        }
        switch obj {
        case .list(let l):
            let i = try normalizeIndex(key, count: l.items.count)
            return l.items[i]
        case .tuple(let t):
            let i = try normalizeIndex(key, count: t.count)
            return t[i]
        case .string(let s):
            let chars = Array(s)
            let i = try normalizeIndex(key, count: chars.count)
            return .string(String(chars[i]))
        case .bytes(let b):
            let i = try normalizeIndex(key, count: b.count)
            return .int(PyBigInt(Int(b[i])))
        case .range(let r):
            guard let raw = key.asInt, let val = r[raw] else {
                throw PyRuntimeError.exception("IndexError", "range object index out of range")
            }
            return .int(PyBigInt(val))
        case .dict(let d):
            guard let v = try d.get(key) else {
                throw PyRuntimeError.exception("KeyError", key.repr())
            }
            return v
        case .instance(let inst):
            if let getitem = inst.pyClass.lookupAttribute("__getitem__") {
                return try callBound(getitem, receiver: obj, args: [key], kwargs: [:])
            }
            throw PyRuntimeError.exception("TypeError", "'\(inst.pyClass.name)' object is not subscriptable")
        case .classObject:
            // Allow generic type annotation subscripts like `list[int]`, `dict[str, Any]` at runtime.
            return obj
        default:
            throw PyRuntimeError.exception("TypeError", "'\(obj.typeName)' object is not subscriptable")
        }
    }

    func getSlice(_ obj: PyValue, slice: PySlice) throws -> PyValue {
        if slice.step == 0 {
            throw PyRuntimeError.exception("ValueError", "slice step cannot be zero")
        }
        switch obj {
        case .list(let l):
            return .list(PyList(applySlice(l.items, slice: slice)))
        case .tuple(let t):
            return .tuple(applySlice(t, slice: slice))
        case .string(let s):
            return .string(String(applySlice(Array(s), slice: slice)))
        case .bytes(let b):
            return .bytes(applySlice(b, slice: slice))
        case .range(let r):
            // Slicing a range yields a range (O(1)), as in CPython; never materialize it.
            let (lo, hi, step) = slice.indices(length: r.count)
            let start = Int128(r.start) + Int128(lo) * Int128(r.step)
            let stop = Int128(r.start) + Int128(hi) * Int128(r.step)
            let newStep = Int128(r.step) * Int128(step)
            let bounds = Int128(Int.min)...Int128(Int.max)
            guard bounds.contains(start), bounds.contains(stop), bounds.contains(newStep) else {
                throw PyRuntimeError.exception("OverflowError", "range slice out of bounds")
            }
            return .range(PyRange(start: Int(start), stop: Int(stop), step: Int(newStep)))
        case .instance(let inst):
            if let getitem = inst.pyClass.lookupAttribute("__getitem__") {
                return try callBound(getitem, receiver: obj, args: [.slice(slice)], kwargs: [:])
            }
            throw PyRuntimeError.exception("TypeError", "'\(inst.pyClass.name)' object is not subscriptable")
        default:
            throw PyRuntimeError.exception("TypeError", "'\(obj.typeName)' object is not subscriptable")
        }
    }

    private func setSubscript(_ obj: PyValue, key: PySubscriptKey, value: PyValue, in scope: PyScope) throws {
        switch (obj, key) {
        case (.list(let l), .index(let idxExpr)):
            let idx = try normalizeIndex(evalExpr(idxExpr, in: scope), count: l.items.count)
            l.items[idx] = value
        case (.list(let l), .slice(let s, let e, let st)):
            let slice = try evalSlice(start: s, stop: e, step: st, in: scope)
            if slice.step == 0 { throw PyRuntimeError.exception("ValueError", "slice step cannot be zero") }
            let replacement = try collectIterable(value)
            let (lo, hi, step) = slice.indices(length: l.items.count)
            if step == 1 {
                guard l.items.count - (max(lo, hi) - lo) + replacement.count <= maxCollectionSize else {
                    throw PyRuntimeError.exception("MemoryError", "list too large")
                }
                l.items.replaceSubrange(lo..<max(lo, hi), with: replacement)
            } else {
                var indices: [Int] = []
                var cur = lo
                while (step > 0 && cur < hi) || (step < 0 && cur > hi) {
                    indices.append(cur); cur += step
                }
                guard indices.count == replacement.count else {
                    throw PyRuntimeError.exception("ValueError", "attempt to assign sequence of size \(replacement.count) to extended slice of size \(indices.count)")
                }
                for (i, v) in zip(indices, replacement) { l.items[i] = v }
            }
        case (.dict(let d), .index(let kExpr)):
            let k = try evalExpr(kExpr, in: scope)
            try d.set(k, to: value)
        case (.instance(let inst), .index(let kExpr)):
            let k = try evalExpr(kExpr, in: scope)
            if let setitem = inst.pyClass.lookupAttribute("__setitem__") {
                _ = try callBound(setitem, receiver: obj, args: [k, value], kwargs: [:])
            } else {
                throw PyRuntimeError.exception("TypeError", "'\(inst.pyClass.name)' object does not support item assignment")
            }
        default:
            throw PyRuntimeError.exception("TypeError", "'\(obj.typeName)' object does not support item assignment")
        }
    }

    private func evalSlice(start: PyExpr?, stop: PyExpr?, step: PyExpr?, in scope: PyScope) throws -> PySlice {
        func evalOptInt(_ e: PyExpr?) throws -> Int? {
            guard let e else { return nil }
            let val = try evalExpr(e, in: scope)
            if case .none = val { return nil }
            guard let i = val.asInt else {
                throw PyRuntimeError.exception("TypeError", "slice indices must be integers or None")
            }
            return i
        }
        return PySlice(start: try evalOptInt(start), stop: try evalOptInt(stop), step: try evalOptInt(step))
    }

    func applySlice<T>(_ array: [T], slice: PySlice) -> [T] {
        let (lo, hi, step) = slice.indices(length: array.count)
        var out: [T] = []
        var i = lo
        if step > 0 {
            while i < hi { out.append(array[i]); i += step }
        } else {
            while i > hi { out.append(array[i]); i += step }
        }
        return out
    }

    func normalizeIndex(_ key: PyValue, count: Int) throws -> Int {
        guard let raw = key.asInt else {
            throw PyRuntimeError.exception("TypeError", "indices must be integers, not '\(key.typeName)'")
        }
        let idx = raw < 0 ? raw + count : raw
        guard idx >= 0 && idx < count else {
            throw PyRuntimeError.exception("IndexError", "index out of range")
        }
        return idx
    }

    // MARK: - Unary, Binary & Comparison Operators

    func evalUnaryOp(_ op: String, value: PyValue) throws -> PyValue {
        switch op {
        case "not":
            return .bool(!(try truthy(value)))
        case "-":
            if case .instance(let inst) = value, let fn = inst.pyClass.lookupAttribute("__neg__") {
                return try callBound(fn, receiver: value, args: [], kwargs: [:])
            }
            if let n = value.asBigInt { return .int(-n) }
            if case .float(let f) = value { return .float(-f) }
            if case .complex(let c) = value { return .complex(PyComplex(real: -c.real, imag: -c.imag)) }
        case "+":
            if case .instance(let inst) = value, let fn = inst.pyClass.lookupAttribute("__pos__") {
                return try callBound(fn, receiver: value, args: [], kwargs: [:])
            }
            if let n = value.asBigInt { return .int(n) }
            if case .float(let f) = value { return .float(f) }
            if case .complex(let c) = value { return .complex(c) }
        case "~":
            if let n = value.asBigInt { return .int(~n) }
        default: break
        }
        throw PyRuntimeError.exception("TypeError", "bad operand type for unary \(op): '\(value.typeName)'")
    }

    func evalBinaryOp(_ op: String, lhs: PyValue, rhs: PyValue) throws -> PyValue {
        // Instance dunder hooks
        if case .instance(let inst) = lhs, let dunder = Self.binaryDunder(op),
           let method = inst.pyClass.lookupAttribute(dunder) {
            let res = try callBound(method, receiver: lhs, args: [rhs], kwargs: [:])
            if case .string("__NotImplemented__") = res { /* fall through */ } else { return res }
        }
        if case .instance(let inst) = rhs, let rdunder = Self.reverseBinaryDunder(op),
           let method = inst.pyClass.lookupAttribute(rdunder) {
            let res = try callBound(method, receiver: rhs, args: [lhs], kwargs: [:])
            if case .string("__NotImplemented__") = res { /* fall through */ } else { return res }
        }

        // Complex arithmetic
        if case .complex = lhs, let a = lhs.asComplex, let b = rhs.asComplex {
            return try evalComplexOp(op, a, b)
        }
        if case .complex = rhs, let a = lhs.asComplex, let b = rhs.asComplex {
            return try evalComplexOp(op, a, b)
        }

        // Integer / Float arithmetic
        if let a = lhs.asBigInt, let b = rhs.asBigInt {
            switch op {
            case "+": return .int(a + b)
            case "-": return .int(a - b)
            case "*":
                guard a.bitLength + b.bitLength <= PyBigInt.maxBitLength else {
                    throw PyRuntimeError.exception("OverflowError", "integer result too large for the sandbox")
                }
                return .int(a * b)
            case "/":
                if b.isZero { throw PyRuntimeError.exception("ZeroDivisionError", "division by zero") }
                return .float(a.doubleValue / b.doubleValue)
            case "//":
                if b.isZero { throw PyRuntimeError.exception("ZeroDivisionError", "integer division or modulo by zero") }
                return .int(a / b)
            case "%":
                if b.isZero { throw PyRuntimeError.exception("ZeroDivisionError", "integer division or modulo by zero") }
                return .int(a % b)
            case "**":
                if b.isNegative {
                    if a.isZero { throw PyRuntimeError.exception("ZeroDivisionError", "0.0 cannot be raised to a negative power") }
                    return .float(Foundation.pow(a.doubleValue, b.doubleValue))
                }
                do { return .int(try a.raised(to: b)) }
                catch { throw PyRuntimeError.exception("OverflowError", "exponent too large") }
            case "&": return .int(a & b)
            case "|": return .int(a | b)
            case "^": return .int(a ^ b)
            case "<<":
                guard let s = b.intValue, s >= 0 else { throw PyRuntimeError.exception("ValueError", "negative shift count") }
                guard s <= PyBigInt.maxBitLength, a.bitLength <= PyBigInt.maxBitLength - s else { throw PyRuntimeError.exception("OverflowError", "shift count too large") }
                return .int(a << s)
            case ">>":
                guard let s = b.intValue, s >= 0 else { throw PyRuntimeError.exception("ValueError", "negative shift count") }
                return .int(a >> s)
            default: break
            }
        }

        if let a = lhs.asDouble, let b = rhs.asDouble {
            switch op {
            case "+": return .float(a + b)
            case "-": return .float(a - b)
            case "*": return .float(a * b)
            case "/":
                if b == 0 { throw PyRuntimeError.exception("ZeroDivisionError", "float division by zero") }
                return .float(a / b)
            case "//":
                if b == 0 { throw PyRuntimeError.exception("ZeroDivisionError", "float floor division by zero") }
                return .float(Foundation.floor(a / b))
            case "%":
                if b == 0 { throw PyRuntimeError.exception("ZeroDivisionError", "float modulo") }
                let q = Foundation.floor(a / b)
                return .float(a - q * b)
            case "**":
                if a == 0 && b < 0 { throw PyRuntimeError.exception("ZeroDivisionError", "0.0 cannot be raised to a negative power") }
                if a < 0 && b != b.rounded(.towardZero) {
                    // Negative base to fractional power yields complex in Python 3!
                    let r = Foundation.pow(abs(a), b)
                    let theta = Double.pi * b
                    return .complex(PyComplex(real: r * cos(theta), imag: r * sin(theta)))
                }
                return .float(Foundation.pow(a, b))
            default: break
            }
        }

        // String, bytes, list, tuple, set, dict operators
        switch (op, lhs, rhs) {
        case ("+", .string(let a), .string(let b)):
            guard a.utf8.count + b.utf8.count <= Self.maxStringBytes else { throw PyRuntimeError.exception("MemoryError", "string too large") }
            return .string(a + b)
        case ("*", .string(let s), _ ) where rhs.asInt != nil:
            let n = max(0, rhs.asInt!)
            guard n == 0 || s.utf8.count <= Self.maxStringBytes / n else { throw PyRuntimeError.exception("MemoryError", "repeated string too large") }
            return .string(String(repeating: s, count: n))
        case ("*", _, .string(let s)) where lhs.asInt != nil:
            let n = max(0, lhs.asInt!)
            guard n == 0 || s.utf8.count <= Self.maxStringBytes / n else { throw PyRuntimeError.exception("MemoryError", "repeated string too large") }
            return .string(String(repeating: s, count: n))
        case ("%", .string(let fmt), _):
            return .string(try formatPercent(fmt, arg: rhs))
        case ("+", .bytes(let a), .bytes(let b)):
            guard a.count + b.count <= Self.maxStringBytes else { throw PyRuntimeError.exception("MemoryError", "bytes too large") }
            return .bytes(a + b)
        case ("+", .list(let a), .list(let b)):
            guard a.items.count + b.items.count <= maxCollectionSize else { throw PyRuntimeError.exception("MemoryError", "list too large") }
            return .list(PyList(a.items + b.items))
        case ("*", .list(let a), _) where rhs.asInt != nil:
            let n = max(0, rhs.asInt!)
            guard n == 0 || a.items.count <= maxCollectionSize / n else { throw PyRuntimeError.exception("MemoryError", "list too large") }
            return .list(PyList((0..<n).flatMap { _ in a.items }))
        case ("*", _, .list(let a)) where lhs.asInt != nil:
            let n = max(0, lhs.asInt!)
            guard n == 0 || a.items.count <= maxCollectionSize / n else { throw PyRuntimeError.exception("MemoryError", "list too large") }
            return .list(PyList((0..<n).flatMap { _ in a.items }))
        case ("+", .tuple(let a), .tuple(let b)):
            guard a.count + b.count <= maxCollectionSize else { throw PyRuntimeError.exception("MemoryError", "tuple too large") }
            return .tuple(a + b)
        case ("*", .tuple(let a), _) where rhs.asInt != nil:
            let n = max(0, rhs.asInt!)
            guard n == 0 || a.count <= maxCollectionSize / n else { throw PyRuntimeError.exception("MemoryError", "tuple too large") }
            return .tuple((0..<n).flatMap { _ in a })
        case ("*", _, .tuple(let a)) where lhs.asInt != nil:
            let n = max(0, lhs.asInt!)
            guard n == 0 || a.count <= maxCollectionSize / n else { throw PyRuntimeError.exception("MemoryError", "tuple too large") }
            return .tuple((0..<n).flatMap { _ in a })
        case ("|", .dict(let a), .dict(let b)):
            let merged = a.copy()
            for entry in b.allEntries { try merged.set(entry.key, to: entry.value) }
            return .dict(merged)
        case ("|", .set(let a), .set(let b)):
            let s = try PySet(a.elements, frozen: a.isFrozen)
            for e in b.elements { try s.add(e) }
            return .set(s)
        case ("&", .set(let a), .set(let b)):
            let s = try PySet([], frozen: a.isFrozen)
            for e in a.elements where try b.contains(e) { try s.add(e) }
            return .set(s)
        case ("-", .set(let a), .set(let b)):
            let s = try PySet([], frozen: a.isFrozen)
            for e in a.elements where try !b.contains(e) { try s.add(e) }
            return .set(s)
        case ("^", .set(let a), .set(let b)):
            let s = try PySet([], frozen: a.isFrozen)
            for e in a.elements where try !b.contains(e) { try s.add(e) }
            for e in b.elements where try !a.contains(e) { try s.add(e) }
            return .set(s)
        default:
            throw PyRuntimeError.exception("TypeError", "unsupported operand type(s) for \(op): '\(lhs.typeName)' and '\(rhs.typeName)'")
        }
    }

    private func evalComplexOp(_ op: String, _ a: PyComplex, _ b: PyComplex) throws -> PyValue {
        switch op {
        case "+": return .complex(PyComplex(real: a.real + b.real, imag: a.imag + b.imag))
        case "-": return .complex(PyComplex(real: a.real - b.real, imag: a.imag - b.imag))
        case "*":
            return .complex(PyComplex(
                real: a.real * b.real - a.imag * b.imag,
                imag: a.real * b.imag + a.imag * b.real
            ))
        case "/":
            let denom = b.real * b.real + b.imag * b.imag
            guard denom != 0 else { throw PyRuntimeError.exception("ZeroDivisionError", "complex division by zero") }
            return .complex(PyComplex(
                real: (a.real * b.real + a.imag * b.imag) / denom,
                imag: (a.imag * b.real - a.real * b.imag) / denom
            ))
        case "**":
            if a.real == 0 && a.imag == 0 {
                if b.real == 0 && b.imag == 0 { return .complex(PyComplex(real: 1, imag: 0)) }
                if b.real < 0 || b.imag != 0 { throw PyRuntimeError.exception("ZeroDivisionError", "0.0 to a negative or complex power") }
                return .complex(PyComplex(real: 0, imag: 0))
            }
            let r = hypot(a.real, a.imag)
            let theta = atan2(a.imag, a.real)
            let lnR = log(r)
            let mag = exp(b.real * lnR - b.imag * theta)
            let angle = b.imag * lnR + b.real * theta
            return .complex(PyComplex(real: mag * cos(angle), imag: mag * sin(angle)))
        default:
            throw PyRuntimeError.exception("TypeError", "unsupported operand type(s) for \(op): 'complex'")
        }
    }

    private static func binaryDunder(_ op: String) -> String? {
        switch op {
        case "+": "__add__"; case "-": "__sub__"; case "*": "__mul__"
        case "/": "__truediv__"; case "//": "__floordiv__"; case "%": "__mod__"
        case "**": "__pow__"; case "&": "__and__"; case "|": "__or__"; case "^": "__xor__"
        case "@": "__matmul__"
        default: nil
        }
    }

    private static func reverseBinaryDunder(_ op: String) -> String? {
        switch op {
        case "+": "__radd__"; case "-": "__rsub__"; case "*": "__rmul__"
        case "/": "__rtruediv__"; case "//": "__rfloordiv__"; case "%": "__rmod__"
        case "**": "__rpow__"
        default: nil
        }
    }

    func evalCompareOp(_ op: String, lhs: PyValue, rhs: PyValue) throws -> Bool {
        switch op {
        case "is": return isIdentical(lhs, rhs)
        case "is not": return !isIdentical(lhs, rhs)
        case "in": return try containsValue(rhs, item: lhs)
        case "not in": return !(try containsValue(rhs, item: lhs))
        case "==": return try valuesEqual(lhs, rhs)
        case "!=": return !(try valuesEqual(lhs, rhs))
        case "<": return try compareOrder(lhs, rhs) < 0
        case "<=": return try compareOrder(lhs, rhs) <= 0
        case ">": return try compareOrder(lhs, rhs) > 0
        case ">=": return try compareOrder(lhs, rhs) >= 0
        default:
            throw PyRuntimeError.exception("RuntimeError", "unknown comparison operator '\(op)'")
        }
    }

    func isIdentical(_ a: PyValue, _ b: PyValue) -> Bool {
        switch (a, b) {
        case (.none, .none): true
        case (.bool(let x), .bool(let y)): x == y
        case (.list(let x), .list(let y)): x === y
        case (.dict(let x), .dict(let y)): x === y
        case (.set(let x), .set(let y)): x === y
        case (.instance(let x), .instance(let y)): x === y
        case (.classObject(let x), .classObject(let y)): x === y
        case (.function(let x), .function(let y)): x === y
        case (.module(let x), .module(let y)): x === y
        default: false
        }
    }

    /// Depth of nested container comparisons; bounds recursion through deeply nested or
    /// self-referencing structures (CPython raises RecursionError in the same cases).
    private var containerRecursion = 0

    private func enterContainerRecursion() throws {
        containerRecursion += 1
        if containerRecursion > 1_000 {
            containerRecursion -= 1
            throw PyRuntimeError.exception("RecursionError", "maximum recursion depth exceeded in comparison")
        }
    }

    func valuesEqual(_ a: PyValue, _ b: PyValue) throws -> Bool {
        try enterContainerRecursion()
        defer { containerRecursion -= 1 }
        if case .instance(let inst) = a, let eq = inst.pyClass.lookupAttribute("__eq__") {
            return try truthy(callBound(eq, receiver: a, args: [b], kwargs: [:]))
        }
        if case .instance(let inst) = b, let eq = inst.pyClass.lookupAttribute("__eq__") {
            return try truthy(callBound(eq, receiver: b, args: [a], kwargs: [:]))
        }
        switch (a, b) {
        case (.none, .none): return true
        case (.ellipsis, .ellipsis): return true
        case (.string(let x), .string(let y)): return x == y
        case (.bytes(let x), .bytes(let y)): return x == y
        case (.list(let x), .list(let y)):
            if x === y { return true }
            guard x.items.count == y.items.count else { return false }
            for (xi, yi) in zip(x.items, y.items) where !(try valuesEqual(xi, yi)) { return false }
            return true
        case (.tuple(let x), .tuple(let y)):
            guard x.count == y.count else { return false }
            for (xi, yi) in zip(x, y) where !(try valuesEqual(xi, yi)) { return false }
            return true
        case (.dict(let x), .dict(let y)):
            if x === y { return true }
            guard x.count == y.count else { return false }
            for entry in x.allEntries {
                guard let other = try y.get(entry.key), try valuesEqual(entry.value, other) else { return false }
            }
            return true
        case (.set(let x), .set(let y)):
            guard x.count == y.count else { return false }
            for e in x.elements where !(try y.contains(e)) { return false }
            return true
        case (.range(let x), .range(let y)):
            return x == y
        case (.slice(let x), .slice(let y)):
            return x == y
        default:
            if let xi = a.asBigInt, let yi = b.asBigInt { return xi == yi }
            if let xf = a.asDouble, let yf = b.asDouble { return xf == yf }
            if let xc = a.asComplex, let yc = b.asComplex { return xc == yc }
            return isIdentical(a, b)
        }
    }

    func compareOrder(_ a: PyValue, _ b: PyValue) throws -> Int {
        try enterContainerRecursion()
        defer { containerRecursion -= 1 }
        if case .instance(let inst) = a {
            if let lt = inst.pyClass.lookupAttribute("__lt__"),
               let eq = inst.pyClass.lookupAttribute("__eq__") {
                if try truthy(callBound(eq, receiver: a, args: [b], kwargs: [:])) { return 0 }
                return (try truthy(callBound(lt, receiver: a, args: [b], kwargs: [:]))) ? -1 : 1
            }
        }
        if let xi = a.asBigInt, let yi = b.asBigInt {
            return xi < yi ? -1 : (xi > yi ? 1 : 0)
        }
        if let xf = a.asDouble, let yf = b.asDouble {
            return xf < yf ? -1 : (xf > yf ? 1 : 0)
        }
        switch (a, b) {
        case (.string(let x), .string(let y)):
            return x < y ? -1 : (x > y ? 1 : 0)
        case (.bytes(let x), .bytes(let y)):
            for (xb, yb) in zip(x, y) {
                if xb != yb { return xb < yb ? -1 : 1 }
            }
            return x.count < y.count ? -1 : (x.count > y.count ? 1 : 0)
        case (.list(let x), .list(let y)):
            return try compareSequences(x.items, y.items)
        case (.tuple(let x), .tuple(let y)):
            return try compareSequences(x, y)
        case (.set(let x), .set(let y)):
            let sub = try x.elements.allSatisfy { try y.contains($0) }
            let sup = try y.elements.allSatisfy { try x.contains($0) }
            if sub && sup { return 0 }
            if sub { return -1 }
            if sup { return 1 }
            throw PyRuntimeError.exception("TypeError", "sets are not comparable")
        default:
            throw PyRuntimeError.exception("TypeError", "'<' not supported between instances of '\(a.typeName)' and '\(b.typeName)'")
        }
    }

    private func compareSequences(_ a: [PyValue], _ b: [PyValue]) throws -> Int {
        for (x, y) in zip(a, b) {
            let c = try compareOrder(x, y)
            if c != 0 { return c }
        }
        return a.count < b.count ? -1 : (a.count > b.count ? 1 : 0)
    }

    func containsValue(_ container: PyValue, item: PyValue) throws -> Bool {
        switch container {
        case .string(let s):
            guard case .string(let sub) = item else {
                throw PyRuntimeError.exception("TypeError", "'in <string>' requires string as left operand")
            }
            return s.contains(sub)
        case .list(let l):
            for x in l.items where try valuesEqual(x, item) { return true }
            return false
        case .tuple(let t):
            for x in t where try valuesEqual(x, item) { return true }
            return false
        case .dict(let d):
            return try d.contains(item)
        case .set(let s):
            return try s.contains(item)
        case .range(let r):
            guard let i = item.asInt else { return false }
            return r.contains(i)
        case .bytes(let b):
            if let i = item.asInt { return i >= 0 && i <= 255 && b.contains(UInt8(i)) }
            if case .bytes(let sub) = item { return Data(b).range(of: Data(sub)) != nil }
            return false
        case .instance(let inst):
            if let c = inst.pyClass.lookupAttribute("__contains__") {
                return try truthy(callBound(c, receiver: container, args: [item], kwargs: [:]))
            }
            let iter = try makeIterator(container)
            while let el = try iter.next(in: self) {
                if try valuesEqual(el, item) { return true }
            }
            return false
        default:
            let iter = try makeIterator(container)
            while let el = try iter.next(in: self) {
                if try valuesEqual(el, item) { return true }
            }
            return false
        }
    }

    // MARK: - Protocol helpers (truthy, len, iter, str, repr)

    func truthy(_ val: PyValue) throws -> Bool {
        if case .instance(let inst) = val {
            if let b = inst.pyClass.lookupAttribute("__bool__") {
                return (try callBound(b, receiver: val, args: [], kwargs: [:])).isTruthy
            }
            if let l = inst.pyClass.lookupAttribute("__len__") {
                return (try callBound(l, receiver: val, args: [], kwargs: [:])).asInt ?? 1 != 0
            }
            return true
        }
        return val.isTruthy
    }

    func lengthOf(_ val: PyValue) throws -> Int {
        switch val {
        case .string(let s): return s.count
        case .bytes(let b): return b.count
        case .list(let l): return l.items.count
        case .tuple(let t): return t.count
        case .dict(let d): return d.count
        case .set(let s): return s.count
        case .range(let r): return r.count
        case .instance(let inst):
            if let fn = inst.pyClass.lookupAttribute("__len__") {
                let res = try callBound(fn, receiver: val, args: [], kwargs: [:])
                guard let n = res.asInt, n >= 0 else {
                    throw PyRuntimeError.exception("ValueError", "__len__() should return >= 0")
                }
                return n
            }
            throw PyRuntimeError.exception("TypeError", "object of type '\(inst.pyClass.name)' has no len()")
        default:
            throw PyRuntimeError.exception("TypeError", "object of type '\(val.typeName)' has no len()")
        }
    }

    func strValue(_ val: PyValue) throws -> String {
        if case .instance(let inst) = val {
            if let fn = inst.pyClass.lookupAttribute("__str__") ?? inst.pyClass.lookupAttribute("__repr__") {
                let res = try callBound(fn, receiver: val, args: [], kwargs: [:])
                if case .string(let s) = res { return s }
            }
        }
        return val.str()
    }

    func reprValue(_ val: PyValue) throws -> String {
        if case .instance(let inst) = val {
            if let fn = inst.pyClass.lookupAttribute("__repr__") {
                let res = try callBound(fn, receiver: val, args: [], kwargs: [:])
                if case .string(let s) = res { return s }
            }
        }
        return val.repr()
    }

    func makeIterator(_ val: PyValue) throws -> PyIterator {
        switch val {
        case .iterator(let it): return it
        case .list(let l):
            var i = 0
            return PyIterator { _ in
                guard i < l.items.count else { return nil }
                defer { i += 1 }
                return l.items[i]
            }
        case .tuple(let t): return PyIterator(array: t)
        case .string(let s): return PyIterator(array: s.map { .string(String($0)) })
        case .bytes(let b): return PyIterator(array: b.map { .int(PyBigInt(Int($0))) })
        case .dict(let d): return PyIterator(array: d.allEntries.map(\.key))
        case .set(let s): return PyIterator(array: s.elements)
        case .range(let r):
            var cur = r.start
            var done = false
            return PyIterator { _ in
                if !done, r.step > 0 ? cur < r.stop : cur > r.stop {
                    let v = cur
                    let (next, overflow) = cur.addingReportingOverflow(r.step)
                    if overflow { done = true } else { cur = next }
                    return .int(PyBigInt(v))
                }
                return nil
            }
        case .instance(let inst):
            if let iterFn = inst.pyClass.lookupAttribute("__iter__") {
                let it = try callBound(iterFn, receiver: val, args: [], kwargs: [:])
                if case .iterator(let nativeIt) = it { return nativeIt }
                return PyIterator { rt in
                    do {
                        let nextFn = try rt.getAttribute(it, name: "__next__")
                        return try rt.callValue(nextFn, args: [], kwargs: [:])
                    } catch let err as PyRuntimeError {
                        if err.exceptionValue.typeName == "StopIteration" { return nil }
                        throw err
                    }
                }
            }
            if let getitem = inst.pyClass.lookupAttribute("__getitem__") {
                var idx = 0
                return PyIterator { rt in
                    do {
                        let v = try rt.callBound(getitem, receiver: val, args: [.int(PyBigInt(idx))], kwargs: [:])
                        idx += 1
                        return v
                    } catch let err as PyRuntimeError {
                        if err.exceptionValue.typeName == "IndexError" { return nil }
                        throw err
                    }
                }
            }
            throw PyRuntimeError.exception("TypeError", "'\(inst.pyClass.name)' object is not iterable")
        default:
            throw PyRuntimeError.exception("TypeError", "'\(val.typeName)' object is not iterable")
        }
    }

    func collectIterable(_ val: PyValue) throws -> [PyValue] {
        switch val {
        case .list(let l): return l.items
        case .tuple(let t): return t
        default:
            let it = try makeIterator(val)
            var out: [PyValue] = []
            while let item = try it.next(in: self) {
                try tick()
                guard out.count < maxCollectionSize else {
                    throw PyRuntimeError.exception("MemoryError", "iterable size limit exceeded")
                }
                out.append(item)
            }
            return out
        }
    }

    func extractDictPairs(_ val: PyValue) throws -> [(PyValue, PyValue)] {
        if case .dict(let d) = val {
            return d.allEntries.map { ($0.key, $0.value) }
        }
        if case .instance(let inst) = val, let itemsFn = inst.pyClass.lookupAttribute("items") {
            let items = try collectIterable(callBound(itemsFn, receiver: val, args: [], kwargs: [:]))
            var pairs: [(PyValue, PyValue)] = []
            for item in items {
                let pair = try collectIterable(item)
                guard pair.count == 2 else { throw PyRuntimeError.exception("ValueError", "dictionary update sequence element must have length 2") }
                pairs.append((pair[0], pair[1]))
            }
            return pairs
        }
        throw PyRuntimeError.exception("TypeError", "'\(val.typeName)' object is not a mapping")
    }

    func isExceptionClass(_ cls: PyClass) -> Bool {
        guard let base = exceptionClasses["BaseException"] else { return false }
        return cls.isSubclass(of: base)
    }

    private func exceptionMatches(_ exc: PyExceptionValue, typeExpr: PyExpr?, in scope: PyScope) throws -> Bool {
        guard let typeExpr else { return true }
        let target = try evalExpr(typeExpr, in: scope)
        let excClass = exceptionClasses[exc.typeName]
        func matchesSingle(_ val: PyValue) -> Bool {
            guard case .classObject(let cls) = val else { return false }
            if cls.name == exc.typeName { return true }
            if let excClass { return excClass.isSubclass(of: cls) }
            return cls.name == "Exception" || cls.name == "BaseException"
        }
        if case .tuple(let items) = target {
            return items.contains(where: matchesSingle)
        }
        return matchesSingle(target)
    }

    private func formatPercent(_ format: String, arg: PyValue) throws -> String {
        let values: [PyValue] = if case .tuple(let t) = arg { t } else { [arg] }
        let chars = Array(format)
        var i = 0
        var argIdx = 0
        var out = ""
        while i < chars.count {
            if chars[i] == "%", i + 1 < chars.count {
                i += 1
                if chars[i] == "%" { out.append("%"); i += 1; continue }
                var spec = ""
                while i < chars.count && !["s", "r", "d", "i", "f", "F", "e", "E", "g", "G", "x", "X", "o", "c"].contains(chars[i]) {
                    spec.append(chars[i]); i += 1
                }
                guard i < chars.count else { break }
                let conv = chars[i]; i += 1
                guard argIdx < values.count else {
                    throw PyRuntimeError.exception("TypeError", "not enough arguments for format string")
                }
                let val = values[argIdx]; argIdx += 1
                if conv == "r" {
                    out += try reprValue(val)
                } else {
                    let mapped = conv == "i" ? "d" : String(conv)
                    out += try PyFormat.format(val, spec: spec + mapped)
                }
            } else {
                out.append(chars[i]); i += 1
            }
        }
        return out
    }
}
