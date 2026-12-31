# boq

`boq` is [MoQ](https://moq.dev) in pure [Blood](https://github.com/anomalyco/blood): a relay, a client library and a
command line tool for publishing and subscribing to live tracks over raw QUIC. It prefers `moq-lite-07` by default and
automatically falls back to `moq-lite-04`. The relay bridges 07 ↔ 04 without copying frame payloads. Both versions
are tested against [moq-dev/moq](https://github.com/moq-dev/moq).

It's experimental, and the TLS and QUIC underneath are unaudited. Don't use it in production.
WebTransport and relay authorization are unsupported. Anyone who can reach a `boq` relay can publish and subscribe.

## Setup

You need Blood 0.0.28, Clang 16 or later, and Git. Blood fetches both QUIC packages directly from
[deepso7/bquic v0.4.1](https://github.com/deepso7/bquic/releases/tag/v0.4.1) using the commit pinned in `package.lock`.

```sh
blood pkg fetch
blood check
blood lint
blood test
blood build apps/boq -o ./boq
```

`blood test` runs the unit, simulation and real-QUIC loopback tests in debug and release builds.

## Quickstart

A relay needs a certificate. This makes one for `localhost`:

```sh
printf '%s\n' '[req]' 'distinguished_name=dn' 'x509_extensions=ext' 'prompt=no' '[dn]' 'CN=localhost' \
    '[ext]' 'subjectAltName=DNS:localhost,IP:127.0.0.1' 'basicConstraints=critical,CA:FALSE' > /tmp/boq.cnf
openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out key.pem
openssl req -new -x509 -key key.pem -out cert.pem -days 30 -config /tmp/boq.cnf
```

Then, in three terminals:

```sh
./boq relay --listen 127.0.0.1:4443 --cert cert.pem --key key.pem
./boq publish 127.0.0.1:4443 clock seconds --ca cert.pem --clock
./boq subscribe 127.0.0.1:4443 clock seconds --ca cert.pem --clock
```

## Commands

```text
boq relay     --listen <ip:port> --cert <pem> --key <pem> [--hop-id <id>]
boq publish   <addr> <broadcast> <track> [--ca <pem>] [--sni <name>] [--count <n>] [--clock | --group-every <n>]
boq subscribe <addr> <broadcast> <track> [--ca <pem>] [--sni <name>] [--count <n>] [--clock]
boq announced <addr> [prefix]            [--ca <pem>] [--sni <name>] [--count <n>]
```

- All commands accept `--version auto|lite-07|lite-04`. The default, `auto`, negotiates 07 or 04 via ALPN on
  each connection. Choose a single version to require it.
- `publish`, `subscribe` and `announced` accept `--path <path>` and `--token <token>` for Lite-07 session setup.
  The session path (for example, `room/a`) is separate from the broadcast name. The token is for relays that
  support authentication. Use `--version lite-07` when you need these fields.
- `<addr>` is `ip:port`, `[ipv6]:port` or `host:port`, with a port from 1 to 65535. The relay's certificate must be for `--sni`, which defaults to the host, or to
  `localhost` for an IP address. `--ca` replaces the system's trusted certificates.
- `relay` prints `listening <addr>` to stderr once it serves. Port 0 picks a free port.
- `publish` sends each line of stdin as a frame, and starts a new group every `--group-every` lines (10).
  It doesn't wait for subscribers: lines that nobody has subscribed to yet are mostly gone, as MoQ is for live data.
- `publish --clock` sends the UTC time each second, in the format of upstream's `clock` example: a group per minute,
  with `YYYY-MM-DD HH:MM:` as the first frame and the seconds, `00` to `59`, as the others.
- `subscribe` prints each frame and a newline. With `--clock` it puts the first frame of the group in front of each other one.
- `announced` prints `+ <path>` when a broadcast starts and `- <path>` when it ends.
- `publish` ends the track when it's done, and withdraws the broadcast 300 ms later. That gives relays time to pass on
  the end of the track, so subscribers see it end and not break off.
- `--count` stops after so many ticks, lines or announcements.
- SIGINT and SIGTERM end every command cleanly once it is connected or listening. If the reader of `subscribe` or
  `announced` has stalled and stdout is full, they give it half a second, then drop the lines still waiting and say so
  on stderr. If the reader is gone (`EPIPE`), both commands stop at the next line, with status 0.

The exit status is 0 on success, 1 for a failure, and 2 for a bad command line, which includes a malformed `<addr>`.

```sh
tail -f app.log | ./boq publish relay.example.com:4443 logs/app lines
./boq subscribe relay.example.com:4443 logs/app lines
./boq announced relay.example.com:4443 logs
```

## Architecture

| Package | What it does |
|---|---|
| `pkg/boq` | The protocol, without any I/O: paths, codecs, sessions, the `Origin` that stores groups, and the `Node` that decides what to send to whom. It needs no capabilities and is tested over an in-memory link. |
| `pkg/boq/io` | Connects a `Node` to bquic. `Relay` and `Client` are event loops, each owned by one task and driven with `step`. |
| `apps/boq` | The command line tool, which uses only the public API of the other two. |
| `bench/boq_bench` | Loopback publisher and subscriber for throughput and one-way latency measurements. |

A relay subscribes to a track once, however many subscribers it has, and only while it has any. New subscribers start
at the latest group. When one falls behind, the oldest groups are dropped, so that it stays live.

When a publisher finishes a track and then disconnects or withdraws the broadcast, existing subscribers
have up to five seconds to receive queued groups, subject to the usual cache limits. Another publisher
can reuse the path immediately. Tracks without an explicit end are cancelled on disconnect.

### Relay flow control

The relay keeps media in the shared origin while a subscriber has at least 64 KiB waiting to be sent.
This pause lasts at most 10 ms per backlog. Set `RelayOptions.node.unsent_target` to `.None` to disable it.
Custom `Link` implementations must implement `conn_unsent`, an estimate of bytes still waiting to go on the wire.

The relay divides a 16 MiB send budget among connections with queued or outstanding media. Each
connection gets room for at least one write chunk, subject to its own send cap. A smaller share
slows new writes without cancelling bytes already buffered. The budget is a soft target. Set
`RelayOptions.node.fanout_send_budget` to `.None` to use only per-connection limits.

By default, the relay aims to keep about 32 MiB of history per track. It drops the oldest groups that no subscriber
still needs. The relay protects queued groups, active writes, unacknowledged streams, partial groups that a
range update can resume, and groups referenced by unread application events. These can use the full 64 MiB
shared cache, which helps paused readers catch up but leaves less history for other tracks. The relay trims
history as frames finish arriving. The hard limits still apply when it reserves space for a frame.

`RelayOptions.node.track_history_target` changes the 32 MiB target. If you change `origin_limits.max_track_bytes` from
its 64 MiB default, the track keeps history up to that limit and has no lower target unless you set one.

To keep partial frames from filling a subscriber’s receive window, the scheduler prefers finishing a frame
before starting another at the same priority. `NodeConfig.max_incomplete_frame_bytes` defaults to 1.5 MiB
per connection. Each open frame counts up to 1 MiB, and a single larger frame can always start on its own.

With bquic v0.4.1, callers of `Relay.step`, `Relay.run_until` and `ServerLink.next_within` need `std.sys.Random`.

## Interoperability

`./scripts/interop.sh` runs upstream's `moq-relay` and `clock` example against `boq` over QUIC on localhost. It passes
with moq-dev/moq at `e19ea321f7d3f9d7fd9e0c72922f04c0d3fbc1a3`:

| Cell | Publisher | Relay | Reader | Verified versions (publisher → reader) |
|---|---|---|---|---|
| 1 | upstream | upstream | `boq subscribe` | 07 → 07, 04 → 04 |
| 2 | `boq publish` | upstream | upstream | 07 → 07, 04 → 04 |
| 3 | upstream | `boq relay` | upstream | 07 → 07, 04 → 04 |
| 4 | `boq publish` | `boq relay` | `boq subscribe` | 07 → 07, 04 → 04 |
| 5a | upstream | upstream | `boq announced` | 07 → 07, 04 → 04 |
| 5b | upstream | `boq relay` | `boq announced` | 07 → 07, 04 → 04 |
| 6 | upstream | `boq relay` | `boq subscribe` | 07 → 04 |
| 7 | `boq publish` | `boq relay` | upstream | 04 → 07 |

The script pins each client's version and runs `boq relay --version auto`. Each of the 14 cells has a distinct
broadcast. Clock ticks must increase and fall within the run. Announcement checks require the exact broadcast
name. The script also checks that `boq relay` stops cleanly on SIGTERM.

Binaries and certificates are kept in `/tmp/boq-interop` (`BOQ_INTEROP_DIR`). The first run builds upstream with Cargo,
from `.repos/moq`, `MOQ_REPO` or a fresh clone. `KEEP_LOGS=1` keeps the logs of a run that passes.

## Benchmarks (`boq` vs `moq-relay`)

See [in-memory fanout](bench/FANOUT.md) for separate publisher and reader measurements against MoQ’s Rattle implementation.

### Relay changes on a quiet host

We compared `a04a748` and `f8794c6` on `mito` with identical Rust clients over `moq-lite-07`.
Each row shows the mean of ten unpaced runs per build with one subscriber. We alternated builds
and left CPU affinity unrestricted. All 52,480 frames arrived across the 60 runs.

| Workload | MB/s before | MB/s after | Peak RSS before (MiB) | Peak RSS after (MiB) |
|---|---:|---:|---:|---:|
| Bulk (100 MiB) | 399.0 | 416.6 | 80.4 | 49.6 |
| Large keyframes (512 KiB) | 374.0 | 387.4 | 52.3 | 53.3 |
| Fanout (one reader) | 335.7 | 349.6 | 44.7 | 43.3 |

In a separate single-core test, both builds delivered every frame at 8, 32 and 64 subscribers.
Median throughput over three runs went from 932 to 951 MB/s at 8 subscribers, 938 to 926 at 32,
and 898 to 860 at 64. The [per-run data](docs/benchmarks-f8794c6.csv) covers both tests.

### Earlier comparison with moq-relay on a shared host

We measured both relays on `mito` with `boq` at `a04a748` over `moq-lite-07`.
The main suite ran under heavy CPU contention. For example, eight-subscriber unpaced throughput
ranged from 341 to 544 MB/s for `boq` across five runs. Treat small differences as inconclusive.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/benchmarks-mito-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/benchmarks-mito-light.png">
  <img alt="boq vs moq-relay Linux benchmarks (5-run average)" src="docs/benchmarks-mito-light.png">
</picture>

With identical Rust clients and paced fanout, `boq` used **46–54% less relay CPU time** and **40–41% less peak RSS** than `moq-relay`.
With eight subscribers and no pacing, `boq` delivered **455 MB/s** versus **580 MB/s** for `moq-relay`,
using **25% less CPU time** and **43% less peak RSS**.

`boq relay` currently runs on one thread via `bquic.io.listen`. `moq-relay` uses multithreaded Tokio across all eight vCPUs.

### Setup and footprint

All processes ran on `mito`, an AWS EC2 `c8i-flex.2xlarge` (Intel Xeon 6975P-C, 8 vCPUs on 4 cores, 15 GiB RAM)
running Ubuntu 26.04.1 (Linux 7.0.0). Clients used `moq-lite-07` over raw QUIC on loopback (`127.0.0.1`).

| Relay | Release build | Binary | Idle threads | Idle peak RSS (3-start mean) |
|---|---|---:|---:|---:|
| `boq` | `a04a748`, Blood 0.0.28, `bquic` v0.4.1 | 3.25 MiB | 1 | 4.51 MiB |
| `moq-relay` 0.22.7 | `moq-dev/moq` at `e19ea321`, Rust 1.98.1 | 35.30 MiB | 20 | 16.06 MiB |

Paths read **publisher → relay → subscriber**. Comparing R→B→R with R→R→R changes only the relay.
B→B→B measures the full pure-Blood stack, including both clients.

The main comparison uses the default CPU affinity. The tables show **five-run arithmetic means**. We rotated paths in each round and started a fresh relay
for every run. Other jobs shared the host. We kept all runs, including those under CPU contention.
Estimated background work averaged 6.6 of 8 vCPUs across the 230 unpinned runs.
Compare builds within this batch because the [earlier measurements](https://github.com/deepso7/boq/blob/a04a748/README.md#benchmarks-boq-vs-moq-relay) used a quiet-host filter.

All 175 runs across the 35 current configurations delivered all 427,180 expected frames with no relay
crashes or UDP buffer drops. The tables show selected paths. The [per-run results](docs/benchmarks-mito.csv)
also include B→R→B, paced B→B→B and 55 interleaved runs of the earlier `16a4671` relay with Rust clients.

MB/s is total payload received across N subscribers divided by the longest subscriber duration. One-way latency averages each subscriber's per-run
percentiles. GNU `time -v` measured relay CPU (user + system) and peak RSS (KiB ÷ 1,024).

### Paced fanout (Cp)

The publisher sent 960 × 32 KiB frames, one every 4 ms.

| N | Path | MB/s | Relay CPU (s) | Peak RSS (MiB) | p50 (µs) | p99 (µs) |
|---:|---|---:|---:|---:|---:|---:|
| 1 | R→B→R | 8.20 | 0.154 | 35.3 | 782 | 3,765 |
| 1 | R→R→R | 8.21 | 0.284 | 58.5 | 1,295 | 4,380 |
| 4 | R→B→R | 32.82 | 0.282 | 35.7 | 1,259 | 3,619 |
| 4 | R→R→R | 32.81 | 0.598 | 59.8 | 1,202 | 3,828 |
| 8 | R→B→R | 65.64 | 0.446 | 36.3 | 1,209 | 3,076 |
| 8 | R→R→R | 65.63 | 0.960 | 61.1 | 1,239 | 3,701 |

### Real-time latency and group churn

D sent 300 × 4 KiB frames at 200 fps. E sent 500 groups of one 1 KiB frame each, unpaced or 1 ms apart.
Both used one subscriber. GNU `time` reports CPU in 10 ms increments, so short runs give coarse estimates.
A reported 0 ms means CPU time fell below the timer’s resolution.

| Workload | Path | p50 (µs) | p99 (µs) | MB/s | Relay CPU (ms) | Peak RSS (MiB) |
|---|---|---:|---:|---:|---:|---:|
| D · 200 fps | R→B→R | 541 | 3,145 | 0.82 | 24 | 5.8 |
| D · 200 fps | R→R→R | 844 | 3,348 | 0.82 | 64 | 28.8 |
| D · 200 fps | B→B→B | 210 | 1,741 | 0.82 | 24 | 5.8 |
| E · unpaced | R→B→R | 14,461 | 18,731 | 34.06 | 0 | 5.9 |
| E · unpaced | R→R→R | 23,346 | 27,703 | 21.26 | 30 | 32.4 |
| E · unpaced | B→B→B | 204 | 1,536 | 50.49 | 0 | 5.6 |
| E · 1 ms | R→B→R | 717 | 3,435 | 1.03 | 26 | 5.2 |
| E · 1 ms | R→R→R | 1,182 | 3,621 | 1.03 | 92 | 29.1 |
| E · 1 ms | B→B→B | 160 | 1,666 | 1.03 | 28 | 5.4 |

### Unpaced throughput

A sent 100 MiB in 1,600 × 64 KiB frames. C used the same 30 MiB as Cp without pacing.

| Workload | N | Path | MB/s | Relay CPU (s) | Peak RSS (MiB) |
|---|---:|---|---:|---:|---:|
| A · bulk | 1 | R→B→R | 271 | 0.308 | 95.4 |
| A · bulk | 1 | R→R→R | 278 | 0.374 | 172.0 |
| A · bulk | 1 | B→B→B | 218 | 0.264 | 80.9 |
| C · fanout | 1 | R→B→R | 207 | 0.096 | 46.6 |
| C · fanout | 1 | R→R→R | 240 | 0.128 | 75.0 |
| C · fanout | 1 | B→B→B | 217 | 0.082 | 40.2 |
| C · fanout | 4 | R→B→R | 322 | 0.220 | 48.3 |
| C · fanout | 4 | R→R→R | 616 | 0.278 | 76.8 |
| C · fanout | 4 | B→B→B | 478 | 0.196 | 41.5 |
| C · fanout | 8 | R→B→R | 455 | 0.374 | 45.0 |
| C · fanout | 8 | R→R→R | 580 | 0.502 | 78.3 |
| C · fanout | 8 | B→B→B | 372 | 0.372 | 44.1 |

### Large keyframes (B)

The publisher sent 64 × 512 KiB frames (32 MiB) without pacing. Subscribers read continuously throughout the run.

| Path | Complete runs | Frames delivered | MB/s | Relay CPU (s) | Peak RSS (MiB) |
|---|---:|---:|---:|---:|---:|
| R→B→R | 5/5 | 320/320 | 235 | 0.106 | 52.6 |
| R→R→R | 5/5 | 320/320 | 281 | 0.122 | 63.1 |
| B→B→B | 5/5 | 320/320 | 238 | 0.092 | 46.4 |

### Single-core fanout (F)

We pinned each relay to vCPU 3 in turn. Rust clients ran on vCPUs 0–2 and 4–6. The publisher sent unpaced
32 KiB frames in groups of 16. With 32 subscribers it sent 60 groups, and with 64 it sent 30,
for 960 MiB of aggregate payload in each run. The host was less busy during these tests.
Throughput, CPU and RSS are five-run means. Frame counts are totals across all five runs.
The older build delivered only part of the payload, so its CPU and RSS cover less work.

| N | Relay | MB/s | Relay CPU (s) | Peak RSS (MiB) | Frames delivered |
|---:|---|---:|---:|---:|---:|
| 32 | boq `16a4671` | 530.6 | 0.948 | 289.6 | 74,609/153,600 |
| 32 | boq `a04a748` | 879.5 | 1.146 | 54.3 | 153,600/153,600 |
| 32 | moq-relay `e19ea321` | 765.1 | 1.340 | 89.0 | 153,600/153,600 |
| 64 | boq `16a4671` | 506.0 | 0.784 | 406.3 | 56,539/153,600 |
| 64 | boq `a04a748` | 813.5 | 1.252 | 44.0 | 153,600/153,600 |
| 64 | moq-relay `e19ea321` | 809.5 | 1.302 | 71.6 | 153,600/153,600 |

**Reproducing.** Build the [Blood benchmark clients](bench/boq_bench) with `blood build --release bench/boq_bench`.
Use `a04a748` and pass `--version lite-07` to the Blood relay and clients. Start the relay, then run `subscribe`
once per subscriber before starting `publish` with the workload above. The R paths also require the Rust benchmark clients.
