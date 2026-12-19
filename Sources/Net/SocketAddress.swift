// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

/// An IP address and port.
///
/// Only numeric addresses are accepted: name resolution is out of scope for swift-net 0.1.
///
/// ```swift
/// let a = try SocketAddress("127.0.0.1:8080")
/// let b = try SocketAddress("[::1]:443")
/// let c = SocketAddress.v4(.loopback, port: 0)   // any free port
/// ```
public enum SocketAddress: Sendable, Hashable, CustomStringConvertible {
    case v4(IPv4Address, port: UInt16)
    case v6(IPv6Address, port: UInt16, scopeID: UInt32 = 0)

    /// Parses `"a.b.c.d:port"` or `"[ipv6]:port"`, with an optional `%scope` inside the
    /// brackets, as Rust's `SocketAddr::from_str` does.
    public init(_ string: some StringProtocol) throws(NetError) {
        guard let value = AddressParser.parse(Array(string.utf8), { $0.readSocket() }) else {
            throw .invalidAddress(String(string))
        }
        self = value
    }

    /// Creates an address from an IP address and port.
    public init(_ ip: IPAddress, port: UInt16) {
        switch ip {
        case let .v4(address): self = .v4(address, port: port)
        case let .v6(address): self = .v6(address, port: port)
        }
    }

    /// The IP address.
    public var ip: IPAddress {
        switch self {
        case let .v4(address, _): .v4(address)
        case let .v6(address, _, _): .v6(address)
        }
    }

    /// The port.
    public var port: UInt16 {
        switch self {
        case let .v4(_, port): port
        case let .v6(_, port, _): port
        }
    }

    public var description: String {
        switch self {
        case let .v4(address, port): "\(address):\(port)"
        case let .v6(address, port, 0): "[\(address)]:\(port)"
        case let .v6(address, port, scope): "[\(address)%\(scope)]:\(port)"
        }
    }

    /// Parses only the IPv4 form, as Rust's `SocketAddrV4::from_str`.
    static func parseV4(_ string: String) -> SocketAddress? {
        AddressParser.parse(Array(string.utf8)) { $0.readSocketV4() }
    }

    /// Parses only the IPv6 form, as Rust's `SocketAddrV6::from_str`.
    static func parseV6(_ string: String) -> SocketAddress? {
        AddressParser.parse(Array(string.utf8)) { $0.readSocketV6() }
    }
}
