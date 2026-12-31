import { spawnSync } from "node:child_process";
import { constants } from "node:os";
import { BitArray$BitArray, Result$Ok, Result$Error } from "../gleam.mjs";
import { Output$Output } from "../../touch_grass/touch_grass/exec.mjs";

function execute(input, options, output) {
  try {
    const result = spawnSync(input.program, input.arguments.toArray(), {
      cwd: input.directory,
      env: { ...process.env, ...Object.fromEntries(input.environment) },
      ...options,
    });
    if (result.error) {
      return Result$Error(`${result.error.message} (in ${input.directory})`);
    }
    const exit = result.status ?? 128 + constants.signals[result.signal];
    return Result$Ok(output(exit, result.stdout, result.stderr));
  } catch (error) {
    return Result$Error(error.message);
  }
}

export function run(input) {
  return execute(input, {
    stdio: ["inherit", "pipe", "pipe"], encoding: "utf8", maxBuffer: Infinity,
  }, (exit, stdout, stderr) => Output$Output(exit, stdout + stderr));
}

export function runBinary(input, stdin, maxBuffer, timeout) {
  return execute(input, {
    input: stdin.rawBuffer, maxBuffer, timeout, killSignal: "SIGKILL",
  }, (exit, stdout, stderr) => [exit, BitArray$BitArray(stdout), BitArray$BitArray(stderr)]);
}
