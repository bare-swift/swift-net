// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Port of Rust library/coretests/tests/net/parser.rs (core::net address parsing).

import Testing
@testable import Net

private let port: UInt16 = 8080
private let scopeID: UInt32 = 1337

private let ipv4 = IPv4Address(192, 168, 0, 1)
private let ipv4String = "192.168.0.1"
private let ipv4StringPort = "192.168.0.1:8080"
private let ipv4StringWithOctal = "0127.0.0.1"
private let ipv4StringWithHex = "0x10.0.0.1"

private let ipv6 = IPv6Address(0x2001, 0xdb8, 0, 0, 0, 0, 0xc0a8, 0x1)
private let ipv6StringFull = "2001:db8:0:0:0:0:c0a8:1"
private let ipv6StringCompress = "2001:db8::c0a8:1"
private let ipv6StringV4 = "2001:db8::192.168.0.1"
private let ipv6StringV4WithOctal = "2001:db8::0127.0.0.1"
private let ipv6StringV4WithHex = "2001:db8::0x10.0.0.1"
private let ipv6StringPort = "[2001:db8::c0a8:1]:8080"
private let ipv6StringPortScopeID = "[2001:db8::c0a8:1%1337]:8080"

private func socket(_ s: String) -> SocketAddress? { try? SocketAddress(s) }

@Suite struct AddressParsing {
    @Test func parseIPv4() {
        #expect(IPv4Address(ipv4String) == ipv4)
        #expect(IPv4Address(ipv4StringPort) == nil)
        #expect(IPv4Address(ipv4StringWithOctal) == nil)
        #expect(IPv4Address(ipv4StringWithHex) == nil)
        #expect(IPv4Address(ipv6StringFull) == nil)
        #expect(IPv4Address(ipv6StringCompress) == nil)
        #expect(IPv4Address(ipv6StringV4) == nil)
        #expect(IPv4Address(ipv6StringPort) == nil)
    }

    @Test func parseIPv6() {
        #expect(IPv6Address(ipv6StringFull) == ipv6)
        #expect(IPv6Address(ipv6StringCompress) == ipv6)
        #expect(IPv6Address(ipv6StringV4) == ipv6)
        #expect(IPv6Address(ipv6StringV4WithOctal) == nil)
        #expect(IPv6Address(ipv6StringV4WithHex) == nil)
        #expect(IPv6Address(ipv4String) == nil)
        #expect(IPv6Address(ipv4StringPort) == nil)
        #expect(IPv6Address(ipv6StringPort) == nil)
    }

    @Test func parseIP() {
        #expect(IPAddress(ipv4String) == .v4(ipv4))
        #expect(IPAddress(ipv6StringFull) == .v6(ipv6))
        #expect(IPAddress(ipv6StringCompress) == .v6(ipv6))
        #expect(IPAddress(ipv6StringV4) == .v6(ipv6))
        #expect(IPAddress(ipv4StringPort) == nil)
        #expect(IPAddress(ipv6StringPort) == nil)
    }

    @Test func parseSocketV4() {
        #expect(SocketAddress.parseV4(ipv4StringPort) == .v4(ipv4, port: port))
        #expect(SocketAddress.parseV4(ipv4String) == nil)
        #expect(SocketAddress.parseV4(ipv6StringFull) == nil)
        #expect(SocketAddress.parseV4(ipv6StringCompress) == nil)
        #expect(SocketAddress.parseV4(ipv6StringV4) == nil)
        #expect(SocketAddress.parseV4(ipv6StringPort) == nil)
    }

    @Test func parseSocketV6() {
        #expect(SocketAddress.parseV6(ipv6StringPort) == .v6(ipv6, port: port, scopeID: 0))
        #expect(SocketAddress.parseV6(ipv6StringPortScopeID) == .v6(ipv6, port: port, scopeID: scopeID))
        #expect(SocketAddress.parseV6(ipv4String) == nil)
        #expect(SocketAddress.parseV6(ipv4StringPort) == nil)
        #expect(SocketAddress.parseV6(ipv6StringFull) == nil)
        #expect(SocketAddress.parseV6(ipv6StringCompress) == nil)
        #expect(SocketAddress.parseV6(ipv6StringV4) == nil)
    }

    @Test func parseSocket() {
        #expect(socket(ipv4StringPort) == .v4(ipv4, port: port))
        #expect(socket(ipv6StringPort) == .v6(ipv6, port: port))
        #expect(socket(ipv4String) == nil)
        #expect(socket(ipv6StringFull) == nil)
        #expect(socket(ipv6StringCompress) == nil)
        #expect(socket(ipv6StringV4) == nil)
    }

    @Test func ipv6CornerCases() {
        #expect(IPv6Address("1::") == IPv6Address(1, 0, 0, 0, 0, 0, 0, 0))
        #expect(IPv6Address("1:1::") == IPv6Address(1, 1, 0, 0, 0, 0, 0, 0))
        #expect(IPv6Address("::1") == IPv6Address(0, 0, 0, 0, 0, 0, 0, 1))
        #expect(IPv6Address("::1:1") == IPv6Address(0, 0, 0, 0, 0, 0, 1, 1))
        #expect(IPv6Address("::") == IPv6Address(0, 0, 0, 0, 0, 0, 0, 0))
        #expect(IPv6Address("::192.168.0.1") == IPv6Address(0, 0, 0, 0, 0, 0, 0xc0a8, 0x1))
        #expect(IPv6Address("::1:192.168.0.1") == IPv6Address(0, 0, 0, 0, 0, 1, 0xc0a8, 0x1))
        #expect(IPv6Address("1:1:1:1:1:1:192.168.0.1") == IPv6Address(1, 1, 1, 1, 1, 1, 0xc0a8, 0x1))
    }

    /// Things that might not seem like failures but are.
    @Test func ipv6CornerFailures() {
        // No IP address before the ::
        #expect(IPv6Address("1:192.168.0.1::") == nil)
        // :: must have at least 1 set of zeroes
        #expect(IPv6Address("1:1:1:1::1:1:1:1") == nil)
        // Need brackets for a port
        #expect(SocketAddress.parseV6("1:1:1:1:1:1:1:1:8080") == nil)
    }
}

/// Added tests: formatting and range limits. See Tests/Vectors/EXCEPTIONS.md.
@Suite struct AddressFormatting {
    @Test func descriptions() throws {
        #expect(ipv4.description == "192.168.0.1")
        #expect(ipv6.description == "2001:db8::c0a8:1")
        #expect(IPv6Address.loopback.description == "::1")
        #expect(IPv6Address.unspecified.description == "::")
        #expect(IPv6Address(1, 0, 0, 1, 0, 0, 0, 1).description == "1:0:0:1::1")
        #expect(IPv6Address(1, 0, 1, 1, 1, 1, 1, 1).description == "1:0:1:1:1:1:1:1")
        #expect(IPv6Address(0, 0, 0, 0, 0, 0xffff, 0xc0a8, 1).description == "::ffff:192.168.0.1")
        #expect(try SocketAddress(ipv6StringPortScopeID).description == "[2001:db8::c0a8:1%1337]:8080")
        #expect(try SocketAddress(ipv4StringPort).description == ipv4StringPort)
    }

    @Test func limits() {
        #expect(IPv4Address("256.0.0.1") == nil)
        #expect(socket("1.2.3.4:65535")?.port == 65535)
        #expect(socket("1.2.3.4:65536") == nil)
        #expect(IPv6Address("12345::") == nil)
        #expect(throws: NetError.invalidAddress("localhost:80")) { try SocketAddress("localhost:80") }
    }
}
