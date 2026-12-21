# Image tool for WASI

Image filters built as a WASI command, to demonstrate the `RunWasm` effect.
The same module runs on the CLI and in a cloud box, and writes the same bytes in both.

## Build

```sh
./build.sh
```

The toolchain is pinned in `rust-toolchain.toml` and dependencies in `Cargo.lock`,
so the build is reproducible and `build.sh` prints the module's CID.

## Usage

The directory given to the module is mounted as `/`. Images are read as PNG or JPEG and written as PNG.

```text
image-tool info <image>...
image-tool thumbnail <in> <out> <size>
image-tool filter <mono|sepia|blur|edges|invert|pop> <in> <out>
image-tool contact <out> <columns> <size> <image>...
```

## Example

`examples/prints.eyg` makes a sepia, sketch and pop-art print of every photo in `examples/photos`, then a contact sheet.

On the CLI, from `examples`:

```sh
eyg wasm add ../target/wasm32-wasip1/release/image-tool.wasm
eyg run prints.eyg
```

In a cloud box, with the cloud's local services running and `eyg-wasi-run` on the `PATH`, from `packages/cloud`
(the first run only stores the module in the dev organisation's blob store):

```sh
(set -a; source .env.local; set +a
 tool=../wasm_image_tool
 echo '{}' > /tmp/noop.eyg
 gleam dev box run /tmp/noop.eyg $tool/target/wasm32-wasip1/release/image-tool.wasm:/bin/image-tool.wasm
 gleam dev box run $tool/examples/prints.eyg $(for f in $tool/examples/photos/*; do echo "$f:/photos/${f##*/}"; done))
```

The photos are from [scikit-image](https://scikit-image.org/docs/stable/api/skimage.data.html):
the astronaut (NASA) and rocket (SpaceX) are in the public domain, the cat (Stefan van der Walt) and coffee (Rachel Michetti) are CC0.
