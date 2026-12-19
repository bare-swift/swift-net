// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Port of async-io 2.7.0 tests/async.rs (the TCP tests).

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Bytes
import Testing
@testable import Net

@Suite struct AsyncTCP {
    @Test func tcpConnect() async throws {
        let listener = try TCPListener.bind(anyLoopback)
        let address = try listener.localAddress
        let task = Task { try await listener.accept() }

        let stream2 = try await TCPStream.connect(to: address)
        let stream1 = try await task.value.0

        #expect(try stream1.peerAddress == stream2.localAddress)
        #expect(try stream2.peerAddress == stream1.localAddress)

        // Now that the listener is closed, connect should fail.
        listener.close()
        await #expect(throws: NetError.system(errno: ECONNREFUSED, operation: "connect")) {
            _ = try await TCPStream.connect(to: address)
        }
    }

    @Test func tcpPeekRead() async throws {
        let listener = try TCPListener.bind(anyLoopback)
        let address = try listener.localAddress

        let stream = try await TCPStream.connect(to: address)
        try await stream.write(loremIpsum)

        let (incoming, _) = try await listener.accept()
        #expect(try await incoming.peek(maxLength: 1024).array == loremIpsum)
        #expect(try await incoming.read(maxLength: 1024).array == loremIpsum)
    }

    @Test func tcpReaderHangup() async throws {
        let listener = try TCPListener.bind(anyLoopback)
        let address = try listener.localAddress
        let task = Task { try await listener.accept() }

        let stream2 = try await TCPStream.connect(to: address)
        let stream1 = try await task.value.0

        let closer = Task {
            try? await Task.sleep(for: .seconds(1))
            stream1.close()
        }
        while (try? await stream2.write(loremIpsum)) != nil {}
        await closer.value
    }

    @Test func tcpWriterHangup() async throws {
        let listener = try TCPListener.bind(anyLoopback)
        let address = try listener.localAddress
        let task = Task { try await listener.accept() }

        let stream2 = try await TCPStream.connect(to: address)
        let stream1 = try await task.value.0

        let closer = Task {
            try? await Task.sleep(for: .seconds(1))
            stream1.close()
        }
        #expect(try await stream2.readToEnd().isEmpty)
        await closer.value
    }

    /// Interest is re-registered correctly after a source was waited on for both reading and
    /// writing and only one of them fired.
    @Test func tcpDuplex() async throws {
        let listener = try TCPListener.bind(anyLoopback)
        let stream1 = try await TCPStream.connect(to: try listener.localAddress)
        let stream2 = try await listener.accept().0

        @Sendable func doRead(_ s: TCPStream) async throws {
            var buffer = Bytes()
            while try await s.read(into: &buffer, maxLength: 4096) > 0 {
                buffer.removeAll(keepingCapacity: true)
            }
        }

        @Sendable func doWrite(_ s: TCPStream) async throws {
            let chunk = [UInt8](repeating: 0, count: 4096)
            for _ in 0..<4096 { try await s.write(chunk) }
            try s.shutdown(.write)
        }

        // Read from and write to stream1.
        let r1 = Task { try await doRead(stream1) }
        let w1 = Task { try await doWrite(stream1) }

        // Sleep a bit, so that reading and writing are both blocked.
        try await Task.sleep(for: .milliseconds(5))

        // Start reading stream2, make stream1 writable.
        let r2 = Task { try await doRead(stream2) }

        // Finish writing to stream1.
        try await w1.value
        try await r2.value

        // Start writing to stream2, make stream1 readable.
        let w2 = Task { try await doWrite(stream2) }

        // Will r1 be correctly woken?
        try await r1.value
        try await w2.value
    }

    @Test func shutdown() async throws {
        let listener = try TCPListener.bind(anyLoopback)
        let address = try listener.localAddress
        async let accepted = listener.accept()
        let writer = try await TCPStream.connect(to: address)
        let reader = try await accepted.0

        // The writer must be closed in order for `readToEnd()` to finish.
        async let all = reader.readToEnd()
        try writer.shutdown(.write)
        _ = try await all
    }

    /// Registering a descriptor twice fails and leaves the first registration working.
    @Test func duplicateSocketInsert() async throws {
        let listener = try TCPListener.bind(anyLoopback)
        let address = try listener.localAddress

        // Attempt to register twice.
        let fd = try listener.handle.withDescriptor { $0 }
        #expect(throws: NetError.poll(.alreadyRegistered(fd: fd))) {
            _ = try listener.handle.reactor.register(fd)
        }

        // Read and write to confirm the socket did not deregister.
        let streamW = try await TCPStream.connect(to: address)
        try await streamW.write(loremIpsum)
        try streamW.shutdown(.write)

        let streamR = try await listener.accept().0
        var buffer = Bytes()
        while buffer.count < loremIpsum.count {
            guard try await streamR.read(into: &buffer) > 0 else { break }
        }
        #expect(buffer.array == loremIpsum)
    }
}
