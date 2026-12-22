import { spawnSync } from "node:child_process";
import { constants } from "node:os";
import { Result$Ok, Result$Error } from "../gleam.mjs";
import { Output$Output } from "../../touch_grass/touch_grass/exec.mjs";

export function run(input) {
  try {
    const result = spawnSync(input.program, input.arguments.toArray(), {
      cwd: input.directory,
      env: { ...process.env, ...Object.fromEntries(input.environment) },
      stdio: ["inherit", "pipe", "pipe"],
      encoding: "utf8",
      maxBuffer: Infinity,
    });
    if (result.error) {
      return Result$Error(`${result.error.message} (in ${input.directory})`);
    }
    const exit = result.status ?? 128 + constants.signals[result.signal];
    return Result$Ok(Output$Output(exit, result.stdout + result.stderr));
  } catch (error) {
    return Result$Error(error.message);
  }
}
