// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import Bytes
import HTTPParse
import Net

/// Serves `GET /` with a fixed body, with HTTP/1.1 keep-alive.
public enum HelloServer {
    public static let body = Array("Hello, world!\n".utf8)

    static let ok: [UInt8] = Array(
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: \(body.count)\r\n\r\n".utf8
    ) + body
    static let notFound: [UInt8] = Array("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8)
    static let badRequest: [UInt8] = Array(
        "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8
    )

    /// Accepts connections until the listener is closed, serving each in its own task.
    public static func serve(_ listener: TCPListener) async {
        await withDiscardingTaskGroup { group in
            while true {
                guard let (stream, _) = try? await listener.accept() else { return }
                group.addTask {
                    try? await handle(stream)
                    stream.close()
                }
            }
        }
    }

    /// Serves requests on one connection until the peer closes it or asks to.
    static func handle(_ stream: TCPStream) async throws(NetError) {
        try stream.setNoDelay(true)
        let parser = HTTPParser()
        var buffer: [UInt8] = []
        var incoming = Bytes()
        while true {
            let head: HTTPRequestHead
            do {
                guard case let .complete(parsed) = try parser.parseRequest(buffer) else {
                    incoming.removeAll(keepingCapacity: true)
                    guard try await stream.read(into: &incoming) > 0 else { return }
                    buffer.append(contentsOf: incoming)
                    continue
                }
                head = parsed
            } catch {
                try await stream.write(badRequest)
                return
            }

            // Skip a request body, if any; this server ignores it.
            let bodyLength = head.headers
                .first { $0.name.lowercased() == "content-length" }
                .flatMap { $0.valueString.flatMap { Int($0) } } ?? 0
            while buffer.count < head.headLength + bodyLength {
                incoming.removeAll(keepingCapacity: true)
                guard try await stream.read(into: &incoming) > 0 else { return }
                buffer.append(contentsOf: incoming)
            }
            buffer.removeFirst(head.headLength + bodyLength)

            let response = head.method == "GET" && head.path == "/" ? ok : notFound
            try await stream.write(response)

            let connection = head.headers.first { $0.name.lowercased() == "connection" }?.valueString?.lowercased()
            if connection == "close" || (head.version == 0 && connection != "keep-alive") { return }
        }
    }
}
