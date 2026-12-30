"""Run release fanout binaries serially on one Linux CPU."""
import argparse
import csv
import os
import subprocess
import sys
from collections import defaultdict
from statistics import median


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("boq")
    parser.add_argument("--baseline")
    parser.add_argument("--rattle")
    parser.add_argument("--cpu", required=True, type=int)
    parser.add_argument("--rounds", type=int, default=6)
    args = parser.parse_args()
    os.sched_setaffinity(0, {args.cpu})
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["round", "implementation", "workload", "readers", "iterations",
                  "elapsed_ns", "ns_per_publish", "ns_per_reader"])
    samples = defaultdict(list)
    binaries = [("boq", args.boq)]
    if args.baseline:
        binaries.append(("baseline", args.baseline))
    if args.rattle:
        binaries.append(("rattle", args.rattle))
    # Keep small runs long enough to time, and alternate which binary runs first.
    for run in range(args.rounds):
        for readers, iterations in [(0, 65536), (1, 200000), (16, 100000), (256, 20000), (4096, 5000)]:
            for name, binary in (binaries[::-1] if run % 2 else binaries):
                if not readers and name == "rattle":
                    continue
                output = subprocess.check_output(
                    [binary, str(readers), str(iterations)], text=True)
                expected = {"frames", "groups"}
                if not readers:
                    expected.update(["node_timed", "node_groups"])
                if name == "rattle":
                    expected.update(["poll_frames", "poll_groups"])
                for workload, n, count, ns in csv.reader(output.splitlines()):
                    expected.remove(workload)
                    if (int(n), int(count)) != (readers, iterations) or int(ns) <= 0:
                        raise ValueError(output)
                    publish = int(ns) / iterations
                    cost = publish / max(1, readers)
                    samples[readers, name, workload].append(cost)
                    out.writerow([run + 1, name, workload, n, count, ns, f"{publish:.5f}",
                                  f"{cost:.5f}" if readers else ""])
                if expected:
                    raise ValueError(f"missing {expected}")
                sys.stdout.flush()
    for key, values in sorted(samples.items()):
        print(*key, f"{median(values):.2f}", "ns/reader" if key[0] else "ns/publish",
              f"({min(values):.2f}–{max(values):.2f})", file=sys.stderr)


if __name__ == "__main__":
    main()
