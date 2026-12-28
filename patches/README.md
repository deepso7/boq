# bquic on Blood 0.0.26

The bootstrap script extracts the libraries and notices from deepso7/bquic
v0.2.0 (`a12c1838b4b8d1cd92c8faa9f77037a425343edb`). It applies only
`bquic-v0.2.0-blood-0.0.26.patch`, which handles the new NotPermitted I/O
kind and gives the TLS parser a mutable local. The full patch also updates
the upstream workspace, lock, examples, interop packages and tests.

To upstream the port, start a branch at v0.2.0 in a clean bquic checkout.
Run `git apply -p1 /path/to/boq/patches/bquic-full-0.0.26.patch`, then
`blood pkg lock && blood check && blood lint && blood test`. Review the
diff and submit the branch to deepso7/bquic.

After the fix lands, remove both .deps members from boq's workspace. In
both the boq.io and boq_cli manifests, keep the existing caps and FFI grants
and set the bquic dependency source to
`.Git { url: "https://github.com/deepso7/bquic.git", rev: "FULL_COMMIT_SHA", path: "pkg/bquic" }`.
Use the same revision with path `"pkg/bquic/io"` for bquic.io. Refresh
`package.lock` with `blood pkg lock` and run the checks and CLI build from
PLAN.md on a fresh checkout before retiring the bootstrap script and patches.
