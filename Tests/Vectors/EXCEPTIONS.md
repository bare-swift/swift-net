# Test-parity exceptions

Per [RFC-0002](https://github.com/bare-swift/bare-swift/blob/main/rfcs/0002-test-parity-policy.md), this file records how the tests differ from upstream.

## Source: `async-io` 2.7.0 (smol-rs/async-io)

The TCP tests in `tests/async.rs` are ported in `AsyncTests.swift`: `tcp_connect`, `tcp_peek_read`, `tcp_reader_hangup`, `tcp_writer_hangup`, `tcp_duplex`, `shutdown` and `duplicate_socket_insert`.

The UDP and Unix domain socket tests (added in 0.2) are ported in `DatagramAndUnixTests.swift`: `udp_send_recv`, `udp_connect`, `uds_connect`, `uds_send_recv`, `uds_send_to_recv_from`, `uds_reader_hangup`, `uds_writer_hangup` and `abstract_socket` (Linux only, as upstream).

Not ported:
- **`tests/timer.rs`.** The reactor has no timers (RFC-0047 D4.6). Timeouts use `Task.sleep` in `withTimeout`, which has its own test.
- **`tests/block_on.rs`.** Swift concurrency supplies the executor, so there is no `block_on`.
- **`tests/issue_182.rs`.** It resolves `google.com`, and CI should not depend on the network. The resolver has its own tests against `localhost` (see below).

Other differences:
- `Async<T>` wraps any `AsRawFd` type. Here there are concrete `TCPListener` and `TCPStream` types.
- `duplicate_socket_insert` wraps the listener in a second `Async`. Here it calls the internal `Reactor.register` on the listener's descriptor and expects `PollError.alreadyRegistered`.
- `tcp_connect` checks `io::ErrorKind::ConnectionRefused`. Here it checks `NetError.system(errno: ECONNREFUSED, operation: "connect")`.
- The tests' `spawn` (a thread running `block_on`) is a `Task`. `Timer::after` is `Task.sleep`.
- Upstream `udp_connect` exercises a Unix stream listener despite its name. The port keeps that body under the same name.
- `uds_connect` uses a fresh `mkdtemp` directory for the socket path instead of the `tempfile` crate.
- `abstract_socket` uses a name with the process id appended, so parallel test runs on one host don't collide.
- `Async<UdpSocket>`, `Async<UnixListener>`, `Async<UnixStream>` and `Async<UnixDatagram>` map to `UDPSocket`, `UnixListener`, `UnixStream` and `UnixDatagram`.

## Source: Rust `library/coretests/tests/net/parser.rs`

All nine tests are ported in `AddressTests.swift`. `Ipv4Addr`, `Ipv6Addr` and `IpAddr` map to `IPv4Address`, `IPv6Address` and `IPAddress`. `SocketAddrV4` and `SocketAddrV6` parsing map to the internal `SocketAddress.parseV4` and `parseV6`, and `SocketAddr` maps to `SocketAddress`.

## Source: ureq 3.6.0 `src/unversioned/resolver.rs`

The resolver follows ureq's `DefaultResolver` (RFC-0056 D1): a lookup on a separate thread, `IpFamily` filtering, at most 16 addresses (`MAX_ADDRS`), and "host not found" when nothing is left. Its one test, `unknown_scheme`, checks URI validation, which belongs to the HTTP client, so it is not ported here. `ResolverTests.swift` adds tests for IP literals, family filtering, `localhost`, an unknown `.invalid` name, cancellation and `TCPStream.connect(host:port:)` falling through to the next address.

Differences: ureq only spawns a thread when a resolve timeout is set; here every lookup runs on its own thread, because blocking a Swift concurrency thread is never safe. Timeouts are the caller's, with `withTimeout`.

## Added tests

- `AddressFormatting`: RFC 5952 output, and range limits on octets, ports and groups.
- `ReactorRules`: the RFC-0047 D4 rules. A cancelled read leaves the stream usable. An already-cancelled task throws without waiting. A cancelled write reports its progress. `close` wakes readers and `accept`. Concurrent readers get `concurrentAccess`. `withTimeout` works. `TCP_NODELAY` and IPv6 loopback also have tests.
- `DatagramRules`: UDP over IPv6 (skipped when the host has no IPv6), datagram boundaries and truncation, `peerAddress` after `connect`, `close` waking a receiver, a cancelled receive leaving the socket usable, connected Unix datagrams, unnamed socket pairs, `shutdown(.write)` on a Unix stream, invalid Unix addresses, address descriptions, and binding a path that already exists.
- `ReactorStress.cancelStorm` (N2): 1,000 reads on idle connections, cancelled at random points while data arrives. Each finishes exactly once, and no waiter is left behind.
- `ReactorStress.thousandConnectionEcho` (N3): 1,000 concurrent connections, each echoing 64 bytes. It raises the open-file limit first.
