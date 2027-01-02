# boq

`boq` is [MoQ](https://moq.dev) in pure [Blood](https://github.com/anomalyco/blood): a relay, a client library, and a
command line tool for publishing and subscribing to live tracks over raw QUIC. It prefers `moq-lite-07` and falls back
to `moq-lite-04`, bridging 07 ↔ 04 without copying frame payloads. Both versions are tested against
[moq-dev/moq](https://github.com/moq-dev/moq).

It's experimental, and the TLS and QUIC underneath are unaudited. Don't use it in production. WebTransport and relay
authorization are not implemented; anyone who can reach a relay can publish and subscribe.

## Setup

You need Blood 0.0.28, Clang 16 or later, and Git. QUIC comes from
[bquic v0.4.1](https://github.com/deepso7/bquic/releases/tag/v0.4.1), pinned in `package.lock`.

```sh
blood pkg fetch
blood check
blood lint
blood test
blood build apps/boq -o ./boq
```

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
boq relay     --listen <ip:port> --cert <pem> --key <pem> [--workers <n>] [--hop-id <id>]
boq publish   <addr> <broadcast> <track> [--ca <pem>] [--sni <name>] [--count <n>] [--clock | --group-every <n>]
boq subscribe <addr> <broadcast> <track> [--ca <pem>] [--sni <name>] [--count <n>] [--clock]
boq announced <addr> [prefix]            [--ca <pem>] [--sni <name>] [--count <n>]
```

- Every command takes `--version auto|lite-07|lite-04` (`auto` negotiates 07 or 04 via ALPN).
- `publish`, `subscribe`, and `announced` take `--path <path>` and `--token <token>` for Lite-07 session setup.
- `<addr>` is `ip:port`, `[ipv6]:port`, or `host:port`. `--sni` defaults to the host (or `localhost` for an IP), and
  `--ca` replaces the system trust store.
- `relay` prints `listening <addr>` to stderr once ready. Port `0` picks a free port.
- `--workers <n>` accepts `1` to `32` relay workers (default `1`, using the single-task path with no extra worker
  thread). Only Linux distributes clients across multiple workers on a shared UDP port. Other systems (and Linux setups
  that cannot share the port) print a notice to stderr and fall back to `1` worker. See
  [docs/MULTICORE.md](docs/MULTICORE.md) for memory, flow skew, limitations, and library usage.
- `publish` sends each stdin line as a frame, starting a new group every `--group-every` lines (default 10). With
  `--clock`, it emits UTC time each second in upstream's `clock` format.
- `subscribe` prints each frame on its own line (`--clock` prepends each group's first frame).
- `announced` prints `+ <path>` when a broadcast starts and `- <path>` when it ends.
- `--count` stops after N ticks, lines, or announcements. SIGINT and SIGTERM shut down cleanly. Exit status is 0 on
  success, 1 on failure, and 2 for bad arguments.

```sh
tail -f app.log | ./boq publish relay.example.com:4443 logs/app lines
./boq subscribe relay.example.com:4443 logs/app lines
./boq announced relay.example.com:4443 logs
```

## Architecture

| Package | What it does |
|---|---|
| `pkg/boq` | The protocol without I/O: paths, codecs, sessions, the `Origin` group store, and the `Node` router/scheduler. Needs no capabilities and is tested over an in-memory link. |
| `pkg/boq/io` | Connects a `Node` to bquic. `Relay` and `Client` are single-task event loops driven with `step`. `RelayWorkers` runs a multi-worker relay over an in-process bridge. |
| `apps/boq` | The command line tool, using only the public API of the other two. |
| `bench/boq_bench` | Loopback publisher and subscriber for throughput and latency benchmarks. |

A relay subscribes to a track once per worker regardless of local subscriber count, and only while at least one
subscriber (or peer worker) is active. New subscribers join at the latest group; slow ones drop old groups to stay
live. With `--workers > 1` on Linux, each worker runs an independent `Node` and `Origin` cache and exchanges
announcements, subscriptions, and groups with the others over an in-process `moq-lite-07` bridge while appearing to
peers as a single relay hop. See [docs/MULTICORE.md](docs/MULTICORE.md). Flow-control and cache knobs live on
`NodeConfig` in `pkg/boq/node.blood`.

## Interoperability

`./scripts/interop.sh` runs upstream's `moq-relay` and `clock` example against `boq` over QUIC on localhost
(`moq-dev/moq` at `e19ea321f7d3f9d7fd9e0c72922f04c0d3fbc1a3`):

| Cell | Publisher | Relay | Reader | Versions |
|---|---|---|---|---|
| 1 | upstream | upstream | `boq subscribe` | 07 → 07, 04 → 04 |
| 2 | `boq publish` | upstream | upstream | 07 → 07, 04 → 04 |
| 3 | upstream | `boq relay` | upstream | 07 → 07, 04 → 04 |
| 4 | `boq publish` | `boq relay` | `boq subscribe` | 07 → 07, 04 → 04 |
| 5a | upstream | upstream | `boq announced` | 07 → 07, 04 → 04 |
| 5b | upstream | `boq relay` | `boq announced` | 07 → 07, 04 → 04 |
| 6 | upstream | `boq relay` | `boq subscribe` | 07 → 04 |
| 7 | `boq publish` | `boq relay` | upstream | 04 → 07 |

The first run builds upstream with Cargo (from `.repos/moq`, `MOQ_REPO`, or a fresh clone) and caches binaries and
certificates in `/tmp/boq-interop` (`BOQ_INTEROP_DIR`). Set `BOQ_RELAY_WORKERS=<n>` to test `boq relay --workers <n>`
and `KEEP_LOGS=1` to keep logs on pass.

## Benchmarks

### Historical single-threaded suite (`a04a748`, Rust clients)

Single-threaded `boq relay` compared against 8-vCPU `moq-relay` 0.22.7 over `moq-lite-07` loopback on Linux
(`c8i-flex.2xlarge`) with identical Rust clients:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/benchmarks-mito-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/benchmarks-mito-light.png">
  <img alt="boq vs moq-relay Linux benchmarks (5-run average)" src="docs/benchmarks-mito-light.png">
</picture>

With paced fanout (1–8 subscribers), `boq` used 46–54% less relay CPU time and ~40% less peak RSS than `moq-relay`
(3.25 MiB release binary and 4.5 MiB idle RSS on 1 thread vs 35.3 MiB and 16.1 MiB on 20 threads). Unpaced across 8
subscribers, single-threaded `boq` delivered 455 MB/s vs 580 MB/s for 8-vCPU `moq-relay` with 25% less CPU and 43%
less RSS; pinned to one core at 32–64 subscribers, `boq` delivered 814–880 MB/s vs 765–810 MB/s.

### Multi-worker suite (`eae2764`, `boq-bench` clients)

A separate 105-trial, 3-round pinned confirmation on Linux (`c8i-flex.2xlarge`, 4 cores / 8 SMT threads, `moq-lite-07`
loopback) compares `boq` (`eae2764`, `--workers 1/2/4`) against pre-PR single-worker `boq` (`4f65d6f`) and `moq-relay`
(`e19ea321`) using shared `boq-bench` clients. Both 4-worker `boq` and `moq-relay` ran on the same 2 cores / 4 SMT
threads:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/benchmarks-multicore-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/benchmarks-multicore-light.png">
  <img alt="boq multi-worker (eae2764) vs moq-relay Linux benchmarks: 1/2/4-worker T32 and T64 throughput, 4-worker vs Rust paced p99 latency, unpaced p99 tradeoff, and peak RSS (3-round arithmetic means)" src="docs/benchmarks-multicore-light.png">
</picture>

Table shows 3-round arithmetic means (decimal MB/s / peak RSS in MiB):

| Unpaced fanout | Pre-PR (`base`) | 1 worker | 2 workers | 4 workers | Rust (`moq-relay`) |
|---|---:|---:|---:|---:|---:|
| 32 subscribers (`T32`) | 901.7 / 46.3 | 965.7 / 45.9 | 1,613.7 / 50.0 | 1,964.3 / 68.5 | 1,924.9 / 82.0 |
| 64 subscribers (`T64`) | 902.4 / 40.4 | 920.3 / 40.4 | 1,564.8 / 47.9 | 1,948.6 / 70.4 | 2,123.2 / 64.3 |

On paced workloads, 4-worker `boq` had lower p99 latency and RSS than `moq-relay` on `H64` (5.38 vs 10.03 ms; 44.1 vs
63.7 MiB), `L64` (2.06 vs 3.23 ms; 20.5 vs 46.0 MiB), and `P8x4` (1.69 vs 2.27 ms; 151.8 vs 237.2 MiB). On 512 KiB
keyframes (`K32`), `moq-relay` had lower p99 latency (13.97 vs 14.85 ms) while 4-worker `boq` had lower mean peak RSS
(46.6 vs 54.6 MiB); `moq-relay` also had much lower unpaced tail latency on `T32` (26.21 vs 158.81 ms) and `T64`
(39.43 vs 182.43 ms).

Caveats: the host was not isolated (**27/105** noisy trials retained), **2/105** trials failed in unpaced `T8` (one
2-worker and one `moq-relay` run lost frames), and higher worker counts used more relay CPU per byte. In a separate,
noisier 327-trial suite (**121/327** noisy, **32/327** failed), unpaced 8-publisher overload (`M8x4`) lost frames on
both single- and multi-worker `boq`—neither mode claims lossless delivery under overload.

Full tables, methodology, failure breakdowns, and per-trial CSV data are in [docs/BENCHMARKS.md](docs/BENCHMARKS.md)
(operational guidance in [docs/MULTICORE.md](docs/MULTICORE.md)). In-memory fanout benchmarks against MoQ's Rattle
implementation are in [bench/FANOUT.md](bench/FANOUT.md).
