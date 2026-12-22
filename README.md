# swift-net

Non-blocking TCP, UDP and Unix domain sockets for Swift concurrency, with `async` accept, connect, read, write, send and receive. It's built on [swift-poll](https://github.com/bare-swift/swift-poll) and translated from the networking part of the Rust [`async-io`](https://crates.io/crates/async-io) crate. It's Sendable and Foundation-free, and it doesn't use Dispatch.

Part of the [bare-swift](https://github.com/bare-swift) ecosystem. The design is [RFC-0047](https://github.com/bare-swift/bare-swift/blob/main/rfcs/0047-io-reactor-design.md).

## Install

```swift
.package(url: "https://github.com/bare-swift/swift-net.git", from: "0.3.0")
```

```swift
.product(name: "Net", package: "swift-net")
```

## Usage

```swift
import Net

// Server: echo every connection.
let listener = try TCPListener.bind(.v4(.loopback, port: 8080))
while true {
    let (stream, peer) = try await listener.accept()
    Task {
        defer { stream.close() }
        while true {
            let bytes = try await stream.read()     // Bytes, from swift-bytes
            if bytes.isEmpty { return }             // peer closed
            try await stream.write(bytes)
        }
    }
}

// Client, with a deadline.
let stream = try await TCPStream.connect(to: try SocketAddress("127.0.0.1:8080"))
try await stream.write(Array("hello".utf8))
let reply = try await withTimeout(.seconds(5)) { () throws(NetError) in
    try await stream.read()
}

// UDP.
let socket = try UDPSocket.bind(.v4(.loopback, port: 0))
try await socket.send(Array("ping".utf8), to: try SocketAddress("127.0.0.1:9000"))
let (datagram, sender) = try await socket.receiveFrom()

// Unix domain sockets.
let unixListener = try UnixListener.bind(path: "/tmp/app.sock")
let client = try await UnixStream.connect(path: "/tmp/app.sock")
```

- **Cancellation:** a task cancelled while it waits on a socket throws `NetError.cancelled(bytesWritten:)` exactly once. The socket stays open.
- **Closing:** `close()` wakes any waiting task with `NetError.closed`. Streams also close when they're deinitialized.
- **Existing sockets:** `init(adopting:)` takes ownership of a socket descriptor you already have, such as one inherited from a parent process.
- **Concurrency:** one task may read while another writes. A second concurrent reader (or writer) gets `NetError.concurrentAccess`.
- **Addresses:** `SocketAddress` parses numeric IPv4 and IPv6 addresses with Rust's `core::net` grammar. `SocketAddress.resolve(host:port:family:)` looks up host names with the system's `getaddrinfo` on a thread of its own, and `TCPStream.connect(host:port:)` resolves and tries each address in turn (0.4).

## How it works

Each socket operation tries the system call first. When the call would block, the task registers interest with a `Reactor` and suspends. The reactor runs one OS thread that waits on a `Poller` (epoll or kqueue). When the socket is ready, it resumes the task, which then retries on its own executor. The reactor thread never runs your code. `Reactor.shared` starts on first use.

## Example

[`Examples/HTTPHello`](Examples/HTTPHello) is a small HTTP/1.1 server built with swift-net and [swift-httparse](https://github.com/bare-swift/swift-httparse). It supports keep-alive. It also includes an in-process load test:

```
cd Examples/HTTPHello
swift run HTTPHello 8080                  # curl http://127.0.0.1:8080/
swift run -c release HTTPLoad 64 500      # 64 connections × 500 requests
```

## Scope

swift-net covers TCP and UDP over IPv4 and IPv6, and Unix domain stream and datagram sockets (including Linux abstract addresses). TLS, io_uring and Windows are out of scope (RFC-0047).

## License

Apache 2.0 with LLVM exception. See [NOTICE](NOTICE) for the upstream crates' licenses.
