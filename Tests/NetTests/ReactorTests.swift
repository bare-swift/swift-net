// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.
//
// Added tests for RFC-0047 D4 (cancellation and concurrency rules) and the acceptance
// criteria N2 (cancel storm) and N3 (1,000-connection echo). See Tests/Vectors/EXCEPTIONS.md.

import Bytes
import Synchronization
import Testing
@testable import Net

private func pendingWaits(_ reactor: Reactor) -> Int {
    reactor.state.withLock { $0.waits.count }
}

@Suite struct ReactorRules {
    /// D4.1: a cancelled read resumes once with `.cancelled`, and the stream still works.
    @Test func cancelledReadLeavesStreamOpen() async throws {
        let reactor = try Reactor()
        let (client, server) = try await tcpPair(reactor: reactor)
        let reader = Task { try await server.read() }
        try await Task.sleep(for: .milliseconds(20))
        reader.cancel()
        await #expect(throws: NetError.cancelled(bytesWritten: 0)) { try await reader.value }
        #expect(pendingWaits(reactor) == 0)

        try await client.write(loremIpsum)
        var received = Bytes()
        while received.count < loremIpsum.count {
            _ = try await server.read(into: &received)
        }
        #expect(received.array == loremIpsum)
    }

    /// D4.3: an already-cancelled task throws without waiting.
    @Test func alreadyCancelled() async throws {
        let reactor = try Reactor()
        let (client, server) = try await tcpPair(reactor: reactor)
        defer { withExtendedLifetime(client) {} }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await server.read()
        }
        await #expect(throws: NetError.cancelled(bytesWritten: 0)) { try await task.value }
        #expect(pendingWaits(reactor) == 0)
    }

    /// D4.2: a cancelled write reports how much it wrote.
    @Test func cancelledWriteReportsProgress() async throws {
        let reactor = try Reactor()
        let (client, server) = try await tcpPair(reactor: reactor)
        defer { withExtendedLifetime(server) {} }
        let big = [UInt8](repeating: 7, count: 64 * 1024 * 1024)
        let writer = Task { try await client.write(big) }
        try await Task.sleep(for: .milliseconds(50))
        writer.cancel()
        do {
            try await writer.value
            Issue.record("a 64 MiB write to a peer that never reads should not finish")
        } catch let error as NetError {
            guard case let .cancelled(written) = error else {
                Issue.record("unexpected error \(error)")
                return
            }
            #expect(written > 0 && written < big.count)
        }
    }

    /// D4.4: closing a stream wakes its waiters with `.closed`; later calls throw `.closed`.
    @Test func closeWakesWaiters() async throws {
        let reactor = try Reactor()
        let (client, server) = try await tcpPair(reactor: reactor)
        defer { withExtendedLifetime(client) {} }
        let reader = Task { try await server.read() }
        try await Task.sleep(for: .milliseconds(20))
        server.close()
        server.close()
        await #expect(throws: NetError.closed) { try await reader.value }
        await #expect(throws: NetError.closed) { try await server.read() }
        #expect(pendingWaits(reactor) == 0)
    }

    /// D4.4: closing a listener wakes `accept`.
    @Test func closeWakesAccept() async throws {
        let listener = try TCPListener.bind(anyLoopback)
        let acceptor = Task { try await listener.accept() }
        try await Task.sleep(for: .milliseconds(20))
        listener.close()
        await #expect(throws: NetError.closed) { try await acceptor.value }
    }

    /// D4.5: two concurrent readers on one stream.
    @Test func concurrentReaders() async throws {
        let (client, server) = try await tcpPair()
        let first = Task { try await server.read() }
        try await Task.sleep(for: .milliseconds(20))
        await #expect(throws: NetError.concurrentAccess) { try await server.read() }
        try await client.write([1])
        #expect(try await first.value.array == [1])
    }

    /// D4.6: `withTimeout` cancels the operation and leaves the stream usable.
    @Test func timeout() async throws {
        let (client, server) = try await tcpPair()
        await #expect(throws: NetError.timedOut) {
            _ = try await withTimeout(.milliseconds(50)) { () throws(NetError) in try await server.read() }
        }
        try await client.write([9])
        let value = try await withTimeout(.seconds(5)) { () throws(NetError) in try await server.read() }
        #expect(value.array == [9])
    }

    @Test func noDelay() async throws {
        let (client, _) = try await tcpPair()
        try client.setNoDelay(true)
        #expect(try client.noDelay)
        try client.setNoDelay(false)
        #expect(try client.noDelay == false)
    }

    @Test func ipv6Loopback() async throws {
        guard let listener = try? TCPListener.bind(.v6(.loopback, port: 0)) else { return }
        let address = try listener.localAddress
        async let accepted = listener.accept()
        let client = try await TCPStream.connect(to: address)
        let (server, peer) = try await accepted
        #expect(peer == (try client.localAddress))
        try await client.write([1, 2, 3])
        #expect(try await server.read().array == [1, 2, 3])
    }
}

