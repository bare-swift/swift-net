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

/// A Unix domain socket listening for stream connections.
///
/// Binding to a path creates a socket file there. Closing the listener does not remove it;
/// remove it yourself before binding the same path again.
public final class UnixListener: Sendable {
    let handle: SocketHandle

    init(handle: SocketHandle) {
        self.handle = handle
    }

    /// Takes ownership of `descriptor`, which must be a listening Unix stream socket.
    ///
    /// The descriptor is made non-blocking and close-on-exec and registered with `reactor`.
    /// From then on this value closes it. On failure, the descriptor is closed. This is the
    /// equivalent of async-io's `Async::new` for an existing socket.
    public convenience init(adopting descriptor: Int32, reactor: Reactor = .shared) throws(NetError) {
        self.init(handle: try SocketHandle.adopting(descriptor, reactor: reactor))
    }

    /// Creates a socket bound to `address` and starts listening.
    public static func bind(
        _ address: UnixSocketAddress, backlog: Int32 = 128, reactor: Reactor = .shared
    ) throws(NetError) -> UnixListener {
        let fd = try makeSocket(family: AF_UNIX, type: streamSocketType)
        let bound: Int32
        do {
            bound = try address.withSockAddr { Glue.bind(fd, $0, $1) == 0 ? 0 : errno }
        } catch {
            _ = Glue.close(fd)
            throw error
        }
        if bound != 0 {
            _ = Glue.close(fd)
            throw .system(errno: bound, operation: "bind")
        }
        if listen(fd, backlog) != 0 {
            let error = lastError("listen")
            _ = Glue.close(fd)
            throw error
        }
        return UnixListener(handle: try SocketHandle(fd: fd, reactor: reactor))
    }

    /// Creates a socket bound to the file at `path` and starts listening.
    public static func bind(path: String, backlog: Int32 = 128, reactor: Reactor = .shared) throws(NetError) -> UnixListener {
        try bind(.path(path), backlog: backlog, reactor: reactor)
    }

    /// The address the listener is bound to.
    public var localAddress: UnixSocketAddress {
        get throws(NetError) { try handle.unixName("getsockname") { getsockname($0, $1, $2) } }
    }

    /// Waits for and accepts the next connection.
    public func accept() async throws(NetError) -> (UnixStream, UnixSocketAddress) {
        while true {
            let attempt: (fd: Int32, errno: Int32, storage: sockaddr_storage, length: socklen_t) =
                try handle.withDescriptor { fd in
                    var storage = sockaddr_storage()
                    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
                    let accepted = withUnsafeMutablePointer(to: &storage) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glue.accept(fd, $0, &length) }
                    }
                    return (accepted, accepted < 0 ? errno : 0, storage, length)
                }
            if attempt.fd >= 0 {
                do {
                    try configureAccepted(attempt.fd)
                } catch {
                    _ = Glue.close(attempt.fd)
                    throw error
                }
                let stream = UnixStream(handle: try SocketHandle(fd: attempt.fd, reactor: handle.reactor))
                return (stream, UnixSocketAddress(storage: attempt.storage, length: attempt.length))
            }
            if wouldBlock(attempt.errno) {
                try await handle.ready(.read)
            } else if attempt.errno != EINTR && attempt.errno != ECONNABORTED {
                throw .system(errno: attempt.errno, operation: "accept")
            }
        }
    }

    /// Stops listening. Pending ``accept()`` calls throw ``NetError/closed``.
    public func close() {
        handle.close()
    }
}

/// A connected Unix domain stream socket.
///
/// It reads and writes like ``TCPStream``. One task may read while another writes.
public final class UnixStream: Sendable {
    let handle: SocketHandle

    init(handle: SocketHandle) {
        self.handle = handle
    }

    /// Takes ownership of `descriptor`, which must be a connected Unix stream socket.
    ///
    /// The descriptor is made non-blocking and close-on-exec and registered with `reactor`.
    /// From then on this value closes it. On failure, the descriptor is closed. This is the
    /// equivalent of async-io's `Async::new` for an existing socket.
    public convenience init(adopting descriptor: Int32, reactor: Reactor = .shared) throws(NetError) {
        self.init(handle: try SocketHandle.adopting(descriptor, reactor: reactor))
    }

