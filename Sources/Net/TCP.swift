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

/// A TCP socket listening for connections.
///
/// ```swift
/// let listener = try TCPListener.bind(SocketAddress.v4(.loopback, port: 8080))
/// while true {
///     let (stream, peer) = try await listener.accept()
///     Task { try await handle(stream, from: peer) }
/// }
/// ```
public final class TCPListener: Sendable {
    let handle: SocketHandle

    init(handle: SocketHandle) {
        self.handle = handle
    }

    /// Creates a socket bound to `address` and starts listening. `SO_REUSEADDR` is set.
    /// Bind to port 0 to get any free port, then read ``localAddress``.
    public static func bind(
        _ address: SocketAddress, backlog: Int32 = 128, reactor: Reactor = .shared
    ) throws(NetError) -> TCPListener {
        let fd = try makeStreamSocket(family: address.family)
        var one: Int32 = 1
        if setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size)) != 0 {
            let error = lastError("setsockopt")
            _ = Glue.close(fd)
            throw error
        }
        let bound = address.withSockAddr { Glue.bind(fd, $0, $1) }
        if bound != 0 {
            let error = lastError("bind")
            _ = Glue.close(fd)
            throw error
        }
        if listen(fd, backlog) != 0 {
            let error = lastError("listen")
            _ = Glue.close(fd)
            throw error
        }
        return TCPListener(handle: try SocketHandle(fd: fd, reactor: reactor))
    }

    /// The address the listener is bound to.
    public var localAddress: SocketAddress {
        get throws(NetError) {
            let result = try handle.withDescriptor { fd in
                Result { () throws(NetError) in try socketName(fd, "getsockname") { getsockname($0, $1, $2) } }
            }
            return try result.get()
        }
    }

    /// Waits for and accepts the next connection.
    public func accept() async throws(NetError) -> (TCPStream, SocketAddress) {
        while true {
            let attempt: (fd: Int32, errno: Int32, storage: sockaddr_storage) = try handle.withDescriptor { fd in
                var storage = sockaddr_storage()
                var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let accepted = withUnsafeMutablePointer(to: &storage) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glue.accept(fd, $0, &length) }
                }
                return (accepted, accepted < 0 ? errno : 0, storage)
            }
            if attempt.fd >= 0 {
                do {
                    try configureAccepted(attempt.fd)
                } catch {
                    _ = Glue.close(attempt.fd)
                    throw error
                }
                let stream = TCPStream(handle: try SocketHandle(fd: attempt.fd, reactor: handle.reactor))
                guard let peer = SocketAddress(storage: attempt.storage) else {
                    stream.close()
                    throw .system(errno: EAFNOSUPPORT, operation: "accept")
                }
                return (stream, peer)
            }
            if wouldBlock(attempt.errno) || attempt.errno == EINTR || attempt.errno == ECONNABORTED {
                if attempt.errno != EINTR && attempt.errno != ECONNABORTED { try await handle.ready(.read) }
                continue
            }
            throw .system(errno: attempt.errno, operation: "accept")
        }
    }

    /// Stops listening. Pending ``accept()`` calls throw ``NetError/closed``.
    public func close() {
        handle.close()
    }
}

/// A connected TCP stream.
///
/// One task may read while another writes. A second task that tries to wait in the same
/// direction at the same time gets ``NetError/concurrentAccess``.
public final class TCPStream: Sendable {
    let handle: SocketHandle

    init(handle: SocketHandle) {
        self.handle = handle
    }

    /// Connects to `address`.
    public static func connect(to address: SocketAddress, reactor: Reactor = .shared) async throws(NetError) -> TCPStream {
        let fd = try makeStreamSocket(family: address.family)
        let stream: TCPStream
        do {
            stream = TCPStream(handle: try SocketHandle(fd: fd, reactor: reactor))
        }
        let started = address.withSockAddr { Glue.connect(fd, $0, $1) }
        if started == 0 { return stream }
        let code = errno
        guard code == EINPROGRESS || code == EINTR else {
            stream.close()
            throw .system(errno: code, operation: "connect")
        }
        do throws(NetError) {
            try await stream.handle.ready(.write)
            let failure: Int32 = try stream.handle.withDescriptor { fd in
                var value: Int32 = 0
                var length = socklen_t(MemoryLayout<Int32>.size)
                return getsockopt(fd, SOL_SOCKET, SO_ERROR, &value, &length) == 0 ? value : errno
            }
            if failure != 0 { throw NetError.system(errno: failure, operation: "connect") }
            return stream
        } catch {
            stream.close()
            throw error
        }
    }

    /// The local address of the connection.
    public var localAddress: SocketAddress {
        get throws(NetError) {
            try handle.withDescriptor { fd in
                Result { () throws(NetError) in try socketName(fd, "getsockname") { getsockname($0, $1, $2) } }
            }.get()
        }
    }

    /// The remote address of the connection.
    public var peerAddress: SocketAddress {
        get throws(NetError) {
            try handle.withDescriptor { fd in
                Result { () throws(NetError) in try socketName(fd, "getpeername") { getpeername($0, $1, $2) } }
            }.get()
        }
    }

    /// Receives into fresh storage, waiting for data as needed.
    private func receive(maxLength: Int, flags: Int32) async throws(NetError) -> [UInt8] {
        precondition(maxLength > 0, "maxLength must be positive")
        while true {
            var code: Int32 = 0
            let bytes: [UInt8]? = try handle.withDescriptor { fd in
                var received = -1
                let buffer = [UInt8](unsafeUninitializedCapacity: maxLength) { buffer, count in
                    received = recv(fd, buffer.baseAddress, maxLength, flags)
                    count = max(received, 0)
                }
                if received < 0 { code = errno; return nil }
                return buffer
            }
            if let bytes { return bytes }
            if wouldBlock(code) {
                try await handle.ready(.read)
            } else if code != EINTR {
                throw .system(errno: code, operation: "recv")
            }
        }
    }

