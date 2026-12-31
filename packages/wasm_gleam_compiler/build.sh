#!/usr/bin/env bash
# Build the Gleam CLI as target/wasm32-wasip1/release/gleam.wasm
set -euo pipefail
cd "$(dirname "$0")"

# v1.19.2
commit=ed41eace2dd89054eb2d744c33925261d1eff32e
source=target/gleam

if [ ! -d "$source/.git" ]; then
  git init --quiet "$source"
fi
git -C "$source" fetch --quiet --depth 1 https://github.com/gleam-lang/gleam "$commit"
git -C "$source" checkout --quiet --force FETCH_HEAD
git -C "$source" apply "$PWD/wasi.patch"

# Keep checkout and Cargo paths out of panic messages in the module bytes.
cargo_home="${CARGO_HOME:-$HOME/.cargo}"
export RUSTFLAGS="--remap-path-prefix=$cargo_home=/cargo --remap-path-prefix=$PWD/$source=/source"
export SOURCE_DATE_EPOCH=0
export CARGO_PROFILE_RELEASE_OPT_LEVEL=s
export CARGO_PROFILE_RELEASE_LTO=true
export CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1
export CARGO_PROFILE_RELEASE_STRIP=true
export CARGO_PROFILE_RELEASE_PANIC=abort
target_dir="$PWD/target"
cd "$source"
# Cargo removes the dependencies that the patch does not need from the lockfile, the rest stay pinned.
exec cargo build --release --package gleam --target wasm32-wasip1 --target-dir "$target_dir"
