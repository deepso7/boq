#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

rev=a12c1838b4b8d1cd92c8faa9f77037a425343edb
repo=.repos/bquic
dest=.deps/bquic
mkdir -p .deps
tmp=$(mktemp -d .deps/bootstrap.XXXXXXXX)
cleanup() {
    if [[ -d $tmp/old && ! -e $dest ]]; then mv "$tmp/old" "$dest"; fi
    rm -rf "$tmp"
}
trap cleanup EXIT

if ! git -C "$repo" cat-file -e "$rev^{commit}" 2>/dev/null; then
    repo=$tmp/repo
    git clone --no-checkout https://github.com/deepso7/bquic "$repo"
fi
[[ $(git -C "$repo" rev-parse --verify "$rev^{commit}") == "$rev" ]]
git -C "$repo" archive "$rev" LICENSE THIRD-PARTY-NOTICES.md pkg/bquic \
    ':(exclude)pkg/bquic/cores' ':(exclude,glob)**/*_tests.blood' | tar -xf - -C "$tmp"
git apply --directory="$tmp" patches/bquic-v0.2.0-blood-0.0.26.patch
lib=$tmp/pkg/bquic
mv "$tmp/LICENSE" "$tmp/THIRD-PARTY-NOTICES.md" "$lib/"
if [[ -d $dest ]] && diff -qr "$lib" "$dest" >/dev/null; then exit 0; fi
if [[ -e $dest ]]; then mv "$dest" "$tmp/old"; fi
mv "$lib" "$dest"
