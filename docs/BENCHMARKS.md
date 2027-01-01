# Relay benchmarks (`boq` vs `moq-relay`)

Loopback benchmarks comparing `boq` and `moq-relay` over `moq-lite-07` on raw QUIC. See
[bench/FANOUT.md](../bench/FANOUT.md) for in-memory publisher/reader fanout benchmarks against MoQ's Rattle
implementation.

## Historical single-threaded suite (`a04a748` vs `moq-relay`, Rust clients)

### Environment and footprint

All runs in this historical suite used an AWS EC2 `c8i-flex.2xlarge` (Intel Xeon 6975P-C, 8 vCPUs on 4 cores, 15 GiB RAM) running
Ubuntu 26.04.1 (Linux 7.0.0) over `127.0.0.1`. `boq relay` ran single-threaded via `bquic.io.listen`;
`moq-relay` used multithreaded Tokio across all 8 vCPUs.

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

### Main suite (`a04a748` vs `moq-relay`, shared host)

Each table reports **5-run arithmetic means** with default CPU affinity, rotating paths each round with a fresh
relay per run. Other jobs shared the host (averaging ~6.6/8 vCPUs busy across the 230 unpinned runs), so small
differences are noisy (e.g. 8-subscriber unpaced throughput for `boq` ranged from 341 to 544 MB/s).

All 175 runs across the 35 current configurations delivered all 427,180 expected frames with zero relay crashes
or UDP buffer drops. Full per-run data (including `B→R→B`, paced `B→B→B`, and 55 interleaved runs of `16a4671`)
is in [benchmarks-mito.csv](benchmarks-mito.csv).

MB/s is total payload delivered across all `N` subscribers divided by the longest subscriber duration. Latency
is the mean across runs of each subscriber's one-way p50 and p99. Relay CPU (user + system) and peak RSS
(`KiB / 1024`) were measured with GNU `time -v`.

#### Paced fanout (`Cp`: 960 × 32 KiB, 1 frame every 4 ms)

| N | Path | MB/s | Relay CPU (s) | Peak RSS (MiB) | p50 (µs) | p99 (µs) |
|---:|---|---:|---:|---:|---:|---:|
| 1 | R→B→R | 8.20 | 0.154 | 35.3 | 782 | 3,765 |
| 1 | R→R→R | 8.21 | 0.284 | 58.5 | 1,295 | 4,380 |
| 4 | R→B→R | 32.82 | 0.282 | 35.7 | 1,259 | 3,619 |
| 4 | R→R→R | 32.81 | 0.598 | 59.8 | 1,202 | 3,828 |
| 8 | R→B→R | 65.64 | 0.446 | 36.3 | 1,209 | 3,076 |
| 8 | R→R→R | 65.63 | 0.960 | 61.1 | 1,239 | 3,701 |

#### Real-time latency and group churn (`D`, `E`, 1 subscriber)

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

#### Unpaced throughput (`A`: 1,600 × 64 KiB = 100 MiB; `C`: 960 × 32 KiB = 30 MiB)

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

#### Large keyframes (`B`: 64 × 512 KiB = 32 MiB, unpaced)

| Path | Complete runs | Frames delivered | MB/s | Relay CPU (s) | Peak RSS (MiB) |
|---|---:|---:|---:|---:|---:|
| R→B→R | 5/5 | 320/320 | 235 | 0.106 | 52.6 |
| R→R→R | 5/5 | 320/320 | 281 | 0.122 | 63.1 |
| B→B→B | 5/5 | 320/320 | 238 | 0.092 | 46.4 |

#### Single-core fanout (`F`: 960 MiB aggregate payload)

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

### Follow-up: history trimming (`f8794c6` vs `a04a748`, quiet host)

Ten alternating unpaced runs per build on a quiet host with identical Rust clients (`N=1`, default affinity; all
52,480 frames delivered across 60 runs). Per-run data in [benchmarks-f8794c6.csv](benchmarks-f8794c6.csv).

