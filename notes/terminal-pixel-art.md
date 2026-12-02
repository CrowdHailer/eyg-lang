---
name: Terminal pixel art in the browser
description: Why the showcase paints block characters with CSS and writes etui buffers in bulk.
date: 2026-12-02
---

The showcase (`packages/cloud_client/src/showcase`) draws pictures with `▀` half blocks, fg is the top pixel and bg the bottom.

- Fonts leave gaps and seams around block glyphs, so `cloud_client/screen` paints runs of `▀ ▄ █ ▌ ▐` as CSS linear-gradient backgrounds over blank text, as xterm.js does.
  Cells must be exactly twice as tall as wide for square pixels, `showcase_ffi.fit` measures the font and sets `--cell-w`/`--cell-h`.
- Line drawing characters (`─ │ ╭ ┏ ├` …) are painted the same way, glyphs leave gaps between rows.
  Painted lines only stay crisp on whole device pixels: spans get explicit widths of `n * --cell-w`, the cell size is floored to device pixels and the screen is offset with `position: relative`, a transform resamples the rows and shows seams.
- etui's `set_cell` copies the whole cell array on JavaScript, drawing a picture cell by cell is quadratic.
  `canvas_ffi.draw` copies once and writes a whole rectangle; it depends on etui's buffer layout (`cells.data`), check it when upgrading etui.
