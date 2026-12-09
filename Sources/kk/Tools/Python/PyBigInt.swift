import Foundation

/// Arbitrary-precision signed integer matching Python's `int` semantics
/// (floor division, Python modulo, two's-complement bitwise ops, exact `pow(a, b, m)`).
struct PyBigInt: Hashable, Comparable, Sendable, CustomStringConvertible, ExpressibleByIntegerLiteral {
    /// Magnitude stored in little-endian base 2^32 limbs (no trailing zeros).
    private(set) var limbs: [UInt32]
    /// True iff value < 0. Zero always has `isNegative == false` and `limbs == []`.
    private(set) var isNegative: Bool

    static let zero = PyBigInt(limbs: [], isNegative: false)
    static let one = PyBigInt(limbs: [1], isNegative: false)
    static let maxBitLength = 65_536

    init(limbs: [UInt32], isNegative: Bool) {
        var trimmed = limbs
        while trimmed.last == 0 { trimmed.removeLast() }
        self.limbs = trimmed
        self.isNegative = trimmed.isEmpty ? false : isNegative
    }

    init(integerLiteral value: Int64) {
        self.init(value)
    }

    init(_ value: Int) {
        self.init(Int64(value))
    }

    init(_ value: Int64) {
        if value == 0 {
            self.init(limbs: [], isNegative: false)
            return
        }
        let neg = value < 0
        let mag: UInt64 = neg ? (0 &- UInt64(bitPattern: value)) : UInt64(value)
        self.init(magnitude: mag, isNegative: neg)
    }

    init(_ value: UInt64) {
        self.init(magnitude: value, isNegative: false)
    }

    private init(magnitude: UInt64, isNegative: Bool) {
        let lo = UInt32(truncatingIfNeeded: magnitude)
        let hi = UInt32(truncatingIfNeeded: magnitude >> 32)
        if hi != 0 {
            self.init(limbs: [lo, hi], isNegative: isNegative)
        } else if lo != 0 {
            self.init(limbs: [lo], isNegative: isNegative)
        } else {
            self.init(limbs: [], isNegative: false)
        }
    }

    init?(_ text: String, radix: Int = 10) {
        guard (2...36).contains(radix) else { return nil }
        // Like CPython's int max_str_digits guard: quadratic parsing of huge literals would stall.
        guard text.utf8.count <= 25_000 else { return nil }
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        var negative = false
        if s.hasPrefix("-") {
            negative = true
            s.removeFirst()
        } else if s.hasPrefix("+") {
            s.removeFirst()
        }
        s = s.replacingOccurrences(of: "_", with: "")
        guard !s.isEmpty else { return nil }

        let base = UInt32(radix)
        var acc = PyBigInt.zero
        for ch in s {
            guard let digit = Self.digitValue(ch), digit < radix else { return nil }
            acc = acc.multipliedByUInt32(base).addedUInt32(UInt32(digit))
        }
        self = negative ? -acc : acc
    }

