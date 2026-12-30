# In-memory fanout on mito

This compares boq's Origin with the [MoQ live track benchmark](https://github.com/moq-dev/moq/blob/26841d7245774d2a381c9aba5def63896d8b499f/rattle/live_cases/benches/fanout.rs).
Both publish 1,100 bytes once, drain each reader until empty, and check the
total byte count each iteration. The frame workload appends to an open group.
The group workload opens and closes a group per frame. No QUIC, encoding,
network copies, or relay scheduling are timed.

The closest comparison uses Rattle's adapted polling loops. The original
frames and groups loops also wake and park readers. Origin has no such queue.
boq uses latest_group when the publisher changes groups and assumes readers
keep up. Rattle traverses the track with next_group. Rattle slides a 256 KiB
window while boq retains whole groups, rolling at 4,096 frames with a 32 MiB
track budget. The group workload uses a 32-group limit and closes the prefilled group
before timing. The frame workload fills twelve additional 4,096-frame groups
before attaching readers so that the 32 MiB history has already turned over.
Both then warm up for 10% of the measured iterations. These are different storage designs
and APIs, so timings cannot isolate compiler or language cost.

## Reproduce on Linux x86-64

Build in a fresh MoQ checkout with Rust and the pinned snek release. This
downloads upstream's precomputed MIR and compiles generated Rust. It does
not rerun the proofs.

```sh
boq=$PWD
blood build --release bench/boq_fanout -o /tmp/boq_fanout
git clone --filter=blob:none https://github.com/moq-dev/moq.git /tmp/moq-fanout
cd /tmp/moq-fanout
git checkout 26841d7245774d2a381c9aba5def63896d8b499f
.github/actions/snek/install.sh "$PWD/bin"
export PATH="$PWD/bin:$PATH"
python3 "$boq/bench/rattle_fanout.py"
python3 "$boq/bench/compare_fanout.py" /tmp/boq_fanout --rattle ./rattle_fanout --cpu 2 > results.csv
```


For a paired comparison, pass `--rounds 12 --baseline /path/to/old_binary` as well.
Build that binary using the same benchmark source with the earlier library.
For each reader count the runner alternates execution order between rounds.
Report median elapsed time divided by publishes and, for fanout, by readers.
This includes the publisher's work amortized over all readers.

With zero readers the runner measures publication alone. It also runs two
additional cases through the public Node API with default limits:

- `node_groups` publishes one frame per group, with 2,048 warmup groups to
  exercise eviction from a full 1,024-group history.
- `node_timed` publishes 4,096 timestamped frames per group, with 12 warmup
  groups. The timestamp increases by one per frame.

The script needs Linux CPU affinity support. The Rattle binary is optional.

## Mito results

[Twelve alternating rounds](fanout-mito.csv) on a shared EC2 c8i-flex.2xlarge
(Xeon 6975P-C), pinned to logical CPU 2. Blood 0.0.26 (9278c48e) built
both the baseline (01d7f64 with this harness) and optimized library (716b353).
Rust 1.98.1 built the Rattle harness above. The Android emulator was running.
Small differences can fall within run-to-run variation.

Median nanoseconds per publish without readers, using Node's default limits:

| Workload | Baseline | Optimized |
| --- | ---: | ---: |
| One frame per group | 5185.98 | 157.65 |
| Timestamped frame | 1146.81 | 83.78 |

Median nanoseconds per reader with Origin and Rattle polling:

| Readers | Workload | Baseline | Optimized | Rattle |
| ---: | --- | ---: | ---: | ---: |
| 1 | Frame | 93.77 | 72.54 | 79.75 |
| 1 | Group | 315.68 | 151.70 | 135.02 |
| 16 | Frame | 10.87 | 8.49 | 19.79 |
| 16 | Group | 28.72 | 16.77 | 37.38 |
| 256 | Frame | 4.45 | 4.75 | 14.70 |
| 256 | Group | 7.34 | 8.27 | 21.35 |
| 4096 | Frame | 5.29 | 5.29 | 17.56 |
| 4096 | Group | 9.15 | 7.64 | 28.23 |
