#!/usr/bin/env bash
# Build image-tool.wasm reproducibly and print its CID.
# The same source, lockfile and toolchain produce the same bytes on any machine,
# so the CID printed here can be checked by anyone rebuilding the module.
set -euo pipefail
cd "$(dirname "$0")"
cargo_home="${CARGO_HOME:-$HOME/.cargo}"
# Remove machine specific paths, they are embedded in panic messages.
export RUSTFLAGS="--remap-path-prefix=$cargo_home=/cargo --remap-path-prefix=$PWD=/source"
export SOURCE_DATE_EPOCH=0
cargo build --locked --release --target wasm32-wasip1
out=target/wasm32-wasip1/release/image-tool.wasm
digest=$(sha256sum "$out" | cut -d' ' -f1)
# A CIDv1 for a raw block (0x55) with a sha256 multihash (0x12, 32 bytes), base32 encoded.
cid=$(python3 -c 'import base64,sys; print("b" + base64.b32encode(bytes.fromhex("01551220" + sys.argv[1])).decode().rstrip("=").lower())' "$digest")
echo "$out"
echo "sha256 $digest"
echo "cid    $cid"
