// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Bytes
import Net
import Testing

/// Ports of the UDP and Unix domain socket tests in `async-io` 2.7.0 `tests/async.rs`.
@Suite struct AsyncUnixAndUDPTests {
    @Test func udpSendRecv() async throws {
        let socket1 = try UDPSocket.bind(anyLoopback)
        let socket2 = try UDPSocket.bind(anyLoopback)
        try socket1.connect(to: try socket2.localAddress)

        try await socket1.send(loremIpsum)
        #expect(try await socket2.peek(maxLength: 1024).array == loremIpsum)
        #expect(try await socket2.receive(maxLength: 1024).array == loremIpsum)

        try await socket2.send(loremIpsum, to: try socket1.localAddress)
        #expect(try await socket1.peekFrom(maxLength: 1024).0.array == loremIpsum)
        #expect(try await socket1.receiveFrom(maxLength: 1024).0.array == loremIpsum)
    }

    /// The crate names this `udp_connect`, but it connects Unix streams.
    @Test func udpConnect() async throws {
        try await withSocketPath { path in
            let listener = try UnixListener.bind(path: path)
            defer { listener.close() }
            let client = try await UnixStream.connect(path: path)
            try await client.write(loremIpsum)
            let (server, _) = try await listener.accept()
            #expect(try await server.read(maxLength: 1024).array == loremIpsum)
        }
    }

    @Test func udsConnect() async throws {
        try await withSocketPath { path in
            let listener = try UnixListener.bind(path: path)
            let address = try listener.localAddress
            #expect(address == .path(path))
            let task = Task { try await listener.accept() }

            let stream2 = try await UnixStream.connect(to: address)
            let stream1 = try await task.value.0

            #expect(try stream1.peerAddress.pathname == stream2.localAddress.pathname)
            #expect(try stream2.peerAddress.pathname == stream1.localAddress.pathname)

            // Now that the listener is closed, connect should fail.
            listener.close()
            await #expect(throws: NetError.system(errno: ECONNREFUSED, operation: "connect")) {
                _ = try await UnixStream.connect(to: address)
            }
        }
    }

    @Test func udsSendRecv() async throws {
        let (socket1, socket2) = try UnixDatagram.pair()
        try await socket1.send(loremIpsum)
        #expect(try await socket2.receive(maxLength: 1024).array == loremIpsum)
    }

    @Test func udsSendToRecvFrom() async throws {
        try await withSocketPath { path in
            let socket1 = try UnixDatagram.bind(path: path)
            let socket2 = try UnixDatagram.unbound()
            try await socket2.send(loremIpsum, to: .path(path))
            #expect(try await socket1.receiveFrom(maxLength: 1024).0.array == loremIpsum)
        }
    }

    @Test func udsReaderHangup() async throws {
        let (socket1, socket2) = try UnixStream.pair()
        let closer = Task {
            try? await Task.sleep(for: .seconds(1))
            socket1.close()
        }
        while (try? await socket2.write(loremIpsum)) != nil {}
        await closer.value
    }

    @Test func udsWriterHangup() async throws {
        let (socket1, socket2) = try UnixStream.pair()
        let closer = Task {
            try? await Task.sleep(for: .seconds(1))
            socket1.close()
        }
        #expect(try await socket2.readToEnd().isEmpty)
        await closer.value
    }

    #if os(Linux)
    @Test func abstractSocket() async throws {
        let name = Array("smolabstract-\(getpid())".utf8)
        let listener = try UnixListener.bind(.abstract(name))
        defer { listener.close() }
        #expect(try listener.localAddress == .abstract(name))

        async let connector: Void = {
            let stream = try await UnixStream.connect(to: .abstract(name))
            try await stream.write(loremIpsum)
            var buffer = Bytes()
            while buffer.count < loremIpsum.count { _ = try await stream.read(into: &buffer) }
            #expect(buffer.array == loremIpsum)
        }()
        let (stream, _) = try await listener.accept()
        var buffer = Bytes()
        while buffer.count < loremIpsum.count { _ = try await stream.read(into: &buffer) }
        #expect(buffer.array == loremIpsum)
        try await stream.write(loremIpsum)
        try await connector
    }
    #endif
}

/// Tests added for the 0.2 socket types.
@Suite struct DatagramRules {
    @Test(.enabled(if: ipv6LoopbackAvailable, "IPv6 loopback is unavailable"))
    func udpIPv6SendToReceiveFrom() async throws {
        let a = try UDPSocket.bind(.v6(.loopback, port: 0))
        let b = try UDPSocket.bind(.v6(.loopback, port: 0))
        try await a.send([1, 2, 3], to: try b.localAddress)
        let (bytes, sender) = try await b.receiveFrom()
        #expect(bytes.array == [1, 2, 3])
        #expect(sender == (try a.localAddress))
    }