    /// Reads at most `maxLength` bytes, waiting until at least one is available. An empty
    /// result means the peer closed its side.
    public func read(maxLength: Int = 16_384) async throws(NetError) -> Bytes {
        Bytes(try await receive(maxLength: maxLength, flags: 0))
    }

    /// Reads at most `maxLength` bytes and appends them to `buffer`.
    ///
    /// - Returns: The number of bytes appended; `0` means the peer closed its side.
    public func read(into buffer: inout Bytes, maxLength: Int = 16_384) async throws(NetError) -> Int {
        let bytes = try await receive(maxLength: maxLength, flags: 0)
        buffer.append(contentsOf: bytes)
        return bytes.count
    }

    /// Reads at most `maxLength` bytes without removing them from the socket.
    public func peek(maxLength: Int = 16_384) async throws(NetError) -> Bytes {
        Bytes(try await receive(maxLength: maxLength, flags: Int32(MSG_PEEK)))
    }

    /// Reads until the peer closes its side, and returns everything read.
    public func readToEnd() async throws(NetError) -> Bytes {
        var all = Bytes()
        while try await read(into: &all) > 0 {}
        return all
    }

    /// Writes all of `bytes`, waiting as often as the socket requires.
    ///
    /// If the task is cancelled part-way, this throws ``NetError/cancelled(bytesWritten:)``
    /// with the count already sent.
    public func write(_ bytes: Bytes) async throws(NetError) {
        try await write(bytes.array)
    }

    /// Writes all of `bytes`, waiting as often as the socket requires.
    public func write(_ bytes: [UInt8]) async throws(NetError) {
        var offset = 0
        while offset < bytes.count {
            var code: Int32 = 0
            let sent: Int = try handle.withDescriptor { fd in
                let n = bytes.withUnsafeBufferPointer { buffer in
                    send(fd, buffer.baseAddress! + offset, buffer.count - offset, noSignalFlag)
                }
                if n < 0 { code = errno }
                return n
            }
            if sent >= 0 {
                offset += sent
            } else if wouldBlock(code) {
                try await handle.ready(.write, bytesWritten: offset)
            } else if code != EINTR {
                throw .system(errno: code, operation: "send")
            }
        }
    }

    /// Which halves of the connection ``shutdown(_:)`` closes.
    public enum Shutdown: Sendable {
        case read, write, both
    }

    /// Shuts down one or both halves of the connection. The descriptor stays open.
    public func shutdown(_ how: Shutdown) throws(NetError) {
        #if canImport(Darwin)
        let value = switch how { case .read: SHUT_RD; case .write: SHUT_WR; case .both: SHUT_RDWR }
        #else
        let value = switch how {
        case .read: Int32(SHUT_RD)
        case .write: Int32(SHUT_WR)
        case .both: Int32(SHUT_RDWR)
        }
        #endif
        let result = try handle.withDescriptor { fd in Glue.shutdown(fd, value) == 0 ? 0 : errno }
        if result != 0 { throw .system(errno: result, operation: "shutdown") }
    }

    /// Sets `TCP_NODELAY`, which turns off Nagle's algorithm when `true`.
    public func setNoDelay(_ enabled: Bool) throws(NetError) {
        var value: Int32 = enabled ? 1 : 0
        let result = try handle.withDescriptor { fd in
            setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &value, socklen_t(MemoryLayout<Int32>.size)) == 0 ? 0 : errno
        }
        if result != 0 { throw .system(errno: result, operation: "setsockopt") }
    }

    /// Whether `TCP_NODELAY` is set.
    public var noDelay: Bool {
        get throws(NetError) {
            var value: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            let result = try handle.withDescriptor { fd in
                getsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &value, &length) == 0 ? 0 : errno
            }
            if result != 0 { throw .system(errno: result, operation: "getsockopt") }
            return value != 0
        }
    }

    /// Closes the stream. Pending reads and writes throw ``NetError/closed``. Safe to call
    /// more than once; the stream also closes when it is deinitialized.
    public func close() {
        handle.close()
    }
}

/// System calls whose names clash with methods on the types above.
enum Glue {
    static func close(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        Darwin.close(fd)
        #elseif canImport(Glibc)
        Glibc.close(fd)
        #else
        Musl.close(fd)
        #endif
    }

    static func bind(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
        #if canImport(Darwin)
        Darwin.bind(fd, address, length)
        #elseif canImport(Glibc)
        Glibc.bind(fd, address, length)
        #else
        Musl.bind(fd, address, length)
        #endif
    }

    static func connect(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
        #if canImport(Darwin)
        Darwin.connect(fd, address, length)
        #elseif canImport(Glibc)
        Glibc.connect(fd, address, length)
        #else
        Musl.connect(fd, address, length)
        #endif
    }

    static func accept(_ fd: Int32, _ address: UnsafeMutablePointer<sockaddr>, _ length: UnsafeMutablePointer<socklen_t>) -> Int32 {
        #if canImport(Darwin)
        Darwin.accept(fd, address, length)
        #elseif canImport(Glibc)
        Glibc.accept(fd, address, length)
        #else
        Musl.accept(fd, address, length)
        #endif
    }

    static func shutdown(_ fd: Int32, _ how: Int32) -> Int32 {
        #if canImport(Darwin)
        Darwin.shutdown(fd, how)
        #elseif canImport(Glibc)
        Glibc.shutdown(fd, how)
        #else
        Musl.shutdown(fd, how)
        #endif
    }
}
