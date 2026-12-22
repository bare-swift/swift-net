// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Which address families a host-name lookup keeps, as ureq's `IpFamily`.
public enum IPFamily: Sendable, Hashable {
    /// IPv4 and IPv6, in the order the system resolver returns them.
    case any
    /// IPv4 only.
    case ipv4Only
    /// IPv6 only.
    case ipv6Only

    func keeps(_ address: SocketAddress) -> Bool {
        switch (self, address) {
        case (.any, _), (.ipv4Only, .v4), (.ipv6Only, .v6): true
        default: false
        }
    }
}

extension SocketAddress {
    /// The most addresses ``resolve(host:port:family:)`` returns, as ureq's `MAX_ADDRS`.
    public static let maxResolvedAddresses = 16

    /// Looks up `host` and returns its addresses with `port`, in the system resolver's order.
    ///
    /// An IP literal (`"127.0.0.1"`, `"::1"` or `"[::1]"`) is returned without a lookup.
    /// Anything else goes to `getaddrinfo`, so `/etc/hosts` and the system's resolver
    /// configuration apply. `getaddrinfo` blocks, so it runs on a thread of its own and the
    /// calling task suspends instead of holding a concurrency thread.
    ///
    /// ```swift
    /// let addresses = try await SocketAddress.resolve(host: "localhost", port: 8080)
    /// ```
    ///
    /// If the calling task is cancelled, this returns at once with
    /// ``NetError/cancelled(bytesWritten:)``. The lookup itself cannot be interrupted: its
    /// thread finishes on its own and the result is dropped.
    ///
    /// - Throws: ``NetError/hostNotFound(_:)`` if the name doesn't exist or has no address in
    ///   `family`, ``NetError/resolve(host:code:)`` for any other resolver failure, and
    ///   ``NetError/cancelled(bytesWritten:)`` if the task is cancelled.
    public static func resolve(
        host: String, port: UInt16, family: IPFamily = .any
    ) async throws(NetError) -> [SocketAddress] {
        var name = Substring(host)
        if name.hasPrefix("["), name.hasSuffix("]") { name = name.dropFirst().dropLast() }
        if let ip = IPAddress(name) {
            let address = SocketAddress(ip, port: port)
            guard family.keeps(address) else { throw .hostNotFound(host) }
            return [address]
        }
        let found = try await Lookup.run(String(name), family: family)
        var result: [SocketAddress] = []
        for address in found where family.keeps(address) {
            let withPort = address.withPort(port)
            if !result.contains(withPort) { result.append(withPort) }
            if result.count == maxResolvedAddresses { break }
        }
        guard !result.isEmpty else { throw .hostNotFound(host) }
        return result
    }

    func withPort(_ port: UInt16) -> SocketAddress {
        switch self {
        case let .v4(ip, _): .v4(ip, port: port)
        case let .v6(ip, _, scope): .v6(ip, port: port, scopeID: scope)
        }
    }
}

extension TCPStream {
    /// Resolves `host` and connects to the first of its addresses that accepts.
    ///
    /// Addresses are tried in the order ``SocketAddress/resolve(host:port:family:)`` returns
    /// them, one at a time. If none connects, this throws the last address's error.
    public static func connect(
        host: String, port: UInt16, family: IPFamily = .any, reactor: Reactor = .shared
    ) async throws(NetError) -> TCPStream {
        let addresses = try await SocketAddress.resolve(host: host, port: port, family: family)
        var lastError = NetError.hostNotFound(host)
        for address in addresses {
            if Task.isCancelled { throw .cancelled(bytesWritten: 0) }
            do {
                return try await connect(to: address, reactor: reactor)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}

/// One `getaddrinfo` call on a detached thread, resuming a continuation when it's done.
private final class Lookup: Sendable {
    typealias Waiter = CheckedContinuation<Result<[SocketAddress], NetError>, Never>

    private struct State: ~Copyable {
        var continuation: Waiter?
        var finished = false
    }

    let host: String
    let family: IPFamily
    private let state = Lock(State())

    private init(host: String, family: IPFamily) {
        self.host = host
        self.family = family
    }

    static func run(_ host: String, family: IPFamily) async throws(NetError) -> [SocketAddress] {
        let lookup = Lookup(host: host, family: family)
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: Waiter) in
                lookup.start(continuation)
            }
        } onCancel: {
            lookup.finish(.failure(.cancelled(bytesWritten: 0)))
        }
        return try result.get()
    }

