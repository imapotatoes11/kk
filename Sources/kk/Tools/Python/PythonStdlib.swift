import CryptoKit
import Foundation

/// Standard library loader and remaining commonly used Python modules:
/// `time`, `datetime`, `json`, `re`, `string`, `csv`, `io`, `base64`, `hashlib`,
/// `urllib.parse`, `copy`, `textwrap`, `pprint`, `sys`, `typing`, `dataclasses`, `enum`.
enum PythonStdlib {
    static let availableModules: [String] = [
        "math", "cmath", "statistics", "random", "fractions", "decimal",
        "collections", "itertools", "functools", "heapq", "bisect", "operator",
        "time", "datetime", "json", "re", "string", "csv", "io",
        "base64", "hashlib", "urllib", "urllib.parse", "copy", "textwrap",
        "pprint", "sys", "typing", "dataclasses", "enum"
    ]

    static func loadModule(named name: String, runtime: PythonRuntime) -> PyModule? {
        switch name {
        case "math": return PythonStdlibMath.buildMathModule()
        case "cmath": return PythonStdlibMath.buildCMathModule()
        case "statistics": return PythonStdlibMath.buildStatisticsModule(runtime: runtime)
        case "random": return PythonStdlibMath.buildRandomModule()
        case "fractions": return PythonStdlibMath.buildFractionsModule()
        case "decimal": return PythonStdlibMath.buildDecimalModule()
        case "collections": return PythonStdlibData.buildCollectionsModule()
        case "itertools": return PythonStdlibData.buildItertoolsModule()
        case "functools": return PythonStdlibData.buildFunctoolsModule()
        case "heapq": return PythonStdlibData.buildHeapqModule()
        case "bisect": return PythonStdlibData.buildBisectModule()
        case "operator": return PythonStdlibData.buildOperatorModule()
        case "time": return buildTimeModule()
        case "datetime": return buildDatetimeModule()
        case "json": return buildJSONModule(runtime: runtime)
        case "re": return buildReModule()
        case "string": return buildStringModule()
        case "io": return buildIOModule()
        case "csv": return buildCSVModule()
        case "base64": return buildBase64Module()
        case "hashlib": return buildHashlibModule()
        case "urllib.parse": return buildUrllibParseModule()
        case "urllib":
            let parse = buildUrllibParseModule()
            return PyModule(name: "urllib", attributes: ["parse": .module(parse)])
        case "copy": return buildCopyModule()
        case "textwrap": return buildTextwrapModule()
        case "pprint": return buildPPrintModule()
        case "sys": return buildSysModule(runtime: runtime)
        case "typing": return buildTypingModule()
        case "dataclasses": return buildDataclassesModule()
        case "enum": return buildEnumModule()
        default: return nil
        }
    }

    // MARK: - time