    private static func digitValue(_ ch: Character) -> Int? {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return nil }
        let v = scalar.value
        if v >= 48 && v <= 57 { return Int(v - 48) }
        if v >= 65 && v <= 90 { return Int(v - 55) }
        if v >= 97 && v <= 122 { return Int(v - 87) }
        return nil
    }

    var isZero: Bool { limbs.isEmpty }

    var bitLength: Int {
        guard let top = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }

    var intValue: Int? {
        guard let i64 = int64Value else { return nil }
        return Int(exactly: i64)
    }

    var int64Value: Int64? {
        if limbs.isEmpty { return 0 }
        guard limbs.count <= 2 else { return nil }
        let mag = UInt64(limbs[0]) | (limbs.count == 2 ? (UInt64(limbs[1]) << 32) : 0)
        if isNegative {
            if mag == UInt64(Int64.max) + 1 { return Int64.min }
            guard mag <= UInt64(Int64.max) else { return nil }
            return -Int64(mag)
        } else {
            guard mag <= UInt64(Int64.max) else { return nil }
            return Int64(mag)
        }
    }

    var doubleValue: Double {
        if limbs.isEmpty { return 0.0 }
        var result = 0.0
        for limb in limbs.reversed() {
            result = result * 4294967296.0 + Double(limb)
        }
        return isNegative ? -result : result
    }

    static func fromDoubleTruncating(_ value: Double) -> PyBigInt? {
        guard value.isFinite else { return nil }
        let truncated = value.rounded(.towardZero)
        if truncated == 0 { return .zero }
        if let i64 = Int64(exactly: truncated) { return PyBigInt(i64) }
        let negative = truncated < 0
        let absVal = abs(truncated)
        let bits = absVal.bitPattern
        let exp = Int((bits >> 52) & 0x7FF) - 1023
        let mantissa = (bits & 0x000F_FFFF_FFFF_FFFF) | 0x0010_0000_0000_0000
        let shift = exp - 52
        var result = PyBigInt(mantissa)
        if shift > 0 {
            result = result << shift
        } else if shift < 0 {
            result = result >> (-shift)
        }
        return negative ? -result : result
    }

    var magnitude: PyBigInt { PyBigInt(limbs: limbs, isNegative: false) }

    static prefix func - (value: PyBigInt) -> PyBigInt {
        PyBigInt(limbs: value.limbs, isNegative: !value.isNegative)
    }

    // MARK: - Comparison

    private static func compareMagnitudes(_ a: [UInt32], _ b: [UInt32]) -> Int {
        if a.count != b.count { return a.count < b.count ? -1 : 1 }
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            if a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
        }
        return 0
    }

    static func < (lhs: PyBigInt, rhs: PyBigInt) -> Bool {
        if lhs.isNegative != rhs.isNegative { return lhs.isNegative }
        let cmp = compareMagnitudes(lhs.limbs, rhs.limbs)
        return lhs.isNegative ? (cmp > 0) : (cmp < 0)
    }

    // MARK: - Addition & Subtraction

    private static func addMagnitudes(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        let count = max(a.count, b.count)
        var result = [UInt32]()
        result.reserveCapacity(count + 1)
        var carry: UInt64 = 0
        for i in 0..<count {
            let av: UInt64 = i < a.count ? UInt64(a[i]) : 0
            let bv: UInt64 = i < b.count ? UInt64(b[i]) : 0
            let sum = av + bv + carry
            result.append(UInt32(truncatingIfNeeded: sum))
            carry = sum >> 32
        }
        if carry != 0 { result.append(UInt32(carry)) }
        return result
    }

    /// Assumes |a| >= |b|.
    private static func subMagnitudes(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var result = [UInt32]()
        result.reserveCapacity(a.count)
        var borrow: Int64 = 0
        for i in 0..<a.count {
            let av = Int64(a[i])
            let bv = i < b.count ? Int64(b[i]) : 0
            var diff = av - bv - borrow
            if diff < 0 {
                diff += 1 << 32
                borrow = 1
            } else {
                borrow = 0
            }
            result.append(UInt32(diff))
        }
        return result
    }

    static func + (lhs: PyBigInt, rhs: PyBigInt) -> PyBigInt {
        if lhs.isNegative == rhs.isNegative {
            return PyBigInt(limbs: addMagnitudes(lhs.limbs, rhs.limbs), isNegative: lhs.isNegative)
        }
        let cmp = compareMagnitudes(lhs.limbs, rhs.limbs)
        if cmp == 0 { return .zero }
        if cmp > 0 {
            return PyBigInt(limbs: subMagnitudes(lhs.limbs, rhs.limbs), isNegative: lhs.isNegative)
        } else {
            return PyBigInt(limbs: subMagnitudes(rhs.limbs, lhs.limbs), isNegative: rhs.isNegative)
        }
    }

    static func - (lhs: PyBigInt, rhs: PyBigInt) -> PyBigInt {
        lhs + (-rhs)
    }

    // MARK: - Multiplication

    private func multipliedByUInt32(_ factor: UInt32) -> PyBigInt {
        if isZero || factor == 0 { return .zero }
        var out = [UInt32]()
        out.reserveCapacity(limbs.count + 1)
        var carry: UInt64 = 0
        let f = UInt64(factor)
        for limb in limbs {
            let prod = UInt64(limb) * f + carry
            out.append(UInt32(truncatingIfNeeded: prod))
            carry = prod >> 32
        }
        if carry != 0 { out.append(UInt32(carry)) }
        return PyBigInt(limbs: out, isNegative: isNegative)
    }

    private func addedUInt32(_ addend: UInt32) -> PyBigInt {
        if addend == 0 { return self }
        return self + PyBigInt(UInt64(addend))
    }

    static func * (lhs: PyBigInt, rhs: PyBigInt) -> PyBigInt {
        if lhs.isZero || rhs.isZero { return .zero }
        var out = [UInt32](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
        for i in 0..<lhs.limbs.count {
            var carry: UInt64 = 0
            let av = UInt64(lhs.limbs[i])
            for j in 0..<rhs.limbs.count {
                let prod = av * UInt64(rhs.limbs[j]) + UInt64(out[i + j]) + carry
                out[i + j] = UInt32(truncatingIfNeeded: prod)
                carry = prod >> 32
            }
            out[i + rhs.limbs.count] = UInt32(carry)
        }
        return PyBigInt(limbs: out, isNegative: lhs.isNegative != rhs.isNegative)
    }

    // MARK: - Division & Modulo (Python floor-division semantics)

    private static func divModUInt32(_ limbs: [UInt32], divisor: UInt32) -> ([UInt32], UInt32) {
        var quotient = [UInt32](repeating: 0, count: limbs.count)
        var remainder: UInt64 = 0
        let d = UInt64(divisor)
        for i in stride(from: limbs.count - 1, through: 0, by: -1) {
            let cur = (remainder << 32) | UInt64(limbs[i])
            quotient[i] = UInt32(cur / d)
            remainder = cur % d
        }
        while quotient.last == 0 { quotient.removeLast() }
        return (quotient, UInt32(remainder))
    }

    /// Unsigned quotient and remainder for |a| / |b| (b != 0).
    private static func unsignedDivMod(_ a: PyBigInt, _ b: PyBigInt) -> (PyBigInt, PyBigInt) {
        let cmp = compareMagnitudes(a.limbs, b.limbs)
        if cmp < 0 { return (.zero, a.magnitude) }
        if cmp == 0 { return (.one, .zero) }
        if b.limbs.count == 1 {
            let (q, r) = divModUInt32(a.limbs, divisor: b.limbs[0])
            return (PyBigInt(limbs: q, isNegative: false), PyBigInt(UInt64(r)))
        }
        // Binary long division in 32-bit chunks via bit-by-bit shift (clean, fast for typical sizes).
        let nBits = a.bitLength
        var qLimbs = [UInt32](repeating: 0, count: a.limbs.count)
        var rem = PyBigInt.zero
        for bit in stride(from: nBits - 1, through: 0, by: -1) {
            rem = rem.shiftedLeftOneBit()
            if (a.limbs[bit >> 5] & (1 << (bit & 31))) != 0 {
                if rem.limbs.isEmpty { rem = .one }
                else { rem.limbs[0] |= 1 }
            }
            if compareMagnitudes(rem.limbs, b.limbs) >= 0 {
                rem = PyBigInt(limbs: subMagnitudes(rem.limbs, b.limbs), isNegative: false)
                qLimbs[bit >> 5] |= (1 << (bit & 31))
            }
        }
        return (PyBigInt(limbs: qLimbs, isNegative: false), rem)
    }

    private func shiftedLeftOneBit() -> PyBigInt {
        if isZero { return .zero }
        var out = [UInt32](repeating: 0, count: limbs.count)
        var carry: UInt32 = 0
        for i in 0..<limbs.count {
            let v = limbs[i]
            out[i] = (v << 1) | carry
            carry = v >> 31
        }
        if carry != 0 { out.append(carry) }
        return PyBigInt(limbs: out, isNegative: isNegative)
    }

    /// Python `divmod(a, b)`: quotient rounded toward -infinity, remainder has sign of `b`.
    static func pythonDivMod(_ a: PyBigInt, _ b: PyBigInt) -> (quotient: PyBigInt, remainder: PyBigInt) {
        precondition(!b.isZero, "Division by zero")
        let (qMag, rMag) = unsignedDivMod(a, b)
        if a.isNegative == b.isNegative {
            return (qMag, rMag.isZero ? .zero : PyBigInt(limbs: rMag.limbs, isNegative: b.isNegative))
        } else {
            if rMag.isZero {
                return (-qMag, .zero)
            } else {
                let q = -(qMag + .one)
                let r = b.magnitude - rMag
                return (q, PyBigInt(limbs: r.limbs, isNegative: b.isNegative))
            }
        }
    }

    static func / (lhs: PyBigInt, rhs: PyBigInt) -> PyBigInt {
        pythonDivMod(lhs, rhs).quotient
    }

    static func % (lhs: PyBigInt, rhs: PyBigInt) -> PyBigInt {
        pythonDivMod(lhs, rhs).remainder
    }

    // MARK: - Exponentiation, GCD, Integer Square Root

    func raised(to exponent: PyBigInt, modulus: PyBigInt? = nil) throws -> PyBigInt {
        if let mod = modulus {
            if mod.isZero { throw PyBigIntError.divisionByZero }
            if exponent.isNegative {
                let inv = try self.modInverse(modulus: mod)
                return try inv.raised(to: -exponent, modulus: mod)
            }
            var base = self % mod
            var exp = exponent
            var result = PyBigInt.one % mod
            while !exp.isZero {
                if (exp.limbs[0] & 1) != 0 {
                    result = (result * base) % mod
                }
                base = (base * base) % mod
                exp = exp >> 1
            }
            return result
        }
        guard !exponent.isNegative else { throw PyBigIntError.negativeExponent }
        if exponent.isZero { return .one }
        if self == .zero { return .zero }
        if self == .one { return .one }
        if self == PyBigInt(-1) { return (exponent.limbs[0] & 1) == 0 ? .one : PyBigInt(-1) }
        guard let expInt = exponent.intValue, expInt <= 65_536 else {
            throw PyBigIntError.overflow
        }
        let estimatedBits = max(1, bitLength) * expInt
        guard estimatedBits <= Self.maxBitLength else {
            throw PyBigIntError.overflow
        }
        var base = self
        var e = expInt
        var result = PyBigInt.one
        while e > 0 {
            if (e & 1) != 0 { result = result * base }
            e >>= 1
            if e > 0 { base = base * base }
        }
        return result
    }

    func modInverse(modulus: PyBigInt) throws -> PyBigInt {
        let m = modulus.magnitude
        guard m > .zero else { throw PyBigIntError.divisionByZero }
        var (oldR, r) = (self % m, m)
        var (oldS, s) = (PyBigInt.one, PyBigInt.zero)
        while !r.isZero {
            let (q, rem) = PyBigInt.pythonDivMod(oldR, r)
            (oldR, r) = (r, rem)
            (oldS, s) = (s, oldS - q * s)
        }
        guard oldR == .one else { throw PyBigIntError.notInvertible }
        return oldS % m
    }

    static func gcd(_ a: PyBigInt, _ b: PyBigInt) -> PyBigInt {
        var x = a.magnitude
        var y = b.magnitude
        while !y.isZero {
            let (_, rem) = unsignedDivMod(x, y)
            x = y
            y = rem
        }
        return x
    }

    static func isqrt(_ n: PyBigInt) -> PyBigInt {
        precondition(!n.isNegative)
        if n.isZero { return .zero }
        var x = PyBigInt.one << ((n.bitLength + 1) / 2)
        while true {
            let y = (x + (n / x)) >> 1
            if y >= x { return x }
            x = y
        }
    }

    // MARK: - Bitwise operations (Python infinite two's complement)

    static prefix func ~ (value: PyBigInt) -> PyBigInt {
        -(value + .one)
    }

    static func << (lhs: PyBigInt, shift: Int) -> PyBigInt {
        if shift == 0 || lhs.isZero { return lhs }
        if shift < 0 { return lhs >> (-shift) }
        let wordShift = shift / 32
        let bitShift = shift % 32
        var out = [UInt32](repeating: 0, count: wordShift)
        if bitShift == 0 {
            out.append(contentsOf: lhs.limbs)
        } else {
            var carry: UInt32 = 0
            for limb in lhs.limbs {
                out.append((limb << bitShift) | carry)
                carry = limb >> (32 - bitShift)
            }
            if carry != 0 { out.append(carry) }
        }
        return PyBigInt(limbs: out, isNegative: lhs.isNegative)
    }

    static func >> (lhs: PyBigInt, shift: Int) -> PyBigInt {
        if shift == 0 || lhs.isZero { return lhs }
        if shift < 0 { return lhs << (-shift) }
        let wordShift = shift / 32
        let bitShift = shift % 32
        if wordShift >= lhs.limbs.count {
            return lhs.isNegative ? PyBigInt(-1) : .zero
        }
        var out = [UInt32]()
        out.reserveCapacity(lhs.limbs.count - wordShift)
        if bitShift == 0 {
            out.append(contentsOf: lhs.limbs[wordShift...])
        } else {
            for i in wordShift..<lhs.limbs.count {
                let low = lhs.limbs[i] >> bitShift
                let high = (i + 1 < lhs.limbs.count) ? (lhs.limbs[i + 1] << (32 - bitShift)) : 0
                out.append(low | high)
            }
        }
        var shifted = PyBigInt(limbs: out, isNegative: lhs.isNegative)
        if lhs.isNegative {
            // Python right-shifts negative integers toward -infinity.
            var hadTruncatedBits = false
            for i in 0..<wordShift where lhs.limbs[i] != 0 {
                hadTruncatedBits = true
                break
            }
            if !hadTruncatedBits && bitShift > 0 {
                let mask: UInt32 = (1 << bitShift) - 1
                if (lhs.limbs[wordShift] & mask) != 0 { hadTruncatedBits = true }
            }
            if hadTruncatedBits { shifted = shifted - .one }
        }
        return shifted
    }

    private func twosComplementLimbs(count: Int) -> [UInt32] {
        if !isNegative {
            var out = limbs
            if out.count < count { out.append(contentsOf: repeatElement(0, count: count - out.count)) }
            return out
        }
        // ~x + 1 for negative: invert magnitude and add 1
        var out = [UInt32](repeating: 0, count: count)
        var carry: UInt64 = 1
        for i in 0..<count {
            let v: UInt32 = i < limbs.count ? limbs[i] : 0
            let sum = UInt64(~v) + carry
            out[i] = UInt32(truncatingIfNeeded: sum)
            carry = sum >> 32
        }
        return out
    }

    private static func fromTwosComplement(_ limbs: [UInt32], negative: Bool) -> PyBigInt {
        if !negative {
            return PyBigInt(limbs: limbs, isNegative: false)
        }
        var mag = [UInt32](repeating: 0, count: limbs.count)
        var carry: UInt64 = 1
        for i in 0..<limbs.count {
            let sum = UInt64(~limbs[i]) + carry
            mag[i] = UInt32(truncatingIfNeeded: sum)
            carry = sum >> 32
        }
        if carry != 0 { mag.append(UInt32(carry)) }
        return PyBigInt(limbs: mag, isNegative: true)
    }

    static func & (lhs: PyBigInt, rhs: PyBigInt) -> PyBigInt {
        let count = max(lhs.limbs.count, rhs.limbs.count)
        let a = lhs.twosComplementLimbs(count: count)
        let b = rhs.twosComplementLimbs(count: count)
        let out = zip(a, b).map(&)
        return fromTwosComplement(out, negative: lhs.isNegative && rhs.isNegative)
    }

    static func | (lhs: PyBigInt, rhs: PyBigInt) -> PyBigInt {
        let count = max(lhs.limbs.count, rhs.limbs.count)
        let a = lhs.twosComplementLimbs(count: count)
        let b = rhs.twosComplementLimbs(count: count)
        let out = zip(a, b).map(|)
        return fromTwosComplement(out, negative: lhs.isNegative || rhs.isNegative)
    }

    static func ^ (lhs: PyBigInt, rhs: PyBigInt) -> PyBigInt {
        let count = max(lhs.limbs.count, rhs.limbs.count)
        let a = lhs.twosComplementLimbs(count: count)
        let b = rhs.twosComplementLimbs(count: count)
        let out = zip(a, b).map(^)
        return fromTwosComplement(out, negative: lhs.isNegative != rhs.isNegative)
    }

    // MARK: - Formatting

    var description: String { toString(radix: 10) }

    func toString(radix: Int = 10, uppercase: Bool = false) -> String {
        precondition((2...36).contains(radix))
        if isZero { return "0" }
        let digits = Array(uppercase ? "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ" : "0123456789abcdefghijklmnopqrstuvwxyz")
        if radix == 10 {
            // Divide by 10^9 at a time for fast decimal formatting.
            var cur = limbs
            var chunks: [UInt32] = []
            while !cur.isEmpty {
                let (q, r) = Self.divModUInt32(cur, divisor: 1_000_000_000)
                chunks.append(r)
                cur = q
            }
            var out = isNegative ? "-" : ""
            out += String(chunks.removeLast())
            for chunk in chunks.reversed() {
                let s = String(chunk)
                if s.count < 9 { out += String(repeating: "0", count: 9 - s.count) }
                out += s
            }
            return out
        }
        var cur = limbs
        var chars: [Character] = []
        let base = UInt32(radix)
        while !cur.isEmpty {
            let (q, r) = Self.divModUInt32(cur, divisor: base)
            chars.append(digits[Int(r)])
            cur = q
        }
        if isNegative { chars.append("-") }
        return String(chars.reversed())
    }
}

enum PyBigIntError: Error, Sendable {
    case divisionByZero
    case negativeExponent
    case overflow
    case notInvertible
}