| Workload | MB/s (`a04a748`) | MB/s (`f8794c6`) | Peak RSS (`a04a748`) | Peak RSS (`f8794c6`) |
|---|---:|---:|---:|---:|
| Bulk (100 MiB) | 399.0 | 416.6 | 80.4 MiB | 49.6 MiB |
| Large keyframes (512 KiB) | 374.0 | 387.4 | 52.3 MiB | 53.3 MiB |
| Fanout (1 reader) | 335.7 | 349.6 | 44.7 MiB | 43.3 MiB |

In a separate 3-run single-core fanout check, both builds delivered 100% of frames at 8, 32, and 64 subscribers
(medians: 932 → 951, 938 → 926, and 898 → 860 MB/s).

## Multi-worker suite (`eae2764` vs pre-PR `4f65d6f` and `moq-relay`)

This suite is separate from the historical single-threaded Rust-client runs above. It ran on `mito` (`c8i-flex.2xlarge`,
4 physical cores / 8 SMT threads where CPU `N` and `N+4` are siblings) over `127.0.0.1` (`moq-lite-07`) using the same
`boq-bench` client (`base-4f65d6f --version lite-07`) for every relay. `moq-relay` (`e19ea321`, `--web-ws=false`) was
tested alongside pre-PR single-worker `boq` (`4f65d6f`, `base`) and final multi-worker `boq` (`eae2764`,
`mc1`/`mc2`/`mc4`/`mc8`). Per-trial data for all 432 trials across both runs is in
[multicore-results.csv](multicore-results.csv).

### Methodology, placements, and units

- **Execution:** Fresh relay per trial, one trial at a time, variant order rotated and reversed between rounds. Every
  trial is retained—noisy trials are flagged, never dropped or rerun.
- **CPU affinity:**
  - `c1`: relay on `cpu 3` (sibling `7` idle); clients on cores 0–1 (`cpus 0,1,4,5`).
  - `c2`: relay on `cpus 2,3` (siblings `6,7` idle); clients on `cpus 0,1,4,5`.
  - `c4`: relay on `cpus 2,3,6,7` (2 physical cores / 4 SMT threads); clients on `cpus 0,1,4,5`. Both `mc4@c4` and
    `rust@c4` share this exact affinity.
  - `all`: unpinned across all 8 vCPUs (relay and clients compete; used for `mc8@all` and unpinned runs in the broader
    suite).
- **Units:** `MB/s` is decimal megabytes per second (`total_delivered_bytes / 1000 / max_healthy_reader_elapsed_ms`).
  Peak RSS is `VmHWM / 1024` (MiB). Latency `p50` and `p99` are in milliseconds: the 3-round arithmetic mean of each
  trial's median across healthy subscribers. `ns/B` is total relay thread CPU time (`schedstat`) divided by delivered
  bytes.
- **Noise flag:** A trial is marked noisy if host `steal > 0.05`, `stray > 0.3` (busy CPU on unassigned cores), or
  pre-trial idle wait `> 30 s`. Because `c4` assigns all 8 vCPUs between relay and clients, `stray` is only observable
  on `c1`/`c2`; neither run claims an isolated host.
- **Idle footprint (`full-0101-111910.json`):** `base@c1` 4.6 MiB (1 thread), `mc1@c1` 5.0 MiB (1 thread), `mc2@c2`
  5.4 MiB (4 threads), `mc4@c4` 5.7 MiB (6 threads), `mc8@all` 6.8 MiB (10 threads), vs `rust@c4` 15.2 MiB (12 threads)
  and `rust@all` 15.5 MiB (20 threads).

### Pinned 3-round confirmation (`full-0101-111910.json`, 105 trials)

Seven workloads (`T8`, `T32`, `T64`, `P8x4`, `L64`, `H64`, `K32`) × five variants (`base@c1`, `mc1@c1`, `mc2@c2`,
`mc4@c4`, `rust@c4`) × 3 rounds = **105 trials**. **27/105** trials were flagged noisy (`26` stray, `1` steal) and
retained. **2/105** trials failed, both in unpaced `T8`: `mc2@c2` round 2 (lost `4,224/30,720` frames) and `rust@c4`
round 1 (lost `921/30,720` frames). All other 103 trials delivered 100% of expected frames with zero UDP socket drops.

#### Unpaced bulk throughput and peak RSS (3-round arithmetic means)