@Suite struct ReactorStress {
    /// N2: tasks waiting to read on idle connections are cancelled at random points while
    /// data arrives. Every task finishes exactly once (a double resume of a checked
    /// continuation traps) and the reactor is left with no waiters.
    @Test(.timeLimit(.minutes(2))) func cancelStorm() async throws {
        let limit = raiseFileLimit(to: 4096)
        let connections = min(250, (limit - 64) / 2)
        let reactor = try Reactor()
        var pairs: [(TCPStream, TCPStream)] = []
        for _ in 0..<connections { pairs.append(try await tcpPair(reactor: reactor)) }
        let clients = pairs.map(\.0)
        let rounds = (1000 + connections - 1) / connections

        let finished = Atomic<Int>(0)
        for _ in 0..<rounds {
            let readers = pairs.map { pair in
                Task {
                    defer { finished.add(1, ordering: .relaxed) }
                    return try await pair.1.read(maxLength: 1)
                }
            }
            await withTaskGroup(of: Void.self) { group in
                for (index, reader) in readers.enumerated() {
                    group.addTask {
                        try? await Task.sleep(for: .microseconds(Int.random(in: 0...2_000)))
                        if index.isMultiple(of: 2) { reader.cancel() }
                        if Bool.random() { try? await clients[index].write([1]) }
                    }
                }
            }
            for reader in readers { reader.cancel() }
            for reader in readers {
                do {
                    let bytes = try await reader.value
                    #expect(bytes.count == 1)
                } catch let error as NetError {
                    #expect(error == .cancelled(bytesWritten: 0))
                }
            }
            // Drain bytes a cancelled reader left behind, so the next round starts idle.
            for (_, server) in pairs {
                while (try? await withTimeout(.milliseconds(1)) { () throws(NetError) in try await server.read(maxLength: 64) }) != nil {}
            }
            #expect(pendingWaits(reactor) == 0)
        }
        #expect(finished.load(ordering: .relaxed) == rounds * connections)
        for (a, b) in pairs { a.close(); b.close() }
    }

    /// N3: 1,000 concurrent connections each echo 64 bytes.
    @Test(.timeLimit(.minutes(2))) func thousandConnectionEcho() async throws {
        let limit = raiseFileLimit(to: 4096)
        let count = min(1000, (limit - 64) / 2)
        let listener = try TCPListener.bind(anyLoopback, backlog: 1024)
        let address = try listener.localAddress

        let server = Task {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<count {
                    let (stream, _) = try await listener.accept()
                    group.addTask {
                        var buffer = Bytes()
                        while buffer.count < 64 {
                            guard try await stream.read(into: &buffer) > 0 else { break }
                        }
                        try await stream.write(buffer)
                        stream.close()
                    }
                }
                try await group.waitForAll()
            }
        }

        let echoed = try await withThrowingTaskGroup(of: Bool.self) { group in
            for i in 0..<count {
                group.addTask {
                    let stream = try await TCPStream.connect(to: address)
                    defer { stream.close() }
                    let message = [UInt8](repeating: UInt8(truncatingIfNeeded: i), count: 64)
                    try await stream.write(message)
                    return try await stream.readToEnd().array == message
                }
            }
            var ok = 0
            for try await result in group where result { ok += 1 }
            return ok
        }
        try await server.value
        listener.close()
        #expect(echoed == count)
        #expect(count >= 500, "file limit \(limit) allowed only \(count) connections")
    }
}
