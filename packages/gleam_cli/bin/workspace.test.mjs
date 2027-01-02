// Run after ./bin/compile to exercise the standalone binary, including startup.
import { afterEach, beforeEach, expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const eyg = join(import.meta.dir, process.platform === "win32" ? "../dist/eyg.exe" : "../dist/eyg");
let home, root;

beforeEach(() => {
  home = mkdtempSync(join(realpathSync(tmpdir()), "eyg-workspace-"));
  root = join(home, "project");
  mkdirSync(root);
});
afterEach(() => rmSync(home, { recursive: true }));

function invoke(cwd, ...args) {
  const result = spawnSync(eyg, args, {
    cwd,
    env: { HOME: home, APPDATA: home, XDG_CONFIG_HOME: home, API_KEY: "ambient" },
    encoding: "utf8",
    timeout: 5000,
  });
  if (result.error) throw result.error;
  return result;
}

test("Bun ignores local startup files even before workspace selection", () => {
  writeFileSync(join(root, "bunfig.toml"), 'logLevel = "bogus"');
  writeFileSync(join(root, ".env"), 'FROM_DOTENV=bad');
  const code = 'match perform Env("FROM_DOTENV") { None(_) -> { perform StandardOut("absent") } Some(value) -> { perform StandardOut(value) } }';
  expect(invoke(root, "run", "-c", code).stdout).toBe("absent");
  mkdirSync(join(root, ".eyg"));
  expect(invoke(root, "run", "-c", code).stdout).toBe("absent");
});