`T8`: 8 subs, 240 × 16 × 32 KiB. `T32`: 32 subs, 60 × 16 × 32 KiB. `T64`: 64 subs, 30 × 16 × 32 KiB (30,720 frames /
~1.01 GB aggregate per trial).

| Workload | Variant | Pass | Mean MB/s | Range [min–max] | vs `base@c1` | Mean p99 (ms) | Mean RSS (MiB) | Mean ns/B |
|---|---|---:|---:|---|---:|---:|---:|---:|
| T8 | `base@c1` | 3/3 | 1,027.8 | 975.4–1,068.4 | 1.00× | 5.87 | 42.4 | 0.97 |
| T8 | `mc1@c1` | 3/3 | 1,066.5 | 1,060.4–1,073.0 | 1.04× | 5.38 | 41.2 | 0.93 |
| T8 | `mc2@c2` | 2/3 | 1,530.7 | 1,434.3–1,691.9 | 1.49× | 131.10 | 57.5 | 1.07 |
| T8 | `mc4@c4` | 3/3 | 1,591.6 | 1,434.9–1,680.7 | 1.55× | 4.97 | 51.5 | 1.50 |
| T8 | `rust@c4` | 2/3 | 1,413.4 | 1,130.3–1,580.3 | 1.38× | 97.16 | 212.0 | 1.70 |
| T32 | `base@c1` | 3/3 | 901.7 | 784.4–1,025.3 | 1.00× | 1,098.48 | 46.3 | 1.10 |
| T32 | `mc1@c1` | 3/3 | 965.7 | 909.2–1,006.4 | 1.07× | 1,016.22 | 45.9 | 1.04 |
| T32 | `mc2@c2` | 3/3 | 1,613.7 | 1,393.3–1,833.7 | 1.79× | 603.74 | 50.0 | 1.02 |
| T32 | `mc4@c4` | 3/3 | 1,964.3 | 1,909.7–2,018.1 | 2.18× | 158.81 | 68.5 | 1.38 |
| T32 | `rust@c4` | 3/3 | 1,924.9 | 1,802.9–1,995.0 | 2.13× | 26.21 | 82.0 | 1.42 |
| T64 | `base@c1` | 3/3 | 902.4 | 882.6–925.3 | 1.00× | 1,074.26 | 40.4 | 1.11 |
| T64 | `mc1@c1` | 3/3 | 920.3 | 903.9–936.6 | 1.02× | 1,052.02 | 40.4 | 1.09 |
| T64 | `mc2@c2` | 3/3 | 1,564.8 | 1,510.1–1,592.6 | 1.73× | 599.56 | 47.9 | 1.17 |
| T64 | `mc4@c4` | 3/3 | 1,948.6 | 1,818.0–2,069.5 | 2.16× | 182.43 | 70.4 | 1.46 |
| T64 | `rust@c4` | 3/3 | 2,123.2 | 1,976.2–2,262.0 | 2.35× | 39.43 | 64.3 | 1.42 |

#### Paced latency and peak RSS (3-round arithmetic means; all 60/60 paced trials passed delivery, including 12 noisy trials retained)

`P8x4`: 8 pubs × 4 subs, 50 × 16 × 32 KiB @ 2 ms (~525 MB/s). `L64`: 64 subs, 50 × 20 × 8 KiB @ 2 ms (~262 MB/s).
`H64`: 64 subs, 100 × 25 × 8 KiB @ 600 µs (~871 MB/s, near 1-worker limit). `K32`: 32 subs, 40 × 1 × 512 KiB @ 50 ms
(~344 MB/s).

