# boq

`boq` is [MoQ](https://moq.dev) in pure [Blood](https://github.com/anomalyco/blood): a relay, a client library and a
command line tool for publishing and subscribing to live tracks over raw QUIC. It prefers `moq-lite-07` by default and
automatically falls back to `moq-lite-04`. The relay bridges 07 ↔ 04 without copying frame payloads. Both versions
are tested against [moq-dev/moq](https://github.com/moq-dev/moq).

It's experimental, and the TLS and QUIC underneath are unaudited. Don't use it in production.
WebTransport and relay authorization are unsupported. Anyone who can reach a `boq` relay can publish and subscribe.

## Setup

You need Blood 0.0.26, Clang 16 or later, and Git. Blood fetches both QUIC packages directly from
[deepso7/bquic v0.3.0](https://github.com/deepso7/bquic/releases/tag/v0.3.0) using the commit pinned in `package.lock`.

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

All results below were measured on `mito` with `boq` at `b991221` over `moq-lite-04`. Lite-07 has yet to be benchmarked.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/benchmarks-mito-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/benchmarks-mito-light.png">
  <img alt="boq vs moq-relay Linux benchmarks (6-run average)" src="docs/benchmarks-mito-light.png">
</picture>

With identical Rust clients, `boq` used less relay CPU time and peak RSS in every lossless comparison.
At the same paced fanout, it used **43–56% less CPU time** and **about 44% less peak RSS**.
With eight subscribers and no pacing, `boq` delivered **752 MB/s** versus **1,297 MB/s** for `moq-relay`,
using **30% less CPU time** and **35% less peak RSS**.

`boq relay` currently runs on one thread via `bquic.io.listen`. `moq-relay` uses multithreaded Tokio across all eight vCPUs.

### Setup and footprint

All processes ran on `mito`, an AWS EC2 `c8i-flex.2xlarge` (Intel Xeon 6975P-C, 8 vCPUs on 4 cores, 15 GiB RAM)
running Ubuntu 26.04.1 (Linux 7.0.0). Clients used `moq-lite-04` over raw QUIC on loopback (`127.0.0.1`).

| Relay | Release build | Binary | Idle threads | Idle peak RSS (3-start mean) |
|---|---|---:|---:|---:|
| `boq` | `b991221`, Blood 0.0.26, `bquic` v0.3.0 | 2.95 MiB | 1 | 4.29 MiB |
| `moq-relay` 0.22.7 | `moq-dev/moq` at `e19ea321`, Rust 1.98.1 | 35.30 MiB | 20 | 17.12 MiB |

Paths read **publisher → relay → subscriber**. Comparing R→B→R with R→R→R changes only the relay.
B→B→B measures the full pure-Blood stack, including both clients.

Each workload configuration ran in six interleaved rounds. Tables show **six-run arithmetic means**. Every subscriber
received every frame in **6/6 runs** for every row below. The large-keyframe exception is reported separately.
MB/s is aggregate payload throughput across N subscribers. One-way latency averages each subscriber's per-run
percentiles. GNU `time -v` measured relay CPU (user + system) and peak RSS (KiB ÷ 1,024).

### Paced fanout (Cp)

The publisher sent 960 × 32 KiB frames, one every 4 ms.

| N | Path | MB/s | Relay CPU (s) | Peak RSS (MiB) | p50 (µs) | p99 (µs) |
|---:|---|---:|---:|---:|---:|---:|
| 1 | R→B→R | 8.20 | 0.140 | 34.9 | 421 | 750 |
| 1 | R→R→R | 8.20 | 0.245 | 62.5 | 470 | 853 |
| 4 | R→B→R | 32.81 | 0.270 | 35.1 | 466 | 780 |
| 4 | R→R→R | 32.81 | 0.618 | 62.9 | 487 | 886 |
| 8 | R→B→R | 65.62 | 0.428 | 35.6 | 573 | 941 |
| 8 | R→R→R | 65.62 | 0.950 | 63.7 | 542 | 941 |

### Real-time latency and group churn

D sent 300 × 4 KiB frames at 200 fps. E sent 500 groups of one 1 KiB frame each, unpaced or 1 ms apart.
Both used one subscriber. GNU `time` reports CPU in 10 ms increments, so short runs give coarse estimates.

| Workload | Path | p50 (µs) | p99 (µs) | MB/s | Relay CPU (ms) | Peak RSS (MiB) |
|---|---|---:|---:|---:|---:|---:|
| D · 200 fps | R→B→R | 332 | 702 | 0.82 | 22 | 5.5 |
| D · 200 fps | R→R→R | 393 | 824 | 0.82 | 55 | 29.1 |
| D · 200 fps | B→B→B | 213 | 507 | 0.82 | 22 | 5.8 |
| E · unpaced | R→B→R | 7,285 | 13,272 | 51.29 | 0 | 5.5 |
| E · unpaced | R→R→R | 17,141 | 21,559 | 29.83 | 25 | 32.6 |
| E · unpaced | B→B→B | 56 | 813 | 82.93 | 0 | 5.2 |
| E · 1 ms | R→B→R | 303 | 549 | 1.03 | 23 | 4.8 |
| E · 1 ms | R→R→R | 382 | 1,322 | 1.03 | 77 | 29.5 |
| E · 1 ms | B→B→B | 104 | 328 | 1.03 | 23 | 5.0 |

For 1 ms churn, the `moq-relay` p99 mean (1,322.48 µs) includes one **4,686 µs** outlier.
The other five runs ranged from 619 to 681 µs. The full Blood stack (B→B→B) averaged **104 µs p50**
at 1 ms intervals and **82.9 MB/s** unpaced. A reported 0 ms means CPU time fell below the timer’s resolution.

### Unpaced throughput

A sent 100 MiB in 1,600 × 64 KiB frames. C used the same 30 MiB as Cp without pacing.

| Workload | N | Path | MB/s | Relay CPU (s) | Peak RSS (MiB) |
|---|---:|---|---:|---:|---:|
| A · bulk | 1 | R→B→R | 425 | 0.243 | 65.8 |
| A · bulk | 1 | R→R→R | 533 | 0.347 | 150.1 |
| A · bulk | 1 | B→B→B | 462 | 0.193 | 49.0 |
| C · fanout | 1 | R→B→R | 348 | 0.083 | 46.6 |
| C · fanout | 1 | R→R→R | 472 | 0.120 | 67.8 |
| C · fanout | 1 | B→B→B | 417 | 0.058 | 35.5 |
| C · fanout | 4 | R→B→R | 640 | 0.190 | 44.9 |
| C · fanout | 4 | R→R→R | 1,141 | 0.275 | 70.3 |
| C · fanout | 4 | B→B→B | 779 | 0.158 | 35.9 |
| C · fanout | 8 | R→B→R | 752 | 0.337 | 47.1 |
| C · fanout | 8 | R→R→R | 1,297 | 0.483 | 72.5 |
| C · fanout | 8 | B→B→B | 815 | 0.305 | 60.6 |

With eight subscribers, R→B→R rose from 309 MB/s on `74e1527` to **752 MB/s** with `bquic` v0.3.0
and event batching on `b991221`. The full Blood stack reached **815 MB/s**.

### Large keyframes (B)

With 64 × 512 KiB keyframes (32 MiB), both relays dropped frames in some rounds. The Rust subscriber
reported `evicted` groups. Across all six rounds, `moq-relay` (R→R→R) completed **4/6 runs** and delivered
**375/384 frames (97.7%)**. `boq` (R→B→R) completed **2/6 runs** and delivered **357/384 frames (93.0%)**.
B→B→B completed **6/6 runs** with **100% delivery** at **415 MB/s**.

**Reproducing.** Build the [Blood benchmark clients](bench/boq_bench) with `blood build --release bench/boq_bench`.
Start the relay, then run `subscribe` once per subscriber before starting `publish` with the workload above. Use `b991221` to reproduce these Lite-04 results.
The R paths also require the Rust benchmark clients.
