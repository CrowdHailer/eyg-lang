import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

export function withDirectory(callback) {
  const directory = mkdtempSync(join(tmpdir(), "wasi-exec-"));
  try {
    return callback(directory);
  } finally {
    rmSync(directory, { recursive: true });
  }
}
