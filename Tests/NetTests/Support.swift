// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Net

let loremIpsum: [UInt8] = Array("""

Lorem ipsum dolor sit amet, consectetur adipiscing elit.
Donec pretium ante erat, vitae sodales mi varius quis.
Etiam vestibulum lorem vel urna tempor, eu fermentum odio aliquam.
Aliquam consequat urna vitae ipsum pulvinar, in blandit purus eleifend.

""".utf8)

let anyLoopback = SocketAddress.v4(.loopback, port: 0)

/// Raises the open-file soft limit as far as the hard limit allows, and returns it.
@discardableResult
func raiseFileLimit(to wanted: Int) -> Int {
    var limit = rlimit()
    #if canImport(Glibc)
    let resource = __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
    #else
    let resource = RLIMIT_NOFILE
    #endif
    guard getrlimit(resource, &limit) == 0 else { return 256 }
    if limit.rlim_cur < rlim_t(wanted) {
        limit.rlim_cur = min(rlim_t(wanted), limit.rlim_max)
        _ = setrlimit(resource, &limit)
        _ = getrlimit(resource, &limit)
    }
    return Int(clamping: limit.rlim_cur)
}

/// A connected pair: (client, server side).
func tcpPair(reactor: Reactor = .shared) async throws -> (TCPStream, TCPStream) {
    let listener = try TCPListener.bind(anyLoopback, reactor: reactor)
    defer { listener.close() }
    let address = try listener.localAddress
    async let accepted = listener.accept()
    let client = try await TCPStream.connect(to: address, reactor: reactor)
    let server = try await accepted.0
    return (client, server)
}

/// A fresh, empty temporary directory. `body` gets the path of a socket file inside it.
func withSocketPath<R>(_ body: (String) async throws -> R) async throws -> R {
    var template = Array("/tmp/swift-net-XXXXXX".utf8CString)
    guard let dir = mkdtemp(&template) else { throw NetError.system(errno: errno, operation: "mkdtemp") }
    let directory = String(cString: dir)
    let path = directory + "/socket"
    defer {
        _ = unlink(path)
        _ = rmdir(directory)
    }
    return try await body(path)
}

/// Whether this host can bind an IPv6 loopback socket. Some CI containers
/// have no IPv6 at all, so IPv6 socket tests are skipped there.
let ipv6LoopbackAvailable: Bool = (try? UDPSocket.bind(.v6(.loopback, port: 0)))?.close() != nil
