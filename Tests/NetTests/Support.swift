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
