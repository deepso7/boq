#!/usr/bin/env bash
# Runs `boq relay --workers` on Linux with publishers and subscribers of both versions, and proves that tracks crossed
# from one worker to another: strace tells which relay thread sends to each client's port, so which worker has it.
# Every subscriber has to get every line once, in order within each group. Then the relay has to stop cleanly.
#
#   BOQ          a boq binary for Linux (default: built here, which only works on Linux)
#   WORKERS      how many workers the relay gets (4)
#   KEEP_LOGS=1  keep the logs even if everything passes (on Linux)
#
# Linux needs strace and openssl. Elsewhere this runs itself in a Linux container, with Docker.
set -euo pipefail

if [[ $(uname) != Linux ]]; then
    [[ -x ${BOQ:-} ]] || { echo "set BOQ to a boq binary for Linux"; exit 2; }
    bin=$(cd "$(dirname "$BOQ")" && pwd)/$(basename "$BOQ")
    exec docker run --rm --init -e BOQ=/boq -e WORKERS="${WORKERS:-4}" \
        -v "$bin:/boq:ro" -v "$(cd "$(dirname "$0")" && pwd)/multicore.sh:/multicore.sh:ro" alpine:3 \
        sh -c 'apk add --no-cache -q bash openssl strace && exec bash /multicore.sh'
fi

workers=${WORKERS:-4}
# The kernel picks each client's worker. So every pair of versions gets this many subscribers, and then more until one
# is on another worker than the publisher. Even with 2 workers, 24 in a row on the same is no coincidence.
readers=4
max_readers=24
# 2 MB per track, less than the relay queues for one client (3 MiB), so that it never has a reason to drop a group.
groups=100
per_group=20
total=$((groups * per_group))

for tool in strace openssl; do command -v "$tool" >/dev/null || { echo "needs $tool"; exit 2; }; done
logs=$(mktemp -d "${TMPDIR:-/tmp}/boq-multicore.XXXXXXXX")
status=1
cleanup() {
    trap - EXIT INT TERM
    touch "$logs/go" "$logs/end" # Ends the feeders.
    # Nothing here needs a graceful end any more. strace ends with the relay.
    kill -9 $(jobs -pr) 2>/dev/null || true
    wait 2>/dev/null || true
    if [[ $status == 0 && -z ${KEEP_LOGS:-} ]]; then rm -rf "$logs"; else echo "logs: $logs"; fi
    exit "$status"
}
trap cleanup EXIT
trap 'status=130; exit' INT TERM

