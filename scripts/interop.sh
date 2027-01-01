#!/usr/bin/env bash
# Runs boq against moq-dev/moq over real QUIC on this machine: every pairing of
# publisher, relay and subscriber in which boq has a part, all at the same time.
#
#   BOQ_INTEROP_DIR  where binaries, the certificate and builds live (/tmp/boq-interop)
#   MOQ_REPO         a checkout of moq-dev/moq to build from, if there are no binaries yet
#   BOQ_RELAY_WORKERS  run the boq relay with this many workers (default: its own), and fail if it falls back to fewer
#   KEEP_LOGS=1      keep the logs even if everything passes
set -euo pipefail
cd "$(dirname "$0")/.."

moq_rev=e19ea321f7d3f9d7fd9e0c72922f04c0d3fbc1a3
dir=${BOQ_INTEROP_DIR:-/tmp/boq-interop}
relay_bin=$dir/target/debug/moq-relay
clock_bin=$dir/target/debug/examples/clock
boq=$dir/boq
ca=$dir/cert.pem
tick='^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01]) ([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]$'

mkdir -p "$dir"
logs=$(mktemp -d "$dir/logs.XXXXXXXX")
status=1
utc_now() { date -u '+%Y-%m-%d %H:%M:%S'; }
started=$(utc_now)

# reap TENTHS: ends this shell's background jobs, and kills those that ignore SIGTERM for that many tenths of a second.
# Cells get less time than the whole script, so that none is killed before it has ended its own children.
reap() {
    local pids i
    pids=$(jobs -p)
    [[ -n $pids ]] || return 0
    kill $pids 2>/dev/null || true
    for ((i = 0; i < $1; i++)); do
        [[ -n $(jobs -pr) ]] || return 0
        sleep 0.1
    done
    kill -9 $(jobs -pr) 2>/dev/null || true
    wait
}
cleanup() {
    trap - EXIT INT TERM
    reap 20 2>/dev/null
    if [[ $status == 0 && -z ${KEEP_LOGS:-} ]]; then rm -rf "$logs"; else echo "logs: $logs"; fi
    exit "$status"
}
trap cleanup EXIT
trap 'status=130; exit' INT TERM

# --- What it takes ---

if [[ ! -x $relay_bin || ! -x $clock_bin ]]; then
    src=${MOQ_REPO:-.repos/moq}
    if ! git -C "$src" cat-file -e "$moq_rev^{commit}" 2>/dev/null; then
        src=$dir/moq
        [[ -d $src/.git ]] || git clone --no-checkout https://github.com/moq-dev/moq "$src"
        git -C "$src" checkout --quiet "$moq_rev"
    elif [[ $(git -C "$src" rev-parse HEAD) != "$moq_rev" ]]; then
        echo "note: building $src as it is, not at the tested $moq_rev"
    fi
    echo "building moq-relay and the clock example"
    cargo build --manifest-path "$src/Cargo.toml" --target-dir "$dir/target" -p moq-relay --bin moq-relay
    cargo build --manifest-path "$src/Cargo.toml" --target-dir "$dir/target" -p moq-tokio --example clock
fi
if ! openssl x509 -in "$ca" -noout -checkend 3600 >/dev/null 2>&1 || [[ ! -f $dir/key.pem ]]; then
    printf '%s\n' '[req]' 'distinguished_name=dn' 'x509_extensions=ext' 'prompt=no' '[dn]' 'CN=localhost' \
        '[ext]' 'subjectAltName=DNS:localhost,IP:127.0.0.1' 'basicConstraints=critical,CA:FALSE' >"$dir/cert.cnf"
    openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out "$dir/key.pem"
    openssl req -new -x509 -key "$dir/key.pem" -out "$ca" -days 30 -config "$dir/cert.cnf"
fi
blood build apps/boq -o "$boq"

# --- Tools ---

# until_true SECONDS COMMAND...
until_true() {
    local tries=$(($1 * 10))
    shift
    until "$@"; do
        ((tries-- > 0)) || return 1
        sleep 0.1
    done
}
gone() { ! kill -0 "$1" 2>/dev/null; }
# finished SECONDS PID: waits for a job to end by itself, and gives its exit status.
finished() {
    until_true "$1" gone "$2" || { echo "still running after $1 s"; return 1; }
    wait "$2" || { echo "exit status $?"; return 1; }
}
has_lines() { [[ $(wc -l <"$1") -ge $2 ]]; }
# ticks FILE MIN: at least MIN lines, each of them a time during this run, and each later than the one before.
ticks() {
    local now first last
    has_lines "$1" "$2" || { echo "$(wc -l <"$1") of $2 ticks"; return 1; }
    ! grep -Evq "$tick" "$1" || { echo "malformed tick"; return 1; }
    LC_ALL=C sort -cu "$1" 2>/dev/null || { echo "ticks out of order"; return 1; }
    # Times in this format sort as text.
    now=$(utc_now) first=$(head -1 "$1") last=$(tail -1 "$1")
    [[ ! $first < $started && ! $last > $now ]] || { echo "ticks from $first to $last, but the run was from $started to $now"; return 1; }
}
upstream() { # PORT BROADCAST publish|subscribe VERSION
    exec "$clock_bin" --connect "moqt://localhost:$1" --connect-tls-root "$ca" --connect-version "moq-lite-$4" --broadcast "$2" "$3"
}

# --- Cells. Each runs in a shell of its own, and prints why it failed. ---

# Every cell has a broadcast of its own, so that none can pass with another's data.

# await_broadcast NAME PORT BROADCAST VERSION
await_broadcast() {
    "$boq" announced "127.0.0.1:$2" "$3" --version "lite-$4" --ca "$ca" --count 1 >"$logs/$1.ann" 2>"$logs/$1.ann.err" &
    finished 15 $! || return 1
    [[ $(cat "$logs/$1.ann") == "+ $3" ]] || { echo "expected '+ $3'"; return 1; }
}

