// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The address of a Unix domain socket.
public enum UnixSocketAddress: Sendable, Hashable, CustomStringConvertible {
    /// A path in the file system.
    case path(String)
    /// A Linux abstract-namespace name: no file, and gone when the last socket closes.
    /// Binding to one fails with `EINVAL` or `ENOENT` on other systems.
    case abstract([UInt8])
    /// A socket with no name, such as either end of ``UnixStream/pair(reactor:)`` or the
    /// client end of a connection.
    case unnamed

    /// The path, if this is a ``path(_:)`` address.
    public var pathname: String? {
        if case let .path(path) = self { return path }
        return nil
    }

    public var description: String {
        switch self {
        case let .path(path): path
        case let .abstract(name): "@" + String(decoding: name, as: UTF8.self)
        case .unnamed: "(unnamed)"
        }
    }

    /// The most bytes a name may have: `sun_path` holds this many, less a terminator for paths.
    static var capacity: Int {
        MemoryLayout.size(ofValue: sockaddr_un().sun_path)
    }

    /// Calls `body` with this address as a `sockaddr` pointer and its length.
    func withSockAddr<R>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> R) throws(NetError) -> R {
        let name: [UInt8]
        switch self {
        case let .path(path):
            name = Array(path.utf8)
            guard !name.isEmpty, !name.contains(0), name.count < Self.capacity else {
                throw .invalidAddress(path)
            }
        case let .abstract(bytes):
            name = [0] + bytes
            guard name.count <= Self.capacity else { throw .invalidAddress(description) }
        case .unnamed:
            name = []
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, byte) in name.enumerated() { raw[i] = byte }
        }
        let pathOffset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)!
        // A path is passed with its terminator; an abstract name is passed by length only.
        let length = pathOffset + name.count + (self.pathname != nil ? 1 : 0)
        #if canImport(Darwin)
        address.sun_len = UInt8(length)
        #endif
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(length)) }
        }
    }

    /// Reads an address filled in by `getsockname`, `getpeername`, `accept` or `recvfrom`.
    init(storage: sockaddr_storage, length: socklen_t) {
        var storage = storage
        let pathOffset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)!
        let count = min(Int(length) - pathOffset, Self.capacity)
        guard Int32(storage.ss_family) == AF_UNIX, count > 0 else {
            self = .unnamed
            return
        }
        let bytes = withUnsafeBytes(of: &storage) { Array($0[pathOffset..<pathOffset + count]) }
        if bytes[0] == 0 {
            #if os(Linux)
            // A leading NUL marks an abstract name. A lone NUL is unnamed.
            self = bytes.count == 1 ? .unnamed : .abstract(Array(bytes.dropFirst()))
            #else
            // Darwin has no abstract names, and reports an unnamed socket as a zeroed path.
            self = .unnamed
            #endif
        } else {
            let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
            self = end == 0 ? .unnamed : .path(String(decoding: bytes[..<end], as: UTF8.self))
        }
    }
}

extension SocketHandle {
    /// `getsockname` or `getpeername` as a Unix socket address.
    func unixName(
        _ operation: String,
        _ call: (Int32, UnsafeMutablePointer<sockaddr>, UnsafeMutablePointer<socklen_t>) -> Int32
    ) throws(NetError) -> UnixSocketAddress {
        let (storage, length) = try rawName(operation, call)
        return UnixSocketAddress(storage: storage, length: length)
    }
}