    @Test func datagramsKeepTheirBoundaries() async throws {
        let a = try UDPSocket.bind(anyLoopback)
        let b = try UDPSocket.bind(anyLoopback)
        try a.connect(to: try b.localAddress)
        try await a.send([1])
        try await a.send([2, 2])
        try await a.send([3, 3, 3])
        #expect(try await b.receive().array == [1])
        #expect(try await b.receive().array == [2, 2])
        // A datagram longer than maxLength is truncated, and the rest is dropped.
        #expect(try await b.receive(maxLength: 2).array == [3, 3])
    }

    @Test func peerAddressAfterConnect() throws {
        let a = try UDPSocket.bind(anyLoopback)
        let b = try UDPSocket.bind(anyLoopback)
        #expect(throws: NetError.self) { try a.peerAddress }
        try a.connect(to: try b.localAddress)
        #expect(try a.peerAddress == b.localAddress)
    }

    @Test func closeWakesReceiver() async throws {
        let socket = try UDPSocket.bind(anyLoopback)
        let waiter = Task { try await socket.receive() }
        try await Task.sleep(for: .milliseconds(50))
        socket.close()
        await #expect(throws: NetError.closed) { try await waiter.value }
    }

    @Test func cancelledReceiveLeavesSocketUsable() async throws {
        let a = try UDPSocket.bind(anyLoopback)
        let b = try UDPSocket.bind(anyLoopback)
        let waiter = Task { try await b.receive() }
        try await Task.sleep(for: .milliseconds(50))
        waiter.cancel()
        await #expect(throws: NetError.cancelled(bytesWritten: 0)) { try await waiter.value }
        try await a.send([9], to: try b.localAddress)
        #expect(try await b.receive().array == [9])
    }

    @Test func unixDatagramConnectAndPeer() async throws {
        try await withSocketPath { path in
            let server = try UnixDatagram.bind(path: path)
            let client = try UnixDatagram.unbound()
            try client.connect(to: .path(path))
            #expect(try client.peerAddress == .path(path))
            try await client.send(Array("ping".utf8))
            let (bytes, from) = try await server.receiveFrom()
            #expect(bytes.array == Array("ping".utf8))
            #expect(from == .unnamed)
        }
    }

    @Test func unixStreamPairIsUnnamed() throws {
        let (a, b) = try UnixStream.pair()
        #expect(try a.localAddress == .unnamed)
        #expect(try b.peerAddress == .unnamed)
    }

    @Test func unixStreamShutdownWrite() async throws {
        let (a, b) = try UnixStream.pair()
        try await a.write(loremIpsum)
        try a.shutdown(.write)
        #expect(try await b.readToEnd().array == loremIpsum)
    }

    @Test func invalidUnixAddresses() {
        let tooLong = String(repeating: "x", count: 200)
        #expect(throws: NetError.invalidAddress(tooLong)) { try UnixListener.bind(path: tooLong) }
        #expect(throws: NetError.invalidAddress("")) { try UnixListener.bind(path: "") }
        #expect(throws: NetError.self) { try UnixDatagram.bind(path: "a\0b") }
    }

    @Test func unixAddressDescription() {
        #expect(UnixSocketAddress.path("/run/x.sock").description == "/run/x.sock")
        #expect(UnixSocketAddress.abstract(Array("name".utf8)).description == "@name")
        #expect(UnixSocketAddress.unnamed.description == "(unnamed)")
        #expect(UnixSocketAddress.path("/a").pathname == "/a")
        #expect(UnixSocketAddress.unnamed.pathname == nil)
    }

    @Test func bindingAnExistingPathFails() async throws {
        try await withSocketPath { path in
            let first = try UnixListener.bind(path: path)
            defer { first.close() }
            #expect(throws: NetError.system(errno: EADDRINUSE, operation: "bind")) {
                try UnixListener.bind(path: path)
            }
        }
    }
}

@Suite struct Adopting {
    @Test func adoptSocketPair() async throws {
        var fds: [Int32] = [-1, -1]
        #if canImport(Darwin)
        let type = SOCK_STREAM
        #else
        let type = Int32(SOCK_STREAM.rawValue)
        #endif
        #expect(socketpair(AF_UNIX, type, 0, &fds) == 0)
        let a = try UnixStream(adopting: fds[0])
        let b = try UnixStream(adopting: fds[1])
        try await a.write([1, 2, 3])
        #expect(try await b.read().array == [1, 2, 3])
        // The adopted descriptor is non-blocking: a read with nothing to read waits, and
        // close wakes it.
        let waiter = Task { try await b.read() }
        try await Task.sleep(for: .milliseconds(20))
        b.close()
        await #expect(throws: NetError.closed) { try await waiter.value }
        a.close()
    }

    @Test func adoptInvalidDescriptor() {
        #expect(throws: NetError.self) { try UDPSocket(adopting: -1) }
    }
}
