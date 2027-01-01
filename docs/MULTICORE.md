# Multi-worker relay

On Linux, `boq relay --workers <n>` spreads client QUIC connections across multiple worker threads in one process.
Each worker owns its own connections, `boq.Node`, and `boq.Origin` cache, and workers exchange announcements,
subscriptions, and groups over an in-process `moq-lite-07` bridge while appearing to external peers as one relay hop.

Multi-worker benchmarks (`eae2764`) are summarized below and detailed alongside the separate historical single-threaded
Rust-client suite in [docs/BENCHMARKS.md](BENCHMARKS.md).

## CLI usage and fallback

```sh
./boq relay --listen 127.0.0.1:4443 --cert cert.pem --key key.pem --workers 4
```

- **Default and range:** `--workers` defaults to `1` and accepts `1` to `32` (`boq.io.MAX_WORKERS`). Invalid values
  exit with status `2`. With `1` worker, `boq relay` uses the single-task `boq.io.Relay` path with no `SO_REUSEPORT`,
  no bridge, and no extra threads.
- **Port `0`, `--hop-id`, and `--version`:** Ephemeral port `0` works with multiple workers (the first socket claims
  a free port, the rest bind it, and stderr prints one `listening <addr>` line once all workers run). All workers share
  one `--hop-id` (explicit or random). `--version` controls client ALPN (`auto`, `lite-07`, `lite-04`) while the
  internal worker bridge always speaks `moq-lite-07`, bridging `04 ↔ 07 ↔ 04` across workers.
- **Linux port sharing and fallback:** On Linux, `bquic.io.Listener` opens `N` `SO_REUSEPORT` sockets on the same port
  (after confirming the port is free) and hands stray datagrams to the owning worker if a client migrates addresses.
  On non-Linux systems, or on Linux if `SO_REUSEPORT` cannot be enabled, `boq` prints a notice to stderr and falls back
  to `1` worker.
- **Interop:** `./scripts/interop.sh` accepts `BOQ_RELAY_WORKERS=<n>` to test the interoperability matrix against a
  multi-worker `boq relay`.

## Bridge, memory, and flow skew

- **In-process bridge (`pkg/boq/io/bridge.blood`):** `WorkerHub` creates one bounded pipe per worker pair
  (`N * (N - 1) / 2` pipes). Each direction buffers up to **3 MiB** of unread media (1 MiB per stream) plus a separate
  **1 MiB** control budget (64 KiB per stream) so announcements and subscriptions do not stall behind media, with up to
  8,192 open streams per kind and 512 unread ended uni streams.
- **Routing:** Workers apply split horizon (announcing only local-client broadcasts to peer workers), deduplicate to
  one upstream subscription per track per worker, break duplicate-publisher ties deterministically by lowest
  `worker_index`, and fail over to waiting publishers on other workers when an active publisher leaves.
- **Per-worker memory and limits:** Unlike single-worker `07 ↔ 04` relaying (which shares one `Origin` without copying
  payloads), cross-worker fanout copies serialized `moq-lite-07` frames through the bridge, and each worker has its own
  history in its `Origin`. All `RelayOptions.node` limits apply **per worker** (default 64 MiB `Origin` max with a
  32 MiB history target, 3 MiB client `media_send_cap`), except `fanout_send_budget` (default 16 MiB), which is shared
  loosely as `min(budget, max(2 * (budget / workers), media_send_cap))` (16, 8, and 4 MiB/worker at 2, 4, and 8
  workers, floored at 3 MiB/worker from 11 to 32 workers). `MoqServerConfig.max_connections` (default 10,000) is shared
  globally across all workers. Between each worker pair, per-direction bridge subscriptions are capped at 4,096 by
  default—derived from `limits.max_subscriptions` and `Origin` capacity in `node_worker_config`
  (`pkg/boq/node.blood`)—and excess subscriptions are rejected with `Internal` (see `pkg/boq/lite07.blood`).
- **Shared payloads (`pkg/boq/io/vault.blood`):** Under `RelayWorkers` (`> 1` worker), completed groups of at least
  16 KiB share one immutable payload copy across workers with identical bytes, matched by hashed `(path, track, key)`
  and full byte comparison. Each worker keeps its own frame metadata, counts full bytes against its `Origin` limits,
  serves late joins, and evicts independently. Workers retaining a shared group still share it after others evict,
  and the last frees it on eviction or close. Groups under 16 KiB, arriving, incomplete or aborted, with released
  frames, or hash-colliding with different bytes stay private, so unshared groups and disjoint histories keep
  worst-case memory at the sum of workers' `Origin` limits. Only `RelayWorkers` enables this, not
  `ServerLink.from_worker` or direct `boq.Node`, since `Origin.frame_slice` returns `.None` for shared groups.
