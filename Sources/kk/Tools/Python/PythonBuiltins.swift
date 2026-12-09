import Foundation

extension PythonRuntime {
    func setupBuiltins() {
        setupExceptions()
        setupBuiltinTypes()
        setupBuiltinFunctions()
    }

    private func setupExceptions() {
        let base = PyClass(name: "BaseException")
        let exc = PyClass(name: "Exception", bases: [base])
        let arithmetic = PyClass(name: "ArithmeticError", bases: [exc])
        let lookup = PyClass(name: "LookupError", bases: [exc])
        let importErr = PyClass(name: "ImportError", bases: [exc])
        let osErr = PyClass(name: "OSError", bases: [exc])
        let runtimeErr = PyClass(name: "RuntimeError", bases: [exc])
        let valueErr = PyClass(name: "ValueError", bases: [exc])

        let all: [PyClass] = [
            base, exc, arithmetic, lookup, importErr, osErr, runtimeErr, valueErr,
            PyClass(name: "KeyboardInterrupt", bases: [base]),
            PyClass(name: "SystemExit", bases: [base]),
            PyClass(name: "StopIteration", bases: [exc]),
            PyClass(name: "ZeroDivisionError", bases: [arithmetic]),
            PyClass(name: "OverflowError", bases: [arithmetic]),
            PyClass(name: "FloatingPointError", bases: [arithmetic]),
            PyClass(name: "IndexError", bases: [lookup]),
            PyClass(name: "KeyError", bases: [lookup]),
            PyClass(name: "TypeError", bases: [exc]),
            PyClass(name: "AttributeError", bases: [exc]),
            PyClass(name: "NameError", bases: [exc]),
            PyClass(name: "UnboundLocalError", bases: [exc]),
            PyClass(name: "RecursionError", bases: [runtimeErr]),
            PyClass(name: "NotImplementedError", bases: [runtimeErr]),
            PyClass(name: "AssertionError", bases: [exc]),
            PyClass(name: "ModuleNotFoundError", bases: [importErr]),
            PyClass(name: "SyntaxError", bases: [exc]),
            PyClass(name: "MemoryError", bases: [exc]),
            PyClass(name: "TimeoutError", bases: [osErr]),
            PyClass(name: "FileNotFoundError", bases: [osErr]),
            PyClass(name: "PermissionError", bases: [osErr]),
            PyClass(name: "UnicodeError", bases: [valueErr]),
            PyClass(name: "UnicodeDecodeError", bases: [valueErr]),
            PyClass(name: "UnicodeEncodeError", bases: [valueErr])
        ]
        for cls in all {
            exceptionClasses[cls.name] = cls
            builtins[cls.name] = .classObject(cls)
        }
    }