fail() {
    echo "FAIL $1"
    tail -n 5 "$logs"/*.err 2>/dev/null || true
    exit 1
}
# until_true SECONDS COMMAND...
until_true() {
    local end=$((SECONDS + $1))
    shift
    until "$@"; do
        ((SECONDS < end)) || return 1
        sleep 0.1
    done
}
gone() { ! kill -0 "$1" 2>/dev/null; }
# finished SECONDS PID NAME: waits for a job to end by itself, successfully.
finished() {
    until_true "$1" gone "$2" || fail "$3 still runs after $1 s"
    wait "$2" || fail "$3: exit status $?"
}

if [[ -z ${BOQ:-} ]]; then
    BOQ=$logs/boq
    (cd "$(dirname "$0")/.." && blood build apps/boq -o "$BOQ")
fi
BOQ=$(realpath "$BOQ")
cd "$logs"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout key.pem -out cert.pem -days 1 \
    -subj /CN=localhost -addext subjectAltName=DNS:localhost,IP:127.0.0.1 -addext basicConstraints=critical,CA:FALSE 2>openssl.log

# --- Relay ---

# With -D, strace is the child, so that $! is the relay itself, with its signals and exit status.
strace -D -f -qq -s 0 -e trace=sendto,sendmsg,sendmmsg -e signal=none -o trace \
    "$BOQ" relay --listen 127.0.0.1:0 --cert cert.pem --key key.pem --workers "$workers" 2>relay.err &
relay=$!
listening() { grep -q '^listening ' relay.err || gone "$relay"; }
until_true 15 listening || fail "the relay doesn't listen"
addr=$(sed -n 's/^listening //p' relay.err)
[[ -n $addr ]] || fail "the relay didn't start"
tracer=$(awk '/^TracerPid:/ {print $2}' "/proc/$relay/status")

# --- Clients ---

versions=(04 07)
# These stay until the relay stops.
watchers=()
for v in "${versions[@]}"; do
    "$BOQ" announced "$addr" multicore --version "lite-$v" --ca cert.pem >"watch$v.out" 2>"watch$v.err" &
    watchers+=($!)
done

lines() { # VERSION: "version group index padding"
    awk -v v="$1" -v groups=$groups -v n=$per_group 'BEGIN {
        pad = sprintf("%1000s", ""); gsub(/ /, "x", pad)
        for (g = 1; g <= groups; g++) for (i = 1; i <= n; i++) print v, g, i, pad
    }'
}
# The first line tells that a subscriber is there. The rest waits until all are there, and the end of the track until they
# have everything.
feed() { # VERSION
    head -n 1 "want$1"
    until [[ -e go ]]; do sleep 0.1; done
    tail -n +2 "want$1"
    until [[ -e end ]]; do sleep 0.1; done
}
publishers=()
for v in "${versions[@]}"; do
    lines "$v" >"want$v"
    LC_ALL=C sort "want$v" >"sorted$v"
    "$BOQ" publish "$addr" "multicore/$v" lines --version "lite-$v" --ca cert.pem --group-every $per_group \
        < <(feed "$v" 2>/dev/null) 2>"pub$v.err" &
    publishers+=($!)
done

# --- Who is on which worker ---

# worker_of PID: the relay thread that sends to this client.
worker_of() {
    local inodes port tids
    inodes=$(for fd in "/proc/$1/fd/"*; do readlink "$fd" || true; done | sed -n 's/^socket:\[\(.*\)\]$/\1/p')
    port=$(awk -v inodes="$inodes" 'BEGIN { split(inodes, a); for (i in a) mine[a[i]] = 1 }
        $10 in mine { split($2, at, ":"); print at[2]; exit }' /proc/net/udp)
    [[ -n $port ]] || return 1
    tids=$(awk -v port="htons($((16#$port)))" 'index($0, port) { print $1 }' trace | sort -u)
    [[ $tids =~ ^[0-9]+$ ]] || return 1
    echo "$tids"
}
names=() # publisher's version - subscriber's version - number
pids=()
# joined NAME PUBLISHER_VERSION SUBSCRIBER_VERSION: whether the subscriber `pid` got the first line. Starts it if needed.
joined() {
    [[ ! -s $1.out ]] || return 0
    if [[ -n $pid ]]; then
        gone "$pid" || return 1
        # The broadcast may not have reached this one's worker yet. Nothing but that is a reason to try again.
        grep -q 'cancelled (code 54) after 0 lines' "$1.err" || fail "subscriber $1 ended early"
    fi
    "$BOQ" subscribe "$addr" "multicore/$2" lines --version "lite-$3" --ca cert.pem >"$1.out" 2>"$1.err" &
    pid=$!
    return 1
}
used=()
for i in 0 1; do
    p=${versions[$i]}
    for s in "${versions[@]}"; do
        count=0 remote=0
        while ((count < readers || remote == 0)); do
            ((count < max_readers)) || fail "all $count lite-$p -> lite-$s subscribers are on their publisher's worker"
            count=$((count + 1)) name=$p-$s-$count pid=
            until_true 10 joined "$name" "$p" "$s" || fail "subscriber $name didn't get the first line"
            names+=("$name")
            pids+=("$pid")
            # By now the publisher has had data from its worker as well.
            home=$(worker_of "${publishers[$i]}") || fail "no single worker has the lite-$p publisher"
            tid=$(worker_of "$pid") || fail "no single worker has subscriber $name"
            used[$home]=1 used[$tid]=1
            if [[ $tid != "$home" ]]; then remote=$((remote + 1)); fi
        done
        echo "PASS lite-$p -> lite-$s: $remote of $count subscribers are on another worker than the publisher"
    done
done
echo "PASS clients are on ${#used[@]} of $workers workers"

# --- Delivery ---

all_received() {
    local i
    for i in "${!names[@]}"; do
        [[ $(wc -l <"${names[$i]}.out") -lt $total ]] || continue
        ! gone "${pids[$i]}" || fail "subscriber ${names[$i]} ended early"
        return 1
    done
}
touch go
until_true 30 all_received || { wc -l ./*-*.out; fail "not all lines arrived"; }
touch end
for i in "${!names[@]}"; do finished 10 "${pids[$i]}" "subscriber ${names[$i]}"; done
finished 10 "${publishers[0]}" "lite-04 publisher"
finished 10 "${publishers[1]}" "lite-07 publisher"
for name in "${names[@]}"; do
    LC_ALL=C sort "$name.out" | cmp -s - "sorted${name%%-*}" || fail "$name has lost, repeated or damaged lines"
    # Groups may overtake each other, but not lines of the same group.
    awk '$3 != ++last[$2] { exit 1 }' "$name.out" || fail "$name has lines out of order within a group"
done
echo "PASS ${#names[@]} subscribers got all $total lines once, in order within each group"

# --- Shutdown ---

watched() {
    local v
    for v in "${versions[@]}"; do
        [[ $(sort "watch$v.out") == $'+ multicore/04\n+ multicore/07\n- multicore/04\n- multicore/07' ]] || return 1
    done
}
until_true 10 watched || fail "the watchers didn't see both broadcasts come and go"
for pid in "${watchers[@]}"; do ! gone "$pid" || fail "a watcher ended before the relay"; done
kill -TERM "$relay"
# It gives its clients 2 seconds.
finished 10 "$relay" relay
[[ $(cat relay.err) == "listening $addr" ]] || fail "the relay complained"
for pid in "${watchers[@]}"; do until_true 10 gone "$pid" || fail "a watcher outlived the relay"; done
until_true 5 gone "$tracer" || fail "strace outlived the relay"
echo "PASS the relay stopped cleanly on SIGTERM with clients connected"
status=0
