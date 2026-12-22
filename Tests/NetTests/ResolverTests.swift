// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Testing
@testable import Net

/// `SocketAddress.resolve` and `TCPStream.connect(host:)` (RFC-0056 D1). None of these
/// tests need the network: they use IP literals, `localhost` and the reserved `.invalid`
/// top-level domain (RFC 6761).
@Suite struct Resolver {
    @Test func ipLiteralsSkipTheLookup() async throws {
        #expect(try await SocketAddress.resolve(host: "127.0.0.1", port: 80) == [.v4(.loopback, port: 80)])
        #expect(try await SocketAddress.resolve(host: "::1", port: 443) == [.v6(.loopback, port: 443)])
        #expect(try await SocketAddress.resolve(host: "[::1]", port: 443) == [.v6(.loopback, port: 443)])
    }

    @Test func familyFiltersLiterals() async throws {
        #expect(try await SocketAddress.resolve(host: "127.0.0.1", port: 1, family: .ipv4Only).count == 1)
        await #expect(throws: NetError.hostNotFound("127.0.0.1")) {
            _ = try await SocketAddress.resolve(host: "127.0.0.1", port: 1, family: .ipv6Only)
        }
        await #expect(throws: NetError.hostNotFound("::1")) {
            _ = try await SocketAddress.resolve(host: "::1", port: 1, family: .ipv4Only)
        }
    }

    @Test func localhostResolvesToLoopback() async throws {
        let all = try await SocketAddress.resolve(host: "localhost", port: 8080)
        #expect(!all.isEmpty)
        #expect(all.count <= SocketAddress.maxResolvedAddresses)
        #expect(all.allSatisfy { $0.port == 8080 })
        #expect(all.allSatisfy { $0.ip == .v4(.loopback) || $0.ip == .v6(.loopback) })
        #expect(Set(all).count == all.count, "duplicates are removed")

        let v4 = try await SocketAddress.resolve(host: "localhost", port: 1, family: .ipv4Only)
        #expect(v4 == [.v4(.loopback, port: 1)])
    }

    @Test func unknownNamesThrow() async {
        do {
            _ = try await SocketAddress.resolve(host: "no-such-host.invalid", port: 80)
            Issue.record("resolved a .invalid name")
        } catch .hostNotFound(let host) {
            #expect(host == "no-such-host.invalid")
        } catch .resolve(let host, _) {
            // A sandbox with no resolver at all reports EAI_AGAIN instead.
            #expect(host == "no-such-host.invalid")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func cancelledTaskReturnsAtOnce() async {
        // Untyped: Swift 6.4.4 crashes compiling a typed-throws closure passed to Task.
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SocketAddress.resolve(host: "localhost", port: 1)
        }
        await #expect(throws: NetError.cancelled(bytesWritten: 0)) { _ = try await task.value }
    }

    @Test func connectByHostName() async throws {
        let listener = try TCPListener.bind(anyLoopback)
        let port = try listener.localAddress.port
        let accepted = Task { try await listener.accept() }

        // With `.any`, localhost may list ::1 first. Nothing listens there, so this also
        // checks that connect moves on to the next address.
        let stream = try await TCPStream.connect(host: "localhost", port: port)
        let (server, _) = try await accepted.value
        #expect(try stream.peerAddress == server.localAddress)
        stream.close()
        server.close()
        listener.close()
    }

    @Test func connectThrowsTheLastError() async throws {
        let listener = try TCPListener.bind(anyLoopback)
        let port = try listener.localAddress.port
        listener.close()
        await #expect(throws: NetError.system(errno: ECONNREFUSED, operation: "connect")) {
            _ = try await TCPStream.connect(host: "127.0.0.1", port: port)
        }
    }
}
