// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

private struct TimeoutExpired: Error {}

/// Runs `operation`, cancelling it if it hasn't finished after `timeout`.
///
/// The reactor has no timers of its own (RFC-0047 D4.6). This helper races the operation
/// against `Task.sleep` in a task group, so a timed-out socket operation is cancelled the same
/// way as any other, and the socket stays open.
///
/// ```swift
/// let bytes = try await withTimeout(.seconds(5)) { () throws(NetError) in
///     try await stream.read()
/// }
/// ```
///
/// Swift does not yet infer a typed `throws` for a closure, so spell out
/// `() throws(NetError) in` as above.
///
/// - Throws: ``NetError/timedOut`` if the time runs out first, or whatever `operation` throws.
public func withTimeout<T: Sendable>(
    _ timeout: Duration,
    operation: @escaping @Sendable () async throws(NetError) -> T
) async throws(NetError) -> T {
    do {
        return try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else {
                throw TimeoutExpired()
            }
            return value
        }
    } catch let error as NetError {
        throw error
    } catch {
        if Task.isCancelled { throw .cancelled(bytesWritten: 0) }
        throw .timedOut
    }
}
