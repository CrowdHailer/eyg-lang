import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

export function withDirectory(test) {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "eyg-wasi-"));
  try { return test(dir); }
  finally { rmSync(dir, { recursive: true, force: true }); }
}