    private func start(_ continuation: Waiter) {
        let alreadyFinished = state.withLock { state in
            if state.finished { return true }
            state.continuation = continuation
            return false
        }
        if alreadyFinished {
            // Cancelled before the continuation existed.
            continuation.resume(returning: .failure(.cancelled(bytesWritten: 0)))
            return
        }
        let context = Unmanaged.passRetained(self).toOpaque()
        #if canImport(Darwin)
        var thread: pthread_t?
        #else
        var thread = pthread_t()
        #endif
        let started = pthread_create(&thread, nil, { raw in
            #if canImport(Darwin)
            let lookup = Unmanaged<Lookup>.fromOpaque(raw).takeRetainedValue()
            #else
            let lookup = Unmanaged<Lookup>.fromOpaque(raw!).takeRetainedValue()
            #endif
            lookup.finish(getAddresses(lookup.host, lookup.family))
            return nil
        }, context)
        guard started == 0 else {
            Unmanaged<Lookup>.fromOpaque(context).release()
            finish(.failure(.system(errno: started, operation: "pthread_create")))
            return
        }
        #if canImport(Darwin)
        pthread_detach(thread!)
        #else
        pthread_detach(thread)
        #endif
    }

    /// Resumes the waiting task with the first result to arrive: the lookup's, or cancellation.
    func finish(_ result: Result<[SocketAddress], NetError>) {
        let waiting = state.withLock { state -> Waiter? in
            guard !state.finished else { return nil }
            state.finished = true
            defer { state.continuation = nil }
            return state.continuation
        }
        waiting?.resume(returning: result)
    }
}

/// Calls `getaddrinfo` for TCP addresses of `host`. Blocks.
private func getAddresses(_ host: String, _ family: IPFamily) -> Result<[SocketAddress], NetError> {
    var hints = addrinfo()
    switch family {
    case .any: hints.ai_family = AF_UNSPEC
    case .ipv4Only: hints.ai_family = AF_INET
    case .ipv6Only: hints.ai_family = AF_INET6
    }
    hints.ai_socktype = streamSocketType
    var list: UnsafeMutablePointer<addrinfo>?
    let code = getaddrinfo(host, nil, &hints, &list)
    defer { if let list { freeaddrinfo(list) } }
    guard code == 0 else {
        if isNotFound(code) { return .failure(.hostNotFound(host)) }
        if code == EAI_SYSTEM { return .failure(.system(errno: errno, operation: "getaddrinfo")) }
        return .failure(.resolve(host: host, code: code))
    }
    var addresses: [SocketAddress] = []
    var node = list
    while let entry = node {
        if let raw = entry.pointee.ai_addr {
            var storage = sockaddr_storage()
            let length = min(Int(entry.pointee.ai_addrlen), MemoryLayout<sockaddr_storage>.size)
            withUnsafeMutableBytes(of: &storage) { target in
                target.copyMemory(from: UnsafeRawBufferPointer(start: raw, count: length))
            }
            if let address = SocketAddress(storage: storage) { addresses.append(address) }
        }
        node = entry.pointee.ai_next
    }
    return .success(addresses)
}

private func isNotFound(_ code: Int32) -> Bool {
    #if canImport(Darwin)
    return code == EAI_NONAME || code == EAI_NODATA
    #else
    // glibc's EAI_NODATA (-5) is only declared under _GNU_SOURCE.
    return code == EAI_NONAME || code == -5
    #endif
}
