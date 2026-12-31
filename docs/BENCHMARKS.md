# Relay benchmarks (`boq` vs `moq-relay`)

Loopback benchmarks comparing `boq` and `moq-relay` over `moq-lite-07` on raw QUIC. See
[bench/FANOUT.md](../bench/FANOUT.md) for in-memory publisher/reader fanout benchmarks against MoQ's Rattle
implementation.

## Environment and footprint

All runs used an AWS EC2 `c8i-flex.2xlarge` (Intel Xeon 6975P-C, 8 vCPUs on 4 cores, 15 GiB RAM) running
Ubuntu 26.04.1 (Linux 7.0.0) over `127.0.0.1`. `boq relay` runs single-threaded via `bquic.io.listen`;
`moq-relay` uses multithreaded Tokio across all 8 vCPUs.

| Relay | Build | Binary | Idle threads | Idle peak RSS (3-start mean) |
|---|---|---:|---:|---:|
| `boq` | `a04a748`, Blood 0.0.28, `bquic` v0.4.1 | 3.25 MiB | 1 | 4.51 MiB |
| `moq-relay` 0.22.7 | `moq-dev/moq` at `e19ea321`, Rust 1.98.1 | 35.30 MiB | 20 | 16.06 MiB |

Paths read **publisher → relay → subscriber** (`R` = Rust client/relay, `B` = Blood client/relay). Comparing
`R→B→R` against `R→R→R` isolates the relay; `B→B→B` measures the full Blood stack.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="benchmarks-mito-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="benchmarks-mito-light.png">
  <img alt="boq vs moq-relay Linux benchmarks (5-run average)" src="benchmarks-mito-light.png">
</picture>

## Main suite (`a04a748` vs `moq-relay`, shared host)

Each table reports **5-run arithmetic means** with default CPU affinity, rotating paths each round with a fresh
relay per run. Other jobs shared the host (averaging ~6.6/8 vCPUs busy across the 230 unpinned runs), so small
differences are noisy (e.g. 8-subscriber unpaced throughput for `boq` ranged from 341 to 544 MB/s).

All 175 runs across the 35 current configurations delivered all 427,180 expected frames with zero relay crashes
or UDP buffer drops. Full per-run data (including `B→R→B`, paced `B→B→B`, and 55 interleaved runs of `16a4671`)
is in [benchmarks-mito.csv](benchmarks-mito.csv).

MB/s is total payload delivered across all `N` subscribers divided by the longest subscriber duration. Latency
is the mean across runs of each subscriber's one-way p50 and p99. Relay CPU (user + system) and peak RSS
(`KiB / 1024`) were measured with GNU `time -v`.

### Paced fanout (`Cp`: 960 × 32 KiB, 1 frame every 4 ms)

| N | Path | MB/s | Relay CPU (s) | Peak RSS (MiB) | p50 (µs) | p99 (µs) |
|---:|---|---:|---:|---:|---:|---:|
| 1 | R→B→R | 8.20 | 0.154 | 35.3 | 782 | 3,765 |
| 1 | R→R→R | 8.21 | 0.284 | 58.5 | 1,295 | 4,380 |
| 4 | R→B→R | 32.82 | 0.282 | 35.7 | 1,259 | 3,619 |
| 4 | R→R→R | 32.81 | 0.598 | 59.8 | 1,202 | 3,828 |
| 8 | R→B→R | 65.64 | 0.446 | 36.3 | 1,209 | 3,076 |
| 8 | R→R→R | 65.63 | 0.960 | 61.1 | 1,239 | 3,701 |

### Real-time latency and group churn (`D`, `E`, 1 subscriber)

`D`: 300 × 4 KiB at 200 fps. `E`: 500 single-frame 1 KiB groups, unpaced or 1 ms apart. GNU `time` reports CPU
at 10 ms granularity (`0 ms` means below timer resolution).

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

### Unpaced throughput (`A`: 1,600 × 64 KiB = 100 MiB; `C`: 960 × 32 KiB = 30 MiB)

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

### Large keyframes (`B`: 64 × 512 KiB = 32 MiB, unpaced)

| Path | Complete runs | Frames delivered | MB/s | Relay CPU (s) | Peak RSS (MiB) |
|---|---:|---:|---:|---:|---:|
| R→B→R | 5/5 | 320/320 | 235 | 0.106 | 52.6 |
| R→R→R | 5/5 | 320/320 | 281 | 0.122 | 63.1 |
| B→B→B | 5/5 | 320/320 | 238 | 0.092 | 46.4 |

### Single-core fanout (`F`: 960 MiB aggregate payload)

Relay pinned to vCPU 3; Rust clients on vCPUs 0–2 and 4–6. Publisher sent unpaced 32 KiB frames in groups of 16
(60 groups at `N=32`, 30 groups at `N=64`). 5-run means; frame counts are totals across all 5 runs (`16a4671`
dropped frames, so its CPU/RSS reflect less work).

| N | Relay | MB/s | Relay CPU (s) | Peak RSS (MiB) | Frames delivered |
|---:|---|---:|---:|---:|---:|
| 32 | boq `16a4671` | 530.6 | 0.948 | 289.6 | 74,609/153,600 |
| 32 | boq `a04a748` | 879.5 | 1.146 | 54.3 | 153,600/153,600 |
| 32 | moq-relay `e19ea321` | 765.1 | 1.340 | 89.0 | 153,600/153,600 |
| 64 | boq `16a4671` | 506.0 | 0.784 | 406.3 | 56,539/153,600 |
| 64 | boq `a04a748` | 813.5 | 1.252 | 44.0 | 153,600/153,600 |
| 64 | moq-relay `e19ea321` | 809.5 | 1.302 | 71.6 | 153,600/153,600 |

## Follow-up: history trimming (`f8794c6` vs `a04a748`, quiet host)

Ten alternating unpaced runs per build on a quiet host with identical Rust clients (`N=1`, default affinity; all
52,480 frames delivered across 60 runs). Per-run data in [benchmarks-f8794c6.csv](benchmarks-f8794c6.csv).

| Workload | MB/s (`a04a748`) | MB/s (`f8794c6`) | Peak RSS (`a04a748`) | Peak RSS (`f8794c6`) |
|---|---:|---:|---:|---:|
| Bulk (100 MiB) | 399.0 | 416.6 | 80.4 MiB | 49.6 MiB |
| Large keyframes (512 KiB) | 374.0 | 387.4 | 52.3 MiB | 53.3 MiB |
| Fanout (1 reader) | 335.7 | 349.6 | 44.7 MiB | 43.3 MiB |

In a separate 3-run single-core fanout check, both builds delivered 100% of frames at 8, 32, and 64 subscribers
(medians: 932 → 951, 938 → 926, and 898 → 860 MB/s).

## Reproducing

Build the Blood benchmark clients from [bench/boq_bench](../bench/boq_bench):

```sh
blood build --release apps/boq -o ./boq
blood build --release bench/boq_bench -o ./boq_bench
```

Start `./boq relay --version lite-07 ...`, launch one `subscribe` client per subscriber, then run `publish` with
the workload parameters above. The `R` paths also require Rust clients built against `moq-dev/moq` at `e19ea321`.
