// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import Bytes
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A UDP socket.
///
/// ```swift
/// let socket = try UDPSocket.bind(.v4(.loopback, port: 0))
/// let (datagram, sender) = try await socket.receiveFrom()
/// _ = try await socket.send(datagram, to: sender)
/// ```
///
/// Each send is one datagram and each receive returns one datagram. A datagram longer than
/// `maxLength` is truncated, as with `recv(2)`. One task may receive while another sends;
/// a second task waiting in the same direction gets ``NetError/concurrentAccess``.
public final class UDPSocket: Sendable {
    let handle: SocketHandle

    init(handle: SocketHandle) {
        self.handle = handle
    }

    /// Takes ownership of `descriptor`, which must be a UDP socket.
    ///
    /// The descriptor is made non-blocking and close-on-exec and registered with `reactor`.
    /// From then on this value closes it. On failure, the descriptor is closed. This is the
    /// equivalent of async-io's `Async::new` for an existing socket.
    public convenience init(adopting descriptor: Int32, reactor: Reactor = .shared) throws(NetError) {
        self.init(handle: try SocketHandle.adopting(descriptor, reactor: reactor))
    }

    /// Creates a UDP socket bound to `address`. Bind to port 0 to get any free port.
    public static func bind(_ address: SocketAddress, reactor: Reactor = .shared) throws(NetError) -> UDPSocket {
        let fd = try makeSocket(family: address.family, type: datagramSocketType)
        try bindOrClose(fd) { fd in address.withSockAddr { Glue.bind(fd, $0, $1) } }
        return UDPSocket(handle: try SocketHandle(fd: fd, reactor: reactor))
    }

    /// Sets the default peer: `send(_:)` sends to it, and only its datagrams are received.
    public func connect(to address: SocketAddress) throws(NetError) {
        let result = try handle.withDescriptor { fd in
            address.withSockAddr { Glue.connect(fd, $0, $1) } == 0 ? 0 : errno
        }
        if result != 0 { throw .system(errno: result, operation: "connect") }
    }

    /// The address the socket is bound to.
    public var localAddress: SocketAddress {
        get throws(NetError) { try handle.inetName("getsockname") { getsockname($0, $1, $2) } }
    }

    /// The connected peer, set by ``connect(to:)``.
    public var peerAddress: SocketAddress {
        get throws(NetError) { try handle.inetName("getpeername") { getpeername($0, $1, $2) } }
    }

    /// Sends one datagram to the connected peer. Returns the bytes sent.
    @discardableResult
    public func send(_ bytes: [UInt8]) async throws(NetError) -> Int {
        try await handle.sendDatagram(bytes) { send in send(nil, 0) }
    }

    /// Sends one datagram to the connected peer. Returns the bytes sent.
    @discardableResult
    public func send(_ bytes: Bytes) async throws(NetError) -> Int {
        try await send(bytes.array)
    }

    /// Sends one datagram to `address`. Returns the bytes sent.
    @discardableResult
    public func send(_ bytes: [UInt8], to address: SocketAddress) async throws(NetError) -> Int {
        try await handle.sendDatagram(bytes) { send in address.withSockAddr { send($0, $1) } }
    }

    /// Sends one datagram to `address`. Returns the bytes sent.
    @discardableResult
    public func send(_ bytes: Bytes, to address: SocketAddress) async throws(NetError) -> Int {
        try await send(bytes.array, to: address)
    }

    /// Receives one datagram from the connected peer.
    public func receive(maxLength: Int = 65_536) async throws(NetError) -> Bytes {
        Bytes(try await handle.receive(maxLength: maxLength, flags: 0))
    }

    /// Returns the next datagram without removing it.
    public func peek(maxLength: Int = 65_536) async throws(NetError) -> Bytes {
        Bytes(try await handle.receive(maxLength: maxLength, flags: Int32(MSG_PEEK)))
    }

    /// Receives one datagram and the address it came from.
    public func receiveFrom(maxLength: Int = 65_536) async throws(NetError) -> (Bytes, SocketAddress) {
        try await from(maxLength: maxLength, flags: 0)
    }

    /// Returns the next datagram and its sender without removing it.
    public func peekFrom(maxLength: Int = 65_536) async throws(NetError) -> (Bytes, SocketAddress) {
        try await from(maxLength: maxLength, flags: Int32(MSG_PEEK))
    }

    private func from(maxLength: Int, flags: Int32) async throws(NetError) -> (Bytes, SocketAddress) {
        let (bytes, storage, _) = try await handle.receiveFrom(maxLength: maxLength, flags: flags)
        guard let sender = SocketAddress(storage: storage) else {
            throw .system(errno: EAFNOSUPPORT, operation: "recvfrom")
        }
        return (Bytes(bytes), sender)
    }

    /// Sets `SO_BROADCAST`, which allows sending to a broadcast address.
    public func setBroadcast(_ enabled: Bool) throws(NetError) {
        var value: Int32 = enabled ? 1 : 0
        let result = try handle.withDescriptor { fd in
            setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &value, socklen_t(MemoryLayout<Int32>.size)) == 0 ? 0 : errno
        }
        if result != 0 { throw .system(errno: result, operation: "setsockopt") }
    }

    /// Closes the socket. Pending sends and receives throw ``NetError/closed``. Safe to call
    /// more than once; the socket also closes when it is deinitialized.
    public func close() {
        handle.close()
    }
}