    private func setupBuiltinTypes() {
        let objClass = PyClass(name: "object")
        builtins["object"] = .classObject(objClass)
        builtins["NotImplemented"] = .string("__NotImplemented__")

        let intClass = PyClass(name: "int", bases: [objClass]) { rt, args, kwargs in
            if args.isEmpty { return .int(.zero) }
            let baseVal = (args.count >= 2 ? (try args.arg(1)) : kwargs["base"])
            if let baseVal {
                guard let base = baseVal.asInt, base == 0 || (2...36).contains(base) else {
                    throw PyRuntimeError.exception("ValueError", "int() base must be >= 2 and <= 36, or 0")
                }
                guard case .string(let s) = (try args.arg(0)) else {
                    throw PyRuntimeError.exception("TypeError", "int() can't convert non-string with explicit base")
                }
                var trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                var effectiveBase = base
                var neg = false
                if trimmed.hasPrefix("-") { neg = true; trimmed.removeFirst() }
                else if trimmed.hasPrefix("+") { trimmed.removeFirst() }
                if effectiveBase == 0 {
                    if trimmed.lowercased().hasPrefix("0x") { effectiveBase = 16; trimmed.removeFirst(2) }
                    else if trimmed.lowercased().hasPrefix("0o") { effectiveBase = 8; trimmed.removeFirst(2) }
                    else if trimmed.lowercased().hasPrefix("0b") { effectiveBase = 2; trimmed.removeFirst(2) }
                    else { effectiveBase = 10 }
                } else if effectiveBase == 16 && trimmed.lowercased().hasPrefix("0x") {
                    trimmed.removeFirst(2)
                } else if effectiveBase == 8 && trimmed.lowercased().hasPrefix("0o") {
                    trimmed.removeFirst(2)
                } else if effectiveBase == 2 && trimmed.lowercased().hasPrefix("0b") {
                    trimmed.removeFirst(2)
                }
                guard let big = PyBigInt(trimmed, radix: effectiveBase) else {
                    throw PyRuntimeError.exception("ValueError", "invalid literal for int() with base \(effectiveBase): '\(s)'")
                }
                return .int(neg ? -big : big)
            }
            switch (try args.arg(0)) {
            case .int(let n): return .int(n)
            case .bool(let b): return .int(b ? .one : .zero)
            case .float(let f):
                guard let big = PyBigInt.fromDoubleTruncating(f) else {
                    throw PyRuntimeError.exception("OverflowError", "cannot convert float infinity/NaN to integer")
                }
                return .int(big)
            case .string(let s):
                guard let big = PyBigInt(s, radix: 10) else {
                    throw PyRuntimeError.exception("ValueError", "invalid literal for int() with base 10: '\(s)'")
                }
                return .int(big)
            case .instance(let inst):
                if let fn = inst.pyClass.lookupAttribute("__int__") {
                    return try rt.callBound(fn, receiver: (try args.arg(0)), args: [], kwargs: [:])
                }
                throw PyRuntimeError.exception("TypeError", "int() argument must be a string or a real number, not '\(inst.pyClass.name)'")
            default:
                throw PyRuntimeError.exception("TypeError", "int() argument must be a string or a real number, not '\((try args.arg(0)).typeName)'")
            }
        }
        intClass.attributes["from_bytes"] = .nativeFunction(PyNativeFunction(name: "int.from_bytes") { _, args, kwargs in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "from_bytes() missing bytes argument") }
            guard case .bytes(let b) = first else { throw PyRuntimeError.exception("TypeError", "expected bytes") }
            let byteorder = (args.count > 1 ? (try args.arg(1)) : kwargs["byteorder"])?.str() ?? "big"
            let signed = (kwargs["signed"]?.isTruthy) ?? false
            let ordered = byteorder == "little" ? Array(b.reversed()) : b
            var acc = PyBigInt.zero
            for byte in ordered { acc = (acc << 8) + PyBigInt(Int(byte)) }
            if signed, let top = ordered.first, (top & 0x80) != 0 {
                acc = acc - (PyBigInt.one << (ordered.count * 8))
            }
            return .int(acc)
        })
        builtins["int"] = .classObject(intClass)

        let floatClass = PyClass(name: "float", bases: [objClass]) { rt, args, _ in
            if args.isEmpty { return .float(0.0) }
            switch (try args.arg(0)) {
            case .float(let f): return .float(f)
            case .int(let n): return .float(n.doubleValue)
            case .bool(let b): return .float(b ? 1.0 : 0.0)
            case .string(let s):
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "_", with: "")
                if t == "inf" || t == "+inf" || t == "infinity" || t == "+infinity" { return .float(.infinity) }
                if t == "-inf" || t == "-infinity" { return .float(-.infinity) }
                if t == "nan" || t == "+nan" || t == "-nan" { return .float(.nan) }
                guard let f = Double(t) else {
                    throw PyRuntimeError.exception("ValueError", "could not convert string to float: '\(s)'")
                }
                return .float(f)
            case .instance(let inst):
                if let fn = inst.pyClass.lookupAttribute("__float__") {
                    return try rt.callBound(fn, receiver: (try args.arg(0)), args: [], kwargs: [:])
                }
                throw PyRuntimeError.exception("TypeError", "float() argument must be a string or a real number")
            default:
                throw PyRuntimeError.exception("TypeError", "float() argument must be a string or a real number, not '\((try args.arg(0)).typeName)'")
            }
        }
        builtins["float"] = .classObject(floatClass)

        let complexClass = PyClass(name: "complex", bases: [objClass]) { _, args, kwargs in
            let realArg = args.first ?? kwargs["real"]
            let imagArg = (args.count > 1 ? (try args.arg(1)) : kwargs["imag"])
            if realArg == nil && imagArg == nil { return .complex(PyComplex(real: 0, imag: 0)) }
            if case .string(let s) = realArg, imagArg == nil {
                let t = s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
                if t.hasSuffix("j") || t.hasSuffix("J") {
                    let body = String(t.dropLast())
                    if let im = Double(body) { return .complex(PyComplex(real: 0, imag: im)) }
                }
                if let re = Double(t) { return .complex(PyComplex(real: re, imag: 0)) }
                throw PyRuntimeError.exception("ValueError", "complex() arg is a malformed string")
            }
            let r = realArg?.asComplex ?? PyComplex(real: 0, imag: 0)
            let im = imagArg?.asComplex ?? PyComplex(real: 0, imag: 0)
            return .complex(PyComplex(real: r.real - im.imag, imag: r.imag + im.real))
        }
        builtins["complex"] = .classObject(complexClass)

        let boolClass = PyClass(name: "bool", bases: [intClass]) { rt, args, _ in
            guard let first = args.first else { return .bool(false) }
            return .bool(try rt.truthy(first))
        }
        builtins["bool"] = .classObject(boolClass)

        let strClass = PyClass(name: "str", bases: [objClass]) { rt, args, _ in
            guard let first = args.first else { return .string("") }
            if case .bytes(let b) = first {
                return .string(String(decoding: b, as: UTF8.self))
            }
            return .string(try rt.strValue(first))
        }
        builtins["str"] = .classObject(strClass)

        let bytesClass = PyClass(name: "bytes", bases: [objClass]) { rt, args, _ in
            guard let first = args.first else { return .bytes([]) }
            switch first {
            case .bytes(let b): return .bytes(b)
            case .int(let n):
                guard let count = n.intValue, count >= 0, count <= rt.maxCollectionSize else {
                    throw PyRuntimeError.exception("ValueError", "invalid bytes length")
                }
                return .bytes([UInt8](repeating: 0, count: count))
            case .string(let s):
                return .bytes(Array(s.utf8))
            default:
                let items = try rt.collectIterable(first)
                var out: [UInt8] = []
                for item in items {
                    guard let i = item.asInt, (0...255).contains(i) else {
                        throw PyRuntimeError.exception("ValueError", "bytes must be in range(0, 256)")
                    }
                    out.append(UInt8(i))
                }
                return .bytes(out)
            }
        }
        builtins["bytes"] = .classObject(bytesClass)

        let listClass = PyClass(name: "list", bases: [objClass]) { rt, args, _ in
            guard let first = args.first else { return .list(PyList()) }
            return .list(PyList(try rt.collectIterable(first)))
        }
        builtins["list"] = .classObject(listClass)

        let tupleClass = PyClass(name: "tuple", bases: [objClass]) { rt, args, _ in
            guard let first = args.first else { return .tuple([]) }
            return .tuple(try rt.collectIterable(first))
        }
        builtins["tuple"] = .classObject(tupleClass)

        let dictClass = PyClass(name: "dict", bases: [objClass]) { rt, args, kwargs in
            let d = PyDict()
            if let first = args.first {
                if case .dict(let other) = first {
                    for e in other.allEntries { try d.set(e.key, to: e.value) }
                } else {
                    for item in try rt.collectIterable(first) {
                        let pair = try rt.collectIterable(item)
                        guard pair.count == 2 else {
                            throw PyRuntimeError.exception("ValueError", "dictionary update sequence element must have length 2")
                        }
                        try d.set(pair[0], to: pair[1])
                    }
                }
            }
            for (k, v) in kwargs { try d.set(.string(k), to: v) }
            return .dict(d)
        }
        dictClass.attributes["fromkeys"] = .nativeFunction(PyNativeFunction(name: "dict.fromkeys") { rt, args, _ in
            guard let keysArg = args.first else { throw PyRuntimeError.exception("TypeError", "fromkeys expected at least 1 argument") }
            let val = args.count > 1 ? (try args.arg(1)) : .none
            let d = PyDict()
            for k in try rt.collectIterable(keysArg) { try d.set(k, to: val) }
            return .dict(d)
        })
        builtins["dict"] = .classObject(dictClass)

        let setClass = PyClass(name: "set", bases: [objClass]) { rt, args, _ in
            guard let first = args.first else { return .set(try PySet()) }
            return .set(try PySet(rt.collectIterable(first)))
        }
        builtins["set"] = .classObject(setClass)

        let frozensetClass = PyClass(name: "frozenset", bases: [objClass]) { rt, args, _ in
            guard let first = args.first else { return .set(try PySet([], frozen: true)) }
            return .set(try PySet(rt.collectIterable(first), frozen: true))
        }
        builtins["frozenset"] = .classObject(frozensetClass)

        let rangeClass = PyClass(name: "range", bases: [objClass]) { _, args, _ in
            let start: Int
            let stop: Int
            let step: Int
            switch args.count {
            case 1:
                guard let e = (try args.arg(0)).asInt else { throw PyRuntimeError.exception("TypeError", "range() integer end argument expected") }
                start = 0; stop = e; step = 1
            case 2:
                guard let s = (try args.arg(0)).asInt, let e = (try args.arg(1)).asInt else { throw PyRuntimeError.exception("TypeError", "range() integer arguments expected") }
                start = s; stop = e; step = 1
            case 3:
                guard let s = (try args.arg(0)).asInt, let e = (try args.arg(1)).asInt, let st = (try args.arg(2)).asInt else { throw PyRuntimeError.exception("TypeError", "range() integer arguments expected") }
                guard st != 0 else { throw PyRuntimeError.exception("ValueError", "range() arg 3 must not be zero") }
                start = s; stop = e; step = st
            default:
                throw PyRuntimeError.exception("TypeError", "range expected 1 to 3 arguments, got \(args.count)")
            }
            return .range(PyRange(start: start, stop: stop, step: step))
        }
        builtins["range"] = .classObject(rangeClass)

        let sliceClass = PyClass(name: "slice", bases: [objClass]) { _, args, _ in
            func optInt(_ v: PyValue) -> Int? {
                if case .none = v { return nil }
                return v.asInt
            }
            switch args.count {
            case 1: return .slice(PySlice(start: nil, stop: optInt((try args.arg(0))), step: nil))
            case 2: return .slice(PySlice(start: optInt((try args.arg(0))), stop: optInt((try args.arg(1))), step: nil))
            case 3: return .slice(PySlice(start: optInt((try args.arg(0))), stop: optInt((try args.arg(1))), step: optInt((try args.arg(2)))))
            default: throw PyRuntimeError.exception("TypeError", "slice expected 1 to 3 arguments")
            }
        }
        builtins["slice"] = .classObject(sliceClass)
    }

    private func setupBuiltinFunctions() {
        func reg(_ name: String, _ fn: @escaping PyNativeCallable) {
            builtins[name] = .nativeFunction(PyNativeFunction(name: name, fn))
        }

        reg("print") { rt, args, kwargs in
            let sep = (kwargs["sep"].flatMap { if case .none = $0 { return nil }; return try? rt.strValue($0) }) ?? " "
            let end = (kwargs["end"].flatMap { if case .none = $0 { return nil }; return try? rt.strValue($0) }) ?? "\n"
            let text = try args.map { try rt.strValue($0) }.joined(separator: sep) + end
            if let fileObj = kwargs["file"], case .instance(let inst) = fileObj,
               let writeFn = inst.pyClass.lookupAttribute("write") {
                _ = try rt.callBound(writeFn, receiver: fileObj, args: [.string(text)], kwargs: [:])
            } else {
                rt.writeStdout(text)
            }
            return .none
        }

        reg("len") { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "len() takes exactly one argument") }
            return .int(PyBigInt(try rt.lengthOf((try args.arg(0)))))
        }

        reg("abs") { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "abs() takes exactly one argument") }
            if case .instance(let inst) = (try args.arg(0)), let fn = inst.pyClass.lookupAttribute("__abs__") {
                return try rt.callBound(fn, receiver: (try args.arg(0)), args: [], kwargs: [:])
            }
            if let n = (try args.arg(0)).asBigInt { return .int(n.magnitude) }
            if case .float(let f) = (try args.arg(0)) { return .float(abs(f)) }
            if case .complex(let c) = (try args.arg(0)) { return .float(hypot(c.real, c.imag)) }
            throw PyRuntimeError.exception("TypeError", "bad operand type for abs(): '\((try args.arg(0)).typeName)'")
        }

        reg("round") { _, args, kwargs in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "round() missing required argument") }
            let ndigitsVal = args.count > 1 ? (try args.arg(1)) : kwargs["ndigits"]
            if ndigitsVal == nil || { if case .none = ndigitsVal! { return true }; return false }() {
                if let n = first.asBigInt { return .int(n) }
                guard let f = first.asDouble else { throw PyRuntimeError.exception("TypeError", "type \(first.typeName) doesn't define __round__") }
                let rounded = f.rounded(.toNearestOrEven)
                guard let big = PyBigInt.fromDoubleTruncating(rounded) else { throw PyRuntimeError.exception("OverflowError", "cannot convert float to integer") }
                return .int(big)
            }
            guard let ndigits = ndigitsVal?.asInt else {
                throw PyRuntimeError.exception("TypeError", "ndigits must be an integer")
            }
            if let n = first.asBigInt {
                if ndigits >= 0 { return .int(n) }
                let factor = Foundation.pow(10.0, -Double(ndigits))
                let rounded = (n.doubleValue / factor).rounded(.toNearestOrEven) * factor
                return .int(PyBigInt.fromDoubleTruncating(rounded) ?? n)
            }
            guard let f = first.asDouble else { throw PyRuntimeError.exception("TypeError", "round() requires a number") }
            let factor = Foundation.pow(10.0, Double(ndigits))
            return .float((f * factor).rounded(.toNearestOrEven) / factor)
        }

        reg("pow") { rt, args, kwargs in
            guard args.count >= 2 else { throw PyRuntimeError.exception("TypeError", "pow expected at least 2 arguments") }
            let mod = args.count >= 3 ? (try args.arg(2)) : kwargs["mod"]
            if let mod, case .none = mod {
                return try rt.evalBinaryOp("**", lhs: (try args.arg(0)), rhs: (try args.arg(1)))
            } else if let mod {
                guard let a = (try args.arg(0)).asBigInt, let b = (try args.arg(1)).asBigInt, let m = mod.asBigInt else {
                    throw PyRuntimeError.exception("TypeError", "pow() 3rd argument only allowed when all arguments are integers")
                }
                // Square-and-multiply costs ~bits(exp) * words(mod)^2; refuse work that would stall the sandbox.
                let modWords = m.bitLength / 32 + 1
                guard b.bitLength <= 200_000_000 / (modWords * modWords) else {
                    throw PyRuntimeError.exception("OverflowError", "pow() operands too large for the sandbox")
                }
                do { return .int(try a.raised(to: b, modulus: m)) }
                catch PyBigIntError.divisionByZero { throw PyRuntimeError.exception("ValueError", "pow() 3rd argument cannot be 0") }
                catch PyBigIntError.notInvertible { throw PyRuntimeError.exception("ValueError", "base is not invertible for the given modulus") }
                catch { throw PyRuntimeError.exception("OverflowError", "pow() overflow") }
            }
            return try rt.evalBinaryOp("**", lhs: (try args.arg(0)), rhs: (try args.arg(1)))
        }

        reg("divmod") { rt, args, _ in
            guard args.count == 2 else { throw PyRuntimeError.exception("TypeError", "divmod expected 2 arguments") }
            if let a = (try args.arg(0)).asBigInt, let b = (try args.arg(1)).asBigInt {
                guard !b.isZero else { throw PyRuntimeError.exception("ZeroDivisionError", "integer division or modulo by zero") }
                let (q, r) = PyBigInt.pythonDivMod(a, b)
                return .tuple([.int(q), .int(r)])
            }
            let q = try rt.evalBinaryOp("//", lhs: (try args.arg(0)), rhs: (try args.arg(1)))
            let r = try rt.evalBinaryOp("%", lhs: (try args.arg(0)), rhs: (try args.arg(1)))
            return .tuple([q, r])
        }

        reg("sum") { rt, args, kwargs in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "sum() missing iterable") }
            var total: PyValue = args.count > 1 ? (try args.arg(1)) : (kwargs["start"] ?? .int(.zero))
            let items = try rt.collectIterable(first)
            for item in items {
                total = try rt.evalBinaryOp("+", lhs: total, rhs: item)
            }
            return total
        }

        reg("min") { rt, args, kwargs in
            try rt.minOrMax(args: args, kwargs: kwargs, isMax: false)
        }

        reg("max") { rt, args, kwargs in
            try rt.minOrMax(args: args, kwargs: kwargs, isMax: true)
        }

        reg("all") { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "all() takes exactly one argument") }
            let it = try rt.makeIterator((try args.arg(0)))
            while let item = try it.next(in: rt) {
                if try !rt.truthy(item) { return .bool(false) }
            }
            return .bool(true)
        }

        reg("any") { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "any() takes exactly one argument") }
            let it = try rt.makeIterator((try args.arg(0)))
            while let item = try it.next(in: rt) {
                if try rt.truthy(item) { return .bool(true) }
            }
            return .bool(false)
        }

        reg("enumerate") { rt, args, kwargs in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "enumerate() missing iterable") }
            var idx = (args.count > 1 ? (try args.arg(1)) : kwargs["start"])?.asInt ?? 0
            let it = try rt.makeIterator(first)
            return .iterator(PyIterator { rt in
                guard let val = try it.next(in: rt) else { return nil }
                defer { idx += 1 }
                return .tuple([.int(PyBigInt(idx)), val])
            })
        }

        reg("zip") { rt, args, kwargs in
            let strict = kwargs["strict"]?.isTruthy ?? false
            let iterators = try args.map { try rt.makeIterator($0) }
            if iterators.isEmpty { return .iterator(PyIterator(array: [])) }
            return .iterator(PyIterator { rt in
                var tuple: [PyValue] = []
                var missing = false
                var present = false
                for it in iterators {
                    if let v = try it.next(in: rt) {
                        present = true
                        tuple.append(v)
                    } else {
                        missing = true
                    }
                }
                if missing {
                    if strict && present {
                        throw PyRuntimeError.exception("ValueError", "zip() argument length mismatch")
                    }
                    return nil
                }
                return .tuple(tuple)
            })
        }

        reg("map") { rt, args, _ in
            guard args.count >= 2 else { throw PyRuntimeError.exception("TypeError", "map() must have at least two arguments") }
            let fn = (try args.arg(0))
            let iterators = try args.dropFirst().map { try rt.makeIterator($0) }
            return .iterator(PyIterator { rt in
                var callArgs: [PyValue] = []
                for it in iterators {
                    guard let v = try it.next(in: rt) else { return nil }
                    callArgs.append(v)
                }
                return try rt.callValue(fn, args: callArgs, kwargs: [:])
            })
        }

        reg("filter") { rt, args, _ in
            guard args.count == 2 else { throw PyRuntimeError.exception("TypeError", "filter expected 2 arguments") }
            let fn = (try args.arg(0))
            let it = try rt.makeIterator((try args.arg(1)))
            return .iterator(PyIterator { rt in
                while let item = try it.next(in: rt) {
                    let keep: Bool
                    if case .none = fn { keep = try rt.truthy(item) }
                    else { keep = try rt.truthy(rt.callValue(fn, args: [item], kwargs: [:])) }
                    if keep { return item }
                }
                return nil
            })
        }

        reg("sorted") { rt, args, kwargs in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "sorted() missing iterable") }
            let items = try rt.collectIterable(first)
            let keyFn = kwargs["key"]
            let reverse = kwargs["reverse"]?.isTruthy ?? false
            return .list(PyList(try rt.sortItems(items, keyFn: keyFn, reverse: reverse)))
        }

        reg("reversed") { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "reversed() takes exactly one argument") }
            if case .range(let r) = (try args.arg(0)) {
                var index = r.count - 1
                return .iterator(PyIterator { _ in
                    guard index >= 0, let value = r[index] else { return nil }
                    index -= 1
                    return .int(PyBigInt(value))
                })
            }
            let items = try rt.collectIterable((try args.arg(0)))
            return .iterator(PyIterator(array: Array(items.reversed())))
        }

        reg("iter") { rt, args, _ in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "iter expected at least 1 argument") }
            if args.count == 2 {
                let sentinel = (try args.arg(1))
                return .iterator(PyIterator { rt in
                    let val = try rt.callValue(first, args: [], kwargs: [:])
                    if try rt.valuesEqual(val, sentinel) { return nil }
                    return val
                })
            }
            return .iterator(try rt.makeIterator(first))
        }

        reg("next") { rt, args, _ in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "next expected at least 1 argument") }
            guard case .iterator(let it) = first else {
                if case .instance(let inst) = first, let nextFn = inst.pyClass.lookupAttribute("__next__") {
                    do {
                        return try rt.callBound(nextFn, receiver: first, args: [], kwargs: [:])
                    } catch let err as PyRuntimeError where err.exceptionValue.typeName == "StopIteration" {
                        if args.count >= 2 { return (try args.arg(1)) }
                        throw err
                    }
                }
                throw PyRuntimeError.exception("TypeError", "'\(first.typeName)' object is not an iterator")
            }
            if let val = try it.next(in: rt) { return val }
            if args.count >= 2 { return (try args.arg(1)) }
            throw PyRuntimeError.exception("StopIteration", "")
        }

        reg("chr") { _, args, _ in
            guard args.count == 1, let code = (try args.arg(0)).asInt, code >= 0, let scalar = UnicodeScalar(code) else {
                throw PyRuntimeError.exception("ValueError", "chr() arg not in range(0x110000)")
            }
            return .string(String(scalar))
        }

        reg("ord") { _, args, _ in
            guard args.count == 1, case .string(let s) = (try args.arg(0)), s.unicodeScalars.count == 1, let scalar = s.unicodeScalars.first else {
                throw PyRuntimeError.exception("TypeError", "ord() expected a character")
            }
            return .int(PyBigInt(Int(scalar.value)))
        }

        reg("bin") { _, args, _ in
            guard args.count == 1, let n = (try args.arg(0)).asBigInt else { throw PyRuntimeError.exception("TypeError", "bin() requires an integer") }
            return .string((n.isNegative ? "-0b" : "0b") + n.magnitude.toString(radix: 2))
        }

        reg("oct") { _, args, _ in
            guard args.count == 1, let n = (try args.arg(0)).asBigInt else { throw PyRuntimeError.exception("TypeError", "oct() requires an integer") }
            return .string((n.isNegative ? "-0o" : "0o") + n.magnitude.toString(radix: 8))
        }

        reg("hex") { _, args, _ in
            guard args.count == 1, let n = (try args.arg(0)).asBigInt else { throw PyRuntimeError.exception("TypeError", "hex() requires an integer") }
            return .string((n.isNegative ? "-0x" : "0x") + n.magnitude.toString(radix: 16))
        }

        reg("repr") { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "repr() takes exactly one argument") }
            return .string(try rt.reprValue((try args.arg(0))))
        }

        reg("ascii") { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "ascii() takes exactly one argument") }
            let raw = try rt.reprValue((try args.arg(0)))
            var out = ""
            for scalar in raw.unicodeScalars {
                if scalar.value >= 32 && scalar.value < 127 { out.unicodeScalars.append(scalar) }
                else if scalar.value < 256 { out += String(format: "\\x%02x", scalar.value) }
                else if scalar.value < 65536 { out += String(format: "\\u%04x", scalar.value) }
                else { out += String(format: "\\U%08x", scalar.value) }
            }
            return .string(out)
        }

        reg("format") { _, args, _ in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "format() takes at least 1 argument") }
            let spec = args.count > 1 ? (try args.arg(1)).str() : ""
            return .string(try PyFormat.format(first, spec: spec))
        }

        reg("hash") { _, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "hash() takes exactly one argument") }
            let key = try PyHashKey((try args.arg(0)))
            return .int(PyBigInt(key.hashValue))
        }

        reg("id") { _, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "id() takes exactly one argument") }
            let num: Int
            switch (try args.arg(0)) {
            case .list(let o): num = ObjectIdentifier(o).hashValue
            case .dict(let o): num = ObjectIdentifier(o).hashValue
            case .set(let o): num = ObjectIdentifier(o).hashValue
            case .instance(let o): num = ObjectIdentifier(o).hashValue
            case .classObject(let o): num = ObjectIdentifier(o).hashValue
            case .function(let o): num = ObjectIdentifier(o).hashValue
            default: num = (try args.arg(0)).repr().hashValue
            }
            return .int(PyBigInt(num))
        }

        reg("type") { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "type() takes 1 argument") }
            switch (try args.arg(0)) {
            case .instance(let inst): return .classObject(inst.pyClass)
            default:
                if let cls = rt.builtins[(try args.arg(0)).typeName] { return cls }
                return .classObject(PyClass(name: (try args.arg(0)).typeName))
            }
        }

        reg("isinstance") { rt, args, _ in
            guard args.count == 2 else { throw PyRuntimeError.exception("TypeError", "isinstance expected 2 arguments") }
            return .bool(rt.checkIsInstance((try args.arg(0)), classInfo: (try args.arg(1))))
        }

        reg("issubclass") { _, args, _ in
            guard args.count == 2, case .classObject(let sub) = (try args.arg(0)) else {
                throw PyRuntimeError.exception("TypeError", "issubclass() arg 1 must be a class")
            }
            func matches(_ target: PyValue) -> Bool {
                if case .classObject(let sup) = target { return sub.isSubclass(of: sup) }
                if case .tuple(let t) = target { return t.contains(where: matches) }
                return false
            }
            return .bool(matches((try args.arg(1))))
        }

        reg("callable") { _, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "callable() takes exactly one argument") }
            switch (try args.arg(0)) {
            case .function, .nativeFunction, .boundMethod, .classObject: return .bool(true)
            case .instance(let inst): return .bool(inst.pyClass.lookupAttribute("__call__") != nil)
            default: return .bool(false)
            }
        }

        reg("hasattr") { rt, args, _ in
            guard args.count == 2, case .string(let name) = (try args.arg(1)) else {
                throw PyRuntimeError.exception("TypeError", "hasattr(): attribute name must be string")
            }
            return .bool((try? rt.getAttribute((try args.arg(0)), name: name)) != nil)
        }

        reg("getattr") { rt, args, _ in
            guard args.count >= 2, case .string(let name) = (try args.arg(1)) else {
                throw PyRuntimeError.exception("TypeError", "getattr(): attribute name must be string")
            }
            if let val = try? rt.getAttribute((try args.arg(0)), name: name) { return val }
            if args.count >= 3 { return (try args.arg(2)) }
            throw PyRuntimeError.exception("AttributeError", "'\((try args.arg(0)).typeName)' object has no attribute '\(name)'")
        }

        reg("setattr") { rt, args, _ in
            guard args.count == 3, case .string(let name) = (try args.arg(1)) else {
                throw PyRuntimeError.exception("TypeError", "setattr() takes 3 arguments")
            }
            try rt.setAttribute((try args.arg(0)), name: name, value: (try args.arg(2)))
            return .none
        }

        reg("delattr") { _, args, _ in
            guard args.count == 2, case .string(let name) = (try args.arg(1)), case .instance(let inst) = (try args.arg(0)) else {
                throw PyRuntimeError.exception("TypeError", "delattr() requires an instance and attribute name")
            }
            guard inst.attributes.removeValue(forKey: name) != nil else {
                throw PyRuntimeError.exception("AttributeError", "no attribute '\(name)'")
            }
            return .none
        }

        reg("dir") { rt, args, _ in
            guard let target = args.first else {
                return .list(PyList(rt.globals.vars.keys.sorted().map { .string($0) }))
            }
            var names: Set<String> = []
            switch target {
            case .module(let m): names.formUnion(m.attributes.keys)
            case .classObject(let c):
                for cls in c.mro { names.formUnion(cls.attributes.keys) }
            case .instance(let i):
                names.formUnion(i.attributes.keys)
                for cls in i.pyClass.mro { names.formUnion(cls.attributes.keys) }
            default: break
            }
            return .list(PyList(names.sorted().map { .string($0) }))
        }

        reg("vars") { rt, args, _ in
            guard let target = args.first else {
                let d = PyDict()
                for (k, v) in rt.globals.vars { try d.set(.string(k), to: v) }
                return .dict(d)
            }
            if case .instance(let inst) = target {
                let d = PyDict()
                for (k, v) in inst.attributes { try d.set(.string(k), to: v) }
                return .dict(d)
            }
            if case .module(let mod) = target {
                let d = PyDict()
                for (k, v) in mod.attributes { try d.set(.string(k), to: v) }
                return .dict(d)
            }
            throw PyRuntimeError.exception("TypeError", "vars() argument must have __dict__ attribute")
        }

        reg("staticmethod") { _, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "staticmethod expected 1 argument") }
            return .staticMethod(PyStaticMethod((try args.arg(0))))
        }

        reg("classmethod") { _, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "classmethod expected 1 argument") }
            return .classMethod(PyClassMethod((try args.arg(0))))
        }

        reg("property") { _, args, _ in
            guard let getter = args.first else { throw PyRuntimeError.exception("TypeError", "property expected getter") }
            return .property(PyProperty(getter: getter, setter: args.count > 1 ? (try args.arg(1)) : nil))
        }

        reg("super") { _, args, _ in
            guard args.count == 2, case .classObject(let cls) = (try args.arg(0)), case .instance(let inst) = (try args.arg(1)) else {
                throw PyRuntimeError.exception("TypeError", "super() requires (Class, self) arguments")
            }
            return .superProxy(PySuper(startClass: cls, instance: inst))
        }

        reg("open") { _, _, _ in
            throw PyRuntimeError.exception("PermissionError", "File I/O is disabled in the sandboxed Python interpreter. Use io.StringIO for in-memory text buffers.")
        }

        reg("input") { _, _, _ in
            throw PyRuntimeError.exception("RuntimeError", "Interactive input() is not available in this interpreter.")
        }
    }

    func checkIsInstance(_ value: PyValue, classInfo: PyValue) -> Bool {
        if case .tuple(let items) = classInfo {
            return items.contains { checkIsInstance(value, classInfo: $0) }
        }
        guard case .classObject(let target) = classInfo else { return false }
        if target.name == "object" { return true }
        switch value {
        case .instance(let inst): return inst.pyClass.isSubclass(of: target)
        case .exception(let exc):
            if let cls = exceptionClasses[exc.typeName] { return cls.isSubclass(of: target) }
            return exc.typeName == target.name || target.name == "Exception" || target.name == "BaseException"
        case .bool: return target.name == "bool" || target.name == "int"
        case .int: return target.name == "int"
        case .float: return target.name == "float"
        case .complex: return target.name == "complex"
        case .string: return target.name == "str"
        case .bytes: return target.name == "bytes"
        case .list: return target.name == "list"
        case .tuple: return target.name == "tuple"
        case .dict: return target.name == "dict"
        case .set(let s): return s.isFrozen ? target.name == "frozenset" : target.name == "set"
        case .range: return target.name == "range"
        case .slice: return target.name == "slice"
        default: return value.typeName == target.name
        }
    }

    func sortItems(_ items: [PyValue], keyFn: PyValue?, reverse: Bool) throws -> [PyValue] {
        var decorated: [(index: Int, key: PyValue, value: PyValue)] = []
        decorated.reserveCapacity(items.count)
        for (idx, item) in items.enumerated() {
            let k: PyValue
            if let keyFn, case .none = keyFn {
                k = item
            } else if let keyFn {
                k = try callValue(keyFn, args: [item], kwargs: [:])
            } else {
                k = item
            }
            decorated.append((idx, k, item))
        }
        var sortError: Error?
        decorated.sort { a, b in
            if sortError != nil { return false }
            do {
                let cmp = try compareOrder(a.key, b.key)
                if cmp == 0 { return a.index < b.index } // Timsort-style stability!
                return reverse ? (cmp > 0) : (cmp < 0)
            } catch {
                sortError = error
                return false
            }
        }
        if let sortError { throw sortError }
        return decorated.map(\.value)
    }

    private func minOrMax(args: [PyValue], kwargs: [String: PyValue], isMax: Bool) throws -> PyValue {
        let items: [PyValue]
        if args.count == 1 {
            items = try collectIterable((try args.arg(0)))
        } else if args.count > 1 {
            items = args
        } else {
            throw PyRuntimeError.exception("TypeError", "\(isMax ? "max" : "min") expected at least 1 argument")
        }
        guard !items.isEmpty else {
            if let def = kwargs["default"] { return def }
            throw PyRuntimeError.exception("ValueError", "\(isMax ? "max" : "min")() arg is an empty sequence")
        }
        let keyFn = kwargs["key"]
        func keyOf(_ v: PyValue) throws -> PyValue {
            if let keyFn, case .none = keyFn { return v }
            if let keyFn { return try callValue(keyFn, args: [v], kwargs: [:]) }
            return v
        }
        var best = items[0]
        var bestKey = try keyOf(best)
        for item in items.dropFirst() {
            let k = try keyOf(item)
            let cmp = try compareOrder(k, bestKey)
            if isMax ? (cmp > 0) : (cmp < 0) {
                best = item
                bestKey = k
            }
        }
        return best
    }

    // MARK: - Core Builtin Type Methods

    func lookupBuiltinMethod(on value: PyValue, name: String) -> PyValue? {
        switch value {
        case .string(let s): return lookupStringMethod(s, name: name)
        case .list(let l): return lookupListMethod(l, name: name)
        case .dict(let d): return lookupDictMethod(d, name: name)
        case .set(let s): return lookupSetMethod(s, name: name)
        case .tuple(let t): return lookupTupleMethod(t, name: name)
        case .bytes(let b): return lookupBytesMethod(b, name: name)
        case .int(let n): return lookupIntMethod(n, name: name)
        case .float(let f): return lookupFloatMethod(f, name: name)
        default: return nil
        }
    }

    private func lookupStringMethod(_ s: String, name: String) -> PyValue? {
        func m(_ fn: @escaping PyNativeCallable) -> PyValue {
            .nativeFunction(PyNativeFunction(name: "str.\(name)", fn))
        }
        switch name {
        case "lower": return m { _, _, _ in .string(s.lowercased()) }
        case "upper": return m { _, _, _ in .string(s.uppercased()) }
        case "casefold": return m { _, _, _ in .string(s.lowercased()) }
        case "capitalize": return m { _, _, _ in
            guard let first = s.first else { return .string("") }
            return .string(String(first).uppercased() + s.dropFirst().lowercased())
        }
        case "title": return m { _, _, _ in .string(s.capitalized) }
        case "swapcase": return m { _, _, _ in
            .string(String(s.map { ch in
                let st = String(ch)
                if st == st.lowercased() { return Character(st.uppercased()) }
                return Character(st.lowercased())
            }))
        }
        case "strip": return m { _, args, _ in
            let chars = args.first.flatMap { if case .string(let c) = $0 { return CharacterSet(charactersIn: c) }; return nil } ?? .whitespacesAndNewlines
            return .string(s.trimmingCharacters(in: chars))
        }
        case "lstrip": return m { _, args, _ in
            let chars = args.first.flatMap { if case .string(let c) = $0 { return CharacterSet(charactersIn: c) }; return nil } ?? .whitespacesAndNewlines
            var start = s.startIndex
            while start < s.endIndex, s[start].unicodeScalars.allSatisfy({ chars.contains($0) }) { start = s.index(after: start) }
            return .string(String(s[start...]))
        }
        case "rstrip": return m { _, args, _ in
            let chars = args.first.flatMap { if case .string(let c) = $0 { return CharacterSet(charactersIn: c) }; return nil } ?? .whitespacesAndNewlines
            var end = s.endIndex
            while end > s.startIndex {
                let prev = s.index(before: end)
                if s[prev].unicodeScalars.allSatisfy({ chars.contains($0) }) { end = prev } else { break }
            }
            return .string(String(s[..<end]))
        }
        case "split": return m { _, args, kwargs in
            let sepVal = args.first ?? kwargs["sep"]
            let maxsplit = (args.count > 1 ? (try args.arg(1)) : kwargs["maxsplit"])?.asInt ?? -1
            if sepVal == nil || { if case .none = sepVal! { return true }; return false }() {
                return .list(PyList(Self.splitWhitespace(s, maxsplit: maxsplit).map { .string($0) }))
            }
            guard case .string(let sep) = sepVal!, !sep.isEmpty else {
                throw PyRuntimeError.exception("ValueError", "empty separator")
            }
            var parts: [String] = []
            var remaining = s[...]
            var splits = 0
            while maxsplit < 0 || splits < maxsplit {
                guard let range = remaining.range(of: sep) else { break }
                parts.append(String(remaining[..<range.lowerBound]))
                remaining = remaining[range.upperBound...]
                splits += 1
            }
            parts.append(String(remaining))
            return .list(PyList(parts.map { .string($0) }))
        }
        case "rsplit": return m { _, args, kwargs in
            let sepVal = args.first ?? kwargs["sep"]
            let maxsplit = (args.count > 1 ? (try args.arg(1)) : kwargs["maxsplit"])?.asInt ?? -1
            if sepVal == nil || { if case .none = sepVal! { return true }; return false }() {
                let all = Self.splitWhitespace(s, maxsplit: -1)
                if maxsplit < 0 || all.count <= maxsplit + 1 { return .list(PyList(all.map { .string($0) })) }
                let head = all[..<(all.count - maxsplit)].joined(separator: " ")
                return .list(PyList(([head] + all[(all.count - maxsplit)...]).map { .string($0) }))
            }
            guard case .string(let sep) = sepVal!, !sep.isEmpty else {
                throw PyRuntimeError.exception("ValueError", "empty separator")
            }
            var parts: [String] = []
            var remaining = s[...]
            var splits = 0
            while maxsplit < 0 || splits < maxsplit {
                guard let range = remaining.range(of: sep, options: .backwards) else { break }
                parts.append(String(remaining[range.upperBound...]))
                remaining = remaining[..<range.lowerBound]
                splits += 1
            }
            parts.append(String(remaining))
            return .list(PyList(parts.reversed().map { .string($0) }))
        }
        case "splitlines": return m { _, args, kwargs in
            let keepends = (args.first ?? kwargs["keepends"])?.isTruthy ?? false
            var lines: [PyValue] = []
            var cur = ""
            let chars = Array(s)
            var i = 0
            while i < chars.count {
                if chars[i] == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" {
                    if keepends { cur += "\r\n" }
                    lines.append(.string(cur)); cur = ""; i += 2
                } else if chars[i] == "\n" || chars[i] == "\r" {
                    if keepends { cur.append(chars[i]) }
                    lines.append(.string(cur)); cur = ""; i += 1
                } else {
                    cur.append(chars[i]); i += 1
                }
            }
            if !cur.isEmpty { lines.append(.string(cur)) }
            return .list(PyList(lines))
        }
        case "join": return m { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "join() takes exactly one argument") }
            let items = try rt.collectIterable((try args.arg(0)))
            let strs = try items.map { item -> String in
                guard case .string(let str) = item else { throw PyRuntimeError.exception("TypeError", "sequence item: expected str instance, \(item.typeName) found") }
                return str
            }
            let total = strs.reduce(s.utf8.count * max(0, strs.count - 1)) { $0 + $1.utf8.count }
            guard total <= PythonRuntime.maxStringBytes else { throw PyRuntimeError.exception("MemoryError", "joined string too large") }
            return .string(strs.joined(separator: s))
        }
        case "replace": return m { _, args, _ in
            guard args.count >= 2, case .string(let old) = (try args.arg(0)), case .string(let new) = (try args.arg(1)) else {
                throw PyRuntimeError.exception("TypeError", "replace() requires string arguments")
            }
            var count = args.count > 2 ? ((try args.arg(2)).asInt ?? -1) : -1
            if new.utf8.count > old.utf8.count {
                // Bound the result size before building it: replacements can multiply length.
                let maxHits = old.isEmpty ? s.count + 1 : s.utf8.count / old.utf8.count
                let growth = new.utf8.count - old.utf8.count
                let allowedHits = (PythonRuntime.maxStringBytes - s.utf8.count) / growth
                var hits = count < 0 ? maxHits : min(count, maxHits)
                if hits > allowedHits, !old.isEmpty {
                    // The cheap upper bound is too high; count real occurrences (stopping early).
                    hits = 0
                    var rem = s[...]
                    while hits <= allowedHits, count < 0 || hits < count, let r = rem.range(of: old) {
                        hits += 1
                        rem = rem[r.upperBound...]
                    }
                }
                if hits > allowedHits {
                    throw PyRuntimeError.exception("MemoryError", "replaced string too large")
                }
            }
            if count < 0 {
                if !old.isEmpty { return .string(s.replacingOccurrences(of: old, with: new)) }
                count = Int.max
            }
            if old.isEmpty {
                var out = ""
                var replaced = 0
                for ch in s {
                    if replaced < count { out += new; replaced += 1 }
                    out.append(ch)
                }
                if replaced < count { out += new }
                return .string(out)
            }
            var out = ""
            var rem = s[...]
            var replaced = 0
            while replaced < count, let range = rem.range(of: old) {
                out += rem[..<range.lowerBound]
                out += new
                rem = rem[range.upperBound...]
                replaced += 1
            }
            out += rem
            return .string(out)
        }
        case "find", "index": return m { _, args, _ in
            guard let first = args.first, case .string(let sub) = first else {
                throw PyRuntimeError.exception("TypeError", "must be str")
            }
            let chars = Array(s)
            let start = max(0, min(chars.count, (args.count > 1 ? (try args.arg(1)).asInt : nil).map { $0 < 0 ? $0 + chars.count : $0 } ?? 0))
            let end = max(0, min(chars.count, (args.count > 2 ? (try args.arg(2)).asInt : nil).map { $0 < 0 ? $0 + chars.count : $0 } ?? chars.count))
            let sliceStr = start <= end ? String(chars[start..<end]) : ""
            if let range = sliceStr.range(of: sub) {
                let offset = sliceStr.distance(from: sliceStr.startIndex, to: range.lowerBound)
                return .int(PyBigInt(start + offset))
            }
            if name == "index" { throw PyRuntimeError.exception("ValueError", "substring not found") }
            return .int(PyBigInt(-1))
        }
        case "rfind", "rindex": return m { _, args, _ in
            guard let first = args.first, case .string(let sub) = first else {
                throw PyRuntimeError.exception("TypeError", "must be str")
            }
            if let range = s.range(of: sub, options: .backwards) {
                return .int(PyBigInt(s.distance(from: s.startIndex, to: range.lowerBound)))
            }
            if name == "rindex" { throw PyRuntimeError.exception("ValueError", "substring not found") }
            return .int(PyBigInt(-1))
        }
        case "count": return m { _, args, _ in
            guard let first = args.first, case .string(let sub) = first else {
                throw PyRuntimeError.exception("TypeError", "must be str")
            }
            if sub.isEmpty { return .int(PyBigInt(s.count + 1)) }
            var c = 0
            var rem = s[...]
            while let r = rem.range(of: sub) {
                c += 1
                rem = rem[r.upperBound...]
            }
            return .int(PyBigInt(c))
        }
        case "startswith": return m { _, args, _ in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "startswith() missing argument") }
            if case .string(let p) = first { return .bool(s.hasPrefix(p)) }
            if case .tuple(let t) = first {
                for item in t { if case .string(let p) = item, s.hasPrefix(p) { return .bool(true) } }
                return .bool(false)
            }
            throw PyRuntimeError.exception("TypeError", "startswith first arg must be str or a tuple of str")
        }
        case "endswith": return m { _, args, _ in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "endswith() missing argument") }
            if case .string(let p) = first { return .bool(s.hasSuffix(p)) }
            if case .tuple(let t) = first {
                for item in t { if case .string(let p) = item, s.hasSuffix(p) { return .bool(true) } }
                return .bool(false)
            }
            throw PyRuntimeError.exception("TypeError", "endswith first arg must be str or a tuple of str")
        }
        case "removeprefix": return m { _, args, _ in
            guard let first = args.first, case .string(let p) = first else { throw PyRuntimeError.exception("TypeError", "must be str") }
            return .string(s.hasPrefix(p) ? String(s.dropFirst(p.count)) : s)
        }
        case "removesuffix": return m { _, args, _ in
            guard let first = args.first, case .string(let p) = first else { throw PyRuntimeError.exception("TypeError", "must be str") }
            return .string(!p.isEmpty && s.hasSuffix(p) ? String(s.dropLast(p.count)) : s)
        }
        case "partition": return m { _, args, _ in
            guard let first = args.first, case .string(let sep) = first, !sep.isEmpty else {
                throw PyRuntimeError.exception("ValueError", "empty separator")
            }
            if let r = s.range(of: sep) {
                return .tuple([.string(String(s[..<r.lowerBound])), .string(sep), .string(String(s[r.upperBound...]))])
            }
            return .tuple([.string(s), .string(""), .string("")])
        }
        case "rpartition": return m { _, args, _ in
            guard let first = args.first, case .string(let sep) = first, !sep.isEmpty else {
                throw PyRuntimeError.exception("ValueError", "empty separator")
            }
            if let r = s.range(of: sep, options: .backwards) {
                return .tuple([.string(String(s[..<r.lowerBound])), .string(sep), .string(String(s[r.upperBound...]))])
            }
            return .tuple([.string(""), .string(""), .string(s)])
        }
        case "isdigit", "isnumeric", "isdecimal": return m { _, _, _ in
            .bool(!s.isEmpty && s.allSatisfy(\.isNumber))
        }
        case "isalpha": return m { _, _, _ in
            .bool(!s.isEmpty && s.allSatisfy(\.isLetter))
        }
        case "isalnum": return m { _, _, _ in
            .bool(!s.isEmpty && s.allSatisfy { $0.isLetter || $0.isNumber })
        }
        case "isspace": return m { _, _, _ in
            .bool(!s.isEmpty && s.allSatisfy(\.isWhitespace))
        }
        case "islower": return m { _, _, _ in
            let cased = s.filter { $0.isLowercase || $0.isUppercase }
            return .bool(!cased.isEmpty && cased.allSatisfy(\.isLowercase))
        }
        case "isupper": return m { _, _, _ in
            let cased = s.filter { $0.isLowercase || $0.isUppercase }
            return .bool(!cased.isEmpty && cased.allSatisfy(\.isUppercase))
        }
        case "ljust": return m { _, args, _ in
            guard let w = args.first?.asInt else { throw PyRuntimeError.exception("TypeError", "ljust() requires width") }
            guard w <= PythonRuntime.maxStringBytes else { throw PyRuntimeError.exception("MemoryError", "width too large") }
            let fill = (args.count > 1 ? (try args.arg(1)).str().first : nil) ?? " "
            guard w <= PythonRuntime.maxStringBytes / max(1, String(fill).utf8.count) else { throw PyRuntimeError.exception("MemoryError", "width too large") }
            return .string(s.count >= w ? s : s + String(repeating: fill, count: w - s.count))
        }
        case "rjust": return m { _, args, _ in
            guard let w = args.first?.asInt else { throw PyRuntimeError.exception("TypeError", "rjust() requires width") }
            guard w <= PythonRuntime.maxStringBytes else { throw PyRuntimeError.exception("MemoryError", "width too large") }
            let fill = (args.count > 1 ? (try args.arg(1)).str().first : nil) ?? " "
            guard w <= PythonRuntime.maxStringBytes / max(1, String(fill).utf8.count) else { throw PyRuntimeError.exception("MemoryError", "width too large") }
            return .string(s.count >= w ? s : String(repeating: fill, count: w - s.count) + s)
        }
        case "center": return m { _, args, _ in
            guard let w = args.first?.asInt else { throw PyRuntimeError.exception("TypeError", "center() requires width") }
            guard w <= PythonRuntime.maxStringBytes else { throw PyRuntimeError.exception("MemoryError", "width too large") }
            let fill = (args.count > 1 ? (try args.arg(1)).str().first : nil) ?? " "
            guard w <= PythonRuntime.maxStringBytes / max(1, String(fill).utf8.count) else { throw PyRuntimeError.exception("MemoryError", "width too large") }
            guard s.count < w else { return .string(s) }
            let total = w - s.count
            let left = total / 2
            return .string(String(repeating: fill, count: left) + s + String(repeating: fill, count: total - left))
        }
        case "zfill": return m { _, args, _ in
            guard let w = args.first?.asInt else { throw PyRuntimeError.exception("TypeError", "zfill() requires width") }
            guard w <= PythonRuntime.maxStringBytes else { throw PyRuntimeError.exception("MemoryError", "width too large") }
            guard s.count < w else { return .string(s) }
            let pad = String(repeating: "0", count: w - s.count)
            if s.hasPrefix("+") || s.hasPrefix("-") {
                return .string(String(s.first!) + pad + s.dropFirst())
            }
            return .string(pad + s)
        }
        case "encode": return m { _, _, _ in
            .bytes(Array(s.utf8))
        }
        case "format": return m { _, args, kwargs in
            .string(try Self.strFormat(s, args: args, kwargs: kwargs))
        }
        default: return nil
        }
    }

    private static func splitWhitespace(_ s: String, maxsplit: Int) -> [String] {
        var result: [String] = []
        let chars = Array(s)
        var i = 0
        while i < chars.count && chars[i].isWhitespace { i += 1 }
        while i < chars.count {
            if maxsplit >= 0 && result.count == maxsplit {
                result.append(String(chars[i...]))
                break
            }
            let start = i
            while i < chars.count && !chars[i].isWhitespace { i += 1 }
            result.append(String(chars[start..<i]))
            while i < chars.count && chars[i].isWhitespace { i += 1 }
        }
        return result
    }

    private static func strFormat(_ template: String, args: [PyValue], kwargs: [String: PyValue]) throws -> String {
        let chars = Array(template)
        var i = 0
        var autoIndex = 0
        var out = ""
        while i < chars.count {
            if chars[i] == "{" {
                if i + 1 < chars.count && chars[i + 1] == "{" { out.append("{"); i += 2; continue }
                i += 1
                var field = ""
                while i < chars.count && chars[i] != "}" { field.append(chars[i]); i += 1 }
                if i < chars.count { i += 1 }
                let parts = field.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let key = String(parts[0])
                let spec = parts.count > 1 ? String(parts[1]) : ""
                let value: PyValue
                if key.isEmpty {
                    guard autoIndex < args.count else { throw PyRuntimeError.exception("IndexError", "Replacement index out of range") }
                    value = args[autoIndex]; autoIndex += 1
                } else if let idx = Int(key) {
                    guard idx >= 0 && idx < args.count else { throw PyRuntimeError.exception("IndexError", "Replacement index \(idx) out of range") }
                    value = args[idx]
                } else if let kw = kwargs[key] {
                    value = kw
                } else {
                    throw PyRuntimeError.exception("KeyError", "'\(key)'")
                }
                out += try PyFormat.format(value, spec: spec)
            } else if chars[i] == "}" && i + 1 < chars.count && chars[i + 1] == "}" {
                out.append("}"); i += 2
            } else {
                out.append(chars[i]); i += 1
            }
        }
        return out
    }

    private func lookupListMethod(_ list: PyList, name: String) -> PyValue? {
        func m(_ fn: @escaping PyNativeCallable) -> PyValue {
            .nativeFunction(PyNativeFunction(name: "list.\(name)", fn))
        }
        switch name {
        case "append": return m { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "append() takes exactly one argument") }
            guard list.items.count < rt.maxCollectionSize else { throw PyRuntimeError.exception("MemoryError", "list size limit exceeded") }
            list.items.append((try args.arg(0)))
            return .none
        }
        case "extend": return m { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "extend() takes exactly one argument") }
            let extra = try rt.collectIterable((try args.arg(0)))
            guard list.items.count + extra.count <= rt.maxCollectionSize else { throw PyRuntimeError.exception("MemoryError", "list size limit exceeded") }
            list.items.append(contentsOf: extra)
            return .none
        }
        case "insert": return m { _, args, _ in
            guard args.count == 2, let raw = (try args.arg(0)).asInt else { throw PyRuntimeError.exception("TypeError", "insert() requires index and object") }
            let idx = max(0, min(list.items.count, raw < 0 ? raw + list.items.count : raw))
            list.items.insert((try args.arg(1)), at: idx)
            return .none
        }
        case "pop": return m { _, args, _ in
            guard !list.items.isEmpty else { throw PyRuntimeError.exception("IndexError", "pop from empty list") }
            if args.isEmpty { return list.items.removeLast() }
            guard let raw = (try args.arg(0)).asInt else { throw PyRuntimeError.exception("TypeError", "index must be int") }
            let idx = raw < 0 ? raw + list.items.count : raw
            guard idx >= 0 && idx < list.items.count else { throw PyRuntimeError.exception("IndexError", "pop index out of range") }
            return list.items.remove(at: idx)
        }
        case "remove": return m { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "remove() takes exactly one argument") }
            for (i, item) in list.items.enumerated() where try rt.valuesEqual(item, (try args.arg(0))) {
                list.items.remove(at: i)
                return .none
            }
            throw PyRuntimeError.exception("ValueError", "list.remove(x): x not in list")
        }
        case "clear": return m { _, _, _ in list.items.removeAll(); return .none }
        case "copy": return m { _, _, _ in .list(PyList(list.items)) }
        case "reverse": return m { _, _, _ in list.items.reverse(); return .none }
        case "count": return m { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "count() takes exactly one argument") }
            var c = 0
            for item in list.items where try rt.valuesEqual(item, (try args.arg(0))) { c += 1 }
            return .int(PyBigInt(c))
        }
        case "index": return m { rt, args, _ in
            guard let target = args.first else { throw PyRuntimeError.exception("TypeError", "index() takes at least 1 argument") }
            let start = max(0, (args.count > 1 ? (try args.arg(1)).asInt : nil) ?? 0)
            let stop = min(list.items.count, (args.count > 2 ? (try args.arg(2)).asInt : nil) ?? list.items.count)
            if start < stop {
                for i in start..<stop where try rt.valuesEqual(list.items[i], target) {
                    return .int(PyBigInt(i))
                }
            }
            throw PyRuntimeError.exception("ValueError", "\(target.repr()) is not in list")
        }
        case "sort": return m { rt, _, kwargs in
            let keyFn = kwargs["key"]
            let reverse = kwargs["reverse"]?.isTruthy ?? false
            list.items = try rt.sortItems(list.items, keyFn: keyFn, reverse: reverse)
            return .none
        }
        default: return nil
        }
    }

    private func lookupDictMethod(_ dict: PyDict, name: String) -> PyValue? {
        func m(_ fn: @escaping PyNativeCallable) -> PyValue {
            .nativeFunction(PyNativeFunction(name: "dict.\(name)", fn))
        }
        switch name {
        case "get": return m { _, args, _ in
            guard let k = args.first else { throw PyRuntimeError.exception("TypeError", "get expected at least 1 argument") }
            return try dict.get(k) ?? (args.count > 1 ? (try args.arg(1)) : .none)
        }
        case "keys": return m { _, _, _ in .list(PyList(dict.allEntries.map(\.key))) }
        case "values": return m { _, _, _ in .list(PyList(dict.allEntries.map(\.value))) }
        case "items": return m { _, _, _ in .list(PyList(dict.allEntries.map { .tuple([$0.key, $0.value]) })) }
        case "pop": return m { _, args, _ in
            guard let k = args.first else { throw PyRuntimeError.exception("TypeError", "pop expected at least 1 argument") }
            if let v = try dict.remove(k) { return v }
            if args.count > 1 { return (try args.arg(1)) }
            throw PyRuntimeError.exception("KeyError", k.repr())
        }
        case "popitem": return m { _, _, _ in
            guard let last = dict.popLast() else { throw PyRuntimeError.exception("KeyError", "popitem(): dictionary is empty") }
            return .tuple([last.key, last.value])
        }
        case "setdefault": return m { _, args, _ in
            guard let k = args.first else { throw PyRuntimeError.exception("TypeError", "setdefault expected at least 1 argument") }
            if let existing = try dict.get(k) { return existing }
            let def = args.count > 1 ? (try args.arg(1)) : .none
            try dict.set(k, to: def)
            return def
        }
        case "update": return m { rt, args, kwargs in
            if let first = args.first {
                if case .dict(let other) = first {
                    for e in other.allEntries { try dict.set(e.key, to: e.value) }
                } else {
                    for item in try rt.collectIterable(first) {
                        let pair = try rt.collectIterable(item)
                        guard pair.count == 2 else { throw PyRuntimeError.exception("ValueError", "update sequence element has length != 2") }
                        try dict.set(pair[0], to: pair[1])
                    }
                }
            }
            for (k, v) in kwargs { try dict.set(.string(k), to: v) }
            return .none
        }
        case "clear": return m { _, _, _ in dict.clear(); return .none }
        case "copy": return m { _, _, _ in .dict(dict.copy()) }
        default: return nil
        }
    }

    private func lookupSetMethod(_ set: PySet, name: String) -> PyValue? {
        func m(_ fn: @escaping PyNativeCallable) -> PyValue {
            .nativeFunction(PyNativeFunction(name: "set.\(name)", fn))
        }
        switch name {
        case "add" where !set.isFrozen: return m { _, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "add() takes exactly one argument") }
            try set.add((try args.arg(0))); return .none
        }
        case "remove" where !set.isFrozen: return m { _, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "remove() takes exactly one argument") }
            guard try set.remove((try args.arg(0))) else { throw PyRuntimeError.exception("KeyError", (try args.arg(0)).repr()) }
            return .none
        }
        case "discard" where !set.isFrozen: return m { _, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "discard() takes exactly one argument") }
            _ = try set.remove((try args.arg(0))); return .none
        }
        case "pop" where !set.isFrozen: return m { _, _, _ in
            guard let v = set.pop() else { throw PyRuntimeError.exception("KeyError", "pop from an empty set") }
            return v
        }
        case "clear" where !set.isFrozen: return m { _, _, _ in set.clear(); return .none }
        case "copy": return m { _, _, _ in .set(try PySet(set.elements, frozen: set.isFrozen)) }
        case "update" where !set.isFrozen: return m { rt, args, _ in
            for arg in args { for e in try rt.collectIterable(arg) { try set.add(e) } }
            return .none
        }
        case "union": return m { rt, args, _ in
            let out = try PySet(set.elements, frozen: set.isFrozen)
            for arg in args { for e in try rt.collectIterable(arg) { try out.add(e) } }
            return .set(out)
        }
        case "intersection": return m { rt, args, _ in
            var current = try PySet(set.elements, frozen: set.isFrozen)
            for arg in args {
                let other = try PySet(rt.collectIterable(arg))
                let next = try PySet([], frozen: set.isFrozen)
                for e in current.elements where try other.contains(e) { try next.add(e) }
                current = next
            }
            return .set(current)
        }
        case "difference": return m { rt, args, _ in
            let out = try PySet(set.elements, frozen: set.isFrozen)
            for arg in args { for e in try rt.collectIterable(arg) { _ = try out.remove(e) } }
            return .set(out)
        }
        case "symmetric_difference": return m { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "symmetric_difference() takes exactly one argument") }
            let other = try PySet(rt.collectIterable((try args.arg(0))))
            let out = try PySet([], frozen: set.isFrozen)
            for e in set.elements where try !other.contains(e) { try out.add(e) }
            for e in other.elements where try !set.contains(e) { try out.add(e) }
            return .set(out)
        }
        case "issubset": return m { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "issubset() takes exactly one argument") }
            let other = try PySet(rt.collectIterable((try args.arg(0))))
            return .bool(try set.elements.allSatisfy { try other.contains($0) })
        }
        case "issuperset": return m { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "issuperset() takes exactly one argument") }
            let other = try rt.collectIterable((try args.arg(0)))
            return .bool(try other.allSatisfy { try set.contains($0) })
        }
        case "isdisjoint": return m { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "isdisjoint() takes exactly one argument") }
            let other = try rt.collectIterable((try args.arg(0)))
            return .bool(try other.allSatisfy { try !set.contains($0) })
        }
        default: return nil
        }
    }

    private func lookupTupleMethod(_ tuple: [PyValue], name: String) -> PyValue? {
        func m(_ fn: @escaping PyNativeCallable) -> PyValue {
            .nativeFunction(PyNativeFunction(name: "tuple.\(name)", fn))
        }
        switch name {
        case "count": return m { rt, args, _ in
            guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "count() takes exactly one argument") }
            var c = 0
            for item in tuple where try rt.valuesEqual(item, (try args.arg(0))) { c += 1 }
            return .int(PyBigInt(c))
        }
        case "index": return m { rt, args, _ in
            guard let target = args.first else { throw PyRuntimeError.exception("TypeError", "index() takes at least 1 argument") }
            for (i, item) in tuple.enumerated() where try rt.valuesEqual(item, target) { return .int(PyBigInt(i)) }
            throw PyRuntimeError.exception("ValueError", "tuple.index(x): x not in tuple")
        }
        default: return nil
        }
    }

    private func lookupBytesMethod(_ bytes: [UInt8], name: String) -> PyValue? {
        func m(_ fn: @escaping PyNativeCallable) -> PyValue {
            .nativeFunction(PyNativeFunction(name: "bytes.\(name)", fn))
        }
        switch name {
        case "decode": return m { _, _, _ in .string(String(decoding: bytes, as: UTF8.self)) }
        case "hex": return m { _, _, _ in .string(bytes.map { String(format: "%02x", $0) }.joined()) }
        default: return nil
        }
    }

    private func lookupIntMethod(_ n: PyBigInt, name: String) -> PyValue? {
        func m(_ fn: @escaping PyNativeCallable) -> PyValue {
            .nativeFunction(PyNativeFunction(name: "int.\(name)", fn))
        }
        switch name {
        case "bit_length": return m { _, _, _ in .int(PyBigInt(n.bitLength)) }
        case "to_bytes": return m { _, args, kwargs in
            let length = (args.first ?? kwargs["length"])?.asInt ?? 1
            guard length <= PythonRuntime.maxStringBytes else { throw PyRuntimeError.exception("OverflowError", "length too large") }
            let byteorder = (args.count > 1 ? (try args.arg(1)) : kwargs["byteorder"])?.str() ?? "big"
            var tmp = n.magnitude
            var out = [UInt8](repeating: 0, count: max(0, length))
            for i in 0..<out.count {
                out[i] = UInt8((tmp & PyBigInt(0xFF)).intValue ?? 0)
                tmp = tmp >> 8
            }
            return .bytes(byteorder == "little" ? out : Array(out.reversed()))
        }
        default: return nil
        }
    }

    private func lookupFloatMethod(_ f: Double, name: String) -> PyValue? {
        func m(_ fn: @escaping PyNativeCallable) -> PyValue {
            .nativeFunction(PyNativeFunction(name: "float.\(name)", fn))
        }
        switch name {
        case "is_integer": return m { _, _, _ in .bool(f.isFinite && f == f.rounded(.towardZero)) }
        default: return nil
        }
    }
}
