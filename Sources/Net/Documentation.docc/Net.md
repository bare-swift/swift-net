# ``Net``

Non-blocking TCP for Swift concurrency, built on `swift-poll` and translated from the TCP part of
the Rust `async-io` crate.

## Overview

`Net` gives you `async` accept, connect, read and write with no Foundation and no Dispatch.
It is the second layer of the bare-swift I/O stack described in RFC-0047.

```swift
import Net

let listener = try TCPListener.bind(.v4(.loopback, port: 8080))
while true {
    let (stream, _) = try await listener.accept()
    Task {
        defer { stream.close() }
        while true {
            let bytes = try await stream.read()
            if bytes.isEmpty { return }          // peer closed
            try await stream.write(bytes)        // echo
        }
    }
}
```

### How it works

Every socket operation first tries the system call. Only when the kernel says it would block
does the task register interest with the ``Reactor`` and suspend. The reactor's thread waits on
the poller and resumes the task when the socket is ready, and the task then runs on its own
executor and retries. The reactor thread never runs your code.

### Cancellation

Cancelling a task that is waiting on a socket resumes it exactly once with
``NetError/cancelled(bytesWritten:)``. The socket stays open: a cancelled read consumed
nothing, and a cancelled write reports how much it sent. Closing a socket wakes its waiters with
``NetError/closed``. For deadlines, use ``withTimeout(_:operation:)``.

### Concurrency

``TCPStream`` and ``TCPListener`` are `Sendable`. One task may read while another writes. Two
tasks waiting to read (or to write) on the same stream at once is an error,
``NetError/concurrentAccess``.

### Scope

swift-net 0.1 covers TCP over IPv4 and IPv6 with numeric addresses. UDP, Unix domain sockets,
TLS, DNS resolution, io_uring and Windows are out of scope (RFC-0047).

## Topics

### TCP

- ``TCPListener``
- ``TCPStream``
- ``Reactor``

### Addresses

- ``SocketAddress``
- ``IPAddress``
- ``IPv4Address``
- ``IPv6Address``

### Timeouts and errors

- ``withTimeout(_:operation:)``
- ``NetError``