| Workload | Variant | Mean p50 (ms) | Mean p99 (ms) | p99 [min–max] | Mean RSS (MiB) | Mean ns/B |
|---|---|---:|---:|---|---:|---:|
| P8x4 | `base@c1` | 0.45 | 1.96 | 1.74–2.26 | 79.8 | 1.37 |
| P8x4 | `mc1@c1` | 0.52 | 3.39 | 2.33–5.17 | 80.5 | 1.44 |
| P8x4 | `mc2@c2` | 0.34 | 2.14 | 1.43–2.63 | 89.6 | 1.71 |
| P8x4 | `mc4@c4` | 0.34 | 1.69 | 1.56–1.86 | 151.8 | 2.40 |
| P8x4 | `rust@c4` | 0.32 | 2.27 | 1.41–2.76 | 237.2 | 2.51 |
| L64 | `base@c1` | 0.64 | 2.54 | 1.95–3.31 | 18.4 | 1.86 |
| L64 | `mc1@c1` | 0.61 | 2.54 | 1.65–3.79 | 18.9 | 1.79 |
| L64 | `mc2@c2` | 0.59 | 2.12 | 1.96–2.20 | 18.9 | 2.08 |
| L64 | `mc4@c4` | 0.64 | 2.06 | 1.92–2.16 | 20.5 | 2.97 |
| L64 | `rust@c4` | 0.68 | 3.23 | 2.00–5.54 | 46.0 | 3.87 |
| H64 | `base@c1` | 1.63 | 11.20 | 9.52–14.56 | 41.2 | 1.14 |
| H64 | `mc1@c1` | 5.50 | 178.17 | 14.93–504.36 | 52.1 | 1.16 |
| H64 | `mc2@c2` | 1.92 | 43.53 | 9.79–104.92 | 52.4 | 1.57 |
| H64 | `mc4@c4` | 0.74 | 5.38 | 3.25–8.46 | 44.1 | 2.30 |
| H64 | `rust@c4` | 1.14 | 10.03 | 5.11–19.13 | 63.7 | 2.74 |
| K32 | `base@c1` | 16.82 | 24.37 | 21.65–26.52 | 37.0 | 1.02 |
| K32 | `mc1@c1` | 16.76 | 21.68 | 21.20–22.11 | 38.5 | 1.02 |
| K32 | `mc2@c2` | 10.61 | 16.91 | 14.59–19.97 | 45.2 | 1.06 |
| K32 | `mc4@c4` | 8.35 | 14.85 | 11.55–17.27 | 46.6 | 1.50 |
| K32 | `rust@c4` | 7.94 | 13.97 | 11.69–16.95 | 54.6 | 1.48 |

Notes on confirmation results:

- On `H64`, the high `mc1@c1` (504.4 ms in round 1) and `mc2@c2` (104.9 ms in round 2) means come from single noisy
  trials (`stray > 1.2`); their other rounds were `14.9–15.2 ms` and `9.8–15.9 ms`.
- Results are mixed rather than universal wins: `mc4@c4` scales bulk throughput ~2.16–2.18× over `base@c1`, stays below
  `rust@c4` on RSS across `T8`, `T32`, `P8x4`, `L64`, `H64`, and `K32`, and leads `rust@c4` on `P8x4`, `L64`, and `H64`
  p99. Conversely, `rust@c4` leads `T64` throughput (`2,123.2` vs `1,948.6 MB/s`) and RSS (`64.3` vs `70.4 MiB`), edges
  `K32` p99 (`13.97` vs `14.85 ms`), and shows much lower unpaced tail latency on `T32` (mean p99 `26.21` vs
  `158.81 ms`; p50 `5.93` vs `8.19 ms`) and `T64` (mean p99 `39.43` vs `182.43 ms`; p50 `13.58` vs `20.44 ms`).
  Observed relay CPU per byte (`ns/B`) also rises with worker count compared with single-worker `boq`.

### Broader 13-workload suite (`full-0101-090618.json`, 327 trials)

Reported separately because heavier host activity flagged **121/327** trials noisy (`103` stray, `13` waited > 30 s,
`4` stray + waited, `1` steal), increasing throughput and latency spread across all variants. This run covers all 13
workloads (`T8`, `T32`, `T64`, `M8x4`, `P8x4`, `L8`, `L32`, `L64`, `H64`, `K32`, `Sstop`, `Sslow`, `X32`) across pinned
and unpinned (`@all`, including `mc8@all`) placements:

- **Slow-reader isolation (`Sstop`, `Sslow`):** All variants (`base@c1`, `mc1@c1`, `mc2@c2`, `mc4@c4`, `rust@c4`) passed
  3/3 with zero lost frames on both healthy and stopped/throttled readers (healthy mean p99 `1.9–2.6 ms`).
