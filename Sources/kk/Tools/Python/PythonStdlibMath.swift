import Foundation

/// Mathematical, statistical, probabilistic, and exact-arithmetic standard library modules:
/// `math`, `cmath`, `statistics`, `random`, `fractions`, `decimal`.
enum PythonStdlibMath {

    // MARK: - math

    static func buildMathModule() -> PyModule {
        var attrs: [String: PyValue] = [
            "pi": .float(Double.pi),
            "e": .float(M_E),
            "tau": .float(2.0 * Double.pi),
            "inf": .float(.infinity),
            "nan": .float(.nan)
        ]

        func fn(_ name: String, _ impl: @escaping PyNativeCallable) {
            attrs[name] = .nativeFunction(PyNativeFunction(name: "math.\(name)", impl))
        }

        func num1(_ name: String, _ args: [PyValue]) throws -> Double {
            guard args.count == 1, let x = (try args.arg(0)).asDouble else {
                throw PyRuntimeError.exception("TypeError", "math.\(name)() requires a number")
            }
            return x
        }

        fn("sqrt") { _, args, _ in
            let x = try num1("sqrt", args)
            guard x >= 0 else { throw PyRuntimeError.exception("ValueError", "math domain error") }
            return .float(Foundation.sqrt(x))
        }
        fn("isqrt") { _, args, _ in
            guard args.count == 1, let n = (try args.arg(0)).asBigInt else { throw PyRuntimeError.exception("TypeError", "isqrt() requires an integer") }
            guard !n.isNegative else { throw PyRuntimeError.exception("ValueError", "isqrt() argument must be nonnegative") }
            return .int(PyBigInt.isqrt(n))
        }
        fn("cbrt") { _, args, _ in .float(Foundation.cbrt(try num1("cbrt", args))) }
        fn("exp") { _, args, _ in .float(Foundation.exp(try num1("exp", args))) }
        fn("expm1") { _, args, _ in .float(Foundation.expm1(try num1("expm1", args))) }
        fn("exp2") { _, args, _ in .float(Foundation.exp2(try num1("exp2", args))) }
        fn("log") { _, args, _ in
            guard let x = args.first?.asDouble, x > 0 else { throw PyRuntimeError.exception("ValueError", "math domain error") }
            if args.count >= 2 {
                guard let base = (try args.arg(1)).asDouble, base > 0, base != 1 else { throw PyRuntimeError.exception("ValueError", "math domain error") }
                return .float(Foundation.log(x) / Foundation.log(base))
            }
            return .float(Foundation.log(x))
        }
        fn("log2") { _, args, _ in
            let x = try num1("log2", args)
            guard x > 0 else { throw PyRuntimeError.exception("ValueError", "math domain error") }
            return .float(Foundation.log2(x))
        }
        fn("log10") { _, args, _ in
            let x = try num1("log10", args)
            guard x > 0 else { throw PyRuntimeError.exception("ValueError", "math domain error") }
            return .float(Foundation.log10(x))
        }
        fn("log1p") { _, args, _ in
            let x = try num1("log1p", args)
            guard x > -1 else { throw PyRuntimeError.exception("ValueError", "math domain error") }
            return .float(Foundation.log1p(x))
        }
        fn("pow") { _, args, _ in
            guard args.count == 2, let x = (try args.arg(0)).asDouble, let y = (try args.arg(1)).asDouble else {
                throw PyRuntimeError.exception("TypeError", "math.pow() takes 2 numbers")
            }
            return .float(Foundation.pow(x, y))
        }
        fn("sin") { _, args, _ in .float(Foundation.sin(try num1("sin", args))) }
        fn("cos") { _, args, _ in .float(Foundation.cos(try num1("cos", args))) }
        fn("tan") { _, args, _ in .float(Foundation.tan(try num1("tan", args))) }
        fn("asin") { _, args, _ in
            let x = try num1("asin", args)
            guard x >= -1 && x <= 1 else { throw PyRuntimeError.exception("ValueError", "math domain error") }
            return .float(Foundation.asin(x))
        }
        fn("acos") { _, args, _ in
            let x = try num1("acos", args)
            guard x >= -1 && x <= 1 else { throw PyRuntimeError.exception("ValueError", "math domain error") }
            return .float(Foundation.acos(x))
        }
        fn("atan") { _, args, _ in .float(Foundation.atan(try num1("atan", args))) }
        fn("atan2") { _, args, _ in
            guard args.count == 2, let y = (try args.arg(0)).asDouble, let x = (try args.arg(1)).asDouble else {
                throw PyRuntimeError.exception("TypeError", "atan2() requires 2 numbers")
            }
            return .float(Foundation.atan2(y, x))
        }
        fn("sinh") { _, args, _ in .float(Foundation.sinh(try num1("sinh", args))) }
        fn("cosh") { _, args, _ in .float(Foundation.cosh(try num1("cosh", args))) }
        fn("tanh") { _, args, _ in .float(Foundation.tanh(try num1("tanh", args))) }
        fn("asinh") { _, args, _ in .float(Foundation.asinh(try num1("asinh", args))) }
        fn("acosh") { _, args, _ in
            let x = try num1("acosh", args)
            guard x >= 1 else { throw PyRuntimeError.exception("ValueError", "math domain error") }
            return .float(Foundation.acosh(x))
        }
        fn("atanh") { _, args, _ in
            let x = try num1("atanh", args)
            guard x > -1 && x < 1 else { throw PyRuntimeError.exception("ValueError", "math domain error") }
            return .float(Foundation.atanh(x))
        }
        fn("degrees") { _, args, _ in .float((try num1("degrees", args)) * 180.0 / Double.pi) }
        fn("radians") { _, args, _ in .float((try num1("radians", args)) * Double.pi / 180.0) }
        fn("hypot") { _, args, _ in
            let vals = try args.map { v -> Double in
                guard let d = v.asDouble else { throw PyRuntimeError.exception("TypeError", "hypot() requires numbers") }
                return d
            }
            return .float(Foundation.sqrt(vals.reduce(0.0) { $0 + $1 * $1 }))
        }
        fn("dist") { rt, args, _ in
            guard args.count == 2 else { throw PyRuntimeError.exception("TypeError", "dist() requires 2 iterables") }
            let p = try rt.collectIterable((try args.arg(0))).compactMap(\.asDouble)
            let q = try rt.collectIterable((try args.arg(1))).compactMap(\.asDouble)
            guard p.count == q.count else { throw PyRuntimeError.exception("ValueError", "both points must have the same number of dimensions") }
            return .float(Foundation.sqrt(zip(p, q).reduce(0.0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }))
        }
        fn("floor") { _, args, _ in
            let x = try num1("floor", args)
            guard let big = PyBigInt.fromDoubleTruncating(Foundation.floor(x)) else {
                throw PyRuntimeError.exception("OverflowError", "cannot convert float to integer")
            }
            return .int(big)
        }
        fn("ceil") { _, args, _ in
            let x = try num1("ceil", args)
            guard let big = PyBigInt.fromDoubleTruncating(Foundation.ceil(x)) else {
                throw PyRuntimeError.exception("OverflowError", "cannot convert float to integer")
            }
            return .int(big)
        }
        fn("trunc") { _, args, _ in
            let x = try num1("trunc", args)
            guard let big = PyBigInt.fromDoubleTruncating(x) else {
                throw PyRuntimeError.exception("OverflowError", "cannot convert float to integer")
            }
            return .int(big)
        }
        fn("fabs") { _, args, _ in .float(abs(try num1("fabs", args))) }
        fn("fmod") { _, args, _ in
            guard args.count == 2, let x = (try args.arg(0)).asDouble, let y = (try args.arg(1)).asDouble else {
                throw PyRuntimeError.exception("TypeError", "fmod() takes 2 numbers")
            }
            guard y != 0 else { throw PyRuntimeError.exception("ValueError", "math domain error") }
            return .float(Foundation.fmod(x, y))
        }
        fn("remainder") { _, args, _ in
            guard args.count == 2, let x = (try args.arg(0)).asDouble, let y = (try args.arg(1)).asDouble else {
                throw PyRuntimeError.exception("TypeError", "remainder() takes 2 numbers")
            }
            guard y != 0 else { throw PyRuntimeError.exception("ValueError", "math domain error") }
            return .float(Foundation.remainder(x, y))
        }
        fn("modf") { _, args, _ in
            let x = try num1("modf", args)
            let i = x.rounded(.towardZero)
            return .tuple([.float(x - i), .float(i)])
        }
        fn("copysign") { _, args, _ in
            guard args.count == 2, let x = (try args.arg(0)).asDouble, let y = (try args.arg(1)).asDouble else {
                throw PyRuntimeError.exception("TypeError", "copysign() takes 2 numbers")
            }
            return .float(Foundation.copysign(x, y))
        }
        fn("isfinite") { _, args, _ in .bool((try num1("isfinite", args)).isFinite) }
        fn("isinf") { _, args, _ in .bool((try num1("isinf", args)).isInfinite) }
        fn("isnan") { _, args, _ in .bool((try num1("isnan", args)).isNaN) }
        fn("isclose") { _, args, kwargs in
            guard args.count >= 2, let a = (try args.arg(0)).asDouble, let b = (try args.arg(1)).asDouble else {
                throw PyRuntimeError.exception("TypeError", "isclose() requires two numbers")
            }
            let relTol = kwargs["rel_tol"]?.asDouble ?? 1e-9
            let absTol = kwargs["abs_tol"]?.asDouble ?? 0.0
            if a == b { return .bool(true) }
            if a.isInfinite || b.isInfinite || a.isNaN || b.isNaN { return .bool(false) }
            return .bool(abs(a - b) <= max(relTol * max(abs(a), abs(b)), absTol))
        }
        fn("factorial") { _, args, _ in
            guard args.count == 1, let n = (try args.arg(0)).asInt, n >= 0 else {
                throw PyRuntimeError.exception("ValueError", "factorial() not defined for negative values")
            }
            guard n <= 2000 else { throw PyRuntimeError.exception("OverflowError", "factorial() argument too large") }
            var acc = PyBigInt.one
            if n > 1 {
                for i in 2...n { acc = acc * PyBigInt(i) }
            }
            return .int(acc)
        }
        fn("comb") { _, args, _ in
            guard args.count == 2, let n = (try args.arg(0)).asInt, let k = (try args.arg(1)).asInt, n >= 0, k >= 0 else {
                throw PyRuntimeError.exception("ValueError", "comb() requires non-negative integers")
            }
            if k > n { return .int(.zero) }
            let r = min(k, n - k)
            guard r <= 2000 else { throw PyRuntimeError.exception("OverflowError", "comb() result too large") }
            var acc = PyBigInt.one
            for i in 0..<r {
                acc = (acc * PyBigInt(n - i)) / PyBigInt(i + 1)
            }
            return .int(acc)
        }
        fn("perm") { _, args, _ in
            guard let n = args.first?.asInt, n >= 0 else {
                throw PyRuntimeError.exception("ValueError", "perm() requires non-negative integer")
            }
            let k = (args.count > 1 ? (try args.arg(1)).asInt : nil) ?? n
            guard k >= 0 else { throw PyRuntimeError.exception("ValueError", "k must be non-negative") }
            if k > n { return .int(.zero) }
            guard k <= 2000 else { throw PyRuntimeError.exception("OverflowError", "perm() result too large") }
            var acc = PyBigInt.one
            for i in 0..<k { acc = acc * PyBigInt(n - i) }
            return .int(acc)
        }
        fn("gcd") { _, args, _ in
            var acc = PyBigInt.zero
            for a in args {
                guard let big = a.asBigInt else { throw PyRuntimeError.exception("TypeError", "gcd() requires integers") }
                acc = PyBigInt.gcd(acc, big)
            }
            return .int(acc)
        }
        fn("lcm") { _, args, _ in
            if args.isEmpty { return .int(.one) }
            var acc = PyBigInt.one
            for a in args {
                guard let big = a.asBigInt else { throw PyRuntimeError.exception("TypeError", "lcm() requires integers") }
                if big.isZero || acc.isZero { acc = .zero; continue }
                acc = (acc / PyBigInt.gcd(acc, big)) * big.magnitude
            }
            return .int(acc)
        }
        fn("prod") { rt, args, kwargs in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "prod() missing iterable") }
            var acc: PyValue = kwargs["start"] ?? .int(.one)
            for item in try rt.collectIterable(first) {
                acc = try rt.evalBinaryOp("*", lhs: acc, rhs: item)
            }
            return acc
        }
        fn("fsum") { rt, args, _ in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "fsum() missing iterable") }
            var sum = 0.0
            var c = 0.0 // Kahan compensated summation
            for item in try rt.collectIterable(first) {
                guard let x = item.asDouble else { throw PyRuntimeError.exception("TypeError", "fsum() requires numbers") }
                let y = x - c
                let t = sum + y
                c = (t - sum) - y
                sum = t
            }
            return .float(sum)
        }
        fn("gamma") { _, args, _ in .float(Foundation.tgamma(try num1("gamma", args))) }
        fn("lgamma") { _, args, _ in .float(Foundation.lgamma(try num1("lgamma", args))) }
        fn("erf") { _, args, _ in .float(Foundation.erf(try num1("erf", args))) }
        fn("erfc") { _, args, _ in .float(Foundation.erfc(try num1("erfc", args))) }
        fn("frexp") { _, args, _ in
            let x = try num1("frexp", args)
            var exp: Int32 = 0
            let m = Foundation.frexp(x, &exp)
            return .tuple([.float(m), .int(PyBigInt(Int(exp)))])
        }
        fn("ldexp") { _, args, _ in
            guard args.count == 2, let x = (try args.arg(0)).asDouble, let i = (try args.arg(1)).asInt else {
                throw PyRuntimeError.exception("TypeError", "ldexp() requires float and int")
            }
            return .float(Foundation.ldexp(x, Int32(clamping: i)))
        }

        return PyModule(name: "math", attributes: attrs)
    }

    // MARK: - cmath

    static func buildCMathModule() -> PyModule {
        var attrs: [String: PyValue] = [
            "pi": .float(Double.pi),
            "e": .float(M_E),
            "tau": .float(2.0 * Double.pi),
            "inf": .float(.infinity),
            "nan": .float(.nan),
            "infj": .complex(PyComplex(real: 0, imag: .infinity)),
            "nanj": .complex(PyComplex(real: 0, imag: .nan))
        ]
        func fn(_ name: String, _ impl: @escaping PyNativeCallable) {
            attrs[name] = .nativeFunction(PyNativeFunction(name: "cmath.\(name)", impl))
        }
        func c1(_ args: [PyValue]) throws -> PyComplex {
            guard args.count == 1, let c = (try args.arg(0)).asComplex else {
                throw PyRuntimeError.exception("TypeError", "must be a number")
            }
            return c
        }
        fn("phase") { _, args, _ in let c = try c1(args); return .float(atan2(c.imag, c.real)) }
        fn("polar") { _, args, _ in let c = try c1(args); return .tuple([.float(hypot(c.real, c.imag)), .float(atan2(c.imag, c.real))]) }
        fn("rect") { _, args, _ in
            guard args.count == 2, let r = (try args.arg(0)).asDouble, let phi = (try args.arg(1)).asDouble else {
                throw PyRuntimeError.exception("TypeError", "rect() takes 2 floats")
            }
            return .complex(PyComplex(real: r * cos(phi), imag: r * sin(phi)))
        }
        fn("exp") { _, args, _ in
            let c = try c1(args)
            let er = Foundation.exp(c.real)
            return .complex(PyComplex(real: er * cos(c.imag), imag: er * sin(c.imag)))
        }
        fn("log") { _, args, _ in
            guard let c = args.first?.asComplex else { throw PyRuntimeError.exception("TypeError", "log() requires a number") }
            let ln = PyComplex(real: Foundation.log(hypot(c.real, c.imag)), imag: atan2(c.imag, c.real))
            if args.count >= 2, let base = (try args.arg(1)).asComplex {
                let lb = PyComplex(real: Foundation.log(hypot(base.real, base.imag)), imag: atan2(base.imag, base.real))
                let d = lb.real * lb.real + lb.imag * lb.imag
                return .complex(PyComplex(real: (ln.real * lb.real + ln.imag * lb.imag) / d, imag: (ln.imag * lb.real - ln.real * lb.imag) / d))
            }
            return .complex(ln)
        }
        fn("sqrt") { _, args, _ in
            let c = try c1(args)
            let r = hypot(c.real, c.imag)
            let re = Foundation.sqrt((r + c.real) / 2.0)
            let im = (c.imag < 0 ? -1.0 : 1.0) * Foundation.sqrt(max(0.0, (r - c.real) / 2.0))
            return .complex(PyComplex(real: re, imag: im))
        }
        fn("sin") { _, args, _ in
            let c = try c1(args)
            return .complex(PyComplex(real: sin(c.real) * cosh(c.imag), imag: cos(c.real) * sinh(c.imag)))
        }
        fn("cos") { _, args, _ in
            let c = try c1(args)
            return .complex(PyComplex(real: cos(c.real) * cosh(c.imag), imag: -sin(c.real) * sinh(c.imag)))
        }
        fn("isfinite") { _, args, _ in let c = try c1(args); return .bool(c.real.isFinite && c.imag.isFinite) }
        fn("isinf") { _, args, _ in let c = try c1(args); return .bool(c.real.isInfinite || c.imag.isInfinite) }
        fn("isnan") { _, args, _ in let c = try c1(args); return .bool(c.real.isNaN || c.imag.isNaN) }
        return PyModule(name: "cmath", attributes: attrs)
    }

    // MARK: - statistics

    static func buildStatisticsModule(runtime: PythonRuntime) -> PyModule {
        let statErr = PyClass(name: "StatisticsError", bases: [runtime.exceptionClasses["ValueError"]!])
        var attrs: [String: PyValue] = ["StatisticsError": .classObject(statErr)]

        func fn(_ name: String, _ impl: @escaping PyNativeCallable) {
            attrs[name] = .nativeFunction(PyNativeFunction(name: "statistics.\(name)", impl))
        }

        func numbers(_ rt: PythonRuntime, _ arg: PyValue) throws -> [Double] {
            let items = try rt.collectIterable(arg)
            guard !items.isEmpty else { throw PyRuntimeError.exception("StatisticsError", "no data") }
            return try items.map { item in
                guard let d = item.asDouble else { throw PyRuntimeError.exception("TypeError", "can't convert '\(item.typeName)' to float") }
                return d
            }
        }

        fn("mean") { rt, args, _ in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "mean() missing data") }
            let xs = try numbers(rt, first)
            return .float(xs.reduce(0, +) / Double(xs.count))
        }
        fn("fmean") { rt, args, kwargs in
            guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "fmean() missing data") }
            let xs = try numbers(rt, first)
            if let wArg = args.count > 1 ? (try args.arg(1)) : kwargs["weights"], case .none = wArg {
                return .float(xs.reduce(0, +) / Double(xs.count))
            } else if let wArg = args.count > 1 ? (try args.arg(1)) : kwargs["weights"] {
                let ws = try numbers(rt, wArg)
                guard ws.count == xs.count else { throw PyRuntimeError.exception("StatisticsError", "weights must match data length") }
                let totalW = ws.reduce(0, +)
                guard totalW > 0 else { throw PyRuntimeError.exception("StatisticsError", "total weight must be positive") }
                return .float(zip(xs, ws).reduce(0.0) { $0 + $1.0 * $1.1 } / totalW)
            }
            return .float(xs.reduce(0, +) / Double(xs.count))
        }
        fn("geometric_mean") { rt, args, _ in
            let xs = try numbers(rt, (try args.arg(0)))
            guard xs.allSatisfy({ $0 > 0 }) else { throw PyRuntimeError.exception("StatisticsError", "geometric mean requires positive inputs") }
            return .float(Foundation.exp(xs.map(Foundation.log).reduce(0, +) / Double(xs.count)))
        }
        fn("harmonic_mean") { rt, args, _ in
            let xs = try numbers(rt, (try args.arg(0)))
            if xs.contains(where: { $0 < 0 }) { throw PyRuntimeError.exception("StatisticsError", "harmonic mean does not support negative values") }
            if xs.contains(0) { return .float(0.0) }
            return .float(Double(xs.count) / xs.reduce(0.0) { $0 + 1.0 / $1 })
        }
        fn("median") { rt, args, _ in
            let xs = try numbers(rt, (try args.arg(0))).sorted()
            let n = xs.count
            return .float(n % 2 == 1 ? xs[n / 2] : (xs[n / 2 - 1] + xs[n / 2]) / 2.0)
        }
        fn("median_low") { rt, args, _ in
            let xs = try numbers(rt, (try args.arg(0))).sorted()
            let n = xs.count
            return .float(n % 2 == 1 ? xs[n / 2] : xs[n / 2 - 1])
        }
        fn("median_high") { rt, args, _ in
            let xs = try numbers(rt, (try args.arg(0))).sorted()
            return .float(xs[xs.count / 2])
        }
        fn("mode") { rt, args, _ in
            let items = try rt.collectIterable((try args.arg(0)))
            guard !items.isEmpty else { throw PyRuntimeError.exception("StatisticsError", "no mode for empty data") }
            var counts: [(PyHashKey, PyValue, Int)] = []
            var lookup: [PyHashKey: Int] = [:]
            for item in items {
                let hk = try PyHashKey(item)
                if let idx = lookup[hk] { counts[idx].2 += 1 }
                else { lookup[hk] = counts.count; counts.append((hk, item, 1)) }
            }
            return counts.max(by: { $0.2 < $1.2 })!.1
        }
        fn("multimode") { rt, args, _ in
            let items = try rt.collectIterable((try args.arg(0)))
            guard !items.isEmpty else { return .list(PyList()) }
            var counts: [(PyHashKey, PyValue, Int)] = []
            var lookup: [PyHashKey: Int] = [:]
            for item in items {
                let hk = try PyHashKey(item)
                if let idx = lookup[hk] { counts[idx].2 += 1 }
                else { lookup[hk] = counts.count; counts.append((hk, item, 1)) }
            }
            let best = counts.map(\.2).max() ?? 0
            return .list(PyList(counts.filter { $0.2 == best }.map(\.1)))
        }
        fn("pvariance") { rt, args, _ in
            let xs = try numbers(rt, (try args.arg(0)))
            let mu = (args.count > 1 ? (try args.arg(1)).asDouble : nil) ?? (xs.reduce(0, +) / Double(xs.count))
            return .float(xs.reduce(0.0) { $0 + ($1 - mu) * ($1 - mu) } / Double(xs.count))
        }
        fn("variance") { rt, args, _ in
            let xs = try numbers(rt, (try args.arg(0)))
            guard xs.count >= 2 else { throw PyRuntimeError.exception("StatisticsError", "variance requires at least two data points") }
            let mu = (args.count > 1 ? (try args.arg(1)).asDouble : nil) ?? (xs.reduce(0, +) / Double(xs.count))
            return .float(xs.reduce(0.0) { $0 + ($1 - mu) * ($1 - mu) } / Double(xs.count - 1))
        }
        fn("pstdev") { rt, args, _ in
            let xs = try numbers(rt, (try args.arg(0)))
            let mu = (args.count > 1 ? (try args.arg(1)).asDouble : nil) ?? (xs.reduce(0, +) / Double(xs.count))
            return .float(Foundation.sqrt(xs.reduce(0.0) { $0 + ($1 - mu) * ($1 - mu) } / Double(xs.count)))
        }
        fn("stdev") { rt, args, _ in
            let xs = try numbers(rt, (try args.arg(0)))
            guard xs.count >= 2 else { throw PyRuntimeError.exception("StatisticsError", "stdev requires at least two data points") }
            let mu = (args.count > 1 ? (try args.arg(1)).asDouble : nil) ?? (xs.reduce(0, +) / Double(xs.count))
            return .float(Foundation.sqrt(xs.reduce(0.0) { $0 + ($1 - mu) * ($1 - mu) } / Double(xs.count - 1)))
        }
        fn("quantiles") { rt, args, kwargs in
            let xs = try numbers(rt, (try args.arg(0))).sorted()
            let n = (args.count > 1 ? (try args.arg(1)).asInt : kwargs["n"]?.asInt) ?? 4
            guard n >= 1, xs.count >= 2 else { throw PyRuntimeError.exception("StatisticsError", "must have at least two data points") }
            guard n <= rt.maxCollectionSize else { throw PyRuntimeError.exception("MemoryError", "too many quantiles") }
            let m = xs.count + 1
            var result: [PyValue] = []
            for i in 1..<n {
                let idx = Double(i * m) / Double(n)
                let lo = max(1, min(xs.count, Int(Foundation.floor(idx))))
                let hi = max(1, min(xs.count, Int(Foundation.ceil(idx))))
                let frac = idx - Double(lo)
                result.append(.float(xs[lo - 1] + (xs[hi - 1] - xs[lo - 1]) * frac))
            }
            return .list(PyList(result))
        }
        fn("covariance") { rt, args, _ in
            guard args.count == 2 else { throw PyRuntimeError.exception("TypeError", "covariance() takes 2 arguments") }
            let xs = try numbers(rt, (try args.arg(0))), ys = try numbers(rt, (try args.arg(1)))
            guard xs.count == ys.count, xs.count >= 2 else { throw PyRuntimeError.exception("StatisticsError", "equal lengths >= 2 required") }
            let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
            return .float(zip(xs, ys).reduce(0.0) { $0 + ($1.0 - mx) * ($1.1 - my) } / Double(xs.count - 1))
        }
        fn("correlation") { rt, args, _ in
            guard args.count == 2 else { throw PyRuntimeError.exception("TypeError", "correlation() takes 2 arguments") }
            let xs = try numbers(rt, (try args.arg(0))), ys = try numbers(rt, (try args.arg(1)))
            guard xs.count == ys.count, xs.count >= 2 else { throw PyRuntimeError.exception("StatisticsError", "equal lengths >= 2 required") }
            let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
            let sxx = xs.reduce(0.0) { $0 + ($1 - mx) * ($1 - mx) }
            let syy = ys.reduce(0.0) { $0 + ($1 - my) * ($1 - my) }
            guard sxx > 0 && syy > 0 else { throw PyRuntimeError.exception("StatisticsError", "at least one of the inputs is constant") }
            let sxy = zip(xs, ys).reduce(0.0) { $0 + ($1.0 - mx) * ($1.1 - my) }
            return .float(sxy / Foundation.sqrt(sxx * syy))
        }
        fn("linear_regression") { rt, args, _ in
            guard args.count == 2 else { throw PyRuntimeError.exception("TypeError", "linear_regression() takes 2 arguments") }
            let xs = try numbers(rt, (try args.arg(0))), ys = try numbers(rt, (try args.arg(1)))
            guard xs.count == ys.count, xs.count >= 2 else { throw PyRuntimeError.exception("StatisticsError", "equal lengths >= 2 required") }
            let mx = xs.reduce(0, +) / Double(xs.count), my = ys.reduce(0, +) / Double(ys.count)
            let sxx = xs.reduce(0.0) { $0 + ($1 - mx) * ($1 - mx) }
            guard sxx > 0 else { throw PyRuntimeError.exception("StatisticsError", "x is constant") }
            let slope = zip(xs, ys).reduce(0.0) { $0 + ($1.0 - mx) * ($1.1 - my) } / sxx
            let intercept = my - slope * mx
            let resCls = PyClass(name: "LinearRegression")
            let inst = PyInstance(pyClass: resCls)
            inst.attributes["slope"] = .float(slope)
            inst.attributes["intercept"] = .float(intercept)
            resCls.attributes["__repr__"] = .nativeFunction(PyNativeFunction(name: "__repr__") { _, _, _ in
                .string("LinearRegression(slope=\(slope), intercept=\(intercept))")
            })
            resCls.attributes["__iter__"] = .nativeFunction(PyNativeFunction(name: "__iter__") { _, _, _ in
                .iterator(PyIterator(array: [.float(slope), .float(intercept)]))
            })
            return .instance(inst)
        }

        // NormalDist
        let normalCls = PyClass(name: "NormalDist")
        normalCls.nativeInit = { _, args, kwargs in
            let mu = (args.first ?? kwargs["mu"])?.asDouble ?? 0.0
            let sigma = (args.count > 1 ? (try args.arg(1)) : kwargs["sigma"])?.asDouble ?? 1.0
            guard sigma > 0 else { throw PyRuntimeError.exception("StatisticsError", "sigma must be positive") }
            let inst = PyInstance(pyClass: normalCls)
            inst.attributes["mean"] = .float(mu)
            inst.attributes["stdev"] = .float(sigma)
            inst.attributes["variance"] = .float(sigma * sigma)
            return .instance(inst)
        }
        normalCls.attributes["pdf"] = .nativeFunction(PyNativeFunction(name: "NormalDist.pdf") { _, args, _ in
            guard case .instance(let inst) = (try args.arg(0)), let x = (try args.arg(1)).asDouble else { throw PyRuntimeError.exception("TypeError", "invalid args") }
            let mu = inst.attributes["mean"]?.asDouble ?? 0, s = inst.attributes["stdev"]?.asDouble ?? 1
            return .float(Foundation.exp(-0.5 * Foundation.pow((x - mu) / s, 2)) / (s * Foundation.sqrt(2 * Double.pi)))
        })
        normalCls.attributes["cdf"] = .nativeFunction(PyNativeFunction(name: "NormalDist.cdf") { _, args, _ in
            guard case .instance(let inst) = (try args.arg(0)), let x = (try args.arg(1)).asDouble else { throw PyRuntimeError.exception("TypeError", "invalid args") }
            let mu = inst.attributes["mean"]?.asDouble ?? 0, s = inst.attributes["stdev"]?.asDouble ?? 1
            return .float(0.5 * (1.0 + Foundation.erf((x - mu) / (s * Foundation.sqrt(2.0)))))
        })
        normalCls.attributes["zscore"] = .nativeFunction(PyNativeFunction(name: "NormalDist.zscore") { _, args, _ in
            guard case .instance(let inst) = (try args.arg(0)), let x = (try args.arg(1)).asDouble else { throw PyRuntimeError.exception("TypeError", "invalid args") }
            let mu = inst.attributes["mean"]?.asDouble ?? 0, s = inst.attributes["stdev"]?.asDouble ?? 1
            return .float((x - mu) / s)
        })
        attrs["NormalDist"] = .classObject(normalCls)

        return PyModule(name: "statistics", attributes: attrs)
    }

    // MARK: - random

    /// Deterministic seedable xoshiro256** PRNG.
    final class PRNG {
        private var s: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        private var cachedGauss: Double?

        init(seed: UInt64? = nil) {
            reseed(seed ?? UInt64.random(in: 1...UInt64.max))
        }

        func reseed(_ seed: UInt64) {
            var z = seed
            func splitmix() -> UInt64 {
                z &+= 0x9e3779b97f4a7c15
                var r = z
                r = (r ^ (r >> 30)) &* 0xbf58476d1ce4e5b9
                r = (r ^ (r >> 27)) &* 0x94d049bb133111eb
                return r ^ (r >> 31)
            }
            s = (splitmix(), splitmix(), splitmix(), splitmix())
            cachedGauss = nil
        }

        func nextUInt64() -> UInt64 {
            func rotl(_ x: UInt64, _ k: Int) -> UInt64 { (x << k) | (x >> (64 - k)) }
            let result = rotl(s.1 &* 5, 7) &* 9
            let t = s.1 << 17
            s.2 ^= s.0; s.3 ^= s.1; s.1 ^= s.2; s.0 ^= s.3
            s.2 ^= t
            s.3 = rotl(s.3, 45)
            return result
        }

        func nextDouble() -> Double {
            Double(nextUInt64() >> 11) * (1.0 / Double(1 << 53))
        }

        func nextInt(upperBound: Int) -> Int {
            precondition(upperBound > 0)
            return Int(nextUInt64() % UInt64(upperBound))
        }

        func nextGauss(mu: Double, sigma: Double) -> Double {
            if let g = cachedGauss {
                cachedGauss = nil
                return mu + sigma * g
            }
            let u1 = max(1e-300, nextDouble())
            let u2 = nextDouble()
            let r = Foundation.sqrt(-2.0 * Foundation.log(u1))
            let theta = 2.0 * Double.pi * u2
            cachedGauss = r * sin(theta)
            return mu + sigma * r * cos(theta)
        }
    }

    static func buildRandomModule() -> PyModule {
        let defaultRNG = PRNG()
        var attrs: [String: PyValue] = [:]

        func bindRNGMethods(rng: PRNG) -> [String: PyValue] {
            var m: [String: PyValue] = [:]
            func fn(_ name: String, _ impl: @escaping PyNativeCallable) {
                m[name] = .nativeFunction(PyNativeFunction(name: "random.\(name)", impl))
            }
            fn("seed") { _, args, _ in
                if args.isEmpty || { if case .none = args[0] { return true }; return false }() {
                    rng.reseed(UInt64.random(in: 1...UInt64.max))
                } else if let i = (try args.arg(0)).asBigInt {
                    let h = UInt64(bitPattern: Int64(i.int64Value ?? Int64(i.hashValue)))
                    rng.reseed(h)
                } else {
                    rng.reseed(UInt64(bitPattern: Int64((try args.arg(0)).repr().hashValue)))
                }
                return .none
            }
            fn("random") { _, _, _ in .float(rng.nextDouble()) }
            fn("uniform") { _, args, _ in
                guard args.count == 2, let a = (try args.arg(0)).asDouble, let b = (try args.arg(1)).asDouble else {
                    throw PyRuntimeError.exception("TypeError", "uniform() requires 2 numbers")
                }
                return .float(a + (b - a) * rng.nextDouble())
            }
            fn("triangular") { _, args, _ in
                let low = (args.first?.asDouble) ?? 0.0
                let high = (args.count > 1 ? (try args.arg(1)).asDouble : nil) ?? 1.0
                let mode = (args.count > 2 ? (try args.arg(2)).asDouble : nil) ?? ((low + high) / 2.0)
                let u = rng.nextDouble()
                let c = high == low ? 0.5 : (mode - low) / (high - low)
                if u > c {
                    return .float(high - (high - low) * Foundation.sqrt((1.0 - u) * (1.0 - c)))
                }
                return .float(low + (high - low) * Foundation.sqrt(u * c))
            }
            fn("randint") { _, args, _ in
                guard args.count == 2, let a = (try args.arg(0)).asInt, let b = (try args.arg(1)).asInt, a <= b else {
                    throw PyRuntimeError.exception("ValueError", "empty range for randint()")
                }
                let (span, overflow) = b.subtractingReportingOverflow(a)
                guard !overflow, span < Int.max else { throw PyRuntimeError.exception("OverflowError", "randint() range too large") }
                return .int(PyBigInt(a + rng.nextInt(upperBound: span + 1)))
            }
            fn("randrange") { _, args, _ in
                let start: Int, stop: Int, step: Int
                switch args.count {
                case 1:
                    guard let s = (try args.arg(0)).asInt, s > 0 else { throw PyRuntimeError.exception("ValueError", "empty range for randrange()") }
                    start = 0; stop = s; step = 1
                case 2:
                    guard let a = (try args.arg(0)).asInt, let b = (try args.arg(1)).asInt, a < b else { throw PyRuntimeError.exception("ValueError", "empty range") }
                    start = a; stop = b; step = 1
                case 3:
                    guard let a = (try args.arg(0)).asInt, let b = (try args.arg(1)).asInt, let st = (try args.arg(2)).asInt, st != 0 else {
                        throw PyRuntimeError.exception("ValueError", "invalid randrange()")
                    }
                    start = a; stop = b; step = st
                default: throw PyRuntimeError.exception("TypeError", "randrange expected 1 to 3 arguments")
                }
                let r = PyRange(start: start, stop: stop, step: step)
                guard r.count > 0, let val = r[rng.nextInt(upperBound: r.count)] else {
                    throw PyRuntimeError.exception("ValueError", "empty range for randrange()")
                }
                return .int(PyBigInt(val))
            }
            fn("choice") { rt, args, _ in
                guard args.count == 1 else { throw PyRuntimeError.exception("TypeError", "choice() takes 1 argument") }
                let seq = try rt.collectIterable((try args.arg(0)))
                guard !seq.isEmpty else { throw PyRuntimeError.exception("IndexError", "Cannot choose from an empty sequence") }
                return seq[rng.nextInt(upperBound: seq.count)]
            }
            fn("choices") { rt, args, kwargs in
                guard let first = args.first else { throw PyRuntimeError.exception("TypeError", "choices() missing population") }
                let pop = try rt.collectIterable(first)
                guard !pop.isEmpty else { throw PyRuntimeError.exception("IndexError", "Cannot choose from an empty sequence") }
                let k = kwargs["k"]?.asInt ?? 1
                guard k <= rt.maxCollectionSize else { throw PyRuntimeError.exception("MemoryError", "k too large") }
                let weightsVal = args.count > 1 ? (try args.arg(1)) : kwargs["weights"]
                let cumVal = kwargs["cum_weights"]
                var cumWeights: [Double] = []
                if let cumVal {
                    cumWeights = try rt.collectIterable(cumVal).compactMap(\.asDouble)
                } else if let weightsVal {
                    var total = 0.0
                    for w in try rt.collectIterable(weightsVal) {
                        total += w.asDouble ?? 0
                        cumWeights.append(total)
                    }
                }
                var out: [PyValue] = []
                if cumWeights.isEmpty {
                    for _ in 0..<max(0, k) { out.append(pop[rng.nextInt(upperBound: pop.count)]) }
                } else {
                    guard cumWeights.count == pop.count, let total = cumWeights.last, total > 0 else {
                        throw PyRuntimeError.exception("ValueError", "invalid weights")
                    }
                    for _ in 0..<max(0, k) {
                        let target = rng.nextDouble() * total
                        let idx = cumWeights.firstIndex(where: { $0 >= target }) ?? (pop.count - 1)
                        out.append(pop[idx])
                    }
                }
                return .list(PyList(out))
            }
            fn("sample") { rt, args, _ in
                guard args.count == 2, let k = (try args.arg(1)).asInt else {
                    throw PyRuntimeError.exception("TypeError", "sample() requires population and k")
                }
                var pool = try rt.collectIterable((try args.arg(0)))
                guard k >= 0 && k <= pool.count else {
                    throw PyRuntimeError.exception("ValueError", "Sample larger than population or is negative")
                }
                var out: [PyValue] = []
                for i in 0..<k {
                    let j = i + rng.nextInt(upperBound: pool.count - i)
                    pool.swapAt(i, j)
                    out.append(pool[i])
                }
                return .list(PyList(out))
            }
            fn("shuffle") { _, args, _ in
                guard args.count == 1, case .list(let l) = (try args.arg(0)) else {
                    throw PyRuntimeError.exception("TypeError", "shuffle() requires a list")
                }
                if l.items.count > 1 {
                    for i in stride(from: l.items.count - 1, through: 1, by: -1) {
                        let j = rng.nextInt(upperBound: i + 1)
                        l.items.swapAt(i, j)
                    }
                }
                return .none
            }
            fn("gauss") { _, args, _ in
                let mu = (args.first?.asDouble) ?? 0.0
                let sigma = (args.count > 1 ? (try args.arg(1)).asDouble : nil) ?? 1.0
                return .float(rng.nextGauss(mu: mu, sigma: sigma))
            }
            fn("normalvariate") { _, args, _ in
                let mu = (args.first?.asDouble) ?? 0.0
                let sigma = (args.count > 1 ? (try args.arg(1)).asDouble : nil) ?? 1.0
                return .float(rng.nextGauss(mu: mu, sigma: sigma))
            }
            fn("expovariate") { _, args, _ in
                guard args.count == 1, let lambd = (try args.arg(0)).asDouble, lambd != 0 else {
                    throw PyRuntimeError.exception("ValueError", "lambd must be nonzero")
                }
                return .float(-Foundation.log(1.0 - rng.nextDouble()) / lambd)
            }
            fn("lognormvariate") { _, args, _ in
                let mu = (args.first?.asDouble) ?? 0.0
                let sigma = (args.count > 1 ? (try args.arg(1)).asDouble : nil) ?? 1.0
                return .float(Foundation.exp(rng.nextGauss(mu: mu, sigma: sigma)))
            }
            fn("getrandbits") { _, args, _ in
                guard args.count == 1, let k = (try args.arg(0)).asInt, k >= 0, k <= 4096 else {
                    throw PyRuntimeError.exception("ValueError", "number of bits must be non-negative")
                }
                if k == 0 { return .int(.zero) }
                var acc = PyBigInt.zero
                var rem = k
                while rem > 0 {
                    let chunk = min(rem, 32)
                    let bits = rng.nextUInt64() & ((UInt64(1) << chunk) - 1)
                    acc = (acc << chunk) | PyBigInt(bits)
                    rem -= chunk
                }
                return .int(acc)
            }
            return m
        }

        attrs = bindRNGMethods(rng: defaultRNG)

        let randomCls = PyClass(name: "Random")
        randomCls.nativeInit = { _, args, _ in
            let rng = PRNG()
            if let first = args.first, case .int(let n) = first {
                rng.reseed(UInt64(bitPattern: Int64(n.int64Value ?? Int64(n.hashValue))))
            }
            let inst = PyInstance(pyClass: randomCls, nativeData: rng)
            for (k, v) in bindRNGMethods(rng: rng) { inst.attributes[k] = v }
            return .instance(inst)
        }
        attrs["Random"] = .classObject(randomCls)
        return PyModule(name: "random", attributes: attrs)
    }

    // MARK: - fractions

    struct PyFractionData: Equatable {
        let num: PyBigInt
        let den: PyBigInt

        init(_ n: PyBigInt, _ d: PyBigInt) throws {
            guard !d.isZero else { throw PyRuntimeError.exception("ZeroDivisionError", "Fraction(\(n), 0)") }
            let signNeg = d.isNegative
            let nn = signNeg ? -n : n
            let dd = signNeg ? -d : d
            let g = PyBigInt.gcd(nn, dd)
            self.num = nn / g
            self.den = dd / g
        }
    }

    static func buildFractionsModule() -> PyModule {
        let cls = PyClass(name: "Fraction")

        func makeInstance(_ f: PyFractionData) -> PyValue {
            let inst = PyInstance(pyClass: cls, nativeData: f)
            inst.attributes["numerator"] = .int(f.num)
            inst.attributes["denominator"] = .int(f.den)
            return .instance(inst)
        }

        func toFrac(_ v: PyValue) throws -> PyFractionData? {
            if case .instance(let i) = v, let f = i.nativeData as? PyFractionData { return f }
            if let n = v.asBigInt { return try PyFractionData(n, .one) }
            return nil
        }

        cls.nativeInit = { _, args, _ in
            if args.isEmpty { return makeInstance(try PyFractionData(.zero, .one)) }
            if args.count == 1 {
                if let f = try toFrac((try args.arg(0))) { return makeInstance(f) }
                if case .string(let s) = (try args.arg(0)) {
                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let slash = t.firstIndex(of: "/") {
                        guard let n = PyBigInt(String(t[..<slash])), let d = PyBigInt(String(t[t.index(after: slash)...])) else {
                            throw PyRuntimeError.exception("ValueError", "Invalid literal for Fraction: '\(s)'")
                        }
                        return makeInstance(try PyFractionData(n, d))
                    }
                    if let dot = t.firstIndex(of: ".") {
                        let fracLen = t.distance(from: t.index(after: dot), to: t.endIndex)
                        let clean = t.replacingOccurrences(of: ".", with: "")
                        guard let n = PyBigInt(clean) else { throw PyRuntimeError.exception("ValueError", "Invalid Fraction") }
                        let d = try PyBigInt(10).raised(to: PyBigInt(fracLen))
                        return makeInstance(try PyFractionData(n, d))
                    }
                    guard let n = PyBigInt(t) else { throw PyRuntimeError.exception("ValueError", "Invalid Fraction") }
                    return makeInstance(try PyFractionData(n, .one))
                }
                if case .float(let x) = (try args.arg(0)) {
                    guard x.isFinite else { throw PyRuntimeError.exception("OverflowError", "cannot convert infinity/NaN to Fraction") }
                    let s = String(format: "%.12g", x)
                    if let dot = s.firstIndex(of: "."), !s.contains("e") {
                        let fracLen = s.distance(from: s.index(after: dot), to: s.endIndex)
                        if let n = PyBigInt(s.replacingOccurrences(of: ".", with: "")),
                           let d = try? PyBigInt(10).raised(to: PyBigInt(fracLen)) {
                            return makeInstance(try PyFractionData(n, d))
                        }
                    }
                    let d = PyBigInt(1_000_000_000)
                    let n = PyBigInt.fromDoubleTruncating((x * 1_000_000_000.0).rounded()) ?? .zero
                    return makeInstance(try PyFractionData(n, d))
                }
            }
            if args.count == 2, let n = (try args.arg(0)).asBigInt, let d = (try args.arg(1)).asBigInt {
                return makeInstance(try PyFractionData(n, d))
            }
            throw PyRuntimeError.exception("TypeError", "Invalid Fraction arguments")
        }

        func binOp(_ name: String, _ op: @escaping (PyFractionData, PyFractionData) throws -> PyFractionData) {
            cls.attributes[name] = .nativeFunction(PyNativeFunction(name: "Fraction.\(name)") { _, args, _ in
                guard let a = try toFrac((try args.arg(0))), let b = try toFrac((try args.arg(1))) else { return .string("__NotImplemented__") }
                return makeInstance(try op(a, b))
            })
        }
        binOp("__add__") { a, b in try PyFractionData(a.num * b.den + b.num * a.den, a.den * b.den) }
        binOp("__radd__") { a, b in try PyFractionData(b.num * a.den + a.num * b.den, a.den * b.den) }
        binOp("__sub__") { a, b in try PyFractionData(a.num * b.den - b.num * a.den, a.den * b.den) }
        binOp("__rsub__") { a, b in try PyFractionData(b.num * a.den - a.num * b.den, a.den * b.den) }
        binOp("__mul__") { a, b in try PyFractionData(a.num * b.num, a.den * b.den) }
        binOp("__rmul__") { a, b in try PyFractionData(b.num * a.num, a.den * b.den) }
        binOp("__truediv__") { a, b in try PyFractionData(a.num * b.den, a.den * b.num) }
        binOp("__rtruediv__") { a, b in try PyFractionData(b.num * a.den, b.den * a.num) }

        cls.attributes["__neg__"] = .nativeFunction(PyNativeFunction(name: "Fraction.__neg__") { _, args, _ in
            guard let a = try toFrac((try args.arg(0))) else { throw PyRuntimeError.exception("TypeError", "expected a Fraction") }
            return makeInstance(try PyFractionData(-a.num, a.den))
        })
        cls.attributes["__abs__"] = .nativeFunction(PyNativeFunction(name: "Fraction.__abs__") { _, args, _ in
            guard let a = try toFrac((try args.arg(0))) else { throw PyRuntimeError.exception("TypeError", "expected a Fraction") }
            return makeInstance(try PyFractionData(a.num.magnitude, a.den))
        })
        cls.attributes["__float__"] = .nativeFunction(PyNativeFunction(name: "Fraction.__float__") { _, args, _ in
            guard let a = try toFrac((try args.arg(0))) else { throw PyRuntimeError.exception("TypeError", "expected a Fraction") }
            return .float(a.num.doubleValue / a.den.doubleValue)
        })
        cls.attributes["__eq__"] = .nativeFunction(PyNativeFunction(name: "Fraction.__eq__") { _, args, _ in
            guard let a = try toFrac((try args.arg(0))), let b = try toFrac((try args.arg(1))) else { return .bool(false) }
            return .bool(a == b)
        })
        cls.attributes["__lt__"] = .nativeFunction(PyNativeFunction(name: "Fraction.__lt__") { _, args, _ in
            guard let a = try toFrac((try args.arg(0))), let b = try toFrac((try args.arg(1))) else {
                throw PyRuntimeError.exception("TypeError", "unorderable types")
            }
            return .bool(a.num * b.den < b.num * a.den)
        })
        cls.attributes["__str__"] = .nativeFunction(PyNativeFunction(name: "Fraction.__str__") { _, args, _ in
            guard let a = try toFrac((try args.arg(0))) else { throw PyRuntimeError.exception("TypeError", "expected a Fraction") }
            return .string(a.den == .one ? "\(a.num)" : "\(a.num)/\(a.den)")
        })
        cls.attributes["__repr__"] = .nativeFunction(PyNativeFunction(name: "Fraction.__repr__") { _, args, _ in
            guard let a = try toFrac((try args.arg(0))) else { throw PyRuntimeError.exception("TypeError", "expected a Fraction") }
            return .string("Fraction(\(a.num), \(a.den))")
        })

        return PyModule(name: "fractions", attributes: ["Fraction": .classObject(cls)])
    }

    // MARK: - decimal

    static func buildDecimalModule() -> PyModule {
        let cls = PyClass(name: "Decimal")

        func toDec(_ v: PyValue) -> Foundation.Decimal? {
            if case .instance(let i) = v, let d = i.nativeData as? Foundation.Decimal { return d }
            if let n = v.asBigInt { return Foundation.Decimal(string: n.description) }
            if case .string(let s) = v { return Foundation.Decimal(string: s.trimmingCharacters(in: .whitespaces)) }
            if case .float(let f) = v { return f.isFinite ? Foundation.Decimal(f) : nil }
            return nil
        }

        func make(_ d: Foundation.Decimal) -> PyValue {
            .instance(PyInstance(pyClass: cls, nativeData: d))
        }

        cls.nativeInit = { _, args, _ in
            guard let first = args.first else { return make(0) }
            guard let d = toDec(first) else {
                throw PyRuntimeError.exception("ValueError", "Invalid Decimal value: \(first.repr())")
            }
            return make(d)
        }

        func bin(_ name: String, _ op: @escaping (Foundation.Decimal, Foundation.Decimal) throws -> Foundation.Decimal) {
            cls.attributes[name] = .nativeFunction(PyNativeFunction(name: "Decimal.\(name)") { _, args, _ in
                guard let a = toDec((try args.arg(0))), let b = toDec((try args.arg(1))) else { return .string("__NotImplemented__") }
                return make(try op(a, b))
            })
        }
        bin("__add__") { $0 + $1 }
        bin("__radd__") { $1 + $0 }
        bin("__sub__") { $0 - $1 }
        bin("__rsub__") { $1 - $0 }
        bin("__mul__") { $0 * $1 }
        bin("__rmul__") { $1 * $0 }
        bin("__truediv__") { a, b in
            guard b != 0 else { throw PyRuntimeError.exception("ZeroDivisionError", "Division by zero") }
            return a / b
        }
        cls.attributes["__neg__"] = .nativeFunction(PyNativeFunction(name: "Decimal.__neg__") { _, args, _ in
            make(-(toDec((try args.arg(0))) ?? 0))
        })
        cls.attributes["__abs__"] = .nativeFunction(PyNativeFunction(name: "Decimal.__abs__") { _, args, _ in
            let d = toDec((try args.arg(0))) ?? 0
            return make(d < 0 ? -d : d)
        })
        cls.attributes["__float__"] = .nativeFunction(PyNativeFunction(name: "Decimal.__float__") { _, args, _ in
            .float(NSDecimalNumber(decimal: toDec((try args.arg(0))) ?? 0).doubleValue)
        })
        cls.attributes["__eq__"] = .nativeFunction(PyNativeFunction(name: "Decimal.__eq__") { _, args, _ in
            guard let a = toDec((try args.arg(0))), let b = toDec((try args.arg(1))) else { return .bool(false) }
            return .bool(a == b)
        })
        cls.attributes["__lt__"] = .nativeFunction(PyNativeFunction(name: "Decimal.__lt__") { _, args, _ in
            guard let a = toDec((try args.arg(0))), let b = toDec((try args.arg(1))) else { throw PyRuntimeError.exception("TypeError", "unorderable") }
            return .bool(a < b)
        })
        cls.attributes["__str__"] = .nativeFunction(PyNativeFunction(name: "Decimal.__str__") { _, args, _ in
            .string((toDec((try args.arg(0))) ?? 0).description)
        })
        cls.attributes["__repr__"] = .nativeFunction(PyNativeFunction(name: "Decimal.__repr__") { _, args, _ in
            .string("Decimal('\((toDec((try args.arg(0))) ?? 0).description)')")
        })
        cls.attributes["quantize"] = .nativeFunction(PyNativeFunction(name: "Decimal.quantize") { _, args, _ in
            guard let a = toDec((try args.arg(0))), let exp = toDec((try args.arg(1))) else {
                throw PyRuntimeError.exception("TypeError", "quantize() requires Decimal")
            }
            let s = exp.description
            let scale = s.firstIndex(of: ".").map { s.distance(from: s.index(after: $0), to: s.endIndex) } ?? 0
            var input = a
            var rounded = Foundation.Decimal()
            NSDecimalRound(&rounded, &input, scale, .bankers)
            return make(rounded)
        })

        return PyModule(name: "decimal", attributes: ["Decimal": .classObject(cls)])
    }
}