run_cell() { # NAME PORT PUBLISHER PUB_VERSION READER READ_VERSION
    local name=$1 port=$2 pub=$3 pv=$4 reader=$5 rv=$6 broadcast=clock-$1
    if [[ $pub == upstream ]]; then
        upstream "$port" "$broadcast" publish "$pv" >"$logs/$name.pub" 2>&1 &
    else
        "$boq" publish "127.0.0.1:$port" "$broadcast" seconds --version "lite-$pv" --ca "$ca" --clock --count 5 2>"$logs/$name.pub" &
    fi
    local publisher=$!

    if [[ $reader == upstream ]]; then
        upstream "$port" "$broadcast" subscribe "$rv" >"$logs/$name.out" 2>"$logs/$name.err" &
        until_true 15 has_lines "$logs/$name.out" 3 || true
    else
        await_broadcast "$name" "$port" "$broadcast" "$rv" || return 1
        if [[ $reader == announced ]]; then
            cp "$logs/$name.ann" "$logs/$name.out"
            return
        fi
        "$boq" subscribe "127.0.0.1:$port" "$broadcast" seconds --version "lite-$rv" --ca "$ca" --clock --count 3 >"$logs/$name.out" 2>"$logs/$name.err" &
        finished 15 $! || return 1
    fi
    if [[ $pub == boq ]]; then finished 20 "$publisher" || return 1; fi
    ticks "$logs/$name.out" 3
}

# --- Relays ---

plain() { sed $'s/\033\\[[0-9;]*m//g' "$1"; }
moq_listening() { moq_port=$(plain "$logs/moq-relay.log" | sed -n 's/.* listening addr=127\.0\.0\.1:\([0-9]*\).*/\1/p' | head -1); [[ -n $moq_port ]]; }
boq_listening() { boq_port=$(sed -n 's/^listening 127\.0\.0\.1:\([0-9]*\)$/\1/p' "$logs/boq-relay.log"); [[ -n $boq_port ]]; }

"$relay_bin" --listen 127.0.0.1:0 --listen-tls-cert "$ca" --listen-tls-key "$dir/key.pem" --auth-public "" --web-ws=false \
    >"$logs/moq-relay.log" 2>&1 &
moq_pid=$!
"$boq" relay --version auto --listen 127.0.0.1:0 --cert "$ca" --key "$dir/key.pem" \
    ${BOQ_RELAY_WORKERS:+--workers "$BOQ_RELAY_WORKERS"} 2>"$logs/boq-relay.log" &
boq_pid=$!
until_true 10 moq_listening || { echo "moq-relay didn't start"; cat "$logs/moq-relay.log"; exit; }
until_true 10 boq_listening || { echo "boq relay didn't start"; cat "$logs/boq-relay.log"; exit; }
# The relay says so before it listens. Without this, a run with fewer workers would pass as one with all of them.
if grep -q '; falling back to [0-9]* worker' "$logs/boq-relay.log"; then
    echo "FAIL boq relay didn't run with BOQ_RELAY_WORKERS=$BOQ_RELAY_WORKERS:"
    cat "$logs/boq-relay.log"
    exit
fi

names=()
titles=()
pids=()
start_cell() { # ID PUBLISHER PUB_VERSION RELAY READER READ_VERSION
    local name=cell$1 pub=$2 pv=$3 relay=$4 reader=$5 rv=$6 port=$boq_port action="$5 subscribe"
    if [[ $relay == upstream ]]; then port=$moq_port; fi
    if [[ $reader == announced ]]; then action="boq announced"; fi
    names+=("$name")
    titles+=("$pub publish ($pv) -> $relay relay -> $action ($rv)")
    (
        trap 'code=$?; trap - EXIT; reap 5 2>/dev/null; exit $code' EXIT
        trap 'exit 1' TERM
        run_cell "$name" "$port" "$pub" "$pv" "$reader" "$rv"
    ) >"$logs/$name.why" 2>&1 &
    pids+=($!)
}

for v in 07 04; do
    start_cell "$v-1"  upstream "$v" upstream boq       "$v"
    start_cell "$v-2"  boq      "$v" upstream upstream  "$v"
    start_cell "$v-3"  upstream "$v" boq      upstream  "$v"
    start_cell "$v-4"  boq      "$v" boq      boq       "$v"
    start_cell "$v-5a" upstream "$v" upstream announced "$v"
    start_cell "$v-5b" upstream "$v" boq      announced "$v"
done
start_cell 6 upstream 07 boq boq      04
start_cell 7 boq      04 boq upstream 07

failed=0
for i in "${!names[@]}"; do
    name=${names[$i]}
    if wait "${pids[$i]}"; then echo "PASS ${name#cell}: ${titles[$i]}"; else
        echo "FAIL ${name#cell}: ${titles[$i]}: $(head -3 "$logs/$name.why")"
        failed=1
    fi
    [[ ! -f $logs/$name.out ]] || sed 's/^/       /' "$logs/$name.out"
done

if gone "$moq_pid"; then echo "FAIL moq-relay died"; failed=1; fi
kill -TERM "$boq_pid" 2>/dev/null || true
if why=$(until_true 10 gone "$boq_pid" || echo "still running") && [[ -z $why ]] && wait "$boq_pid"; then
    echo "PASS boq relay stops cleanly on SIGTERM"
else
    echo "FAIL boq relay on SIGTERM: ${why:-bad exit status}"
    failed=1
fi
status=$failed
[[ $failed == 0 ]] && echo "all cells passed" || echo "some cells failed"
