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
let streamSocketType = SOCK_STREAM
let noSignalFlag: Int32 = 0
#else
let streamSocketType = Int32(SOCK_STREAM.rawValue)
let noSignalFlag = Int32(MSG_NOSIGNAL)
#endif

@inline(__always)
func lastError(_ operation: String) -> NetError {
    .system(errno: errno, operation: operation)
}

@inline(__always)
func wouldBlock(_ code: Int32) -> Bool {
    code == EAGAIN || code == EWOULDBLOCK
}

/// Creates a non-blocking, close-on-exec TCP socket for the address family.
func makeStreamSocket(family: Int32) throws(NetError) -> Int32 {
    let fd = socket(family, streamSocketType, 0)
    guard fd >= 0 else { throw lastError("socket") }
    do {
        try configureAccepted(fd)
    } catch {
        _ = close(fd)
        throw error
    }
    return fd
}

/// Makes a descriptor non-blocking and close-on-exec, and stops `SIGPIPE` on Darwin.
func configureAccepted(_ fd: Int32) throws(NetError) {
    guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { throw lastError("fcntl") }
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw lastError("fcntl") }
    #if canImport(Darwin)
    var one: Int32 = 1
    guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
        throw lastError("setsockopt")
    }
    #endif
}

extension SocketAddress {
    var family: Int32 {
        switch self {
        case .v4: AF_INET
        case .v6: AF_INET6
        }
    }

    /// Calls `body` with this address as a `sockaddr` pointer and its length.
    func withSockAddr<R>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R {
        switch self {
        case let .v4(ip, port):
            var address = sockaddr_in()
            #if canImport(Darwin)
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            #endif
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = ip.bits.bigEndian
            return withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    body($0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        case let .v6(ip, port, scopeID):
            var address = sockaddr_in6()
            #if canImport(Darwin)
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            #endif
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            address.sin6_scope_id = scopeID
            withUnsafeMutableBytes(of: &address.sin6_addr) { raw in
                for (i, byte) in ip.octets.enumerated() { raw[i] = byte }
            }
            return withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    body($0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        }
    }

    /// Reads an address filled in by `getsockname`, `getpeername` or `accept`.
    init?(storage: sockaddr_storage) {
        var storage = storage
        switch Int32(storage.ss_family) {
        case AF_INET:
            let address = withUnsafeBytes(of: &storage) { $0.load(as: sockaddr_in.self) }
            self = .v4(IPv4Address(bits: UInt32(bigEndian: address.sin_addr.s_addr)),
                       port: UInt16(bigEndian: address.sin_port))
        case AF_INET6:
            let address = withUnsafeBytes(of: &storage) { $0.load(as: sockaddr_in6.self) }
            let bytes = withUnsafeBytes(of: address.sin6_addr) { Array($0) }
            var segments: [UInt16] = []
            for i in stride(from: 0, to: 16, by: 2) {
                segments.append(UInt16(bytes[i]) << 8 | UInt16(bytes[i + 1]))
            }
            self = .v6(IPv6Address(segments: segments),
                       port: UInt16(bigEndian: address.sin6_port),
                       scopeID: address.sin6_scope_id)
        default:
            return nil
        }
    }
}

/// Calls `getsockname` or `getpeername`.
func socketName(
    _ fd: Int32, _ operation: String,
    _ call: (Int32, UnsafeMutablePointer<sockaddr>, UnsafeMutablePointer<socklen_t>) -> Int32
) throws(NetError) -> SocketAddress {
    var storage = sockaddr_storage()
    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let result = withUnsafeMutablePointer(to: &storage) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call(fd, $0, &length) }
    }
    guard result == 0 else { throw lastError(operation) }
    guard let address = SocketAddress(storage: storage) else {
        throw .system(errno: EAFNOSUPPORT, operation: operation)
    }
    return address
}

/// A registered socket descriptor that may be closed while other tasks use it.
///
/// Every system call goes through ``withDescriptor(_:)``, which counts calls in flight. Closing
/// deregisters from the reactor at once, so waiters wake with `.closed`, but the descriptor
/// itself is closed only when no call is using it. This keeps a racing `read` from touching a
/// descriptor number that the kernel has already handed to someone else.
final class SocketHandle: Sendable {
    let reactor: Reactor
    let key: Int

    private struct State {
        var fd: Int32
        var users = 0
        var closing = false
        /// Set once the reactor no longer watches `fd`; only then may it be closed.
        var deregistered = false
    }

    private let state: Lock<State>

    init(fd: Int32, reactor: Reactor) throws(NetError) {
        self.reactor = reactor
        do {
            key = try reactor.register(fd)
        } catch {
            _ = Self.closeDescriptor(fd)
            throw error
        }
        state = Lock(State(fd: fd))
    }

    deinit {
        close()
    }

    /// Runs `body` with the descriptor, or throws `.closed`.
    func withDescriptor<R>(_ body: (Int32) -> R) throws(NetError) -> R {
        let fd: Int32? = state.withLock { s in
            guard !s.closing else { return nil }
            s.users += 1
            return s.fd
        }
        guard let fd else { throw .closed }
        defer { release() }
        return body(fd)
    }

    private func release() {
        let closeNow: Int32? = state.withLock { s in
            s.users -= 1
            guard s.deregistered, s.users == 0, s.fd >= 0 else { return nil }
            defer { s.fd = -1 }
            return s.fd
        }
        if let closeNow { _ = Self.closeDescriptor(closeNow) }
    }

    var isClosed: Bool {
        state.withLock { $0.closing }
    }

    /// Wakes waiters with `.closed` and closes the descriptor once no call is using it.
    /// Safe to call more than once.
    func close() {
        let first = state.withLock { s in
            defer { s.closing = true }
            return !s.closing
        }
        guard first else { return }
        reactor.deregister(key)
        let closeNow: Int32? = state.withLock { s in
            s.deregistered = true
            guard s.users == 0, s.fd >= 0 else { return nil }
            defer { s.fd = -1 }
            return s.fd
        }
        if let closeNow { _ = Self.closeDescriptor(closeNow) }
    }

    private static func closeDescriptor(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        Darwin.close(fd)
        #elseif canImport(Glibc)
        Glibc.close(fd)
        #else
        Musl.close(fd)
        #endif
    }

    /// Waits for readiness, mapping the outcome to an error where it isn't `.ready`.
    func ready(_ direction: Reactor.Direction, bytesWritten: Int = 0) async throws(NetError) {
        switch await reactor.wait(key, direction) {
        case .ready: return
        case .cancelled: throw .cancelled(bytesWritten: bytesWritten)
        case .closed: throw .closed
        case .busy: throw .concurrentAccess
        case let .failed(error): throw error
        }
    }
}
