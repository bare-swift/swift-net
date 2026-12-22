# Changelog

All notable changes to this package are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the package uses [Semantic Versioning](https://semver.org/).

## [0.4.0] - 2026-12-22

### Added

- `SocketAddress.resolve(host:port:family:)`: host-name lookup with the system's `getaddrinfo`, run on a detached thread so the calling task suspends instead of blocking a concurrency thread (RFC-0056 D1, after ureq 3.6.0's `DefaultResolver`). IP literals, bracketed or not, skip the lookup. Results keep the resolver's order, drop duplicates, and stop at `SocketAddress.maxResolvedAddresses` (16). Cancelling the task returns at once.
- `IPFamily` (`.any`, `.ipv4Only`, `.ipv6Only`) to filter the results, as ureq's `IpFamily`.
- `TCPStream.connect(host:port:family:reactor:)`: resolves, then tries each address in order and throws the last error if none connects.
- `NetError.hostNotFound(_:)` and `NetError.resolve(host:code:)`. **Source-breaking** for an exhaustive `switch` over `NetError`, which is documented as non-frozen.

## [0.3.0] - 2026-12-19

### Added

- `init(adopting:reactor:)` on `TCPListener`, `TCPStream`, `UDPSocket`, `UnixListener`, `UnixStream` and `UnixDatagram`: take ownership of an existing socket descriptor, as async-io's `Async::new` does. swift-signal uses it for its self-pipe; it also serves inherited sockets such as systemd socket activation.

## [0.2.0] - 2026-12-19

### Added

- `UDPSocket`: `bind`, `connect(to:)`, `send`, `send(_:to:)`, `receive`, `receiveFrom`, `peek`, `peekFrom`, `setBroadcast`, `localAddress`, `peerAddress` and `close`.
- `UnixListener` and `UnixStream`: Unix domain stream sockets, with `pair()`, `shutdown` and the same read and write calls as `TCPStream`.
- `UnixDatagram`: Unix domain datagram sockets, bound, unbound or paired.
- `UnixSocketAddress`: a path, a Linux abstract name, or unnamed.
- The async-io UDP and Unix socket tests (Phase 49, RFC-0047 follow-up).

### Changed

- `TCPStream` shares its read, write and shutdown code with the new socket types. Behaviour is unchanged.

## [0.1.0] - 2026-12-19

### Added

- `Reactor`: one OS thread waits on a swift-poll `Poller` and resumes the waiting tasks. `Reactor.shared` starts on first use.
- `TCPListener`: `bind`, `accept`, `localAddress` and `close`.
- `TCPStream`: `connect`, `read`, `read(into:)`, `peek`, `readToEnd`, `write`, `shutdown`, `setNoDelay`/`noDelay`, `localAddress`, `peerAddress` and `close`.
- Exactly-once cancellation: a cancelled waiter throws `NetError.cancelled(bytesWritten:)`, and the socket stays open.
- `withTimeout(_:operation:)`.
- `SocketAddress`, `IPAddress`, `IPv4Address` and `IPv6Address`, with parsing ported from Rust `core::net`.
- `NetError`, a non-frozen error enum.
- `Examples/HTTPHello`: an HTTP/1.1 keep-alive server with an in-process load test.
