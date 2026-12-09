import Foundation

/// Data-structure and functional standard library modules:
/// `collections`, `itertools`, `functools`, `heapq`, `bisect`, `operator`.
enum PythonStdlibData {

    // MARK: - collections

    static func buildCollectionsModule() -> PyModule {
        var attrs: [String: PyValue] = [:]

        // Counter
        let counterCls = PyClass(name: "Counter")
        func counterDict(_ v: PyValue) -> PyDict? {
            if case .instance(let i) = v { return i.nativeData as? PyDict }
            return nil
        }
        func makeCounter(_ d: PyDict) -> PyValue {
            .instance(PyInstance(pyClass: counterCls, nativeData: d))
        }
        func updateCounter(_ d: PyDict, rt: PythonRuntime, args: [PyValue], kwargs: [String: PyValue], sign: Int64 = 1) throws {
            if let first = args.first {
                if case .dict(let other) = first {
                    for e in other.allEntries {
                        let cur = (try d.get(e.key))?.asBigInt ?? .zero
                        let delta = (e.value.asBigInt ?? .zero) * PyBigInt(sign)
                        try d.set(e.key, to: .int(cur + delta))
                    }
                } else if let other = counterDict(first) {
                    for e in other.allEntries {
                        let cur = (try d.get(e.key))?.asBigInt ?? .zero
                        let delta = (e.value.asBigInt ?? .zero) * PyBigInt(sign)
                        try d.set(e.key, to: .int(cur + delta))
                    }
                } else {
                    for item in try rt.collectIterable(first) {
                        let cur = (try d.get(item))?.asBigInt ?? .zero
                        try d.set(item, to: .int(cur + PyBigInt(sign)))
                    }
                }
            }
            for (k, v) in kwargs {
                let cur = (try d.get(.string(k)))?.asBigInt ?? .zero
                let delta = (v.asBigInt ?? .zero) * PyBigInt(sign)
                try d.set(.string(k), to: .int(cur + delta))
            }
        }
        counterCls.nativeInit = { rt, args, kwargs in
            let d = PyDict()
            try updateCounter(d, rt: rt, args: args, kwargs: kwargs, sign: 1)
            return makeCounter(d)
        }
        counterCls.attributes["__getitem__"] = .nativeFunction(PyNativeFunction(name: "Counter.__getitem__") { _, args, _ in
            guard let d = counterDict((try args.arg(0))) else { return .int(.zero) }
            return try d.get((try args.arg(1))) ?? .int(.zero)
        })
        counterCls.attributes["__setitem__"] = .nativeFunction(PyNativeFunction(name: "Counter.__setitem__") { _, args, _ in
            guard let d = counterDict((try args.arg(0))) else { return .none }
            try d.set((try args.arg(1)), to: (try args.arg(2)))
            return .none
        })
        counterCls.attributes["__delitem__"] = .nativeFunction(PyNativeFunction(name: "Counter.__delitem__") { _, args, _ in
            _ = try counterDict((try args.arg(0)))?.remove((try args.arg(1)))
            return .none
        })
        counterCls.attributes["__contains__"] = .nativeFunction(PyNativeFunction(name: "Counter.__contains__") { _, args, _ in
            .bool((try counterDict((try args.arg(0)))?.contains((try args.arg(1)))) ?? false)
        })
        counterCls.attributes["__len__"] = .nativeFunction(PyNativeFunction(name: "Counter.__len__") { _, args, _ in
            .int(PyBigInt(counterDict((try args.arg(0)))?.count ?? 0))
        })
        counterCls.attributes["__iter__"] = .nativeFunction(PyNativeFunction(name: "Counter.__iter__") { _, args, _ in
            .iterator(PyIterator(array: counterDict((try args.arg(0)))?.allEntries.map(\.key) ?? []))
        })
        counterCls.attributes["__eq__"] = .nativeFunction(PyNativeFunction(name: "Counter.__eq__") { rt, args, _ in
            guard let d = counterDict((try args.arg(0))) else { return .bool(false) }
            if let other = counterDict((try args.arg(1))) { return .bool(try rt.valuesEqual(.dict(d), .dict(other))) }
            if case .dict(let other) = (try args.arg(1)) { return .bool(try rt.valuesEqual(.dict(d), .dict(other))) }
            return .bool(false)
        })
        counterCls.attributes["__repr__"] = .nativeFunction(PyNativeFunction(name: "Counter.__repr__") { _, args, _ in
            guard let d = counterDict((try args.arg(0))) else { return .string("Counter()") }
            return .string("Counter(\(PyValue.dict(d).repr()))")
        })
        counterCls.attributes["most_common"] = .nativeFunction(PyNativeFunction(name: "Counter.most_common") { _, args, _ in
            guard let d = counterDict((try args.arg(0))) else { return .list(PyList()) }
            let sorted = d.allEntries.sorted { ($0.value.asBigInt ?? .zero) > ($1.value.asBigInt ?? .zero) }
            let n = args.count > 1 ? (try args.arg(1)).asInt : nil
            let slice = n.map { Array(sorted.prefix(max(0, $0))) } ?? sorted
            return .list(PyList(slice.map { .tuple([$0.key, $0.value]) }))
        })
        counterCls.attributes["total"] = .nativeFunction(PyNativeFunction(name: "Counter.total") { _, args, _ in
            guard let d = counterDict((try args.arg(0))) else { return .int(.zero) }
            let sum = d.allEntries.reduce(PyBigInt.zero) { $0 + ($1.value.asBigInt ?? .zero) }
            return .int(sum)
        })
        counterCls.attributes["elements"] = .nativeFunction(PyNativeFunction(name: "Counter.elements") { _, args, _ in
            guard let d = counterDict((try args.arg(0))) else { return .iterator(PyIterator(array: [])) }
            var out: [PyValue] = []
            for e in d.allEntries {
                let c = max(0, min(100_000, e.value.asInt ?? 0))
                for _ in 0..<c { out.append(e.key) }
            }
            return .iterator(PyIterator(array: out))
        })
        counterCls.attributes["update"] = .nativeFunction(PyNativeFunction(name: "Counter.update") { rt, args, kwargs in
            guard let d = counterDict((try args.arg(0))) else { return .none }
            try updateCounter(d, rt: rt, args: Array(args.dropFirst()), kwargs: kwargs, sign: 1)
            return .none
        })
        counterCls.attributes["subtract"] = .nativeFunction(PyNativeFunction(name: "Counter.subtract") { rt, args, kwargs in
            guard let d = counterDict((try args.arg(0))) else { return .none }
            try updateCounter(d, rt: rt, args: Array(args.dropFirst()), kwargs: kwargs, sign: -1)
            return .none
        })
        counterCls.attributes["keys"] = .nativeFunction(PyNativeFunction(name: "Counter.keys") { _, args, _ in
            .list(PyList(counterDict((try args.arg(0)))?.allEntries.map(\.key) ?? []))
        })
        counterCls.attributes["values"] = .nativeFunction(PyNativeFunction(name: "Counter.values") { _, args, _ in
            .list(PyList(counterDict((try args.arg(0)))?.allEntries.map(\.value) ?? []))
        })
        counterCls.attributes["items"] = .nativeFunction(PyNativeFunction(name: "Counter.items") { _, args, _ in
            .list(PyList(counterDict((try args.arg(0)))?.allEntries.map { .tuple([$0.key, $0.value]) } ?? []))
        })
        counterCls.attributes["get"] = .nativeFunction(PyNativeFunction(name: "Counter.get") { _, args, _ in
            guard let d = counterDict((try args.arg(0))) else { return .none }
            return try d.get((try args.arg(1))) ?? (args.count > 2 ? (try args.arg(2)) : .none)
        })
        counterCls.attributes["__add__"] = .nativeFunction(PyNativeFunction(name: "Counter.__add__") { _, args, _ in
            guard let a = counterDict((try args.arg(0))), let b = counterDict((try args.arg(1))) else { return .string("__NotImplemented__") }
            let out = PyDict()
            for e in a.allEntries {
                let s = (e.value.asBigInt ?? .zero) + ((try b.get(e.key))?.asBigInt ?? .zero)
                if s > .zero { try out.set(e.key, to: .int(s)) }
            }
            for e in b.allEntries where !(try a.contains(e.key)) {
                let v = e.value.asBigInt ?? .zero
                if v > .zero { try out.set(e.key, to: .int(v)) }
            }
            return makeCounter(out)
        })
        counterCls.attributes["__sub__"] = .nativeFunction(PyNativeFunction(name: "Counter.__sub__") { _, args, _ in
            guard let a = counterDict((try args.arg(0))), let b = counterDict((try args.arg(1))) else { return .string("__NotImplemented__") }
            let out = PyDict()
            for e in a.allEntries {
                let diff = (e.value.asBigInt ?? .zero) - ((try b.get(e.key))?.asBigInt ?? .zero)
                if diff > .zero { try out.set(e.key, to: .int(diff)) }
            }
            return makeCounter(out)
        })
        attrs["Counter"] = .classObject(counterCls)

        // defaultdict
        final class DefaultDictData {
            let dict = PyDict()
            let factory: PyValue?
            init(factory: PyValue?) { self.factory = factory }
        }
        let ddCls = PyClass(name: "defaultdict")
        func ddData(_ v: PyValue) -> DefaultDictData? {
            if case .instance(let i) = v { return i.nativeData as? DefaultDictData }
            return nil
        }
        ddCls.nativeInit = { rt, args, kwargs in
            let factory: PyValue? = args.first.flatMap { if case .none = $0 { return nil }; return $0 }
            let data = DefaultDictData(factory: factory)
            if args.count > 1 {
                for (k, v) in try rt.extractDictPairs((try args.arg(1))) { try data.dict.set(k, to: v) }
            }
            for (k, v) in kwargs { try data.dict.set(.string(k), to: v) }
            let inst = PyInstance(pyClass: ddCls, nativeData: data)
            inst.attributes["default_factory"] = factory ?? PyValue.none
            return .instance(inst)
        }
        ddCls.attributes["__getitem__"] = .nativeFunction(PyNativeFunction(name: "defaultdict.__getitem__") { rt, args, _ in
            guard let data = ddData((try args.arg(0))) else { throw PyRuntimeError.exception("KeyError", (try args.arg(1)).repr()) }
            if let existing = try data.dict.get((try args.arg(1))) { return existing }
            guard let factory = data.factory else { throw PyRuntimeError.exception("KeyError", (try args.arg(1)).repr()) }
            let created = try rt.callValue(factory, args: [], kwargs: [:])
            try data.dict.set((try args.arg(1)), to: created)
            return created
        })
        ddCls.attributes["__setitem__"] = .nativeFunction(PyNativeFunction(name: "defaultdict.__setitem__") { _, args, _ in
            try ddData((try args.arg(0)))?.dict.set((try args.arg(1)), to: (try args.arg(2))); return .none
        })
        ddCls.attributes["__delitem__"] = .nativeFunction(PyNativeFunction(name: "defaultdict.__delitem__") { _, args, _ in
            guard try ddData((try args.arg(0)))?.dict.remove((try args.arg(1))) != nil else { throw PyRuntimeError.exception("KeyError", (try args.arg(1)).repr()) }
            return .none
        })
        ddCls.attributes["__contains__"] = .nativeFunction(PyNativeFunction(name: "defaultdict.__contains__") { _, args, _ in
            .bool((try ddData((try args.arg(0)))?.dict.contains((try args.arg(1)))) ?? false)
        })
        ddCls.attributes["__len__"] = .nativeFunction(PyNativeFunction(name: "defaultdict.__len__") { _, args, _ in
            .int(PyBigInt(ddData((try args.arg(0)))?.dict.count ?? 0))
        })
        ddCls.attributes["__iter__"] = .nativeFunction(PyNativeFunction(name: "defaultdict.__iter__") { _, args, _ in
            .iterator(PyIterator(array: ddData((try args.arg(0)))?.dict.allEntries.map(\.key) ?? []))
        })
        ddCls.attributes["keys"] = .nativeFunction(PyNativeFunction(name: "defaultdict.keys") { _, args, _ in
            .list(PyList(ddData((try args.arg(0)))?.dict.allEntries.map(\.key) ?? []))
        })
        ddCls.attributes["values"] = .nativeFunction(PyNativeFunction(name: "defaultdict.values") { _, args, _ in
            .list(PyList(ddData((try args.arg(0)))?.dict.allEntries.map(\.value) ?? []))
        })
        ddCls.attributes["items"] = .nativeFunction(PyNativeFunction(name: "defaultdict.items") { _, args, _ in
            .list(PyList(ddData((try args.arg(0)))?.dict.allEntries.map { .tuple([$0.key, $0.value]) } ?? []))
        })
        ddCls.attributes["get"] = .nativeFunction(PyNativeFunction(name: "defaultdict.get") { _, args, _ in
            guard let d = ddData((try args.arg(0)))?.dict else { return .none }
            return try d.get((try args.arg(1))) ?? (args.count > 2 ? (try args.arg(2)) : .none)
        })
        ddCls.attributes["__repr__"] = .nativeFunction(PyNativeFunction(name: "defaultdict.__repr__") { _, args, _ in
            guard let data = ddData((try args.arg(0))) else { return .string("defaultdict()") }
            return .string("defaultdict(\(data.factory?.repr() ?? "None"), \(PyValue.dict(data.dict).repr()))")
        })
        attrs["defaultdict"] = .classObject(ddCls)

        // deque
        final class DequeData {
            var items: [PyValue] = []
            let maxlen: Int?
            deinit { PyValueReleaser.release(&items) }
            init(items: [PyValue], maxlen: Int?) {
                self.maxlen = maxlen
                if let m = maxlen { self.items = Array(items.suffix(max(0, m))) } else { self.items = items }
            }
            func append(_ v: PyValue) {
                if let m = maxlen {
                    if m == 0 { return }
                    if items.count >= m { items.removeFirst() }
                }
                items.append(v)
            }
            func appendLeft(_ v: PyValue) {
                if let m = maxlen {
                    if m == 0 { return }
                    if items.count >= m { items.removeLast() }
                }
                items.insert(v, at: 0)
            }
        }
        let dequeCls = PyClass(name: "deque")
        func dqData(_ v: PyValue) -> DequeData? {
            if case .instance(let i) = v { return i.nativeData as? DequeData }
            return nil
        }
        dequeCls.nativeInit = { rt, args, kwargs in
            let initial = try args.first.map { try rt.collectIterable($0) } ?? []
            let maxlen = (args.count > 1 ? (try args.arg(1)) : kwargs["maxlen"]).flatMap { v -> Int? in
                if case .none = v { return nil }
                return v.asInt
            }
            let inst = PyInstance(pyClass: dequeCls, nativeData: DequeData(items: initial, maxlen: maxlen))
            inst.attributes["maxlen"] = maxlen.map { .int(PyBigInt($0)) } ?? PyValue.none
            return .instance(inst)
        }
        dequeCls.attributes["append"] = .nativeFunction(PyNativeFunction(name: "deque.append") { _, args, _ in
            dqData((try args.arg(0)))?.append((try args.arg(1))); return .none
        })
        dequeCls.attributes["appendleft"] = .nativeFunction(PyNativeFunction(name: "deque.appendleft") { _, args, _ in
            dqData((try args.arg(0)))?.appendLeft((try args.arg(1))); return .none
        })
        dequeCls.attributes["pop"] = .nativeFunction(PyNativeFunction(name: "deque.pop") { _, args, _ in
            guard let dq = dqData((try args.arg(0))), !dq.items.isEmpty else { throw PyRuntimeError.exception("IndexError", "pop from an empty deque") }
            return dq.items.removeLast()
        })
        dequeCls.attributes["popleft"] = .nativeFunction(PyNativeFunction(name: "deque.popleft") { _, args, _ in
            guard let dq = dqData((try args.arg(0))), !dq.items.isEmpty else { throw PyRuntimeError.exception("IndexError", "pop from an empty deque") }
            return dq.items.removeFirst()
        })
        dequeCls.attributes["extend"] = .nativeFunction(PyNativeFunction(name: "deque.extend") { rt, args, _ in
            guard let dq = dqData((try args.arg(0))) else { return .none }
            for x in try rt.collectIterable((try args.arg(1))) { dq.append(x) }
            return .none
        })
        dequeCls.attributes["extendleft"] = .nativeFunction(PyNativeFunction(name: "deque.extendleft") { rt, args, _ in
            guard let dq = dqData((try args.arg(0))) else { return .none }
            for x in try rt.collectIterable((try args.arg(1))) { dq.appendLeft(x) }
            return .none
        })
        dequeCls.attributes["rotate"] = .nativeFunction(PyNativeFunction(name: "deque.rotate") { _, args, _ in
            guard let dq = dqData((try args.arg(0))), !dq.items.isEmpty else { return .none }
            let n = (args.count > 1 ? (try args.arg(1)).asInt : nil) ?? 1
            let shift = ((n % dq.items.count) + dq.items.count) % dq.items.count
            if shift > 0 {
                let tail = Array(dq.items.suffix(shift))
                dq.items.removeLast(shift)
                dq.items.insert(contentsOf: tail, at: 0)
            }
            return .none
        })
        dequeCls.attributes["clear"] = .nativeFunction(PyNativeFunction(name: "deque.clear") { _, args, _ in
            dqData((try args.arg(0)))?.items.removeAll(); return .none
        })
        dequeCls.attributes["__len__"] = .nativeFunction(PyNativeFunction(name: "deque.__len__") { _, args, _ in
            .int(PyBigInt(dqData((try args.arg(0)))?.items.count ?? 0))
        })
        dequeCls.attributes["__iter__"] = .nativeFunction(PyNativeFunction(name: "deque.__iter__") { _, args, _ in
            .iterator(PyIterator(array: dqData((try args.arg(0)))?.items ?? []))
        })
        dequeCls.attributes["__getitem__"] = .nativeFunction(PyNativeFunction(name: "deque.__getitem__") { rt, args, _ in
            guard let dq = dqData((try args.arg(0))) else { throw PyRuntimeError.exception("IndexError", "out of range") }
            let i = try rt.normalizeIndex((try args.arg(1)), count: dq.items.count)
            return dq.items[i]
        })
        dequeCls.attributes["__setitem__"] = .nativeFunction(PyNativeFunction(name: "deque.__setitem__") { rt, args, _ in
            guard let dq = dqData((try args.arg(0))) else { return .none }
            let i = try rt.normalizeIndex((try args.arg(1)), count: dq.items.count)
            dq.items[i] = (try args.arg(2))
            return .none
        })
        dequeCls.attributes["__repr__"] = .nativeFunction(PyNativeFunction(name: "deque.__repr__") { _, args, _ in
            guard let dq = dqData((try args.arg(0))) else { return .string("deque([])") }
            return .string("deque(\(PyValue.list(PyList(dq.items)).repr()))")
        })
        attrs["deque"] = .classObject(dequeCls)

        // OrderedDict (in Python 3.7+, dict is ordered; add move_to_end & popitem(last=))
        let odCls = PyClass(name: "OrderedDict")
        odCls.nativeInit = { rt, args, kwargs in
            let d = PyDict()
            if let first = args.first {
                for (k, v) in try rt.extractDictPairs(first) { try d.set(k, to: v) }
            }
            for (k, v) in kwargs { try d.set(.string(k), to: v) }
            return .instance(PyInstance(pyClass: odCls, nativeData: d))
        }
        odCls.attributes["move_to_end"] = .nativeFunction(PyNativeFunction(name: "OrderedDict.move_to_end") { _, args, kwargs in
            guard case .instance(let i) = (try args.arg(0)), let d = i.nativeData as? PyDict else { return .none }
            let last = (args.count > 2 ? (try args.arg(2)) : kwargs["last"])?.isTruthy ?? true
            guard try d.moveToEnd((try args.arg(1)), last: last) else { throw PyRuntimeError.exception("KeyError", (try args.arg(1)).repr()) }
            return .none
        })
        odCls.attributes["popitem"] = .nativeFunction(PyNativeFunction(name: "OrderedDict.popitem") { _, args, kwargs in
            guard case .instance(let i) = (try args.arg(0)), let d = i.nativeData as? PyDict else { throw PyRuntimeError.exception("KeyError", "empty") }
            let last = (args.count > 1 ? (try args.arg(1)) : kwargs["last"])?.isTruthy ?? true
            guard let entry = last ? d.popLast() : d.popFirst() else { throw PyRuntimeError.exception("KeyError", "dictionary is empty") }
            return .tuple([entry.key, entry.value])
        })
        odCls.attributes["__getitem__"] = .nativeFunction(PyNativeFunction(name: "OrderedDict.__getitem__") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let d = i.nativeData as? PyDict, let v = try d.get((try args.arg(1))) else {
                throw PyRuntimeError.exception("KeyError", (try args.arg(1)).repr())
            }
            return v
        })
        odCls.attributes["__setitem__"] = .nativeFunction(PyNativeFunction(name: "OrderedDict.__setitem__") { _, args, _ in
            if case .instance(let i) = (try args.arg(0)), let d = i.nativeData as? PyDict { try d.set((try args.arg(1)), to: (try args.arg(2))) }
            return .none
        })
        odCls.attributes["__len__"] = .nativeFunction(PyNativeFunction(name: "OrderedDict.__len__") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let d = i.nativeData as? PyDict else { return .int(.zero) }
            return .int(PyBigInt(d.count))
        })
        odCls.attributes["__iter__"] = .nativeFunction(PyNativeFunction(name: "OrderedDict.__iter__") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let d = i.nativeData as? PyDict else { return .iterator(PyIterator(array: [])) }
            return .iterator(PyIterator(array: d.allEntries.map(\.key)))
        })
        odCls.attributes["keys"] = .nativeFunction(PyNativeFunction(name: "OrderedDict.keys") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let d = i.nativeData as? PyDict else { return .list(PyList()) }
            return .list(PyList(d.allEntries.map(\.key)))
        })
        odCls.attributes["items"] = .nativeFunction(PyNativeFunction(name: "OrderedDict.items") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let d = i.nativeData as? PyDict else { return .list(PyList()) }
            return .list(PyList(d.allEntries.map { .tuple([$0.key, $0.value]) }))
        })
        attrs["OrderedDict"] = .classObject(odCls)

        // namedtuple
        attrs["namedtuple"] = .nativeFunction(PyNativeFunction(name: "collections.namedtuple") { rt, args, _ in
            guard args.count >= 2, case .string(let typeName) = (try args.arg(0)) else {
                throw PyRuntimeError.exception("TypeError", "namedtuple() requires typename and field_names")
            }
            let fields: [String]
            if case .string(let s) = (try args.arg(1)) {
                fields = s.replacingOccurrences(of: ",", with: " ").split(whereSeparator: \.isWhitespace).map(String.init)
            } else {
                fields = try rt.collectIterable((try args.arg(1))).map { $0.str() }
            }
            let cls = PyClass(name: typeName)
            cls.attributes["_fields"] = .tuple(fields.map { .string($0) })
            cls.nativeInit = { _, callArgs, callKwargs in
                var values: [PyValue] = []
                for (i, field) in fields.enumerated() {
                    if i < callArgs.count { values.append(callArgs[i]) }
                    else if let v = callKwargs[field] { values.append(v) }
                    else { throw PyRuntimeError.exception("TypeError", "\(typeName)() missing required argument: '\(field)'") }
                }
                let inst = PyInstance(pyClass: cls, nativeData: values)
                for (f, v) in zip(fields, values) { inst.attributes[f] = v }
                return .instance(inst)
            }
            cls.attributes["__getitem__"] = .nativeFunction(PyNativeFunction(name: "\(typeName).__getitem__") { rt, args, _ in
                guard case .instance(let inst) = (try args.arg(0)), let vals = inst.nativeData as? [PyValue] else { throw PyRuntimeError.exception("IndexError", "out of range") }
                let idx = try rt.normalizeIndex((try args.arg(1)), count: vals.count)
                return vals[idx]
            })
            cls.attributes["__iter__"] = .nativeFunction(PyNativeFunction(name: "\(typeName).__iter__") { _, args, _ in
                guard case .instance(let inst) = (try args.arg(0)), let vals = inst.nativeData as? [PyValue] else { return .iterator(PyIterator(array: [])) }
                return .iterator(PyIterator(array: vals))
            })
            cls.attributes["__len__"] = .nativeFunction(PyNativeFunction(name: "\(typeName).__len__") { _, _, _ in
                .int(PyBigInt(fields.count))
            })
            cls.attributes["_asdict"] = .nativeFunction(PyNativeFunction(name: "\(typeName)._asdict") { _, args, _ in
                guard case .instance(let inst) = (try args.arg(0)), let vals = inst.nativeData as? [PyValue] else { return .dict(PyDict()) }
                let d = PyDict()
                for (f, v) in zip(fields, vals) { try d.set(.string(f), to: v) }
                return .dict(d)
            })
            cls.attributes["__repr__"] = .nativeFunction(PyNativeFunction(name: "\(typeName).__repr__") { _, args, _ in
                guard case .instance(let inst) = (try args.arg(0)), let vals = inst.nativeData as? [PyValue] else { return .string("\(typeName)()") }
                let body = zip(fields, vals).map { "\($0.0)=\($0.1.repr())" }.joined(separator: ", ")
                return .string("\(typeName)(\(body))")
            })
            cls.attributes["__eq__"] = .nativeFunction(PyNativeFunction(name: "\(typeName).__eq__") { rt, args, _ in
                guard case .instance(let inst) = (try args.arg(0)), let vals = inst.nativeData as? [PyValue] else { return .bool(false) }
                if case .instance(let other) = (try args.arg(1)), let oVals = other.nativeData as? [PyValue] {
                    return .bool(try rt.valuesEqual(.tuple(vals), .tuple(oVals)))
                }
                if case .tuple(let t) = (try args.arg(1)) { return .bool(try rt.valuesEqual(.tuple(vals), .tuple(t))) }
                return .bool(false)
            })
            return .classObject(cls)
        })

        return PyModule(name: "collections", attributes: attrs)
    }

    // MARK: - itertools

    static func buildItertoolsModule() -> PyModule {
        var attrs: [String: PyValue] = [:]
        func fn(_ name: String, _ impl: @escaping PyNativeCallable) {
            attrs[name] = .nativeFunction(PyNativeFunction(name: "itertools.\(name)", impl))
        }

        fn("count") { _, args, kwargs in
            var cur = (args.first ?? kwargs["start"])?.asDouble ?? 0.0
            let step = (args.count > 1 ? args[1] : kwargs["step"])?.asDouble ?? 1.0
            let isInt = (args.first?.asBigInt != nil || args.isEmpty) && (args.count < 2 || args[1].asBigInt != nil)
            return .iterator(PyIterator { _ in
                let val: PyValue = isInt ? (PyBigInt.fromDoubleTruncating(cur).map { .int($0) } ?? .float(cur)) : .float(cur)
                cur += step
                return val
            })
        }
        fn("cycle") { rt, args, _ in
            let items = try rt.collectIterable((try args.arg(0)))
            var idx = 0
            return .iterator(PyIterator { _ in
                guard !items.isEmpty else { return nil }
                let v = items[idx % items.count]
                idx += 1
                return v
            })
        }
        fn("repeat") { _, args, _ in
            guard let obj = args.first else { throw PyRuntimeError.exception("TypeError", "repeat() missing object") }
            var remaining = args.count > 1 ? (try args.arg(1)).asInt : nil
            return .iterator(PyIterator { _ in
                if let r = remaining {
                    if r <= 0 { return nil }
                    remaining = r - 1
                }
                return obj
            })
        }
        fn("chain") { rt, args, _ in
            let iters = try args.map { try rt.makeIterator($0) }
            var idx = 0
            return .iterator(PyIterator { rt in
                while idx < iters.count {
                    if let v = try iters[idx].next(in: rt) { return v }
                    idx += 1
                }
                return nil
            })
        }
        fn("islice") { rt, args, _ in
            guard args.count >= 2 else { throw PyRuntimeError.exception("TypeError", "islice expected at least 2 arguments") }
            let it = try rt.makeIterator((try args.arg(0)))
            let start: Int
            let stop: Int?
            let step: Int
            if args.count == 2 {
                start = 0
                stop = { if case .none = args[1] { return nil }; return args[1].asInt }()
                step = 1
            } else {
                start = (try args.arg(1)).asInt ?? 0
                stop = { if case .none = args[2] { return nil }; return args[2].asInt }()
                step = args.count > 3 ? ((try args.arg(3)).asInt ?? 1) : 1
            }
            var pos = 0
            var nextEmit = start
            return .iterator(PyIterator { rt in
                while true {
                    if let stop, pos >= stop { return nil }
                    guard let val = try it.next(in: rt) else { return nil }
                    let cur = pos
                    pos += 1
                    if cur == nextEmit {
                        let (next, overflow) = nextEmit.addingReportingOverflow(max(1, step))
                        nextEmit = overflow ? Int.max : next
                        return val
                    }
                    try rt.tick()
                }
            })
        }
        fn("accumulate") { rt, args, kwargs in
            let items = try rt.collectIterable((try args.arg(0)))
            let funcArg = args.count > 1 ? (try args.arg(1)) : kwargs["func"]
            let initial = kwargs["initial"]
            var out: [PyValue] = []
            var acc: PyValue? = initial
            if let initial { out.append(initial) }
            for item in items {
                if let cur = acc {
                    if let f = funcArg {
                        acc = try rt.callValue(f, args: [cur, item], kwargs: [:])
                    } else {
                        acc = try rt.evalBinaryOp("+", lhs: cur, rhs: item)
                    }
                } else {
                    acc = item
                }
                out.append(acc!)
            }
            return .iterator(PyIterator(array: out))
        }
        fn("pairwise") { rt, args, _ in
            let items = try rt.collectIterable((try args.arg(0)))
            var out: [PyValue] = []
            if items.count >= 2 {
                for i in 0..<(items.count - 1) { out.append(.tuple([items[i], items[i + 1]])) }
            }
            return .iterator(PyIterator(array: out))
        }
        fn("batched") { rt, args, _ in
            guard args.count == 2, let n = (try args.arg(1)).asInt, n >= 1 else { throw PyRuntimeError.exception("ValueError", "n must be >= 1") }
            let items = try rt.collectIterable((try args.arg(0)))
            var out: [PyValue] = []
            var i = 0
            while i < items.count {
                out.append(.tuple(Array(items[i..<min(items.count, i + n)])))
                i += n
            }
            return .iterator(PyIterator(array: out))
        }
        fn("compress") { rt, args, _ in
            let data = try rt.collectIterable((try args.arg(0)))
            let sels = try rt.collectIterable((try args.arg(1)))
            var out: [PyValue] = []
            for (d, s) in zip(data, sels) where try rt.truthy(s) { out.append(d) }
            return .iterator(PyIterator(array: out))
        }
        fn("dropwhile") { rt, args, _ in
            let pred = (try args.arg(0))
            let items = try rt.collectIterable((try args.arg(1)))
            var dropping = true
            var out: [PyValue] = []
            for item in items {
                if dropping, try rt.truthy(rt.callValue(pred, args: [item], kwargs: [:])) { continue }
                dropping = false
                out.append(item)
            }
            return .iterator(PyIterator(array: out))
        }
        fn("takewhile") { rt, args, _ in
            let pred = (try args.arg(0))
            let it = try rt.makeIterator((try args.arg(1)))
            var done = false
            return .iterator(PyIterator { rt in
                guard !done, let item = try it.next(in: rt) else { return nil }
                if try rt.truthy(rt.callValue(pred, args: [item], kwargs: [:])) { return item }
                done = true
                return nil
            })
        }
        fn("filterfalse") { rt, args, _ in
            let pred = (try args.arg(0))
            let it = try rt.makeIterator((try args.arg(1)))
            return .iterator(PyIterator { rt in
                while let item = try it.next(in: rt) {
                    let matched: Bool
                    if case .none = pred { matched = try rt.truthy(item) }
                    else { matched = try rt.truthy(rt.callValue(pred, args: [item], kwargs: [:])) }
                    if !matched { return item }
                }
                return nil
            })
        }
        fn("starmap") { rt, args, _ in
            let f = (try args.arg(0))
            let it = try rt.makeIterator((try args.arg(1)))
            return .iterator(PyIterator { rt in
                guard let tuple = try it.next(in: rt) else { return nil }
                return try rt.callValue(f, args: try rt.collectIterable(tuple), kwargs: [:])
            })
        }
        fn("zip_longest") { rt, args, kwargs in
            let fill = kwargs["fillvalue"] ?? PyValue.none
            let seqs = try args.map { try rt.collectIterable($0) }
            let maxLen = seqs.map(\.count).max() ?? 0
            var out: [PyValue] = []
            for i in 0..<maxLen {
                out.append(.tuple(seqs.map { i < $0.count ? $0[i] : fill }))
            }
            return .iterator(PyIterator(array: out))
        }
        fn("groupby") { rt, args, kwargs in
            let items = try rt.collectIterable((try args.arg(0)))
            let keyFn = args.count > 1 ? (try args.arg(1)) : kwargs["key"]
            var groups: [PyValue] = []
            var currentKey: PyValue?
            var currentItems: [PyValue] = []
            for item in items {
                let k = try keyFn.map { try rt.callValue($0, args: [item], kwargs: [:]) } ?? item
                if let ck = currentKey {
                    if try rt.valuesEqual(ck, k) {
                        currentItems.append(item)
                    } else {
                        groups.append(.tuple([ck, .iterator(PyIterator(array: currentItems))]))
                        currentKey = k
                        currentItems = [item]
                    }
                } else {
                    currentKey = k
                    currentItems = [item]
                }
            }
            if let ck = currentKey {
                groups.append(.tuple([ck, .iterator(PyIterator(array: currentItems))]))
            }
            return .iterator(PyIterator(array: groups))
        }
        fn("product") { rt, args, kwargs in
            let rep = kwargs["repeat"]?.asInt ?? 1
            guard rep <= 64 else { throw PyRuntimeError.exception("MemoryError", "product() repeat too large") }
            var pools: [[PyValue]] = []
            for _ in 0..<max(0, rep) {
                for arg in args { pools.append(try rt.collectIterable(arg)) }
            }
            var result: [[PyValue]] = [[]]
            for pool in pools {
                var next: [[PyValue]] = []
                for prefix in result {
                    for item in pool {
                        guard next.count < rt.maxCollectionSize else { throw PyRuntimeError.exception("MemoryError", "product too large") }
                        next.append(prefix + [item])
                    }
                }
                result = next
            }
            return .iterator(PyIterator(array: result.map { .tuple($0) }))
        }
        fn("permutations") { rt, args, _ in
            let pool = try rt.collectIterable((try args.arg(0)))
            let r = (args.count > 1 ? (try args.arg(1)).asInt : nil) ?? pool.count
            guard r >= 0 && r <= pool.count else { return .iterator(PyIterator(array: [])) }
            var out: [PyValue] = []
            var used = [Bool](repeating: false, count: pool.count)
            var current: [PyValue] = []
            func backtrack() throws {
                if current.count == r {
                    guard out.count < rt.maxCollectionSize else { throw PyRuntimeError.exception("MemoryError", "permutations too large") }
                    out.append(.tuple(current))
                    return
                }
                for i in 0..<pool.count where !used[i] {
                    used[i] = true
                    current.append(pool[i])
                    try backtrack()
                    current.removeLast()
                    used[i] = false
                }
            }
            try backtrack()
            return .iterator(PyIterator(array: out))
        }
        fn("combinations") { rt, args, _ in
            let pool = try rt.collectIterable((try args.arg(0)))
            guard args.count >= 2, let r = (try args.arg(1)).asInt, r >= 0 else { throw PyRuntimeError.exception("ValueError", "r must be non-negative") }
            guard r <= pool.count else { return .iterator(PyIterator(array: [])) }
            var out: [PyValue] = []
            var current: [PyValue] = []
            func backtrack(_ start: Int) throws {
                if current.count == r {
                    guard out.count < rt.maxCollectionSize else { throw PyRuntimeError.exception("MemoryError", "combinations too large") }
                    out.append(.tuple(current))
                    return
                }
                let needed = r - current.count
                if pool.count - start < needed { return }
                for i in start...(pool.count - needed) {
                    current.append(pool[i])
                    try backtrack(i + 1)
                    current.removeLast()
                }
            }
            try backtrack(0)
            return .iterator(PyIterator(array: out))
        }
        fn("combinations_with_replacement") { rt, args, _ in
            let pool = try rt.collectIterable((try args.arg(0)))
            guard args.count >= 2, let r = (try args.arg(1)).asInt, r >= 0 else { throw PyRuntimeError.exception("ValueError", "r must be non-negative") }
            var out: [PyValue] = []
            var current: [PyValue] = []
            if pool.isEmpty { return .iterator(PyIterator(array: r == 0 ? [.tuple([])] : [])) }
            guard r <= 1_000 else { throw PyRuntimeError.exception("MemoryError", "combinations_with_replacement() r too large") }
            func backtrack(_ start: Int) throws {
                if current.count == r {
                    guard out.count < rt.maxCollectionSize else { throw PyRuntimeError.exception("MemoryError", "too large") }
                    out.append(.tuple(current))
                    return
                }
                for i in start..<pool.count {
                    current.append(pool[i])
                    try backtrack(i)
                    current.removeLast()
                }
            }
            if !pool.isEmpty || r == 0 { try backtrack(0) }
            return .iterator(PyIterator(array: out))
        }

        // Attach chain.from_iterable via a small callable helper class
        let chainCls = PyClass(name: "chain")
        chainCls.nativeInit = { rt, args, kwargs in
            try rt.callValue(attrs["chain"]!, args: args, kwargs: kwargs)
        }
        chainCls.attributes["from_iterable"] = .nativeFunction(PyNativeFunction(name: "chain.from_iterable") { rt, args, _ in
            let outer = try rt.collectIterable((try args.arg(0)))
            var flat: [PyValue] = []
            for sub in outer { flat.append(contentsOf: try rt.collectIterable(sub)) }
            return .iterator(PyIterator(array: flat))
        })
        attrs["chain"] = .classObject(chainCls)

        return PyModule(name: "itertools", attributes: attrs)
    }

    // MARK: - functools

    static func buildFunctoolsModule() -> PyModule {
        var attrs: [String: PyValue] = [:]
        func fn(_ name: String, _ impl: @escaping PyNativeCallable) {
            attrs[name] = .nativeFunction(PyNativeFunction(name: "functools.\(name)", impl))
        }

        fn("reduce") { rt, args, _ in
            guard args.count >= 2 else { throw PyRuntimeError.exception("TypeError", "reduce expected at least 2 arguments") }
            let f = (try args.arg(0))
            let items = try rt.collectIterable((try args.arg(1)))
            var idx = 0
            var acc: PyValue
            if args.count >= 3 {
                acc = (try args.arg(2))
            } else {
                guard !items.isEmpty else { throw PyRuntimeError.exception("TypeError", "reduce() of empty iterable with no initial value") }
                acc = items[0]; idx = 1
            }
            while idx < items.count {
                acc = try rt.callValue(f, args: [acc, items[idx]], kwargs: [:])
                idx += 1
            }
            return acc
        }
        fn("partial") { _, args, kwargs in
            guard let f = args.first else { throw PyRuntimeError.exception("TypeError", "partial() requires a callable") }
            let fixedArgs = Array(args.dropFirst())
            let fixedKw = kwargs
            return .nativeFunction(PyNativeFunction(name: "partial") { rt, moreArgs, moreKw in
                var mergedKw = fixedKw
                for (k, v) in moreKw { mergedKw[k] = v }
                return try rt.callValue(f, args: fixedArgs + moreArgs, kwargs: mergedKw)
            })
        }
        func makeMemoWrapper(_ target: PyValue) -> PyValue {
            var cache: [PyHashKey: PyValue] = [:]
            return .nativeFunction(PyNativeFunction(name: "cached") { rt, args, kwargs in
                var keyParts = args
                for k in kwargs.keys.sorted() { keyParts.append(.tuple([.string(k), kwargs[k]!])) }
                let hk = try PyHashKey(.tuple(keyParts))
                if let hit = cache[hk] { return hit }
                let res = try rt.callValue(target, args: args, kwargs: kwargs)
                cache[hk] = res
                return res
            })
        }
        fn("cache") { _, args, _ in
            guard let f = args.first else { throw PyRuntimeError.exception("TypeError", "cache() requires a function") }
            return makeMemoWrapper(f)
        }
        fn("lru_cache") { _, args, _ in
            if let first = args.first, case .function = first {
                return makeMemoWrapper(first)
            }
            return .nativeFunction(PyNativeFunction(name: "lru_cache_decorator") { _, dArgs, _ in
                makeMemoWrapper((try dArgs.arg(0)))
            })
        }
        fn("wraps") { _, _, _ in
            .nativeFunction(PyNativeFunction(name: "wraps_decorator") { _, dArgs, _ in (try dArgs.arg(0)) })
        }
        fn("cmp_to_key") { _, args, _ in
            let cmp = (try args.arg(0))
            let keyCls = PyClass(name: "K")
            keyCls.nativeInit = { _, cArgs, _ in
                let inst = PyInstance(pyClass: keyCls, nativeData: (try cArgs.arg(0)))
                return .instance(inst)
            }
            keyCls.attributes["__lt__"] = .nativeFunction(PyNativeFunction(name: "K.__lt__") { rt, cArgs, _ in
                guard case .instance(let a) = (try cArgs.arg(0)), case .instance(let b) = (try cArgs.arg(1)),
                      let av = a.nativeData as? PyValue, let bv = b.nativeData as? PyValue else { return .bool(false) }
                let r = try rt.callValue(cmp, args: [av, bv], kwargs: [:])
                return .bool((r.asDouble ?? 0) < 0)
            })
            keyCls.attributes["__eq__"] = .nativeFunction(PyNativeFunction(name: "K.__eq__") { rt, cArgs, _ in
                guard case .instance(let a) = (try cArgs.arg(0)), case .instance(let b) = (try cArgs.arg(1)),
                      let av = a.nativeData as? PyValue, let bv = b.nativeData as? PyValue else { return .bool(false) }
                let r = try rt.callValue(cmp, args: [av, bv], kwargs: [:])
                return .bool((r.asDouble ?? 1) == 0)
            })
            return .classObject(keyCls)
        }

        return PyModule(name: "functools", attributes: attrs)
    }

    // MARK: - heapq

    static func buildHeapqModule() -> PyModule {
        var attrs: [String: PyValue] = [:]
        func fn(_ name: String, _ impl: @escaping PyNativeCallable) {
            attrs[name] = .nativeFunction(PyNativeFunction(name: "heapq.\(name)", impl))
        }

        func siftUp(_ items: inout [PyValue], start: Int, pos: Int, rt: PythonRuntime) throws {
            var p = pos
            let newItem = items[p]
            while p > start {
                let parentPos = (p - 1) >> 1
                let parent = items[parentPos]
                if try rt.compareOrder(newItem, parent) < 0 {
                    items[p] = parent
                    p = parentPos
                } else { break }
            }
            items[p] = newItem
        }

        func siftDown(_ items: inout [PyValue], pos: Int, rt: PythonRuntime) throws {
            let endPos = items.count
            let startPos = pos
            var p = pos
            let newItem = items[p]
            var childPos = 2 * p + 1
            while childPos < endPos {
                let rightPos = childPos + 1
                if rightPos < endPos, try rt.compareOrder(items[childPos], items[rightPos]) >= 0 {
                    childPos = rightPos
                }
                items[p] = items[childPos]
                p = childPos
                childPos = 2 * p + 1
            }
            items[p] = newItem
            try siftUp(&items, start: startPos, pos: p, rt: rt)
        }

        fn("heappush") { rt, args, _ in
            guard args.count == 2, case .list(let l) = (try args.arg(0)) else { throw PyRuntimeError.exception("TypeError", "heappush requires a list") }
            l.items.append((try args.arg(1)))
            try siftUp(&l.items, start: 0, pos: l.items.count - 1, rt: rt)
            return .none
        }
        fn("heappop") { rt, args, _ in
            guard args.count == 1, case .list(let l) = (try args.arg(0)) else { throw PyRuntimeError.exception("TypeError", "heappop requires a list") }
            guard !l.items.isEmpty else { throw PyRuntimeError.exception("IndexError", "index out of range") }
            let last = l.items.removeLast()
            if !l.items.isEmpty {
                let ret = l.items[0]
                l.items[0] = last
                try siftDown(&l.items, pos: 0, rt: rt)
                return ret
            }
            return last
        }
        fn("heapify") { rt, args, _ in
            guard args.count == 1, case .list(let l) = (try args.arg(0)) else { throw PyRuntimeError.exception("TypeError", "heapify requires a list") }
            for i in stride(from: l.items.count / 2 - 1, through: 0, by: -1) {
                try siftDown(&l.items, pos: i, rt: rt)
            }
            return .none
        }
        fn("nlargest") { rt, args, kwargs in
            guard args.count >= 2, let n = (try args.arg(0)).asInt else { throw PyRuntimeError.exception("TypeError", "nlargest(n, iterable)") }
            let items = try rt.collectIterable((try args.arg(1)))
            let sorted = try rt.sortItems(items, keyFn: args.count > 2 ? (try args.arg(2)) : kwargs["key"], reverse: true)
            return .list(PyList(Array(sorted.prefix(max(0, n)))))
        }
        fn("nsmallest") { rt, args, kwargs in
            guard args.count >= 2, let n = (try args.arg(0)).asInt else { throw PyRuntimeError.exception("TypeError", "nsmallest(n, iterable)") }
            let items = try rt.collectIterable((try args.arg(1)))
            let sorted = try rt.sortItems(items, keyFn: args.count > 2 ? (try args.arg(2)) : kwargs["key"], reverse: false)
            return .list(PyList(Array(sorted.prefix(max(0, n)))))
        }
        fn("heappushpop") { rt, args, _ in
            guard args.count == 2, case .list(let l) = (try args.arg(0)) else { throw PyRuntimeError.exception("TypeError", "heappushpop requires a list") }
            var item = (try args.arg(1))
            if !l.items.isEmpty, try rt.compareOrder(l.items[0], item) < 0 {
                let tmp = l.items[0]; l.items[0] = item; item = tmp
                try siftDown(&l.items, pos: 0, rt: rt)
            }
            return item
        }
        fn("heapreplace") { rt, args, _ in
            guard args.count == 2, case .list(let l) = (try args.arg(0)), !l.items.isEmpty else {
                throw PyRuntimeError.exception("IndexError", "heapreplace on empty list")
            }
            let ret = l.items[0]
            l.items[0] = (try args.arg(1))
            try siftDown(&l.items, pos: 0, rt: rt)
            return ret
        }

        return PyModule(name: "heapq", attributes: attrs)
    }

    // MARK: - bisect

    static func buildBisectModule() -> PyModule {
        var attrs: [String: PyValue] = [:]
        func search(_ rt: PythonRuntime, list: [PyValue], target: PyValue, lo: Int, hi: Int, left: Bool) throws -> Int {
            var l = max(0, min(list.count, lo))
            var h = max(l, min(list.count, hi))
            while l < h {
                let mid = (l + h) / 2
                let cmp = try rt.compareOrder(list[mid], target)
                if left ? (cmp < 0) : (cmp <= 0) { l = mid + 1 } else { h = mid }
            }
            return l
        }
        func makeBisect(left: Bool, insert: Bool) -> PyNativeCallable {
            { rt, args, _ in
                guard args.count >= 2 else { throw PyRuntimeError.exception("TypeError", "bisect requires list and item") }
                let lo = args.count > 2 ? ((try args.arg(2)).asInt ?? 0) : 0
                if insert {
                    guard case .list(let l) = (try args.arg(0)) else { throw PyRuntimeError.exception("TypeError", "insort requires a list") }
                    let hi = args.count > 3 ? ((try args.arg(3)).asInt ?? l.items.count) : l.items.count
                    let idx = try search(rt, list: l.items, target: (try args.arg(1)), lo: lo, hi: hi, left: left)
                    l.items.insert((try args.arg(1)), at: idx)
                    return .none
                } else {
                    let seq = try rt.collectIterable((try args.arg(0)))
                    let hi = args.count > 3 ? ((try args.arg(3)).asInt ?? seq.count) : seq.count
                    return .int(PyBigInt(try search(rt, list: seq, target: (try args.arg(1)), lo: lo, hi: hi, left: left)))
                }
            }
        }
        attrs["bisect_left"] = .nativeFunction(PyNativeFunction(name: "bisect_left", makeBisect(left: true, insert: false)))
        attrs["bisect_right"] = .nativeFunction(PyNativeFunction(name: "bisect_right", makeBisect(left: false, insert: false)))
        attrs["bisect"] = attrs["bisect_right"]
        attrs["insort_left"] = .nativeFunction(PyNativeFunction(name: "insort_left", makeBisect(left: true, insert: true)))
        attrs["insort_right"] = .nativeFunction(PyNativeFunction(name: "insort_right", makeBisect(left: false, insert: true)))
        attrs["insort"] = attrs["insort_right"]
        return PyModule(name: "bisect", attributes: attrs)
    }

    // MARK: - operator

    static func buildOperatorModule() -> PyModule {
        var attrs: [String: PyValue] = [:]
        func bin(_ name: String, _ op: String) {
            attrs[name] = .nativeFunction(PyNativeFunction(name: "operator.\(name)") { rt, args, _ in
                try rt.evalBinaryOp(op, lhs: (try args.arg(0)), rhs: (try args.arg(1)))
            })
        }
        func cmp(_ name: String, _ op: String) {
            attrs[name] = .nativeFunction(PyNativeFunction(name: "operator.\(name)") { rt, args, _ in
                .bool(try rt.evalCompareOp(op, lhs: (try args.arg(0)), rhs: (try args.arg(1))))
            })
        }
        bin("add", "+"); bin("sub", "-"); bin("mul", "*"); bin("truediv", "/"); bin("floordiv", "//")
        bin("mod", "%"); bin("pow", "**"); bin("and_", "&"); bin("or_", "|"); bin("xor", "^")
        bin("lshift", "<<"); bin("rshift", ">>"); bin("concat", "+")
        cmp("eq", "=="); cmp("ne", "!="); cmp("lt", "<"); cmp("le", "<="); cmp("gt", ">"); cmp("ge", ">=")
        cmp("is_", "is"); cmp("is_not", "is not"); cmp("contains", "in")
        attrs["neg"] = .nativeFunction(PyNativeFunction(name: "operator.neg") { rt, args, _ in try rt.evalUnaryOp("-", value: (try args.arg(0))) })
        attrs["pos"] = .nativeFunction(PyNativeFunction(name: "operator.pos") { rt, args, _ in try rt.evalUnaryOp("+", value: (try args.arg(0))) })
        attrs["not_"] = .nativeFunction(PyNativeFunction(name: "operator.not_") { rt, args, _ in .bool(try !rt.truthy((try args.arg(0)))) })
        attrs["truth"] = .nativeFunction(PyNativeFunction(name: "operator.truth") { rt, args, _ in .bool(try rt.truthy((try args.arg(0)))) })
        attrs["abs"] = .nativeFunction(PyNativeFunction(name: "operator.abs") { rt, args, _ in
            try rt.callValue(rt.builtins["abs"]!, args: args, kwargs: [:])
        })
        attrs["getitem"] = .nativeFunction(PyNativeFunction(name: "operator.getitem") { rt, args, _ in
            try rt.getItem((try args.arg(0)), key: (try args.arg(1)))
        })
        attrs["itemgetter"] = .nativeFunction(PyNativeFunction(name: "operator.itemgetter") { _, keys, _ in
            .nativeFunction(PyNativeFunction(name: "itemgetter") { rt, args, _ in
                if keys.count == 1 { return try rt.getItem((try args.arg(0)), key: keys[0]) }
                return .tuple(try keys.map { try rt.getItem((try args.arg(0)), key: $0) })
            })
        })
        attrs["attrgetter"] = .nativeFunction(PyNativeFunction(name: "operator.attrgetter") { _, names, _ in
            .nativeFunction(PyNativeFunction(name: "attrgetter") { rt, args, _ in
                func resolve(_ obj: PyValue, path: String) throws -> PyValue {
                    var cur = obj
                    for part in path.split(separator: ".") { cur = try rt.getAttribute(cur, name: String(part)) }
                    return cur
                }
                if names.count == 1 { return try resolve((try args.arg(0)), path: names[0].str()) }
                return .tuple(try names.map { try resolve((try args.arg(0)), path: $0.str()) })
            })
        })
        return PyModule(name: "operator", attributes: attrs)
    }
}
