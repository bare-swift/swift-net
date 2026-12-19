// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import Poll

/// Errors thrown by swift-net.
///
/// This enum is not frozen: a later minor release may add cases. Include a `default:` case
/// when you `switch` over it.
public enum NetError: Error, Sendable, Hashable, CustomStringConvertible {
    /// A system call failed. `operation` names the call, such as `"connect"`.
    case system(errno: Int32, operation: String)
    /// A string is not a numeric socket address.
    case invalidAddress(String)
    /// The task was cancelled while it waited. A cancelled write reports how many bytes
    /// were written before it stopped; a cancelled read consumed nothing.
    case cancelled(bytesWritten: Int)
    /// The socket was closed, by ``TCPStream/close()`` or ``TCPListener/close()``, before or
    /// while the operation waited.
    case closed
    /// ``withTimeout(_:operation:)`` ran out of time.
    case timedOut
    /// Another task is already waiting to read (or to write) on this socket.
    case concurrentAccess
    /// The reactor's poller failed.
    case poll(PollError)

    /// The system error number, if this is a ``system(errno:operation:)`` error.
    public var errno: Int32? {
        if case let .system(code, _) = self { return code }
        return nil
    }

    public var description: String {
        switch self {
        case let .system(code, operation): "\(operation) failed with errno \(code)"
        case let .invalidAddress(text): "invalid socket address: \(text)"
        case let .cancelled(written): "cancelled after writing \(written) bytes"
        case .closed: "the socket is closed"
        case .timedOut: "the operation timed out"
        case .concurrentAccess: "another task is already waiting on this socket in the same direction"
        case let .poll(error): "poller error: \(error)"
        }
    }
}