    /// Connects to the socket at `address`.
    public static func connect(to address: UnixSocketAddress, reactor: Reactor = .shared) async throws(NetError) -> UnixStream {
        let fd = try makeSocket(family: AF_UNIX, type: streamSocketType)
        let stream = UnixStream(handle: try SocketHandle(fd: fd, reactor: reactor))
        do throws(NetError) {
            var addressError: NetError?
            try await stream.handle.connect { fd in
                do throws(NetError) {
                    return try address.withSockAddr { Glue.connect(fd, $0, $1) }
                } catch {
                    addressError = error
                    return 0
                }
            }
            if let addressError { throw addressError }
            return stream
        } catch {
            stream.close()
            throw error
        }
    }

    /// Connects to the socket file at `path`.
    public static func connect(path: String, reactor: Reactor = .shared) async throws(NetError) -> UnixStream {
        try await connect(to: .path(path), reactor: reactor)
    }

    /// Creates a pair of connected, unnamed streams.
    public static func pair(reactor: Reactor = .shared) throws(NetError) -> (UnixStream, UnixStream) {
        let (a, b) = try makeSocketPair(type: streamSocketType)
        let first: SocketHandle
        do {
            first = try SocketHandle(fd: a, reactor: reactor)
        } catch {
            _ = Glue.close(b)
            throw error
        }
        return (UnixStream(handle: first), UnixStream(handle: try SocketHandle(fd: b, reactor: reactor)))
    }

    /// The local address of the connection.
    public var localAddress: UnixSocketAddress {
        get throws(NetError) { try handle.unixName("getsockname") { getsockname($0, $1, $2) } }
    }

    /// The remote address of the connection.
    public var peerAddress: UnixSocketAddress {
        get throws(NetError) { try handle.unixName("getpeername") { getpeername($0, $1, $2) } }
    }

    /// Reads at most `maxLength` bytes, waiting until at least one is available. An empty
    /// result means the peer closed its side.
    public func read(maxLength: Int = 16_384) async throws(NetError) -> Bytes {
        Bytes(try await handle.receive(maxLength: maxLength, flags: 0))
    }

    /// Reads at most `maxLength` bytes and appends them to `buffer`.
    ///
    /// - Returns: The number of bytes appended; `0` means the peer closed its side.
    public func read(into buffer: inout Bytes, maxLength: Int = 16_384) async throws(NetError) -> Int {
        let bytes = try await handle.receive(maxLength: maxLength, flags: 0)
        buffer.append(contentsOf: bytes)
        return bytes.count
    }

    /// Reads at most `maxLength` bytes without removing them from the socket.
    public func peek(maxLength: Int = 16_384) async throws(NetError) -> Bytes {
        Bytes(try await handle.receive(maxLength: maxLength, flags: Int32(MSG_PEEK)))
    }

    /// Reads until the peer closes its side, and returns everything read.
    public func readToEnd() async throws(NetError) -> Bytes {
        var all = Bytes()
        while try await read(into: &all) > 0 {}
        return all
    }

    /// Writes all of `bytes`, waiting as often as the socket requires.
    public func write(_ bytes: [UInt8]) async throws(NetError) {
        try await handle.sendAll(bytes)
    }

    /// Writes all of `bytes`, waiting as often as the socket requires.
    public func write(_ bytes: Bytes) async throws(NetError) {
        try await handle.sendAll(bytes.array)
    }

    /// Shuts down one or both halves of the connection. The descriptor stays open.
    public func shutdown(_ how: TCPStream.Shutdown) throws(NetError) {
        try handle.shutdown(how)
    }

    /// Closes the stream. Pending reads and writes throw ``NetError/closed``. Safe to call
    /// more than once; the stream also closes when it is deinitialized.
    public func close() {
        handle.close()
    }
}

/// A Unix domain datagram socket.
public final class UnixDatagram: Sendable {
    let handle: SocketHandle

    init(handle: SocketHandle) {
        self.handle = handle
    }

    /// Takes ownership of `descriptor`, which must be a Unix datagram socket.
    ///
    /// The descriptor is made non-blocking and close-on-exec and registered with `reactor`.
    /// From then on this value closes it. On failure, the descriptor is closed. This is the
    /// equivalent of async-io's `Async::new` for an existing socket.
    public convenience init(adopting descriptor: Int32, reactor: Reactor = .shared) throws(NetError) {
        self.init(handle: try SocketHandle.adopting(descriptor, reactor: reactor))
    }

