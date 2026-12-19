// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

/// An IPv4 address.
public struct IPv4Address: Sendable, Hashable, CustomStringConvertible {
    /// The address in host byte order: `127.0.0.1` is `0x7f00_0001`.
    public var bits: UInt32

    /// Creates an address from its four octets.
    public init(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) {
        bits = UInt32(a) << 24 | UInt32(b) << 16 | UInt32(c) << 8 | UInt32(d)
    }

    /// Creates an address from its value in host byte order.
    public init(bits: UInt32) {
        self.bits = bits
    }

    /// Parses dotted-decimal notation such as `"192.168.0.1"`. Octal and hex forms
    /// (`"0127.0.0.1"`, `"0x10.0.0.1"`) are rejected, as in Rust's `Ipv4Addr::from_str`.
    public init?(_ string: some StringProtocol) {
        let bytes = Array(string.utf8)
        guard bytes.count <= 15, let value = AddressParser.parse(bytes, { $0.readIPv4() }) else { return nil }
        self = value
    }

    /// `127.0.0.1`.
    public static let loopback = IPv4Address(127, 0, 0, 1)
    /// `0.0.0.0`.
    public static let unspecified = IPv4Address(0, 0, 0, 0)

    /// The four octets, most significant first.
    public var octets: [UInt8] {
        [UInt8(truncatingIfNeeded: bits >> 24), UInt8(truncatingIfNeeded: bits >> 16),
         UInt8(truncatingIfNeeded: bits >> 8), UInt8(truncatingIfNeeded: bits)]
    }

    public var description: String {
        octets.map(String.init).joined(separator: ".")
    }
}

/// An IPv6 address.
public struct IPv6Address: Sendable, Hashable, CustomStringConvertible {
    /// The eight 16-bit segments, most significant first.
    public private(set) var segments: [UInt16]

    /// Creates an address from its eight segments.
    public init(_ a: UInt16, _ b: UInt16, _ c: UInt16, _ d: UInt16,
                _ e: UInt16, _ f: UInt16, _ g: UInt16, _ h: UInt16) {
        segments = [a, b, c, d, e, f, g, h]
    }

    /// Creates an address from eight segments.
    ///
    /// - Precondition: `segments.count == 8`.
    public init(segments: [UInt16]) {
        precondition(segments.count == 8, "an IPv6 address has 8 segments")
        self.segments = segments
    }

    /// Parses an address such as `"2001:db8::c0a8:1"` or `"::192.168.0.1"`.
    public init?(_ string: some StringProtocol) {
        guard let value = AddressParser.parse(Array(string.utf8), { $0.readIPv6() }) else { return nil }
        self = value
    }

    /// `::1`.
    public static let loopback = IPv6Address(0, 0, 0, 0, 0, 0, 0, 1)
    /// `::`.
    public static let unspecified = IPv6Address(0, 0, 0, 0, 0, 0, 0, 0)

    /// The sixteen octets, most significant first.
    public var octets: [UInt8] {
        segments.flatMap { [UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0)] }
    }

    /// The RFC 5952 text form: lowercase hex, with the longest run of two or more zero
    /// segments written as `::`. IPv4-mapped addresses print as `::ffff:a.b.c.d`.
    public var description: String {
        if segments[0..<5].allSatisfy({ $0 == 0 }) && segments[5] == 0xffff {
            let v4 = IPv4Address(bits: UInt32(segments[6]) << 16 | UInt32(segments[7]))
            return "::ffff:\(v4)"
        }
        // Find the longest run of zero segments, first one wins on ties.
        var bestStart = -1, bestLength = 0, runStart = -1
        for i in 0...8 {
            if i < 8 && segments[i] == 0 {
                if runStart < 0 { runStart = i }
            } else if runStart >= 0 {
                if i - runStart > bestLength { bestStart = runStart; bestLength = i - runStart }
                runStart = -1
            }
        }
        func hex(_ range: Range<Int>) -> String {
            segments[range].map { String($0, radix: 16) }.joined(separator: ":")
        }
        guard bestLength >= 2 else { return hex(0..<8) }
        return hex(0..<bestStart) + "::" + hex((bestStart + bestLength)..<8)
    }
}

/// An IPv4 or IPv6 address.
public enum IPAddress: Sendable, Hashable, CustomStringConvertible {
    case v4(IPv4Address)
    case v6(IPv6Address)

    /// Parses either form, trying IPv4 first.
    public init?(_ string: some StringProtocol) {
        guard let value = AddressParser.parse(Array(string.utf8), { $0.readIP() }) else { return nil }
        self = value
    }

    public var description: String {
        switch self {
        case let .v4(address): address.description
        case let .v6(address): address.description
        }
    }
}

/// A port of the parser in Rust's `core::net::parser`. Each `read` either consumes its
/// input and returns a value, or returns `nil` and leaves the position where it was.
struct AddressParser {
    let input: [UInt8]
    var position = 0

    static func parse<T>(_ input: [UInt8], _ body: (inout AddressParser) -> T?) -> T? {
        var parser = AddressParser(input: input)
        let result = body(&parser)
        return parser.position == input.count ? result : nil
    }

    mutating func atomically<T>(_ body: (inout AddressParser) -> T?) -> T? {
        let saved = position
        let result = body(&self)
        if result == nil { position = saved }
        return result
    }

    mutating func readChar() -> UInt8? {
        guard position < input.count else { return nil }
        defer { position += 1 }
        return input[position]
    }

