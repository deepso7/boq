# boq

`boq` is [MoQ](https://moq.dev) in pure [Blood](https://github.com/anomalyco/blood): a relay, a client library and a
command line tool for publishing and subscribing to live tracks over QUIC. It speaks `moq-lite-04` and is tested
against [moq-dev/moq](https://github.com/moq-dev/moq).

It's experimental, and the TLS and QUIC underneath are unaudited. Don't use it in production.
There is no WebTransport, no other MoQ version, and no authorization: anyone who can reach a relay can publish and
subscribe.

## Setup

You need Blood 0.0.26, Clang 16 or later, and Git. Blood fetches both QUIC packages directly from
[deepso7/bquic v0.2.1](https://github.com/deepso7/bquic/releases/tag/v0.2.1) using the commit pinned in `package.lock`.

```sh
blood pkg fetch
blood check
blood lint
blood test
blood build apps/boq -o ./boq
```

`blood test` runs 155 tests, some of them over real QUIC on localhost. `blood lint` has no findings.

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

## Interoperability

`./scripts/interop.sh` runs upstream's `moq-relay` and `clock` example against `boq` over QUIC on localhost. It passes
with moq-dev/moq at `e19ea321f7d3f9d7fd9e0c72922f04c0d3fbc1a3`:

| | Publisher | Relay | Subscriber | Result |
|---|---|---|---|---|
| 1 | upstream | upstream | `boq subscribe` | pass |
| 2 | `boq publish` | upstream | upstream | pass |
| 3 | upstream | `boq relay` | upstream | pass |
| 4 | `boq publish` | `boq relay` | `boq subscribe` | pass |
| 5a | upstream | upstream | `boq announced` | pass |
| 5b | upstream | `boq relay` | `boq announced` | pass |

Each cell has a broadcast of its own, and its ticks must be in order and from the time of the run. The script also checks
that `boq relay` stops cleanly on SIGTERM.

Binaries and certificates are kept in `/tmp/boq-interop` (`BOQ_INTEROP_DIR`). The first run builds upstream with Cargo,
from `.repos/moq`, `MOQ_REPO` or a fresh clone. `KEEP_LOGS=1` keeps the logs of a run that passes.

## Benchmarks (`boq` vs `moq-relay`)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/benchmarks-mito-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/benchmarks-mito-light.png">
  <img alt="boq vs moq-relay Linux benchmarks (6-run average)" src="docs/benchmarks-mito-light.png">
</picture>

With identical Rust clients, `boq relay` sustained the same paced fanout with **43–59% less relay CPU time**
and **about half the peak RSS**. Unpaced, `moq-relay` delivered more throughput, especially at eight subscribers.
`boq relay` currently runs on one thread via `bquic.io.listen`. `moq-relay` uses multithreaded Tokio across all eight vCPUs.

### Setup and footprint

All processes ran on `mito`, an AWS EC2 `c8i-flex.2xlarge` (Intel Xeon 6975P-C, 8 vCPUs on 4 cores, 15 GiB RAM)
running Ubuntu 26.04.1 (Linux 7.0.0). Clients used `moq-lite-04` over raw QUIC on loopback (`127.0.0.1`).

| Relay | Release build | Binary | Idle threads | Idle peak RSS (3-start mean) |
|---|---|---:|---:|---:|
| `boq` | `74e1527`, Blood 0.0.26, `bquic` v0.2.1 | 2.88 MiB | 1 | 4.13 MiB |
| `moq-relay` 0.22.7 | `moq-dev/moq` at `e19ea321`, Rust 1.98.1 | 35.30 MiB | 20 | 17.14 MiB |

Paths read **publisher → relay → subscriber**. Comparing R→B→R with R→R→R changes only the relay.
B→B→B measures the full pure-Blood stack, including both clients.

Each configuration ran in six interleaved rounds. Tables show **six-run arithmetic means**. Every subscriber
received every frame in **6/6 runs** for every row below. The large-keyframe exception is reported separately.
MB/s is aggregate payload throughput across N subscribers. One-way latency averages each subscriber's per-run
percentiles. GNU `time -v` measured relay CPU (user + system) and peak RSS (KiB ÷ 1,024).

### Paced fanout (Cp)

The publisher sent 960 × 32 KiB frames, one every 4 ms.

| N | Path | MB/s | Relay CPU (s) | Peak RSS (MiB) | p50 (µs) | p99 (µs) |
|---:|---|---:|---:|---:|---:|---:|
| 1 | R→B→R | 8.20 | 0.170 | 29.8 | 476 | 819 |
| 1 | R→R→R | 8.20 | 0.297 | 60.5 | 547 | 886 |
| 4 | R→B→R | 32.81 | 0.302 | 30.2 | 517 | 828 |
| 4 | R→R→R | 32.81 | 0.672 | 60.5 | 542 | 920 |
| 8 | R→B→R | 65.62 | 0.492 | 31.3 | 654 | 1,171 |
| 8 | R→R→R | 65.60 | 1.190 | 60.7 | 633 | 1,355 |

### Real-time latency and group churn

D sent 300 × 4 KiB frames at 200 fps. E sent 500 groups of one 1 KiB frame each, unpaced or 1 ms apart.
Both used one subscriber. GNU `time` reports CPU in 10 ms increments, so short runs give coarse estimates.

| Workload | Path | p50 (µs) | p99 (µs) | MB/s | Relay CPU (ms) | Peak RSS (MiB) |
|---|---|---:|---:|---:|---:|---:|
| D · 200 fps | R→B→R | 381 | 682 | 0.82 | 27 | 5.5 |
| D · 200 fps | R→R→R | 431 | 900 | 0.82 | 65 | 29.2 |
| D · 200 fps | B→B→B | 220 | 355 | 0.82 | 30 | 5.7 |
| E · unpaced | R→B→R | 8,239 | 13,417 | 50.92 | 3 | 5.2 |
| E · unpaced | R→R→R | 17,254 | 21,676 | 28.95 | 28 | 32.4 |
| E · unpaced | B→B→B | 67 | 2,598 | 48.35 | 2 | 5.4 |
| E · 1 ms | R→B→R | 400 | 912 | 1.03 | 28 | 4.8 |
| E · 1 ms | R→R→R | 524 | 748 | 1.03 | 102 | 29.5 |
| E · 1 ms | B→B→B | 150 | 281 | 1.03 | 35 | 5.0 |

### Unpaced throughput

A sent 100 MiB in 1,600 × 64 KiB frames. C used the same 30 MiB as Cp without pacing.

| Workload | N | Path | MB/s | Relay CPU (s) | Peak RSS (MiB) |
|---|---:|---|---:|---:|---:|
| A · bulk | 1 | R→B→R | 365 | 0.280 | 64.7 |
| A · bulk | 1 | R→R→R | 533 | 0.358 | 150.1 |
| A · bulk | 1 | B→B→B | 351 | 0.215 | 46.5 |
| C · fanout | 1 | R→B→R | 329 | 0.092 | 46.2 |
| C · fanout | 1 | R→R→R | 446 | 0.128 | 68.3 |
| C · fanout | 1 | B→B→B | 287 | 0.072 | 31.8 |
| C · fanout | 4 | R→B→R | 548 | 0.225 | 47.5 |
| C · fanout | 4 | R→R→R | 1,066 | 0.287 | 71.3 |
| C · fanout | 4 | B→B→B | 782 | 0.147 | 32.1 |
| C · fanout | 8 | R→B→R | 309 | 0.822 | 70.5 |
| C · fanout | 8 | R→R→R | 1,172 | 0.482 | 73.2 |
| C · fanout | 8 | B→B→B | 558 | 0.450 | 44.3 |

### Large keyframes (B)

With 64 × 512 KiB keyframes, R→R→R averaged **538 MB/s** (6/6 complete) and B→B→B **324 MB/s** (6/6).
**R→B→R completed only 2/6 runs**, delivering 271 of 384 frames (70.6%) across all six. It averaged
**445 MB/s on the two complete runs only**. The payload alone filled the default 32 MiB `max_track_bytes`
budget. Frame metadata pushed the track over the limit, and the relay evicted groups before delivery.

**Reproducing.** Build the [Blood benchmark clients](bench/boq_bench) with `blood build --release bench/boq_bench`.
Start the relay, then run `subscribe` once per subscriber before starting `publish` with the workload above.
The R paths also require the Rust benchmark clients.
