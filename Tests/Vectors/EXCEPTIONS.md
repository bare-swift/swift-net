# Test-parity exceptions

Per [RFC-0002](https://github.com/bare-swift/bare-swift/blob/main/rfcs/0002-test-parity-policy.md), this file records how the tests differ from upstream.

## Source: `async-io` 2.7.0 (smol-rs/async-io)

The TCP tests in `tests/async.rs` are ported in `AsyncTests.swift`: `tcp_connect`, `tcp_peek_read`, `tcp_reader_hangup`, `tcp_writer_hangup`, `tcp_duplex`, `shutdown` and `duplicate_socket_insert`.

Not ported:
- **UDP and Unix domain sockets.** `udp_send_recv`, `udp_connect`, `uds_connect`, `uds_send_recv`, `uds_send_to_recv_from`, `uds_reader_hangup`, `uds_writer_hangup` and `abstract_socket`. These socket types are out of scope for 0.1 (RFC-0047).
- **`tests/timer.rs`.** The reactor has no timers (RFC-0047 D4.6). Timeouts use `Task.sleep` in `withTimeout`, which has its own test.
- **`tests/block_on.rs`.** Swift concurrency supplies the executor, so there is no `block_on`.
- **`tests/issue_182.rs`.** It resolves `google.com`. DNS is out of scope, and CI should not depend on the network.

Other differences:
- `Async<T>` wraps any `AsRawFd` type. Here there are concrete `TCPListener` and `TCPStream` types.
- `duplicate_socket_insert` wraps the listener in a second `Async`. Here it calls the internal `Reactor.register` on the listener's descriptor and expects `PollError.alreadyRegistered`.
- `tcp_connect` checks `io::ErrorKind::ConnectionRefused`. Here it checks `NetError.system(errno: ECONNREFUSED, operation: "connect")`.
- The tests' `spawn` (a thread running `block_on`) is a `Task`. `Timer::after` is `Task.sleep`.

## Source: Rust `library/coretests/tests/net/parser.rs`

All nine tests are ported in `AddressTests.swift`. `Ipv4Addr`, `Ipv6Addr` and `IpAddr` map to `IPv4Address`, `IPv6Address` and `IPAddress`. `SocketAddrV4` and `SocketAddrV6` parsing map to the internal `SocketAddress.parseV4` and `parseV6`, and `SocketAddr` maps to `SocketAddress`.

## Added tests

- `AddressFormatting`: RFC 5952 output, and range limits on octets, ports and groups.
- `ReactorRules`: the RFC-0047 D4 rules. A cancelled read leaves the stream usable. An already-cancelled task throws without waiting. A cancelled write reports its progress. `close` wakes readers and `accept`. Concurrent readers get `concurrentAccess`. `withTimeout` works. `TCP_NODELAY` and IPv6 loopback also have tests.
- `ReactorStress.cancelStorm` (N2): 1,000 reads on idle connections, cancelled at random points while data arrives. Each finishes exactly once, and no waiter is left behind.
- `ReactorStress.thousandConnectionEcho` (N3): 1,000 concurrent connections, each echoing 64 bytes. It raises the open-file limit first.
