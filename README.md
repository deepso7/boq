# boq

`boq` is [MoQ](https://moq.dev) in pure [Blood](https://github.com/anomalyco/blood): a relay, a client library and a
command line tool for publishing and subscribing to live tracks over QUIC. It speaks `moq-lite-04` and is tested
against [moq-dev/moq](https://github.com/moq-dev/moq).

It's experimental, and the TLS and QUIC underneath are unaudited. Don't use it in production.
There is no WebTransport, no other MoQ version, and no authorization: anyone who can reach a relay can publish and
subscribe.

## Setup

You need Blood 0.0.26, Clang 16 or later, and Git. QUIC comes from [bquic](https://github.com/deepso7/bquic), which the
bootstrap script fetches at a pinned commit and patches for Blood 0.0.26, into `.deps/`:

```sh
./scripts/bootstrap.sh
blood check
blood lint
blood test
blood build apps/boq -o ./boq
```

`blood test` runs 132 tests, some of them over real QUIC on localhost. `blood lint` has no findings.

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

A relay subscribes to a track once, however many subscribers it has, and only while it has any. New subscribers start
at the latest group. When one falls behind, the oldest groups are dropped, so that it stays live.

## Interoperability

`./scripts/interop.sh` runs upstream's `moq-relay` and `clock` example against `boq` over QUIC on localhost. It passes
with moq-dev/moq at `e19ea321f7d3f9d7fd9e0c72922f04c0d3fbc1a3`:

| | Publisher | Relay | Subscriber | Result |
|---|---|---|---|---|
| 1 | upstream | upstream | `boq subscribe` | pass |
| 2 | `boq publish` | upstream | upstream | pass |
| 3 | upstream | `boq relay` | upstream | pass |
| 4 | `boq publish` | `boq relay` | `boq subscribe` | pass |
| 5a | upstream | upstream | `boq announced` | pass |
| 5b | upstream | `boq relay` | `boq announced` | pass |

Each cell has a broadcast of its own, and its ticks must be in order and from the time of the run. The script also checks
that `boq relay` stops cleanly on SIGTERM.

Binaries and certificates are kept in `/tmp/boq-interop` (`BOQ_INTEROP_DIR`). The first run builds upstream with Cargo,
from `.repos/moq`, `MOQ_REPO` or a fresh clone. `KEEP_LOGS=1` keeps the logs of a run that passes.

## The bquic patch

Blood 0.0.26 needs a small change to two files of bquic v0.2.0. Until that is upstream, the bootstrap script applies it.
[patches/README.md](patches/README.md) says how to submit it to bquic, and how to then depend on bquic directly and
drop `.deps/` and the script.