- **Flow skew:** Linux assigns UDP flows to `SO_REUSEPORT` sockets by 4-tuple hash. Small client counts can cluster on
  a subset of workers. Each publisher's QUIC receive path lives on one worker, which serves local subscribers and up to
  `N - 1` bridge pipes. With 2+ workers, uneven placement can let one unpaced publisher outrun a busier worker's
  readers, reaching the 64 MiB per-track limit and evicting queued groups. That mechanism was directly observed in
  instrumented local ARM Linux runs and is consistent with—though not proven to be the cause of—the unpaced `T8` losses
  on `mito`. On `eae2764` `T8` (including 15 separate follow-up `T8` trials outside the published 432-trial CSV, all
  passing), 1 worker had no loss in 11 trials, 2 workers dropped frames in 2 of 14 trials, and no losses were observed
  with 4 or 8 workers.

## Benchmarks and operational guidance

Multi-worker benchmark tables, failure breakdowns, and per-trial CSV data (`eae2764`) are in
[docs/BENCHMARKS.md](BENCHMARKS.md#multi-worker-suite-eae2764-vs-pre-pr-4f65d6f-and-moq-relay) (kept separate from the
historical single-threaded Rust-client suite).

- **When to stay on `--workers 1`:** Use the default `1` worker when single-core capacity suffices, when minimizing
  total relay CPU per byte (`ns/B`) and memory matters most, or when running on non-Linux hosts.
- **When to scale to 2–4 workers:** Use `--workers 2` or `4` on Linux when fanout throughput or high-rate paced tail
  latency exceeds one worker (e.g., 32–64 subscribers or high-rate paced streams). Expect higher total relay CPU
  (`ns/B`) and higher active RSS than `--workers 1`, and keep worker count at or below available cores to avoid
  unnecessary contention.
- **Watch for flow skew and unpaced bursts:** With small client counts (`T8`) or unpaced multi-publisher overload
  (`M8x4`), frame loss still occurs in benchmarks; pacing publishers avoids the `M8x4` overload losses seen in the
  327-trial suite.

## Limitations

- **Linux only:** Other OSes always fall back to `1` worker.
- **Not lossless under unpaced overload:** Unpaced multi-publisher overload (`M8x4`) and occasional unpaced `T8` bursts
  lost frames in benchmarks (pre-PR single-worker `boq` also failed 3/3 on `M8x4`). Two experimental scratch fixes for
  `M8x4` were rejected because eviction-only changes still lost frames and global waiting can stall unrelated tracks.
  Paced workloads (`P8x4`, `L*`, `H64`, `K32`, `Sstop`, `Sslow`) delivered 100% of frames across all `boq` variants.
- **Shutdown drains QUIC only:** Stopping calls `Relay.shutdown` on each worker (a shared 2-second deadline in the
  CLI), which only waits for acknowledgments on data already handed off to `bquic` for client connections. It stops
  pumping `boq.Node` and the worker bridge, so frames still in `Origin` or crossing the bridge between workers may be
  lost on shutdown.
- **Lite-04 unnamed hops:** `moq-lite-04` allows unnamed `0` entries in `Announce.hops`, which `moq-lite-07` claim
  chains cannot represent. Crossing the internal Lite-07 worker bridge strips `0` entries from the hop chain (preserving
  Lite-07 hop cost), so Lite-04 subscribers on other workers receive only named hop IDs. Library callers wiring
  `boq.Node.on_worker_connected` directly without `RelayWorkers` must also configure a shared non-zero `hop_id` for
  peer failover promotion and loop detection.
- **Scheduler threads and startup timeout:** Every worker holds a thread for its lifetime. If the runtime cannot start
  all `w.count()` workers within 10 seconds, startup fails with `WorkerError.NotStarted` and shuts down.
- **All-or-nothing lifecycle:** All `w.count()` workers must run immediately because the kernel hashes packets to all
  bound sockets from startup. Any worker failure stops all sibling workers (2-second drain limit) rather than running
  degraded.
- **`SO_REUSEPORT` port sharing:** While a multi-worker relay runs on Linux, `SO_REUSEPORT` remains enabled until all
  workers close, so another process running as the same UID can bind the same port with `SO_REUSEPORT` and receive a
  share of clients. `--workers 1` binds exclusively.