    /// Creates a socket bound to `address`.
    public static func bind(_ address: UnixSocketAddress, reactor: Reactor = .shared) throws(NetError) -> UnixDatagram {
        let fd = try makeSocket(family: AF_UNIX, type: datagramSocketType)
        let bound: Int32
        do {
            bound = try address.withSockAddr { Glue.bind(fd, $0, $1) == 0 ? 0 : errno }
        } catch {
            _ = Glue.close(fd)
            throw error
        }
        if bound != 0 {
            _ = Glue.close(fd)
            throw .system(errno: bound, operation: "bind")
        }
        return UnixDatagram(handle: try SocketHandle(fd: fd, reactor: reactor))
    }

    /// Creates a socket bound to the file at `path`.
    public static func bind(path: String, reactor: Reactor = .shared) throws(NetError) -> UnixDatagram {
        try bind(.path(path), reactor: reactor)
    }

    /// Creates a socket with no name. It can send, but nothing can send to it until it connects.
    public static func unbound(reactor: Reactor = .shared) throws(NetError) -> UnixDatagram {
        let fd = try makeSocket(family: AF_UNIX, type: datagramSocketType)
        return UnixDatagram(handle: try SocketHandle(fd: fd, reactor: reactor))
    }

    /// Creates a pair of connected, unnamed sockets.
    public static func pair(reactor: Reactor = .shared) throws(NetError) -> (UnixDatagram, UnixDatagram) {
        let (a, b) = try makeSocketPair(type: datagramSocketType)
        let first: SocketHandle
        do {
            first = try SocketHandle(fd: a, reactor: reactor)
        } catch {
            _ = Glue.close(b)
            throw error
        }
        return (UnixDatagram(handle: first), UnixDatagram(handle: try SocketHandle(fd: b, reactor: reactor)))
    }

    /// Sets the default peer: ``send(_:)`` sends to it, and only its datagrams are received.
    public func connect(to address: UnixSocketAddress) throws(NetError) {
        let result = try handle.withDescriptor { fd in
            Result { () throws(NetError) in
                try address.withSockAddr { Glue.connect(fd, $0, $1) } == 0 ? 0 : errno
            }
        }.get()
        if result != 0 { throw .system(errno: result, operation: "connect") }
    }

    /// The address the socket is bound to.
    public var localAddress: UnixSocketAddress {
        get throws(NetError) { try handle.unixName("getsockname") { getsockname($0, $1, $2) } }
    }

    /// The connected peer.
    public var peerAddress: UnixSocketAddress {
        get throws(NetError) { try handle.unixName("getpeername") { getpeername($0, $1, $2) } }
    }

    /// Sends one datagram to the connected peer. Returns the bytes sent.
    @discardableResult
    public func send(_ bytes: [UInt8]) async throws(NetError) -> Int {
        try await handle.sendDatagram(bytes) { send in send(nil, 0) }
    }

    /// Sends one datagram to `address`. Returns the bytes sent.
    @discardableResult
    public func send(_ bytes: [UInt8], to address: UnixSocketAddress) async throws(NetError) -> Int {
        var addressError: NetError?
        let sent = try await handle.sendDatagram(bytes) { send in
            do throws(NetError) {
                return try address.withSockAddr { send($0, $1) }
            } catch {
                addressError = error
                return 0
            }
        }
        if let addressError { throw addressError }
        return sent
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
    public func receiveFrom(maxLength: Int = 65_536) async throws(NetError) -> (Bytes, UnixSocketAddress) {
        let (bytes, storage, length) = try await handle.receiveFrom(maxLength: maxLength, flags: 0)
        return (Bytes(bytes), UnixSocketAddress(storage: storage, length: length))
    }

    /// Shuts down one or both directions of the socket.
    public func shutdown(_ how: TCPStream.Shutdown) throws(NetError) {
        try handle.shutdown(how)
    }

    /// Closes the socket. Pending sends and receives throw ``NetError/closed``.
    public func close() {
        handle.close()
    }
}
