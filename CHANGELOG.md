# Changelog

All notable changes to this package are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the package uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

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
