// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import Poll
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The thread that turns readiness events into resumed tasks.
///
/// A `Reactor` owns a `Poller` from swift-poll and one OS thread that waits on it. When a socket
/// operation would block, the task registers interest and suspends; when the poller reports
/// the socket ready, the reactor thread resumes the task, which then runs on its own executor
/// and retries the operation. The reactor thread never runs your code. This is the design of
/// `async-io`'s reactor, chosen in RFC-0047.
///
/// Most programs use ``shared``. A reactor, once created, lives until the process exits.
public final class Reactor: Sendable {
    /// The reactor used when you don't pass one. It starts on first use.
    public static let shared: Reactor = {
        do {
            return try Reactor()
        } catch {
            fatalError("swift-net: cannot start the shared reactor: \(error)")
        }
    }()

    let poller: Poller
    let state = Lock(State())

    /// Creates a reactor and starts its thread.
    public init() throws(NetError) {
        do {
            poller = try Poller()
        } catch {
            throw .poll(error)
        }
        try startThread()
    }

    // MARK: - State

    enum Direction: Sendable { case read, write }

    enum Outcome: Sendable {
        case ready
        case cancelled
        case closed
        case busy
        case failed(NetError)
    }

    struct Source {
        let fd: Int32
        var reader: UInt64?
        var writer: UInt64?
    }

    enum Wait {
        /// Created, but the continuation is not installed yet.
        case pending
        /// Cancelled before the continuation was installed.
        case cancelled
        /// Suspended, waiting for readiness.
        case waiting(key: Int, direction: Direction, continuation: CheckedContinuation<Outcome, Never>)
    }

    struct State: ~Copyable {
        var nextKey = 0
        var nextWait: UInt64 = 0
        var sources: [Int: Source] = [:]
        var waits: [UInt64: Wait] = [:]
    }

    private func interest(_ key: Int, _ source: Source) -> Event {
        Event(key: key, readable: source.reader != nil, writable: source.writer != nil)
    }

    // MARK: - Registration

    /// Registers a non-blocking descriptor with no interest, and returns its key.
    func register(_ fd: Int32) throws(NetError) -> Int {
        let result: Result<Int, NetError> = state.withLock { s in
            let key = s.nextKey
            do throws(PollError) {
                try poller.add(fd, .none(key))
            } catch {
                return .failure(.poll(error))
            }
            s.nextKey += 1
            s.sources[key] = Source(fd: fd)
            return .success(key)
        }
        return try result.get()
    }

    /// Removes a descriptor and resumes its waiters with `.closed`. Call it before closing
    /// the descriptor.
    func deregister(_ key: Int) {
        let waiters: [CheckedContinuation<Outcome, Never>] = state.withLock { s in
            guard let source = s.sources.removeValue(forKey: key) else { return [] }
            _ = try? poller.delete(source.fd)
            var found: [CheckedContinuation<Outcome, Never>] = []
            for id in [source.reader, source.writer].compactMap({ $0 }) {
                if case let .waiting(_, _, continuation) = s.waits.removeValue(forKey: id) {
                    found.append(continuation)
                }
            }
            return found
        }
        for continuation in waiters { continuation.resume(returning: .closed) }
    }

    // MARK: - Waiting

    /// Suspends until the source is ready in `direction`, or the task is cancelled, or the
    /// source is closed. Resumes exactly once.
    func wait(_ key: Int, _ direction: Direction) async -> Outcome {
        let id = state.withLock { s in
            let id = s.nextWait
            s.nextWait &+= 1
            s.waits[id] = .pending
            return id
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                let immediate = install(id, key, direction, continuation)
                if let immediate { continuation.resume(returning: immediate) }
            }
        } onCancel: {
            let continuation: CheckedContinuation<Outcome, Never>? = state.withLock { s in
                switch s.waits[id] {
                case .pending:
                    s.waits[id] = .cancelled
                    return nil
                case let .waiting(key, direction, continuation):
                    s.waits[id] = nil
                    if var source = s.sources[key] {
                        switch direction {
                        case .read where source.reader == id: source.reader = nil
                        case .write where source.writer == id: source.writer = nil
                        default: break
                        }
                        s.sources[key] = source
                    }
                    return continuation
                case .cancelled, nil:
                    return nil
                }
            }
            continuation?.resume(returning: .cancelled)
        }
    }

    /// Installs a waiter, or returns the outcome to resume with at once.
    private func install(
        _ id: UInt64, _ key: Int, _ direction: Direction,
        _ continuation: CheckedContinuation<Outcome, Never>
    ) -> Outcome? {
        state.withLock { s in
            guard case .pending = s.waits[id] else {
                s.waits[id] = nil
                return .cancelled
            }
            guard var source = s.sources[key] else {
                s.waits[id] = nil
                return .closed
            }
            switch direction {
            case .read:
                if source.reader != nil { s.waits[id] = nil; return .busy }
                source.reader = id
            case .write:
                if source.writer != nil { s.waits[id] = nil; return .busy }
                source.writer = id
            }
            do throws(PollError) {
                try poller.modify(source.fd, interest(key, source))
            } catch {
                s.waits[id] = nil
                return .failed(.poll(error))
            }
            s.sources[key] = source
            s.waits[id] = .waiting(key: key, direction: direction, continuation: continuation)
            return nil
        }
    }

    // MARK: - The reactor thread

    private func run() {
        var events = Events()
        while true {
            events.clear()
            do {
                try poller.wait(&events, timeout: nil)
            } catch {
                fatalError("swift-net: the reactor's poller failed: \(error)")
            }
            let ready: [CheckedContinuation<Outcome, Never>] = state.withLock { s in
                var ready: [CheckedContinuation<Outcome, Never>] = []
                for event in events {
                    guard var source = s.sources[event.key] else { continue }
                    if event.readable, let id = source.reader {
                        source.reader = nil
                        if case let .waiting(_, _, continuation) = s.waits.removeValue(forKey: id) {
                            ready.append(continuation)
                        }
                    }
                    if event.writable, let id = source.writer {
                        source.writer = nil
                        if case let .waiting(_, _, continuation) = s.waits.removeValue(forKey: id) {
                            ready.append(continuation)
                        }
                    }
                    // Oneshot disarmed the descriptor. Re-arm whatever is still waited on,
                    // as async-io's `react` does.
                    if source.reader != nil || source.writer != nil {
                        _ = try? poller.modify(source.fd, interest(event.key, source))
                    }
                    s.sources[event.key] = source
                }
                return ready
            }
            for continuation in ready { continuation.resume(returning: .ready) }
        }
    }

    private final class ThreadContext {
        let reactor: Reactor
        init(_ reactor: Reactor) { self.reactor = reactor }
    }

    private func startThread() throws(NetError) {
        let context = Unmanaged.passRetained(ThreadContext(self)).toOpaque()
        #if canImport(Darwin)
        var thread: pthread_t?
        #else
        var thread = pthread_t()
        #endif
        let result = pthread_create(&thread, nil, { raw in
            #if canImport(Darwin)
            let context = Unmanaged<ThreadContext>.fromOpaque(raw).takeRetainedValue()
            #else
            let context = Unmanaged<ThreadContext>.fromOpaque(raw!).takeRetainedValue()
            #endif
            context.reactor.run()
            return nil
        }, context)
        guard result == 0 else {
            Unmanaged<ThreadContext>.fromOpaque(context).release()
            throw .system(errno: result, operation: "pthread_create")
        }
        #if canImport(Darwin)
        pthread_detach(thread!)
        #else
        pthread_detach(thread)
        #endif
    }
}
