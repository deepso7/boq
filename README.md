# boq

`boq` is a [MoQ](https://moq.dev) relay, client library, and command-line tool written in pure
[Blood](https://github.com/anomalyco/blood) for publishing and subscribing to live tracks over raw QUIC. It defaults to
`moq-lite-07`, falls back to `moq-lite-04`, and bridges between the two without copying frame payloads. Both versions
are tested against [moq-dev/moq](https://github.com/moq-dev/moq).

## Quickstart

You need Blood 0.0.28, Clang 16 or later, Git, and OpenSSL. QUIC comes from
[bquic v0.4.1](https://github.com/deepso7/bquic/releases/tag/v0.4.1), pinned in [package.lock](package.lock).

Fetch dependencies and build the CLI.

```sh
blood pkg fetch
blood build apps/boq -o ./boq
```

Generate a self-signed certificate for `localhost`.

```sh
printf '%s\n' '[req]' 'distinguished_name=dn' 'x509_extensions=ext' 'prompt=no' '[dn]' 'CN=localhost' \
    '[ext]' 'subjectAltName=DNS:localhost,IP:127.0.0.1' 'basicConstraints=critical,CA:FALSE' > /tmp/boq.cnf
openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out key.pem
openssl req -new -x509 -key key.pem -out cert.pem -days 30 -config /tmp/boq.cnf
```

Start a relay, publish the clock, and subscribe in three terminals.

```sh
./boq relay --listen 127.0.0.1:4443 --cert cert.pem --key key.pem
./boq publish 127.0.0.1:4443 clock seconds --ca cert.pem --clock
./boq subscribe 127.0.0.1:4443 clock seconds --ca cert.pem --clock
```

Without `--clock`, `publish` sends each stdin line as a frame and `subscribe` prints received frames. Use
`./boq announced` to watch broadcasts appear (`+`) and disappear (`-`), and run `./boq <command> --help` for all
options.

## Limitations

- **Experimental and unaudited.** Both the TLS and QUIC stacks underneath are unaudited, so do not use `boq` in
  production.
- **No WebTransport or authorization.** Only raw QUIC is supported, and anyone who can reach a relay can publish and
  subscribe.
- **Linux-only multi-worker scaling.** `boq relay --workers` (1 to 32) spreads clients across threads on Linux only.
  Other systems print a notice and fall back to 1 worker.
- **Single-process and best-effort under overload.** There is no multi-host clustering. Slow subscribers drop old groups
  to stay live, and unpaced overload can drop frames.

## Benchmarks

This chart summarizes a 105-trial, 3-round Linux loopback run over `moq-lite-07` using shared `boq-bench` clients,
comparing 1 to 4 `boq` workers against `moq-relay` with both 4-worker `boq` and `moq-relay` pinned to the same 2
physical cores.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/benchmarks-multicore-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/benchmarks-multicore-light.png">
  <img alt="Multi-worker boq vs moq-relay Linux benchmarks showing unpaced throughput, paced and unpaced latency, and peak memory" src="docs/benchmarks-multicore-light.png">
</picture>

Results are mixed rather than a clean sweep. Adding workers scales `boq` throughput close to `moq-relay` while keeping
lower paced tail latency and peak memory on most workloads, whereas `moq-relay` leads on 64-subscriber unpaced
throughput and unpaced tail latency. More workers also increase relay CPU per byte, the host was not isolated, and 2 of
105 trials dropped frames under unpaced 8-subscriber fanout.

See [docs/BENCHMARKS.md](docs/BENCHMARKS.md) for full tables, methodology, failure breakdowns, raw CSV data, and the
earlier single-threaded Rust-client suite. In-memory fanout benchmarks against MoQ's Rattle implementation are in
[bench/FANOUT.md](bench/FANOUT.md).

## More docs and development

- [docs/MULTICORE.md](docs/MULTICORE.md) covers multi-worker tuning, memory behavior, limitations, and embedding
  multi-worker relays in Blood.
- [pkg/boq](pkg/boq), [pkg/boq/io](pkg/boq/io), and [apps/boq](apps/boq) contain the protocol core, QUIC I/O layer, and
  CLI.
- Run `blood check`, `blood lint`, and `blood test` to verify changes locally.
- Run [scripts/interop.sh](scripts/interop.sh) for QUIC interoperability tests against `moq-dev/moq`, and
  [scripts/multicore.sh](scripts/multicore.sh) to verify cross-worker delivery on Linux.