- **Lite-07 distinct start ranges:** To stay within the 64-range upstream `moq-lite-07` cap across all workers,
  multi-worker relays (`2+` workers) reserve 3 upstream starts for the shared `History`, `Latest`, and `Recent` kinds
  and count only distinct `Time` anchors against each worker's per-track cap of `floor(61 / workers)` (`1` at 32
  workers vs. `2` previously, with excess rejected with `NotSupported`). Because those 3 shared kinds are reserved,
  live joins and non-`Time` history subscriptions cannot be crowded out by `Time` anchors. Single-worker (`--workers 1`)
  behavior is unchanged (up to 64 distinct upstream starts per track). Each `boq` Lite-07 subscription allows a fixed
  64 ranges regardless of `ResourceLimits.max_subscriptions`, which still caps concurrent subscriptions. Compared with
  older custom configs, values below 64 no longer lower the per-subscription range cap and values above 64 no longer
  raise it past 64. Because `Setup07` does not advertise range limits, an external publisher enforcing a lower cap
  (such as an older `boq` build with `max_subscriptions` below 64 or another implementation) still resets the shared
  upstream subscription once exceeded.
- **Delayed worker announcements:** When a peer worker's outbound `SendAnnounce` buffer exceeds 64 KiB (`LATE_BYTES`
  in `pkg/boq/lite07.blood`), new announcements and claim updates for that worker are deferred instead of failing the
  bridge. Deferred entries coalesce to each broadcast's latest state when flushed, so transient paths that start and
  end under backlog (or intermediate claim updates) may be missed on lagging workers.
- **No per-worker handle or events:** `RelayWorkers.run` drives the loop internally and discards `NodeEvent`s. Use
  `boq.io.Relay.listen` when you need custom `step` driving, `take_events`, `conn_count`, `origin_bytes`, or
  `peer_setup`.
- **Single-process and experimental:** No multi-host clustering, WebTransport, or relay authorization, and the
  underlying TLS and QUIC implementations are unaudited.

## Library lifecycle (`boq.io.RelayWorkers`)

`pkg/boq/io` starts no tasks and needs no `.Scheduler` capability. Callers declare `.Scheduler`, provide
`std.tasks.PoolTasks` alongside `std.sys.Host` and `bquic.io.Native`, and supervise worker tasks directly. For a full
compiled example, see `relay_workers` in [apps/boq/main.blood](../apps/boq/main.blood) and the API docs in
[pkg/boq/io/workers.blood](../pkg/boq/io/workers.blood).

- **Listen and validate:** Check `1 <= workers <= boq.io.MAX_WORKERS` before `RelayWorkers.listen` (enforced as a
  precondition). Read `w.count()` for the actual worker count after platform fallback and `w.local_address()` for the
  bound port.
- **Ownership and signals:** Place `defer w.close()` outside the `scope` so every forked task joins before closing.
  Install signal handlers before forking so worker threads do not intercept them.
- **Run and readiness:** Fork exactly `w.count()` tasks calling `w.run()` (fewer hits `WorkerError.NotStarted` after
  10 s, extra calls fail with `WorkerError.Start(.NoCoreLeft)`). Wait for `w.wait_running(limit)` to return `true`
  before treating the relay as ready.
- **Stop and errors:** `w.stop(limit)` is non-blocking and only the first call sets the shared shutdown deadline. Idle
  workers notice within one 200 ms poll turn and run `Relay.shutdown` with the remaining time. On failure, only the
  first failing worker returns `Start`, `NotStarted`, or `Relay` while siblings shut down cleanly (or return
  `Shutdown(.Timeout)` if clients miss final ACKs).

## Testing cross-worker delivery on Linux

`./scripts/multicore.sh` runs external QUIC `boq` publishers, subscribers, and announcement watchers against
`boq relay --workers` and proves tracks cross workers over the in-memory bridge.

```sh
./scripts/multicore.sh                         # Linux (builds apps/boq unless BOQ is set)
BOQ=/path/to/linux-boq ./scripts/multicore.sh  # non-Linux (runs in an alpine:3 Docker container)
```

- **Prerequisites and env:** Linux needs `bash`, `strace` (`-D -f`), `openssl`, `/proc`, and `blood` if `BOQ` is unset.
  Non-Linux needs `docker` (`alpine:3` with `apk` access) and a Linux `BOQ` binary. `WORKERS` defaults to `4`, and
  `KEEP_LOGS=1` keeps logs on pass on Linux.
- **Checks:** Traces `sendto`/`sendmsg`/`sendmmsg` under `strace` on `127.0.0.1:0`, confirms via `/proc` and `strace`
  that each client maps to one worker thread and all four `lite-04`/`lite-07` pairs (4–24 subscribers each) cross
  workers, verifies all 2,000 lines per track arrive intact and ordered within each group, checks `+`/`-` watcher
  announcements, and verifies clean `SIGTERM` exit with watchers connected and no stderr beyond `listening <addr>`.
