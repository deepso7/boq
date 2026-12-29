# boq MVP

Build an experimental native QUIC client and server for moq-lite-04 on
Blood 0.0.26. Offer only `moq-lite-04` via ALPN. Leave WebTransport, other
drafts, and legacy `moql` negotiation for later. The underlying TLS and QUIC
implementations are unaudited.

## Boundaries

- `boq` is a capability-free protocol engine. It owns validated paths, wire
  codecs, session state and stream state. Keep session close codes separate
  from stream reset and stop codes. Reject out-of-range QUIC integers before
  calling transport operations.
- A session borrows one `L: Link + ?Discard`. The driver supplies events.
  The engine uses numeric stream IDs, retains partial reads and writes, and
  yields on zero progress. A read can deliver data and FIN together.
- `boq.io` owns bquic clients and servers, maps stream IDs to handles per
  connection, drives readiness and timers, and flushes queued disconnects.
  Keep socket, randomness, clock and certificate operations here.
- `boq_cli` supplies host services and bquic.io.Native. It will exercise the
  same public client and server APIs as library users.

## Delivery and acceptance

1. Pin the bquic libraries, lock dependencies, and test core
   interfaces and path semantics. The I/O module and CLI start as stubs.
2. Implement incremental Lite04 codecs and session transitions. Test split
   varints, truncated messages, backpressure, reset, stop and FIN with an
   in-memory link. Check lengths before allocation and bound total buffered
   bytes, streams, subscriptions and announcements with `ResourceLimits`.
3. Connect the bquic driver and CLI. Exercise announcement, subscription,
   group and frame delivery, cancellation and shutdown over loopback.
   Verify interoperability in both directions against moq-dev/moq.

On a clean checkout, run `blood pkg fetch` to fetch both QUIC packages
directly from the `v0.3.0` Git tag of `deepso7/bquic`.
Verify with `blood pkg lock`, `blood check`, `blood lint`, `blood test` and
`blood build apps/boq -o /tmp/boq-smoke`.
