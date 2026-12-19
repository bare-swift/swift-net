// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import Bytes
import Net
import Testing
@testable import HelloServer

private func exchange(_ request: String) async throws -> String {
    let listener = try TCPListener.bind(.v4(.loopback, port: 0))
    let server = Task { await HelloServer.serve(listener) }
    defer { listener.close() }
    let stream = try await TCPStream.connect(to: try listener.localAddress)
    try await stream.write(Array(request.utf8))
    let reply = try await stream.readToEnd()
    listener.close()
    _ = await server.value
    return String(decoding: reply.array, as: UTF8.self)
}

@Test func getRoot() async throws {
    let reply = try await exchange("GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
    #expect(reply.hasPrefix("HTTP/1.1 200 OK\r\n"))
    #expect(reply.hasSuffix("\r\n\r\nHello, world!\n"))
}

@Test func keepAliveThenClose() async throws {
    let reply = try await exchange(
        "GET / HTTP/1.1\r\n\r\nGET /missing HTTP/1.1\r\n\r\nGET / HTTP/1.0\r\n\r\n"
    )
    #expect(reply.ranges(of: "HTTP/1.1 200 OK").count == 2)
    #expect(reply.contains("HTTP/1.1 404 Not Found"))
}

@Test func badRequest() async throws {
    let reply = try await exchange("GET / HTTP/9.9\r\n\r\n")
    #expect(reply.hasPrefix("HTTP/1.1 400 Bad Request"))
}
