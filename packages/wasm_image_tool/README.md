# Image tool for WASI

[The example](examples/prints.eyg) uses `WasiExec` to make a sepia, sketch and pop-art
print of each photo in `examples/photos`, then combines the prints into a contact sheet.

## Run locally

Install [eyg-wasi-run](../wasi_runner/) and use a CLI with `WasiExec`.
From `packages/wasm_image_tool` with rustup installed, run

```sh
./build.sh
mkdir -p target/demo
cp -R examples/photos examples/prints.eyg target/demo/
cp target/wasm32-wasip1/release/image-tool.wasm target/demo/
eyg run target/demo/prints.eyg
```

The example reads the tool once and reuses the bytes for every invocation.
It resizes each photo to fit a 240-pixel cell before filtering so the final
command can assemble all twelve prints within its fuel budget.
Open `target/demo/out/contact.png` to see the result.

## Commands

The tool reads PNG and JPEG files and writes PNG files.

```text
image-tool info <image>...
image-tool thumbnail <in> <out> <size>
image-tool filter <mono|sepia|blur|edges|invert|pop> <in> <out>
image-tool contact <out> <columns> <size> <image>...
```

The photos come from [scikit-image](https://scikit-image.org/docs/stable/api/skimage.data.html).
The astronaut (NASA) and rocket (SpaceX) are in the public domain.
The cat (Stefan van der Walt) and coffee (Rachel Michetti) are CC0.