    mutating func readGiven(_ target: UInt8) -> Bool {
        atomically { p in p.readChar() == target ? true : nil } ?? false
    }

    mutating func readSeparator<T>(_ separator: UInt8, index: Int, _ body: (inout AddressParser) -> T?) -> T? {
        atomically { p in
            if index > 0 && !p.readGiven(separator) { return nil }
            return body(&p)
        }
    }

    static func digit(_ byte: UInt8, radix: UInt32) -> UInt32? {
        let value: UInt32
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): value = UInt32(byte - UInt8(ascii: "0"))
        case UInt8(ascii: "a")...UInt8(ascii: "z"): value = UInt32(byte - UInt8(ascii: "a")) + 10
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): value = UInt32(byte - UInt8(ascii: "A")) + 10
        default: return nil
        }
        return value < radix ? value : nil
    }

    mutating func readRadix(_ radix: UInt32, maxDigits: Int, allowZeroPrefix: Bool, max: UInt32) -> UInt32? {
        atomically { p in
            guard let first = p.readChar().flatMap({ Self.digit($0, radix: radix) }) else { return nil }
            var result = first
            var count = 1
            while let digit = p.atomically({ q in q.readChar().flatMap { Self.digit($0, radix: radix) } }) {
                if count >= maxDigits { return nil }
                result = result * radix + digit
                count += 1
            }
            if !allowZeroPrefix && first == 0 && count > 1 { return nil }
            return result <= max ? result : nil
        }
    }

    mutating func readDecimal(max: UInt32) -> UInt32? {
        atomically { p in
            guard let first = p.readChar().flatMap({ Self.digit($0, radix: 10) }) else { return nil }
            var result = first
            guard result <= max else { return nil }
            while let digit = p.atomically({ q in q.readChar().flatMap { Self.digit($0, radix: 10) } }) {
                let product = result.multipliedReportingOverflow(by: 10)
                guard !product.overflow else { return nil }
                let sum = product.partialValue.addingReportingOverflow(digit)
                guard !sum.overflow, sum.partialValue <= max else { return nil }
                result = sum.partialValue
            }
            return result
        }
    }

    mutating func readIPv4() -> IPv4Address? {
        atomically { p in
            var groups: [UInt8] = []
            for i in 0..<4 {
                guard let group = p.readSeparator(UInt8(ascii: "."), index: i, { q in
                    q.readRadix(10, maxDigits: 3, allowZeroPrefix: false, max: 255)
                }) else { return nil }
                groups.append(UInt8(group))
            }
            return IPv4Address(groups[0], groups[1], groups[2], groups[3])
        }
    }

    /// Reads up to `limit` groups. Returns how many were read and whether the last two
    /// came from an embedded IPv4 address.
    private mutating func readGroups(into groups: inout [UInt16], limit: Int) -> (Int, Bool) {
        for i in 0..<limit {
            if i < limit - 1 {
                if let v4 = readSeparator(UInt8(ascii: ":"), index: i, { $0.readIPv4() }) {
                    groups[i] = UInt16(truncatingIfNeeded: v4.bits >> 16)
                    groups[i + 1] = UInt16(truncatingIfNeeded: v4.bits)
                    return (i + 2, true)
                }
            }
            guard let group = readSeparator(UInt8(ascii: ":"), index: i, { q in
                q.readRadix(16, maxDigits: 4, allowZeroPrefix: true, max: 0xffff)
            }) else { return (i, false) }
            groups[i] = UInt16(group)
        }
        return (limit, false)
    }

    mutating func readIPv6() -> IPv6Address? {
        atomically { p in
            var head = [UInt16](repeating: 0, count: 8)
            let (headSize, headIPv4) = p.readGroups(into: &head, limit: 8)
            if headSize == 8 { return IPv6Address(segments: head) }
            if headIPv4 { return nil }
            guard p.readGiven(UInt8(ascii: ":")), p.readGiven(UInt8(ascii: ":")) else { return nil }
            var tail = [UInt16](repeating: 0, count: 7)
            let (tailSize, _) = p.readGroups(into: &tail, limit: 8 - (headSize + 1))
            for i in 0..<tailSize { head[8 - tailSize + i] = tail[i] }
            return IPv6Address(segments: head)
        }
    }

    mutating func readIP() -> IPAddress? {
        if let v4 = readIPv4() { return .v4(v4) }
        return readIPv6().map(IPAddress.v6)
    }

    mutating func readPort() -> UInt16? {
        atomically { p in
            guard p.readGiven(UInt8(ascii: ":")) else { return nil }
            return p.readDecimal(max: UInt32(UInt16.max)).map { UInt16($0) }
        }
    }

    mutating func readScopeID() -> UInt32? {
        atomically { p in
            guard p.readGiven(UInt8(ascii: "%")) else { return nil }
            return p.readDecimal(max: UInt32.max)
        }
    }

    mutating func readSocketV4() -> SocketAddress? {
        atomically { p in
            guard let ip = p.readIPv4(), let port = p.readPort() else { return nil }
            return .v4(ip, port: port)
        }
    }

    mutating func readSocketV6() -> SocketAddress? {
        atomically { p in
            guard p.readGiven(UInt8(ascii: "[")), let ip = p.readIPv6() else { return nil }
            let scope = p.readScopeID() ?? 0
            guard p.readGiven(UInt8(ascii: "]")), let port = p.readPort() else { return nil }
            return .v6(ip, port: port, scopeID: scope)
        }
    }

    mutating func readSocket() -> SocketAddress? {
        readSocketV4() ?? readSocketV6()
    }
}