    private static func buildTimeModule() -> PyModule {
        var attrs: [String: PyValue] = [:]
        func fn(_ name: String, _ impl: @escaping PyNativeCallable) {
            attrs[name] = .nativeFunction(PyNativeFunction(name: "time.\(name)", impl))
        }

        let structTimeCls = PyClass(name: "struct_time")
        func makeStructTime(date: Date, utc: Bool) -> PyValue {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = utc ? TimeZone(secondsFromGMT: 0)! : TimeZone.current
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: date)
            let dayOfYear = cal.ordinality(of: .day, in: .year, for: date) ?? 1
            // Python tm_wday: Monday=0 .. Sunday=6; Calendar weekday: Sunday=1 .. Saturday=7
            let pyWday = ((c.weekday ?? 1) + 5) % 7
            let isDST = (!utc && cal.timeZone.isDaylightSavingTime(for: date)) ? 1 : 0
            let tuple: [PyValue] = [
                .int(PyBigInt(c.year ?? 1970)), .int(PyBigInt(c.month ?? 1)), .int(PyBigInt(c.day ?? 1)),
                .int(PyBigInt(c.hour ?? 0)), .int(PyBigInt(c.minute ?? 0)), .int(PyBigInt(c.second ?? 0)),
                .int(PyBigInt(pyWday)), .int(PyBigInt(dayOfYear)), .int(PyBigInt(isDST))
            ]
            let inst = PyInstance(pyClass: structTimeCls, nativeData: (date, tuple))
            inst.attributes["tm_year"] = tuple[0]
            inst.attributes["tm_mon"] = tuple[1]
            inst.attributes["tm_mday"] = tuple[2]
            inst.attributes["tm_hour"] = tuple[3]
            inst.attributes["tm_min"] = tuple[4]
            inst.attributes["tm_sec"] = tuple[5]
            inst.attributes["tm_wday"] = tuple[6]
            inst.attributes["tm_yday"] = tuple[7]
            inst.attributes["tm_isdst"] = tuple[8]
            return .instance(inst)
        }
        structTimeCls.attributes["__getitem__"] = .nativeFunction(PyNativeFunction(name: "struct_time.__getitem__") { rt, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let (_, tuple) = i.nativeData as? (Date, [PyValue]) else { throw PyRuntimeError.exception("IndexError", "out of range") }
            return tuple[try rt.normalizeIndex((try args.arg(1)), count: tuple.count)]
        })
        structTimeCls.attributes["__iter__"] = .nativeFunction(PyNativeFunction(name: "struct_time.__iter__") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let (_, tuple) = i.nativeData as? (Date, [PyValue]) else { return .iterator(PyIterator(array: [])) }
            return .iterator(PyIterator(array: tuple))
        })
        structTimeCls.attributes["__len__"] = .nativeFunction(PyNativeFunction(name: "struct_time.__len__") { _, _, _ in .int(PyBigInt(9)) })
        structTimeCls.attributes["__repr__"] = .nativeFunction(PyNativeFunction(name: "struct_time.__repr__") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)) else { return .string("struct_time()") }
            let fields = ["tm_year", "tm_mon", "tm_mday", "tm_hour", "tm_min", "tm_sec", "tm_wday", "tm_yday", "tm_isdst"]
            let body = fields.map { "\($0)=\(i.attributes[$0]?.repr() ?? "0")" }.joined(separator: ", ")
            return .string("time.struct_time(\(body))")
        })
        attrs["struct_time"] = .classObject(structTimeCls)

        fn("time") { _, _, _ in .float(Date().timeIntervalSince1970) }
        fn("time_ns") { _, _, _ in .int(PyBigInt(Int64(Date().timeIntervalSince1970 * 1_000_000_000.0))) }
        fn("monotonic") { _, _, _ in .float(ProcessInfo.processInfo.systemUptime) }
        fn("monotonic_ns") { _, _, _ in .int(PyBigInt(Int64(ProcessInfo.processInfo.systemUptime * 1_000_000_000.0))) }
        fn("perf_counter") { _, _, _ in .float(ProcessInfo.processInfo.systemUptime) }
        fn("perf_counter_ns") { _, _, _ in .int(PyBigInt(Int64(ProcessInfo.processInfo.systemUptime * 1_000_000_000.0))) }
        fn("gmtime") { _, args, _ in
            let ts = args.first?.asDouble ?? Date().timeIntervalSince1970
            return makeStructTime(date: Date(timeIntervalSince1970: ts), utc: true)
        }
        fn("localtime") { _, args, _ in
            let ts = args.first?.asDouble ?? Date().timeIntervalSince1970
            return makeStructTime(date: Date(timeIntervalSince1970: ts), utc: false)
        }
        fn("strftime") { _, args, _ in
            guard let fmt = args.first?.str() else { throw PyRuntimeError.exception("TypeError", "strftime requires format string") }
            let date: Date
            if args.count > 1, case .instance(let i) = (try args.arg(1)), let (d, _) = i.nativeData as? (Date, [PyValue]) {
                date = d
            } else {
                date = Date()
            }
            return .string(strftimeFormat(fmt, date: date, timeZone: .current))
        }
        fn("ctime") { _, args, _ in
            let ts = args.first?.asDouble ?? Date().timeIntervalSince1970
            return .string(strftimeFormat("%a %b %e %H:%M:%S %Y", date: Date(timeIntervalSince1970: ts), timeZone: .current))
        }
        fn("sleep") { rt, args, _ in
            guard let secs = args.first?.asDouble, !secs.isNaN, secs >= 0 else {
                throw PyRuntimeError.exception("ValueError", "sleep length must be non-negative")
            }
            if secs == 0 {
                try rt.checkInterrupts()
                return .none
            }
            // Sleep against a monotonic wall-clock target in short slices bounded by the
            // run's deadline so time.sleep(n) matches wall-clock time while timeout and
            // Stop remain responsive.
            let target = secs.isFinite ? (ProcessInfo.processInfo.systemUptime + secs) : Double.infinity
            while true {
                try rt.checkInterrupts()
                let remaining = target - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 { break }
                let budget = rt.remainingTime
                if budget <= 0 {
                    try rt.checkInterrupts()
                    break
                }
                let slice = min(remaining, 0.05, max(budget, 0.001))
                Thread.sleep(forTimeInterval: slice)
            }
            try rt.checkInterrupts()
            return .none
        }

        return PyModule(name: "time", attributes: attrs)
    }

    private static func strftimeFormat(_ format: String, date: Date, timeZone: TimeZone) -> String {
        let seconds = date.timeIntervalSince1970
        var t = time_t(seconds.isFinite ? max(-1e15, min(1e15, seconds)) : 0)
        var tmVal = tm()
        if timeZone.secondsFromGMT() == 0 {
            gmtime_r(&t, &tmVal)
        } else {
            localtime_r(&t, &tmVal)
        }
        var buffer = [CChar](repeating: 0, count: 256)
        let len = Foundation.strftime(&buffer, buffer.count, format, &tmVal)
        if len > 0 {
            return String(decoding: buffer.prefix(len).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        return format
    }

    // MARK: - datetime

    private static func buildDatetimeModule() -> PyModule {
        let tdCls = PyClass(name: "timedelta")
        let dtCls = PyClass(name: "datetime")
        let dateCls = PyClass(name: "date")
        let tzCls = PyClass(name: "timezone")

        func makeTimedelta(_ totalSeconds: Double) throws -> PyValue {
            guard totalSeconds.isFinite, abs(totalSeconds) < 86_400 * 1_000_000_000 else {
                throw PyRuntimeError.exception("OverflowError", "timedelta out of range")
            }
            let days = Int(Foundation.floor(totalSeconds / 86400.0))
            let rem = totalSeconds - Double(days) * 86400.0
            let secs = Int(Foundation.floor(rem))
            let micros = Int(((rem - Double(secs)) * 1_000_000.0).rounded())
            let inst = PyInstance(pyClass: tdCls, nativeData: totalSeconds)
            inst.attributes["days"] = .int(PyBigInt(days))
            inst.attributes["seconds"] = .int(PyBigInt(secs))
            inst.attributes["microseconds"] = .int(PyBigInt(micros))
            return .instance(inst)
        }

        tdCls.nativeInit = { _, args, kwargs in
            let days = (args.count > 0 ? (try args.arg(0)) : kwargs["days"])?.asDouble ?? 0
            let secs = (args.count > 1 ? (try args.arg(1)) : kwargs["seconds"])?.asDouble ?? 0
            let micros = (args.count > 2 ? (try args.arg(2)) : kwargs["microseconds"])?.asDouble ?? 0
            let millis = (args.count > 3 ? (try args.arg(3)) : kwargs["milliseconds"])?.asDouble ?? 0
            let mins = (args.count > 4 ? (try args.arg(4)) : kwargs["minutes"])?.asDouble ?? 0
            let hrs = (args.count > 5 ? (try args.arg(5)) : kwargs["hours"])?.asDouble ?? 0
            let weeks = (args.count > 6 ? (try args.arg(6)) : kwargs["weeks"])?.asDouble ?? 0
            let total = (weeks * 7 + days) * 86400 + hrs * 3600 + mins * 60 + secs + millis / 1000.0 + micros / 1_000_000.0
            return try makeTimedelta(total)
        }
        tdCls.attributes["total_seconds"] = .nativeFunction(PyNativeFunction(name: "timedelta.total_seconds") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let s = i.nativeData as? Double else { return .float(0) }
            return .float(s)
        })
        tdCls.attributes["__add__"] = .nativeFunction(PyNativeFunction(name: "timedelta.__add__") { _, args, _ in
            guard case .instance(let a) = (try args.arg(0)), let sa = a.nativeData as? Double,
                  case .instance(let b) = (try args.arg(1)), let sb = b.nativeData as? Double else { return .string("__NotImplemented__") }
            return try makeTimedelta(sa + sb)
        })
        tdCls.attributes["__sub__"] = .nativeFunction(PyNativeFunction(name: "timedelta.__sub__") { _, args, _ in
            guard case .instance(let a) = (try args.arg(0)), let sa = a.nativeData as? Double,
                  case .instance(let b) = (try args.arg(1)), let sb = b.nativeData as? Double else { return .string("__NotImplemented__") }
            return try makeTimedelta(sa - sb)
        })
        tdCls.attributes["__eq__"] = .nativeFunction(PyNativeFunction(name: "timedelta.__eq__") { _, args, _ in
            guard case .instance(let a) = (try args.arg(0)), let sa = a.nativeData as? Double,
                  case .instance(let b) = (try args.arg(1)), let sb = b.nativeData as? Double else { return .bool(false) }
            return .bool(sa == sb)
        })
        tdCls.attributes["__lt__"] = .nativeFunction(PyNativeFunction(name: "timedelta.__lt__") { _, args, _ in
            guard case .instance(let a) = (try args.arg(0)), let sa = a.nativeData as? Double,
                  case .instance(let b) = (try args.arg(1)), let sb = b.nativeData as? Double else { throw PyRuntimeError.exception("TypeError", "unorderable") }
            return .bool(sa < sb)
        })
        tdCls.attributes["__repr__"] = .nativeFunction(PyNativeFunction(name: "timedelta.__repr__") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)) else { return .string("timedelta()") }
            return .string("datetime.timedelta(days=\(i.attributes["days"]?.str() ?? "0"), seconds=\(i.attributes["seconds"]?.str() ?? "0"))")
        })

        let utcTZ = TimeZone(secondsFromGMT: 0)!
        tzCls.attributes["utc"] = .instance(PyInstance(pyClass: tzCls, nativeData: utcTZ))

        func makeDateTime(_ date: Date, isDateOnly: Bool = false, tz: TimeZone = .current) -> PyValue {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = tz
            let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
            let cls = isDateOnly ? dateCls : dtCls
            let inst = PyInstance(pyClass: cls, nativeData: (date, tz))
            inst.attributes["year"] = .int(PyBigInt(c.year ?? 1970))
            inst.attributes["month"] = .int(PyBigInt(c.month ?? 1))
            inst.attributes["day"] = .int(PyBigInt(c.day ?? 1))
            if !isDateOnly {
                inst.attributes["hour"] = .int(PyBigInt(c.hour ?? 0))
                inst.attributes["minute"] = .int(PyBigInt(c.minute ?? 0))
                inst.attributes["second"] = .int(PyBigInt(c.second ?? 0))
                inst.attributes["microsecond"] = .int(PyBigInt((c.nanosecond ?? 0) / 1000))
            }
            return .instance(inst)
        }

        func installDateMethods(on cls: PyClass, dateOnly: Bool) {
            cls.attributes["weekday"] = .nativeFunction(PyNativeFunction(name: "weekday") { _, args, _ in
                guard case .instance(let i) = (try args.arg(0)), let (d, tz) = i.nativeData as? (Date, TimeZone) else { return .int(.zero) }
                var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
                let wd = cal.component(.weekday, from: d)
                return .int(PyBigInt((wd + 5) % 7))
            })
            cls.attributes["isoweekday"] = .nativeFunction(PyNativeFunction(name: "isoweekday") { _, args, _ in
                guard case .instance(let i) = (try args.arg(0)), let (d, tz) = i.nativeData as? (Date, TimeZone) else { return .int(.one) }
                var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
                let wd = cal.component(.weekday, from: d)
                return .int(PyBigInt(((wd + 5) % 7) + 1))
            })
            cls.attributes["strftime"] = .nativeFunction(PyNativeFunction(name: "strftime") { _, args, _ in
                guard case .instance(let i) = (try args.arg(0)), let (d, tz) = i.nativeData as? (Date, TimeZone) else { return .string("") }
                return .string(strftimeFormat((try args.arg(1)).str(), date: d, timeZone: tz))
            })
            cls.attributes["isoformat"] = .nativeFunction(PyNativeFunction(name: "isoformat") { _, args, _ in
                guard case .instance(let i) = (try args.arg(0)), let (d, tz) = i.nativeData as? (Date, TimeZone) else { return .string("") }
                let fmt = dateOnly ? "%Y-%m-%d" : "%Y-%m-%dT%H:%M:%S"
                return .string(strftimeFormat(fmt, date: d, timeZone: tz))
            })
            cls.attributes["timestamp"] = .nativeFunction(PyNativeFunction(name: "timestamp") { _, args, _ in
                guard case .instance(let i) = (try args.arg(0)), let (d, _) = i.nativeData as? (Date, TimeZone) else { return .float(0) }
                return .float(d.timeIntervalSince1970)
            })
            cls.attributes["__add__"] = .nativeFunction(PyNativeFunction(name: "__add__") { _, args, _ in
                guard case .instance(let a) = (try args.arg(0)), let (d, tz) = a.nativeData as? (Date, TimeZone),
                      case .instance(let b) = (try args.arg(1)), let delta = b.nativeData as? Double else { return .string("__NotImplemented__") }
                return makeDateTime(d.addingTimeInterval(delta), isDateOnly: dateOnly, tz: tz)
            })
            cls.attributes["__sub__"] = .nativeFunction(PyNativeFunction(name: "__sub__") { _, args, _ in
                guard case .instance(let a) = (try args.arg(0)), let (d1, tz) = a.nativeData as? (Date, TimeZone) else { return .string("__NotImplemented__") }
                if case .instance(let b) = (try args.arg(1)), let (d2, _) = b.nativeData as? (Date, TimeZone) {
                    return try makeTimedelta(d1.timeIntervalSince(d2))
                }
                if case .instance(let b) = (try args.arg(1)), let delta = b.nativeData as? Double {
                    return makeDateTime(d1.addingTimeInterval(-delta), isDateOnly: dateOnly, tz: tz)
                }
                return .string("__NotImplemented__")
            })
            cls.attributes["__eq__"] = .nativeFunction(PyNativeFunction(name: "__eq__") { _, args, _ in
                guard case .instance(let a) = (try args.arg(0)), let (d1, _) = a.nativeData as? (Date, TimeZone),
                      case .instance(let b) = (try args.arg(1)), let (d2, _) = b.nativeData as? (Date, TimeZone) else { return .bool(false) }
                return .bool(abs(d1.timeIntervalSince(d2)) < 1e-6)
            })
            cls.attributes["__lt__"] = .nativeFunction(PyNativeFunction(name: "__lt__") { _, args, _ in
                guard case .instance(let a) = (try args.arg(0)), let (d1, _) = a.nativeData as? (Date, TimeZone),
                      case .instance(let b) = (try args.arg(1)), let (d2, _) = b.nativeData as? (Date, TimeZone) else { throw PyRuntimeError.exception("TypeError", "unorderable") }
                return .bool(d1 < d2)
            })
            cls.attributes["__str__"] = .nativeFunction(PyNativeFunction(name: "__str__") { _, args, _ in
                guard case .instance(let i) = (try args.arg(0)), let (d, tz) = i.nativeData as? (Date, TimeZone) else { return .string("") }
                return .string(strftimeFormat(dateOnly ? "%Y-%m-%d" : "%Y-%m-%d %H:%M:%S", date: d, timeZone: tz))
            })
            cls.attributes["__repr__"] = cls.attributes["__str__"]
        }

        installDateMethods(on: dateCls, dateOnly: true)
        installDateMethods(on: dtCls, dateOnly: false)

        dateCls.nativeInit = { _, args, _ in
            guard args.count == 3, let y = (try args.arg(0)).asInt, let m = (try args.arg(1)).asInt, let d = (try args.arg(2)).asInt else {
                throw PyRuntimeError.exception("TypeError", "date(year, month, day) required")
            }
            var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
            guard let date = cal.date(from: DateComponents(year: y, month: m, day: d)) else {
                throw PyRuntimeError.exception("ValueError", "invalid date")
            }
            return makeDateTime(date, isDateOnly: true)
        }
        dateCls.attributes["today"] = .nativeFunction(PyNativeFunction(name: "date.today") { _, _, _ in
            let cal = Calendar(identifier: .gregorian)
            let start = cal.startOfDay(for: Date())
            return makeDateTime(start, isDateOnly: true)
        })
        dateCls.attributes["fromisoformat"] = .nativeFunction(PyNativeFunction(name: "date.fromisoformat") { _, args, _ in
            guard case .string(let s) = args.first else { throw PyRuntimeError.exception("TypeError", "string required") }
            let parts = s.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { throw PyRuntimeError.exception("ValueError", "Invalid isoformat string: '\(s)'") }
            var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
            guard let date = cal.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
                throw PyRuntimeError.exception("ValueError", "Invalid isoformat string: '\(s)'")
            }
            return makeDateTime(date, isDateOnly: true)
        })

        dtCls.nativeInit = { _, args, _ in
            guard args.count >= 3, let y = (try args.arg(0)).asInt, let m = (try args.arg(1)).asInt, let d = (try args.arg(2)).asInt else {
                throw PyRuntimeError.exception("TypeError", "datetime(year, month, day, ...) required")
            }
            let hr = args.count > 3 ? ((try args.arg(3)).asInt ?? 0) : 0
            let min = args.count > 4 ? ((try args.arg(4)).asInt ?? 0) : 0
            let sec = args.count > 5 ? ((try args.arg(5)).asInt ?? 0) : 0
            var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
            guard let date = cal.date(from: DateComponents(year: y, month: m, day: d, hour: hr, minute: min, second: sec)) else {
                throw PyRuntimeError.exception("ValueError", "invalid datetime")
            }
            return makeDateTime(date, isDateOnly: false)
        }
        dtCls.attributes["now"] = .nativeFunction(PyNativeFunction(name: "datetime.now") { _, args, _ in
            let tz: TimeZone
            if let first = args.first, case .instance(let i) = first, let t = i.nativeData as? TimeZone { tz = t }
            else { tz = .current }
            return makeDateTime(Date(), isDateOnly: false, tz: tz)
        })
        dtCls.attributes["utcnow"] = .nativeFunction(PyNativeFunction(name: "datetime.utcnow") { _, _, _ in
            makeDateTime(Date(), isDateOnly: false, tz: utcTZ)
        })
        dtCls.attributes["fromtimestamp"] = .nativeFunction(PyNativeFunction(name: "datetime.fromtimestamp") { _, args, _ in
            guard let ts = args.first?.asDouble else { throw PyRuntimeError.exception("TypeError", "timestamp required") }
            return makeDateTime(Date(timeIntervalSince1970: ts), isDateOnly: false)
        })
        dtCls.attributes["fromisoformat"] = .nativeFunction(PyNativeFunction(name: "datetime.fromisoformat") { _, args, _ in
            guard case .string(let s) = args.first else { throw PyRuntimeError.exception("TypeError", "string required") }
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = iso.date(from: s) { return makeDateTime(d, tz: utcTZ) }
            iso.formatOptions = [.withInternetDateTime]
            if let d = iso.date(from: s) { return makeDateTime(d, tz: utcTZ) }
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
                df.dateFormat = fmt
                if let d = df.date(from: s) { return makeDateTime(d) }
            }
            throw PyRuntimeError.exception("ValueError", "Invalid isoformat string: '\(s)'")
        })
        dtCls.attributes["strptime"] = .nativeFunction(PyNativeFunction(name: "datetime.strptime") { _, args, _ in
            guard args.count == 2, case .string(let text) = (try args.arg(0)), case .string(let fmt) = (try args.arg(1)) else {
                throw PyRuntimeError.exception("TypeError", "strptime(date_string, format) required")
            }
            var tmVal = tm()
            guard text.withCString({ tPtr in fmt.withCString({ fPtr in strptime(tPtr, fPtr, &tmVal) }) }) != nil else {
                throw PyRuntimeError.exception("ValueError", "time data '\(text)' does not match format '\(fmt)'")
            }
            var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
            let comps = DateComponents(
                year: Int(tmVal.tm_year) + 1900, month: Int(tmVal.tm_mon) + 1, day: Int(tmVal.tm_mday),
                hour: Int(tmVal.tm_hour), minute: Int(tmVal.tm_min), second: Int(tmVal.tm_sec)
            )
            guard let date = cal.date(from: comps) else { throw PyRuntimeError.exception("ValueError", "invalid parsed date") }
            return makeDateTime(date)
        })

        return PyModule(name: "datetime", attributes: [
            "datetime": .classObject(dtCls),
            "date": .classObject(dateCls),
            "timedelta": .classObject(tdCls),
            "timezone": .classObject(tzCls),
            "UTC": .instance(PyInstance(pyClass: tzCls, nativeData: utcTZ))
        ])
    }

    // MARK: - json

    private static func buildJSONModule(runtime: PythonRuntime) -> PyModule {
        let decodeErr = PyClass(name: "JSONDecodeError", bases: [runtime.exceptionClasses["ValueError"]!])

        func toJSONObject(_ val: PyValue, depth: Int = 0) throws -> Any {
            var budget = 1_000_000
            return try toJSONObject(val, depth: depth, budget: &budget)
        }

        func toJSONObject(_ val: PyValue, depth: Int, budget: inout Int) throws -> Any {
            guard depth < 500 else {
                throw PyRuntimeError.exception("ValueError", "Circular reference detected (or nesting too deep)")
            }
            budget -= 1
            guard budget >= 0 else { throw PyRuntimeError.exception("ValueError", "object too large to serialize") }
            switch val {
            case .none: return NSNull()
            case .bool(let b): return b
            case .int(let n):
                if let small = n.int64Value { return NSNumber(value: small) }
                // JSONSerialization raises an uncatchable ObjC exception on non-finite numbers.
                guard n.doubleValue.isFinite else { throw PyRuntimeError.exception("OverflowError", "int too large to serialize as JSON") }
                return NSNumber(value: n.doubleValue)
            case .float(let f):
                guard f.isFinite else { throw PyRuntimeError.exception("ValueError", "Out of range float values are not JSON compliant") }
                return NSNumber(value: f)
            case .string(let s): return s
            case .list(let l):
                var out: [Any] = []
                for item in l.items { out.append(try toJSONObject(item, depth: depth + 1, budget: &budget)) }
                return out
            case .tuple(let t):
                var out: [Any] = []
                for item in t { out.append(try toJSONObject(item, depth: depth + 1, budget: &budget)) }
                return out
            case .dict(let d):
                var obj: [String: Any] = [:]
                for e in d.allEntries { obj[e.key.str()] = try toJSONObject(e.value, depth: depth + 1, budget: &budget) }
                return obj
            default:
                throw PyRuntimeError.exception("TypeError", "Object of type \(val.typeName) is not JSON serializable")
            }
        }

        func fromJSONObject(_ obj: Any) -> PyValue {
            if obj is NSNull { return .none }
            if let num = obj as? NSNumber {
                if CFGetTypeID(num) == CFBooleanGetTypeID() { return .bool(num.boolValue) }
                let str = num.stringValue
                if !str.contains(".") && !str.contains("e") && !str.contains("E") {
                    return .int(PyBigInt(num.int64Value))
                }
                return .float(num.doubleValue)
            }
            if let s = obj as? String { return .string(s) }
            if let arr = obj as? [Any] { return .list(PyList(arr.map(fromJSONObject))) }
            if let dict = obj as? [String: Any] {
                let pyDict = PyDict()
                for (k, v) in dict.sorted(by: { $0.key < $1.key }) {
                    try? pyDict.set(.string(k), to: fromJSONObject(v))
                }
                return .dict(pyDict)
            }
            return .none
        }

        let loads = PyNativeFunction(name: "json.loads") { _, args, _ in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "loads() missing string") }
            let data: Data
            if case .bytes(let b) = first { data = Data(b) }
            else if case .string(let s) = first { data = Data(s.utf8) }
            else { throw PyRuntimeError.exception("TypeError", "the JSON object must be str or bytes") }
            do {
                let parsed = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
                return fromJSONObject(parsed)
            } catch {
                throw PyRuntimeError.exception("JSONDecodeError", error.localizedDescription)
            }
        }

        let dumps = PyNativeFunction(name: "json.dumps") { _, args, kwargs in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "dumps() missing object") }
            let obj = try toJSONObject(first)
            var options: JSONSerialization.WritingOptions = [.fragmentsAllowed]
            if kwargs["indent"] != nil && { if case .none = kwargs["indent"]! { return false }; return true }() {
                options.insert(.prettyPrinted)
            }
            if kwargs["sort_keys"]?.isTruthy == true {
                options.insert(.sortedKeys)
            }
            let data = try JSONSerialization.data(withJSONObject: obj, options: options)
            return .string(String(decoding: data, as: UTF8.self))
        }

        return PyModule(name: "json", attributes: [
            "loads": .nativeFunction(loads),
            "dumps": .nativeFunction(dumps),
            "JSONDecodeError": .classObject(decodeErr)
        ])
    }

    // MARK: - re

    private static func buildReModule() -> PyModule {
        let matchCls = PyClass(name: "Match")
        let patternCls = PyClass(name: "Pattern")

        struct MatchData {
            let text: NSString
            let result: NSTextCheckingResult
        }

        func makeMatch(_ result: NSTextCheckingResult, in text: String) -> PyValue {
            .instance(PyInstance(pyClass: matchCls, nativeData: MatchData(text: text as NSString, result: result)))
        }

        matchCls.attributes["group"] = .nativeFunction(PyNativeFunction(name: "Match.group") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let data = i.nativeData as? MatchData else { return .none }
            func getGroup(_ idx: Int) throws -> PyValue {
                guard idx >= 0 && idx < data.result.numberOfRanges else { throw PyRuntimeError.exception("IndexError", "no such group") }
                let r = data.result.range(at: idx)
                if r.location == NSNotFound { return .none }
                return .string(data.text.substring(with: r))
            }
            if args.count == 1 { return try getGroup(0) }
            if args.count == 2 { return try getGroup((try args.arg(1)).asInt ?? 0) }
            return .tuple(try args.dropFirst().map { try getGroup($0.asInt ?? 0) })
        })
        matchCls.attributes["groups"] = .nativeFunction(PyNativeFunction(name: "Match.groups") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let data = i.nativeData as? MatchData else { return .tuple([]) }
            let def = args.count > 1 ? (try args.arg(1)) : .none
            var out: [PyValue] = []
            for g in 1..<data.result.numberOfRanges {
                let r = data.result.range(at: g)
                out.append(r.location == NSNotFound ? def : .string(data.text.substring(with: r)))
            }
            return .tuple(out)
        })
        matchCls.attributes["start"] = .nativeFunction(PyNativeFunction(name: "Match.start") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let data = i.nativeData as? MatchData else { return .int(.zero) }
            let g = args.count > 1 ? ((try args.arg(1)).asInt ?? 0) : 0
            guard g >= 0 && g < data.result.numberOfRanges else { throw PyRuntimeError.exception("IndexError", "no such group") }
            let r = data.result.range(at: g)
            return .int(PyBigInt(r.location == NSNotFound ? -1 : r.location))
        })
        matchCls.attributes["end"] = .nativeFunction(PyNativeFunction(name: "Match.end") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let data = i.nativeData as? MatchData else { return .int(.zero) }
            let g = args.count > 1 ? ((try args.arg(1)).asInt ?? 0) : 0
            guard g >= 0 && g < data.result.numberOfRanges else { throw PyRuntimeError.exception("IndexError", "no such group") }
            let r = data.result.range(at: g)
            return .int(PyBigInt(r.location == NSNotFound ? -1 : r.location + r.length))
        })
        matchCls.attributes["span"] = .nativeFunction(PyNativeFunction(name: "Match.span") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let data = i.nativeData as? MatchData else { return .tuple([.int(.zero), .int(.zero)]) }
            let g = args.count > 1 ? ((try args.arg(1)).asInt ?? 0) : 0
            guard g >= 0 && g < data.result.numberOfRanges else { throw PyRuntimeError.exception("IndexError", "no such group") }
            let r = data.result.range(at: g)
            if r.location == NSNotFound { return .tuple([.int(PyBigInt(-1)), .int(PyBigInt(-1))]) }
            return .tuple([.int(PyBigInt(r.location)), .int(PyBigInt(r.location + r.length))])
        })

        func compileRegex(_ pat: PyValue, flags: Int) throws -> NSRegularExpression {
            if case .instance(let i) = pat, let regex = i.nativeData as? NSRegularExpression { return regex }
            guard case .string(let s) = pat else { throw PyRuntimeError.exception("TypeError", "pattern must be string") }
            var opts: NSRegularExpression.Options = []
            if (flags & 2) != 0 { opts.insert(.caseInsensitive) }
            if (flags & 8) != 0 { opts.insert(.anchorsMatchLines) }
            if (flags & 16) != 0 { opts.insert(.dotMatchesLineSeparators) }
            if (flags & 64) != 0 { opts.insert(.allowCommentsAndWhitespace) }
            do { return try NSRegularExpression(pattern: s, options: opts) }
            catch { throw PyRuntimeError.exception("ValueError", "invalid regex: \(error.localizedDescription)") }
        }

        func doSearch(_ regex: NSRegularExpression, text: String) throws -> PyValue {
            let ns = text as NSString
            guard let m = try regex.boundedMatches(in: text, range: NSRange(location: 0, length: ns.length), limit: 1).first else { return .none }
            return makeMatch(m, in: text)
        }
        func doMatch(_ regex: NSRegularExpression, text: String) throws -> PyValue {
            let ns = text as NSString
            guard let m = try regex.boundedMatches(in: text, options: [.anchored], range: NSRange(location: 0, length: ns.length), limit: 1).first else { return .none }
            return makeMatch(m, in: text)
        }
        func doFullMatch(_ regex: NSRegularExpression, text: String) throws -> PyValue {
            let ns = text as NSString
            let full = NSRange(location: 0, length: ns.length)
            guard let m = try regex.boundedMatches(in: text, options: [.anchored], range: full, limit: 1).first, m.range == full else { return .none }
            return makeMatch(m, in: text)
        }
        func doFindAll(_ regex: NSRegularExpression, text: String) throws -> PyValue {
            let ns = text as NSString
            let matches = try regex.boundedMatches(in: text, range: NSRange(location: 0, length: ns.length))
            var out: [PyValue] = []
            for m in matches {
                if m.numberOfRanges == 1 {
                    out.append(.string(ns.substring(with: m.range)))
                } else if m.numberOfRanges == 2 {
                    let r = m.range(at: 1)
                    out.append(.string(r.location == NSNotFound ? "" : ns.substring(with: r)))
                } else {
                    var tup: [PyValue] = []
                    for g in 1..<m.numberOfRanges {
                        let r = m.range(at: g)
                        tup.append(.string(r.location == NSNotFound ? "" : ns.substring(with: r)))
                    }
                    out.append(.tuple(tup))
                }
            }
            return .list(PyList(out))
        }
        func doSub(_ rt: PythonRuntime, _ regex: NSRegularExpression, repl: PyValue, text: String, count: Int) throws -> (String, Int) {
            let ns = text as NSString
            let matches = try regex.boundedMatches(in: text, range: NSRange(location: 0, length: ns.length))
            let limit = count > 0 ? min(count, matches.count) : matches.count
            var out = ""
            var lastLoc = 0
            for i in 0..<limit {
                let m = matches[i]
                out += ns.substring(with: NSRange(location: lastLoc, length: m.range.location - lastLoc))
                if case .string(let template) = repl {
                    // Translate Python \1 backreferences to NSRegularExpression $1
                    let nsTemplate = template.replacingOccurrences(of: #"\\(\d+)"#, with: "$$1", options: .regularExpression)
                    out += regex.replacementString(for: m, in: text, offset: 0, template: nsTemplate)
                } else {
                    let res = try rt.callValue(repl, args: [makeMatch(m, in: text)], kwargs: [:])
                    out += try rt.strValue(res)
                }
                lastLoc = m.range.location + m.range.length
                guard out.utf8.count <= PythonRuntime.maxStringBytes else { throw PyRuntimeError.exception("MemoryError", "substituted string too large") }
            }
            out += ns.substring(from: lastLoc)
            return (out, limit)
        }
        func doSplit(_ regex: NSRegularExpression, text: String, maxsplit: Int) throws -> PyValue {
            let ns = text as NSString
            let matches = try regex.boundedMatches(in: text, range: NSRange(location: 0, length: ns.length))
            var out: [PyValue] = []
            var lastLoc = 0
            var splits = 0
            for m in matches {
                if maxsplit > 0 && splits >= maxsplit { break }
                out.append(.string(ns.substring(with: NSRange(location: lastLoc, length: m.range.location - lastLoc))))
                lastLoc = m.range.location + m.range.length
                splits += 1
            }
            out.append(.string(ns.substring(from: lastLoc)))
            return .list(PyList(out))
        }

        patternCls.attributes["search"] = .nativeFunction(PyNativeFunction(name: "Pattern.search") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let r = i.nativeData as? NSRegularExpression else { return .none }
            return try doSearch(r, text: (try args.arg(1)).str())
        })
        patternCls.attributes["match"] = .nativeFunction(PyNativeFunction(name: "Pattern.match") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let r = i.nativeData as? NSRegularExpression else { return .none }
            return try doMatch(r, text: (try args.arg(1)).str())
        })
        patternCls.attributes["fullmatch"] = .nativeFunction(PyNativeFunction(name: "Pattern.fullmatch") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let r = i.nativeData as? NSRegularExpression else { return .none }
            return try doFullMatch(r, text: (try args.arg(1)).str())
        })
        patternCls.attributes["findall"] = .nativeFunction(PyNativeFunction(name: "Pattern.findall") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let r = i.nativeData as? NSRegularExpression else { return .list(PyList()) }
            return try doFindAll(r, text: (try args.arg(1)).str())
        })
        patternCls.attributes["sub"] = .nativeFunction(PyNativeFunction(name: "Pattern.sub") { rt, args, kwargs in
            guard case .instance(let i) = (try args.arg(0)), let r = i.nativeData as? NSRegularExpression else { return .string("") }
            let count = (args.count > 3 ? (try args.arg(3)) : kwargs["count"])?.asInt ?? 0
            return .string(try doSub(rt, r, repl: (try args.arg(1)), text: (try args.arg(2)).str(), count: count).0)
        })
        patternCls.attributes["split"] = .nativeFunction(PyNativeFunction(name: "Pattern.split") { _, args, kwargs in
            guard case .instance(let i) = (try args.arg(0)), let r = i.nativeData as? NSRegularExpression else { return .list(PyList()) }
            let maxs = (args.count > 2 ? (try args.arg(2)) : kwargs["maxsplit"])?.asInt ?? 0
            return try doSplit(r, text: (try args.arg(1)).str(), maxsplit: maxs)
        })

        var attrs: [String: PyValue] = [
            "IGNORECASE": .int(PyBigInt(2)), "I": .int(PyBigInt(2)),
            "MULTILINE": .int(PyBigInt(8)), "M": .int(PyBigInt(8)),
            "DOTALL": .int(PyBigInt(16)), "S": .int(PyBigInt(16)),
            "VERBOSE": .int(PyBigInt(64)), "X": .int(PyBigInt(64))
        ]
        attrs["compile"] = .nativeFunction(PyNativeFunction(name: "re.compile") { _, args, kwargs in
            let flags = (args.count > 1 ? (try args.arg(1)) : kwargs["flags"])?.asInt ?? 0
            let regex = try compileRegex((try args.arg(0)), flags: flags)
            let inst = PyInstance(pyClass: patternCls, nativeData: regex)
            inst.attributes["pattern"] = .string(regex.pattern)
            return .instance(inst)
        })
        attrs["search"] = .nativeFunction(PyNativeFunction(name: "re.search") { _, args, kwargs in
            let flags = (args.count > 2 ? (try args.arg(2)) : kwargs["flags"])?.asInt ?? 0
            return try doSearch(try compileRegex((try args.arg(0)), flags: flags), text: (try args.arg(1)).str())
        })
        attrs["match"] = .nativeFunction(PyNativeFunction(name: "re.match") { _, args, kwargs in
            let flags = (args.count > 2 ? (try args.arg(2)) : kwargs["flags"])?.asInt ?? 0
            return try doMatch(try compileRegex((try args.arg(0)), flags: flags), text: (try args.arg(1)).str())
        })
        attrs["fullmatch"] = .nativeFunction(PyNativeFunction(name: "re.fullmatch") { _, args, kwargs in
            let flags = (args.count > 2 ? (try args.arg(2)) : kwargs["flags"])?.asInt ?? 0
            return try doFullMatch(try compileRegex((try args.arg(0)), flags: flags), text: (try args.arg(1)).str())
        })
        attrs["findall"] = .nativeFunction(PyNativeFunction(name: "re.findall") { _, args, kwargs in
            let flags = (args.count > 2 ? (try args.arg(2)) : kwargs["flags"])?.asInt ?? 0
            return try doFindAll(try compileRegex((try args.arg(0)), flags: flags), text: (try args.arg(1)).str())
        })
        attrs["finditer"] = .nativeFunction(PyNativeFunction(name: "re.finditer") { _, args, kwargs in
            let flags = (args.count > 2 ? (try args.arg(2)) : kwargs["flags"])?.asInt ?? 0
            let regex = try compileRegex((try args.arg(0)), flags: flags)
            let text = (try args.arg(1)).str()
            let matches = try regex.boundedMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            return .iterator(PyIterator(array: matches.map { makeMatch($0, in: text) }))
        })
        attrs["sub"] = .nativeFunction(PyNativeFunction(name: "re.sub") { rt, args, kwargs in
            let count = (args.count > 3 ? (try args.arg(3)) : kwargs["count"])?.asInt ?? 0
            let flags = (args.count > 4 ? (try args.arg(4)) : kwargs["flags"])?.asInt ?? 0
            let regex = try compileRegex((try args.arg(0)), flags: flags)
            return .string(try doSub(rt, regex, repl: (try args.arg(1)), text: (try args.arg(2)).str(), count: count).0)
        })
        attrs["subn"] = .nativeFunction(PyNativeFunction(name: "re.subn") { rt, args, kwargs in
            let count = (args.count > 3 ? (try args.arg(3)) : kwargs["count"])?.asInt ?? 0
            let flags = (args.count > 4 ? (try args.arg(4)) : kwargs["flags"])?.asInt ?? 0
            let regex = try compileRegex((try args.arg(0)), flags: flags)
            let (out, n) = try doSub(rt, regex, repl: (try args.arg(1)), text: (try args.arg(2)).str(), count: count)
            return .tuple([.string(out), .int(PyBigInt(n))])
        })
        attrs["split"] = .nativeFunction(PyNativeFunction(name: "re.split") { _, args, kwargs in
            let maxs = (args.count > 2 ? (try args.arg(2)) : kwargs["maxsplit"])?.asInt ?? 0
            let flags = (args.count > 3 ? (try args.arg(3)) : kwargs["flags"])?.asInt ?? 0
            return try doSplit(try compileRegex((try args.arg(0)), flags: flags), text: (try args.arg(1)).str(), maxsplit: maxs)
        })
        attrs["escape"] = .nativeFunction(PyNativeFunction(name: "re.escape") { _, args, _ in
            .string(NSRegularExpression.escapedPattern(for: (try args.arg(0)).str()))
        })
        return PyModule(name: "re", attributes: attrs)
    }

    // MARK: - string

    private static func buildStringModule() -> PyModule {
        let lower = "abcdefghijklmnopqrstuvwxyz"
        let upper = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        let digits = "0123456789"
        let punct = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"
        let ws = " \t\n\r\u{000B}\u{000C}"
        return PyModule(name: "string", attributes: [
            "ascii_lowercase": .string(lower),
            "ascii_uppercase": .string(upper),
            "ascii_letters": .string(lower + upper),
            "digits": .string(digits),
            "hexdigits": .string(digits + "abcdefABCDEF"),
            "octdigits": .string("01234567"),
            "punctuation": .string(punct),
            "whitespace": .string(ws),
            "printable": .string(digits + lower + upper + punct + ws),
            "capwords": .nativeFunction(PyNativeFunction(name: "string.capwords") { _, args, _ in
                let s = (try args.arg(0)).str()
                return .string(s.split(whereSeparator: \.isWhitespace).map { $0.capitalized }.joined(separator: " "))
            })
        ])
    }

    // MARK: - io

    private static func buildIOModule() -> PyModule {
        final class StringBuffer {
            var text: String
            var pos: Int = 0
            init(_ text: String = "") { self.text = text }
        }
        let sioCls = PyClass(name: "StringIO")
        sioCls.nativeInit = { _, args, _ in
            let initial = args.first?.str() ?? ""
            return .instance(PyInstance(pyClass: sioCls, nativeData: StringBuffer(initial)))
        }
        sioCls.attributes["write"] = .nativeFunction(PyNativeFunction(name: "StringIO.write") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let buf = i.nativeData as? StringBuffer else { return .int(.zero) }
            let s = (try args.arg(1)).str()
            guard buf.text.utf8.count + s.utf8.count <= PythonRuntime.maxStringBytes else { throw PyRuntimeError.exception("MemoryError", "StringIO buffer too large") }
            buf.text.append(s)
            buf.pos = buf.text.count
            return .int(PyBigInt(s.count))
        })
        sioCls.attributes["getvalue"] = .nativeFunction(PyNativeFunction(name: "StringIO.getvalue") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let buf = i.nativeData as? StringBuffer else { return .string("") }
            return .string(buf.text)
        })
        sioCls.attributes["read"] = .nativeFunction(PyNativeFunction(name: "StringIO.read") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let buf = i.nativeData as? StringBuffer else { return .string("") }
            let chars = Array(buf.text)
            let start = min(buf.pos, chars.count)
            let size = args.count > 1 ? (try args.arg(1)).asInt : nil
            let end = size.map { start + min(chars.count - start, max(0, $0)) } ?? chars.count
            buf.pos = end
            return .string(String(chars[start..<end]))
        })
        sioCls.attributes["readlines"] = .nativeFunction(PyNativeFunction(name: "StringIO.readlines") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let buf = i.nativeData as? StringBuffer else { return .list(PyList()) }
            let lines = buf.text.components(separatedBy: "\n").map { PyValue.string($0) }
            buf.pos = buf.text.count
            return .list(PyList(lines))
        })
        sioCls.attributes["seek"] = .nativeFunction(PyNativeFunction(name: "StringIO.seek") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let buf = i.nativeData as? StringBuffer else { return .int(.zero) }
            buf.pos = max(0, (try args.arg(1)).asInt ?? 0)
            return .int(PyBigInt(buf.pos))
        })
        sioCls.attributes["__iter__"] = .nativeFunction(PyNativeFunction(name: "StringIO.__iter__") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let buf = i.nativeData as? StringBuffer else { return .iterator(PyIterator(array: [])) }
            let lines = buf.text.split(separator: "\n", omittingEmptySubsequences: false).map { PyValue.string(String($0)) }
            return .iterator(PyIterator(array: lines))
        })
        sioCls.attributes["__enter__"] = .nativeFunction(PyNativeFunction(name: "__enter__") { _, args, _ in (try args.arg(0)) })
        sioCls.attributes["__exit__"] = .nativeFunction(PyNativeFunction(name: "__exit__") { _, _, _ in .bool(false) })
        sioCls.attributes["close"] = .nativeFunction(PyNativeFunction(name: "close") { _, _, _ in .none })

        return PyModule(name: "io", attributes: ["StringIO": .classObject(sioCls)])
    }

    // MARK: - csv

    private static func buildCSVModule() -> PyModule {
        func parseCSVLine(_ line: String, delimiter: Character) -> [String] {
            var fields: [String] = []
            var cur = ""
            var inQuotes = false
            let chars = Array(line.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n")))
            var i = 0
            while i < chars.count {
                let c = chars[i]
                if inQuotes {
                    if c == "\"" {
                        if i + 1 < chars.count && chars[i + 1] == "\"" {
                            cur.append("\""); i += 2; continue
                        }
                        inQuotes = false
                    } else {
                        cur.append(c)
                    }
                } else {
                    if c == "\"" { inQuotes = true }
                    else if c == delimiter { fields.append(cur); cur = "" }
                    else { cur.append(c) }
                }
                i += 1
            }
            fields.append(cur)
            return fields
        }

        let reader = PyNativeFunction(name: "csv.reader") { rt, args, kwargs in
            let delim = kwargs["delimiter"]?.str().first ?? ","
            let lines = try rt.collectIterable((try args.arg(0))).map { $0.str() }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let rows = lines.map { PyValue.list(PyList(parseCSVLine($0, delimiter: delim).map { .string($0) })) }
            return .iterator(PyIterator(array: rows))
        }

        let dictReader = PyNativeFunction(name: "csv.DictReader") { rt, args, kwargs in
            let delim = kwargs["delimiter"]?.str().first ?? ","
            let lines = try rt.collectIterable((try args.arg(0))).map { $0.str() }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard let headerLine = lines.first else { return .iterator(PyIterator(array: [])) }
            let headers = parseCSVLine(headerLine, delimiter: delim)
            var dicts: [PyValue] = []
            for line in lines.dropFirst() {
                let cols = parseCSVLine(line, delimiter: delim)
                let d = PyDict()
                for (i, h) in headers.enumerated() {
                    try d.set(.string(h), to: .string(i < cols.count ? cols[i] : ""))
                }
                dicts.append(.dict(d))
            }
            return .iterator(PyIterator(array: dicts))
        }

        return PyModule(name: "csv", attributes: [
            "reader": .nativeFunction(reader),
            "DictReader": .nativeFunction(dictReader)
        ])
    }

    // MARK: - base64

    private static func buildBase64Module() -> PyModule {
        func toBytes(_ v: PyValue) throws -> Data {
            if case .bytes(let b) = v { return Data(b) }
            if case .string(let s) = v { return Data(s.utf8) }
            throw PyRuntimeError.exception("TypeError", "bytes-like object is required")
        }
        return PyModule(name: "base64", attributes: [
            "b64encode": .nativeFunction(PyNativeFunction(name: "b64encode") { _, args, _ in
                .bytes(Array(try toBytes((try args.arg(0))).base64EncodedData()))
            }),
            "b64decode": .nativeFunction(PyNativeFunction(name: "b64decode") { _, args, _ in
                let raw = String(decoding: try toBytes((try args.arg(0))), as: UTF8.self)
                guard let decoded = Data(base64Encoded: raw, options: [.ignoreUnknownCharacters]) else {
                    throw PyRuntimeError.exception("ValueError", "Invalid base64-encoded string")
                }
                return .bytes(Array(decoded))
            }),
            "urlsafe_b64encode": .nativeFunction(PyNativeFunction(name: "urlsafe_b64encode") { _, args, _ in
                let s = try toBytes((try args.arg(0))).base64EncodedString()
                    .replacingOccurrences(of: "+", with: "-")
                    .replacingOccurrences(of: "/", with: "_")
                return .bytes(Array(s.utf8))
            }),
            "urlsafe_b64decode": .nativeFunction(PyNativeFunction(name: "urlsafe_b64decode") { _, args, _ in
                var s = String(decoding: try toBytes((try args.arg(0))), as: UTF8.self)
                    .replacingOccurrences(of: "-", with: "+")
                    .replacingOccurrences(of: "_", with: "/")
                while s.count % 4 != 0 { s.append("=") }
                guard let decoded = Data(base64Encoded: s) else { throw PyRuntimeError.exception("ValueError", "Invalid base64") }
                return .bytes(Array(decoded))
            })
        ])
    }

    // MARK: - hashlib

    private static func buildHashlibModule() -> PyModule {
        final class HashBuffer {
            let algorithm: String
            var data = Data()
            init(algorithm: String, initial: Data) { self.algorithm = algorithm; self.data = initial }
            func digestBytes() -> [UInt8] {
                switch algorithm {
                case "md5": Array(Insecure.MD5.hash(data: data))
                case "sha1": Array(Insecure.SHA1.hash(data: data))
                case "sha256": Array(SHA256.hash(data: data))
                case "sha384": Array(SHA384.hash(data: data))
                case "sha512": Array(SHA512.hash(data: data))
                default: Array(SHA256.hash(data: data))
                }
            }
        }
        let hashCls = PyClass(name: "Hash")
        hashCls.attributes["update"] = .nativeFunction(PyNativeFunction(name: "Hash.update") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let buf = i.nativeData as? HashBuffer else { return .none }
            if case .bytes(let b) = (try args.arg(1)) {
                guard buf.data.count + b.count <= PythonRuntime.maxStringBytes else { throw PyRuntimeError.exception("MemoryError", "hash input too large") }
                buf.data.append(contentsOf: b)
            }
            else { throw PyRuntimeError.exception("TypeError", "Strings must be encoded before hashing") }
            return .none
        })
        hashCls.attributes["digest"] = .nativeFunction(PyNativeFunction(name: "Hash.digest") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let buf = i.nativeData as? HashBuffer else { return .bytes([]) }
            return .bytes(buf.digestBytes())
        })
        hashCls.attributes["hexdigest"] = .nativeFunction(PyNativeFunction(name: "Hash.hexdigest") { _, args, _ in
            guard case .instance(let i) = (try args.arg(0)), let buf = i.nativeData as? HashBuffer else { return .string("") }
            return .string(buf.digestBytes().map { String(format: "%02x", $0) }.joined())
        })

        var attrs: [String: PyValue] = [:]
        for alg in ["md5", "sha1", "sha256", "sha384", "sha512"] {
            attrs[alg] = .nativeFunction(PyNativeFunction(name: "hashlib.\(alg)") { _, args, _ in
                var initData = Data()
                if let first = args.first {
                    guard case .bytes(let b) = first else { throw PyRuntimeError.exception("TypeError", "Strings must be encoded before hashing") }
                    initData = Data(b)
                }
                return .instance(PyInstance(pyClass: hashCls, nativeData: HashBuffer(algorithm: alg, initial: initData)))
            })
        }
        return PyModule(name: "hashlib", attributes: attrs)
    }

    // MARK: - urllib.parse

    private static func buildUrllibParseModule() -> PyModule {
        let parseResultCls = PyClass(name: "ParseResult")
        return PyModule(name: "urllib.parse", attributes: [
            "quote": .nativeFunction(PyNativeFunction(name: "quote") { _, args, kwargs in
                let safe = (args.count > 1 ? (try args.arg(1)) : kwargs["safe"])?.str() ?? "/"
                var allowed = CharacterSet.alphanumerics
                allowed.insert(charactersIn: "-._~" + safe)
                return .string((try args.arg(0)).str().addingPercentEncoding(withAllowedCharacters: allowed) ?? args[0].str())
            }),
            "unquote": .nativeFunction(PyNativeFunction(name: "unquote") { _, args, _ in
                .string((try args.arg(0)).str().removingPercentEncoding ?? args[0].str())
            }),
            "quote_plus": .nativeFunction(PyNativeFunction(name: "quote_plus") { _, args, _ in
                var allowed = CharacterSet.alphanumerics
                allowed.insert(charactersIn: "-._~")
                let enc = (try args.arg(0)).str().addingPercentEncoding(withAllowedCharacters: allowed)?.replacingOccurrences(of: "%20", with: "+") ?? args[0].str()
                return .string(enc)
            }),
            "unquote_plus": .nativeFunction(PyNativeFunction(name: "unquote_plus") { _, args, _ in
                let replaced = (try args.arg(0)).str().replacingOccurrences(of: "+", with: " ")
                return .string(replaced.removingPercentEncoding ?? replaced)
            }),
            "urlparse": .nativeFunction(PyNativeFunction(name: "urlparse") { _, args, _ in
                let raw = (try args.arg(0)).str()
                let comp = URLComponents(string: raw)
                let inst = PyInstance(pyClass: parseResultCls)
                inst.attributes["scheme"] = .string(comp?.scheme ?? "")
                inst.attributes["netloc"] = .string(comp?.host.map { h in comp?.port.map { "\(h):\($0)" } ?? h } ?? "")
                inst.attributes["path"] = .string(comp?.path ?? "")
                inst.attributes["query"] = .string(comp?.percentEncodedQuery ?? "")
                inst.attributes["fragment"] = .string(comp?.fragment ?? "")
                return .instance(inst)
            }),
            "urljoin": .nativeFunction(PyNativeFunction(name: "urljoin") { _, args, _ in
                guard let base = URL(string: (try args.arg(0)).str()), let joined = URL(string: (try args.arg(1)).str(), relativeTo: base)?.absoluteURL else {
                    return .string((try args.arg(1)).str())
                }
                return .string(joined.absoluteString)
            }),
            "parse_qs": .nativeFunction(PyNativeFunction(name: "parse_qs") { _, args, _ in
                let d = PyDict()
                let comps = URLComponents(string: "https://x.invalid/?" + (try args.arg(0)).str())
                for item in comps?.queryItems ?? [] {
                    let key = PyValue.string(item.name)
                    let val = PyValue.string(item.value ?? "")
                    if let existing = try d.get(key), case .list(let l) = existing {
                        l.items.append(val)
                    } else {
                        try d.set(key, to: .list(PyList([val])))
                    }
                }
                return .dict(d)
            })
        ])
    }

    // MARK: - copy, textwrap, pprint, sys, typing, dataclasses, enum

    private static func buildCopyModule() -> PyModule {
        func deepCopy(_ v: PyValue, depth: Int = 0) throws -> PyValue {
            guard depth < 64 else { throw PyRuntimeError.exception("RecursionError", "maximum recursion depth exceeded in deepcopy") }
            switch v {
            case .list(let l): return .list(PyList(try l.items.map { try deepCopy($0, depth: depth + 1) }))
            case .tuple(let t): return .tuple(try t.map { try deepCopy($0, depth: depth + 1) })
            case .dict(let d):
                let nd = PyDict()
                for e in d.allEntries { try nd.set(try deepCopy(e.key, depth: depth + 1), to: try deepCopy(e.value, depth: depth + 1)) }
                return .dict(nd)
            case .set(let s):
                return .set(try PySet(try s.elements.map { try deepCopy($0, depth: depth + 1) }, frozen: s.isFrozen))
            default: return v
            }
        }
        return PyModule(name: "copy", attributes: [
            "copy": .nativeFunction(PyNativeFunction(name: "copy.copy") { _, args, _ in
                switch (try args.arg(0)) {
                case .list(let l): return .list(PyList(l.items))
                case .dict(let d): return .dict(d.copy())
                case .set(let s): return .set(try PySet(s.elements, frozen: s.isFrozen))
                default: return (try args.arg(0))
                }
            }),
            "deepcopy": .nativeFunction(PyNativeFunction(name: "copy.deepcopy") { _, args, _ in try deepCopy((try args.arg(0))) })
        ])
    }

    private static func buildTextwrapModule() -> PyModule {
        func wrapText(_ text: String, width: Int) -> [String] {
            let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
            var lines: [String] = []
            var cur = ""
            for w in words {
                if cur.isEmpty { cur = w }
                else if cur.count + 1 + w.count <= width { cur += " " + w }
                else { lines.append(cur); cur = w }
            }
            if !cur.isEmpty { lines.append(cur) }
            return lines
        }
        return PyModule(name: "textwrap", attributes: [
            "wrap": .nativeFunction(PyNativeFunction(name: "textwrap.wrap") { _, args, kwargs in
                let w = (args.count > 1 ? (try args.arg(1)) : kwargs["width"])?.asInt ?? 70
                return .list(PyList(wrapText((try args.arg(0)).str(), width: max(1, w)).map { .string($0) }))
            }),
            "fill": .nativeFunction(PyNativeFunction(name: "textwrap.fill") { _, args, kwargs in
                let w = (args.count > 1 ? (try args.arg(1)) : kwargs["width"])?.asInt ?? 70
                return .string(wrapText((try args.arg(0)).str(), width: max(1, w)).joined(separator: "\n"))
            }),
            "dedent": .nativeFunction(PyNativeFunction(name: "textwrap.dedent") { _, args, _ in
                let lines = (try args.arg(0)).str().components(separatedBy: "\n")
                let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                let minIndent = nonEmpty.map { $0.prefix(while: { $0 == " " || $0 == "\t" }).count }.min() ?? 0
                return .string(lines.map { line in
                    if line.trimmingCharacters(in: .whitespaces).isEmpty { return "" }
                    return String(line.dropFirst(min(minIndent, line.count)))
                }.joined(separator: "\n"))
            }),
            "indent": .nativeFunction(PyNativeFunction(name: "textwrap.indent") { _, args, _ in
                let text = (try args.arg(0)).str(), prefix = (try args.arg(1)).str()
                return .string(text.components(separatedBy: "\n").map { $0.isEmpty ? $0 : prefix + $0 }.joined(separator: "\n"))
            })
        ])
    }

    private static func buildPPrintModule() -> PyModule {
        return PyModule(name: "pprint", attributes: [
            "pformat": .nativeFunction(PyNativeFunction(name: "pprint.pformat") { rt, args, _ in
                .string(try rt.reprValue((try args.arg(0))))
            }),
            "pprint": .nativeFunction(PyNativeFunction(name: "pprint.pprint") { rt, args, _ in
                rt.writeStdout((try rt.reprValue((try args.arg(0)))) + "\n")
                return .none
            })
        ])
    }

    private static func buildSysModule(runtime: PythonRuntime) -> PyModule {
        return PyModule(name: "sys", attributes: [
            "version": .string("3.12.0 (kk-mini-python)"),
            "platform": .string("darwin"),
            "maxsize": .int(PyBigInt(Int64.max)),
            "getrecursionlimit": .nativeFunction(PyNativeFunction(name: "sys.getrecursionlimit") { _, _, _ in
                .int(PyBigInt(runtime.maxRecursionDepth))
            })
        ])
    }

    private static func buildTypingModule() -> PyModule {
        var attrs: [String: PyValue] = [:]
        let names = [
            "Any", "List", "Dict", "Tuple", "Set", "FrozenSet", "Optional", "Union",
            "Callable", "Sequence", "Iterable", "Iterator", "Mapping", "MutableMapping",
            "TypeVar", "Generic", "Final", "Literal", "NamedTuple", "Protocol", "ClassVar", "Annotated"
        ]
        for name in names {
            let cls = PyClass(name: name)
            cls.nativeInit = { _, _, _ in .classObject(cls) }
            attrs[name] = .classObject(cls)
        }
        return PyModule(name: "typing", attributes: attrs)
    }

    private static func buildDataclassesModule() -> PyModule {
        let decorator = PyNativeFunction(name: "dataclasses.dataclass") { _, args, _ in
            func wrap(_ target: PyValue) -> PyValue {
                guard case .classObject(let cls) = target else { return target }
                let fieldNames = cls.attributes.keys.filter { !$0.hasPrefix("_") }.sorted()
                if cls.attributes["__init__"] == nil {
                    let defaults = cls.attributes
                    cls.nativeInit = { _, cArgs, cKwargs in
                        let inst = PyInstance(pyClass: cls)
                        for (i, field) in fieldNames.enumerated() {
                            if i < cArgs.count { inst.attributes[field] = cArgs[i] }
                            else if let kw = cKwargs[field] { inst.attributes[field] = kw }
                            else if let def = defaults[field] { inst.attributes[field] = def }
                        }
                        for (k, v) in cKwargs where !fieldNames.contains(k) { inst.attributes[k] = v }
                        return .instance(inst)
                    }
                }
                if cls.attributes["__repr__"] == nil {
                    cls.attributes["__repr__"] = .nativeFunction(PyNativeFunction(name: "__repr__") { _, rArgs, _ in
                        guard case .instance(let inst) = (try rArgs.arg(0)) else { return .string("\(cls.name)()") }
                        let body = inst.attributes.keys.sorted().map { "\($0)=\(inst.attributes[$0]!.repr())" }.joined(separator: ", ")
                        return .string("\(cls.name)(\(body))")
                    })
                }
                return .classObject(cls)
            }
            if let first = args.first, case .classObject = first { return wrap(first) }
            return .nativeFunction(PyNativeFunction(name: "dataclass_inner") { _, dArgs, _ in wrap((try dArgs.arg(0))) })
        }
        return PyModule(name: "dataclasses", attributes: [
            "dataclass": .nativeFunction(decorator),
            "asdict": .nativeFunction(PyNativeFunction(name: "dataclasses.asdict") { _, args, _ in
                guard case .instance(let inst) = (try args.arg(0)) else { throw PyRuntimeError.exception("TypeError", "asdict() should be called on dataclass instances") }
                let d = PyDict()
                for (k, v) in inst.attributes { try d.set(.string(k), to: v) }
                return .dict(d)
            })
        ])
    }

    private static func buildEnumModule() -> PyModule {
        let enumCls = PyClass(name: "Enum")
        let intEnumCls = PyClass(name: "IntEnum", bases: [enumCls])
        var autoCounter = 0
        return PyModule(name: "enum", attributes: [
            "Enum": .classObject(enumCls),
            "IntEnum": .classObject(intEnumCls),
            "auto": .nativeFunction(PyNativeFunction(name: "enum.auto") { _, _, _ in
                autoCounter += 1
                return .int(PyBigInt(autoCounter))
            })
        ])
    }
}

extension NSRegularExpression {
    /// Collects matches while enforcing a wall-clock budget, so catastrophic backtracking in
    /// model-written patterns raises a Python `TimeoutError` instead of hanging the interpreter.
    func boundedMatches(
        in text: String,
        options: NSRegularExpression.MatchingOptions = [],
        range: NSRange,
        limit: Int = 200_000,
        budget: TimeInterval = 2.0
    ) throws -> [NSTextCheckingResult] {
        let deadline = Date().addingTimeInterval(budget)
        var out: [NSTextCheckingResult] = []
        var timedOut = false
        enumerateMatches(in: text, options: options.union(.reportProgress), range: range) { match, _, stop in
            if let match {
                out.append(match)
                if out.count >= limit { stop.pointee = true; return }
            }
            if Date() > deadline {
                timedOut = true
                stop.pointee = true
            }
        }
        if timedOut {
            throw PyRuntimeError.exception("TimeoutError", "regular expression exceeded its time budget (likely catastrophic backtracking)")
        }
        return out
    }
}
