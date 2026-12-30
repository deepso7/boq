"""Build fixed-iteration fanout from moq-dev/moq, using upstream's precomputed MIR.

From a checkout of 26841d7245774d2a381c9aba5def63896d8b499f on Linux x86-64:
  .github/actions/snek/install.sh "$PWD/bin"
  export PATH="$PWD/bin:$PATH"
  python3 /path/to/boq/bench/rattle_fanout.py
  ./rattle_fanout 256 20000

CSV columns: workload,readers,iterations,elapsed_ns. The poll_ variants bypass
the waiter queue to model a caller that already knows which readers to poll.
"""

import hashlib
import json
from pathlib import Path
import subprocess


def build_library():
    subprocess.run(["snek", "fetch", "live_cases"], check=True)
    output = subprocess.check_output([
        "cargo", "build", "--locked", "--release", "--lib",
        "--manifest-path", "rattle/live_cases/Cargo.toml", "--message-format=json",
    ], text=True)
    for line in output.splitlines():
        event = json.loads(line)
        if event["reason"] == "compiler-artifact" and event["target"]["name"] == "live_cases":
            return next(f for f in event["filenames"] if f.endswith(".rlib"))
    raise RuntimeError("cargo did not produce live_cases")


def runner():
    source = Path("rattle/live_cases/benches/fanout.rs").read_text()
    expected = "88f14a409da0802977579131b352d5f0c63c5005f807c40716b6684328362f16"
    if hashlib.sha256(source.encode()).hexdigest() != expected:
        raise RuntimeError("upstream fanout changed, check the polling adaptation before benchmarking")
    # Retain upstream setup, frame, and group functions, including byte checks.
    body = source[source.index("const BYTES:"):source.index("struct Datagrams {")]
    body = body[:body.index("fn read(")] + body[body.index("fn frames("):]
    body = "\n".join(line for line in body.splitlines() if not line.startswith("#[bench"))
    polling = body[body.index("fn room("):body.index("fn append(")] + body[
        body.index("fn frames("):body.index("fn append_whole(")
    ]
    polling = polling.replace("fn room(", "fn poll_room(").replace("fn frames(", "fn poll_frames(")
    polling = polling.replace("fn groups(", "fn poll_groups(")
    polling = polling.replace("while let Some(task) = room.tail.woken() {", "for task in 0..room.readers.len() {")
    polling = polling.replace("let (seat,", "let (_,").replace(".map(|task|", ".map(|_|")
    polling = "\n".join(line for line in polling.splitlines()
                        if not any(s in line for s in (".epoch(", ".park(", ".woken(", "// Each call")))
    return """
use live_cases::{Cursor, End, Id, Next, Prev, Read, Reader, Seat, Tail};
use std::time::Instant;
""" + body + "\n" + polling + """
fn main() {
    let mut args = std::env::args().skip(1);
    let readers: usize = args.next().unwrap().parse().unwrap();
    let iterations: usize = args.next().unwrap().parse().unwrap();
    assert!(readers > 0 && iterations > 0 && args.next().is_none());
    macro_rules! measure {
        ($setup:ident, $step:ident) => {{
            let mut state = $setup(readers);
            for _ in 0..iterations / 10 {
                std::hint::black_box($step(&mut state));
            }
            let start = Instant::now();
            for _ in 0..iterations {
                std::hint::black_box($step(&mut state));
            }
            let ns = start.elapsed().as_nanos();
            println!("{},{readers},{iterations},{ns}", stringify!($step));
        }};
    }
    measure!(room, frames);
    measure!(room, groups);
    measure!(poll_room, poll_frames);
    measure!(poll_room, poll_groups);
}
"""


if __name__ == "__main__":
    source = runner()
    library = build_library()
    subprocess.run([
        "rustc", "--edition=2024", "-O", "--extern", f"live_cases={library}",
        "-o", "rattle_fanout", "-",
    ], input=source, text=True, check=True)
