// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

#if canImport(Darwin)
let datagramSocketType = SOCK_DGRAM
#else
let datagramSocketType = Int32(SOCK_DGRAM.rawValue)
#endif

/// Creates a non-blocking, close-on-exec socket.
func makeSocket(family: Int32, type: Int32) throws(NetError) -> Int32 {
    let fd = socket(family, type, 0)
    guard fd >= 0 else { throw lastError("socket") }
    do {
        try configureAccepted(fd)
    } catch {
        _ = Glue.close(fd)
        throw error
    }
    return fd
}

/// Creates a connected pair of non-blocking, close-on-exec Unix sockets.
func makeSocketPair(type: Int32) throws(NetError) -> (Int32, Int32) {
    var fds: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, type, 0, &fds) == 0 else { throw lastError("socketpair") }
    do {
        try configureAccepted(fds[0])
        try configureAccepted(fds[1])
    } catch {
        _ = Glue.close(fds[0])
        _ = Glue.close(fds[1])
        throw error
    }
    return (fds[0], fds[1])
}

/// Binds `fd` to an address given as a `sockaddr` callback, closing `fd` on failure.
func bindOrClose(_ fd: Int32, _ bind: (Int32) -> Int32) throws(NetError) {
    if bind(fd) != 0 {
        let error = lastError("bind")
        _ = Glue.close(fd)
        throw error
    }
}

extension SocketHandle {
    /// Receives into fresh storage, waiting for data as needed.
    func receive(maxLength: Int, flags: Int32) async throws(NetError) -> [UInt8] {
        precondition(maxLength > 0, "maxLength must be positive")
        while true {
            var code: Int32 = 0
            let bytes: [UInt8]? = try withDescriptor { fd in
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
                try await ready(.read)
            } else if code != EINTR {
                throw .system(errno: code, operation: "recv")
            }
        }
    }

    /// Receives one datagram and the raw address it came from.
    func receiveFrom(maxLength: Int, flags: Int32) async throws(NetError) -> ([UInt8], sockaddr_storage, socklen_t) {
        precondition(maxLength > 0, "maxLength must be positive")
        while true {
            var code: Int32 = 0
            var storage = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let bytes: [UInt8]? = try withDescriptor { fd in
                var received = -1
                let buffer = [UInt8](unsafeUninitializedCapacity: maxLength) { buffer, count in
                    received = withUnsafeMutablePointer(to: &storage) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            recvfrom(fd, buffer.baseAddress, maxLength, flags, $0, &length)
                        }
                    }
                    count = max(received, 0)
                }
                if received < 0 { code = errno; return nil }
                return buffer
            }
            if let bytes { return (bytes, storage, length) }
            if wouldBlock(code) {
                try await ready(.read)
            } else if code != EINTR {
                throw .system(errno: code, operation: "recvfrom")
            }
        }
    }

    /// Writes all of `bytes` to a connected stream.
    func sendAll(_ bytes: [UInt8]) async throws(NetError) {
        var offset = 0
        while offset < bytes.count {
            var code: Int32 = 0
            let sent: Int = try withDescriptor { fd in
                let n = bytes.withUnsafeBufferPointer { buffer in
                    send(fd, buffer.baseAddress! + offset, buffer.count - offset, noSignalFlag)
                }
                if n < 0 { code = errno }
                return n
            }
            if sent >= 0 {
                offset += sent
            } else if wouldBlock(code) {
                try await ready(.write, bytesWritten: offset)
            } else if code != EINTR {
                throw .system(errno: code, operation: "send")
            }
        }
    }

    /// Sends one datagram, to `address` if given, else to the connected peer.
    /// Returns the bytes sent.
    func sendDatagram(
        _ bytes: [UInt8],
        to address: ((UnsafePointer<sockaddr>?, socklen_t) -> Int) -> Int
    ) async throws(NetError) -> Int {
        while true {
            var code: Int32 = 0
            let sent: Int = try withDescriptor { fd in
                let n = bytes.withUnsafeBufferPointer { buffer in
                    address { sockaddr, length in
                        sendto(fd, buffer.baseAddress, buffer.count, noSignalFlag, sockaddr, length)
                    }
                }
                if n < 0 { code = errno }
                return n
            }
            if sent >= 0 { return sent }
            if wouldBlock(code) {
                try await ready(.write)
            } else if code != EINTR {
                throw .system(errno: code, operation: "sendto")
            }
        }
    }

    /// Shuts down one or both halves of a connection.
    func shutdown(_ how: TCPStream.Shutdown) throws(NetError) {
        #if canImport(Darwin)
        let value = switch how { case .read: SHUT_RD; case .write: SHUT_WR; case .both: SHUT_RDWR }
        #else
        let value = switch how {
        case .read: Int32(SHUT_RD)
        case .write: Int32(SHUT_WR)
        case .both: Int32(SHUT_RDWR)
        }
        #endif
        let result = try withDescriptor { fd in Glue.shutdown(fd, value) == 0 ? 0 : errno }
        if result != 0 { throw .system(errno: result, operation: "shutdown") }
    }

    /// Connects a non-blocking socket, waiting for a stream connection to finish.
    func connect(_ connect: (Int32) -> Int32) async throws(NetError) {
        let (started, code): (Int32, Int32) = try withDescriptor { fd in
            let r = connect(fd)
            return (r, r == 0 ? 0 : errno)
        }
        if started == 0 { return }
        guard code == EINPROGRESS || code == EINTR || code == EAGAIN else {
            throw .system(errno: code, operation: "connect")
        }
        try await ready(.write)
        let failure: Int32 = try withDescriptor { fd in
            var value: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            return getsockopt(fd, SOL_SOCKET, SO_ERROR, &value, &length) == 0 ? value : errno
        }
        if failure != 0 { throw .system(errno: failure, operation: "connect") }
    }

    /// `getsockname` or `getpeername` into raw storage.
    func rawName(
        _ operation: String,
        _ call: (Int32, UnsafeMutablePointer<sockaddr>, UnsafeMutablePointer<socklen_t>) -> Int32
    ) throws(NetError) -> (sockaddr_storage, socklen_t) {
        let (result, storage, length, code): (Int32, sockaddr_storage, socklen_t, Int32) = try withDescriptor { fd in
            var storage = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let r = withUnsafeMutablePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call(fd, $0, &length) }
            }
            return (r, storage, length, r == 0 ? 0 : errno)
        }
        guard result == 0 else { throw .system(errno: code, operation: operation) }
        return (storage, length)
    }

    /// `getsockname` or `getpeername` as an IP socket address.
    func inetName(
        _ operation: String,
        _ call: (Int32, UnsafeMutablePointer<sockaddr>, UnsafeMutablePointer<socklen_t>) -> Int32
    ) throws(NetError) -> SocketAddress {
        let (storage, _) = try rawName(operation, call)
        guard let address = SocketAddress(storage: storage) else {
            throw .system(errno: EAFNOSUPPORT, operation: operation)
        }
        return address
    }
}

extension SocketHandle {
    /// Takes ownership of an open socket: makes it non-blocking and close-on-exec, and
    /// registers it with `reactor`. Closes `fd` on failure.
    static func adopting(_ fd: Int32, reactor: Reactor) throws(NetError) -> SocketHandle {
        guard fd >= 0 else { throw NetError.system(errno: EBADF, operation: "adopt") }
        do {
            try configureAccepted(fd)
        } catch {
            _ = Glue.close(fd)
            throw error
        }
        return try SocketHandle(fd: fd, reactor: reactor)
    }
}