- **Mid-stream `SIGTERM` (`X32`):** Every `boq` variant (`base`, `mc1`, `mc2`, `mc4`, `mc8`) passed 3/3, exiting `0` in
  `2.02–2.17 s` with 0 readers left.
- **Unpinned 8 workers (`mc8@all`):** Passed 3/3 on `T8` (1,204.0 MB/s), `T32` (1,128.0 MB/s), `T64` (1,155.2 MB/s vs
  `rust@all` 1,358.0 MB/s), `L32`/`L64`/`H64` (`H64` 872.0 MB/s, p99 2.48 ms, RSS 43.0 MiB vs `rust@all` 7.50 ms / 66.6
  MiB), and `X32` (2.12 s), and failed 2/3 on unpaced `M8x4`.

#### All 32/327 failures by workload and variant

| Workload | Variant | Failed | Failure detail |
|---|---|---:|---|
| M8x4 | `base@c1` | 3/3 | Unpaced overload frame loss: 8,064/92,160 lost across 3 rounds |
| M8x4 | `base@all` | 3/3 | Unpaced overload frame loss: 7,264/92,160 lost across 3 rounds |
| M8x4 | `mc1@c1` | 3/3 | Unpaced overload frame loss: 7,216/92,160 lost across 3 rounds |
| M8x4 | `mc2@c2` | 3/3 | Unpaced overload frame loss: 8,736/92,160 lost across 3 rounds |
| M8x4 | `mc2@all` | 3/3 | Unpaced overload frame loss: 16,860/92,160 lost across 3 rounds |
| M8x4 | `mc4@all` | 3/3 | Unpaced overload frame loss: 11,070/92,160 lost across 3 rounds |
| M8x4 | `mc4@c4` | 2/3 | Unpaced overload frame loss: 3,328/92,160 lost (1/3 passed) |
| M8x4 | `mc8@all` | 2/3 | Unpaced overload frame loss: 1,216/92,160 lost (1/3 passed) |
| M8x4 | `rust@all` | 2/3 | Unpaced overload frame loss: 3,840/92,160 lost (1/3 passed) |
| X32 | `rust@c4` | 3/3 | `SIGTERM` shutdown timed out at 10.0 s (`exit=None`, 0 readers left) |
| X32 | `rust@all` | 3/3 | `SIGTERM` shutdown timed out at 10.0 s (`exit=None`, 0 readers left) |
| T8 | `mc2@all` | 1/3 | Round 3 lost 8,064/30,720 frames |
| P8x4 | `rust@c4` | 1/3 | Round 3 lost 800/25,600 frames |

Pinned `rust@c1`, `rust@c2`, and `rust@c4` passed 3/3 on `M8x4` (at 396–406 MiB mean RSS). Pre-PR single-worker `boq`
(`base@c1` and `base@all`) also failed 3/3 on unpaced `M8x4`, whereas pacing the same 8×4 topology (`P8x4`, ~525 MB/s)
delivered 0/76,800 lost frames on all `boq` variants. Two experimental scratch fixes for `M8x4` overload were tested and
rejected because eviction-only changes still lost frames and global waiting can stall unrelated tracks. Neither
single-worker nor multi-worker `boq` claims lossless delivery under overload.

## Reproducing

Build the Blood relay and benchmark client from [bench/boq_bench](../bench/boq_bench):

```sh
blood build --release apps/boq -o ./boq
blood build --release bench/boq_bench -o ./boq_bench
```

Start `./boq relay --version lite-07 [--workers <n>] ...` (pinning relay and client CPUs with `taskset` for the
multi-worker placements above), launch one `subscribe` client per subscriber (`--timeout-s 20`), then run `publish`
with the workload parameters above (`--start-delay-ms 800` in the multi-worker harness). In the multi-worker suite,
each trial waits up to `30 s` for host busy CPU `< 0.5` cores before starting, kills straggling clients after
`25 s` (`TIMEOUT + 5 s`), and gives `SIGTERM` shutdowns up to `10 s` (`X32` requires clean exit `< 4 s` with 0 readers
left). Comparing against `moq-relay` or running the historical `R` paths requires Rust binaries built from
`moq-dev/moq` at `e19ea321`.
