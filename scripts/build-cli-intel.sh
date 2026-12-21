#!/bin/bash
# Builds czkawka_cli for Intel Macs into ThirdParty/czkawka_cli_x86_64 (not in git).
# Upstream ships only an arm64 macOS binary, so the universal Winnow carries one built here
# from the same pinned source tag, with default features (no HEIC or RAW decoding), as the official one.
# Needs rustup with the x86_64-apple-darwin target; set RUSTUP_HOME and CARGO_HOME to keep it out of ~.
set -e
cd "$(dirname "$0")/.."
VERSION=12.0.2
OUT="$PWD/ThirdParty/czkawka_cli_x86_64"
[ -x "$OUT" ] && "$OUT" --version 2>/dev/null | grep -q "$VERSION" && exit 0
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
curl -fsSL "https://github.com/qarmin/czkawka/archive/refs/tags/$VERSION.tar.gz" | tar -xz -C "$WORK"
(cd "$WORK/czkawka-$VERSION" && MACOSX_DEPLOYMENT_TARGET=26.0 \
    cargo build --release --locked -p czkawka_cli --target x86_64-apple-darwin)
cp "$WORK/czkawka-$VERSION/target/x86_64-apple-darwin/release/czkawka_cli" "$OUT"
file "$OUT"
